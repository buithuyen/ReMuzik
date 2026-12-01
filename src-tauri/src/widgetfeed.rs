//! iOS widget feed: what the "Mixed for you" and "Song list" widgets show, and what their taps do.
//!
//! A widget extension can't call YouTube or load a remote image, so the app writes everything the
//! widgets draw into the App Group container: `feed/feed.json` plus the covers as small files in
//! `feed/`. The feed is a side effect of home loading (see [`on_home`]) plus a slow timer, never a
//! request of its own, and it carries the time it was written so a widget can say when it is stale
//! (the extension can't refresh it, only the running app can).
//!
//! The way back is one C callback (`remuzik_widget_set_play_handler`): a tapped card or row arrives
//! as (kind, id, title) and runs through the same [`crate::carplay`] play path CarPlay uses.

use std::collections::{BTreeMap, HashSet};
use std::ffi::{c_char, CStr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use serde::Serialize;
use tauri::{AppHandle, Manager};

use crate::state::AppState;

// WidgetBridge.swift
unsafe extern "C" {
    /// The App Group container's path, NUL-terminated; null when the group is not available.
    fn remuzik_widget_container_path() -> *const c_char;
    /// The feed files changed: reload the feed widgets.
    fn remuzik_widget_feed_updated();
    /// 0 light, 1 medium, 2 selection, 3 success.
    fn remuzik_haptic(kind: i32);
    fn remuzik_widget_set_play_handler(
        handler: extern "C" fn(*const c_char, *const c_char, *const c_char),
    );
}

static APP: OnceLock<AppHandle> = OnceLock::new();

const MAX_ITEMS: usize = 8;
/// Two feed writes closer than this are one: home loads several times as the user browses.
const MIN_INTERVAL_SECS: i64 = 300;
/// While the app lives, refresh this often.
const REFRESH_EVERY: Duration = Duration::from_secs(40 * 60);

static LAST_WRITE: AtomicI64 = AtomicI64::new(0);
static BUSY: AtomicBool = AtomicBool::new(false);

#[derive(Serialize)]
struct FeedItem {
    kind: String,
    id: String,
    title: String,
    subtitle: String,
    /// File name inside `feed/`, once the cover is downloaded.
    #[serde(skip_serializing_if = "Option::is_none")]
    thumb: Option<String>,
    #[serde(skip)]
    thumb_url: Option<String>,
}

#[derive(Serialize)]
struct FeedList {
    title: String,
    items: Vec<FeedItem>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Feed {
    updated_at: f64,
    lists: BTreeMap<&'static str, FeedList>,
}

fn container() -> Option<&'static PathBuf> {
    static DIR: OnceLock<Option<PathBuf>> = OnceLock::new();
    DIR.get_or_init(|| {
        let p = unsafe { remuzik_widget_container_path() };
        if p.is_null() {
            return None;
        }
        let path = PathBuf::from(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned());
        let dir = path.join("feed");
        std::fs::create_dir_all(&dir).ok()?;
        Some(dir)
    })
    .as_ref()
}

/// Called once from setup: registers the play callback and starts the slow refresh.
pub fn init(app: AppHandle) {
    let _ = APP.set(app.clone());
    unsafe { remuzik_widget_set_play_handler(play_callback) };
    tauri::async_runtime::spawn(async move {
        loop {
            tokio::time::sleep(REFRESH_EVERY).await;
            // The hook in get_home writes the feed.
            let Some(state) = app.try_state::<Arc<AppState>>() else { continue };
            let _ = crate::commands::get_home(state, None).await;
        }
    });
}

/// Pages of home to walk for shelves the first answer leaves out (it carries only a handful).
const EXTRA_PAGES: usize = 4;

/// Home loaded (the unfiltered feed): rebuild the widget feed from it, off the caller's path.
pub fn on_home(_state: &Arc<AppState>, page: &innertube::HomePage) {
    let now = unix_now();
    if now - LAST_WRITE.load(Ordering::Relaxed) < MIN_INTERVAL_SECS || BUSY.swap(true, Ordering::AcqRel) {
        return;
    }
    let mut sections = page.sections.clone();
    let mut next = page.continuation.clone();
    tauri::async_runtime::spawn(async move {
        let Some(app) = APP.get() else {
            BUSY.store(false, Ordering::Release);
            return;
        };
        for _ in 0..EXTRA_PAGES {
            let Some(token) = next.take() else { break };
            let Some(st) = app.try_state::<Arc<AppState>>() else { break };
            match crate::commands::get_home_more(st, token).await {
                Ok(more) => {
                    sections.extend(more.sections);
                    next = more.continuation;
                }
                Err(e) => {
                    tracing::debug!(error = %e, "widget feed: home page failed");
                    break;
                }
            }
        }
        let kinds: Vec<_> = sections.iter().map(|s| (s.kind, s.items.len())).collect();
        tracing::info!(?kinds, "widget feed: home sections");
        let mut lists = lists_from(&sections);
        // Liked Music is its own page; it fails quietly when signed out.
        if let Some(st) = app.try_state::<Arc<AppState>>() {
            if let Ok(page) = crate::commands::get_playlist(st, "VLLM".into(), None, None).await {
                let items: Vec<FeedItem> = page
                    .items
                    .iter()
                    .take(MAX_ITEMS)
                    .map(|s| FeedItem {
                        kind: "song".into(),
                        id: s.video_id.clone(),
                        title: s.title.clone(),
                        subtitle: s.artists.clone(),
                        thumb: None,
                        thumb_url: s.thumbnail.clone(),
                    })
                    .collect();
                if !items.is_empty() {
                    lists.insert("liked", FeedList { title: "Liked songs".into(), items });
                }
            }
        }
        write_feed(lists).await;
        LAST_WRITE.store(unix_now(), Ordering::Relaxed);
        BUSY.store(false, Ordering::Release);
    });
}

fn lists_from(sections: &[innertube::Section]) -> BTreeMap<&'static str, FeedList> {
    let mut lists = BTreeMap::new();
    for (key, kind) in [
        ("mixes", "mixed_for_you"),
        ("quick_picks", "quick_picks"),
        ("trending", "trending"),
        ("new_releases", "new_releases"),
        ("recent", "listen_again"),
    ] {
        let Some(s) = sections.iter().find(|s| s.kind == Some(kind)) else { continue };
        let items: Vec<FeedItem> = s
            .items
            .iter()
            .take(MAX_ITEMS)
            .map(|i| FeedItem {
                kind: i.kind.to_owned(),
                id: i.id.clone(),
                title: i.title.clone(),
                subtitle: i.subtitle.clone().unwrap_or_default(),
                thumb: None,
                thumb_url: i.thumbnail.clone(),
            })
            .collect();
        if !items.is_empty() {
            lists.insert(key, FeedList { title: s.title.clone(), items });
        }
    }
    lists
}

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// A request for a ~300 px square of a cover, which is about what the widgets draw at 3x.
fn thumb_request(url: &str) -> String {
    static WH: OnceLock<regex::Regex> = OnceLock::new();
    static S: OnceLock<regex::Regex> = OnceLock::new();
    let wh = WH.get_or_init(|| regex::Regex::new(r"=w\d+-h\d+[^?]*").expect("static regex"));
    let s = S.get_or_init(|| regex::Regex::new(r"=s\d+").expect("static regex"));
    if wh.is_match(url) {
        wh.replace(url, "=w300-h300-l90-rj").into_owned()
    } else if s.is_match(url) {
        s.replace(url, "=s300").into_owned()
    } else {
        url.to_owned()
    }
}

