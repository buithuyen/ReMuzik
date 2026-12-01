//! AVFoundation player backend for iOS. Same public surface as the libmpv desktop backend;
//! YouTube-agnostic: takes a fully-resolved URL + headers, never a videoId.

use std::collections::HashMap;
use std::ffi::c_void;
use std::path::Path;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use block2::RcBlock;
use dispatch2::run_on_main;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, ProtocolObject};
use objc2::MainThreadMarker;
use objc2_av_foundation::{
    AVPlayerActionAtItemEnd, AVPlayerItem, AVPlayerItemDidPlayToEndTimeNotification,
    AVPlayerItemFailedToPlayToEndTimeErrorKey, AVPlayerItemFailedToPlayToEndTimeNotification,
    AVPlayerItemStatus, AVPlayerTimeControlStatus, AVQueuePlayer, AVURLAsset,
    AVURLAssetHTTPUserAgentKey,
};
use objc2_avf_audio::{
    AVAudioSession, AVAudioSessionCategoryPlayback, AVAudioSessionInterruptionNotification,
    AVAudioSessionInterruptionOptionKey, AVAudioSessionInterruptionTypeKey,
    AVAudioSessionRouteChangeNotification, AVAudioSessionRouteChangeReasonKey,
};
use objc2_core_media::CMTime;
use objc2_foundation::{
    ns_string, NSDictionary, NSError, NSMutableDictionary, NSNotification, NSNotificationCenter,
    NSNumber, NSObjectProtocol, NSString, NSURL,
};
use tokio::sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("player: {0}")]
    Player(String),
    /// Pitch / tempo stretch aren't available without rubberband; kept for API parity with desktop.
    #[error("Tempo and pitch adjustment aren't available in this build")]
    NoPitchFilter,
    #[error("Reverb isn't available: {0}")]
    Reverb(String),
    #[error("Invalid playback effect values")]
    InvalidParams,
}

/// Events pumped from AVFoundation observers. Same variants as the desktop player surface.
#[derive(Debug, Clone)]
pub enum PlayerEvent {
    Position(f64),
    Duration(f64),
    Playing(bool),
    Paused(bool),
    TrackEnded,
    Looped,
    TrackFailed(String),
    AudioDeviceLost,
    LookaheadFailed(String),
    VideoFailed(String),
    Error(String),
}

/// Session reverb controls. Dry and wet are independent signal levels, not a crossfade.
#[derive(Debug, Clone, Copy, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Reverb {
    pub enabled: bool,
    pub preset: u8, // 1..=6: small/medium/large room, medium/large hall, plate.
    pub dry: u8,
    pub wet: u8,
    pub decay: f64,      // Nominal RT60, seconds.
    pub pre_delay: u16,  // Additional delay of the wet signal, milliseconds.
    pub damping: u16,    // Wet high-cut frequency, Hz.
    pub reflections: u8, // Level of the IR's first 80 ms, relative to its later tail.
}

impl Default for Reverb {
    fn default() -> Self {
        Self {
            enabled: false,
            preset: 3,
            dry: 100,
            wet: 25,
            decay: 1.1,
            pre_delay: 0,
            damping: 8000,
            reflections: 100,
        }
    }
}

/// Undocumented but widely-used AVURLAsset option for arbitrary HTTP headers.
fn http_header_fields_key() -> &'static NSString {
    ns_string!("AVURLAssetHTTPHeaderFieldsKey")
}

/// Display connection stub (Linux native video only).
pub enum GlDisplay {
    X11(*const c_void),
    Wayland(*const c_void),
}

/// See [`Player::video_thumbnail`].
pub struct Thumbnail {
    pub pts: f64,
    pub width: usize,
    pub height: usize,
    pub rgba: Vec<u8>,
}

/// Music-video GL renderer stub; iOS has no nativevideo path.
pub struct VideoRenderer;

impl VideoRenderer {
    pub fn ensure_contexts(&mut self) -> Result<(), Error> {
        Ok(())
    }

    pub fn render(&mut self, _fbo: i32, _width: i32, _height: i32) -> Result<(), Error> {
        Ok(())
    }
}

/// Decode-to-WAV needs libmpv; unavailable on iOS.
pub fn decode_to_wav(
    _input: &str,
    _out_wav: &Path,
    _headers: &HashMap<String, String>,
    _cancel: &AtomicBool,
    _max_secs: Option<f64>,
) -> anyhow::Result<()> {
    Err(anyhow::anyhow!("not available on iOS"))
}

#[derive(Clone, Copy)]
struct AudioFilters {
    gain_db: Option<f64>,
    speed: f64,
    semitones: i32,
    reverb: Reverb,
}

/// AVFoundation objects are main-thread-only; every access goes through [`on_main`].
struct AvHandle {
    player: Retained<AVQueuePlayer>,
    time_observer: Option<Retained<AnyObject>>,
    end_observer: Option<Retained<ProtocolObject<dyn NSObjectProtocol>>>,
    fail_observer: Option<Retained<ProtocolObject<dyn NSObjectProtocol>>>,
}

