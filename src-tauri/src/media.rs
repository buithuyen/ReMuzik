//! OS media integration (MPRIS / SMTC / NowPlaying) via `souvlaki`. context/16, D11.
//!
//! `souvlaki`'s `MediaControls` isn't `Send`, and on Windows/macOS its events arrive on the
//! platform's own loop — so we give it a dedicated owner thread. The app talks to that thread over
//! a channel ([`MediaHandle`]); OS control presses route back into [`AppState`] through the
//! captured `AppHandle`. The two share the same commands the UI uses, so they never drift.
//!
//! Desktop only for now: souvlaki has no iOS backend, so on mobile [`spawn`] returns `None` and
//! every push is a no-op until the MPNowPlayingInfoCenter / MPRemoteCommandCenter side lands.
#![cfg_attr(mobile, allow(dead_code, unused_imports))]

use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

#[cfg(desktop)]
use souvlaki::{
    MediaControlEvent, MediaControls, MediaMetadata, MediaPlayback, MediaPosition, PlatformConfig,
    SeekDirection,
};
use tauri::{AppHandle, Manager};

use crate::state::AppState;

/// Update messages: app → media-controls owner thread.
enum MediaUpdate {
    Metadata {
        /// Only the iOS lyric line reads it.
        #[cfg_attr(not(target_os = "ios"), allow(dead_code))]
        video_id: String,
        title: String,
        artist: String,
        album: Option<String>,
        cover: Option<String>,
    },
    Album(String), // learned after the track's metadata went out; keeps the duration
    Duration(f64),
    Playback { playing: bool, pos: f64 },
    Volume(i64), // slider percent, 0-100
    /// iOS: the cover's bytes arrived for `url` (fetched off-thread after the metadata update).
    #[cfg(target_os = "ios")]
    Artwork { url: String, bytes: Vec<u8> },
    /// iOS: the synced lines (start ms with the song's offset, text) of `video_id`; empty if none.
    #[cfg(target_os = "ios")]
    Lyrics { video_id: String, lines: Vec<(u64, String)> },
}

/// App-side handle to the media-controls thread. Cheap to clone-send into. `None` when the OS
/// integration failed to initialize (e.g. no session bus) — every push is then a no-op.
pub struct MediaHandle {
    tx: Sender<MediaUpdate>,
}

impl MediaHandle {
    pub fn set_metadata(
        &self,
        video_id: &str,
        title: &str,
        artist: &str,
        album: Option<&str>,
        cover: Option<&str>,
    ) {
        let _ = self.tx.send(MediaUpdate::Metadata {
            video_id: video_id.to_owned(),
            title: title.to_owned(),
            artist: artist.to_owned(),
            album: album.map(str::to_owned),
            cover: cover.map(str::to_owned),
        });
    }

    /// A search or home card starts playing with no album name; the radio fetched behind it
    /// carries one (#377, the MPRIS side of #309).
    pub fn set_album(&self, album: &str) {
        let _ = self.tx.send(MediaUpdate::Album(album.to_owned()));
    }

    // souvlaki exposes MPRIS Rate as 1.0, so publish listening seconds, like the UI.
    pub fn set_duration(&self, secs: f64, speed: f64) {
        let _ = self.tx.send(MediaUpdate::Duration(secs / speed));
    }

    pub fn set_playback(&self, playing: bool, pos: f64, speed: f64) {
        let _ = self.tx.send(MediaUpdate::Playback { playing, pos: pos / speed });
    }

    pub fn set_volume(&self, volume: i64) {
        let _ = self.tx.send(MediaUpdate::Volume(volume));
    }
}

/// Spawn the media-controls owner thread. Returns `None` if the platform controls can't be
/// created (integration simply absent then — MPRIS-only fallback is blessed, context/16).
pub fn spawn(app: AppHandle) -> Option<MediaHandle> {
    #[cfg(target_os = "ios")]
    return spawn_ios(app);
    #[cfg(all(mobile, not(target_os = "ios")))]
    {
        let _ = app;
        tracing::info!("OS media controls not implemented on this mobile OS — skipping");
        return None;
    }
    #[cfg(desktop)]
    spawn_desktop(app)
}

/// iOS: lock screen / Control Center "Now Playing" and the remote commands (play, pause, next,
/// previous, scrub), through MPNowPlayingInfoCenter and MPRemoteCommandCenter.
#[cfg(target_os = "ios")]
fn spawn_ios(app: AppHandle) -> Option<MediaHandle> {
    let (tx, rx) = channel::<MediaUpdate>();
    let self_tx = tx.clone();
    let spawned = std::thread::Builder::new()
        .name("media-controls".into())
        .spawn(move || run_ios(app, rx, self_tx));
    match spawned {
        Ok(_) => Some(MediaHandle { tx }),
        Err(e) => {
            tracing::warn!(error = %e, "media-controls thread spawn failed");
            None
        }
    }
}

