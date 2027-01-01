//! 全历史 Bug 与隐式不变量的 Rust 属性测试（proptest）。
//! 每个测试都标注对应的历史 commit 或新发现的形式化反例，保证回归与边界不变量永不回退。
use crate::{
    artists::split_artists,
    cache::{quality_rank, NetCache, QUALITY_ORDER},
    local::{
        audio_stem_from_lrc, decode_text, enrich, fix_mojibake, guess_from_filename,
        lyric_from_raw_pair, Library,
    },
    local_playlists::LocalPlaylistStore,
    model::{LyricLine, Source, Track},
    ncm::{
        json_i64, level_to_br, liked_track_entries, merge_liked_order, merge_translations,
        ncm_https_url, ncm_img_url, parse_lrc, parse_lrc_time,
    },
    settings::{
        clamp_audio_cache_max_mb, sanitize_session, PlaybackSession, AUDIO_CACHE_MAX_MB_DEFAULT,
        AUDIO_CACHE_MAX_MB_MAX, AUDIO_CACHE_MAX_MB_MIN,
    },
};
use proptest::prelude::*;
use std::{
    collections::HashSet,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

fn temp_dir(tag: &str) -> PathBuf {
    let n = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let p = std::env::temp_dir().join(format!(
        "slim-core-prop-{tag}-{}-{n}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&p);
    std::fs::create_dir_all(&p).unwrap();
    p
}

fn make_ncm_track(id: i64, title: &str, artists: Vec<String>) -> Track {
    Track {
        id: format!("ncm:{id}"),
        source: Source::Netease,
        title: title.to_string(),
        artists,
        album: "Album".into(),
        duration_ms: 200_000,
        ncm_id: Some(id),
        ..Default::default()
    }
}

fn make_local_track(path: &str, title: &str) -> Track {
    Track {
        id: format!("local:{path}"),
        source: Source::Local,
        title: title.to_string(),
        artists: vec!["Artist".into()],
        album: "Album".into(),
        duration_ms: 180_000,
        path: Some(path.to_string()),
        ..Default::default()
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(96))]

    // ==================== 1. LRC 时间解析与歌词合并 (a3eaaab + Z3 溢出/分钟反例) ====================

    #[test]
    fn prop_parse_lrc_time_valid_mm_ss_and_frac_alignment(
        m in 0u64..1000,
        s in 0u64..60,
        d1 in 0u64..10,
        d2 in 0u64..10,
        d3 in 0u64..10,
    ) {
        let base = m * 60_000 + s * 1000;
        prop_assert_eq!(parse_lrc_time(&format!("{m:02}:{s:02}")), Some(base));
        // a3eaaab: .5 == .50 == .500 == 500ms
        prop_assert_eq!(parse_lrc_time(&format!("{m:02}:{s:02}.{d1}")), Some(base + d1 * 100));
        prop_assert_eq!(parse_lrc_time(&format!("{m:02}:{s:02}.{d1}{d2}")), Some(base + d1 * 100 + d2 * 10));
        prop_assert_eq!(parse_lrc_time(&format!("{m:02}:{s:02}.{d1}{d2}{d3}")), Some(base + d1 * 100 + d2 * 10 + d3));
    }

    #[test]
    fn prop_parse_lrc_time_never_panics_and_rejects_bad_ranges(
        h in prop::num::u64::ANY,
        m in prop::num::u64::ANY,
        s in 0u64..120,
    ) {
        // Z3 反例: 超大 h/m 绝不能 panic，且有小时段时 m >= 60、任何时候 s >= 60 都必须返回 None
        let tag3 = format!("{h}:{m:02}:{s:02}.500");
        let res3 = parse_lrc_time(&tag3);
        if s >= 60 || m >= 60 {
            prop_assert_eq!(res3, None);
        }
        let tag2 = format!("{m}:{s:02}.12");
        let res2 = parse_lrc_time(&tag2);
        if s >= 60 {
            prop_assert_eq!(res2, None);
        }
        // 不溢出时结果与数学值一致
        if s < 60 && m < 60 {
            let expected = h
                .checked_mul(3_600_000)
                .and_then(|x| x.checked_add(m.checked_mul(60_000)?))
                .and_then(|x| x.checked_add(s * 1000 + 500));
            prop_assert_eq!(res3, expected);
        }
    }

    #[test]
    fn prop_parse_lrc_monotonic_and_enhanced_tags_stripped(
        entries in prop::collection::vec((0u64..300, 0u64..60, "[a-zA-Z0-9 歌词]{1,16}"), 1..25)
    ) {
        // a3eaaab: 多时间戳复用行 + 逐字 <mm:ss.xx> 标签清除 + 时间单调不降
        let mut raw = String::new();
        for (idx, (m, s, txt)) in entries.iter().enumerate() {
            let m2 = (m + 1) % 300;
            raw.push_str(&format!("[{m:02}:{s:02}.10][{m2:02}:{s:02}.20]<{m:02}:{s:02}.15>{txt}_{idx}\n"));
        }
        let parsed = parse_lrc(&raw);
        prop_assert_eq!(parsed.len(), entries.len() * 2);
        for w in parsed.windows(2) {
            prop_assert!(w[0].time_ms <= w[1].time_ms);
        }
        for line in &parsed {
            prop_assert!(!line.text.contains('<'));
            prop_assert!(!line.text.contains('>'));
        }
    }

    #[test]
    fn prop_merge_translations_picks_nearest_nonempty_within_50ms(
        times in prop::collection::vec(100u64..600_000, 1..30),
        delta in -50i64..=50,
    ) {
        let mut uniq: Vec<u64> = times;
        uniq.sort_unstable();
        uniq.dedup();
        // 保证行间距 >= 200ms 以便明确验证 ±50ms 对齐语义
        let mut spaced = Vec::new();
        for t in uniq {
            if spaced.last().map(|&p| t >= p + 200).unwrap_or(true) {
                spaced.push(t);
            }
        }
        let lines: Vec<LyricLine> = spaced
            .iter()
            .enumerate()
            .map(|(i, &ms)| LyricLine {
                time_ms: ms,
                text: format!("orig_{i}"),
                translation: None,
            })
            .collect();
        let mut tlyric = String::new();
        for (i, &ms) in spaced.iter().enumerate() {
            let t_ms = (ms as i64 + delta).max(0) as u64;
            let (tm, ts, tms) = (t_ms / 60_000, (t_ms % 60_000) / 1000, t_ms % 1000);
            // 故意在精确时间戳放一条空译文，检验不会遮蔽 ±50ms 内非空译文
            let (em, es, ems) = (ms / 60_000, (ms % 60_000) / 1000, ms % 1000);
            tlyric.push_str(&format!("[{em:02}:{es:02}.{ems:03}]\n"));
            tlyric.push_str(&format!("[{tm:02}:{ts:02}.{tms:03}]trans_{i}\n"));
        }
        let merged = merge_translations(lines, &tlyric);
        for (i, l) in merged.iter().enumerate() {
            let exp = format!("trans_{i}");
            prop_assert_eq!(l.translation.as_deref(), Some(exp.as_str()));
        }
    }

    // ==================== 2. 网易云 URL / 音质 / 我喜欢的音乐合并 (5ffc2f1, 951e222, c360b2a, 2b451e2, 8d0003c, ee099ac) ====================

    #[test]
    fn prop_ncm_urls_always_https_and_img_has_exact_param(
        host in "[a-z0-9]{1,8}\\.music\\.126\\.net",
        path in "[a-zA-Z0-9/_.-]{1,24}",
        scheme in prop_oneof![Just("http://"), Just("https://"), Just("//")],
        extra_q in prop_oneof![Just(""), Just("?param=50y50"), Just("?foo=1&bar=2")],
    ) {
        let raw = format!("  {scheme}{host}/{path}{extra_q}  ");
        let upgraded = ncm_https_url(&raw);
        prop_assert!(upgraded.starts_with("https://"));
        let img = ncm_img_url(&raw, "200y200");
        prop_assert!(img.starts_with("https://"));
        prop_assert_eq!(img.matches('?').count(), 1);
        let (_, query) = img.split_once('?').unwrap();
        let params: Vec<&str> = query.split('&').collect();
        prop_assert_eq!(params.iter().filter(|p| p.starts_with("param=")).count(), 1);
        prop_assert!(params.contains(&"param=200y200"));
        if extra_q == "?foo=1&bar=2" {
            prop_assert!(params.contains(&"foo=1"));
            prop_assert!(params.contains(&"bar=2"));
        }
    }

    #[test]
    fn prop_merge_liked_order_dedup_recency_and_nonempty_guard(
        entries in prop::collection::vec((1i64..40, 0i64..10_000), 0..25),
        likes in prop::collection::vec(1i64..40, 0..25),
        detail_tc in 0i64..20,
        uid in prop_oneof![Just(0i64), Just(42i64)],
    ) {
        // 历史 c360b2a/2b451e2/8d0003c/ee099ac + 新反例：去重 & 单个 at==0 不破坏其余 recency 排序
        let res = merge_liked_order(
            entries.clone(),
            detail_tc,
            None,
            uid,
            if uid > 0 { Some(Ok(likes.clone())) } else { None },
        );
        match res {
            Ok(order) => {
                // 不变量 A: detail_track_count > 0 时绝不返回 Ok([])
                if detail_tc > 0 {
                    prop_assert!(!order.is_empty());
                }
                // 不变量 B: 结果绝不含重复 ID
                let uniq: HashSet<i64> = order.iter().copied().collect();
                prop_assert_eq!(uniq.len(), order.len());
                // 不变量 C: 若 uid > 0 且 likes 非空，结果集与 likes 去重集完全一致
                if uid > 0 && !likes.is_empty() {
                    let like_set: HashSet<i64> = likes.iter().copied().collect();
                    prop_assert_eq!(uniq, like_set);
                }
            }
            Err(_) => {
                // 只允许在空列表保护或未取到 uid 时报错
                prop_assert!(uid == 0 || detail_tc > 0 || (entries.is_empty() && likes.is_empty()));
            }
        }
    }

    // ==================== 3. 会话恢复净化与缓存限额 (98aa023, 9fcd57b, 1488122 + Z3 反例) ====================

    #[test]
    fn prop_sanitize_session_bijection_finite_and_preserves_android_uri(
        n_ncm in 0usize..8,
        n_content in 0usize..5,
        n_missing in 0usize..4,
        raw_order in prop::collection::vec(0usize..20, 0..25),
        raw_pos in -5i32..25,
        raw_time in prop_oneof![
            -100.0f64..1000.0,
            Just(f64::NAN),
            Just(f64::INFINITY),
            Just(f64::NEG_INFINITY),
        ],
    ) {
        let mut queue = Vec::new();
        for i in 0..n_ncm {
            queue.push(make_ncm_track(i as i64 + 1, &format!("ncm_{i}"), vec!["A".into()]));
        }
        for i in 0..n_content {
            queue.push(make_local_track(&format!("content://media/external/audio/media/{i}"), &format!("android_{i}")));
        }
        for i in 0..n_missing {
            queue.push(make_local_track(&format!("/nonexistent/slim_prop_missing_{i}.mp3"), &format!("dead_{i}")));
        }
        let s = sanitize_session(PlaybackSession {
            queue,
            order: raw_order,
            pos: raw_pos,
            current_time: raw_time,
            was_playing: true,
        });
        let expected_len = n_ncm + n_content;
        prop_assert_eq!(s.queue.len(), expected_len);
        prop_assert_eq!(s.order.len(), expected_len);
        // 严格双射：0..expected_len 每个下标恰好出现一次
        let mut sorted = s.order.clone();
        sorted.sort_unstable();
        prop_assert_eq!(sorted, (0..expected_len).collect::<Vec<_>>());
        if expected_len == 0 {
            prop_assert_eq!(s.pos, -1);
        } else {
            prop_assert!(s.pos >= 0 && (s.pos as usize) < expected_len);
        }
        // current_time 必须有限且 >= 0
        prop_assert!(s.current_time.is_finite() && s.current_time >= 0.0);
    }

    #[test]
    fn prop_clamp_audio_cache_max_mb_invariants(mb in prop::num::u64::ANY) {
        let out = clamp_audio_cache_max_mb(mb);
        if mb == 0 {
            prop_assert_eq!(out, AUDIO_CACHE_MAX_MB_DEFAULT);
        } else {
            prop_assert!(out >= AUDIO_CACHE_MAX_MB_MIN && out <= AUDIO_CACHE_MAX_MB_MAX);
        }
    }

    // ==================== 4. 艺人拆分与本地索引富化 (dacf8fa, b8fc439, 2ae005e + PUA/边界反例) ====================

    #[test]
    fn prop_split_artists_never_empty_trimmed_and_preserves_pua(
        a in "[a-zA-Z0-9周杰伦蔡依林]{1,12}",
        b in "[a-zA-Z0-9米津玄师陈奕迅]{1,12}",
        sep in prop_oneof![Just(" / "), Just("、"), Just("; "), Just(" feat. "), Just(" FT. "), Just(" Featuring ")],
        with_pua in any::<bool>(),
    ) {
        let pua_a = if with_pua { format!("\u{E000}0\u{E001}{a}") } else { a.clone() };
        let input = format!("{pua_a}{sep}{b}");
        let out = split_artists(&input);
        prop_assert!(out.len() >= 2, "expected >=2 parts for {:?}, got {:?}", input, out);
        for item in &out {
            prop_assert!(!item.is_empty());
            prop_assert_eq!(item.as_str(), item.trim());
        }
        if with_pua {
            prop_assert_eq!(&out[0], &pua_a);
        }
    }

    #[test]
    fn prop_local_enrich_preserves_exact_order(
        ids in prop::collection::vec(1i64..10_000, 0..40)
    ) {
        // b8fc439: local_enrich 绝不能按拼音重排输入顺序
        let tracks: Vec<Track> = ids
            .iter()
            .enumerate()
            .map(|(i, &id)| make_ncm_track(id, &format!("曲目_{}_{}", (ids.len() - i), id), vec!["周杰倫 / 陳奕迅".into()]))
            .collect();
        let enriched = enrich(tracks.clone());
        prop_assert_eq!(enriched.len(), tracks.len());
        for (orig, out) in tracks.iter().zip(enriched.iter()) {
            prop_assert_eq!(&orig.id, &out.track.id);
            prop_assert!(!out.search_key.is_empty());
            prop_assert!(out.artist_keys.contains(&"周杰伦".to_string()));
            prop_assert!(out.artist_keys.contains(&"陈奕迅".to_string()));
        }
    }

    // ==================== 5. 文本编码与乱码修复 (d67d508, dacf8fa) ====================

    #[test]
    fn prop_decode_text_utf8_and_bom_roundtrip(s in "[\\PC\n\t]{0,80}") {
        prop_assert_eq!(decode_text(s.as_bytes()), s.as_str());
        let mut with_bom = vec![0xEF, 0xBB, 0xBF];
        with_bom.extend_from_slice(s.as_bytes());
        prop_assert_eq!(decode_text(&with_bom), s.as_str());
    }

    #[test]
    fn prop_fix_mojibake_preserves_ascii_and_valid_cjk(s in "[a-zA-Z0-9 _\\-周杰伦夜曲日本語]{0,40}") {
        prop_assert_eq!(fix_mojibake(&s), s);
    }

    // ==================== 6. 本地歌单移动与删除不变量 (4ecd228 + Z3 错删反例) ====================

    #[test]
    fn prop_local_playlist_move_preserves_multiset(
        n in 1usize..12,
        from_raw in 0usize..12,
        to_raw in 0usize..12,
    ) {
        let dir = temp_dir("pl-move");
        let store = LocalPlaylistStore::new(dir.clone());
        let pl = store.create("测试歌单".into()).unwrap();
        let mut expected_ids = Vec::new();
        for i in 0..n {
            let t = make_ncm_track(i as i64 + 1, &format!("T{i}"), vec!["A".into()]);
            expected_ids.push(t.id.clone());
            store.add_track(&pl.id, t).unwrap();
        }
        let from = from_raw % n;
        let to = to_raw % n;
        let moved = store.move_track(&pl.id, from, to).unwrap();
        let item = expected_ids.remove(from);
        expected_ids.insert(to, item);
        let got_ids: Vec<String> = moved.tracks.iter().map(|t| t.id.clone()).collect();
        prop_assert_eq!(got_ids, expected_ids);
        let _ = std::fs::remove_dir_all(&dir);
    }

    // ==================== 7. 音频缓存音质单调性与 LRU 上界 (ca83d36, 5ffc2f1, 087c964, 1488122) ====================

    #[test]
    fn prop_audio_cache_quality_monotonicity(
        stored_q_idx in 0usize..5,
        req_q_idx in 0usize..5,
    ) {
        let dir = temp_dir("cache-q");
        let _cache = NetCache::new(dir.clone());
        let audio_dir = dir.join("cache").join("audio");
        let stored_q = QUALITY_ORDER[stored_q_idx];
        let req_q = QUALITY_ORDER[req_q_idx];
        let mut fake = b"fLaC".to_vec();
        fake.resize(12 * 1024, 0u8);
        std::fs::write(audio_dir.join(format!("777_{stored_q}.flac")), &fake).unwrap();
        // 重新加载确保与冷启动一致
        let cache = NetCache::new(dir.clone());
        let hit = cache.audio_cached_path(777, req_q);
        if stored_q_idx >= req_q_idx {
            prop_assert!(hit.is_some(), "stored={stored_q} >= req={req_q} must hit");
        } else {
            prop_assert!(hit.is_none(), "stored={stored_q} < req={req_q} must NOT downgrade");
        }
        let _ = std::fs::remove_dir_all(&dir);
    }
}

// ==================== 确定性反例与边界回归测试 ====================

#[test]
fn counterexample_audio_cache_corrupt_higher_falls_back_to_valid_even_higher() {
    // TLA+ AudioCacheCurrent::ValidHigherQualityFound 反例：
    // lossless 损坏但 hires 完好，查 exhigh 时应清理损坏的 lossless 并命中 hires！
    let dir = temp_dir("cache-fallback");
    let _ = NetCache::new(dir.clone());
    let audio_dir = dir.join("cache").join("audio");
    let mut bad = b"<html>error</html>".to_vec();
    bad.resize(12 * 1024, b' ');
    std::fs::write(audio_dir.join("999_lossless.flac"), &bad).unwrap();
    let mut good = b"fLaC".to_vec();
    good.resize(12 * 1024, 0u8);
    std::fs::write(audio_dir.join("999_hires.flac"), &good).unwrap();

    let cache = NetCache::new(dir.clone());
    let hit = cache.audio_cached_path(999, "exhigh");
    assert!(
        hit.as_ref().and_then(|p| p.file_name()).and_then(|n| n.to_str()) == Some("999_hires.flac"),
        "expected fallback to 999_hires.flac, got {hit:?}"
    );
    assert!(!audio_dir.join("999_lossless.flac").exists());
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_local_playlist_remove_track_rejects_mismatched_index() {
    // Z3 local_playlists::remove_track 反例：传入过滤后的旧下标时绝不能误删另一首歌！
    let dir = temp_dir("pl-mismatch");
    let store = LocalPlaylistStore::new(dir.clone());
    let pl = store.create("错删验证".into()).unwrap();
    store.add_track(&pl.id, make_ncm_track(10, "A", vec![])).unwrap();
    store.add_track(&pl.id, make_ncm_track(20, "B", vec![])).unwrap();
    store.add_track(&pl.id, make_ncm_track(30, "C", vec![])).unwrap();

    // 请求删 ncm:30，但给了过滤后错位下标 Some(0)（下标 0 是 ncm:10）
    let after = store.remove_track(&pl.id, "ncm:30", Some(0)).unwrap();
    let ids: Vec<&str> = after.tracks.iter().map(|t| t.id.as_str()).collect();
    assert_eq!(ids, vec!["ncm:10", "ncm:20"]);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_local_playlist_rapid_create_unique_ids() {
    // 同毫秒连续 create 绝不能产生重复 ID
    let dir = temp_dir("pl-uniq");
    let store = LocalPlaylistStore::new(dir.clone());
    let mut ids = HashSet::new();
    for i in 0..20 {
        let pl = store.create(format!("G{i}")).unwrap();
        assert!(ids.insert(pl.id.clone()), "duplicate playlist id: {}", pl.id);
    }
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn counterexample_split_artists_trailing_delim_exception_and_parens() {
    // 例外名末尾含「、」紧接下一艺人："さっきの女の子、周杰伦"
    assert_eq!(
        split_artists("さっきの女の子、周杰伦"),
        vec!["さっきの女の子、", "周杰伦"]
    );
    // 括号边界内的例外名
    assert_eq!(split_artists("AC/DC / K/DA"), vec!["AC/DC", "K/DA"]);
}

#[test]
fn counterexample_merge_liked_order_single_zero_at_does_not_break_recency_sort() {
    // 1 条旧数据 at=0 不应导致整张「我喜欢的音乐」放弃收藏时间倒序
    let entries = vec![(1, 100), (2, 300), (3, 200), (4, 0)];
    let got = merge_liked_order(entries, 4, None, 0, None).unwrap();
    assert_eq!(got, vec![2, 3, 1, 4]);
}

#[test]
fn regression_history_helpers_misc() {
    // 951e222: level_to_br 单调映射
    assert_eq!(level_to_br("standard"), "128000");
    assert_eq!(level_to_br("higher"), "192000");
    assert_eq!(level_to_br("exhigh"), "320000");
    assert_eq!(level_to_br("lossless"), "999000");
    assert_eq!(level_to_br("hires"), "999000");
    assert!(quality_rank("standard") < quality_rank("hires"));

    // 8d0003c: json_i64 兼容数字与字符串
    assert_eq!(json_i64(&serde_json::json!(12345)), Some(12345));
    assert_eq!(json_i64(&serde_json::json!(" 12345 ")), Some(12345));
    let pl = serde_json::json!({ "trackIds": [{"id": "10", "at": "500"}, {"id": 20, "at": 900}] });
    assert_eq!(liked_track_entries(&pl), vec![(10, 500), (20, 900)]);

    // 81c08fa: audio_stem_from_lrc & lyric_from_raw_pair & guess_from_filename
    assert_eq!(audio_stem_from_lrc(Path::new("/a/夜曲.trans.lrc")).as_deref(), Some("夜曲"));
    assert_eq!(audio_stem_from_lrc(Path::new("/a/夜曲.翻译.lrc")).as_deref(), Some("夜曲"));
    let p = lyric_from_raw_pair("[00:01.00]Hello / 你好\n".into(), None);
    assert_eq!(p.lines.len(), 1);
    assert_eq!(p.lines[0].text, "Hello");
    assert_eq!(p.lines[0].translation.as_deref(), Some("你好"));
    let (tn, arts, title) = guess_from_filename("03 - 周杰伦 - 夜曲");
    assert_eq!(tn, Some(3));
    assert_eq!(arts, vec!["周杰伦"]);
    assert_eq!(title, "夜曲");

    // 81c08fa: Library apply_paths 增量删除与尾部斜杠安全
    let dir = temp_dir("lib-apply");
    let lib = Library::new(&dir, &dir.join("cache"));
    let delta = lib.apply_paths(
        &[dir.to_string_lossy().to_string()],
        &[dir.join("missing/")],
    );
    assert!(!delta.library_changed);
    let _ = std::fs::remove_dir_all(&dir);
}
