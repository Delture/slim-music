//! SlimCore 业务门面与核心流程集成测试（无桌面壳层依赖）。
//! 默认全部关闭文件夹监听，避免消耗系统 inotify 配额；仅末尾单独一例验证真实监听生命周期。

mod support;
use support::TempDir;

use serde_json::{json, Value};
use slim_core::model::{Source, Track};
use slim_core::paths::AppPaths;
use slim_core::settings::{
    PlaybackSession, Settings, AUDIO_CACHE_MAX_MB_DEFAULT, AUDIO_CACHE_MAX_MB_MIN,
};
use slim_core::slim::{CoreOptions, SlimCore};
use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

const AUDIO_SIZE: usize = 16 * 1024;
const MB: u64 = 1024 * 1024;

fn no_watch() -> CoreOptions {
    CoreOptions {
        watch_local_folders: false,
    }
}

fn open_desktop_core(tmp: &TempDir) -> (AppPaths, SlimCore) {
    let paths = AppPaths::desktop(tmp.path().join("data"));
    let core = SlimCore::open_with_options(paths.clone(), no_watch()).expect("打开桌面核心失败");
    (paths, core)
}

fn ncm_track(id: i64, title: &str) -> Track {
    Track {
        id: format!("ncm:{id}"),
        source: Source::Netease,
        title: title.to_string(),
        artists: vec!["测试艺人".into()],
        album: "测试专辑".into(),
        duration_ms: 200_000,
        cover: None,
        path: None,
        ncm_id: Some(id),
        ..Default::default()
    }
}

fn fake_audio_with_header(header: &[u8]) -> Vec<u8> {
    let mut data = header.to_vec();
    data.resize(AUDIO_SIZE, 0);
    data
}

fn write_sparse(path: &Path, len: u64) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap();
    }
    let file = fs::File::create(path).unwrap();
    file.set_len(len).unwrap();
}

fn assert_settings_eq(actual: &Settings, expected: &Settings) {
    assert_eq!(actual.quality, expected.quality);
    assert_eq!(actual.local_folders, expected.local_folders);
    assert_eq!(actual.volume, expected.volume);
    assert_eq!(actual.shuffle, expected.shuffle);
    assert_eq!(actual.repeat, expected.repeat);
    assert_eq!(actual.cache_enabled, expected.cache_enabled);
    assert_eq!(actual.audio_cache_max_mb, expected.audio_cache_max_mb);
    assert_eq!(actual.accent, expected.accent);
    assert_eq!(actual.theme_appearance, expected.theme_appearance);
}

/// 预置与冻结版一致的存量数据文件：settings / cookie / playback / 本地歌单 / cache 元数据与音频。
fn seed_legacy_state(paths: &AppPaths) {
    fs::create_dir_all(paths.data_dir()).unwrap();
    fs::write(
        paths.settings_file(),
        serde_json::to_string_pretty(&json!({
            "quality": "lossless",
            "localFolders": [],
            "volume": 0.42,
            "shuffle": true,
            "repeat": "all",
            "cacheEnabled": true,
            "audioCacheMaxMb": 256,
            "accent": "terracotta",
            "themeAppearance": "dark"
        }))
        .unwrap(),
    )
    .unwrap();
    fs::write(paths.cookie_file(), "MUSIC_U=legacy_cookie").unwrap();
    fs::write(
        paths.playback_file(),
        serde_json::to_string(&json!({
            "queue": [{
                "id": "ncm:12345",
                "source": "netease",
                "title": "存量歌曲",
                "artists": ["周杰伦"],
                "album": "叶惠美",
                "durationMs": 269000,
                "cover": null,
                "path": null,
                "ncmId": 12345
            }],
            "order": [0],
            "pos": 0,
            "currentTime": 12.5,
            "wasPlaying": true
        }))
        .unwrap(),
    )
    .unwrap();
    fs::write(
        paths.local_playlists_file(),
        serde_json::to_string(&json!({
            "playlists": [{
                "id": "legacy-pl-1",
                "name": "存量歌单",
                "updatedAt": 1_700_000_000_000u64,
                "tracks": [{
                    "id": "local:/music/legacy.mp3",
                    "source": "local",
                    "title": "存量本地曲",
                    "artists": ["本地艺人"],
                    "album": "本地专辑",
                    "durationMs": 180000,
                    "cover": null,
                    "path": "/music/legacy.mp3",
                    "ncmId": null
                }]
            }]
        }))
        .unwrap(),
    )
    .unwrap();

    let net_cache = paths.net_cache_dir();
    fs::create_dir_all(net_cache.join("meta")).unwrap();
    fs::create_dir_all(net_cache.join("audio")).unwrap();
    fs::write(
        net_cache.join("meta").join("playlists.json"),
        serde_json::to_string(&json!({
            "savedAt": 1_700_000_000u64,
            "data": [{
                "id": 1001,
                "name": "存量缓存歌单",
                "cover": null,
                "trackCount": 3,
                "isLiked": false,
                "owned": true,
                "subscribed": false,
                "creatorId": 42
            }]
        }))
        .unwrap(),
    )
    .unwrap();
    fs::write(
        net_cache.join("audio").join("42_hires.flac"),
        fake_audio_with_header(b"fLaC"),
    )
    .unwrap();
}

