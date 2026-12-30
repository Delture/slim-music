//! 存量 `cache/` 目录布局兼容测试：桌面端与移动端路径、历史元数据、音频魔数、LRU 与清理行为。
mod support;

use serde_json::{json, Value};
use slim_core::cache::NetCache;
use slim_core::model::Playlist;
use slim_core::paths::AppPaths;
use std::{
    fs,
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};
use support::TempDir;

const AUDIO_SIZE: usize = 16 * 1024;

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// 生成带合法音频魔数且体积达到最小阈值（>= 8KB）的假音频文件内容。
fn fake_audio(header: &[u8]) -> Vec<u8> {
    let mut data = header.to_vec();
    data.resize(AUDIO_SIZE, 0);
    data
}

fn write_audio_file(path: &Path, header: &[u8]) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap();
    }
    fs::write(path, fake_audio(header)).unwrap();
}

/// 预置旧版 `cache/` 目录结构：meta/playlists.json（camelCase Envelope）、
/// 多种音质的音频文件、`.lru.json` 与残留 `.part`。
fn seed_legacy_cache(net_root: &Path) -> u64 {
    let meta_dir = net_root.join("meta");
    let audio_dir = net_root.join("audio");
    fs::create_dir_all(&meta_dir).unwrap();
    fs::create_dir_all(&audio_dir).unwrap();

    let saved_at = now_secs().saturating_sub(120);
    let legacy = json!({
        "savedAt": saved_at,
        "data": [{
            "id": 1001,
            "name": "旧版歌单",
            "cover": "https://p1.music.126.net/legacy.jpg?param=200y200",
            "trackCount": 2,
            "isLiked": false,
            "owned": true,
            "subscribed": false,
            "creatorId": 42
        }]
    });
    fs::write(
        meta_dir.join("playlists.json"),
        serde_json::to_string(&legacy).unwrap(),
    )
    .unwrap();

    // 42 仅 hi-res；43 仅 higher；45 同时有 higher + hires
    write_audio_file(&audio_dir.join("42_hires.flac"), b"fLaC");
    write_audio_file(&audio_dir.join("43_higher.mp3"), b"ID3");
    write_audio_file(&audio_dir.join("45_higher.mp3"), b"ID3");
    write_audio_file(&audio_dir.join("45_hires.flac"), b"fLaC");

    // 旧版 LRU 索引与残留半成品下载
    let lru = json!({
        "42_hires.flac": 1_700_000_000_000u64,
        "43_higher.mp3": 1_700_000_000_100u64,
        "45_higher.mp3": 1_700_000_000_200u64,
        "45_hires.flac": 1_700_000_000_300u64
    });
    fs::write(
        audio_dir.join(".lru.json"),
        serde_json::to_string(&lru).unwrap(),
    )
    .unwrap();
    write_audio_file(&audio_dir.join("46_exhigh.mp3.1234.5678.part"), b"ID3");
    write_audio_file(&audio_dir.join("47_higher.mp3.part"), b"ID3");

    saved_at
}

