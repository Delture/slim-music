//! SlimMusic 纯 Rust 核心库（与 Tauri 解耦，供 Flutter v2 及测试直接调用）。

pub mod artists;
pub mod cache;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod folder_watch;
pub mod local;
pub mod local_playlists;
pub mod model;
pub mod ncm;
pub mod paths;
pub mod settings;
pub mod slim;

#[cfg(test)]
mod perf_bench;
#[cfg(test)]
mod prop_tests;

pub use paths::{AppPaths, APP_IDENTIFIER};
pub use slim::{CoreOptions, CoreResult, SlimCore};
