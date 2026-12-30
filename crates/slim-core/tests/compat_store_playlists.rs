mod support;
use support::TempDir;

use serde_json::Value;
use slim_core::{
    local_playlists::LocalPlaylistStore,
    model::{Source, Track},
    settings::{
        clamp_audio_cache_max_mb, sanitize_session, PlaybackSession, Settings, Store,
        AUDIO_CACHE_MAX_MB_DEFAULT, AUDIO_CACHE_MAX_MB_MAX, AUDIO_CACHE_MAX_MB_MIN,
        QUALITY_LEVELS,
    },
};
use std::{
    collections::HashSet,
    fs,
    path::{Path, PathBuf},
};

fn read_json(path: &Path) -> Value {
    let raw = fs::read_to_string(path)
        .unwrap_or_else(|e| panic!("读取 {} 失败: {e}", path.display()));
    serde_json::from_str(&raw)
        .unwrap_or_else(|e| panic!("解析 {} JSON 失败: {e}\n{raw}", path.display()))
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

fn ncm_track_missing_id(title: &str) -> Track {
    Track {
        id: format!("ncm:missing-{title}"),
        source: Source::Netease,
        title: title.to_string(),
        artists: vec![],
        album: String::new(),
        duration_ms: 0,
        cover: None,
        path: None,
        ncm_id: None,
        ..Default::default()
    }
}

fn local_track(path: &str, title: &str) -> Track {
    Track {
        id: format!("local:{path}"),
        source: Source::Local,
        title: title.to_string(),
        artists: vec!["本地艺人".into()],
        album: "本地专辑".into(),
        duration_ms: 180_000,
        cover: None,
        path: Some(path.to_string()),
        ncm_id: None,
        ..Default::default()
    }
}

fn track_ids(tracks: &[Track]) -> Vec<String> {
    tracks.iter().map(|t| t.id.clone()).collect()
}

fn valid_audio_path(tmp: &TempDir, name: &str) -> String {
    let path = tmp.path().join(name);
    fs::write(&path, b"fake audio bytes").unwrap();
    path.to_string_lossy().into_owned()
}

fn dead_audio_path(tmp: &TempDir, name: &str) -> String {
    let path = tmp.path().join(name);
    assert!(!path.exists());
    path.to_string_lossy().into_owned()
}

fn store_in(tmp: &TempDir, name: &str) -> (PathBuf, Store) {
    let dir = tmp.path().join(name);
    let store = Store::new(dir.clone());
    (dir, store)
}

// ==================== settings.json 兼容 ====================

#[test]
fn settings_missing_and_corrupt_file_fall_back_to_defaults() {
    let tmp = TempDir::new("settings-missing");
    let (dir, store) = store_in(&tmp, "store");
    let settings = store.load_settings();
    assert_eq!(settings.quality, "exhigh");
    assert!(settings.local_folders.is_empty());
    assert_eq!(settings.volume, 0.8);
    assert!(!settings.shuffle);
    assert_eq!(settings.repeat, "off");
    assert!(settings.cache_enabled);
    assert_eq!(settings.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(settings.accent, "red");
    assert_eq!(settings.theme_appearance, "system");
    assert!(!dir.join("settings.json").exists());

    let path = dir.join("settings.json");
    fs::write(&path, "{ 这不是合法 JSON").unwrap();
    let corrupt = store.load_settings();
    assert_eq!(corrupt.quality, "exhigh");
    assert_eq!(corrupt.volume, 0.8);
    assert_eq!(corrupt.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(fs::read_to_string(&path).unwrap(), "{ 这不是合法 JSON");
}

#[test]
fn settings_legacy_json_defaults_missing_fields_and_ignores_unknown_fields() {
    let tmp = TempDir::new("settings-legacy");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("settings.json");

    fs::write(
        &path,
        r#"{
  "quality": "lossless",
  "localFolders": ["/music/a", "/music/b"],
  "volume": 0.35,
  "cacheEnabled": false,
  "shuffle": true,
  "legacyUnknown": { "nested": [1, 2, 3] }
}"#,
    )
    .unwrap();
    let old = store.load_settings();
    assert_eq!(old.quality, "lossless");
    assert_eq!(
        old.local_folders,
        vec!["/music/a".to_string(), "/music/b".to_string()]
    );
    assert_eq!(old.volume, 0.35);
    assert!(old.shuffle);
    assert_eq!(old.repeat, "off");
    assert!(!old.cache_enabled);
    assert_eq!(old.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(old.accent, "red");
    assert_eq!(old.theme_appearance, "system");

    fs::write(&path, r#"{ "quality": "standard" }"#).unwrap();
    let minimal = store.load_settings();
    assert_eq!(minimal.quality, "standard");
    assert!(minimal.local_folders.is_empty());
    assert_eq!(minimal.volume, 0.8);
    assert!(!minimal.shuffle);
    assert_eq!(minimal.repeat, "off");
    assert!(minimal.cache_enabled);
    assert_eq!(minimal.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(minimal.accent, "red");
    assert_eq!(minimal.theme_appearance, "system");
}

#[test]
fn settings_invalid_fields_are_normalized_on_load() {
    let tmp = TempDir::new("settings-normalize-load");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("settings.json");

    fs::write(
        &path,
        r#"{
  "quality": "cd",
  "localFolders": ["/keep"],
  "volume": 1.75,
  "shuffle": true,
  "repeat": "loop",
  "cacheEnabled": false,
  "audioCacheMaxMb": 1,
  "accent": "purple",
  "themeAppearance": "sepia"
}"#,
    )
    .unwrap();
    let raw_before = fs::read(&path).unwrap();
    let s = store.load_settings();
    assert_eq!(s.quality, "exhigh");
    assert_eq!(s.local_folders, vec!["/keep".to_string()]);
    assert_eq!(s.volume, 1.0);
    assert!(s.shuffle);
    assert_eq!(s.repeat, "off");
    assert!(!s.cache_enabled);
    assert_eq!(s.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_MIN);
    assert_eq!(s.accent, "red");
    assert_eq!(s.theme_appearance, "system");
    assert_eq!(fs::read(&path).unwrap(), raw_before);

    fs::write(
        &path,
        r#"{
  "quality": "hires",
  "volume": -2.0,
  "cacheEnabled": true,
  "audioCacheMaxMb": 0,
  "repeat": "all",
  "accent": "terracotta",
  "themeAppearance": "dark"
}"#,
    )
    .unwrap();
    let s = store.load_settings();
    assert_eq!(s.quality, "hires");
    assert_eq!(s.volume, 0.0);
    assert_eq!(s.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(s.repeat, "all");
    assert_eq!(s.accent, "terracotta");
    assert_eq!(s.theme_appearance, "dark");

    fs::write(
        &path,
        r#"{ "quality": "standard", "volume": 0.5, "audioCacheMaxMb": 9999999 }"#,
    )
    .unwrap();
    let s = store.load_settings();
    assert_eq!(s.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_MAX);
}

#[test]
fn save_settings_normalizes_non_finite_volume_and_invalid_fields() {
    let tmp = TempDir::new("settings-save-normalize");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("settings.json");

    let mut input = Settings {
        quality: "hires".into(),
        repeat: "weird".into(),
        accent: "blue".into(),
        theme_appearance: "neon".into(),
        audio_cache_max_mb: 7,
        ..Default::default()
    };
    for bad_volume in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        input.volume = bad_volume;
        store.save_settings(&input).unwrap();
        let v = read_json(&path);
        assert_eq!(v["volume"].as_f64(), Some(0.8));
        assert_eq!(v["quality"], "hires");
        assert_eq!(v["repeat"], "off");
        assert_eq!(v["accent"], "red");
        assert_eq!(v["themeAppearance"], "system");
        assert_eq!(
            v["audioCacheMaxMb"].as_u64(),
            Some(AUDIO_CACHE_MAX_MB_MIN)
        );
    }

    let mut finite = Settings {
        quality: "standard".into(),
        volume: 3.5,
        audio_cache_max_mb: AUDIO_CACHE_MAX_MB_MAX + 100,
        ..Default::default()
    };
    store.save_settings(&finite).unwrap();
    let v = read_json(&path);
    assert_eq!(v["volume"].as_f64(), Some(1.0));
    assert_eq!(
        v["audioCacheMaxMb"].as_u64(),
        Some(AUDIO_CACHE_MAX_MB_MAX)
    );

    finite.volume = -0.25;
    finite.audio_cache_max_mb = 0;
    store.save_settings(&finite).unwrap();
    let loaded = store.load_settings();
    assert_eq!(loaded.volume, 0.0);
    assert_eq!(loaded.audio_cache_max_mb, AUDIO_CACHE_MAX_MB_DEFAULT);
}

#[test]
fn save_settings_rejects_invalid_quality_without_writing() {
    let tmp = TempDir::new("settings-invalid-quality");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("settings.json");

    let bad = Settings {
        quality: "ultra".into(),
        volume: 0.5,
        ..Default::default()
    };
    assert_eq!(store.save_settings(&bad).unwrap_err(), "未知音质: ultra");
    assert!(!path.exists());

    let sentinel = r#"{"quality":"standard","volume":0.2}"#;
    fs::write(&path, sentinel).unwrap();
    for invalid in ["", "EXHIGH", "hires ", "unknown"] {
        let bad = Settings {
            quality: invalid.to_string(),
            ..Default::default()
        };
        assert_eq!(
            store.save_settings(&bad).unwrap_err(),
            format!("未知音质: {invalid}")
        );
        assert_eq!(fs::read_to_string(&path).unwrap(), sentinel);
    }

    for quality in QUALITY_LEVELS {
        let valid = Settings {
            quality: quality.to_string(),
            ..Default::default()
        };
        store.save_settings(&valid).unwrap();
        assert_eq!(store.load_settings().quality, quality);
    }
}

#[test]
fn save_settings_writes_camel_case_and_load_never_overwrites_file() {
    let tmp = TempDir::new("settings-camel");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("settings.json");

    let input = Settings {
        quality: "lossless".into(),
        local_folders: vec!["/music/a".into()],
        volume: 0.42,
        shuffle: true,
        repeat: "all".into(),
        cache_enabled: false,
        audio_cache_max_mb: 512,
        accent: "terracotta".into(),
        theme_appearance: "dark".into(),
    };
    store.save_settings(&input).unwrap();

    let raw = fs::read_to_string(&path).unwrap();
    let v: Value = serde_json::from_str(&raw).unwrap();
    let obj = v.as_object().unwrap();
    for key in [
        "quality",
        "localFolders",
        "volume",
        "shuffle",
        "repeat",
        "cacheEnabled",
        "audioCacheMaxMb",
        "accent",
        "themeAppearance",
    ] {
        assert!(obj.contains_key(key), "缺少 camelCase 字段 {key}: {raw}");
    }
    for key in [
        "local_folders",
        "cache_enabled",
        "audio_cache_max_mb",
        "theme_appearance",
    ] {
        assert!(!obj.contains_key(key), "不应出现 snake_case 字段 {key}: {raw}");
    }
    assert_eq!(obj.len(), 9);
    assert_eq!(v["quality"], "lossless");
    assert_eq!(v["localFolders"], serde_json::json!(["/music/a"]));
    assert_eq!(v["volume"].as_f64(), Some(0.42));
    assert_eq!(v["shuffle"], serde_json::json!(true));
    assert_eq!(v["repeat"], "all");
    assert_eq!(v["cacheEnabled"], serde_json::json!(false));
    assert_eq!(v["audioCacheMaxMb"].as_u64(), Some(512));
    assert_eq!(v["accent"], "terracotta");
    assert_eq!(v["themeAppearance"], "dark");

    let loaded = store.load_settings();
    assert_eq!(loaded.quality, input.quality);
    assert_eq!(loaded.local_folders, input.local_folders);
    assert_eq!(loaded.volume, input.volume);
    assert_eq!(loaded.shuffle, input.shuffle);
    assert_eq!(loaded.repeat, input.repeat);
    assert_eq!(loaded.cache_enabled, input.cache_enabled);
    assert_eq!(loaded.audio_cache_max_mb, input.audio_cache_max_mb);
    assert_eq!(loaded.accent, input.accent);
    assert_eq!(loaded.theme_appearance, input.theme_appearance);
    assert_eq!(fs::read_to_string(&path).unwrap(), raw);

    let legacy = "{\n  \"quality\": \"hires\",\n  \"volume\": 9.0,\n  \"unknownOldField\": true\n}";
    fs::write(&path, legacy).unwrap();
    let loaded = store.load_settings();
    assert_eq!(loaded.quality, "hires");
    assert_eq!(loaded.volume, 1.0);
    assert_eq!(fs::read_to_string(&path).unwrap(), legacy);
}

#[test]
fn quality_levels_and_audio_cache_clamp_contract() {
    assert_eq!(
        QUALITY_LEVELS,
        ["standard", "higher", "exhigh", "lossless", "hires"]
    );
    assert_eq!(clamp_audio_cache_max_mb(0), AUDIO_CACHE_MAX_MB_DEFAULT);
    assert_eq!(
        clamp_audio_cache_max_mb(AUDIO_CACHE_MAX_MB_MIN - 1),
        AUDIO_CACHE_MAX_MB_MIN
    );
    assert_eq!(
        clamp_audio_cache_max_mb(AUDIO_CACHE_MAX_MB_MIN),
        AUDIO_CACHE_MAX_MB_MIN
    );
    assert_eq!(
        clamp_audio_cache_max_mb(AUDIO_CACHE_MAX_MB_DEFAULT),
        AUDIO_CACHE_MAX_MB_DEFAULT
    );
    assert_eq!(
        clamp_audio_cache_max_mb(AUDIO_CACHE_MAX_MB_MAX),
        AUDIO_CACHE_MAX_MB_MAX
    );
    assert_eq!(
        clamp_audio_cache_max_mb(AUDIO_CACHE_MAX_MB_MAX + 1),
        AUDIO_CACHE_MAX_MB_MAX
    );
}

// ==================== cookie.txt 兼容 ====================

#[test]
fn cookie_missing_whitespace_roundtrip_and_logout() {
    let tmp = TempDir::new("cookie");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("cookie.txt");

    assert_eq!(store.load_cookie(), None);
    assert!(!path.exists());

    fs::write(&path, "   \n\t  ").unwrap();
    assert_eq!(store.load_cookie(), None);
    fs::write(&path, "").unwrap();
    assert_eq!(store.load_cookie(), None);

    let raw = "  MUSIC_U=token_123; __csrf=csrf_456  \n";
    store.save_cookie(Some(raw)).unwrap();
    assert_eq!(fs::read_to_string(&path).unwrap(), raw);
    assert_eq!(store.load_cookie(), Some(raw.to_string()));

    store.save_cookie(Some("MUSIC_U=new")).unwrap();
    assert_eq!(store.load_cookie().as_deref(), Some("MUSIC_U=new"));

    store.save_cookie(None).unwrap();
    assert_eq!(store.load_cookie(), None);
    assert!(!path.exists());
    assert!(store.save_cookie(None).is_ok());
}

// ==================== playback.json 兼容 ====================

#[test]
fn sanitize_session_filters_mixed_tracks_remaps_order_and_follows_pos() {
    let tmp = TempDir::new("playback-sanitize");
    let valid = valid_audio_path(&tmp, "valid.mp3");
    let dead = dead_audio_path(&tmp, "missing.mp3");
    let content_uri = "content://media/external/audio/media/77";

    let session = PlaybackSession {
        queue: vec![
            local_track(&valid, "valid"),         // 0 -> 0
            local_track(&dead, "dead"),           // 1 移除
            local_track(content_uri, "content"),  // 2 -> 1
            ncm_track(101, "ncm-a"),              // 3 -> 2
            ncm_track_missing_id("ncm-bad"),      // 4 移除
            Track {
                id: "local:no-path".into(),
                source: Source::Local,
                title: "no-path".into(),
                ..Default::default()
            }, // 5 移除
            ncm_track(202, "ncm-c"), // 6 -> 3
        ],
        order: vec![4, 2, 0, 2, 99, 3, 1, 0, 6, 3],
        pos: 5, // 原 order[5] == 3，映射到新下标 2，位于 new_order [1, 0, 2, 3] 的第 2 位
        current_time: 42.5,
        was_playing: true,
    };
    let clean = sanitize_session(session);

    assert_eq!(
        clean.queue.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(),
        vec!["valid", "content", "ncm-a", "ncm-c"]
    );
    assert_eq!(clean.queue[1].path.as_deref(), Some(content_uri));
    assert_eq!(clean.order, vec![1, 0, 2, 3]);
    assert_eq!(clean.pos, 2);
    assert_eq!(clean.order[clean.pos as usize], 2);
    assert_eq!(clean.queue[clean.order[clean.pos as usize]].title, "ncm-a");
    assert_eq!(clean.order.len(), clean.queue.len());
    let mut sorted = clean.order.clone();
    sorted.sort_unstable();
    assert_eq!(sorted, vec![0, 1, 2, 3]);
    assert_eq!(clean.current_time, 42.5);
    assert!(clean.was_playing);
}

#[test]
fn sanitize_session_remaps_duplicate_out_of_range_and_missing_order_entries() {
    let clean = sanitize_session(PlaybackSession {
        queue: vec![ncm_track(1, "a"), ncm_track(2, "b"), ncm_track(3, "c")],
        order: vec![2, 2, 99, 0, 1, 1],
        pos: 0,
        current_time: 0.0,
        was_playing: false,
    });
    assert_eq!(clean.order, vec![2, 0, 1]);
    assert_eq!(clean.pos, 0);
    let mut sorted = clean.order.clone();
    sorted.sort_unstable();
    assert_eq!(sorted, vec![0, 1, 2]);

    let tmp = TempDir::new("playback-pos");
    let dead = dead_audio_path(&tmp, "dead.mp3");
    let natural = sanitize_session(PlaybackSession {
        queue: vec![
            local_track(&dead, "dead"),
            ncm_track(1, "a"),
            ncm_track(2, "b"),
        ],
        order: vec![0, 1, 2],
        pos: 2,
        current_time: 5.0,
        was_playing: false,
    });
    assert_eq!(natural.order, vec![0, 1]);
    assert_eq!(natural.pos, 1);
    assert_eq!(natural.queue[natural.order[natural.pos as usize] as usize].title, "b");

    let negative_pos = sanitize_session(PlaybackSession {
        queue: vec![ncm_track(1, "a")],
        order: vec![0],
        pos: -3,
        current_time: 1.0,
        was_playing: false,
    });
    assert_eq!(negative_pos.pos, 0);

    let out_of_range_pos = sanitize_session(PlaybackSession {
        queue: vec![ncm_track(1, "a")],
        order: vec![0],
        pos: 99,
        current_time: 1.0,
        was_playing: false,
    });
    assert_eq!(out_of_range_pos.pos, 0);

    let empty = sanitize_session(PlaybackSession {
        queue: vec![],
        order: vec![0, 1, 2],
        pos: 5,
        current_time: 3.0,
        was_playing: true,
    });
    assert!(empty.queue.is_empty());
    assert!(empty.order.is_empty());
    assert_eq!(empty.pos, -1);
    assert_eq!(empty.current_time, 3.0);
    assert!(empty.was_playing);

    let all_dead = sanitize_session(PlaybackSession {
        queue: vec![local_track(&dead, "dead")],
        order: vec![0],
        pos: 0,
        current_time: 8.0,
        was_playing: false,
    });
    assert!(all_dead.queue.is_empty());
    assert!(all_dead.order.is_empty());
    assert_eq!(all_dead.pos, -1);
}

#[test]
fn sanitize_session_truncates_to_500_before_filtering() {
    let queue: Vec<Track> = (0..505)
        .map(|i| ncm_track(i as i64 + 1, &format!("t{i}")))
        .collect();
    let clean = sanitize_session(PlaybackSession {
        queue,
        order: (0..505).rev().collect(),
        pos: 0,
        current_time: 1.25,
        was_playing: false,
    });
    assert_eq!(clean.queue.len(), 500);
    assert_eq!(clean.queue.first().unwrap().title, "t0");
    assert_eq!(clean.queue.last().unwrap().title, "t499");
    assert_eq!(clean.order.len(), 500);
    assert_eq!(clean.order[0], 499);
    let mut sorted = clean.order.clone();
    sorted.sort_unstable();
    assert_eq!(sorted, (0..500).collect::<Vec<_>>());
    assert_eq!(clean.pos, 0);
    assert_eq!(clean.current_time, 1.25);
}

#[test]
fn sanitize_session_normalizes_negative_and_non_finite_progress() {
    let base = PlaybackSession {
        queue: vec![ncm_track(1, "a")],
        order: vec![0],
        pos: 0,
        current_time: 0.0,
        was_playing: true,
    };
    for bad in [
        -1.0,
        -0.001,
        f64::NAN,
        f64::INFINITY,
        f64::NEG_INFINITY,
    ] {
        let clean = sanitize_session(PlaybackSession {
            current_time: bad,
            ..base.clone()
        });
        assert_eq!(clean.current_time, 0.0);
        assert!(clean.current_time.is_finite());
        assert!(clean.was_playing);
    }
    let valid = sanitize_session(PlaybackSession {
        current_time: 123.45,
        ..base.clone()
    });
    assert_eq!(valid.current_time, 123.45);
    let zero = sanitize_session(PlaybackSession {
        current_time: 0.0,
        ..base
    });
    assert_eq!(zero.current_time, 0.0);
}

#[test]
fn playback_store_roundtrip_sanitizes_mixed_sources_and_writes_camel_case() {
    let tmp = TempDir::new("playback-roundtrip");
    let (dir, store) = store_in(&tmp, "store");
    let valid = valid_audio_path(&tmp, "valid.mp3");
    let dead = dead_audio_path(&tmp, "dead.mp3");
    let content_uri = "content://media/external/audio/media/99";

    let session = PlaybackSession {
        queue: vec![
            local_track(&valid, "valid-local"),        // 0 -> 0
            local_track(&dead, "dead-local"),          // 1 移除
            local_track(content_uri, "content-local"), // 2 -> 1
            ncm_track(11, "ncm-ok"),                   // 3 -> 2
            ncm_track_missing_id("ncm-no-id"),         // 4 移除
        ],
        order: vec![4, 3, 1, 2, 0, 3, 99],
        pos: 3, // 原 order[3] == 2 -> 新下标 1 -> new_order [2, 1, 0] 的第 1 位
        current_time: 33.25,
        was_playing: true,
    };
    store.save_playback(&session).unwrap();
    let path = dir.join("playback.json");
    let raw = fs::read_to_string(&path).unwrap();
    let v: Value = serde_json::from_str(&raw).unwrap();

    assert_eq!(v["queue"].as_array().unwrap().len(), 3);
    assert_eq!(v["order"], serde_json::json!([2, 1, 0]));
    assert_eq!(v["pos"], serde_json::json!(1));
    assert_eq!(v["currentTime"].as_f64(), Some(33.25));
    assert_eq!(v["wasPlaying"], serde_json::json!(true));
    assert!(v.get("current_time").is_none());
    assert!(v.get("was_playing").is_none());
    assert_eq!(v["queue"][0]["title"], "valid-local");
    assert_eq!(v["queue"][1]["title"], "content-local");
    assert_eq!(v["queue"][1]["path"], content_uri);
    assert_eq!(v["queue"][2]["title"], "ncm-ok");
    assert_eq!(v["queue"][2]["ncmId"], serde_json::json!(11));
    assert!(v["queue"][0].get("durationMs").is_some());
    assert!(v["queue"][0].get("duration_ms").is_none());

    let loaded = store.load_playback();
    assert_eq!(
        loaded.queue.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(),
        vec!["valid-local", "content-local", "ncm-ok"]
    );
    assert_eq!(loaded.order, vec![2, 1, 0]);
    assert_eq!(loaded.pos, 1);
    assert_eq!(loaded.current_time, 33.25);
    assert!(loaded.was_playing);
    assert_eq!(loaded.queue[1].path.as_deref(), Some(content_uri));
    assert_eq!(loaded.queue[2].ncm_id, Some(11));

    let mut non_finite = session;
    non_finite.current_time = f64::NAN;
    store.save_playback(&non_finite).unwrap();
    let v = read_json(&path);
    assert_eq!(v["currentTime"].as_f64(), Some(0.0));
    assert_eq!(store.load_playback().current_time, 0.0);
}

#[test]
fn playback_load_accepts_legacy_json_and_sanitizes_bad_entries() {
    let tmp = TempDir::new("playback-legacy");
    let (dir, store) = store_in(&tmp, "store");
    let path = dir.join("playback.json");
    let content_uri = "content://media/external/audio/media/5";
    let content_id = format!("local:{content_uri}");
    let dead = dead_audio_path(&tmp, "missing-legacy.mp3");
    let dead_id = format!("local:{dead}");

    let legacy = serde_json::json!({
        "queue": [
            {
                "id": content_id,
                "source": "local",
                "title": "Android",
                "artists": ["A"],
                "album": "Al",
                "durationMs": 1000,
                "cover": null,
                "path": content_uri
            },
            {
                "id": "ncm:11",
                "source": "netease",
                "title": "NCM",
                "artists": ["B"],
                "album": "Al",
                "durationMs": 2000,
                "cover": null,
                "path": null,
                "ncmId": 11,
                "trackNo": 2,
                "addedMs": 1_700_000_000_000u64
            },
            {
                "id": "ncm:no-id",
                "source": "netease",
                "title": "NoId",
                "artists": [],
                "album": "",
                "durationMs": 0,
                "cover": null,
                "path": null
            },
            {
                "id": dead_id,
                "source": "local",
                "title": "Dead",
                "artists": [],
                "album": "",
                "durationMs": 0,
                "cover": null,
                "path": dead
            }
        ],
        "order": [2, 0, 3, 0, 99, 1],
        "pos": 5,
        "currentTime": 17.25,
        "wasPlaying": true
    });
    fs::write(&path, serde_json::to_string_pretty(&legacy).unwrap()).unwrap();

    let loaded = store.load_playback();
    assert_eq!(loaded.queue.len(), 2);
    let first = &loaded.queue[0];
    assert_eq!(first.title, "Android");
    assert_eq!(first.source, Source::Local);
    assert_eq!(first.path.as_deref(), Some(content_uri));
    assert!(first.ncm_id.is_none());
    assert!(first.album_artist.is_none());
    assert!(first.track_no.is_none());
    assert!(first.disc_no.is_none());
    assert!(first.year.is_none());
    assert!(first.genre.is_none());
    assert!(first.added_ms.is_none());

    let second = &loaded.queue[1];
    assert_eq!(second.title, "NCM");
    assert_eq!(second.ncm_id, Some(11));
    assert_eq!(second.track_no, Some(2));
    assert_eq!(second.added_ms, Some(1_700_000_000_000));

    assert_eq!(loaded.order, vec![0, 1]);
    assert_eq!(loaded.pos, 1);
    assert_eq!(loaded.current_time, 17.25);
    assert!(loaded.was_playing);

    let missing_dir = tmp.path().join("missing-store");
    let missing_store = Store::new(missing_dir.clone());
    let missing = missing_store.load_playback();
    assert!(missing.queue.is_empty());
    assert!(missing.order.is_empty());
    assert_eq!(missing.pos, 0);
    assert_eq!(missing.current_time, 0.0);
    assert!(!missing.was_playing);
    assert!(!missing_dir.join("playback.json").exists());

    fs::write(&path, "{ bad json").unwrap();
    let corrupt = store.load_playback();
    assert!(corrupt.queue.is_empty());
    assert_eq!(corrupt.pos, 0);
    assert_eq!(fs::read_to_string(&path).unwrap(), "{ bad json");

    fs::write(&path, r#"{ "queue": [] }"#).unwrap();
    let minimal = store.load_playback();
    assert!(minimal.queue.is_empty());
    assert!(minimal.order.is_empty());
    assert_eq!(minimal.pos, -1);
    assert_eq!(minimal.current_time, 0.0);
    assert!(!minimal.was_playing);
}

// ==================== local_playlists.json 兼容 ====================

#[test]
fn local_playlists_loads_legacy_json_preserving_tracks_and_extension_fields() {
    let tmp = TempDir::new("local-pl-legacy");
    let dir = tmp.path().to_path_buf();
    let path = dir.join("local_playlists.json");
    let legacy = serde_json::json!({
        "playlists": [{
            "id": "lp-legacy-1",
            "name": "旧歌单",
            "updatedAt": 1_700_000_000_000u64,
            "tracks": [
                {
                    "id": "local:/music/a.flac",
                    "source": "local",
                    "title": "A",
                    "artists": ["艺人甲"],
                    "album": "专辑甲",
                    "durationMs": 123456,
                    "cover": null,
                    "path": "/music/a.flac",
                    "ncmId": null
                },
                {
                    "id": "ncm:42",
                    "source": "netease",
                    "title": "B",
                    "artists": ["艺人乙"],
                    "album": "专辑乙",
                    "durationMs": 200000,
                    "cover": "https://example.com/cover.jpg",
                    "path": null,
                    "ncmId": 42,
                    "albumArtist": "群星",
                    "trackNo": 3,
                    "discNo": 1,
                    "year": 2020,
                    "genre": "Pop",
                    "addedMs": 1_700_000_000_123u64
                }
            ]
        }]
    });
    let raw = serde_json::to_string_pretty(&legacy).unwrap();
    fs::write(&path, raw.as_bytes()).unwrap();

    let store = LocalPlaylistStore::new(dir);
    let lists = store.list();
    assert_eq!(lists.len(), 1);
    let pl = lists.iter().next().expect("应加载一个歌单");
    assert_eq!(pl.id, "lp-legacy-1");
    assert_eq!(pl.name, "旧歌单");
    assert_eq!(pl.updated_at, 1_700_000_000_000);
    assert_eq!(pl.tracks.len(), 2);

    let first = &pl.tracks[0];
    assert_eq!(first.id, "local:/music/a.flac");
    assert_eq!(first.source, Source::Local);
    assert_eq!(first.title, "A");
    assert_eq!(first.artists, vec!["艺人甲".to_string()]);
    assert_eq!(first.album, "专辑甲");
    assert_eq!(first.duration_ms, 123456);
    assert!(first.cover.is_none());
    assert_eq!(first.path.as_deref(), Some("/music/a.flac"));
    assert!(first.ncm_id.is_none());
    assert!(first.album_artist.is_none());
    assert!(first.track_no.is_none());
    assert!(first.disc_no.is_none());
    assert!(first.year.is_none());
    assert!(first.genre.is_none());
    assert!(first.added_ms.is_none());

    let second = &pl.tracks[1];
    assert_eq!(second.id, "ncm:42");
    assert_eq!(second.source, Source::Netease);
    assert_eq!(second.cover.as_deref(), Some("https://example.com/cover.jpg"));
    assert_eq!(second.ncm_id, Some(42));
    assert_eq!(second.album_artist.as_deref(), Some("群星"));
    assert_eq!(second.track_no, Some(3));
    assert_eq!(second.disc_no, Some(1));
    assert_eq!(second.year, Some(2020));
    assert_eq!(second.genre.as_deref(), Some("Pop"));
    assert_eq!(second.added_ms, Some(1_700_000_000_123));
    assert_eq!(fs::read_to_string(&path).unwrap(), raw);
}

#[test]
fn local_playlists_crud_persists_duplicates_and_content_uri() {
    let tmp = TempDir::new("local-pl-crud");
    let dir = tmp.path().to_path_buf();
    let store = LocalPlaylistStore::new(dir.clone());
    assert_eq!(store.list().len(), 0);

    assert_eq!(
        store.create(String::new()).unwrap_err(),
        "名称不能为空"
    );
    assert_eq!(
        store.create("   \n".into()).unwrap_err(),
        "名称不能为空"
    );
    assert_eq!(store.list().len(), 0);

    let created = store.create("  我的歌单  ".into()).unwrap();
    assert!(created.id.starts_with("lp-"));
    assert_eq!(created.name, "我的歌单");
    assert!(created.tracks.is_empty());
    assert!(created.updated_at > 0);
    assert_eq!(store.list().len(), 1);

    assert_eq!(
        store.rename(&created.id, " \t ".into()).unwrap_err(),
        "名称不能为空"
    );
    assert_eq!(
        store.rename("missing-id", "新名".into()).unwrap_err(),
        "播放列表不存在"
    );
    let renamed = store.rename(&created.id, "  新名字  ".into()).unwrap();
    assert_eq!(renamed.name, "新名字");
    assert_eq!(renamed.id, created.id);

    let uri = "content://media/external/audio/media/321";
    let uri_track = local_track(uri, "Android 曲目");
    let added = store.add_track(&created.id, uri_track.clone()).unwrap();
    assert_eq!(added.tracks.len(), 1);
    assert_eq!(added.tracks[0].id, format!("local:{uri}"));
    assert_eq!(added.tracks[0].path.as_deref(), Some(uri));

    let dup = ncm_track(77, "重复曲目");
    let other = ncm_track(88, "另一首");
    store.add_track(&created.id, dup.clone()).unwrap();
    store.add_track(&created.id, dup.clone()).unwrap();
    let with_other = store.add_track(&created.id, other).unwrap();
    assert_eq!(with_other.tracks.len(), 4);
    assert_eq!(
        with_other.tracks.iter().filter(|t| t.id == "ncm:77").count(),
        2
    );

    let after_remove_dup = store.remove_track(&created.id, "ncm:77", Some(2)).unwrap();
    assert_eq!(
        track_ids(&after_remove_dup.tracks),
        vec![
            format!("local:{uri}"),
            "ncm:77".to_string(),
            "ncm:88".to_string()
        ]
    );

    let moved = store.move_track(&created.id, 2, 0).unwrap();
    assert_eq!(
        track_ids(&moved.tracks),
        vec![
            "ncm:88".to_string(),
            format!("local:{uri}"),
            "ncm:77".to_string()
        ]
    );
    assert_eq!(
        store.move_track(&created.id, 3, 0).unwrap_err(),
        "索引无效"
    );
    assert_eq!(
        store.move_track(&created.id, 0, 3).unwrap_err(),
        "索引无效"
    );
    assert_eq!(
        store
            .remove_track(&created.id, "ncm:999", None)
            .unwrap_err(),
        "列表中没有这首歌"
    );

    let reopened = LocalPlaylistStore::new(dir.clone());
    let lists = reopened.list();
    assert_eq!(lists.len(), 1);
    let persisted = lists.iter().next().expect("重新打开后应有一个歌单");
    assert_eq!(persisted.id, created.id);
    assert_eq!(persisted.name, "新名字");
    assert_eq!(
        track_ids(&persisted.tracks),
        vec![
            "ncm:88".to_string(),
            format!("local:{uri}"),
            "ncm:77".to_string()
        ]
    );
    assert_eq!(persisted.tracks[1].path.as_deref(), Some(uri));
    assert!(persisted.tracks[1].album_artist.is_none());

    let second = store.create("第二歌单".into()).unwrap();
    assert_eq!(store.list().len(), 2);
    store.delete(&created.id).unwrap();
    assert_eq!(
        store.delete(&created.id).unwrap_err(),
        "播放列表不存在"
    );
    assert_eq!(
        store.rename(&created.id, "不存在".into()).unwrap_err(),
        "播放列表不存在"
    );
    assert_eq!(
        store.add_track(&created.id, dup).unwrap_err(),
        "播放列表不存在"
    );

    let reopened_after_delete = LocalPlaylistStore::new(dir);
    let lists = reopened_after_delete.list();
    assert_eq!(lists.len(), 1);
    assert_eq!(lists.iter().next().unwrap().id, second.id);
}

#[test]
fn local_playlists_remove_track_rejects_mismatched_filtered_index() {
    let tmp = TempDir::new("local-pl-index");
    let store = LocalPlaylistStore::new(tmp.path().to_path_buf());
    let pl = store.create("筛选错位".into()).unwrap();
    for id in [10, 20, 30] {
        store
            .add_track(&pl.id, ncm_track(id, &format!("T{id}")))
            .unwrap();
    }
    let after = store.remove_track(&pl.id, "ncm:30", Some(0)).unwrap();
    assert_eq!(
        track_ids(&after.tracks),
        vec!["ncm:10".to_string(), "ncm:20".to_string()]
    );

    let pl2 = store.create("越界下标".into()).unwrap();
    store.add_track(&pl2.id, ncm_track(1, "A")).unwrap();
    store.add_track(&pl2.id, ncm_track(2, "B")).unwrap();
    store.add_track(&pl2.id, ncm_track(3, "C")).unwrap();

    let after = store.remove_track(&pl2.id, "ncm:2", Some(99)).unwrap();
    assert_eq!(
        track_ids(&after.tracks),
        vec!["ncm:1".to_string(), "ncm:3".to_string()]
    );

    let after = store.remove_track(&pl2.id, "ncm:3", Some(0)).unwrap();
    assert_eq!(track_ids(&after.tracks), vec!["ncm:1".to_string()]);

    let err = store.remove_track(&pl2.id, "ncm:999", Some(0)).unwrap_err();
    assert_eq!(err, "列表中没有这首歌");
    let lists = store.list();
    let current = lists.iter().find(|p| p.id == pl2.id).unwrap();
    assert_eq!(track_ids(&current.tracks), vec!["ncm:1".to_string()]);
}

#[test]
fn local_playlists_rapid_create_ids_are_unique() {
    let tmp = TempDir::new("local-pl-ids");
    let store = LocalPlaylistStore::new(tmp.path().to_path_buf());
    let mut ids = HashSet::new();
    for i in 0..50 {
        let pl = store.create(format!("快速 {i}")).unwrap();
        assert!(ids.insert(pl.id.clone()), "重复的歌单 ID: {}", pl.id);
    }
    assert_eq!(store.list().len(), 50);
}

#[test]
fn local_playlists_corrupt_file_falls_back_to_empty_and_recovers() {
    let tmp = TempDir::new("local-pl-corrupt");
    let dir = tmp.path().to_path_buf();
    let path = dir.join("local_playlists.json");
    fs::write(&path, "{ not valid json").unwrap();

    let store = LocalPlaylistStore::new(dir.clone());
    assert_eq!(store.list().len(), 0);
    assert_eq!(fs::read_to_string(&path).unwrap(), "{ not valid json");

    let pl = store.create("恢复后的歌单".into()).unwrap();
    assert_eq!(store.list().len(), 1);
    let saved = read_json(&path);
    assert_eq!(saved["playlists"].as_array().unwrap().len(), 1);
    assert_eq!(saved["playlists"][0]["name"], "恢复后的歌单");
    assert_eq!(saved["playlists"][0]["id"], pl.id);

    let reopened = LocalPlaylistStore::new(dir.clone());
    assert_eq!(reopened.list().len(), 1);
    assert_eq!(reopened.list().iter().next().unwrap().id, pl.id);

    fs::write(&path, r#"{ "playlists": "oops" }"#).unwrap();
    let fallback = LocalPlaylistStore::new(dir);
    assert_eq!(fallback.list().len(), 0);
}
