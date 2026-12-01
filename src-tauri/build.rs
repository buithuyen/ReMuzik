fn main() {
    // Display name for Rust (`brand::APP_NAME`). Same field the UI reads via vite → brand.ts.
    // Rename the app by changing `productName` in tauri.conf.json.
    println!("cargo:rerun-if-changed=tauri.conf.json");
    let display_name = product_name_from_conf().unwrap_or_else(|| "ReMuzik".into());
    println!("cargo:rustc-env=APP_DISPLAY_NAME={display_name}");

    // iOS via `cargo tauri ios build`: it runs `cargo build --lib`, which also links the `cdylib`
    // on its own. The Swift half of Tauri and its plugins (`_register_plugin`, `_init_plugin_dialog`,
    // ...) only exists inside the Xcode link of the `staticlib`, so that standalone dylib link dies
    // on "Undefined symbols". Nothing ships the dylib; let it link with those left open.
    // (`cargo tauri ios dev` never links it, which is why only `build` hits this.)
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("ios") {
        println!("cargo:rustc-cdylib-link-arg=-Wl,-undefined,dynamic_lookup");
    }
    // Last.fm API credentials live in a gitignored `lastfm.keys` next to this file (the repo is
    // public — they must never be tracked). Format: `LIMUSIC_LASTFM_API_KEY=…` and
    // `LIMUSIC_LASTFM_API_SECRET=…`, one per line. Exported as compile-time env for `option_env!`
    // in lastfm.rs; missing file just means the scrobbler reports "not configured".
    println!("cargo:rerun-if-changed=lastfm.keys");
    if let Ok(keys) = std::fs::read_to_string("lastfm.keys") {
        for line in keys.lines() {
            if let Some((k, v)) = line.split_once('=') {
                let (k, v) = (k.trim(), v.trim());
                if k == "LIMUSIC_LASTFM_API_KEY" || k == "LIMUSIC_LASTFM_API_SECRET" {
                    println!("cargo:rustc-env={k}={v}");
                }
            }
        }
    }
    // tauri-build watches tauri.conf.json but not the icons it embeds, so editing a PNG here
    // leaves `generate_context!` emitting the old `default_window_icon` (window, tray, taskbar).
    println!("cargo:rerun-if-changed=icons");

    tauri_build::build()
}

/// `productName` from tauri.conf.json — the single rename knob for the display name.
fn product_name_from_conf() -> Option<String> {
    let conf = std::fs::read_to_string("tauri.conf.json").ok()?;
    // Tiny parse: avoid a build-dep just for one string. Expect `"productName": "…"`.
    let key = "\"productName\"";
    let i = conf.find(key)?;
    let after = conf[i + key.len()..].trim_start();
    let after = after.strip_prefix(':')?.trim_start();
    let after = after.strip_prefix('"')?;
    let end = after.find('"')?;
    let name = after[..end].trim();
    (!name.is_empty()).then(|| name.to_owned())
}