// MediaPlayer is not linked by default; the generated bindings only reference its symbols.
#[cfg(target_os = "ios")]
#[link(name = "MediaPlayer", kind = "framework")]
unsafe extern "C" {}

// Widget bridge (WidgetBridge.swift, compiled into the app target): mirrors each now-playing push
// into the App Group for the widget extension / Live Activity, and registers the callback widget
// buttons land on (via Darwin notifications, see WidgetCommands.swift).
#[cfg(target_os = "ios")]
unsafe extern "C" {
    fn remuzik_widget_publish(json: *const std::ffi::c_char, art: *const u8, art_len: usize);
    fn remuzik_widget_set_command_handler(handler: extern "C" fn(i32));
    fn remuzik_widget_publish_modes(shuffle: bool, repeat: i32);
}

/// Where playback is now, for the relative seeks of the widget buttons: (position s, sampled at,
/// playing). Written by the media loop, read from the command handler.
#[cfg(target_os = "ios")]
static LIVE_POS: std::sync::Mutex<Option<(f64, std::time::Instant, bool)>> = std::sync::Mutex::new(None);

#[cfg(target_os = "ios")]
fn live_position() -> f64 {
    match *LIVE_POS.lock().unwrap() {
        Some((pos, at, true)) => pos + at.elapsed().as_secs_f64(),
        Some((pos, _, false)) => pos,
        None => 0.0,
    }
}

/// Tell the widgets whether shuffle is on and which repeat mode is set.
#[cfg(target_os = "ios")]
fn publish_modes(app: &AppHandle) {
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let Some(state) = app.try_state::<Arc<AppState>>() else { return };
        let (shuffle, repeat) = state.playback_modes().await;
        unsafe { remuzik_widget_publish_modes(shuffle, repeat as i32) };
    });
}

/// The Swift side's diagnostics (WidgetBridge.swift) go to the app log: os_log is not retrievable
/// from a phone without a Mac attached.
#[cfg(target_os = "ios")]
#[unsafe(no_mangle)]
pub extern "C" fn remuzik_log(msg: *const std::ffi::c_char) {
    if msg.is_null() {
        return;
    }
    let s = unsafe { std::ffi::CStr::from_ptr(msg) }.to_string_lossy();
    tracing::info!(target: "widget", "{s}");
}

/// The line being sung, found from the track's synced lyrics: what "Lyrics on the lock screen"
/// shows in place of the artist.
#[cfg(target_os = "ios")]
#[derive(Default)]
struct LineTimeline {
    /// (start ms with the song's offset applied, text), sorted by start.
    lines: Vec<(u64, String)>,
    /// The line last shown: `Some(None)` is the intro, before the first line.
    sent: Option<Option<usize>>,
}

#[cfg(target_os = "ios")]
impl LineTimeline {
    fn index_at(&self, pos_secs: f64) -> Option<usize> {
        let ms = (pos_secs.max(0.0) * 1000.0) as u64;
        self.lines.partition_point(|(t, _)| *t <= ms).checked_sub(1)
    }

    /// The text to show at `pos_secs` and whether it differs from what was shown before. `None`
    /// text: no lyrics (or an instrumental gap), so the artist stays.
    fn at(&mut self, pos_secs: f64) -> (Option<String>, bool) {
        if self.lines.is_empty() {
            return (None, false);
        }
        let idx = self.index_at(pos_secs);
        let changed = self.sent != Some(idx);
        self.sent = Some(idx);
        let text = idx.map(|i| self.lines[i].1.trim().to_owned()).filter(|t| !t.is_empty());
        (text, changed)
    }

    /// How long until the next line starts.
    fn until_next(&self, pos_secs: f64) -> Option<Duration> {
        let next = self.index_at(pos_secs).map_or(0, |i| i + 1);
        let (start, _) = self.lines.get(next)?;
        Some(Duration::from_secs_f64((*start as f64 / 1000.0 - pos_secs).max(0.05)))
    }
}