// SAFETY: touched only via `on_main` (or while already holding the main-thread contract).
unsafe impl Send for AvHandle {}
unsafe impl Sync for AvHandle {}

struct Shared {
    av: Mutex<AvHandle>,
    tx: UnboundedSender<PlayerEvent>,
    volume: AtomicI64,
    speed_bits: AtomicU64,
    crossfade_ms: AtomicU64,
    loop_file: AtomicBool,
    paused: AtomicBool,
    want_playing: AtomicBool,
    live: AtomicBool,
    last_playing: AtomicBool,
    last_paused: AtomicBool,
    duration_emitted: AtomicBool,
    failed_for_item: AtomicBool,
    /// The playing track's true length when the caller knows it (see `Player::set_end_hint`).
    end_hint: Mutex<Option<f64>>,
    /// Id of the item `forwardPlaybackEndTime` was already applied to.
    end_applied: AtomicUsize,
    af: Mutex<AudioFilters>,
    path: Mutex<Option<String>>,
    headers: Mutex<HashMap<String, String>>,
    pending_seek: Mutex<Option<f64>>,
    /// Since when the item has been wanted-but-not-playing (watchdog, see `tick`).
    stall_since: Mutex<Option<std::time::Instant>>,
    /// Identity of the item `tick` last saw as current, and whether that item's end was announced.
    /// AVQueuePlayer advances into the queued item by itself; if the end notification for the
    /// previous one never reaches us, the audio moves on while the app still shows the old track.
    seen_item: AtomicUsize,
    end_announced: AtomicBool,
    /// Set when the current item changed without an end notification yet; if none arrives within a
    /// grace period the advance is announced from `tick` (see `seen_item`).
    adv_pending: Mutex<Option<std::time::Instant>>,
}

pub struct Player {
    shared: Arc<Shared>,
    events: Option<UnboundedReceiver<PlayerEvent>>,
}

fn on_main<R: Send>(f: impl FnOnce(MainThreadMarker) -> R + Send) -> R {
    run_on_main(f)
}

/// `Retained<AVQueuePlayer>` is `!Send` (MainThreadOnly); we only touch it on the main thread.
struct SendPlayer(Retained<AVQueuePlayer>);
// SAFETY: value only used after hopping back onto the main thread via `on_main`.
unsafe impl Send for SendPlayer {}

fn configure_audio_session() -> Result<(), Error> {
    let session = unsafe { AVAudioSession::sharedInstance() };
    let category = unsafe { AVAudioSessionCategoryPlayback }
        .ok_or_else(|| Error::Player("AVAudioSessionCategoryPlayback missing".into()))?;
    unsafe { session.setCategory_error(category) }
        .map_err(|e| Error::Player(format!("AVAudioSession category: {e}")))?;
    unsafe { session.setActive_error(true) }
        .map_err(|e| Error::Player(format!("AVAudioSession activate: {e}")))?;
    Ok(())
}

/// (Re)activate the audio session. It is configured once at launch, but iOS deactivates it behind
/// our back: an interruption that never delivers "ended", another app taking the audio, the media
/// services daemon restarting. A `setRate` on an inactive session leaves the player silent while
/// the UI reads "playing", so every load and resume re-asserts it. Cheap when already active.
fn ensure_session_active() {
    if let Err(e) = configure_audio_session() {
        tracing::warn!(error = %e, "audio session could not be activated");
    }
}

/// Perceptual 0–100 → linear 0.0–1.0, matching desktop's 60 dB curve then mapped into AVPlayer.
fn perceptual_volume(percent: i64) -> f32 {
    if percent <= 0 {
        return 0.0;
    }
    let mpv = 100.0 * 10f64.powf(-(1.0 - percent.min(100) as f64 / 100.0).powf(1.5));
    (mpv / 100.0).clamp(0.0, 1.0) as f32
}

fn effective_volume(slider: i64, gain_db: Option<f64>) -> f32 {
    let base = perceptual_volume(slider);
    // Gain is approximate: scale linear volume by 10^(dB/20). No lavfi volume filter on iOS.
    let g = gain_db.unwrap_or(0.0);
    if !g.is_finite() {
        return base;
    }
    (base as f64 * 10f64.powf(g / 20.0)).clamp(0.0, 1.0) as f32
}

fn make_item(
    mtm: MainThreadMarker,
    url: &str,
    headers: &HashMap<String, String>,
) -> Result<Retained<AVPlayerItem>, Error> {
    let ns_url = NSURL::URLWithString(&NSString::from_str(url))
        .ok_or_else(|| Error::Player(format!("invalid URL: {url}")))?;

    let options = NSMutableDictionary::<NSString, AnyObject>::new();
    let header_dict = NSMutableDictionary::<NSString, NSString>::new();
    for (k, v) in headers {
        if k.eq_ignore_ascii_case("user-agent") {
            unsafe {
                options.insert(AVURLAssetHTTPUserAgentKey, &*NSString::from_str(v));
            }
        } else {
            header_dict.insert(&*NSString::from_str(k), &*NSString::from_str(v));
        }
    }
    if header_dict.count() > 0 {
        options.insert(http_header_fields_key(), &*header_dict);
    }

    let options_ref: &NSDictionary<NSString, AnyObject> = options.as_ref();
    let asset = unsafe { AVURLAsset::URLAssetWithURL_options(&ns_url, Some(options_ref)) };
    Ok(unsafe { AVPlayerItem::playerItemWithAsset(&asset, mtm) })
}

