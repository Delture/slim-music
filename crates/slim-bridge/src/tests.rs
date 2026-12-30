//! `slim_bridge` 单元测试：DTO 往返、边界校验、存量 JSON 兼容与核心临时目录操作。

use crate::api::*;
use slim_core::model::{Source, Track};
use slim_core::settings::PlaybackSession;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new(tag: &str) -> Self {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "slim-bridge-unit-{tag}-{}-{stamp}-{seq}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&path);
        fs::create_dir_all(&path).expect("创建测试临时目录失败");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

fn temp_core(tmp: &TempDir) -> CoreHandle {
    let data_dir = tmp.path().join("data");
    let cache_dir = tmp.path().join("cache");
    open_core(
        data_dir.to_string_lossy().into_owned(),
        cache_dir.to_string_lossy().into_owned(),
        false,
    )
    .expect("打开临时核心失败")
}

fn assert_track_eq(a: &Track, b: &Track) {
    assert_eq!(a.id, b.id);
    assert_eq!(a.source, b.source);
    assert_eq!(a.title, b.title);
    assert_eq!(a.artists, b.artists);
    assert_eq!(a.album, b.album);
    assert_eq!(a.duration_ms, b.duration_ms);
    assert_eq!(a.cover, b.cover);
    assert_eq!(a.path, b.path);
    assert_eq!(a.ncm_id, b.ncm_id);
    assert_eq!(a.album_artist, b.album_artist);
    assert_eq!(a.track_no, b.track_no);
    assert_eq!(a.disc_no, b.disc_no);
    assert_eq!(a.year, b.year);
    assert_eq!(a.genre, b.genre);
    assert_eq!(a.added_ms, b.added_ms);
}

fn ok_settings() -> SettingsDto {
    SettingsDto {
        quality: "exhigh".to_string(),
        local_folders: vec![],
        volume: 0.8,
        shuffle: false,
        repeat: "off".to_string(),
        cache_enabled: true,
        audio_cache_max_mb: 2048,
        accent: "red".to_string(),
        theme_appearance: "system".to_string(),
    }
}

fn ok_netease_track() -> TrackDto {
    TrackDto {
        id: "ncm:1".to_string(),
        source: "netease".to_string(),
        title: "测试歌曲".to_string(),
        artists: vec!["歌手".to_string()],
        album: "专辑".to_string(),
        duration_ms: 1000,
        cover: None,
        path: None,
        ncm_id: Some(1),
        album_artist: None,
        track_no: None,
        disc_no: None,
        year: None,
        genre: None,
        added_ms: None,
    }
}

#[test]
fn track_dto_roundtrip_preserves_all_15_fields() {
    let track = Track {
        id: "local:/music/周杰伦 - 晴天.flac".to_string(),
        source: Source::Local,
        title: "晴天".to_string(),
        artists: vec!["周杰伦".to_string(), "Feat".to_string()],
        album: "叶惠美".to_string(),
        duration_ms: 269_000,
        cover: Some("/covers/晴天.jpg".to_string()),
        path: Some("/music/周杰伦 - 晴天.flac".to_string()),
        ncm_id: Some(186016),
        album_artist: Some("周杰伦".to_string()),
        track_no: Some(3),
        disc_no: Some(1),
        year: Some(2003),
        genre: Some("Pop".to_string()),
        added_ms: Some(1_700_000_000_123),
    };

    let dto = TrackDto::from(&track);
    assert_eq!(dto.id, track.id);
    assert_eq!(dto.source, "local");
    assert_eq!(dto.title, track.title);
    assert_eq!(dto.artists, track.artists);
    assert_eq!(dto.album, track.album);
    assert_eq!(dto.duration_ms, 269_000);
    assert_eq!(dto.cover, track.cover);
    assert_eq!(dto.path, track.path);
    assert_eq!(dto.ncm_id, track.ncm_id);
    assert_eq!(dto.album_artist, track.album_artist);
    assert_eq!(dto.track_no, track.track_no);
    assert_eq!(dto.disc_no, track.disc_no);
    assert_eq!(dto.year, track.year);
    assert_eq!(dto.genre, track.genre);
    assert_eq!(dto.added_ms, Some(1_700_000_000_123));

    let back = Track::try_from(dto).expect("DTO 转回 Track 失败");
    assert_track_eq(&back, &track);

    let netease = Track {
        id: "ncm:42".to_string(),
        source: Source::Netease,
        title: "云歌".to_string(),
        artists: vec![],
        album: "云专辑".to_string(),
        duration_ms: 0,
        cover: None,
        path: None,
        ncm_id: Some(42),
        ..Default::default()
    };
    let dto = TrackDto::from(&netease);
    assert_eq!(dto.source, "netease");
    let back = Track::try_from(dto).expect("网易云 DTO 转回失败");
    assert_track_eq(&back, &netease);
}

#[test]
fn track_dto_read_saturates_u64_values() {
    let track = Track {
        id: "ncm:7".to_string(),
        source: Source::Netease,
        title: "大数值".to_string(),
        artists: vec![],
        album: String::new(),
        duration_ms: u64::MAX,
        cover: None,
        path: None,
        ncm_id: Some(7),
        album_artist: None,
        track_no: None,
        disc_no: None,
        year: None,
        genre: None,
        added_ms: Some(u64::MAX),
    };
    let dto = TrackDto::from(&track);
    assert_eq!(dto.duration_ms, i64::MAX);
    assert_eq!(dto.added_ms, Some(i64::MAX));

    let session = PlaybackSession {
        queue: vec![],
        order: vec![usize::MAX],
        pos: -1,
        current_time: f64::NAN,
        was_playing: false,
    };
    let dto = PlaybackSessionDto::from(&session);
    assert_eq!(dto.order, vec![i64::try_from(usize::MAX).unwrap_or(i64::MAX)]);
    assert_eq!(dto.current_time, 0.0);

    let negative_time = PlaybackSession {
        queue: vec![],
        order: vec![],
        pos: -1,
        current_time: -3.0,
        was_playing: false,
    };
    assert_eq!(PlaybackSessionDto::from(&negative_time).current_time, 0.0);
}

#[test]
fn writes_reject_negative_and_out_of_range_values_without_corrupting_state() {
    let tmp = TempDir::new("validate");
    let handle = temp_core(&tmp);

    let settings = ok_settings();
    handle
        .save_settings(settings.clone())
        .expect("保存合法设置失败");
    let session = PlaybackSessionDto {
        queue: vec![ok_netease_track()],
        order: vec![0],
        pos: 0,
        current_time: 1.0,
        was_playing: false,
    };
    handle
        .save_playback_session(session.clone())
        .expect("保存合法会话失败");

    for (label, bad) in [
        ("audio_cache_max_mb", {
            let mut v = settings.clone();
            v.audio_cache_max_mb = -1;
            v
        }),
        ("volume_negative", {
            let mut v = settings.clone();
            v.volume = -0.1;
            v
        }),
        ("volume_nan", {
            let mut v = settings.clone();
            v.volume = f64::NAN;
            v
        }),
        ("volume_inf", {
            let mut v = settings.clone();
            v.volume = f64::INFINITY;
            v
        }),
        ("volume_too_large", {
            let mut v = settings.clone();
            v.volume = 1.5;
            v
        }),
    ] {
        let err = handle.save_settings(bad).unwrap_err();
        assert!(err.contains("audio_cache_max_mb") || err.contains("音量"), "{label}: {err}");
    }

    let mut bad = session.clone();
    bad.queue[0].duration_ms = -1;
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("duration_ms"));

    let mut bad = session.clone();
    bad.queue[0].added_ms = Some(-5);
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("added_ms"));

    let mut bad = session.clone();
    bad.queue[0].source = "unknown".to_string();
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("来源"));

    let mut bad = session.clone();
    bad.order = vec![-1];
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("order"));

    let mut bad = session.clone();
    bad.pos = -2;
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("pos"));

    let mut bad = session.clone();
    bad.pos = i64::from(i32::MAX) + 1;
    assert!(handle
        .save_playback_session(bad)
        .unwrap_err()
        .contains("pos"));

    // 写入 current_time 非有限或负值时归一化为 0，而非写入非法数值。
    let mut normalized = session.clone();
    normalized.current_time = -5.0;
    handle.save_playback_session(normalized).unwrap();
    assert_eq!(handle.get_playback_session().current_time, 0.0);

    let mut normalized = session.clone();
    normalized.current_time = f64::NAN;
    handle.save_playback_session(normalized).unwrap();
    assert_eq!(handle.get_playback_session().current_time, 0.0);

    // 重新保存合法基线，确认失败写入未破坏既有设置与会话。
    handle.save_settings(settings.clone()).unwrap();
    handle.save_playback_session(session.clone()).unwrap();
    assert_eq!(handle.get_settings(), settings);
    assert_eq!(handle.get_playback_session(), session);
}

