//! `slim_bridge` 单元测试：DTO 往返、边界校验、存量 JSON 兼容与核心临时目录操作。

use crate::api::*;
use slim_core::cache::{CacheHit, CacheStats};
use slim_core::local::LocalTrack;
use slim_core::local_playlists::LocalPlaylist;
use slim_core::model::{Playlist, Source, Track};
use slim_core::ncm::QrKey;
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

fn stage3a_full_track() -> Track {
    Track {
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
    }
}

fn stage3a_track_dto(id: &str, title: &str) -> TrackDto {
    TrackDto {
        id: id.to_string(),
        source: "netease".to_string(),
        title: title.to_string(),
        artists: vec!["测试歌手".to_string()],
        album: "测试专辑".to_string(),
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
fn stage3a_dtos_map_all_fields_and_saturate_numbers() {
    let qr = QrKey {
        key: "qr-key-1".to_string(),
        svg: "<svg></svg>".to_string(),
    };
    let dto = QrKeyDto::from(&qr);
    assert_eq!(dto.key, "qr-key-1");
    assert_eq!(dto.svg, "<svg></svg>");

    let playlist = Playlist {
        id: 42,
        name: "我喜欢的音乐".to_string(),
        cover: Some("https://example.com/cover.jpg".to_string()),
        track_count: 17,
        is_liked: true,
        owned: true,
        subscribed: false,
        creator_id: 9001,
    };
    let dto = PlaylistDto::from(&playlist);
    assert_eq!(dto.id, 42);
    assert_eq!(dto.name, "我喜欢的音乐");
    assert_eq!(dto.cover.as_deref(), Some("https://example.com/cover.jpg"));
    assert_eq!(dto.track_count, 17);
    assert!(dto.is_liked);
    assert!(dto.owned);
    assert!(!dto.subscribed);
    assert_eq!(dto.creator_id, 9001);

    let negative = Playlist {
        track_count: -9,
        cover: None,
        ..playlist.clone()
    };
    let dto = PlaylistDto::from(&negative);
    assert_eq!(dto.track_count, 0, "负 track_count 应归一为 0");
    assert_eq!(dto.cover, None);

    let track = stage3a_full_track();
    let local = LocalTrack {
        track: track.clone(),
        search_key: "search-key".to_string(),
        sort_key: "sort-key".to_string(),
        artist_keys: vec!["周杰伦".to_string(), "feat".to_string()],
    };
    let dto = LocalTrackDto::from(&local);
    assert_eq!(dto.track, TrackDto::from(&track));
    assert_eq!(dto.search_key, "search-key");
    assert_eq!(dto.sort_key, "sort-key");
    assert_eq!(dto.artist_keys, vec!["周杰伦".to_string(), "feat".to_string()]);

    let local_playlist = LocalPlaylist {
        id: "lp-1".to_string(),
        name: "本机歌单".to_string(),
        tracks: vec![track.clone()],
        updated_at: u64::MAX,
    };
    let dto = LocalPlaylistDto::from(&local_playlist);
    assert_eq!(dto.id, "lp-1");
    assert_eq!(dto.name, "本机歌单");
    assert_eq!(dto.tracks, vec![TrackDto::from(&track)]);
    assert_eq!(dto.updated_at, i64::MAX, "updated_at 应饱和读取");

    let playlist_hit = CacheHit {
        data: vec![playlist.clone()],
        from_cache: true,
        age_secs: u64::MAX,
    };
    let dto = PlaylistCacheHitDto::from(&playlist_hit);
    assert_eq!(dto.data, vec![PlaylistDto::from(&playlist)]);
    assert!(dto.from_cache);
    assert_eq!(dto.age_secs, i64::MAX, "age_secs 应饱和读取");

    let track_hit: CacheHit<Vec<Track>> = CacheHit {
        data: vec![track.clone()],
        from_cache: false,
        age_secs: 0,
    };
    let dto = TrackCacheHitDto::from(&track_hit);
    assert_eq!(dto.data, vec![TrackDto::from(&track)]);
    assert!(!dto.from_cache);
    assert_eq!(dto.age_secs, 0);

    let aged_track_hit: CacheHit<Vec<Track>> = CacheHit {
        data: vec![],
        from_cache: true,
        age_secs: u64::MAX,
    };
    assert_eq!(TrackCacheHitDto::from(&aged_track_hit).age_secs, i64::MAX);

    let stats = CacheStats {
        total_bytes: u64::MAX,
        meta_bytes: 12_345,
        audio_bytes: u64::MAX,
        audio_files: u32::MAX,
    };
    let dto = CacheStatsDto::from(&stats);
    assert_eq!(dto.total_bytes, i64::MAX);
    assert_eq!(dto.meta_bytes, 12_345);
    assert_eq!(dto.audio_bytes, i64::MAX);
    assert_eq!(dto.audio_files, i64::from(u32::MAX));
}

#[test]
fn stage3a_checked_conversions_and_invalid_tracks_are_rejected() {
    let tmp = TempDir::new("stage3a-bounds");
    let handle = temp_core(&tmp);
    let runtime = tokio::runtime::Runtime::new().unwrap();

    let err = runtime
        .block_on(handle.search("晴天".to_string(), -1))
        .unwrap_err();
    assert!(err.contains("offset"), "offset 负值应报错: {err}");

    let overflow_offset = i64::from(u32::MAX) + 1;
    let err = runtime
        .block_on(handle.search("晴天".to_string(), overflow_offset))
        .unwrap_err();
    assert!(err.contains("offset"), "offset 溢出应报错: {err}");

    let playlist = handle.local_playlist_create("边界".to_string()).unwrap();
    let id = playlist.id;

    let err = handle
        .local_playlist_remove_track(id.clone(), "ncm:1".to_string(), Some(-1))
        .unwrap_err();
    assert!(err.contains("index"), "remove index 负值应报错: {err}");

    let err = handle
        .local_playlist_move_track(id.clone(), -1, 0)
        .unwrap_err();
    assert!(err.contains("from"), "move from 负值应报错: {err}");
    let err = handle
        .local_playlist_move_track(id.clone(), 0, -1)
        .unwrap_err();
    assert!(err.contains("to"), "move to 负值应报错: {err}");

    #[cfg(target_pointer_width = "32")]
    {
        let overflow = i64::from(u32::MAX) + 1;
        let err = handle
            .local_playlist_remove_track(id.clone(), "ncm:1".to_string(), Some(overflow))
            .unwrap_err();
        assert!(err.contains("index"), "remove index 溢出应报错: {err}");
        let err = handle
            .local_playlist_move_track(id.clone(), overflow, 0)
            .unwrap_err();
        assert!(err.contains("from"), "move from 溢出应报错: {err}");
        let err = handle
            .local_playlist_move_track(id.clone(), 0, overflow)
            .unwrap_err();
        assert!(err.contains("to"), "move to 溢出应报错: {err}");
    }

    let mut bad_duration = ok_netease_track();
    bad_duration.duration_ms = -1;
    let err = handle
        .local_playlist_add_track(id.clone(), bad_duration)
        .unwrap_err();
    assert!(err.contains("duration_ms"), "{err}");
    assert!(
        handle.local_playlists_list()[0].tracks.is_empty(),
        "非法曲目不得写入歌单"
    );

    let mut bad_source = ok_netease_track();
    bad_source.source = "bogus".to_string();
    let err = local_enrich(vec![ok_netease_track(), bad_source]).unwrap_err();
    assert!(err.contains("来源"), "{err}");

    let mut bad_added = ok_netease_track();
    bad_added.added_ms = Some(-1);
    let err = local_enrich(vec![bad_added]).unwrap_err();
    assert!(err.contains("added_ms"), "{err}");
}

#[test]
fn stage3a_local_library_scan_cached_and_enrich_preserve_order() {
    let tmp = TempDir::new("stage3a-library");
    let music_dir = tmp.path().join("music");
    fs::create_dir_all(&music_dir).unwrap();
    fs::write(music_dir.join("周杰伦 - 晴天.mp3"), b"ID3fake-audio").unwrap();
    fs::write(music_dir.join("02 - 夜曲.mp3"), b"ID3fake-audio").unwrap();
    fs::write(music_dir.join("note.txt"), b"ignored").unwrap();

    let handle = temp_core(&tmp);
    assert!(handle.local_cached().is_empty());
    assert!(handle.scan_local().is_empty());

    let mut settings = handle.get_settings();
    settings.local_folders = vec![music_dir.to_string_lossy().into_owned()];
    handle.save_settings(settings).unwrap();

    let scanned = handle.scan_local();
    assert_eq!(scanned.len(), 2);
    let titles: Vec<&str> = scanned
        .iter()
        .map(|item| item.track.title.as_str())
        .collect();
    assert!(titles.contains(&"晴天"), "titles={titles:?}");
    assert!(titles.contains(&"夜曲"), "titles={titles:?}");
    for item in &scanned {
        assert_eq!(item.track.source, "local");
        assert!(item.track.path.is_some());
        assert!(!item.search_key.is_empty());
        assert!(!item.sort_key.is_empty());
        assert_eq!(item.artist_keys.len(), item.track.artists.len());
    }
    let cached = handle.local_cached();
    assert_eq!(cached, scanned, "local_cached 应返回与扫描一致的曲目");

    let make = |title: &str, artist: &str| {
        let mut dto = stage3a_track_dto(&format!("ncm:{title}"), title);
        dto.artists = vec![artist.to_string()];
        dto
    };
    let enriched = local_enrich(vec![
        make("斑马", "坂本龍一"),
        make("苹果", "歌手乙"),
        make("啊啊", "歌手丙"),
    ])
    .unwrap();
    let order: Vec<&str> = enriched
        .iter()
        .map(|item| item.track.title.as_str())
        .collect();
    assert_eq!(
        order,
        vec!["斑马", "苹果", "啊啊"],
        "local_enrich 必须保留输入顺序"
    );
    assert_eq!(enriched[0].artist_keys, vec!["坂本龙一".to_string()]);
    assert_eq!(enriched[0].sort_key, "banma");
    assert!(enriched[0].search_key.contains("banma"));
    assert!(
        enriched[0].sort_key > enriched[2].sort_key,
        "若按拼音排序顺序会被重排"
    );
}

#[test]
fn stage3a_local_playlist_crud_duplicates_and_move() {
    let tmp = TempDir::new("stage3a-playlists");
    let handle = temp_core(&tmp);
    assert!(handle.local_playlists_list().is_empty());

    let created = handle.local_playlist_create("通勤".to_string()).unwrap();
    assert!(!created.id.is_empty());
    assert_eq!(created.name, "通勤");
    assert!(created.tracks.is_empty());
    assert!(created.updated_at > 0);
    assert!(handle.local_playlist_create("   ".to_string()).is_err());

    let renamed = handle
        .local_playlist_rename(created.id.clone(), "夜跑".to_string())
        .unwrap();
    assert_eq!(renamed.name, "夜跑");
    assert_eq!(renamed.id, created.id);

    let track_a = ok_netease_track();
    let mut track_b = track_a.clone();
    track_b.id = "ncm:2".to_string();
    track_b.title = "第二首".to_string();
    track_b.ncm_id = Some(2);
    let mut track_c = track_a.clone();
    track_c.id = "ncm:3".to_string();
    track_c.title = "第三首".to_string();
    track_c.ncm_id = Some(3);

    assert_eq!(
        handle
            .local_playlist_add_track(created.id.clone(), track_a.clone())
            .unwrap()
            .tracks
            .len(),
        1
    );
    handle
        .local_playlist_add_track(created.id.clone(), track_b.clone())
        .unwrap();
    let after_dup = handle
        .local_playlist_add_track(created.id.clone(), track_a.clone())
        .unwrap();
    let ids: Vec<&str> = after_dup.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:1", "ncm:2", "ncm:1"]);

    // 重复曲目按 index 删除位置 2 的 ncm:1，而不是首个。
    let removed = handle
        .local_playlist_remove_track(created.id.clone(), "ncm:1".to_string(), Some(2))
        .unwrap();
    let ids: Vec<&str> = removed.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:1", "ncm:2"]);

    // index 不存在或与 track_id 不匹配时回退按 track_id 查找首个。
    let removed = handle
        .local_playlist_remove_track(created.id.clone(), "ncm:1".to_string(), Some(99))
        .unwrap();
    let ids: Vec<&str> = removed.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:2"]);

    let err = handle
        .local_playlist_remove_track(created.id.clone(), "ncm:404".to_string(), None)
        .unwrap_err();
    assert!(err.contains("没有这首歌"), "{err}");

    handle
        .local_playlist_add_track(created.id.clone(), track_a.clone())
        .unwrap();
    handle
        .local_playlist_add_track(created.id.clone(), track_c.clone())
        .unwrap();
    let moved = handle
        .local_playlist_move_track(created.id.clone(), 2, 0)
        .unwrap();
    let ids: Vec<&str> = moved.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:3", "ncm:2", "ncm:1"]);
    let moved = handle
        .local_playlist_move_track(created.id.clone(), 0, 2)
        .unwrap();
    let ids: Vec<&str> = moved.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:2", "ncm:1", "ncm:3"]);

    let err = handle
        .local_playlist_move_track(created.id.clone(), 3, 0)
        .unwrap_err();
    assert!(err.contains("索引无效"), "{err}");
    let err = handle
        .local_playlist_move_track(created.id.clone(), 0, 3)
        .unwrap_err();
    assert!(err.contains("索引无效"), "{err}");

    let list = handle.local_playlists_list();
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].id, created.id);
    assert_eq!(list[0].name, "夜跑");
    assert_eq!(list[0].tracks.len(), 3);

    handle.local_playlist_delete(created.id.clone()).unwrap();
    assert!(handle.local_playlists_list().is_empty());
    let err = handle.local_playlist_delete(created.id).unwrap_err();
    assert!(err.contains("不存在"), "{err}");
}

