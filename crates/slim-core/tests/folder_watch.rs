//! 桌面端文件夹监听：生命周期、幂等更新目录与快速退出测试。
#![cfg(not(any(target_os = "android", target_os = "ios")))]

mod support;

use slim_core::folder_watch::FolderWatcher;
use std::fs;
use std::path::PathBuf;
use std::sync::mpsc;
use std::time::{Duration, Instant};
use support::TempDir;

fn assert_send_sync<T: Send + Sync>() {}

#[test]
fn folder_watcher_is_send_sync() {
    assert_send_sync::<FolderWatcher>();
}

#[test]
fn start_set_folders_idempotent_and_drop_fast() {
    let tmp = TempDir::new("fw-lifecycle");
    let music = tmp.path().join("music");
    let extra = tmp.path().join("extra");
    let missing = tmp.path().join("missing");
    fs::create_dir_all(&music).unwrap();
    fs::create_dir_all(&extra).unwrap();

    let folders = vec![music.to_string_lossy().to_string()];
    let watcher = FolderWatcher::start(&folders, |_paths: Vec<PathBuf>| {})
        .expect("启动文件夹监听失败");

    // 重复设置相同目录应幂等
    watcher.set_folders(&folders);
    watcher.set_folders(&folders);

    // 不存在目录应被忽略，存在目录正常订阅
    let with_missing = vec![
        music.to_string_lossy().to_string(),
        missing.to_string_lossy().to_string(),
        extra.to_string_lossy().to_string(),
    ];
    watcher.set_folders(&with_missing);
    watcher.set_folders(&with_missing);

    // 清空目录与重复清空均应正常
    watcher.set_folders(&[]);
    watcher.set_folders(&[]);

    let started = Instant::now();
    drop(watcher);
    let elapsed = started.elapsed();
    assert!(
        elapsed < Duration::from_secs(1),
        "FolderWatcher Drop 过慢: {elapsed:?}"
    );
}

#[test]
fn start_with_missing_folder_drops_cleanly() {
    let tmp = TempDir::new("fw-missing");
    let missing = tmp.path().join("does-not-exist");
    let folders = vec![
        missing.to_string_lossy().to_string(),
        missing.to_string_lossy().to_string(),
    ];
    let watcher = FolderWatcher::start(&folders, |_paths: Vec<PathBuf>| {})
        .expect("空目录/不存在目录也应成功启动");
    watcher.set_folders(&folders);
    let started = Instant::now();
    drop(watcher);
    assert!(started.elapsed() < Duration::from_secs(1));
}

#[test]
#[ignore = "依赖系统 notifier 与 1.2s 真实防抖，默认测试不等待"]
fn real_file_change_triggers_batch() {
    let tmp = TempDir::new("fw-smoke");
    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();
    let (tx, rx) = mpsc::channel::<Vec<PathBuf>>();
    let folders = vec![music.to_string_lossy().to_string()];
    let watcher = FolderWatcher::start(&folders, move |paths: Vec<PathBuf>| {
        let _ = tx.send(paths);
    })
    .expect("启动文件夹监听失败");

    let song = music.join("song.mp3");
    fs::write(&song, b"not real audio").unwrap();

    let batch = rx
        .recv_timeout(Duration::from_secs(5))
        .expect("应收到文件变更批次");
    assert!(
        batch.iter().any(|p| p == &song),
        "批次 {:?} 应包含 {}",
        batch,
        song.display()
    );

    let started = Instant::now();
    drop(watcher);
    assert!(started.elapsed() < Duration::from_secs(1));
}