#[test]
fn legacy_json_normalizes_settings_and_saturates_track_numbers() {
    let tmp = TempDir::new("legacy");
    let data_dir = tmp.path().join("data");
    let cache_dir = tmp.path().join("cache");
    fs::create_dir_all(&data_dir).unwrap();
    fs::write(
        data_dir.join("settings.json"),
        r#"{
  "quality": "unknown-q",
  "localFolders": ["/music"],
  "volume": 2.5,
  "shuffle": true,
  "repeat": "bogus",
  "cacheEnabled": false,
  "audioCacheMaxMb": 0,
  "accent": "bogus",
  "themeAppearance": "bogus"
}"#,
    )
    .unwrap();
    fs::write(
        data_dir.join("playback.json"),
        r#"{
  "queue": [{
    "id": "ncm:42",
    "source": "netease",
    "title": "旧歌",
    "artists": ["歌手"],
    "album": "旧专辑",
    "durationMs": 18446744073709551615,
    "cover": null,
    "path": null,
    "ncmId": 42,
    "albumArtist": "旧专辑艺人",
    "trackNo": 2,
    "discNo": 1,
    "year": 1999,
    "genre": "Rock",
    "addedMs": 18446744073709551615
  }],
  "order": [0],
  "pos": 0,
  "currentTime": -12.5,
  "wasPlaying": true
}"#,
    )
    .unwrap();

    let handle = open_core(
        data_dir.to_string_lossy().into_owned(),
        cache_dir.to_string_lossy().into_owned(),
        false,
    )
    .unwrap();

    let settings = handle.get_settings();
    assert_eq!(settings.quality, "exhigh");
    assert_eq!(settings.local_folders, vec!["/music".to_string()]);
    assert_eq!(settings.volume, 1.0);
    assert_eq!(settings.repeat, "off");
    assert!(!settings.cache_enabled);
    assert_eq!(settings.audio_cache_max_mb, 2048);
    assert_eq!(settings.accent, "red");
    assert_eq!(settings.theme_appearance, "system");

    let session = handle.get_playback_session();
    assert_eq!(session.queue.len(), 1);
    let track = &session.queue[0];
    assert_eq!(track.duration_ms, i64::MAX);
    assert_eq!(track.added_ms, Some(i64::MAX));
    assert_eq!(track.ncm_id, Some(42));
    assert_eq!(track.album_artist.as_deref(), Some("旧专辑艺人"));
    assert_eq!(track.track_no, Some(2));
    assert_eq!(track.disc_no, Some(1));
    assert_eq!(track.year, Some(1999));
    assert_eq!(track.genre.as_deref(), Some("Rock"));
    assert_eq!(session.order, vec![0]);
    assert_eq!(session.pos, 0);
    assert_eq!(session.current_time, 0.0);
    assert!(session.was_playing);
}