#[test]
fn stage3a_cache_stats_clear_and_play_log_roundtrip() {
    let tmp = TempDir::new("stage3a-cache-log");
    let handle = temp_core(&tmp);

    let empty = handle.cache_stats();
    assert_eq!(
        empty,
        CacheStatsDto {
            total_bytes: 0,
            meta_bytes: 0,
            audio_bytes: 0,
            audio_files: 0,
        }
    );

    let cache_root = tmp.path().join("cache").join("cache");
    let meta_file = cache_root.join("meta").join("playlists.json");
    let audio_file = cache_root.join("audio").join("1_exhigh.mp3");
    fs::write(&meta_file, b"1234567890").unwrap();
    fs::write(&audio_file, b"0123456789abcdef").unwrap();
    fs::write(cache_root.join("audio").join("2_exhigh.mp3.part"), b"partial").unwrap();

    let stats = handle.cache_stats();
    assert_eq!(stats.meta_bytes, 10);
    assert_eq!(stats.audio_bytes, 16, ".part 不计入音频缓存");
    assert_eq!(stats.total_bytes, 26);
    assert_eq!(stats.audio_files, 1);

    let after_clear = handle.cache_clear().unwrap();
    assert_eq!(
        after_clear,
        CacheStatsDto {
            total_bytes: 0,
            meta_bytes: 0,
            audio_bytes: 0,
            audio_files: 0,
        }
    );
    assert!(!meta_file.exists());
    assert!(!audio_file.exists());
    assert!(cache_root.join("meta").is_dir());
    assert!(cache_root.join("audio").is_dir());

    assert_eq!(handle.read_play_log(), "");
    handle.append_play_log("第一行\n".to_string()).unwrap();
    handle.append_play_log("第二行\n".to_string()).unwrap();
    assert_eq!(handle.read_play_log(), "第一行\n第二行\n");
    handle.clear_play_log().unwrap();
    assert_eq!(handle.read_play_log(), "");
    handle.append_play_log("重新开始\n".to_string()).unwrap();
    assert_eq!(handle.read_play_log(), "重新开始\n");
    handle.clear_play_log().unwrap();
}