async fn assert_legacy_state_and_logout(core: &SlimCore, paths: &AppPaths) {
    let settings = core.get_settings();
    assert_eq!(settings.quality, "lossless");
    assert_eq!(settings.local_folders, Vec::<String>::new());
    assert_eq!(settings.volume, 0.42);
    assert!(settings.shuffle);
    assert_eq!(settings.repeat, "all");
    assert!(settings.cache_enabled);
    assert_eq!(settings.audio_cache_max_mb, 256);
    assert_eq!(settings.accent, "terracotta");
    assert_eq!(settings.theme_appearance, "dark");

    let session = core.get_playback_session();
    assert_eq!(session.queue.len(), 1);
    assert_eq!(session.queue[0].id, "ncm:12345");
    assert_eq!(session.queue[0].title, "存量歌曲");
    assert_eq!(session.queue[0].ncm_id, Some(12345));
    assert_eq!(session.order, vec![0]);
    assert_eq!(session.pos, 0);
    assert_eq!(session.current_time, 12.5);
    assert!(session.was_playing);

    let playlists = core.local_playlists_list();
    assert_eq!(playlists.len(), 1);
    assert_eq!(playlists[0].id, "legacy-pl-1");
    assert_eq!(playlists[0].name, "存量歌单");
    assert_eq!(playlists[0].updated_at, 1_700_000_000_000);
    assert_eq!(playlists[0].tracks.len(), 1);
    assert_eq!(playlists[0].tracks[0].title, "存量本地曲");

    let stats = core.cache_stats();
    assert_eq!(stats.audio_files, 1);
    assert!(stats.audio_bytes >= AUDIO_SIZE as u64);
    assert!(stats.meta_bytes > 0);
    assert_eq!(stats.total_bytes, stats.meta_bytes + stats.audio_bytes);

    let hit = core.my_playlists(false).await.expect("应命中存量歌单缓存");
    assert!(hit.from_cache);
    assert_eq!(hit.data.len(), 1);
    assert_eq!(hit.data[0].id, 1001);
    assert_eq!(hit.data[0].name, "存量缓存歌单");

    assert!(paths.cookie_file().is_file());
    core.logout().await.expect("退出登录应成功");
    assert!(!paths.cookie_file().exists(), "退出登录应删除 cookie.txt");
}

// ==================== open_with_options：桌面 / 移动布局与存量数据 ====================

#[tokio::test]
async fn open_with_options_reads_legacy_desktop_layout() {
    let tmp = TempDir::new("core-open-desktop");
    let paths = AppPaths::desktop(tmp.path().join("data"));
    seed_legacy_state(&paths);

    let core = SlimCore::open_with_options(paths.clone(), no_watch()).expect("打开桌面核心失败");
    assert_eq!(core.paths().data_dir(), paths.data_dir());
    assert_eq!(core.paths().cache_base_dir(), paths.cache_base_dir());
    assert_eq!(core.paths().cache_base_dir(), paths.data_dir());

    assert_legacy_state_and_logout(&core, &paths).await;
    assert!(!paths.data_dir().join("cache").join("cache").exists());
}

