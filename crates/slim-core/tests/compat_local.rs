//! 存量本地曲库数据兼容测试：旧索引只读补算、坏索引回退、目录裁剪与歌词侧车加载。
mod support;

use base64::Engine as _;
use serde_json::{json, Value};
use slim_core::local::{
    audio_stem_from_lrc, decode_text, load_local_lyric, lyric_from_b64_pair, lyric_from_raw_pair,
    Library,
};
use std::fs;
use std::path::Path;
use support::TempDir;

fn write_index(data_dir: &Path, value: &Value) -> Vec<u8> {
    fs::create_dir_all(data_dir).unwrap();
    let bytes = serde_json::to_vec(value).unwrap();
    fs::write(data_dir.join("local_index.json"), &bytes).unwrap();
    bytes
}

/// v2 索引条目：显式预计算键，均与 `track` 中的原始标题/艺人不同，便于确认未被重算。
fn v2_entry(path: &str, title: &str, sort_key: &str) -> Value {
    json!({
        "mtime": 111,
        "size": 222,
        "cover_done": true,
        "search_key": format!("precomputed-search-{sort_key}"),
        "sort_key": sort_key,
        "artist_keys": ["预计算艺人"],
        "track": {
            "id": format!("local:{path}"),
            "source": "local",
            "title": title,
            "artists": ["原始艺人"],
            "album": "专辑",
            "durationMs": 123456,
            "cover": null,
            "path": path,
            "ncmId": null
        }
    })
}

#[test]
fn v1_index_backfills_keys_in_memory_without_overwriting_file() {
    let tmp = TempDir::new("compat-v1");
    let data = tmp.path().join("data");
    let cache = tmp.path().join("cache");
    let index = json!({
        "version": 1,
        "entries": {
            "/music/周杰伦 - 晴天.mp3": {
                "mtime": 100,
                "size": 200,
                "track": {
                    "id": "local:/music/周杰伦 - 晴天.mp3",
                    "source": "local",
                    "title": "晴天",
                    "artists": ["周杰伦"],
                    "album": "叶惠美",
                    "durationMs": 269000,
                    "cover": null,
                    "path": "/music/周杰伦 - 晴天.mp3",
                    "ncmId": null
                }
            },
            "/music/周杰伦 - 七里香.mp3": {
                "mtime": 101,
                "size": 201,
                "track": {
                    "id": "local:/music/周杰伦 - 七里香.mp3",
                    "source": "local",
                    "title": "七里香",
                    "artists": ["周杰伦"],
                    "album": "七里香",
                    "durationMs": 299000,
                    "cover": null,
                    "path": "/music/周杰伦 - 七里香.mp3",
                    "ncmId": null
                }
            }
        }
    });
    let original = write_index(&data, &index);

    let lib = Library::new(&data, &cache);
    let tracks = lib.cached();
    assert_eq!(tracks.len(), 2);

    // 只读打开与读取缓存均不得回写原索引文件
    assert_eq!(fs::read(data.join("local_index.json")).unwrap(), original);
    assert_eq!(fs::read_dir(&data).unwrap().count(), 1);

    // 按内存补算的 sort_key 稳定排序：七里香(qilixiang) < 晴天(qingtian)
    assert_eq!(tracks[0].track.title, "七里香");
    assert_eq!(tracks[1].track.title, "晴天");
    assert!(tracks.windows(2).all(|w| w[0].sort_key <= w[1].sort_key));

    let sunny = &tracks[1];
    assert_eq!(sunny.sort_key, "qingtian");
    assert_eq!(sunny.artist_keys, vec!["周杰伦".to_string()]);
    assert!(sunny.search_key.contains("qingtian"));
    assert!(sunny.search_key.contains("qt"));
    assert!(sunny.search_key.contains("zhoujielun"));
    assert_eq!(sunny.track.artists, vec!["周杰伦".to_string()]);
}

#[test]
fn v2_index_reuses_precomputed_keys_and_stable_order() {
    let tmp = TempDir::new("compat-v2");
    let data = tmp.path().join("data");
    let cache = tmp.path().join("cache");
    let index = json!({
        "version": 2,
        "entries": {
            "/music/z.mp3": v2_entry("/music/z.mp3", "Zeta", "a-key"),
            "/music/a.mp3": v2_entry("/music/a.mp3", "Alpha", "z-key")
        }
    });
    let original = write_index(&data, &index);

    let lib = Library::new(&data, &cache);
    let first = lib.cached();
    assert_eq!(first.len(), 2);
    assert_eq!(first[0].track.title, "Zeta");
    assert_eq!(first[1].track.title, "Alpha");
    assert_eq!(first[0].search_key, "precomputed-search-a-key");
    assert_eq!(first[0].sort_key, "a-key");
    assert_eq!(first[0].artist_keys, vec!["预计算艺人".to_string()]);
    assert_eq!(first[0].track.artists, vec!["原始艺人".to_string()]);
    assert_eq!(first[1].search_key, "precomputed-search-z-key");
    assert_eq!(first[1].sort_key, "z-key");

    // 再次读取命中缓存且顺序/键保持一致，不覆写索引
    let second = lib.cached();
    assert_eq!(second[0].track.title, "Zeta");
    assert_eq!(second[1].track.title, "Alpha");
    assert_eq!(second[0].sort_key, "a-key");
    assert_eq!(fs::read(data.join("local_index.json")).unwrap(), original);
}