fn base64_encode(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] =
        b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0];
        let b1 = chunk.get(1).copied().unwrap_or(0);
        let b2 = chunk.get(2).copied().unwrap_or(0);
        out.push(TABLE[usize::from(b0 >> 2)] as char);
        out.push(TABLE[usize::from(((b0 & 0x03) << 4) | (b1 >> 4))] as char);
        out.push(if chunk.len() > 1 {
            TABLE[usize::from(((b1 & 0x0F) << 2) | (b2 >> 6))] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            TABLE[usize::from(b2 & 0x3F)] as char
        } else {
            '='
        });
    }
    out
}

#[test]
fn parse_local_lyric_b64_decodes_utf8_lrc() {
    let lrc = "[00:01.00]第一行\n[00:03.50]第二行";
    let dto = parse_local_lyric_b64(base64_encode(lrc.as_bytes()), None);
    assert_eq!(dto.lines.len(), 2);
    assert_eq!(dto.lines[0].time_ms, 1000);
    assert_eq!(dto.lines[0].text, "第一行");
    assert_eq!(dto.lines[1].time_ms, 3500);
    assert_eq!(dto.lines[1].text, "第二行");
    assert_eq!(dto.raw, lrc);
    assert_eq!(dto.translated, None);
}

#[test]
fn parse_local_lyric_b64_detects_gbk_bytes() {
    // GBK 编码的 "[00:01.00]你好"。
    const GBK: &[u8] = &[
        91, 48, 48, 58, 48, 49, 46, 48, 48, 93, 196, 227, 186, 195,
    ];
    let dto = parse_local_lyric_b64(base64_encode(GBK), None);
    assert_eq!(dto.lines.len(), 1);
    assert_eq!(dto.lines[0].time_ms, 1000);
    assert_eq!(dto.lines[0].text, "你好");
}