/// The synced lines of a track from the lyrics cache or the providers; empty when it has none,
/// only plain text, or is an instrumental.
#[cfg(target_os = "ios")]
async fn fetch_synced_lyrics(
    app: &AppHandle,
    video_id: String,
    title: String,
    artists: String,
    album: Option<String>,
    duration: Option<f64>,
) -> Vec<(u64, String)> {
    let Some(state) = app.try_state::<Arc<AppState>>() else { return Vec::new() };
    let req = crate::lyrics::LyricsRequest { video_id, title, artists, album, duration, searched: false };
    let Ok(Some(l)) = crate::lyrics::get_lyrics(&state, req, None).await else { return Vec::new() };
    if !l.synced || l.instrumental {
        return Vec::new();
    }
    let mut lines: Vec<(u64, String)> = l
        .lines
        .into_iter()
        .filter_map(|line| Some(((line.time_ms? as i64 + l.offset_ms).max(0) as u64, line.text)))
        .collect();
    lines.sort_by_key(|(t, _)| *t);
    lines
}

#[cfg(target_os = "ios")]
fn spawn_lyrics_fetch(
    app: &AppHandle,
    tx: &Sender<MediaUpdate>,
    video_id: &str,
    title: &str,
    artist: &str,
    album: &Option<String>,
    duration: Option<f64>,
) {
    let (app, tx) = (app.clone(), tx.clone());
    let (vid, t, a, al) = (video_id.to_owned(), title.to_owned(), artist.to_owned(), album.clone());
    tauri::async_runtime::spawn(async move {
        let lines = fetch_synced_lyrics(&app, vid.clone(), t, a, al, duration).await;
        let _ = tx.send(MediaUpdate::Lyrics { video_id: vid, lines });
    });
}

#[cfg(target_os = "ios")]
fn lyrics_setting_on(app: &AppHandle) -> bool {
    app.try_state::<Arc<AppState>>()
        .and_then(|s| s.db.get_setting("lyrics_in_now_playing"))
        .as_deref()
        == Some("true")
}

#[cfg(target_os = "ios")]
static IOS_APP: OnceLock<AppHandle> = OnceLock::new();

/// A widget button press. Codes match `RemoteCommand` in WidgetCommands.swift.
#[cfg(target_os = "ios")]
extern "C" fn widget_command(code: i32) {
    let Some(app) = IOS_APP.get() else { return };
    let cmd = match code {
        0 => IosCmd::Toggle,
        1 => IosCmd::Play,
        2 => IosCmd::Pause,
        3 => IosCmd::Next,
        4 => IosCmd::Prev,
        5 => IosCmd::Shuffle,
        6 => IosCmd::Repeat,
        7 => IosCmd::SeekBy(-15.0),
        8 => IosCmd::SeekBy(15.0),
        _ => return,
    };
    tracing::info!(code, "widget command received");
    ios_command(app, cmd);
}

/// Mirror the now-playing state into the App Group for the widget extension and the Live
/// Activity. `art` carries the cover bytes only on the publish right after they arrived; the
/// bridge rewrites the artwork file just then.
#[cfg(target_os = "ios")]
#[allow(clippy::too_many_arguments)]
fn publish_widget(
    title: &str,
    artist: &str,
    album: &Option<String>,
    duration: Option<f64>,
    position: f64,
    playing: bool,
    art: Option<&Vec<u8>>,
) {
    if title.is_empty() {
        return;
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0);
    // Field names are the NowPlayingSnapshot Codable keys (Sources/Shared/NowPlayingSnapshot.swift).
    let json = serde_json::json!({
        "title": title,
        "artist": artist,
        "album": album,
        "duration": duration.unwrap_or(0.0),
        "position": position.max(0.0),
        "playing": playing,
        "updatedAt": now,
    })
    .to_string();
    let Ok(c) = std::ffi::CString::new(json) else { return };
    let (ptr, len) = art.map(|b| (b.as_ptr(), b.len())).unwrap_or((std::ptr::null(), 0));
    unsafe { remuzik_widget_publish(c.as_ptr(), ptr, len) };
}

#[cfg(target_os = "ios")]
enum IosCmd {
    Play,
    Pause,
    Toggle,
    Next,
    Prev,
    Seek(f64),
    /// Relative seek in seconds (the widgets' ±15 s buttons).
    SeekBy(f64),
    Shuffle,
    Repeat,
}