#[test]
fn invalid_or_unknown_index_falls_back_to_empty() {
    let cases = [
        (
            "unknown-version",
            json!({
                "version": 99,
                "entries": {
                    "/music/a.mp3": v2_entry("/music/a.mp3", "Alpha", "a")
                }
            }),
        ),
        (
            "zero-version",
            json!({
                "version": 0,
                "entries": {
                    "/music/a.mp3": v2_entry("/music/a.mp3", "Alpha", "a")
                }
            }),
        ),
    ];

    for (tag, index) in cases {
        let tmp = TempDir::new(tag);
        let data = tmp.path().join("data");
        let cache = tmp.path().join("cache");
        write_index(&data, &index);
        let lib = Library::new(&data, &cache);
        assert!(lib.cached().is_empty(), "用例 {tag} 应回退空索引");
    }

    // 坏 JSON / 非对象 JSON 均回退空索引且不 panic
    let bad_inputs: [(&str, &[u8]); 2] = [
        ("bad-json", &b"{ not valid json"[..]),
        ("bad-shape", &b"[]"[..]),
    ];
    for (tag, raw) in bad_inputs {
        let tmp = TempDir::new(tag);
        let data = tmp.path().join("data");
        let cache = tmp.path().join("cache");
        fs::create_dir_all(&data).unwrap();
        fs::write(data.join("local_index.json"), raw).unwrap();
        let lib = Library::new(&data, &cache);
        assert!(lib.cached().is_empty(), "用例 {tag} 应回退空索引");
    }
}

#[test]
fn prune_outside_folders_handles_trailing_slash() {
    let tmp = TempDir::new("compat-prune");
    let data = tmp.path().join("data");
    let cache = tmp.path().join("cache");
    let music = tmp.path().join("music");
    let other = tmp.path().join("other");
    fs::create_dir_all(&music).unwrap();
    fs::create_dir_all(&other).unwrap();

    let kept = music.join("a.mp3").to_string_lossy().to_string();
    let removed = other.join("b.mp3").to_string_lossy().to_string();
    let mut entries = serde_json::Map::new();
    entries.insert(kept.clone(), v2_entry(&kept, "保留", "a"));
    entries.insert(removed.clone(), v2_entry(&removed, "移除", "b"));
    let index = json!({ "version": 2, "entries": Value::Object(entries) });
    write_index(&data, &index);

    let lib = Library::new(&data, &cache);
    // 传入带尾部斜杠的目录，仍应保留该目录下的曲目
    let folder_with_slash = format!("{}/", music.to_string_lossy());
    lib.prune_outside_folders(&[folder_with_slash]);

    let tracks = lib.cached();
    assert_eq!(tracks.len(), 1);
    assert_eq!(tracks[0].track.title, "保留");
    assert_eq!(tracks[0].track.path.as_deref(), Some(kept.as_str()));
    assert!(!tracks.iter().any(|t| t.track.path.as_deref() == Some(removed.as_str())));

    // 裁剪结果已持久化，重新打开保持一致
    let reopened = Library::new(&data, &cache);
    assert_eq!(reopened.cached().len(), 1);
    assert_eq!(reopened.cached()[0].track.title, "保留");

    // 清空文件夹列表后移除全部曲目
    reopened.prune_outside_folders(&[]);
    assert!(reopened.cached().is_empty());
    let empty_reopen = Library::new(&data, &cache);
    assert!(empty_reopen.cached().is_empty());
}