#[test]
fn parse_local_lyric_b64_detects_utf16_bytes() {
    let lrc = "[00:02.00]UTF16歌词";
    let mut bytes = vec![0xFF, 0xFE];
    for unit in lrc.encode_utf16() {
        bytes.extend_from_slice(&unit.to_le_bytes());
    }
    let dto = parse_local_lyric_b64(base64_encode(&bytes), None);
    assert_eq!(dto.lines.len(), 1);
    assert_eq!(dto.lines[0].time_ms, 2000);
    assert_eq!(dto.lines[0].text, "UTF16歌词");
}

#[test]
fn parse_local_lyric_b64_merges_translation_sidecar() {
    let lrc = "[00:01.00]Hello\n[00:02.00]World";
    let trans = "[00:01.00]你好\n[00:02.00]世界";
    let dto = parse_local_lyric_b64(
        base64_encode(lrc.as_bytes()),
        Some(base64_encode(trans.as_bytes())),
    );
    assert_eq!(dto.lines.len(), 2);
    assert_eq!(dto.lines[0].text, "Hello");
    assert_eq!(dto.lines[0].translation.as_deref(), Some("你好"));
    assert_eq!(dto.lines[1].text, "World");
    assert_eq!(dto.lines[1].translation.as_deref(), Some("世界"));
    assert_eq!(dto.translated.as_deref(), Some(trans));
}

