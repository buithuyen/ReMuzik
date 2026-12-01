//! CarPlay data bridge (iOS only).
//!
//! CarPlay can't show a web view: the car UI is built from Apple's templates by a native scene
//! delegate (`gen/apple/Sources/remuzik-app/CarPlay*.m`). That side owns no data and no player.
//! It asks this module for what a template needs and tells it what the driver tapped, over two C
//! functions, and everything below them is the same code the web UI's commands run.
//!
//! Requests are answered on the async runtime, never the main thread, with a JSON string handed
//! to the callback. The callback may fire on any thread; the native side hops to main itself.
//! Now Playing needs nothing from here: `media.rs` already feeds `MPNowPlayingInfoCenter`, which
//! `CPNowPlayingTemplate` reads.

use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::{Arc, OnceLock};

use serde_json::{json, Value};
use tauri::{AppHandle, Manager};

use innertube::Rating;

use crate::commands;
use crate::state::AppState;

static APP: OnceLock<AppHandle> = OnceLock::new();

/// Called once from setup. A CarPlay scene that connects before this has run gets a
/// `{"error":"not ready"}` answer and shows an empty state rather than crashing.
pub fn init(app: AppHandle) {
    let _ = APP.set(app);
}

pub type Callback = extern "C" fn(ctx: *mut c_void, json: *const c_char);

/// The native side's opaque context pointer, carried across threads untouched.
#[derive(Clone, Copy)]
struct Ctx(*mut c_void);
// SAFETY: the pointer is never dereferenced here, only handed back to the callback that owns it.
unsafe impl Send for Ctx {}
impl Ctx {
    fn get(self) -> *mut c_void {
        self.0
    }
}

/// `FEmusic_moods_and_genres_category`: what a mood tile opens with its own `params`.
const MOODS_CATEGORY_ID: &str = "FEmusic_moods_and_genres_category";

fn to_value<T: serde::Serialize>(r: Result<T, String>) -> Result<Value, String> {
    r.and_then(|v| serde_json::to_value(v).map_err(|e| e.to_string()))
}

fn or_empty<T: serde::Serialize>(r: Result<Vec<T>, String>) -> Value {
    serde_json::to_value(r.unwrap_or_default()).unwrap_or_else(|_| json!([]))
}

/// What the native side asks for. `arg` is a plain string for most kinds and a small JSON object
/// for the play kinds (see [`PlayArg`]).
pub(crate) async fn run(kind: &str, arg: &str) -> Result<Value, String> {
    let app = APP.get().ok_or("not ready")?;
    let st: tauri::State<'_, Arc<AppState>> = app.state();
    match kind {
        "home" => to_value(commands::get_home(st, None).await),
        // A mood chip's own home feed: the same shelves, filtered to that mood.
        "mood_home" => to_value(commands::get_home(st, Some(arg.to_owned())).await),
        // The next page of home's shelves: the first answer carries only a handful.
        "home_more" => to_value(commands::get_home_more(st, arg.to_owned()).await),
        // Edit home's arrangement as the webview last pushed it; `{}` when it never has.
        "home_layout" => Ok(st
            .db
            .get_setting("home_layout")
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_else(|| json!({}))),
        "moods" => to_value(commands::get_moods(st).await),
        "mood_playlists" => to_value(
            commands::get_browse_grid(st, MOODS_CATEGORY_ID.into(), Some(arg.to_owned())).await,
        ),
        "library" => {
            let playlists = commands::get_library(st.clone()).await;
            let albums = commands::get_library_albums(st.clone()).await;
            let artists = commands::get_library_artists(st).await;
            Ok(json!({
                "playlists": or_empty(playlists),
                "albums": or_empty(albums),
                "artists": or_empty(artists),
            }))
        }
        "playlist" => to_value(commands::get_playlist(st, arg.to_owned(), None, None).await),
        "album" => to_value(commands::get_album(st, arg.to_owned()).await),
        "queue" => commands::get_queue(st).await,
        // What the Now Playing buttons need to draw themselves: the current track and its
        // like / shuffle / repeat state.
        "now" => now(&st).await,
        "like_toggle" => {
            let n = now(&st).await?;
            let video_id = n["videoId"].as_str().ok_or("nothing playing")?.to_owned();
            let liked = !n["liked"].as_bool().unwrap_or(false);
            let rating = if liked { Rating::Like } else { Rating::Indifferent };
            commands::rate(st, video_id.clone(), rating).await?;
            LIKED.lock().unwrap().insert(video_id.clone(), liked);
            Ok(json!({"videoId": video_id, "liked": liked}))
        }
        "repeat_cycle" => {
            let n = now(&st).await?;
            let next = match n["repeat"].as_str() {
                Some("off") => "all",
                Some("all") => "one",
                _ => "off",
            };
            commands::set_repeat(st, next.into()).await?;
            Ok(json!({"repeat": next}))
        }
        // Liked Music is the auto-playlist `VLLM`; play and browse it like any other playlist.
        "liked" => to_value(commands::get_playlist(st, "VLLM".into(), None, None).await),
        // The account's play history, flattened newest first (the day buckets mean nothing in a car).
        "history" => {
            let groups = commands::get_history(st).await?;
            let items: Vec<_> = groups.into_iter().flat_map(|g| g.items).take(100).collect();
            Ok(json!({ "items": items }))
        }
        // The tracks behind a playlist or album card, for the page the driver opens before playing.
        "tracks" => {
            let a: TracksArg = serde_json::from_str(arg).map_err(|e| e.to_string())?;
            match a.kind.as_str() {
                "album" => to_value(commands::get_album(st, a.id).await),
                _ => to_value(commands::get_playlist(st, a.id, None, None).await),
            }
        }
        "play" => play(st, serde_json::from_str(arg).map_err(|e| e.to_string())?).await,
        "play_index" => {
            let index: usize = arg.parse().map_err(|_| "bad index".to_string())?;
            commands::play_index(st, index, None).await?;
            Ok(json!({"ok": true}))
        }
        "shuffle" => {
            commands::toggle_shuffle(st).await?;
            Ok(json!({"ok": true}))
        }
        "toggle_pause" => {
            commands::toggle_pause(st).await?;
            Ok(json!({"ok": true}))
        }
        other => Err(format!("unknown request: {other}")),
    }
}