#[test]
fn raw_and_b64_lyrics_support_utf8_gbk_and_translation_alignment() {
    // 行内双语与 sidecar 译文对齐
    let payload = lyric_from_raw_pair(
        "[00:01.00]Hello / 你好\n[00:02.00]World".into(),
        Some("[00:02.00]世界".into()),
    );
    assert_eq!(payload.lines.len(), 2);
    assert_eq!(payload.lines[0].text, "Hello");
    assert_eq!(payload.lines[0].translation.as_deref(), Some("你好"));
    assert_eq!(payload.lines[1].text, "World");
    assert_eq!(payload.lines[1].translation.as_deref(), Some("世界"));

    // 文本解码：UTF-8 与 GBK 均可识别
    let utf8 = "[00:01.00]晴天".as_bytes();
    assert_eq!(decode_text(utf8), "[00:01.00]晴天");
    let (gbk_raw, _, _) = encoding_rs::GBK.encode("[00:01.00]晴天\n[00:02.00]故事的小黄花");
    let gbk_bytes: &[u8] = &gbk_raw;
    assert_eq!(
        decode_text(gbk_bytes),
        "[00:01.00]晴天\n[00:02.00]故事的小黄花"
    );

    // base64 原始字节：原文使用 GBK，译文使用 UTF-8
    let eng = base64::engine::general_purpose::STANDARD;
    let raw_b64 = eng.encode(gbk_bytes);
    let trans_b64 = eng.encode("[00:01.00]Sunny Day\n[00:02.00]Story".as_bytes());
    let from_b64 = lyric_from_b64_pair(&raw_b64, Some(&trans_b64));
    assert_eq!(from_b64.lines.len(), 2);
    assert_eq!(from_b64.lines[0].text, "晴天");
    assert_eq!(from_b64.lines[0].translation.as_deref(), Some("Sunny Day"));
    assert_eq!(from_b64.lines[1].text, "故事的小黄花");
    assert_eq!(from_b64.lines[1].translation.as_deref(), Some("Story"));
    assert!(from_b64.translated.is_some());

    // 纯 UTF-8 原文且无译文
    let utf8_b64 = eng.encode("[00:03.00]夜曲".as_bytes());
    let utf8_only = lyric_from_b64_pair(&utf8_b64, None);
    assert_eq!(utf8_only.lines.len(), 1);
    assert_eq!(utf8_only.lines[0].text, "夜曲");
    assert!(utf8_only.lines[0].translation.is_none());
    assert!(utf8_only.translated.is_none());
}

#[test]
fn load_local_lyric_supports_trans_and_zh_sidecars() {
    let tmp = TempDir::new("compat-lyrics");
    let music = tmp.path().join("music");
    fs::create_dir_all(&music).unwrap();

    // .trans.lrc 译文 sidecar + GBK 主歌词
    let song1 = music.join("晴天.mp3");
    fs::write(&song1, b"not real audio").unwrap();
    let (gbk, _, _) = encoding_rs::GBK.encode("[00:01.00]晴天\n[00:02.00]雨下整夜");
    let gbk_bytes: &[u8] = &gbk;
    fs::write(music.join("晴天.lrc"), gbk_bytes).unwrap();
    fs::write(
        music.join("晴天.trans.lrc"),
        "[00:01.00]Sunny Day\n[00:02.00]Rainy Night",
    )
    .unwrap();
    let ly1 = load_local_lyric(&song1.to_string_lossy()).unwrap();
    assert_eq!(ly1.payload.raw, "[00:01.00]晴天\n[00:02.00]雨下整夜");
    assert_eq!(ly1.payload.lines.len(), 2);
    assert_eq!(ly1.payload.lines[0].text, "晴天");
    assert_eq!(ly1.payload.lines[0].translation.as_deref(), Some("Sunny Day"));
    assert_eq!(ly1.payload.lines[1].text, "雨下整夜");
    assert_eq!(
        ly1.payload.lines[1].translation.as_deref(),
        Some("Rainy Night")
    );

    // .zh.lrc 译文 sidecar
    let song2 = music.join("夜曲.flac");
    fs::write(&song2, b"not real audio").unwrap();
    fs::write(music.join("夜曲.lrc"), "[00:01.00]夜曲").unwrap();
    fs::write(music.join("夜曲.zh.lrc"), "[00:01.00]Nocturne").unwrap();
    let ly2 = load_local_lyric(&song2.to_string_lossy()).unwrap();
    assert_eq!(ly2.payload.lines.len(), 1);
    assert_eq!(ly2.payload.lines[0].text, "夜曲");
    assert_eq!(ly2.payload.lines[0].translation.as_deref(), Some("Nocturne"));

    // 同时存在多个译文时优先 .trans
    let song3 = music.join("稻香.mp3");
    fs::write(&song3, b"not real audio").unwrap();
    fs::write(music.join("稻香.lrc"), "[00:01.00]稻香").unwrap();
    fs::write(music.join("稻香.zh.lrc"), "[00:01.00]Rice Field").unwrap();
    fs::write(music.join("稻香.trans.lrc"), "[00:01.00]Rice Fragrance").unwrap();
    let ly3 = load_local_lyric(&song3.to_string_lossy()).unwrap();
    assert_eq!(
        ly3.payload.lines[0].translation.as_deref(),
        Some("Rice Fragrance")
    );

    // 译文后缀对应的音频主文件名正确剥离
    assert_eq!(
        audio_stem_from_lrc(Path::new("/m/晴天.trans.lrc")).as_deref(),
        Some("晴天")
    );
    assert_eq!(
        audio_stem_from_lrc(Path::new("/m/夜曲.zh.lrc")).as_deref(),
        Some("夜曲")
    );

    // 音频不存在时返回错误
    let missing = music.join("missing.mp3");
    assert!(load_local_lyric(&missing.to_string_lossy()).is_err());
}