fn assert_cache_layout_compat(paths: AppPaths) {
    let net_root = paths.net_cache_dir().to_path_buf();
    assert_eq!(
        net_root,
        paths.cache_base_dir().join("cache"),
        "net_cache_dir 应为 cache_base_dir/cache"
    );
    assert!(
        !net_root.join("cache").exists(),
        "缓存根目录下不应出现双重 cache/cache 目录"
    );

    let saved_at = seed_legacy_cache(&net_root);

    let cache = NetCache::new(paths.cache_base_dir().to_path_buf());

    // 初始化清理残留 .part
    let audio_dir = net_root.join("audio");
    assert!(
        !audio_dir.join("46_exhigh.mp3.1234.5678.part").exists(),
        "启动时应清理带 pid/ts 的残留 .part"
    );
    assert!(
        !audio_dir.join("47_higher.mp3.part").exists(),
        "启动时应清理普通残留 .part"
    );
    assert!(
        audio_dir.join(".lru.json").exists(),
        "旧版 .lru.json 应被保留读取"
    );

    // 读取旧版 camelCase Envelope 元数据并计算 age_secs
    let hit = cache
        .read_json::<Vec<Playlist>>("playlists")
        .expect("应命中旧版 meta/playlists.json");
    assert!(hit.from_cache);
    assert_eq!(hit.data.len(), 1);
    assert_eq!(hit.data[0].id, 1001);
    assert_eq!(hit.data[0].name, "旧版歌单");
    assert_eq!(
        hit.data[0].cover.as_deref(),
        Some("https://p1.music.126.net/legacy.jpg?param=200y200")
    );
    assert_eq!(hit.data[0].track_count, 2);
    assert!(!hit.data[0].is_liked);
    assert!(hit.data[0].owned);
    assert!(!hit.data[0].subscribed);
    assert_eq!(hit.data[0].creator_id, 42);
    assert!(
        hit.age_secs >= 120 && hit.age_secs < 3600,
        "age_secs 应基于 savedAt 计算，实际 {}（saved_at={}）",
        hit.age_secs,
        saved_at
    );

    // 新写元数据落在 paths.net_cache_dir()/meta/*.json，且保持 camelCase Envelope
    cache
        .write_json("lyric_probe", &json!({"lines": [], "raw": ""}))
        .unwrap();
    let written_path = net_root.join("meta").join("lyric_probe.json");
    assert!(
        written_path.is_file(),
        "新写元数据应位于 net_cache_dir()/meta 下：{}",
        written_path.display()
    );
    let written: Value =
        serde_json::from_str(&fs::read_to_string(&written_path).unwrap()).unwrap();
    assert!(written.get("savedAt").is_some(), "应写 camelCase savedAt");
    assert!(written.get("data").is_some(), "应写 camelCase data");
    assert!(written.get("saved_at").is_none());

    // 命中同等或更高音质，且绝不降级
    let p = cache
        .audio_cached_path(42, "standard")
        .expect("standard 应复用更高音质 hires");
    assert_eq!(p, audio_dir.join("42_hires.flac"));

    let p = cache
        .audio_cached_path(42, "hires")
        .expect("hires 应命中同等音质");
    assert_eq!(p, audio_dir.join("42_hires.flac"));

    let p = cache
        .audio_cached_path(43, "higher")
        .expect("higher 应命中同等音质");
    assert_eq!(p, audio_dir.join("43_higher.mp3"));

    assert!(
        cache.audio_cached_path(43, "lossless").is_none(),
        "只有 higher 时不得降级给 lossless"
    );
    assert!(
        cache.audio_cached_path(43, "hires").is_none(),
        "只有 higher 时不得降级给 hires"
    );
    assert!(
        cache.audio_cached_path(46, "exhigh").is_none(),
        "残留 .part 被清理后不可命中"
    );

    // 同时存在 higher 与 hires 时，优先取刚好满足的最低更高音质
    assert_eq!(
        cache.audio_cached_path(45, "standard").unwrap(),
        audio_dir.join("45_higher.mp3")
    );
    assert_eq!(
        cache.audio_cached_path(45, "higher").unwrap(),
        audio_dir.join("45_higher.mp3")
    );
    assert_eq!(
        cache.audio_cached_path(45, "exhigh").unwrap(),
        audio_dir.join("45_hires.flac")
    );
    assert_eq!(
        cache.audio_cached_path(45, "lossless").unwrap(),
        audio_dir.join("45_hires.flac")
    );
    assert_eq!(
        cache.audio_cached_path(45, "hires").unwrap(),
        audio_dir.join("45_hires.flac")
    );

    // stats 排除 .lru.json 与 .part
    let before_invalidate = cache.stats();
    assert_eq!(before_invalidate.audio_files, 4);
    assert_eq!(before_invalidate.audio_bytes, (AUDIO_SIZE * 4) as u64);
    assert!(before_invalidate.meta_bytes > 0);
    assert_eq!(
        before_invalidate.total_bytes,
        before_invalidate.meta_bytes + before_invalidate.audio_bytes
    );

    // invalidate_song_audio 清理同曲所有音质
    cache.invalidate_song_audio(45);
    assert!(!audio_dir.join("45_higher.mp3").exists());
    assert!(!audio_dir.join("45_hires.flac").exists());
    assert!(cache.audio_cached_path(45, "standard").is_none());
    assert!(cache.audio_cached_path(45, "hires").is_none());
    assert!(cache.audio_cached_path(42, "standard").is_some());
    assert!(cache.audio_cached_path(43, "higher").is_some());
    let after_invalidate = cache.stats();
    assert_eq!(after_invalidate.audio_files, 2);
    assert_eq!(after_invalidate.audio_bytes, (AUDIO_SIZE * 2) as u64);

    // clear 清空 meta/audio 目录且统计归零
    cache.clear().unwrap();
    assert!(net_root.join("meta").is_dir());
    assert!(net_root.join("audio").is_dir());
    assert_eq!(fs::read_dir(net_root.join("meta")).unwrap().count(), 0);
    assert_eq!(fs::read_dir(net_root.join("audio")).unwrap().count(), 0);
    let after_clear = cache.stats();
    assert_eq!(after_clear.audio_files, 0);
    assert_eq!(after_clear.audio_bytes, 0);
    assert_eq!(after_clear.meta_bytes, 0);
    assert_eq!(after_clear.total_bytes, 0);
    assert!(cache.read_json::<Value>("playlists").is_none());
    assert!(cache.audio_cached_path(42, "standard").is_none());
    assert!(
        !net_root.join("cache").exists(),
        "整个生命周期都不应产生 cache/cache"
    );
}

#[test]
fn desktop_layout_keeps_legacy_cache_under_data_dir_cache() {
    let data = TempDir::new("compat-cache-desktop");
    let paths = AppPaths::desktop(data.path().to_path_buf());
    let expected = data.path().join("cache");
    assert_eq!(paths.net_cache_dir().to_path_buf(), expected);
    assert_cache_layout_compat(paths);
}

#[test]
fn mobile_layout_keeps_legacy_cache_under_cache_base_dir() {
    let data = TempDir::new("compat-cache-mobile-data");
    let cache_base = TempDir::new("compat-cache-mobile-cache");
    let paths = AppPaths::mobile(
        data.path().to_path_buf(),
        cache_base.path().to_path_buf(),
    );
    let expected = cache_base.path().join("cache");
    assert_eq!(paths.net_cache_dir().to_path_buf(), expected);
    assert!(
        !data.path().join("cache").exists(),
        "移动端网络缓存应位于 cache_base_dir，而不是 data_dir"
    );
    assert_cache_layout_compat(paths);
    assert!(
        !data.path().join("cache").exists(),
        "移动端使用缓存后仍不应在 data_dir 下生成 cache/"
    );
}