fn apply_loop_action(player: &AVQueuePlayer, on: bool) {
    let action = if on {
        AVPlayerActionAtItemEnd::None
    } else {
        AVPlayerActionAtItemEnd::Advance
    };
    unsafe {
        player.setActionAtItemEnd(action);
    }
}

fn apply_volume(shared: &Shared) {
    let slider = shared.volume.load(Ordering::Relaxed);
    let gain = shared.af.lock().unwrap().gain_db;
    let vol = effective_volume(slider, gain);
    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        unsafe {
            av.player.setVolume(vol);
        }
    });
}

fn emit_playing(shared: &Shared, playing: bool) {
    if shared.last_playing.swap(playing, Ordering::Relaxed) != playing {
        let _ = shared.tx.send(PlayerEvent::Playing(playing));
    }
}

fn emit_paused(shared: &Shared, paused: bool) {
    if shared.last_paused.swap(paused, Ordering::Relaxed) != paused {
        let _ = shared.tx.send(PlayerEvent::Paused(paused));
    }
}

fn desired_rate(shared: &Shared) -> f32 {
    f64::from_bits(shared.speed_bits.load(Ordering::Relaxed)).max(0.01) as f32
}

impl Player {
    pub fn new(_cache_dir: &str) -> Result<Self, Error> {
        configure_audio_session()?;
        let (tx, rx) = unbounded_channel();

        let shared = Arc::new(Shared {
            av: Mutex::new(AvHandle {
                player: on_main(|mtm| {
                    SendPlayer(unsafe { AVQueuePlayer::playerWithPlayerItem(None, mtm) })
                })
                .0,
                time_observer: None,
                end_observer: None,
                fail_observer: None,
            }),
            tx,
            volume: AtomicI64::new(100),
            speed_bits: AtomicU64::new(1.0_f64.to_bits()),
            crossfade_ms: AtomicU64::new(0),
            loop_file: AtomicBool::new(false),
            paused: AtomicBool::new(false),
            want_playing: AtomicBool::new(false),
            live: AtomicBool::new(false),
            last_playing: AtomicBool::new(false),
            last_paused: AtomicBool::new(false),
            duration_emitted: AtomicBool::new(false),
            failed_for_item: AtomicBool::new(false),
            end_hint: Mutex::new(None),
            end_applied: AtomicUsize::new(0),
            af: Mutex::new(AudioFilters {
                gain_db: None,
                speed: 1.0,
                semitones: 0,
                reverb: Reverb::default(),
            }),
            path: Mutex::new(None),
            headers: Mutex::new(HashMap::new()),
            pending_seek: Mutex::new(None),
            stall_since: Mutex::new(None),
            seen_item: AtomicUsize::new(0),
            end_announced: AtomicBool::new(false),
            adv_pending: Mutex::new(None),
        });

        install_observers(shared.clone());
        apply_volume(&shared);

        Ok(Player { shared, events: Some(rx) })
    }

    pub fn take_events(&mut self) -> Option<UnboundedReceiver<PlayerEvent>> {
        self.events.take()
    }

    pub fn load(
        &self,
        url: &str,
        headers: &HashMap<String, String>,
        gain_db: Option<f64>,
        start: Option<f64>,
        live: bool,
    ) -> Result<(), Error> {
        ensure_session_active();
        INTERRUPTED_WHILE_PLAYING.store(false, Ordering::Relaxed);
        *self.shared.stall_since.lock().unwrap() = None;
        self.set_gain(gain_db)?;
        *self.shared.headers.lock().unwrap() = headers.clone();
        self.shared.live.store(live, Ordering::Relaxed);
        self.shared.duration_emitted.store(false, Ordering::Relaxed);
        self.shared.failed_for_item.store(false, Ordering::Relaxed);
        *self.shared.end_hint.lock().unwrap() = None;
        self.shared.end_applied.store(0, Ordering::Relaxed);
        *self.shared.path.lock().unwrap() = Some(url.to_owned());

        let start = start.filter(|_| !live).filter(|s| s.is_finite() && *s > 0.0);
        *self.shared.pending_seek.lock().unwrap() = start;

        let headers = headers.clone();
        let url = url.to_owned();
        let shared = self.shared.clone();
        on_main(move |mtm| -> Result<(), Error> {
            let item = make_item(mtm, &url, &headers)?;
            let av = shared.av.lock().unwrap();
            unsafe {
                av.player.removeAllItems();
                av.player.insertItem_afterItem(&item, None);
                shared.seen_item.store(item_id(&item), Ordering::Relaxed);
                shared.end_announced.store(false, Ordering::Relaxed);
                *shared.adv_pending.lock().unwrap() = None;
                apply_loop_action(&av.player, shared.loop_file.load(Ordering::Relaxed));
                shared.want_playing.store(true, Ordering::Relaxed);
                shared.paused.store(false, Ordering::Relaxed);
                av.player.setRate(desired_rate(&shared));
            }
            Ok(())
        })?;
        apply_volume(&self.shared);
        Ok(())
    }