#[tokio::test]
async fn open_with_options_reads_legacy_mobile_layout() {
    let tmp = TempDir::new("core-open-mobile");
    let data_dir = tmp.path().join("android-data");
    let cache_base = tmp.path().join("android-cache");
    let paths = AppPaths::mobile(data_dir.clone(), cache_base.clone());
    seed_legacy_state(&paths);
    assert!(
        !data_dir.join("cache").exists(),
        "预置移动端数据不应在 data_dir 下建立 cache/"
    );

    let core = SlimCore::open_with_options(paths.clone(), no_watch()).expect("打开移动核心失败");
    assert_eq!(core.paths().data_dir(), data_dir.as_path());
    assert_eq!(core.paths().cache_base_dir(), cache_base.as_path());

    assert_legacy_state_and_logout(&core, &paths).await;
    assert!(
        !data_dir.join("cache").exists(),
        "移动端缓存必须落在 cache_base_dir"
    );
    assert!(cache_base.join("cache").join("meta").is_dir());
    assert!(cache_base.join("cache").join("audio").is_dir());

    // 移动端写路径仍落在 data_dir / cache_base 的既定布局
    let mut settings = core.get_settings();
    settings.volume = 0.33;
    core.save_settings(settings).expect("移动端保存设置失败");
    let written: Value =
        serde_json::from_str(&fs::read_to_string(paths.settings_file()).unwrap()).unwrap();
    assert_eq!(written.get("volume").and_then(Value::as_f64), Some(0.33));
    let created = core.local_playlist_create("移动端新歌单".into()).unwrap();
    assert_eq!(created.name, "移动端新歌单");
    assert!(paths.local_playlists_file().is_file());

    let cleared = core.cache_clear().expect("清理缓存失败");
    assert_eq!(cleared.total_bytes, 0);
    assert_eq!(cleared.audio_files, 0);
    assert!(
        !data_dir.join("cache").exists(),
        "清理缓存后仍不得生成 data_dir/cache"
    );
    assert!(cache_base.join("cache").join("meta").is_dir());
}

// ==================== save_settings：校验、原子性与归一化 ====================

#[test]
fn save_settings_rejects_invalid_quality_without_side_effects() {
    let tmp = TempDir::new("core-settings-invalid-quality");
    let (paths, core) = open_desktop_core(&tmp);

    let mut base = core.get_settings();
    base.quality = "higher".into();
    base.volume = 0.5;
    core.save_settings(base.clone()).expect("保存基准设置失败");
    let disk_before = fs::read(paths.settings_file()).unwrap();

    let mut bad = base.clone();
    bad.quality = "ultra".into();
    bad.volume = 0.1;
    let err = core.save_settings(bad).unwrap_err();
    assert_eq!(err, "未知音质: ultra");
    assert_settings_eq(&core.get_settings(), &base);
    assert_eq!(
        fs::read(paths.settings_file()).unwrap(),
        disk_before,
        "非法音质不得改写磁盘设置"
    );
}

#[test]
fn save_settings_disk_failure_leaves_memory_library_and_cache_untouched() {
    let tmp = TempDir::new("core-settings-disk-fail");
    let (paths, core) = open_desktop_core(&tmp);

    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();
    let song = music.join("周杰伦 - 晴天.mp3");
    fs::write(&song, b"not real audio").unwrap();

    let initial = Settings {
        quality: "exhigh".into(),
        local_folders: vec![music.to_string_lossy().into_owned()],
        volume: 0.8,
        shuffle: false,
        repeat: "off".into(),
        cache_enabled: true,
        audio_cache_max_mb: AUDIO_CACHE_MAX_MB_DEFAULT,
        accent: "red".into(),
        theme_appearance: "system".into(),
    };
    core.save_settings(initial.clone()).expect("保存初始设置失败");
    assert_eq!(core.scan_local().len(), 1);

    let audio_dir = paths.net_cache_dir().join("audio");
    fs::create_dir_all(&audio_dir).unwrap();
    let cached_audio = audio_dir.join("99_exhigh.mp3");
    fs::write(&cached_audio, fake_audio_with_header(b"ID3")).unwrap();
    let stats_before = core.cache_stats();
    assert_eq!(stats_before.audio_files, 1);
    let index_before = fs::read(paths.local_index_file()).unwrap();

    // 将 settings.json 换成非空同名目录，确定性触发 atomic_write 的 rename 失败。
    let settings_path = paths.settings_file();
    fs::remove_file(&settings_path).unwrap();
    fs::create_dir(&settings_path).unwrap();
    fs::write(settings_path.join("occupied"), b"x").unwrap();

    let attempt = Settings {
        quality: "higher".into(),
        local_folders: vec![],
        volume: 0.1,
        shuffle: true,
        repeat: "all".into(),
        cache_enabled: false,
        audio_cache_max_mb: AUDIO_CACHE_MAX_MB_MIN,
        accent: "terracotta".into(),
        theme_appearance: "dark".into(),
    };
    let err = core.save_settings(attempt).unwrap_err();
    assert!(!err.is_empty());

    assert_settings_eq(&core.get_settings(), &initial);
    let cached_tracks = core.local_cached();
    assert_eq!(cached_tracks.len(), 1);
    assert_eq!(cached_tracks[0].track.title, "晴天");
    assert_eq!(
        fs::read(paths.local_index_file()).unwrap(),
        index_before,
        "写盘失败不得裁剪或改写曲库索引"
    );

    let stats_after = core.cache_stats();
    assert_eq!(stats_after.audio_files, 1);
    assert_eq!(stats_after.audio_bytes, stats_before.audio_bytes);
    assert_eq!(stats_after.meta_bytes, stats_before.meta_bytes);
    assert!(cached_audio.is_file(), "写盘失败不得裁剪音频缓存");
    assert!(settings_path.is_dir(), "settings.json 仍应保持为目录");
    assert!(settings_path.join("occupied").is_file());
}

