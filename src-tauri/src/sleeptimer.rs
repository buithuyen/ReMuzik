//! Sleep timer: pause playback after a delay, or at the end of the current track.
//!
//! Lives in Rust, not in the page: a webview's timers are suspended once the app is in the
//! background, and falling asleep to music means the screen is locked. The fade-out is the point
//! of a sleep timer (a hard stop wakes you), so volume ramps down before the pause and is put back
//! afterwards so the next play is audible.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use tauri::{AppHandle, Emitter};

use crate::state::AppState;

const FADE: Duration = Duration::from_secs(8);
const FADE_STEPS: i64 = 16;

struct Active {
    ends_at_ms: u64,
    end_of_track: bool,
}

static ACTIVE: Mutex<Option<Active>> = Mutex::new(None);
/// Bumped on every set/cancel; a timer task that sees a different value than it started with has
/// been replaced and quietly stops.
static GEN: AtomicU64 = AtomicU64::new(0);

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

pub fn status() -> Value {
    match ACTIVE.lock().unwrap().as_ref() {
        Some(a) => json!({ "active": true, "endsAt": a.ends_at_ms, "endOfTrack": a.end_of_track }),
        None => json!({ "active": false, "endsAt": null, "endOfTrack": false }),
    }
}

fn publish(app: &AppHandle) {
    let _ = app.emit("sleep-timer", status());
}

/// Start (or replace) the timer. `minutes` wins over `end_of_track`; neither cancels it.
pub async fn set(
    app: &AppHandle,
    state: Arc<AppState>,
    minutes: Option<u32>,
    end_of_track: bool,
) -> Result<Value, String> {
    let my_gen = GEN.fetch_add(1, Ordering::SeqCst) + 1;
    let delay = if let Some(m) = minutes.filter(|m| *m > 0) {
        Duration::from_secs(u64::from(m) * 60)
    } else if end_of_track {
        let snap = state.playback_snapshot().await;
        let duration = snap["duration"].as_f64().unwrap_or(0.0);
        let position = snap["position"].as_f64().unwrap_or(0.0);
        let speed = state.player.speed().max(0.1);
        if duration <= 0.0 {
            *ACTIVE.lock().unwrap() = None;
            publish(app);
            return Err("Nothing is playing".into());
        }
        Duration::from_secs_f64(((duration - position) / speed).max(1.0))
    } else {
        *ACTIVE.lock().unwrap() = None;
        publish(app);
        return Ok(status());
    };

    *ACTIVE.lock().unwrap() =
        Some(Active { ends_at_ms: now_ms() + delay.as_millis() as u64, end_of_track: minutes.is_none() });
    publish(app);

    let app2 = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(delay).await;
        if GEN.load(Ordering::SeqCst) != my_gen {
            return;
        }
        fire(&app2, state, my_gen).await;
    });
    Ok(status())
}

async fn fire(app: &AppHandle, state: Arc<AppState>, my_gen: u64) {
    // Fade out so it does not jolt the sleeper, then pause and put the level back.
    let start = state.player.volume();
    if !state.player.is_paused() && start > 0 {
        for i in 1..=FADE_STEPS {
            if GEN.load(Ordering::SeqCst) != my_gen {
                let _ = state.player.set_volume(start); // cancelled mid-fade
                return;
            }
            let v = start * (FADE_STEPS - i) / FADE_STEPS;
            let _ = state.player.set_volume(v);
            tokio::time::sleep(FADE / FADE_STEPS as u32).await;
        }
    }
    let _ = state.player.pause();
    let _ = state.player.set_volume(start);
    let _ = app.emit("volume", start);
    if GEN.load(Ordering::SeqCst) == my_gen {
        *ACTIVE.lock().unwrap() = None;
        publish(app);
    }
}