    pub fn load_wav_stream(
        &self,
        url: &str,
        gain_db: Option<f64>,
        start: Option<f64>,
    ) -> Result<(), Error> {
        self.load(url, &HashMap::new(), gain_db, start, false)
    }

    pub fn enqueue(&self, url: &str) -> Result<(), Error> {
        let headers = self.shared.headers.lock().unwrap().clone();
        let url = url.to_owned();
        let shared = self.shared.clone();
        on_main(move |mtm| -> Result<(), Error> {
            let item = make_item(mtm, &url, &headers)?;
            let av = shared.av.lock().unwrap();
            unsafe {
                av.player.insertItem_afterItem(&item, None);
            }
            tracing::info!(id = item_id(&item), url = %url.chars().rev().take(24).collect::<String>().chars().rev().collect::<String>(), "AV enqueue");
            Ok(())
        })
    }

    pub fn set_crossfade(&self, secs: Option<f64>) {
        // Stored for API parity; iOS has no dual-deck crossfade.
        let ms = secs
            .filter(|s| s.is_finite() && *s >= 1.0)
            .map_or(0, |s| (s.min(10.0) * 1000.0) as u64);
        self.shared.crossfade_ms.store(ms, Ordering::Relaxed);
    }

    pub fn clear_playlist(&self) -> Result<(), Error> {
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            let items = unsafe { av.player.items() };
            let count = items.count();
            if count > 1 {
                for i in (1..count).rev() {
                    let item = items.objectAtIndex(i);
                    unsafe { av.player.removeItem(&item) };
                }
            }
        });
        Ok(())
    }

    pub fn stop(&self) -> Result<(), Error> {
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            unsafe {
                av.player.pause();
                av.player.removeAllItems();
            }
        });
        self.shared.want_playing.store(false, Ordering::Relaxed);
        self.shared.paused.store(false, Ordering::Relaxed);
        *self.shared.path.lock().unwrap() = None;
        *self.shared.pending_seek.lock().unwrap() = None;
        emit_playing(&self.shared, false);
        Ok(())
    }

    /// True when nothing is loaded, or the loaded item is dead (failed to load / expired URL):
    /// callers then reload the track instead of resuming an item that can never play.
    pub fn is_idle(&self) -> bool {
        on_main(|_mtm| {
            let av = self.shared.av.lock().unwrap();
            match unsafe { av.player.currentItem() } {
                None => true,
                Some(item) => unsafe { item.status() == AVPlayerItemStatus::Failed },
            }
        })
    }

    /// Tell the player how long the current track really is. AVPlayer takes a fragmented MP4's
    /// length from its header, and for YouTube's AAC streams that is twice the audio: the clock
    /// ran to 2x the song, the data ran out at 1x and the item stalled for good instead of ending,
    /// so the queue never advanced. `forwardPlaybackEndTime` makes it end where the audio does.
    pub fn set_end_hint(&self, secs: Option<f64>) {
        *self.shared.end_hint.lock().unwrap() = secs.filter(|s| s.is_finite() && *s > 1.0);
        self.shared.end_applied.store(0, Ordering::Relaxed);
    }

    pub fn is_paused(&self) -> bool {
        self.shared.paused.load(Ordering::Relaxed)
    }

    pub fn play(&self) -> Result<(), Error> {
        ensure_session_active();
        *self.shared.stall_since.lock().unwrap() = None;
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            unsafe {
                av.player.setRate(desired_rate(&shared));
            }
        });
        self.shared.want_playing.store(true, Ordering::Relaxed);
        self.shared.paused.store(false, Ordering::Relaxed);
        emit_paused(&self.shared, false);
        emit_playing(&self.shared, true);
        Ok(())
    }

    pub fn pause(&self) -> Result<(), Error> {
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            unsafe {
                av.player.pause();
            }
        });
        self.shared.want_playing.store(false, Ordering::Relaxed);
        self.shared.paused.store(true, Ordering::Relaxed);
        emit_paused(&self.shared, true);
        emit_playing(&self.shared, false);
        Ok(())
    }

    pub fn toggle(&self) -> Result<(), Error> {
        if self.shared.paused.load(Ordering::Relaxed) {
            self.play()
        } else {
            self.pause()
        }
    }

    pub fn set_loop_file(&self, on: bool) -> Result<(), Error> {
        self.shared.loop_file.store(on, Ordering::Relaxed);
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            apply_loop_action(&av.player, on);
        });
        Ok(())
    }

    pub fn seek(&self, position_secs: f64) -> Result<(), Error> {
        if self.shared.live.load(Ordering::Relaxed) {
            return Ok(());
        }
        if !position_secs.is_finite() || position_secs < 0.0 {
            return Ok(());
        }
        let shared = self.shared.clone();
        on_main(move |_mtm| {
            let av = shared.av.lock().unwrap();
            let t = unsafe { CMTime::with_seconds(position_secs, 600) };
            unsafe {
                av.player.seekToTime(t);
            }
        });
        Ok(())
    }

    pub fn set_volume(&self, volume: i64) -> Result<(), Error> {
        self.shared.volume.store(volume.clamp(0, 100), Ordering::Relaxed);
        apply_volume(&self.shared);
        Ok(())
    }

    pub fn volume(&self) -> i64 {
        self.shared.volume.load(Ordering::Relaxed)
    }

    pub fn set_http_proxy(&self, proxy: Option<&str>) -> Result<(), Error> {
        if proxy.map(|p| !p.trim().is_empty()).unwrap_or(false) {
            tracing::warn!("AVPlayer cannot take an HTTP proxy; audio will stream direct");
        }
        Ok(())
    }

    pub fn set_gain(&self, gain_db: Option<f64>) -> Result<(), Error> {
        self.shared.af.lock().unwrap().gain_db = gain_db;
        apply_volume(&self.shared);
        Ok(())
    }

    pub fn set_speed(&self, speed: f64) -> Result<(), Error> {
        let af = *self.shared.af.lock().unwrap();
        self.set_playback_params(speed, af.semitones, af.reverb)
    }

    pub fn set_pitch(&self, semitones: i32) -> Result<(), Error> {
        let af = *self.shared.af.lock().unwrap();
        self.set_playback_params(af.speed, semitones, af.reverb)
    }

    pub fn set_playback_params(
        &self,
        speed: f64,
        semitones: i32,
        reverb: Reverb,
    ) -> Result<(), Error> {
        if !speed.is_finite()
            || !(0.5..=2.0).contains(&speed)
            || !(-12..=12).contains(&semitones)
            || !(1..=6).contains(&reverb.preset)
            || reverb.dry > 100
            || reverb.wet > 100
            || reverb.reflections > 100
            || !reverb.decay.is_finite()
            || !(0.1..=10.0).contains(&reverb.decay)
            || reverb.pre_delay > 200
            || !(500..=20000).contains(&reverb.damping)
        {
            return Err(Error::InvalidParams);
        }
        if semitones != 0 || reverb.enabled {
            return Err(Error::NoPitchFilter);
        }
        {
            let mut af = self.shared.af.lock().unwrap();
            af.speed = speed;
            af.semitones = semitones;
            af.reverb = reverb;
        }
        self.shared.speed_bits.store(speed.to_bits(), Ordering::Relaxed);
        if self.shared.want_playing.load(Ordering::Relaxed)
            && !self.shared.paused.load(Ordering::Relaxed)
        {
            let shared = self.shared.clone();
            on_main(move |_mtm| {
                let av = shared.av.lock().unwrap();
                unsafe {
                    av.player.setRate(speed as f32);
                }
            });
        }
        Ok(())
    }

    pub fn speed(&self) -> f64 {
        f64::from_bits(self.shared.speed_bits.load(Ordering::Relaxed))
    }

    pub fn clock(&self) -> Option<f64> {
        on_main(|_mtm| {
            let av = self.shared.av.lock().unwrap();
            let t = unsafe { av.player.currentTime() };
            let secs = unsafe { t.seconds() };
            if secs.is_finite() && secs >= 0.0 {
                Some(secs)
            } else {
                None
            }
        })
    }

    pub fn playback_params(&self) -> (f64, i32, Reverb) {
        let af = self.shared.af.lock().unwrap();
        (af.speed, af.semitones, af.reverb)
    }

    pub fn set_video_for(&self, _audio_url: &str, _video_url: &str) {}

    pub fn current_path(&self) -> Option<String> {
        self.shared.path.lock().unwrap().clone()
    }

    pub fn set_video_visible(&self, _on: bool) {}

    pub fn set_video_window(&self, _wid: i64) -> Result<(), Error> {
        Ok(())
    }

    pub fn video_output_up(&self) -> bool {
        false
    }

    pub fn video_thumbnail(&self, _max_width: usize, _unless_at: Option<f64>) -> Option<Thumbnail> {
        None
    }

    pub fn video_renderer(
        &self,
        _get_proc_address: fn(&(), &str) -> *mut c_void,
        _display: Option<GlDisplay>,
        _wake: impl Fn() + Send + Sync + 'static,
    ) -> VideoRenderer {
        VideoRenderer
    }
}