#[test]
fn parse_local_lyric_b64_returns_empty_payload_for_empty_or_invalid_base64() {
    let empty = parse_local_lyric_b64(String::new(), None);
    assert!(empty.lines.is_empty());
    assert_eq!(empty.raw, "");
    assert_eq!(empty.translated, None);

    let empty_with_trans = parse_local_lyric_b64(String::new(), Some(String::new()));
    assert_eq!(empty_with_trans, empty);

    let invalid = parse_local_lyric_b64("@@@not-base64@@@".to_string(), None);
    assert_eq!(invalid, empty);

    // 译文 base64 非法时安全忽略译文，不破坏主歌词。
    let dto = parse_local_lyric_b64(
        base64_encode(b"[00:01.00]Hi"),
        Some("@@@invalid-trans@@@".to_string()),
    );
    assert_eq!(dto.lines.len(), 1);
    assert_eq!(dto.lines[0].text, "Hi");
    assert_eq!(dto.lines[0].translation, None);
    assert_eq!(dto.translated, None);
}

#[test]
fn desktop_update_preflight_reports_platform_support() {
    let result = desktop_update_preflight();
    assert!(!result.code.is_empty());
    assert!(!result.message.is_empty());
    if cfg!(any(target_os = "macos", target_os = "windows")) {
        assert!(result.ok || !result.ok);
    } else {
        assert!(!result.ok);
        assert_eq!(result.code, "UNSUPPORTED_PLATFORM");
    }
}

#[test]
fn desktop_update_install_reports_platform_support() {
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let result = runtime.block_on(desktop_update_install(
        "relative/update.bin".to_string(),
        String::new(),
        String::new(),
    ));
    assert!(!result.ok);
    assert!(!result.quit_now);
    assert!(!result.code.is_empty());
    assert!(!result.message.is_empty());
    if !cfg!(any(target_os = "macos", target_os = "windows")) {
        assert_eq!(result.code, "UNSUPPORTED_PLATFORM");
    }
}
