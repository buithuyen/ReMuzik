//! Remote feature flags, backed by Firebase Remote Config on iOS.
//!
//! Each flag is a boolean Remote Config key named `feature_<name>`. The native side
//! (`gen/apple/Sources/remuzik-app/ReMuzikFirebase.m`) fetches and activates the config and calls
//! [`remuzik_rc_updated`] whenever it changes; this module re-reads the values, keeps a cache for
//! the Rust-side guards ([`is_on`]) and pushes the new snapshot to the UI as a `feature-flags`
//! event. A flag that Firebase does not know (no plist, offline on first launch, key not created
//! yet) keeps the default below, which is always "on": the console is a kill switch, not a gate
//! the app needs open before it works.
//!
//! The native functions are looked up with `dlsym` rather than linked, so the Rust crate builds
//! (and its tests run) without the Objective-C half.

use std::collections::HashMap;
use std::sync::{OnceLock, RwLock};

use tauri::{AppHandle, Emitter};

/// Flag name (without the `feature_` prefix) and its default.
pub const FLAGS: &[(&str, bool)] = &[
    // Google sign-in: the sign-in window and every entry point to it.
    ("sign_in", true),
    // Reading YouTube comments on the playing track.
    ("comments", true),
    // Posting, replying, editing, deleting and voting on comments. Needs `comments`.
    ("comments_write", true),
    // The share sheet for tracks, albums and playlists.
    ("share", true),
    // Limusic Lyrics community features: votes, reports, contributing.
    ("lyrics_community", true),
    // Community playlists shelf on Home.
    ("community_playlists", true),
];

static APP: OnceLock<AppHandle> = OnceLock::new();
static CACHE: OnceLock<RwLock<HashMap<&'static str, bool>>> = OnceLock::new();

fn cache() -> &'static RwLock<HashMap<&'static str, bool>> {
    CACHE.get_or_init(|| RwLock::new(FLAGS.iter().copied().collect()))
}

/// Called once from setup, then reads whatever Remote Config already holds (the last activated
/// values persist on disk, so a cold launch offline still honours the previous switch-off).
pub fn init(app: AppHandle) {
    let _ = APP.set(app);
    refresh();
}

/// Whether `name` is on. An unknown name is off, which makes a typo at a call site loud.
pub fn is_on(name: &str) -> bool {
    cache().read().ok().and_then(|m| m.get(name).copied()).unwrap_or(false)
}

/// Every flag, for the UI.
pub fn snapshot() -> HashMap<String, bool> {
    cache()
        .read()
        .map(|m| m.iter().map(|(k, v)| ((*k).to_string(), *v)).collect())
        .unwrap_or_default()
}

/// `comments_write` is only meaningful while `comments` is on.
pub fn comments_write_on() -> bool {
    is_on("comments") && is_on("comments_write")
}

#[cfg(target_os = "ios")]
fn native(name: &str, default: bool) -> bool {
    use std::ffi::{c_char, c_int, c_void, CString};
    type Fn = unsafe extern "C" fn(*const c_char, c_int) -> c_int;
    static SYM: OnceLock<usize> = OnceLock::new();
    let addr = *SYM.get_or_init(|| {
        let name = CString::new("remuzik_rc_bool").unwrap();
        extern "C" {
            fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
        }
        // RTLD_DEFAULT is ((void *)-2) on Apple platforms.
        let rtld_default = -2isize as *mut c_void;
        // SAFETY: a lookup of a C symbol by name; null means the native half is absent.
        unsafe { dlsym(rtld_default, name.as_ptr()) as usize }
    });
    if addr == 0 {
        return default;
    }
    let Ok(key) = CString::new(format!("feature_{name}")) else { return default };
    // SAFETY: the symbol is `int remuzik_rc_bool(const char *key, int fallback)` in ReMuzikFirebase.m.
    let f: Fn = unsafe { std::mem::transmute::<*mut c_void, Fn>(addr as *mut c_void) };
    match unsafe { f(key.as_ptr(), default as c_int) } {
        0 => false,
        _ => true,
    }
}

#[cfg(not(target_os = "ios"))]
fn native(_name: &str, default: bool) -> bool {
    default
}

/// Re-read every flag from Remote Config into the cache. True when any value changed.
fn refresh() -> bool {
    let fresh: Vec<(&'static str, bool)> =
        FLAGS.iter().map(|(name, default)| (*name, native(name, *default))).collect();
    let mut cache = cache().write().unwrap();
    let mut changed = false;
    for (name, value) in fresh {
        if cache.insert(name, value) != Some(value) {
            changed = true;
        }
    }
    changed
}

/// Native Firebase events (configure, fetch result or error) into the app log, which is the only
/// place a phone with no Mac attached keeps them (`remuzik.log`, Settings diagnostics).
#[cfg(target_os = "ios")]
#[no_mangle]
pub extern "C" fn remuzik_fb_log(msg: *const std::ffi::c_char) {
    if msg.is_null() {
        return;
    }
    // SAFETY: the native side passes a NUL-terminated string that outlives the call.
    let msg = unsafe { std::ffi::CStr::from_ptr(msg) }.to_string_lossy();
    tracing::info!(target: "firebase", "{msg}");
}

/// Called by the native side after a fetch is activated or a realtime update lands (any thread).
#[cfg(target_os = "ios")]
#[no_mangle]
pub extern "C" fn remuzik_rc_updated() {
    refresh();
    tracing::info!(target: "firebase", flags = ?snapshot(), "remote flags refreshed");
    if let Some(app) = APP.get() {
        let _ = app.emit("feature-flags", snapshot());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_are_on_and_unknown_is_off() {
        for (name, _) in FLAGS {
            assert!(is_on(name), "{name}");
        }
        assert!(!is_on("no_such_flag"));
        assert!(comments_write_on());
    }

    #[test]
    fn snapshot_covers_every_flag() {
        let s = snapshot();
        assert_eq!(s.len(), FLAGS.len());
    }
}