fn install_observers(shared: Arc<Shared>) {
    let shared_pos = shared.clone();
    let shared_end = shared.clone();
    let shared_fail = shared.clone();
    let shared_int = shared.clone();
    let shared_route = shared.clone();

    on_main(move |_mtm| {
        let mut av = shared.av.lock().unwrap();

        let interval = unsafe { CMTime::with_seconds(0.25, 600) };
        let pos_block = RcBlock::new(move |_time: CMTime| {
            tick(&shared_pos);
        });
        let observer = unsafe {
            av.player
                .addPeriodicTimeObserverForInterval_queue_usingBlock(interval, None, &pos_block)
        };
        av.time_observer = Some(observer);

        let center = NSNotificationCenter::defaultCenter();

        let end_block = RcBlock::new(move |notif: NonNull<NSNotification>| {
            on_item_ended(&shared_end, unsafe { notif.as_ref() });
        });
        let end_obs = unsafe {
            center.addObserverForName_object_queue_usingBlock(
                Some(AVPlayerItemDidPlayToEndTimeNotification),
                None,
                None,
                &end_block,
            )
        };
        av.end_observer = Some(end_obs);

        let fail_block = RcBlock::new(move |notif: NonNull<NSNotification>| {
            on_item_failed(&shared_fail, unsafe { notif.as_ref() });
        });
        let fail_obs = unsafe {
            center.addObserverForName_object_queue_usingBlock(
                Some(AVPlayerItemFailedToPlayToEndTimeNotification),
                None,
                None,
                &fail_block,
            )
        };
        av.fail_observer = Some(fail_obs);

        // Phone calls, Siri, alarms: iOS pauses us, so the player state has to follow, and playback
        // resumes afterwards only when the system says so and we were playing before.
        let int_shared = shared_int;
        let int_block = RcBlock::new(move |notif: NonNull<NSNotification>| {
            on_audio_interruption(&int_shared, unsafe { notif.as_ref() });
        });
        let int_obs = unsafe {
            center.addObserverForName_object_queue_usingBlock(
                AVAudioSessionInterruptionNotification,
                None,
                None,
                &int_block,
            )
        };
        // Headphones or a Bluetooth speaker going away must pause, not blast the speaker.
        let route_shared = shared_route;
        let route_block = RcBlock::new(move |notif: NonNull<NSNotification>| {
            on_route_change(&route_shared, unsafe { notif.as_ref() });
        });
        let route_obs = unsafe {
            center.addObserverForName_object_queue_usingBlock(
                AVAudioSessionRouteChangeNotification,
                None,
                None,
                &route_block,
            )
        };
        // mediaserverd restarted: the session is gone and the player's output with it. Re-assert
        // the category; the watchdog then sees the dead item and reloads it.
        let reset_block = RcBlock::new(move |_n: NonNull<NSNotification>| {
            tracing::warn!("media services were reset, reconfiguring audio session");
            ensure_session_active();
        });
        let reset_name = NSString::from_str("AVAudioSessionMediaServicesWereResetNotification");
        let reset_obs = unsafe {
            center.addObserverForName_object_queue_usingBlock(
                Some(&reset_name),
                None,
                None,
                &reset_block,
            )
        };
        // App-lifetime observers: keep them alive without another field on AvHandle.
        std::mem::forget(reset_obs);
        std::mem::forget(int_obs);
        std::mem::forget(route_obs);
    });
}