#[cfg(target_os = "ios")]
fn ios_command(app: &AppHandle, cmd: IosCmd) {
    let name = match &cmd {
        IosCmd::Play => "play",
        IosCmd::Pause => "pause",
        IosCmd::Toggle => "toggle",
        IosCmd::Next => "next",
        IosCmd::Prev => "prev",
        IosCmd::Seek(_) | IosCmd::SeekBy(_) => "seek",
        IosCmd::Shuffle => "shuffle",
        IosCmd::Repeat => "repeat",
    };
    tracing::info!(cmd = name, "remote command received");
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let Some(state) = app.try_state::<Arc<AppState>>() else { return };
        let state = state.inner().clone();
        match cmd {
            IosCmd::Play => state.resume().await,
            IosCmd::Toggle => state.resume_or_toggle().await,
            IosCmd::Pause => {
                let _ = state.player.pause();
            }
            IosCmd::Next => state.next_in_queue().await,
            IosCmd::Prev => state.prev_in_queue().await,
            IosCmd::Seek(secs) => {
                let _ = state.player.seek(secs * state.player.speed());
            }
            IosCmd::SeekBy(delta) => {
                let to = (live_position() + delta).max(0.0);
                let _ = state.player.seek(to * state.player.speed());
            }
            IosCmd::Shuffle => {
                state.toggle_shuffle().await;
                publish_modes(&app);
            }
            IosCmd::Repeat => {
                state.cycle_repeat().await;
                publish_modes(&app);
            }
        }
    });
}

