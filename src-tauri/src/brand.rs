//! User-facing app name.
//!
//! **Rename the app:** edit `productName` in `tauri.conf.json` (one field). This crate and the UI
//! (`ui/src/lib/brand.ts`) both read it at build time. Also set `CFBundleDisplayName` in
//! `gen/apple/remuzik-app_iOS/Info.plist` for the iOS home-screen label, and the window `title`
//! fields in `tauri.conf.json` / `tauri.ios.conf.json` if you want the initial native title to match.

/// Display name shown in the tray, notifications, window title, diagnostics, etc.
pub const APP_NAME: &str = env!("APP_DISPLAY_NAME");