/// Playback was running when an interruption began; consulted when it ends.
static INTERRUPTED_WHILE_PLAYING: AtomicBool = AtomicBool::new(false);

fn user_info_u(notif: &NSNotification, key: Option<&'static NSString>) -> Option<usize> {
    let key = key?;
    let info = notif.userInfo()?;
    let obj = info.objectForKey(key)?;
    obj.downcast_ref::<NSNumber>().map(|n| n.unsignedIntegerValue() as usize)
}

fn pause_shared(shared: &Shared) {
    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        unsafe {
            av.player.pause();
        }
    });
    shared.want_playing.store(false, Ordering::Relaxed);
    shared.paused.store(true, Ordering::Relaxed);
    emit_paused(shared, true);
    emit_playing(shared, false);
}

fn resume_shared(shared: &Shared) {
    ensure_session_active();
    *shared.stall_since.lock().unwrap() = None;
    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        unsafe {
            av.player.setRate(desired_rate(shared));
        }
    });
    shared.want_playing.store(true, Ordering::Relaxed);
    shared.paused.store(false, Ordering::Relaxed);
    emit_paused(shared, false);
    emit_playing(shared, true);
}

fn on_audio_interruption(shared: &Shared, notif: &NSNotification) {
    // AVAudioSessionInterruptionTypeBegan = 1, Ended = 0.
    match user_info_u(notif, unsafe { AVAudioSessionInterruptionTypeKey }) {
        Some(1) => {
            let was = shared.want_playing.load(Ordering::Relaxed)
                && !shared.paused.load(Ordering::Relaxed);
            INTERRUPTED_WHILE_PLAYING.store(was, Ordering::Relaxed);
            if was {
                pause_shared(shared);
            }
        }
        Some(0) => {
            // AVAudioSessionInterruptionOptionShouldResume = 1.
            let should = user_info_u(notif, unsafe { AVAudioSessionInterruptionOptionKey })
                .is_some_and(|o| o & 1 != 0);
            if INTERRUPTED_WHILE_PLAYING.swap(false, Ordering::Relaxed) && should {
                let session = unsafe { AVAudioSession::sharedInstance() };
                let _ = unsafe { session.setActive_error(true) };
                resume_shared(shared);
            }
        }
        _ => {}
    }
}

fn on_route_change(shared: &Shared, notif: &NSNotification) {
    // AVAudioSessionRouteChangeReasonOldDeviceUnavailable = 2.
    if user_info_u(notif, unsafe { AVAudioSessionRouteChangeReasonKey }) == Some(2)
        && !shared.paused.load(Ordering::Relaxed)
    {
        pause_shared(shared);
    }
}