/// A playlist or album whose tracks are wanted.
#[derive(serde::Deserialize)]
struct TracksArg {
    kind: String,
    id: String,
}

/// Likes this session changed, keyed by videoId. The queue's own `rating` is whatever the row had
/// when it was loaded, so it goes stale the moment the driver taps the heart.
static LIKED: std::sync::LazyLock<std::sync::Mutex<std::collections::HashMap<String, bool>>> =
    std::sync::LazyLock::new(Default::default);

async fn now(st: &tauri::State<'_, Arc<AppState>>) -> Result<Value, String> {
    let q = commands::get_queue(st.clone()).await?;
    let current = q["currentIndex"].as_i64().unwrap_or(-1);
    let item = usize::try_from(current).ok().and_then(|i| q["items"].get(i));
    let video_id = item.and_then(|it| it["videoId"].as_str()).map(str::to_owned);
    let liked = video_id
        .as_deref()
        .and_then(|v| LIKED.lock().unwrap().get(v).copied())
        .unwrap_or_else(|| item.map(|it| it["rating"] == "like").unwrap_or(false));
    Ok(json!({
        "videoId": video_id,
        "liked": liked,
        "shuffle": q["shuffle"].as_bool().unwrap_or(false),
        "repeat": q["repeat"].as_str().unwrap_or("off"),
    }))
}

/// A tapped row: what it is and, for a track inside a list, where it sits.
#[derive(serde::Deserialize)]
struct PlayArg {
    /// `song` | `playlist` | `album` | `artist`, as `BrowseItem.kind` says.
    kind: String,
    id: String,
    #[serde(default)]
    title: Option<String>,
    /// The tapped track's position when `kind` is a list the driver opened and picked from.
    #[serde(default)]
    index: Option<usize>,
    /// Start the list shuffled (the Shuffle row on a playlist or album page).
    #[serde(default)]
    shuffle: bool,
}

async fn play(st: tauri::State<'_, Arc<AppState>>, arg: PlayArg) -> Result<Value, String> {
    let PlayArg { kind, id, title, index, shuffle } = arg;
    match kind.as_str() {
        "song" => {
            let item = commands::song(st.clone(), id).await?;
            commands::play(st, item).await?;
        }
        "playlist" => {
            let page = commands::get_playlist(st.clone(), id.clone(), None, None).await?;
            let name = title.or(page.title.clone());
            commands::play_playlist(
                st,
                page.items,
                index,
                Some(id),
                name,
                Some(shuffle),
                page.continuation,
            )
            .await?;
        }
        "album" => {
            let page = commands::get_album(st.clone(), id.clone()).await?;
            let name = title.or(page.title.clone());
            let source = page.playlist_id.clone().or(Some(id));
            commands::play_playlist(
                st,
                page.items,
                index,
                source,
                name,
                Some(shuffle),
                page.continuation,
            )
            .await?;
        }
        "artist" => {
            commands::start_radio(st, "artist".into(), id, title, None).await?;
        }
        other => return Err(format!("can't play a {other}")),
    }
    Ok(json!({"ok": true}))
}

fn cstr(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    // SAFETY: the native caller passes NUL-terminated strings that outlive this call.
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// Ask for data or send a command. `kind`/`arg` as in [`run`]. `cb(ctx, json)` is called exactly
/// once, with a JSON object or array, or `{"error": "..."}`; the string is only valid inside the
/// callback, so the native side must copy it.
#[no_mangle]
pub extern "C" fn remuzik_cp_request(
    kind: *const c_char,
    arg: *const c_char,
    cb: Callback,
    ctx: *mut c_void,
) {
    let (kind, arg, ctx) = (cstr(kind), cstr(arg), Ctx(ctx));
    tauri::async_runtime::spawn(async move {
        let out = match run(&kind, &arg).await {
            Ok(v) => v,
            Err(e) => json!({ "error": e }),
        };
        let text = CString::new(out.to_string()).unwrap_or_default();
        cb(ctx.get(), text.as_ptr());
    });
}
