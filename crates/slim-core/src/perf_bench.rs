//! 性能基线与回归对比测试（仅 #[cfg(test)] 编译，默认 #[ignore]）。
//! 运行方式：cargo test --release --manifest-path crates/slim-core/Cargo.toml perf_bench -- --ignored --nocapture --test-threads=1
use crate::artists::split_artists;
use crate::cache::NetCache;
use crate::local::{enrich, Library};
use crate::model::{Source, Track};
use crate::ncm::{merge_translations, parse_lrc};
use std::hint::black_box;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const RUNS: usize = 7;

fn report(name: &str, mut samples: Vec<Duration>, checksum: u64) {
    samples.sort();
    let median = samples[samples.len() / 2];
    let min = samples[0];
    let max = *samples.last().unwrap();
    println!(
        "BENCH {name}: median={:.3}ms min={:.3}ms max={:.3}ms runs={RUNS} checksum={checksum}",
        median.as_secs_f64() * 1000.0,
        min.as_secs_f64() * 1000.0,
        max.as_secs_f64() * 1000.0,
    );
}

fn synthetic_tracks(n: usize) -> Vec<Track> {
    let titles = [
        "晴天",
        "夜曲",
        "稻香",
        "七里香",
        "一路向北",
        "坂本龍一 - Merry Christmas Mr. Lawrence",
        "Bohemian Rhapsody",
        "紅蓮華",
        "Lemon",
        "青花瓷",
    ];
    let artists = [
        vec!["周杰伦".to_string()],
        vec!["坂本龍一".to_string(), "Jaques Morelenbaum".to_string()],
        vec!["蔡依林、周杰伦".to_string()],
        vec!["AC/DC".to_string()],
        vec!["神様、僕は気づいてしまった".to_string()],
        vec!["Earth, Wind & Fire feat. 蔡依林".to_string()],
        vec!["陳奕迅".to_string()],
        vec!["林俊傑 / 蔡卓妍".to_string()],
        vec!["米津玄師".to_string()],
        vec!["Aimer".to_string()],
    ];
    let albums = [
        "叶惠美",
        "十一月的萧邦",
        "魔杰座",
        "七里香",
        "范特西",
        "1996",
        "A Night at the Opera",
        "LEO-NiNE",
        "STRAY SHEEP",
        "我很忙",
    ];
    (0..n)
        .map(|i| {
            let path = format!("/music/album_{}/{:04}_{}.flac", i / 12, i, titles[i % titles.len()]);
            Track {
                id: format!("local:{path}"),
                source: Source::Local,
                title: format!("{} ({})", titles[i % titles.len()], i),
                artists: artists[i % artists.len()].clone(),
                album: format!("{} Vol.{}", albums[i % albums.len()], i / 20),
                duration_ms: 210_000 + (i as u64 * 137) % 120_000,
                cover: None,
                path: Some(path),
                ncm_id: None,
                album_artist: None,
                track_no: Some((i % 12) as u32 + 1),
                disc_no: Some(1),
                year: Some(2000 + (i % 26) as u32),
                genre: None,
                added_ms: Some(1_700_000_000_000 + i as u64 * 1000),
            }
        })
        .collect()
}

fn temp_dir(tag: &str) -> std::path::PathBuf {
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let p = std::env::temp_dir().join(format!("slim-core-bench-{tag}-{}-{stamp}", std::process::id()));
    std::fs::create_dir_all(&p).unwrap();
    p
}

#[test]
#[ignore]
fn bench_library_cached_5000() {
    let root = temp_dir("lib-cached");
    let data = root.join("data");
    let cache = root.join("cache");
    std::fs::create_dir_all(&data).unwrap();
    std::fs::create_dir_all(&cache).unwrap();

    // 按 v1 local_index.json 真实落盘格式构造 5000 首已索引曲库
    let tracks = synthetic_tracks(5000);
    let mut entries = serde_json::Map::new();
    for (i, t) in tracks.iter().enumerate() {
        let key = t.path.clone().unwrap();
        entries.insert(
            key,
            serde_json::json!({
                "mtime": 1_700_000_000_000u64 + i as u64,
                "size": 25_000_000u64,
                "track": t,
                "cover_done": true
            }),
        );
    }
    let idx = serde_json::json!({ "version": 1, "entries": entries });
    std::fs::write(data.join("local_index.json"), serde_json::to_vec(&idx).unwrap()).unwrap();

    let lib = Library::new(&data, &cache);
    // Warmup 1 run (not counted)
    let warm = lib.cached();
    assert_eq!(warm.len(), 5000);

    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let t0 = Instant::now();
        let out = black_box(lib.cached());
        samples.push(t0.elapsed());
        assert_eq!(out.len(), 5000);
        checksum = out.iter().map(|t| t.search_key.len() as u64).sum();
    }
    report("library_cached_5000", samples, checksum);
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
#[ignore]
fn bench_audio_cache_lookup_1000() {
    let root = temp_dir("audio-cache");
    let _cache = NetCache::new(root.clone());
    let audio_dir = root.join("cache").join("audio");
    let mut fake = b"ID3".to_vec();
    fake.resize(12 * 1024, 0u8);
    let qualities = ["standard", "higher", "exhigh", "lossless", "hires"];
    for id in 1..=1000i64 {
        let q = qualities[(id as usize) % qualities.len()];
        let ext = if q == "lossless" || q == "hires" { "flac" } else { "mp3" };
        std::fs::write(audio_dir.join(format!("{id}_{q}.{ext}")), &fake).unwrap();
    }
    // 重新打开以模拟真实启动后缓存状态
    let cache = NetCache::new(root.clone());

    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let t0 = Instant::now();
        let mut hits = 0u64;
        for id in 1..=1000i64 {
            let q = qualities[(id as usize) % 3]; // 混合 exact 命中、更高音质回退与 miss
            if black_box(cache.audio_cached_path(id, q)).is_some() {
                hits += 1;
            }
        }
        samples.push(t0.elapsed());
        checksum = hits;
    }
    assert!(checksum > 500);
    report("audio_cache_lookup_1000_x_1000files", samples, checksum);
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
#[ignore]
fn bench_split_artists_10000() {
    let inputs = [
        "周杰伦",
        "Taylor Swift",
        "坂本龍一",
        "蔡依林、周杰伦",
        "AC/DC / 周杰伦",
        "神様、僕は気づいてしまった",
        "Earth, Wind & Fire feat. 蔡依林",
        "Crosby, Stills, Nash & Young、Bob Dylan",
        "Simon & Garfunkel",
        "米津玄師; Aimer / LiSA",
    ];
    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let t0 = Instant::now();
        let mut count = 0u64;
        for i in 0..10_000usize {
            let out = black_box(split_artists(black_box(inputs[i % inputs.len()])));
            count += out.len() as u64;
        }
        samples.push(t0.elapsed());
        checksum = count;
    }
    assert_eq!(checksum, 16_000);
    report("split_artists_10000", samples, checksum);
}