fn item_id(item: &AVPlayerItem) -> usize {
    std::ptr::from_ref(item) as usize
}

#[allow(dead_code)]
fn our_item(shared: &Shared, notif: &NSNotification) -> bool {
    let Some(obj) = notif.object() else {
        return false;
    };
    let Some(ended) = obj.downcast_ref::<AVPlayerItem>() else {
        return false;
    };
    let obj_id = item_id(ended);
    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        if let Some(cur) = unsafe { av.player.currentItem() } {
            if item_id(&cur) == obj_id {
                return true;
            }
        }
        let items = unsafe { av.player.items() };
        for i in 0..items.count() {
            let item = items.objectAtIndex(i);
            if item_id(&item) == obj_id {
                return true;
            }
        }
        false
    })
}

/// An item of this process finished. Not `our_item`: AVQueuePlayer drops a finished item (and has
/// usually already advanced `currentItem`) before the did-play-to-end notification reaches us, so
/// the membership test failed for every gapless handoff and the end of a track went unreported. The
/// queue never advanced in the app, the UI kept the old track, and nothing was queued after the
/// first lookahead (playback died after a couple of songs in the background). The webview plays
/// its media in its own process, so any AVPlayerItem notification here is ours.
fn is_player_item(notif: &NSNotification) -> bool {
    notif.object().is_some_and(|o| o.downcast_ref::<AVPlayerItem>().is_some())
}

fn on_item_ended(shared: &Shared, notif: &NSNotification) {
    if !is_player_item(notif) {
        return;
    }
    tracing::info!("AVPlayerItem finished");
    shared.end_announced.store(true, Ordering::Relaxed);
    // The next item has its own length; the app sets it once it has announced the new track.
    *shared.end_hint.lock().unwrap() = None;
    shared.end_applied.store(0, Ordering::Relaxed);
    if shared.loop_file.load(Ordering::Relaxed) {
        on_main(|_mtm| {
            let av = shared.av.lock().unwrap();
            let zero = unsafe { CMTime::with_seconds(0.0, 600) };
            unsafe {
                av.player.seekToTime(zero);
                av.player.setRate(desired_rate(shared));
            }
        });
        let _ = shared.tx.send(PlayerEvent::Looped);
        return;
    }
    let _ = shared.tx.send(PlayerEvent::TrackEnded);
    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        if unsafe { av.player.currentItem().is_none() } {
            *shared.path.lock().unwrap() = None;
            shared.want_playing.store(false, Ordering::Relaxed);
            emit_playing(shared, false);
        } else {
            shared.duration_emitted.store(false, Ordering::Relaxed);
            shared.failed_for_item.store(false, Ordering::Relaxed);
        }
    });
}

fn on_item_failed(shared: &Shared, notif: &NSNotification) {
    if !is_player_item(notif) {
        return;
    }
    let msg = notif
        .userInfo()
        .and_then(|info| unsafe { info.objectForKey(AVPlayerItemFailedToPlayToEndTimeErrorKey) })
        .and_then(|obj| obj.downcast_ref::<NSError>().map(|e| e.localizedDescription().to_string()))
        .unwrap_or_else(|| "Playback failed".to_owned());
    tracing::warn!(error = %msg, "AVPlayerItem failed to play to end");
    // `tick` reports the same failure when the status flips to Failed; one failure must be one
    // TrackFailed, or the second one reads as "already retried" and skips the song.
    if !shared.failed_for_item.swap(true, Ordering::Relaxed) {
        let _ = shared.tx.send(PlayerEvent::TrackFailed(msg));
    }
    if on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        unsafe { av.player.currentItem().is_none() }
    }) {
        emit_playing(shared, false);
    }
}