fn thumb_name(request_url: &str) -> String {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    request_url.hash(&mut h);
    format!("{:016x}.jpg", h.finish())
}

async fn write_feed(mut lists: BTreeMap<&'static str, FeedList>) {
    let Some(dir) = container() else {
        tracing::warn!("widget feed: no App Group container");
        return;
    };
    // Covers: download what is not on disk yet.
    let mut wanted: HashSet<String> = HashSet::new();
    let mut jobs = Vec::new();
    for list in lists.values_mut() {
        for item in &mut list.items {
            let Some(url) = item.thumb_url.take() else { continue };
            let request = thumb_request(&url);
            let name = thumb_name(&request);
            wanted.insert(name.clone());
            let path = dir.join(&name);
            if !path.exists() {
                jobs.push((request, path));
            }
            item.thumb = Some(name);
        }
    }
    for chunk in jobs.chunks(10) {
        let downloads = chunk.iter().map(|(url, path)| async move {
            let got = async {
                let resp = crate::http::client().get(url).send().await?;
                resp.error_for_status()?.bytes().await
            }
            .await;
            match got {
                Ok(bytes) => {
                    let _ = tokio::fs::write(path, &bytes).await;
                }
                Err(e) => tracing::debug!(error = %e, "widget feed: cover download failed"),
            }
        });
        futures_util::future::join_all(downloads).await;
    }
    // A cover that failed to download is not on disk: drop its name so the widget shows its
    // placeholder instead of looking for a file.
    for list in lists.values_mut() {
        for item in &mut list.items {
            if item.thumb.as_ref().is_some_and(|n| !dir.join(n).exists()) {
                item.thumb = None;
            }
        }
    }
    // Forget covers the feed no longer mentions.
    if let Ok(entries) = std::fs::read_dir(dir) {
        for e in entries.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if name.ends_with(".jpg") && !wanted.contains(&name) {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
    let counts: Vec<_> = lists.iter().map(|(k, l)| (*k, l.items.len())).collect();
    let feed = Feed {
        updated_at: unix_now() as f64,
        lists,
    };
    let Ok(json) = serde_json::to_vec(&feed) else { return };
    let tmp = dir.join("feed.json.tmp");
    if tokio::fs::write(&tmp, &json).await.is_ok() && tokio::fs::rename(&tmp, dir.join("feed.json")).await.is_ok() {
        tracing::info!(?counts, "widget feed: written");
        unsafe { remuzik_widget_feed_updated() };
    }
}

// --- taps ----------------------------------------------------------------------------------

fn cstr(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

extern "C" fn play_callback(kind: *const c_char, id: *const c_char, title: *const c_char) {
    let (kind, id, title) = (cstr(kind), cstr(id), cstr(title));
    tracing::info!(%kind, %id, "widget: play item");
    tauri::async_runtime::spawn(async move { play_item(&kind, &id, &title).await });
}

/// Play a card or row. The app may only just have been launched by the tap, so wait for it to
/// finish starting up (up to half a minute) instead of dropping the request.
pub async fn play_item(kind: &str, id: &str, title: &str) {
    for _ in 0..60 {
        if APP.get().is_some_and(|a| a.try_state::<Arc<AppState>>().is_some()) {
            let arg = serde_json::json!({
                "kind": kind,
                "id": id,
                "title": (!title.is_empty()).then_some(title),
            })
            .to_string();
            match crate::carplay::run("play", &arg).await {
                Ok(_) => {}
                Err(e) if e == "not ready" => {
                    tokio::time::sleep(Duration::from_millis(500)).await;
                    continue;
                }
                Err(e) => tracing::warn!(error = %e, kind, id, "widget: play failed"),
            }
            return;
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    tracing::warn!(kind, id, "widget: app never became ready to play");
}

/// A haptic tap for a control press, played on the main thread by the native side.
pub fn haptic(kind: &str) {
    let code = match kind {
        "light" => 0,
        "medium" => 1,
        "selection" => 2,
        "success" => 3,
        _ => return,
    };
    unsafe { remuzik_haptic(code) };
}