#[test]
fn temp_core_roundtrip_lyric_and_logout_removes_cookie() {
    let tmp = TempDir::new("core-ops");
    let data_dir = tmp.path().join("data");
    let cache_dir = tmp.path().join("cache");
    fs::create_dir_all(&data_dir).unwrap();
    fs::write(data_dir.join("cookie.txt"), "MUSIC_U=legacy_cookie").unwrap();
    let music_dir = tmp.path().join("music");
    fs::create_dir_all(&music_dir).unwrap();
    let audio_path = music_dir.join("song.mp3");
    fs::write(&audio_path, b"ID3fake-audio").unwrap();
    fs::write(
        music_dir.join("song.lrc"),
        "[00:01.20]第一行\n[00:03.40]第二行\n",
    )
    .unwrap();

    let handle = open_core(
        data_dir.to_string_lossy().into_owned(),
        cache_dir.to_string_lossy().into_owned(),
        false,
    )
    .unwrap();

    assert!(data_dir.is_dir());
    assert!(cache_dir.join("cache").join("audio").is_dir());
    assert!(cache_dir.join("cache").join("meta").is_dir());
    assert!(cache_dir.join("local_covers").is_dir());

    let settings = SettingsDto {
        quality: "lossless".to_string(),
        local_folders: vec![music_dir.to_string_lossy().into_owned()],
        volume: 0.42,
        shuffle: true,
        repeat: "all".to_string(),
        cache_enabled: true,
        audio_cache_max_mb: 256,
        accent: "terracotta".to_string(),
        theme_appearance: "dark".to_string(),
    };
    handle.save_settings(settings.clone()).unwrap();
    assert_eq!(handle.get_settings(), settings);

    let local_track = TrackDto {
        id: format!("local:{}", audio_path.to_string_lossy()),
        source: "local".to_string(),
        title: "本地歌".to_string(),
        artists: vec!["本地艺人".to_string()],
        album: "本地专辑".to_string(),
        duration_ms: 180_000,
        cover: Some("/covers/local.jpg".to_string()),
        path: Some(audio_path.to_string_lossy().into_owned()),
        ncm_id: Some(999),
        album_artist: Some("专辑艺人".to_string()),
        track_no: Some(7),
        disc_no: Some(1),
        year: Some(2024),
        genre: Some("Folk".to_string()),
        added_ms: Some(1_700_000_000_000),
    };
    let ncm_track = TrackDto {
        id: "ncm:42".to_string(),
        source: "netease".to_string(),
        title: "云歌".to_string(),
        artists: vec!["云艺人".to_string()],
        album: "云专辑".to_string(),
        duration_ms: 200_000,
        cover: Some("https://example.com/c.jpg".to_string()),
        path: None,
        ncm_id: Some(42),
        album_artist: None,
        track_no: None,
        disc_no: None,
        year: None,
        genre: None,
        added_ms: None,
    };
    let session = PlaybackSessionDto {
        queue: vec![local_track, ncm_track],
        order: vec![1, 0],
        pos: 1,
        current_time: 12.5,
        was_playing: true,
    };
    handle.save_playback_session(session.clone()).unwrap();
    assert_eq!(handle.get_playback_session(), session);

    let lyric = handle
        .get_local_lyric_file(audio_path.to_string_lossy().into_owned())
        .unwrap();
    assert_eq!(lyric.lines.len(), 2);
    assert_eq!(lyric.lines[0].time_ms, 1200);
    assert_eq!(lyric.lines[0].text, "第一行");
    assert_eq!(lyric.lines[1].time_ms, 3400);
    assert_eq!(lyric.lines[1].text, "第二行");

    assert!(data_dir.join("cookie.txt").exists());
    let runtime = tokio::runtime::Runtime::new().unwrap();
    runtime.block_on(handle.logout()).unwrap();
    assert!(
        !data_dir.join("cookie.txt").exists(),
        "logout 后应删除 cookie.txt"
    );
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[test]
fn library_update_pump_merges_lagged_and_stops_when_sink_closes() {
    use slim_core::local::ApplyResult;
    use tokio::sync::broadcast;

    let (tx, mut rx) = broadcast::channel(1);
    tx.send(ApplyResult {
        library_changed: false,
        lyrics_changed: vec!["/music/a.mp3".to_string()],
    })
    .unwrap();
    tx.send(ApplyResult {
        library_changed: false,
        lyrics_changed: vec!["/music/b.mp3".to_string()],
    })
    .unwrap();
    drop(tx);

    let mut out = Vec::new();
    crate::api::pump_library_updates(&mut rx, |dto| {
        out.push(dto);
        true
    });
    assert_eq!(
        out.first(),
        Some(&LibraryUpdateDto {
            library_changed: true,
            lyrics_changed: vec![],
        }),
        "Lagged 应合并推送一次 library_changed=true"
    );
    assert!(out.iter().skip(1).any(|dto| dto.lyrics_changed == vec!["/music/b.mp3".to_string()]));

    let (tx, mut rx) = broadcast::channel(2);
    tx.send(ApplyResult {
        library_changed: true,
        lyrics_changed: vec!["/music/c.mp3".to_string()],
    })
    .unwrap();
    let mut count = 0;
    crate::api::pump_library_updates(&mut rx, |dto| {
        count += 1;
        assert!(dto.library_changed);
        assert_eq!(dto.lyrics_changed, vec!["/music/c.mp3".to_string()]);
        false
    });
    assert_eq!(count, 1, "sink.add 失败后应立即退出");
    // 发送端仍存活时，sink 失败也必须退出而不阻塞。
    assert!(tx.send(ApplyResult::default()).is_ok());
}