#[test]
fn save_settings_normalizes_fields_and_syncs_memory_and_disk() {
    let tmp = TempDir::new("core-settings-normalize");
    let (paths, core) = open_desktop_core(&tmp);

    let input = Settings {
        quality: "higher".into(),
        local_folders: vec!["/tmp/slim-music-music".into()],
        volume: f64::NAN,
        shuffle: true,
        repeat: "loop".into(),
        cache_enabled: true,
        audio_cache_max_mb: 1,
        accent: "purple".into(),
        theme_appearance: "sepia".into(),
    };
    core.save_settings(input).expect("保存归一化设置失败");

    let memory = core.get_settings();
    assert_eq!(memory.quality, "higher");
    assert_eq!(memory.local_folders, vec!["/tmp/slim-music-music".to_string()]);
    assert_eq!(memory.volume, 0.8);
    assert!(memory.shuffle);
    assert_eq!(memory.repeat, "off");
    assert!(memory.cache_enabled);
    assert_eq!(memory.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_MIN);
    assert_eq!(memory.accent, "red");
    assert_eq!(memory.theme_appearance, "system");

    let disk: Value =
        serde_json::from_str(&fs::read_to_string(paths.settings_file()).unwrap()).unwrap();
    assert_eq!(disk.get("quality").and_then(Value::as_str), Some("higher"));
    assert_eq!(disk.get("volume").and_then(Value::as_f64), Some(0.8));
    assert_eq!(disk.get("shuffle").and_then(Value::as_bool), Some(true));
    assert_eq!(disk.get("repeat").and_then(Value::as_str), Some("off"));
    assert_eq!(
        disk.get("audioCacheMaxMb").and_then(Value::as_u64),
        Some(AUDIO_CACHE_MAX_MB_MIN)
    );
    assert_eq!(disk.get("accent").and_then(Value::as_str), Some("red"));
    assert_eq!(
        disk.get("themeAppearance").and_then(Value::as_str),
        Some("system")
    );
    assert_eq!(
        disk.get("localFolders")
            .and_then(Value::as_array)
            .and_then(|a| a.first())
            .and_then(Value::as_str),
        Some("/tmp/slim-music-music")
    );

    // 重新打开后归一化设置保持一致。
    let reopened = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    assert_settings_eq(&reopened.get_settings(), &memory);
}

