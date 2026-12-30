mod support;
use support::TempDir;

use slim_core::paths::{
    android_paths, linux_paths, macos_paths, windows_paths, AppPaths, APP_IDENTIFIER,
};
use std::{
    fs,
    path::{Path, PathBuf},
};

#[test]
fn macos_paths_uses_application_support_and_app_identifier() {
    let tmp = TempDir::new("paths-macos");
    let home = tmp.path().join("home");
    let paths = macos_paths(&home);
    let expected = home
        .join("Library")
        .join("Application Support")
        .join(APP_IDENTIFIER);
    assert_eq!(paths.data_dir(), expected.as_path());
    assert_eq!(paths.cache_base_dir(), expected.as_path());
    assert_eq!(paths.settings_file(), expected.join("settings.json"));
    assert_eq!(paths.net_cache_dir(), expected.join("cache"));
    assert_eq!(paths.cover_cache_dir(), expected.join("local_covers"));
}

#[test]
fn windows_paths_uses_roaming_app_data_and_app_identifier() {
    let tmp = TempDir::new("paths-windows");
    let roaming = tmp.path().join("Roaming");
    let paths = windows_paths(&roaming);
    let expected = roaming.join(APP_IDENTIFIER);
    assert_eq!(paths.data_dir(), expected.as_path());
    assert_eq!(paths.cache_base_dir(), expected.as_path());
    assert_eq!(paths.settings_file(), expected.join("settings.json"));
}

#[test]
fn linux_paths_honors_only_absolute_xdg_data_home() {
    let tmp = TempDir::new("paths-linux");
    let home = tmp.path().join("home");
    let fallback = home.join(".local").join("share").join(APP_IDENTIFIER);

    let none = linux_paths(&home, None);
    assert_eq!(none.data_dir(), fallback.as_path());
    assert_eq!(none.cache_base_dir(), fallback.as_path());

    let empty = linux_paths(&home, Some(Path::new("")));
    assert_eq!(empty.data_dir(), fallback.as_path());

    let relative = linux_paths(&home, Some(Path::new("relative/xdg-data")));
    assert_eq!(relative.data_dir(), fallback.as_path());

    let dot_relative = linux_paths(&home, Some(Path::new("./xdg-data")));
    assert_eq!(dot_relative.data_dir(), fallback.as_path());

    let xdg = tmp.path().join("xdg-data");
    assert!(xdg.is_absolute());
    let absolute = linux_paths(&home, Some(xdg.as_path()));
    let expected_abs = xdg.join(APP_IDENTIFIER);
    assert_eq!(absolute.data_dir(), expected_abs.as_path());
    assert_eq!(absolute.cache_base_dir(), expected_abs.as_path());
    assert_eq!(absolute.settings_file(), expected_abs.join("settings.json"));
}

#[test]
fn android_paths_does_not_append_files_and_derives_cache_roots() {
    let data_dir = PathBuf::from("/data/user/0/dev.slimmusic.app");
    let cache_dir = PathBuf::from("/data/user/0/dev.slimmusic.app/cache");
    let paths = android_paths(data_dir.clone(), cache_dir.clone());

    assert_eq!(paths.data_dir(), data_dir.as_path());
    assert_eq!(paths.cache_base_dir(), cache_dir.as_path());
    assert!(!paths.data_dir().ends_with("files"));
    assert_eq!(
        paths.data_dir().file_name().and_then(|s| s.to_str()),
        Some(APP_IDENTIFIER)
    );
    assert_eq!(paths.settings_file(), data_dir.join("settings.json"));
    assert_eq!(paths.cookie_file(), data_dir.join("cookie.txt"));
    assert_eq!(paths.playback_file(), data_dir.join("playback.json"));
    assert_eq!(
        paths.local_playlists_file(),
        data_dir.join("local_playlists.json")
    );
    assert_eq!(paths.local_index_file(), data_dir.join("local_index.json"));
    assert_eq!(paths.play_log_file(), data_dir.join("play-log.txt"));
    assert_eq!(paths.net_cache_dir(), cache_dir.join("cache"));
    assert_eq!(paths.cover_cache_dir(), cache_dir.join("local_covers"));
    assert_eq!(
        paths.net_cache_dir().as_path(),
        Path::new("/data/user/0/dev.slimmusic.app/cache/cache")
    );
    assert_eq!(
        paths.cover_cache_dir().as_path(),
        Path::new("/data/user/0/dev.slimmusic.app/cache/local_covers")
    );
}

