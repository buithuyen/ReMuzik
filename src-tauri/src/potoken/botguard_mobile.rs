//! Mobile stand-in for the desktop [`super::botguard`] (V8-backed) implementation.
//!
//! `rustypipe-botguard` pulls in V8, which has no iOS build, so the desktop engine is compiled
//! out here. Everything in `mod.rs` is built around graceful degradation: a `Fatal` error from
//! `spawn` latches `runtime_bad` and the orchestrator falls through to the non-PoToken clients
//! (VISIONOS / TVHTML5_SIMPLY), which is exactly the behavior we want until the real mobile
//! engine lands. That engine is BotGuard running in a hidden WKWebView — the approach ReMuzik's
//! Android app already proves against googlevideo — and it slots in behind this same
//! `Error` / `Minter::spawn` / `Minter::mint` surface without touching `mod.rs`.

use std::fmt;

/// Same shape as the desktop `botguard::Error`: `Fatal` latches the runtime-bad flag in
/// `PoTokenGenerator`, `Transient` only tears the minter down.
#[derive(Debug)]
pub enum Error {
    Fatal(String),
    Transient(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Fatal(m) => write!(f, "fatal: {m}"),
            Error::Transient(m) => write!(f, "transient: {m}"),
        }
    }
}

impl std::error::Error for Error {}

pub struct Minter;

pub struct Bootstrap {
    pub minter: Minter,
    pub session_token: String,
    pub lifetime_secs: u64,
}

impl Minter {
    pub async fn spawn(_user_agent: String, _session_ident: String) -> Result<Bootstrap, Error> {
        Err(Error::Fatal(
            "PoToken minting is not available on mobile yet".to_owned(),
        ))
    }

    pub async fn mint(&self, _ident: &str) -> Result<String, Error> {
        Err(Error::Fatal(
            "PoToken minting is not available on mobile yet".to_owned(),
        ))
    }
}
