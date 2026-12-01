# ReMuzik

**An ad-free YouTube Music client for iPhone. Rust + Tauri 2 + SvelteKit.**

ReMuzik talks directly to YouTube's internal InnerTube API and plays audio through AVFoundation,
with no backend server and no ads in the audio. It is an iOS-focused fork of
[Limusic](https://github.com/SimoHypers/limusic) and keeps its GPL-3.0 license.

## Features

- Ad-free playback straight from YouTube's API, gapless, with loudness normalization
- Radio and automix, music videos, live radio and podcasts
- Synced, word-by-word lyrics from several sources
- Sign in with your account: playlists, likes, saved albums and artists, history
- Now Playing and lock-screen controls, CarPlay
- Player sheet, mobile tab bar and gestures built for the phone
- Sleep timer
- Many languages, with English as the fallback

## Requirements

- macOS with **Xcode** (and the iOS Simulator runtime)
- **Rust** (stable) with the iOS targets: `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`
- **Node** and **pnpm**
- Tauri CLI: `cargo install tauri-cli --version "^2"`
- An Apple Development team for running on a physical iPhone

## Run it

```bash
cd ui && pnpm install && cd ..

scripts/ios-run.sh                  # interactive: pick simulator or device
scripts/ios-run.sh simulator        # iOS Simulator
scripts/ios-run.sh device           # paired iPhone, with hot reload
scripts/ios-run.sh install          # standalone release build installed on the phone
scripts/ios-run.sh open             # open the Xcode project only
scripts/ios-run.sh status           # list simulators and devices
```

Set `APPLE_DEVELOPMENT_TEAM` if your Team ID is not detected automatically. Run
`scripts/clean-caches.sh` (dry run by default) to prune stale build artifacts.

Last.fm needs your own API key in `src-tauri/lastfm.keys`, which is never committed:

```
LIMUSIC_LASTFM_API_KEY=your_key
LIMUSIC_LASTFM_API_SECRET=your_secret
```

Without it everything else still works; Last.fm just reports that it is not configured.

## Project layout

| Path | What it is |
|---|---|
| `ui/` | SvelteKit SPA. Only talks to the Rust core, never to YouTube |
| `src-tauri/` | Tauri app, commands, database, iOS project in `src-tauri/gen/apple` |
| `crates/innertube` | Pure Rust YouTube InnerTube client |
| `crates/player` | Playback engine |
| `crates/karaoke` | Vocal-removal runtime |
| `crates/listen-protocol` | Wire types for Listen Together |
| `crates/sync-server` | Optional Listen Together relay (`cargo run -p sync-server`) |
| `docs/` | Design notes: UI performance, sign-in sessions |

## Architecture

![ReMuzik architecture](docs/images/architecture.png)

Interactive version: [`docs/architecture.html`](docs/architecture.html) (open locally in a browser).

## How it works

- A Rust crate speaks InnerTube, impersonating several official client identities and falling back
  between them when one fails.
- Stream URLs are protected by obfuscated JavaScript and BotGuard attestation. The orchestrator
  deciphers them; on iOS the PoToken generator is still a stub, so it falls back to clients that
  need no PoToken.
- AVFoundation reads audio from a loopback proxy in the app, which pulls bounded byte ranges from
  googlevideo to avoid its throttling of open-ended streams.
- The UI is a SvelteKit SPA that only calls Rust commands and events. CarPlay and the widgets are
  native and own no data; they call into the same Rust code.

## Tests

```bash
cargo test --all       # offline
cd ui && pnpm check    # svelte-check + types
```

## Disclaimer

Not affiliated with, endorsed by, or associated with YouTube, Google LLC or their affiliates. All
trademarks belong to their respective owners.

## License

[GPL-3.0](LICENSE). See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
