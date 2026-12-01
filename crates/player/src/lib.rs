//! YouTube-agnostic player. Desktop = libmpv; iOS = AVFoundation.

#[cfg(not(target_os = "ios"))]
#[path = "mpv.rs"]
mod backend;

#[cfg(target_os = "ios")]
#[path = "avfoundation.rs"]
mod backend;

pub use backend::*;