#[cfg(target_os = "ios")]
fn run_ios(app: AppHandle, rx: std::sync::mpsc::Receiver<MediaUpdate>, self_tx: Sender<MediaUpdate>) {
    use std::ptr::NonNull;

    use block2::RcBlock;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2_foundation::{NSMutableDictionary, NSNumber, NSString};
    use objc2_media_player::{
        MPChangePlaybackPositionCommandEvent, MPMediaItemPropertyAlbumTitle,
        MPMediaItemPropertyArtist, MPMediaItemPropertyArtwork, MPMediaItemPropertyPlaybackDuration,
        MPMediaItemPropertyTitle, MPNowPlayingInfoCenter, MPNowPlayingInfoPropertyDefaultPlaybackRate,
        MPNowPlayingInfoPropertyElapsedPlaybackTime, MPNowPlayingInfoPropertyMediaType,
        MPNowPlayingInfoPropertyPlaybackRate, MPNowPlayingPlaybackState, MPRemoteCommand,
        MPRemoteCommandCenter, MPRemoteCommandEvent, MPRemoteCommandHandlerStatus,
    };

    // Targets must outlive the handlers they registered.
    let mut _targets: Vec<Retained<AnyObject>> = Vec::new();
    unsafe {
        let center = MPRemoteCommandCenter::sharedCommandCenter();
        let mut add = |cmd: &MPRemoteCommand, which: fn() -> IosCmd| {
            cmd.setEnabled(true);
            let app = app.clone();
            let block = RcBlock::new(move |_e: NonNull<MPRemoteCommandEvent>| {
                ios_command(&app, which());
                MPRemoteCommandHandlerStatus::Success
            });
            _targets.push(cmd.addTargetWithHandler(&block));
        };
        add(&center.playCommand(), || IosCmd::Play);
        add(&center.pauseCommand(), || IosCmd::Pause);
        add(&center.togglePlayPauseCommand(), || IosCmd::Toggle);
        add(&center.nextTrackCommand(), || IosCmd::Next);
        add(&center.previousTrackCommand(), || IosCmd::Prev);

        let scrub = center.changePlaybackPositionCommand();
        scrub.setEnabled(true);
        let scrub_app = app.clone();
        let block = RcBlock::new(move |e: NonNull<MPRemoteCommandEvent>| {
            let ev = e.cast::<MPChangePlaybackPositionCommandEvent>();
            let secs = ev.as_ref().positionTime();
            ios_command(&scrub_app, IosCmd::Seek(secs));
            MPRemoteCommandHandlerStatus::Success
        });
        _targets.push(scrub.addTargetWithHandler(&block));
    }
    tracing::info!("iOS remote commands attached");

    let _ = IOS_APP.set(app.clone());
    unsafe { remuzik_widget_set_command_handler(widget_command) };

    let mut title = String::new();
    let mut artist = String::new();
    let mut album: Option<String> = None;
    let mut cover: Option<String> = None;
    let mut art: Option<Retained<AnyObject>> = None;
    let mut art_bytes: Option<Vec<u8>> = None;
    let mut art_dirty = false;
    let mut duration: Option<f64> = None;
    // When `duration` arrived: the player reports it once per item, and it can land just BEFORE the
    // metadata of the same track (resolve -> load -> duration, while `now-playing` is emitted
    // after). Wiping it then left Control Center with no length for the whole song.
    let mut duration_at: Option<std::time::Instant> = None;
    let mut position = 0.0_f64;
    let mut playing = false;
    let mut video_id = String::new();
    // "Lyrics on the lock screen": the current line replaces the artist in Now Playing only; the
    // widgets keep the real artist.
    let mut timeline = LineTimeline::default();
    let mut lyrics_on = lyrics_setting_on(&app);
    let mut lyrics_for = String::new(); // the track `timeline` was asked for
    let mut position_at = std::time::Instant::now();
    let mut last_heal = std::time::Instant::now();

    // Builds an MPMediaItemArtwork from encoded image bytes (via UIImage, by message sends so no
    // UIKit crate is needed).
    fn make_artwork(bytes: &[u8]) -> Option<Retained<AnyObject>> {
        use objc2::runtime::AnyClass;
        use objc2::{msg_send, AnyThread};
        use objc2_core_foundation::CGSize;
        use objc2_foundation::NSData;
        unsafe {
            let data = NSData::with_bytes(bytes);
            let ui_image_class = AnyClass::get(c"UIImage")?;
            let image: Option<Retained<AnyObject>> =
                msg_send![ui_image_class, imageWithData: &*data];
            let image = image?;
            let size: CGSize = msg_send![&*image, size];
            let art_class = AnyClass::get(c"MPMediaItemArtwork")?;
            let alloc: *mut AnyObject = msg_send![art_class, alloc];
            let held = image.clone();
            let block = block2::RcBlock::new(move |_s: CGSize| -> std::ptr::NonNull<AnyObject> {
                std::ptr::NonNull::from(&*held)
            });
            let art: *mut AnyObject = msg_send![
                alloc,
                initWithBoundsSize: size,
                requestHandler: &*block
            ];
            Retained::from_raw(art)
        }
    }

    // Capture-free, so it can run inside the main-thread closure below.
    let push_inner = |title: &str,
                artist: &str,
                album: &Option<String>,
                art: &Option<Retained<AnyObject>>,
                duration: Option<f64>,
                position: f64,
                playing: bool| unsafe {
        let dict = NSMutableDictionary::<NSString, AnyObject>::new();
        let put_str = |dict: &NSMutableDictionary<NSString, AnyObject>, key: &NSString, v: &str| {
            let v = NSString::from_str(v);
            dict.insert(key, &*Retained::cast_unchecked::<AnyObject>(v));
        };
        let put_num = |dict: &NSMutableDictionary<NSString, AnyObject>, key: &NSString, v: f64| {
            let n = NSNumber::new_f64(v);
            dict.insert(key, &*Retained::cast_unchecked::<AnyObject>(n));
        };
        put_str(&dict, MPMediaItemPropertyTitle, title);
        put_str(&dict, MPMediaItemPropertyArtist, artist);
        if let Some(al) = album {
            put_str(&dict, MPMediaItemPropertyAlbumTitle, al);
        }
        if let Some(a) = art {
            dict.insert(MPMediaItemPropertyArtwork, &**a);
        }
        if let Some(d) = duration {
            put_num(&dict, MPMediaItemPropertyPlaybackDuration, d);
        }
        put_num(&dict, MPNowPlayingInfoPropertyElapsedPlaybackTime, position.max(0.0));
        put_num(&dict, MPNowPlayingInfoPropertyPlaybackRate, if playing { 1.0 } else { 0.0 });
        put_num(&dict, MPNowPlayingInfoPropertyDefaultPlaybackRate, 1.0);
        put_num(&dict, MPNowPlayingInfoPropertyMediaType, 1.0); // MPNowPlayingInfoMediaTypeAudio
        let center = MPNowPlayingInfoCenter::defaultCenter();
        center.setNowPlayingInfo(Some(&*dict));
        center.setPlaybackState(if playing {
            MPNowPlayingPlaybackState::Playing
        } else {
            MPNowPlayingPlaybackState::Paused
        });
    };

    // MPNowPlayingInfoCenter belongs to the main thread: from this worker thread iOS drops updates
    // made while the app is in the background (Control Center keeps the previous song). The artwork
    // object is only ever touched on the main thread once it is handed over.
    struct SendArt(Option<Retained<AnyObject>>);
    // SAFETY: a retained UIKit image/artwork handle; only used on the main thread after the hop.
    unsafe impl Send for SendArt {}
    let push = |title: &str,
                artist: &str,
                album: &Option<String>,
                art: &Option<Retained<AnyObject>>,
                duration: Option<f64>,
                position: f64,
                playing: bool| {
        tracing::debug!(playing, position, "now playing: push queued");
        let (title, artist, album) = (title.to_owned(), artist.to_owned(), album.clone());
        let art = SendArt(art.clone());
        if let Err(e) = app.run_on_main_thread(move || {
            let art = art;
            push_inner(&title, &artist, &album, &art.0, duration, position, playing);
            tracing::debug!(playing, position, "now playing: applied on main thread");
        }) {
            tracing::warn!(error = %e, "now playing: main-thread hop failed");
        }
    };

    loop {
        // A dropped or stale update (background, a session that was not ready yet) heals itself:
        // every few seconds the current state is written again.
        let live = |position: f64, at: std::time::Instant, playing: bool| {
            if playing { position + at.elapsed().as_secs_f64() } else { position }
        };
        let heal_in = std::time::Duration::from_secs(5).saturating_sub(last_heal.elapsed());
        let wait = match (lyrics_on && playing, timeline.until_next(live(position, position_at, playing))) {
            (true, Some(next)) => heal_in.min(next),
            _ => heal_in,
        };
        let update = match rx.recv_timeout(wait) {
            Ok(u) => u,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                if title.is_empty() {
                    continue;
                }
                let heal = last_heal.elapsed() >= std::time::Duration::from_secs(5);
                if heal {
                    last_heal = std::time::Instant::now();
                    let on = lyrics_setting_on(&app);
                    if on != lyrics_on {
                        lyrics_on = on;
                        timeline.sent = None; // show the artist again, or the line, now
                    }
                    if lyrics_on && lyrics_for != video_id && !video_id.is_empty() {
                        lyrics_for = video_id.clone();
                        spawn_lyrics_fetch(&app, &self_tx, &video_id, &title, &artist, &album, duration);
                    }
                }
                let (line, changed) = timeline.at(live(position, position_at, playing));
                let shown = if lyrics_on { line.unwrap_or_else(|| artist.clone()) } else { artist.clone() };
                if heal || (lyrics_on && changed) || (!lyrics_on && timeline.sent.is_none()) {
                    push(&title, &shown, &album, &art, duration, position, playing);
                }
                if heal {
                    publish_widget(&title, &artist, &album, duration, position, playing, None);
                }
                continue;
            }
            Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
        };
        match update {
            MediaUpdate::Metadata { video_id: vid, title: t, artist: a, album: al, cover: c } => {
                title = t;
                artist = a;
                album = al;
                video_id = vid;
                timeline = LineTimeline::default();
                lyrics_on = lyrics_setting_on(&app);
                lyrics_for.clear();
                position_at = std::time::Instant::now();
                if lyrics_on {
                    lyrics_for = video_id.clone();
                    spawn_lyrics_fetch(&app, &self_tx, &video_id, &title, &artist, &album, duration);
                }
                publish_modes(&app);
                if !duration_at.is_some_and(|t| t.elapsed() < std::time::Duration::from_secs(5)) {
                    duration = None;
                }
                position = 0.0;
                art = None;
                art_bytes = None;
                cover = c.clone();
                if let Some(url) = c {
                    let tx = self_tx.clone();
                    tauri::async_runtime::spawn(async move {
                        // Local/downloaded tracks carry a file path or file:// URL.
                        if !url.starts_with("http") {
                            let path = url.strip_prefix("file://").unwrap_or(&url).to_owned();
                            match tokio::fs::read(&path).await {
                                Ok(bytes) => {
                                    let _ = tx.send(MediaUpdate::Artwork { url, bytes });
                                }
                                Err(e) => tracing::warn!(%path, error = %e, "now playing: cover read failed"),
                            }
                            return;
                        }
                        // The lock screen is the only place a failed cover is visible, so retry a
                        // flaky network (a track change right after unlocking, a radio waking up).
                        for attempt in 0..3u32 {
                            let got = async {
                                let resp = crate::http::client().get(&url).send().await?;
                                resp.error_for_status()?.bytes().await
                            }
                            .await;
                            match got {
                                Ok(b) => {
                                    let _ = tx.send(MediaUpdate::Artwork { url, bytes: b.to_vec() });
                                    return;
                                }
                                Err(e) => {
                                    tracing::warn!(attempt, error = %e, "now playing: cover fetch failed");
                                    tokio::time::sleep(std::time::Duration::from_secs(1 << attempt)).await;
                                }
                            }
                        }
                    });
                }
            }
            MediaUpdate::Album(al) => album = Some(al),
            MediaUpdate::Duration(secs) => {
                duration = Some(secs);
                duration_at = Some(std::time::Instant::now());
            }
            MediaUpdate::Playback { playing: p, pos } => {
                tracing::debug!(playing = p, pos, "now playing: playback update");
                playing = p;
                position = pos;
                position_at = std::time::Instant::now();
                *LIVE_POS.lock().unwrap() = Some((pos, position_at, playing));
            }
            MediaUpdate::Lyrics { video_id: vid, lines } => {
                if vid != video_id {
                    continue; // the track changed while the lyrics were loading
                }
                timeline = LineTimeline { lines, sent: None };
            }
            MediaUpdate::Artwork { url, bytes } => {
                if cover.as_deref() != Some(url.as_str()) {
                    continue; // the track changed while this was downloading
                }
                art = make_artwork(&bytes);
                if art.is_none() {
                    tracing::warn!("now playing: cover bytes are not a decodable image");
                }
                art_bytes = Some(bytes);
                art_dirty = true;
            }
            MediaUpdate::Volume(_) => continue,
        }
        last_heal = std::time::Instant::now();
        let (line, _) = timeline.at(live(position, position_at, playing));
        let shown = if lyrics_on { line.unwrap_or_else(|| artist.clone()) } else { artist.clone() };
        push(&title, &shown, &album, &art, duration, position, playing);
        // The cover bytes ride along once, on the publish right after they arrived.
        let art_now = if art_dirty { art_bytes.as_ref() } else { None };
        publish_widget(&title, &artist, &album, duration, position, playing, art_now);
        art_dirty = false;
    }
}