#[test]
fn desktop_and_mobile_derive_all_data_files_and_cache_dirs() {
    let tmp = TempDir::new("paths-derive");
    let data_dir = tmp.path().join("data");
    let cache_base = tmp.path().join("cache-base");

    let desktop = AppPaths::desktop(data_dir.clone());
    assert_eq!(desktop.data_dir(), data_dir.as_path());
    assert_eq!(desktop.cache_base_dir(), data_dir.as_path());
    assert_eq!(desktop.settings_file(), data_dir.join("settings.json"));
    assert_eq!(desktop.cookie_file(), data_dir.join("cookie.txt"));
    assert_eq!(desktop.playback_file(), data_dir.join("playback.json"));
    assert_eq!(
        desktop.local_playlists_file(),
        data_dir.join("local_playlists.json")
    );
    assert_eq!(desktop.local_index_file(), data_dir.join("local_index.json"));
    assert_eq!(desktop.play_log_file(), data_dir.join("play-log.txt"));
    assert_eq!(desktop.net_cache_dir(), data_dir.join("cache"));
    assert_eq!(desktop.cover_cache_dir(), data_dir.join("local_covers"));

    let mobile = AppPaths::mobile(data_dir.clone(), cache_base.clone());
    assert_eq!(mobile.data_dir(), data_dir.as_path());
    assert_eq!(mobile.cache_base_dir(), cache_base.as_path());
    assert_eq!(mobile.settings_file(), data_dir.join("settings.json"));
    assert_eq!(mobile.cookie_file(), data_dir.join("cookie.txt"));
    assert_eq!(mobile.playback_file(), data_dir.join("playback.json"));
    assert_eq!(
        mobile.local_playlists_file(),
        data_dir.join("local_playlists.json")
    );
    assert_eq!(mobile.local_index_file(), data_dir.join("local_index.json"));
    assert_eq!(mobile.play_log_file(), data_dir.join("play-log.txt"));
    assert_eq!(mobile.net_cache_dir(), cache_base.join("cache"));
    assert_eq!(mobile.cover_cache_dir(), cache_base.join("local_covers"));
    assert_ne!(mobile.net_cache_dir(), data_dir.join("cache"));
    assert_ne!(mobile.cover_cache_dir(), data_dir.join("local_covers"));
}

#[test]
fn ensure_base_dirs_creates_data_and_cache_directories_idempotently() {
    let tmp = TempDir::new("paths-ensure");
    let mobile_data = tmp.path().join("android-data");
    let mobile_cache = tmp.path().join("android-cache");
    let mobile = android_paths(mobile_data.clone(), mobile_cache.clone());
    mobile.ensure_base_dirs().unwrap();
    assert!(mobile_data.is_dir());
    assert!(mobile_cache.is_dir());
    assert!(mobile_cache.join("cache").is_dir());
    assert!(mobile_cache.join("local_covers").is_dir());
    mobile.ensure_base_dirs().unwrap();

    let desktop_data = tmp.path().join("desktop-data");
    let desktop = AppPaths::desktop(desktop_data.clone());
    desktop.ensure_base_dirs().unwrap();
    assert!(desktop_data.is_dir());
    assert!(desktop_data.join("cache").is_dir());
    assert!(desktop_data.join("local_covers").is_dir());
    desktop.ensure_base_dirs().unwrap();

    let not_a_dir = tmp.path().join("not-a-dir");
    fs::write(&not_a_dir, b"file").unwrap();
    let bad = AppPaths::desktop(not_a_dir);
    assert!(bad.ensure_base_dirs().is_err());
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[test]
fn desktop_default_matches_contract_when_available() {
    if let Ok(paths) = AppPaths::desktop_default() {
        assert_eq!(
            paths.data_dir().file_name().and_then(|s| s.to_str()),
            Some(APP_IDENTIFIER)
        );
        assert!(paths.data_dir().ends_with(APP_IDENTIFIER));
        assert_eq!(paths.data_dir(), paths.cache_base_dir());
    }
}