#[test]
fn save_settings_shrinking_audio_cache_limit_evicts_files() {
    let tmp = TempDir::new("core-cache-trim");
    let paths = AppPaths::desktop(tmp.path().join("data"));
    let audio_dir = paths.net_cache_dir().join("audio");

    // 用稀疏文件构造 > 100MB 的超限缓存，按 LRU 先淘汰较旧文件。
    let old_file = audio_dir.join("1_exhigh.mp3");
    let new_file = audio_dir.join("2_exhigh.mp3");
    write_sparse(&old_file, 51 * MB);
    write_sparse(&new_file, 50 * MB);
    fs::write(
        audio_dir.join(".lru.json"),
        serde_json::to_string(&json!({
            "1_exhigh.mp3": 1_000u64,
            "2_exhigh.mp3": 2_000u64
        }))
        .unwrap(),
    )
    .unwrap();

    let core = SlimCore::open_with_options(paths.clone(), no_watch()).expect("打开核心失败");
    let before = core.cache_stats();
    assert_eq!(before.audio_files, 2);
    assert!(before.audio_bytes >= 101 * MB);

    let mut settings = core.get_settings();
    assert_eq!(settings.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    settings.audio_cache_max_mb = AUDIO_CACHE_MAX_MB_MIN;
    core.save_settings(settings).expect("缩小缓存上限失败");

    assert_eq!(core.get_settings().audio_cache_max_mb, AUDIO_CACHE_MAX_MB_MIN);
    assert!(!old_file.exists(), "应淘汰最久未访问的缓存音频");
    assert!(new_file.exists(), "较新的缓存音频应保留");
    let after = core.cache_stats();
    assert_eq!(after.audio_files, 1);
    assert_eq!(after.audio_bytes, 50 * MB);
}

#[test]
fn save_settings_changing_local_folders_prunes_library() {
    let tmp = TempDir::new("core-folders-prune");
    let (paths, core) = open_desktop_core(&tmp);
    let music_a = tmp.path().join("music-a");
    let music_b = tmp.path().join("music-b");
    fs::create_dir_all(&music_a).unwrap();
    fs::create_dir_all(&music_b).unwrap();
    fs::write(music_a.join("晴天.mp3"), b"not real audio").unwrap();
    fs::write(music_b.join("夜曲.mp3"), b"not real audio").unwrap();

    let mut settings = core.get_settings();
    settings.local_folders = vec![
        music_a.to_string_lossy().into_owned(),
        music_b.to_string_lossy().into_owned(),
    ];
    core.save_settings(settings.clone()).unwrap();
    assert_eq!(core.scan_local().len(), 2);

    // 只保留 music-a，应立刻裁剪 music-b 的曲目并持久化。
    let keep_a = music_a.to_string_lossy().into_owned();
    settings.local_folders = vec![keep_a.clone()];
    core.save_settings(settings).unwrap();

    let sunny_expected = music_a.join("晴天.mp3").to_string_lossy().into_owned();
    let pruned = core.local_cached();
    assert_eq!(pruned.len(), 1);
    assert_eq!(pruned[0].track.title, "晴天");
    assert_eq!(pruned[0].track.path.as_deref(), Some(sunny_expected.as_str()));
    assert!(pruned[0]
        .track
        .path
        .as_deref()
        .is_some_and(|p| p.starts_with(keep_a.as_str())));

    let reopened = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    let persisted = reopened.local_cached();
    assert_eq!(persisted.len(), 1);
    assert_eq!(persisted[0].track.title, "晴天");
    let index_raw = fs::read_to_string(paths.local_index_file()).unwrap();
    assert!(!index_raw.contains("夜曲"));
}

// ==================== 会话、日志、缓存统计与清理 ====================

#[test]
fn playback_session_and_play_log_roundtrip() {
    let tmp = TempDir::new("core-playback-log");
    let (paths, core) = open_desktop_core(&tmp);

    assert!(core.get_playback_session().queue.is_empty());
    assert_eq!(core.read_play_log(), "");
    core.append_play_log("").unwrap();
    assert_eq!(core.read_play_log(), "");

    let session = PlaybackSession {
        queue: vec![ncm_track(101, "第一首"), ncm_track(102, "第二首")],
        order: vec![1, 0],
        pos: 1,
        current_time: 42.5,
        was_playing: true,
    };
    core.save_playback_session(session).expect("保存播放会话失败");

    let loaded = core.get_playback_session();
    assert_eq!(loaded.queue.len(), 2);
    assert_eq!(loaded.queue[0].title, "第一首");
    assert_eq!(loaded.queue[1].title, "第二首");
    assert_eq!(loaded.order, vec![1, 0]);
    assert_eq!(loaded.pos, 1);
    assert_eq!(loaded.current_time, 42.5);
    assert!(loaded.was_playing);

    let playback_json: Value =
        serde_json::from_str(&fs::read_to_string(paths.playback_file()).unwrap()).unwrap();
    assert_eq!(
        playback_json.get("currentTime").and_then(Value::as_f64),
        Some(42.5)
    );
    assert_eq!(
        playback_json.get("wasPlaying").and_then(Value::as_bool),
        Some(true)
    );
    assert_eq!(
        playback_json
            .get("order")
            .and_then(Value::as_array)
            .map(|a| a.len()),
        Some(2)
    );

    core.append_play_log("line1\n").unwrap();
    core.append_play_log("line2\n").unwrap();
    assert_eq!(core.read_play_log(), "line1\nline2\n");
    assert!(paths.play_log_file().is_file());
    core.clear_play_log().unwrap();
    assert_eq!(core.read_play_log(), "");
    assert!(!paths.play_log_file().exists());
    core.clear_play_log().unwrap();
}

#[test]
fn cache_stats_and_clear_roundtrip() {
    let tmp = TempDir::new("core-cache-stats");
    let paths = AppPaths::desktop(tmp.path().join("data"));
    let net_root = paths.net_cache_dir();
    fs::create_dir_all(net_root.join("meta")).unwrap();
    fs::create_dir_all(net_root.join("audio")).unwrap();
    fs::write(
        net_root.join("meta").join("playlists.json"),
        br#"{"savedAt":1700000000,"data":[]}"#,
    )
    .unwrap();
    let audio = net_root.join("audio").join("7_exhigh.mp3");
    fs::write(&audio, fake_audio_with_header(b"ID3")).unwrap();

    let core = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    let stats = core.cache_stats();
    assert_eq!(stats.audio_files, 1);
    assert_eq!(stats.audio_bytes, AUDIO_SIZE as u64);
    assert!(stats.meta_bytes > 0);
    assert_eq!(stats.total_bytes, stats.meta_bytes + stats.audio_bytes);

    let cleared = core.cache_clear().expect("清理缓存失败");
    assert_eq!(cleared.audio_files, 0);
    assert_eq!(cleared.audio_bytes, 0);
    assert_eq!(cleared.meta_bytes, 0);
    assert_eq!(cleared.total_bytes, 0);
    assert!(!audio.exists());
    assert!(!net_root.join("meta").join("playlists.json").exists());
    assert!(net_root.join("meta").is_dir());
    assert!(net_root.join("audio").is_dir());
    assert_eq!(core.cache_stats().total_bytes, 0);
}

// ==================== 本地歌单完整闭环 ====================

#[test]
fn local_playlists_full_crud_roundtrip() {
    let tmp = TempDir::new("core-local-playlists");
    let (paths, core) = open_desktop_core(&tmp);
    assert!(core.local_playlists_list().is_empty());

    assert!(core.local_playlist_create("   ".into()).is_err());
    let created = core.local_playlist_create("  我的播放列表  ".into()).unwrap();
    assert_eq!(created.name, "我的播放列表");
    assert!(created.tracks.is_empty());
    let id = created.id.clone();
    assert!(!id.is_empty());

    let track_a = ncm_track(1, "A");
    let track_b = ncm_track(2, "B");
    let track_c = ncm_track(3, "C");
    core.local_playlist_add_track(id.clone(), track_a.clone()).unwrap();
    core.local_playlist_add_track(id.clone(), track_b.clone()).unwrap();
    core.local_playlist_add_track(id.clone(), track_c.clone()).unwrap();
    let added_dup = core.local_playlist_add_track(id.clone(), track_a.clone()).unwrap();
    assert_eq!(added_dup.tracks.len(), 4);

    let renamed = core.local_playlist_rename(id.clone(), "  新名字 ".into()).unwrap();
    assert_eq!(renamed.name, "新名字");
    assert!(core.local_playlist_rename(id.clone(), " ".into()).is_err());

    // [A, B, C, A]：把 index 0 移到 2 -> [B, C, A, A]
    let moved = core.local_playlist_move_track(id.clone(), 0, 2).unwrap();
    let titles: Vec<_> = moved.tracks.iter().map(|t| t.title.as_str()).collect();
    assert_eq!(titles, vec!["B", "C", "A", "A"]);
    assert!(core.local_playlist_move_track(id.clone(), 0, 99).is_err());

    // 按 index 精确删除 C（index 1）
    let removed = core
        .local_playlist_remove_track(id.clone(), track_c.id.clone(), Some(1))
        .unwrap();
    assert_eq!(
        removed.tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(),
        vec!["B", "A", "A"]
    );
    // index 指向的曲目 id 不匹配时不按 index 错删，改按 track_id 查找；C 已不存在应报错。
    let err = core
        .local_playlist_remove_track(id.clone(), track_c.id.clone(), Some(0))
        .unwrap_err();
    assert!(!err.is_empty());
    let still = core.local_playlists_list();
    assert_eq!(still.len(), 1);
    assert_eq!(
        still[0].tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(),
        vec!["B", "A", "A"]
    );

    // 不带 index 按 track_id 删除 B
    let removed_b = core
        .local_playlist_remove_track(id.clone(), track_b.id.clone(), None)
        .unwrap();
    assert_eq!(removed_b.tracks.len(), 2);

    // 重新打开验证持久化
    let reopened = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    let reopened_list = reopened.local_playlists_list();
    assert_eq!(reopened_list.len(), 1);
    assert_eq!(reopened_list[0].id, id);
    assert_eq!(reopened_list[0].name, "新名字");
    assert_eq!(reopened_list[0].tracks.len(), 2);
    assert_eq!(reopened_list[0].tracks[0].title, "A");

    core.local_playlist_delete(id.clone()).unwrap();
    assert!(core.local_playlist_delete(id).is_err());
    assert!(core.local_playlists_list().is_empty());
    let reopened_after_delete = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    assert!(reopened_after_delete.local_playlists_list().is_empty());
}

// ==================== 本地歌词磁盘缓存与失效 ====================

#[test]
fn get_local_lyric_file_caches_and_invalidates_on_mtime_change() {
    let tmp = TempDir::new("core-local-lyric");
    let (paths, core) = open_desktop_core(&tmp);
    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();
    let audio = music.join("晴天.mp3");
    let lrc = music.join("晴天.lrc");
    fs::write(&audio, b"not real audio").unwrap();
    fs::write(&lrc, "[00:01.00]晴天\n[00:02.00]雨下整夜").unwrap();

    let audio_path = audio.to_string_lossy().into_owned();
    let first = core.get_local_lyric_file(audio_path.clone()).unwrap();
    assert_eq!(first.raw, "[00:01.00]晴天\n[00:02.00]雨下整夜");
    assert_eq!(first.lines.len(), 2);
    assert_eq!(first.lines[0].text, "晴天");

    let meta_dir = paths.net_cache_dir().join("meta");
    let cache_file = fs::read_dir(&meta_dir)
        .unwrap()
        .flatten()
        .map(|e| e.path())
        .find(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with("lyric_local3_"))
        })
        .expect("本地歌词应写入磁盘缓存");

    // 篡改缓存内容，证明第二次调用命中磁盘缓存而非重新读取 .lrc。
    let mut cached: Value =
        serde_json::from_str(&fs::read_to_string(&cache_file).unwrap()).unwrap();
    cached
        .get_mut("data")
        .and_then(|v| v.as_object_mut())
        .expect("缓存 data 应为对象")
        .insert("raw".to_string(), json!("CACHED_SENTINEL"));
    fs::write(&cache_file, serde_json::to_string(&cached).unwrap()).unwrap();
    let hit = core.get_local_lyric_file(audio_path.clone()).unwrap();
    assert_eq!(hit.raw, "CACHED_SENTINEL");

    // 修改 .lrc 并等待 mtime 毫秒变化：key 随 mtime 失效并读到新歌词。
    let old_mtime = slim_core::local::lyric_source_mtime(&audio_path);
    let new_lrc = "[00:10.00]新晴天\n[00:20.00]新歌词";
    let mut mtime_changed = false;
    for _ in 0..200 {
        std::thread::sleep(Duration::from_millis(10));
        fs::write(&lrc, new_lrc).unwrap();
        if slim_core::local::lyric_source_mtime(&audio_path) != old_mtime {
            mtime_changed = true;
            break;
        }
    }
    assert!(mtime_changed, "修改 .lrc 后 mtime 应变化");

    let second = core.get_local_lyric_file(audio_path.clone()).unwrap();
    assert_eq!(second.raw, new_lrc);
    assert_eq!(second.lines.len(), 2);
    assert_eq!(second.lines[0].text, "新晴天");
    assert_eq!(second.lines[1].text, "新歌词");

    let cache_count = fs::read_dir(&meta_dir)
        .unwrap()
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().starts_with("lyric_local3_"))
        .count();
    assert_eq!(cache_count, 2, "mtime 变化后应产生新的缓存项");

    // content:// 由宿主读取后走本地解析函数，核心不解析该协议。
    assert!(core.get_local_lyric_file("content://music/1".into()).is_err());
}