#[cfg(desktop)]
fn spawn_desktop(app: AppHandle) -> Option<MediaHandle> {
    let (tx, rx) = channel::<MediaUpdate>();
    let spawned =
        std::thread::Builder::new().name("media-controls".into()).spawn(move || run(app, rx));
    match spawned {
        Ok(_) => Some(MediaHandle { tx }),
        Err(e) => {
            tracing::warn!(error = %e, "media-controls thread spawn failed");
            None
        }
    }
}

// `duration` is reset per track in the Metadata arm; the lint can't see the loop's later reads.
#[allow(unused_assignments)]
#[cfg(desktop)]
fn run(app: AppHandle, rx: std::sync::mpsc::Receiver<MediaUpdate>) {
    // On Windows SMTC needs the main window handle; Linux/macOS ignore it.
    #[cfg(target_os = "windows")]
    let hwnd = app.get_webview_window("main").and_then(|w| w.hwnd().ok()).map(|h| {
        tracing::info!("Found main window HWND: {:?}", h.0);
        h.0 as *mut std::ffi::c_void
    });
    #[cfg(target_os = "windows")]
    if hwnd.is_none() {
        tracing::warn!(
            "No main window HWND found, skipping media controls on Windows to prevent panic"
        );
        return;
    }
    #[cfg(not(target_os = "windows"))]
    let hwnd = None;

    let config = PlatformConfig {
        dbus_name: "remuzik",
        display_name: crate::brand::APP_NAME,
        hwnd,
    };
    let mut controls = match MediaControls::new(config) {
        Ok(c) => c,
        Err(e) => {
            tracing::warn!(error = ?e, "OS media controls unavailable — skipping (context/16)");
            return;
        }
    };
    let cb_app = app.clone();
    if let Err(e) = controls.attach(move |event| handle_event(&cb_app, event)) {
        tracing::warn!(error = ?e, "media controls attach failed");
        return;
    }
    tracing::info!("OS media controls attached");

    // Owner-thread-local mirror of what the OS should show; rebuilt on each change.
    let mut title = String::new();
    let mut artist = String::new();
    let mut album: Option<String> = None;
    let mut cover: Option<String> = None;
    let mut duration: Option<f64> = None;
    #[cfg(target_os = "linux")]
    let mut volume: Option<i64> = None;

    // `recv` blocks until the sender drops (app shutdown), keeping `controls` alive.
    while let Ok(update) = rx.recv() {
        match update {
            MediaUpdate::Metadata { title: t, artist: a, album: al, cover: c, .. } => {
                title = t;
                artist = a;
                album = al;
                cover = c;
                duration = None; // new track — length not known until mpv reports it
                apply_metadata(&mut controls, &title, &artist, &album, &cover, duration);
            }
            MediaUpdate::Album(al) => {
                album = Some(al);
                apply_metadata(&mut controls, &title, &artist, &album, &cover, duration);
            }
            MediaUpdate::Duration(secs) => {
                duration = Some(secs);
                apply_metadata(&mut controls, &title, &artist, &album, &cover, duration);
            }
            MediaUpdate::Playback { playing, pos } => {
                let progress = Some(MediaPosition(Duration::from_secs_f64(pos.max(0.0))));
                let state = if playing {
                    MediaPlayback::Playing { progress }
                } else {
                    MediaPlayback::Paused { progress }
                };
                let _ = controls.set_playback(state);
            }
            // MPRIS only: SMTC and NowPlaying have no per-app volume. Skipped when unchanged, as
            // every push is a D-Bus broadcast and a slider release repeats the drag's last value.
            #[cfg(target_os = "linux")]
            MediaUpdate::Volume(v) => {
                if volume != Some(v) {
                    volume = Some(v);
                    let _ = controls.set_volume(v as f64 / 100.0);
                }
            }
            #[cfg(not(target_os = "linux"))]
            MediaUpdate::Volume(_) => {}
        }
    }
}