fn tick(shared: &Shared) {
    // Apply a deferred start offset once the current item is ready.
    let pending = *shared.pending_seek.lock().unwrap();
    if let Some(pos) = pending {
        let ready = on_main(|_mtm| {
            let av = shared.av.lock().unwrap();
            let Some(item) = (unsafe { av.player.currentItem() }) else {
                return false;
            };
            unsafe { item.status() == AVPlayerItemStatus::ReadyToPlay }
        });
        if ready {
            *shared.pending_seek.lock().unwrap() = None;
            on_main(|_mtm| {
                let av = shared.av.lock().unwrap();
                let t = unsafe { CMTime::with_seconds(pos, 600) };
                unsafe {
                    av.player.seekToTime(t);
                }
            });
        }
    }

    on_main(|_mtm| {
        let av = shared.av.lock().unwrap();
        let player = &av.player;

        if let Some(item) = unsafe { player.currentItem() } {
            let id = item_id(&item);
            let prev = shared.seen_item.swap(id, Ordering::Relaxed);
            if prev != id {
                tracing::info!(prev, id, queued = unsafe { player.items().count() }, "AV current item changed");
            }
            if prev != 0 && prev != id {
                if shared.end_announced.swap(false, Ordering::Relaxed) {
                    // Normal: `on_item_ended` already told the app; this is the item after it.
                } else {
                    // The notification normally lands within the same run-loop turn; wait a beat
                    // so a late one is not announced twice (that would skip a song).
                    *shared.adv_pending.lock().unwrap() = Some(std::time::Instant::now());
                }
            }
            {
                let mut pending = shared.adv_pending.lock().unwrap();
                if let Some(t0) = *pending {
                    if shared.end_announced.swap(false, Ordering::Relaxed) {
                        *pending = None; // the late notification arrived and did the work
                    } else if t0.elapsed() > std::time::Duration::from_millis(1500) {
                        *pending = None;
                        tracing::warn!("current item changed with no end notification, announcing end");
                        *shared.end_hint.lock().unwrap() = None;
                        shared.end_applied.store(0, Ordering::Relaxed);
                        shared.duration_emitted.store(false, Ordering::Relaxed);
                        shared.failed_for_item.store(false, Ordering::Relaxed);
                        let _ = shared.tx.send(PlayerEvent::TrackEnded);
                    }
                }
            }
            if let Some(h) = *shared.end_hint.lock().unwrap() {
                let id = item_id(&item);
                if shared.end_applied.load(Ordering::Relaxed) != id {
                    unsafe { item.setForwardPlaybackEndTime(CMTime::with_seconds(h, 600)) };
                    shared.end_applied.store(id, Ordering::Relaxed);
                }
            }
            let status = unsafe { item.status() };
            if status == AVPlayerItemStatus::Failed
                && !shared.failed_for_item.swap(true, Ordering::Relaxed)
            {
                let msg = unsafe { item.error() }
                    .map(|e| format!("{} ({e:?})", e.localizedDescription()))
                    .unwrap_or_else(|| "Playback failed".to_owned());
                tracing::warn!(error = %msg, "AVPlayerItem failed");
                let _ = shared.tx.send(PlayerEvent::TrackFailed(msg));
            } else if status == AVPlayerItemStatus::ReadyToPlay
                && !shared.duration_emitted.load(Ordering::Relaxed)
            {
                let dur = unsafe { item.duration() };
                let secs = unsafe { dur.seconds() };
                if secs.is_finite() && secs > 0.0 {
                    shared.duration_emitted.store(true, Ordering::Relaxed);
                    let url = unsafe { item.asset().downcast_ref::<AVURLAsset>().map(|a| a.URL().absoluteString().map(|s| s.to_string())) }.flatten().unwrap_or_default();
                    tracing::info!(secs, url = %url.chars().take(80).collect::<String>(), "AVPlayerItem duration");
                    let _ = shared.tx.send(PlayerEvent::Duration(secs));
                }
            }
        }

        let t = unsafe { player.currentTime() };
        let secs = unsafe { t.seconds() };
        {
            static N: AtomicUsize = AtomicUsize::new(0);
            if N.fetch_add(1, Ordering::Relaxed) % 20 == 0 {
                let (dur, end_t) = unsafe { player.currentItem() }
                    .map(|i| unsafe { (i.duration().seconds(), i.forwardPlaybackEndTime().seconds()) })
                    .unwrap_or((f64::NAN, f64::NAN));
                tracing::info!(secs, dur, end_t, hint = ?*shared.end_hint.lock().unwrap(), "AV tick");
            }
        }
        if secs.is_finite() && secs >= 0.0 && unsafe { player.currentItem().is_some() } {
            let _ = shared.tx.send(PlayerEvent::Position(secs));
        }

        let tcs = unsafe { player.timeControlStatus() };
        // Watchdog: the user wants playback, an item is loaded, yet AVPlayer is not playing it.
        // A loopback proxy that never answers, a dead session, a stream that stalls for good: none
        // of them raises an error, so the UI would sit on "playing" with no sound forever. Report
        // it as a failure so the evict-and-retry path (fresh URL) runs.
        let item_alive = unsafe { player.currentItem() }
            .is_some_and(|i| unsafe { i.status() } != AVPlayerItemStatus::Failed);
        let stalled = shared.want_playing.load(Ordering::Relaxed)
            && !shared.paused.load(Ordering::Relaxed)
            && item_alive
            && tcs != AVPlayerTimeControlStatus::Playing;
        {
            let mut since = shared.stall_since.lock().unwrap();
            if stalled {
                let t0 = *since.get_or_insert_with(std::time::Instant::now);
                if t0.elapsed() > std::time::Duration::from_secs(20)
                    && !shared.failed_for_item.swap(true, Ordering::Relaxed)
                {
                    tracing::warn!(?tcs, "playback watchdog: item never played, reporting failure");
                    *since = None;
                    let _ = shared.tx.send(PlayerEvent::TrackFailed("Playback stalled".into()));
                }
            } else {
                *since = None;
            }
        }
        let playing = !shared.paused.load(Ordering::Relaxed)
            && (tcs == AVPlayerTimeControlStatus::Playing
                || tcs == AVPlayerTimeControlStatus::WaitingToPlayAtSpecifiedRate);
        emit_playing(shared, playing);
    });
}