// ==================== 本地曲库扫描、缓存与 enrich ====================

#[test]
fn local_scan_cached_and_enrich_flow() {
    let tmp = TempDir::new("core-local-library");
    let (paths, core) = open_desktop_core(&tmp);
    assert!(core.local_cached().is_empty());

    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();
    let sunny_file = music.join("周杰伦 - 晴天.mp3");
    let nocturne_file = music.join("03 - 夜曲.flac");
    fs::write(&sunny_file, b"not real audio").unwrap();
    fs::write(&nocturne_file, b"not real audio").unwrap();
    let sunny_path = sunny_file.to_string_lossy().into_owned();

    let mut settings = core.get_settings();
    settings.local_folders = vec![music.to_string_lossy().into_owned()];
    core.save_settings(settings).unwrap();

    let scanned = core.scan_local();
    assert_eq!(scanned.len(), 2);
    let sunny = scanned
        .iter()
        .find(|t| t.track.title == "晴天")
        .expect("应扫描到晴天");
    assert_eq!(sunny.track.artists, vec!["周杰伦".to_string()]);
    assert_eq!(sunny.track.path.as_deref(), Some(sunny_path.as_str()));
    assert_eq!(sunny.sort_key, "qingtian");
    let nocturne = scanned
        .iter()
        .find(|t| t.track.title == "夜曲")
        .expect("应扫描到夜曲");
    assert_eq!(nocturne.track.track_no, Some(3));
    assert_eq!(nocturne.sort_key, "yequ");
    assert_eq!(scanned[0].track.title, "晴天");
    assert!(paths.local_index_file().is_file());

    let cached = core.local_cached();
    assert_eq!(cached.len(), 2);
    assert_eq!(cached[0].track.title, "晴天");

    // 重新打开后直接从索引秒开
    let reopened = SlimCore::open_with_options(paths.clone(), no_watch()).unwrap();
    let cached_again = reopened.local_cached();
    assert_eq!(cached_again.len(), 2);
    assert_eq!(cached_again[1].track.title, "夜曲");

    // 删除文件后重新扫描应移除对应曲目
    fs::remove_file(&nocturne_file).unwrap();
    let rescanned = core.scan_local();
    assert_eq!(rescanned.len(), 1);
    assert_eq!(rescanned[0].track.title, "晴天");

    // 本地曲目补充拼音搜索键，保持入参顺序（对齐歌单/喜欢列表展示顺序）
    let enriched = SlimCore::local_enrich(vec![
        Track {
            id: "local:zebra".into(),
            source: Source::Local,
            title: "斑马".into(),
            artists: vec!["周杰伦".into()],
            album: "叶惠美".into(),
            ..Default::default()
        },
        Track {
            id: "local:apple".into(),
            source: Source::Local,
            title: "苹果".into(),
            artists: vec!["测试艺人".into()],
            album: "专辑".into(),
            ..Default::default()
        },
    ]);
    assert_eq!(enriched.len(), 2);
    assert_eq!(enriched[0].track.title, "斑马");
    assert_eq!(enriched[1].track.title, "苹果");
    assert_eq!(enriched[0].sort_key, "banma");
    assert_eq!(enriched[0].artist_keys, vec!["周杰伦".to_string()]);
    assert!(enriched[0].search_key.contains("zhoujielun"));
    assert!(enriched[0].search_key.contains("banma"));
}