#[cfg(desktop)]
fn apply_metadata(
    controls: &mut MediaControls,
    title: &str,
    artist: &str,
    album: &Option<String>,
    cover: &Option<String>,
    duration: Option<f64>,
) {
    let _ = controls.set_metadata(MediaMetadata {
        title: Some(title),
        artist: Some(artist),
        album: album.as_deref(),
        cover_url: cover.as_deref(),
        duration: duration.map(Duration::from_secs_f64),
    });
}

/// Request a cover big enough for a media widget or Discord card: stored thumbs are usually
/// row-sized (120px), which looks pixelated anywhere larger (#360). Mirrors `ui/src/lib/thumb.ts`:
/// only googleusercontent-style URLs carry their size in the URL; i.ytimg path-variant thumbs and
/// local `file://` covers pass through unchanged (other sizes can 404). 512 is the size Discord has
/// always requested, so it is known to be served.
pub(crate) fn cover_url(url: &str) -> String {
    static WH: OnceLock<regex::Regex> = OnceLock::new();
    static S: OnceLock<regex::Regex> = OnceLock::new();
    let wh = WH.get_or_init(|| regex::Regex::new(r"=w\d+-h\d+").expect("static regex"));
    let s = S.get_or_init(|| regex::Regex::new(r"=s\d+").expect("static regex"));
    if wh.is_match(url) {
        wh.replace(url, "=w512-h512").into_owned()
    } else if s.is_match(url) {
        s.replace(url, "=s512").into_owned()
    } else {
        url.to_owned()
    }
}