#[test]
#[ignore]
fn bench_local_playlist_list_500() {
    use crate::local_playlists::LocalPlaylistStore;
    use crate::model::{Source, Track};

    let root = temp_dir("local-pl");
    let store = LocalPlaylistStore::new(root.clone());
    let sample_tracks: Vec<Track> = (0..200)
        .map(|i| Track {
            id: format!("ncm:{i}"),
            source: Source::Netease,
            title: format!("Track {i}"),
            artists: vec!["周杰伦".into()],
            album: "Album".into(),
            duration_ms: 210_000,
            cover: Some("https://p1.music.126.net/x/1.jpg".into()),
            path: None,
            ncm_id: Some(i),
            ..Default::default()
        })
        .collect();
    for p in 0..10 {
        let pl = store.create(format!("歌单 {p}")).unwrap();
        // 避免 pre-fix 同毫秒 ID 碰撞干扰 bench 夹具（该 bug 在 prop_tests 中单独复现）
        std::thread::sleep(std::time::Duration::from_millis(2));
        for t in sample_tracks.iter().take(40) {
            store.add_track(&pl.id, t.clone()).unwrap();
        }
    }
    let store = LocalPlaylistStore::new(root.clone());

    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let t0 = Instant::now();
        let mut total = 0u64;
        for _ in 0..500 {
            let lists = black_box(store.list());
            total += lists.iter().map(|p| p.tracks.len() as u64).sum::<u64>();
        }
        samples.push(t0.elapsed());
        checksum = total;
    }
    assert_eq!(checksum, 500 * 10 * 40);
    report("local_playlist_list_500_x_10pl_40tr", samples, checksum);
    let _ = std::fs::remove_dir_all(&root);
}

#[test]
#[ignore]
fn bench_local_enrich_5000() {
    let tracks = synthetic_tracks(5000);
    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let input = tracks.clone();
        let t0 = Instant::now();
        let out = black_box(enrich(black_box(input)));
        samples.push(t0.elapsed());
        assert_eq!(out.len(), 5000);
        checksum = out.iter().map(|t| t.search_key.len() as u64).sum();
    }
    report("local_enrich_5000", samples, checksum);
}

#[test]
#[ignore]
fn bench_merge_translations_2000() {
    let mut raw = String::new();
    let mut tlyric = String::new();
    for i in 0..2000u64 {
        let total_ms = i * 1500 + 250;
        let m = total_ms / 60_000;
        let s = (total_ms % 60_000) / 1000;
        let cs = (total_ms % 1000) / 10;
        raw.push_str(&format!("[{m:02}:{s:02}.{cs:02}]Original lyric line number {i}\n"));
        let t_ms = total_ms + if i % 2 == 0 { 20 } else { 0 };
        let tm = t_ms / 60_000;
        let ts = (t_ms % 60_000) / 1000;
        let tcs = (t_ms % 1000) / 10;
        tlyric.push_str(&format!("[{tm:02}:{ts:02}.{tcs:02}]中文翻译第 {i} 行\n"));
    }
    let parsed = parse_lrc(&raw);
    assert_eq!(parsed.len(), 2000);

    let mut samples = Vec::with_capacity(RUNS);
    let mut checksum = 0u64;
    for _ in 0..RUNS {
        let base = parsed.clone();
        let t0 = Instant::now();
        let merged = black_box(merge_translations(black_box(base), black_box(&tlyric)));
        samples.push(t0.elapsed());
        checksum = merged.iter().filter(|l| l.translation.is_some()).count() as u64;
    }
    assert_eq!(checksum, 2000);
    report("merge_translations_2000", samples, checksum);
}