// ==================== 桌面监听：正常启动、订阅与快速干净析构 ====================

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[test]
fn watch_local_folders_open_subscribe_and_drop_fast() {
    let tmp = TempDir::new("core-watch-open");
    let paths = AppPaths::desktop(tmp.path().join("data"));
    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();
    fs::create_dir_all(paths.data_dir()).unwrap();

    // 预置真实目录，使 open 时监听线程立即订阅该目录。
    let initial = Settings {
        local_folders: vec![music.to_string_lossy().into_owned()],
        ..Settings::default()
    };
    fs::write(
        paths.settings_file(),
        serde_json::to_string_pretty(&initial).unwrap(),
    )
    .unwrap();

    let core = SlimCore::open(paths.clone()).expect("启用监听的 SlimCore::open 应正常启动");
    assert_eq!(core.paths().data_dir(), paths.data_dir());
    assert_eq!(
        core.get_settings().local_folders,
        vec![music.to_string_lossy().into_owned()]
    );

    let mut updates = core.subscribe_library_updates();
    assert!(matches!(
        updates.try_recv(),
        Err(tokio::sync::broadcast::error::TryRecvError::Empty)
    ));

    let started = Instant::now();
    drop(updates);
    drop(core);
    let elapsed = started.elapsed();
    assert!(
        elapsed < Duration::from_secs(1),
        "启用监听时 Drop 应快速干净，实际耗时 {elapsed:?}"
    );
}