/// Route an OS control press into the same [`AppState`] methods the UI commands use. Runs the
/// async work on the Tauri runtime (the callback fires on souvlaki's own thread, and on Windows
/// also on the UI thread via the taskbar toolbar).
#[cfg(desktop)]
pub(crate) fn handle_event(app: &AppHandle, event: MediaControlEvent) {
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let Some(state) = app.try_state::<Arc<AppState>>() else { return };
        let state = state.inner().clone();
        match event {
            MediaControlEvent::Play => state.resume().await,
            MediaControlEvent::Toggle => state.resume_or_toggle().await,
            MediaControlEvent::Pause | MediaControlEvent::Stop => {
                let _ = state.player.pause();
            }
            // GNOME's panel media widget calls MPRIS Raise when the entry itself is clicked.
            MediaControlEvent::Raise => crate::tray::show_main(&app),
            MediaControlEvent::Next => state.next_in_queue().await,
            MediaControlEvent::Previous => state.prev_in_queue().await,
            MediaControlEvent::SetPosition(MediaPosition(pos)) => {
                let _ = state.player.seek(pos.as_secs_f64() * state.player.speed());
            }
            MediaControlEvent::SeekBy(dir, by) => {
                let delta = if matches!(dir, SeekDirection::Forward) {
                    by.as_secs_f64()
                } else {
                    -by.as_secs_f64()
                };
                let delta = delta * state.player.speed();
                let _ = state.player.seek((state.current_position() + delta).max(0.0));
            }
            MediaControlEvent::Seek(dir) => {
                let delta = if matches!(dir, SeekDirection::Forward) { 10.0 } else { -10.0 };
                let delta = delta * state.player.speed();
                let _ = state.player.seek((state.current_position() + delta).max(0.0));
            }
            // An MPRIS widget or KDE Connect (#220). Same path as a volume hotkey, which also
            // pushes the new level back: without that the widget snaps to the old one.
            MediaControlEvent::SetVolume(v) => {
                crate::hotkeys::change_volume(&state, &app, |_| (v * 100.0).round() as i64)
            }
            _ => {}
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_timeline_uses_listening_seconds() {
        let (tx, rx) = channel();
        let media = MediaHandle { tx };
        for (speed, expected_duration, expected_pos) in
            [(0.5, 480.0, 120.0), (1.0, 240.0, 60.0), (1.25, 192.0, 48.0), (2.0, 120.0, 30.0)]
        {
            media.set_duration(240.0, speed);
            let MediaUpdate::Duration(duration) = rx.recv().unwrap() else { panic!() };
            assert_eq!(duration, expected_duration);
            for playing in [true, false] {
                media.set_playback(playing, 60.0, speed);
                let MediaUpdate::Playback { playing: sent_playing, pos } = rx.recv().unwrap()
                else {
                    panic!()
                };
                assert_eq!(sent_playing, playing);
                assert_eq!(pos, expected_pos);
            }
        }
    }
}
