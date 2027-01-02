//! 网易云元数据 / 音频磁盘缓存：stale-while-revalidate + 音频 LRU。
//!
//! 缓存根目录为 `{cache_base_dir}/cache/`，元数据位于 `meta/{key}.json`，
//! 音频文件位于 `audio/{id}_{quality}.{ext}`。
//! 构造 `NetCache::new(cache_base_dir)` 时需传入缓存基准目录（桌面端传 `app_data_dir`，
//! 移动端传系统 `app_cache_dir`）；**禁止**直接传 `AppPaths::net_cache_dir()`，
//! 否则会拼出双重 `cache/cache` 目录。
//! 按歌曲 id 与音质键控；查找时可复用更高或同等音质，绝不用更低音质顶替。
//! 先写临时 `.part` 再 rename；校验 Content-Length、最小体积、内容类型与音频魔数。
//! 超出上限按访问时间 LRU 淘汰。启动时清掉残留 `.part`。
use crate::settings::atomic_write;
use futures_util::StreamExt;
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use std::{
    collections::HashMap,
    fs,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex as StdMutex, OnceLock,
    },
    time::{SystemTime, UNIX_EPOCH},
};

/// 进程级复用 HTTP 下载客户端，避免每次缓存下载重建 TLS/连接池。
fn download_client() -> Result<&'static reqwest::Client, String> {
    static CLIENT: OnceLock<Result<reqwest::Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            reqwest::Client::builder()
                .connect_timeout(std::time::Duration::from_secs(CONNECT_TIMEOUT_SECS))
                .timeout(std::time::Duration::from_secs(DOWNLOAD_TIMEOUT_SECS))
                .redirect(reqwest::redirect::Policy::limited(10))
                .build()
                .map_err(|e| e.without_url().to_string())
        })
        .as_ref()
        .map_err(Clone::clone)
}

const KNOWN_AUDIO_EXTS: [&str; 4] = ["flac", "mp3", "m4a", "ogg"];
const LRU_FLUSH_INTERVAL_MS: u64 = 5_000;

/// 拒绝过小的响应，避免把错误页 / JSON 当成音频（约 0.5 秒 128k MP3）。
const MIN_AUDIO_BYTES: u64 = 8 * 1024;
const DOWNLOAD_TIMEOUT_SECS: u64 = 300;
const CONNECT_TIMEOUT_SECS: u64 = 20;
/// 下载时带浏览器头，避免网易云 CDN 对默认 reqwest UA 返回 403。
const DOWNLOAD_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";
const DOWNLOAD_REFERER: &str = "https://music.163.com/";

/// 从低到高（复用 settings::QUALITY_LEVELS 单一定义）。查找缓存时只允许等于或高于用户所选音质。
pub use crate::settings::QUALITY_LEVELS as QUALITY_ORDER;

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn quality_rank(q: &str) -> Option<usize> {
    QUALITY_ORDER.iter().position(|&x| x == q)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Envelope<T> {
    saved_at: u64,
    data: T,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheHit<T> {
    pub data: T,
    pub from_cache: bool,
    /// 缓存年龄（秒）；网络新鲜数据为 0
    pub age_secs: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheStats {
    pub total_bytes: u64,
    pub meta_bytes: u64,
    pub audio_bytes: u64,
    pub audio_files: u32,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlaySrc {
    /// "file" | "url"
    pub kind: String,
    pub value: String,
    pub from_cache: bool,
}

struct DownloadSlot {
    lock: tokio::sync::Mutex<()>,
    gen: AtomicU64,
}

#[derive(Clone)]
struct AudioEntry {
    rank: usize,
    name: String,
    path: PathBuf,
    size: u64,
    validated: bool,
}

struct AudioIndex {
    dir_mtime: Option<SystemTime>,
    by_id: HashMap<i64, Vec<AudioEntry>>,
    total_bytes: u64,
}

struct LruState {
    map: HashMap<String, u64>,
    dirty: bool,
    last_flush_ms: u64,
    loaded: bool,
}

#[derive(Clone)]
pub struct NetCache {
    root: PathBuf,
    slots: Arc<StdMutex<HashMap<String, Arc<DownloadSlot>>>>,
    /// 提交/清空串行栅栏（保存 clear_epoch）：防止 clear() 后在途下载把旧文件 rename 写回。
    commit_lock: Arc<StdMutex<u64>>,
    /// 音频目录内存索引：把 O(文件数) 的 read_dir 降为 O(1) 哈希查找。
    audio_index: Arc<StdMutex<AudioIndex>>,
    /// 文件名 → 最近访问毫秒（不依赖文件系统 atime，Windows / noatime 也可靠），延迟批量刷盘。
    lru: Arc<StdMutex<LruState>>,
    /// 按需初始化（清理 .part / 读 .lru.json / 建索引）的一次性栅栏。
    init_once: Arc<OnceLock<()>>,
}

impl NetCache {
    /// 使用缓存基准目录创建缓存；内部拼接 `cache/` 并创建 `meta/` 与 `audio/`。
    ///
    /// 桌面端传入应用数据目录；移动端传入系统缓存目录（`AppPaths::cache_base_dir()`）。
    /// 不要传入 `AppPaths::net_cache_dir()`，避免产生 `cache/cache` 双重前缀。
    pub fn new(cache_base_dir: PathBuf) -> Self {
        let cache = Self::create(cache_base_dir, true);
        cache.ensure_initialized();
        cache
    }

    /// 轻量构造：仅创建 `meta/` 与 `audio/` 目录，不扫描音频目录、不读 `.lru.json`、不清 `.part`。
    /// 首次音频缓存访问或额度裁剪时再按需初始化，避免阻塞核心启动。
    pub(crate) fn new_deferred(cache_base_dir: PathBuf) -> Self {
        Self::create(cache_base_dir, false)
    }

    fn create(cache_base_dir: PathBuf, eager_lru: bool) -> Self {
        let root = cache_base_dir.join("cache");
        let _ = fs::create_dir_all(root.join("meta"));
        let _ = fs::create_dir_all(root.join("audio"));
        let lru_map = if eager_lru {
            load_lru_file(&root.join("audio").join(".lru.json"))
        } else {
            HashMap::new()
        };
        Self {
            root,
            slots: Arc::new(StdMutex::new(HashMap::new())),
            commit_lock: Arc::new(StdMutex::new(0)),
            audio_index: Arc::new(StdMutex::new(AudioIndex {
                dir_mtime: None,
                by_id: HashMap::new(),
                total_bytes: 0,
            })),
            lru: Arc::new(StdMutex::new(LruState {
                map: lru_map,
                dirty: false,
                last_flush_ms: now_millis(),
                loaded: eager_lru,
            })),
            init_once: Arc::new(OnceLock::new()),
        }
    }

    fn ensure_initialized(&self) {
        self.init_once.get_or_init(|| {
            let _commit = self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());
            {
                let mut lru = self.lru.lock().unwrap_or_else(|e| e.into_inner());
                if !lru.loaded {
                    lru.map = load_lru_file(&self.audio_dir().join(".lru.json"));
                    lru.loaded = true;
                }
            }
            self.purge_partial_downloads();
            self.rebuild_audio_index();
        });
    }

    fn dir_mtime(&self) -> Option<SystemTime> {
        fs::metadata(self.audio_dir()).ok().and_then(|m| m.modified().ok())
    }

    fn rebuild_audio_index(&self) {
        let dir = self.audio_dir();
        let mtime = self.dir_mtime();
        let mut by_id: HashMap<i64, Vec<AudioEntry>> = HashMap::new();
        let mut total_bytes = 0u64;
        if let Ok(rd) = fs::read_dir(&dir) {
            for e in rd.flatten() {
                let path = e.path();
                if !is_cached_audio(&path) {
                    continue;
                }
                let name = e.file_name().to_string_lossy().to_string();
                let Ok(meta) = e.metadata() else {
                    continue;
                };
                if !meta.is_file() {
                    continue;
                }
                let size = meta.len();
                total_bytes = total_bytes.saturating_add(size);
                let Some((id, rank)) = parse_any_audio_filename(&name) else {
                    continue;
                };
                by_id.entry(id).or_default().push(AudioEntry {
                    rank,
                    name,
                    path,
                    size,
                    validated: false,
                });
            }
        }
        for v in by_id.values_mut() {
            v.sort_by(|a, b| a.rank.cmp(&b.rank).then_with(|| a.name.cmp(&b.name)));
        }
        let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
        idx.dir_mtime = mtime;
        idx.by_id = by_id;
        idx.total_bytes = total_bytes;
    }

    fn index_upsert(&self, id: i64, rank: usize, name: String, path: PathBuf, size: u64, validated: bool) {
        let mtime = self.dir_mtime();
        let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
        let AudioIndex {
            by_id,
            total_bytes,
            ..
        } = &mut *idx;
        let list = by_id.entry(id).or_default();
        if let Some(existing) = list.iter_mut().find(|e| e.name == name) {
            *total_bytes = total_bytes.saturating_sub(existing.size).saturating_add(size);
            existing.size = size;
            existing.validated = validated;
        } else {
            *total_bytes = total_bytes.saturating_add(size);
            list.push(AudioEntry {
                rank,
                name,
                path,
                size,
                validated,
            });
            list.sort_by(|a, b| a.rank.cmp(&b.rank).then_with(|| a.name.cmp(&b.name)));
        }
        idx.dir_mtime = mtime;
    }

    fn index_remove_names(&self, names: &[String]) {
        if names.is_empty() {
            return;
        }
        let mtime = self.dir_mtime();
        let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
        {
            let AudioIndex {
                by_id,
                total_bytes,
                ..
            } = &mut *idx;
            for n in names {
                if let Some((id, _)) = parse_any_audio_filename(n) {
                    if let Some(list) = by_id.get_mut(&id) {
                        if let Some(pos) = list.iter().position(|e| e.name == *n) {
                            *total_bytes = total_bytes.saturating_sub(list[pos].size);
                            list.remove(pos);
                            let empty = list.is_empty();
                            if empty {
                                by_id.remove(&id);
                            }
                        }
                    }
                }
            }
        }
        idx.dir_mtime = mtime;
    }

    /// 启动时清掉残留 *.part，避免半成品干扰下一次播放。
    pub fn purge_partial_downloads(&self) {
        let Ok(rd) = fs::read_dir(self.audio_dir()) else {
            return;
        };
        for e in rd.flatten() {
            let path = e.path();
            if is_part_file(&path) {
                let _ = fs::remove_file(path);
            }
        }
    }

    fn meta_path(&self, key: &str) -> PathBuf {
        self.root.join("meta").join(format!("{key}.json"))
    }

    fn audio_dir(&self) -> PathBuf {
        self.root.join("audio")
    }

    fn slot(&self, key: &str) -> Arc<DownloadSlot> {
        let mut map = self.slots.lock().unwrap_or_else(|e| e.into_inner());
        map.entry(key.to_string())
            .or_insert_with(|| {
                Arc::new(DownloadSlot {
                    lock: tokio::sync::Mutex::new(()),
                    gen: AtomicU64::new(0),
                })
            })
            .clone()
    }

    fn bump_gen_for_id(&self, id: i64) {
        let prefix = format!("{id}_");
        let map = self.slots.lock().unwrap_or_else(|e| e.into_inner());
        for (k, s) in map.iter() {
            if k.starts_with(&prefix) {
                s.gen.fetch_add(1, Ordering::SeqCst);
            }
        }
    }

    pub fn read_json<T: DeserializeOwned>(&self, key: &str) -> Option<CacheHit<T>> {
        let path = self.meta_path(key);
        let raw = fs::read_to_string(path).ok()?;
        let env: Envelope<T> = serde_json::from_str(&raw).ok()?;
        let age = now_secs().saturating_sub(env.saved_at);
        Some(CacheHit {
            data: env.data,
            from_cache: true,
            age_secs: age,
        })
    }

    pub fn write_json<T: Serialize>(&self, key: &str, data: &T) -> Result<(), String> {
        let env = Envelope {
            saved_at: now_secs(),
            data,
        };
        let json = serde_json::to_string(&env).map_err(|e| e.to_string())?;
        atomic_write(&self.meta_path(key), json.as_bytes())
    }

    pub fn remove_json(&self, key: &str) {
        let _ = fs::remove_file(self.meta_path(key));
    }

    /// 已缓存且可用的音频路径（O(1) 内存索引 + 目录 mtime 校验；精确音质优先，其次按从低到高依次尝试更高音质）。
    /// 忽略未下完的 `*.part`；若某候选文件损坏则立即删除并继续尝试下一个合法高音质候选。
    pub fn audio_cached_path(&self, id: i64, quality: &str) -> Option<PathBuf> {
        let min_rank = quality_rank(quality)?;
        self.ensure_initialized();
        let cur_mtime = self.dir_mtime();
        let need_rebuild = {
            let idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            idx.dir_mtime != cur_mtime
        };
        if need_rebuild {
            self.rebuild_audio_index();
        }

        let mut cands: Vec<AudioEntry> = {
            let idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            idx.by_id
                .get(&id)
                .map(|v| v.iter().filter(|e| e.rank >= min_rank).cloned().collect())
                .unwrap_or_default()
        };

        // 仅当目录在 50ms 粗粒度时钟窗口内刚变动过时才做定向 stat 兜底（覆盖同毫秒外部写入）
        let recent_dir_change = cur_mtime
            .and_then(|m| SystemTime::now().duration_since(m).ok())
            .map(|d| d.as_millis() < 50)
            .unwrap_or(true);
        if cands.is_empty() && recent_dir_change {
            let dir = self.audio_dir();
            for (rank, &q) in QUALITY_ORDER.iter().enumerate().skip(min_rank) {
                for &ext in &KNOWN_AUDIO_EXTS {
                    let name = format!("{id}_{q}.{ext}");
                    let path = dir.join(&name);
                    if let Ok(meta) = fs::metadata(&path) {
                        if meta.is_file() {
                            cands.push(AudioEntry {
                                rank,
                                name,
                                path,
                                size: meta.len(),
                                validated: false,
                            });
                        }
                    }
                }
            }
        }

        for entry in cands {
            if entry.validated {
                if !recent_dir_change && !need_rebuild {
                    // 目录 mtime 未变化且已过粗时钟窗口，文件未被外部删除/替换，直接零 syscall 命中
                    self.touch_lru(&entry.path, false);
                    return Some(entry.path);
                }
                if let Ok(meta) = fs::metadata(&entry.path) {
                    if meta.is_file() && meta.len() == entry.size {
                        self.touch_lru(&entry.path, false);
                        return Some(entry.path);
                    }
                }
            }
            if self.validate_or_remove_indexed(&entry.name, &entry.path) {
                let size = fs::metadata(&entry.path).map(|m| m.len()).unwrap_or(entry.size);
                self.index_upsert(id, entry.rank, entry.name, entry.path.clone(), size, true);
                self.touch_lru(&entry.path, false);
                return Some(entry.path);
            }
        }
        None
    }

    fn validate_or_remove_indexed(&self, name: &str, path: &Path) -> bool {
        match validate_audio_file(path) {
            Ok(()) => true,
            Err(_) => {
                let _ = fs::remove_file(path);
                let removed = [name.to_string()];
                self.index_remove_names(&removed);
                self.lru_remove_names(&removed);
                false
            }
        }
    }

    /// 删除该曲目全部音质（刷新播放源时用，避免更高音质的损坏文件被反复命中）。
    pub fn invalidate_song_audio(&self, id: i64) {
        self.ensure_initialized();
        let _commit = self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());
        self.bump_gen_for_id(id);
        self.remove_matching(id, None);
    }

    fn remove_matching(&self, id: i64, quality: Option<&str>) {
        let dir = self.audio_dir();
        let Ok(rd) = fs::read_dir(&dir) else {
            return;
        };
        let mut removed = Vec::new();
        for e in rd.flatten() {
            let name = e.file_name();
            let name = name.to_string_lossy();
            let Some((q, _)) = parse_audio_filename(&name, id) else {
                continue;
            };
            if quality.is_some_and(|want| q != want) {
                continue;
            }
            let path = e.path();
            if fs::remove_file(&path).is_ok() {
                removed.push(name.to_string());
            }
        }
        self.index_remove_names(&removed);
        self.lru_remove_names(&removed);
    }

    fn touch_lru(&self, path: &Path, force_flush: bool) {
        let Some(name) = path
            .file_name()
            .and_then(|n| n.to_str())
            .map(str::to_string)
        else {
            return;
        };
        let now = now_millis();
        let mut lru = self.lru.lock().unwrap_or_else(|e| e.into_inner());
        lru.map.insert(name, now);
        lru.dirty = true;
        if force_flush || now.saturating_sub(lru.last_flush_ms) >= LRU_FLUSH_INTERVAL_MS {
            self.persist_lru(&lru.map);
            lru.dirty = false;
            lru.last_flush_ms = now;
        }
    }

    fn lru_remove_names(&self, names: &[String]) {
        if names.is_empty() {
            return;
        }
        let mut lru = self.lru.lock().unwrap_or_else(|e| e.into_inner());
        for n in names {
            lru.map.remove(n);
        }
        self.persist_lru(&lru.map);
        lru.dirty = false;
        lru.last_flush_ms = now_millis();
    }

    fn persist_lru(&self, lru: &HashMap<String, u64>) {
        let path = self.audio_dir().join(".lru.json");
        if let Ok(json) = serde_json::to_string(lru) {
            let _ = atomic_write(&path, json.as_bytes());
        }
    }

    pub async fn download_audio(
        &self,
        id: i64,
        quality: &str,
        url: &str,
        max_bytes: u64,
    ) -> Result<PathBuf, String> {
        let key = format!("{id}_{quality}");
        let slot = self.slot(&key);
        let _guard = slot.lock.lock().await;
        let start_gen = slot.gen.load(Ordering::SeqCst);
        let start_epoch = *self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());

        // 持锁后再查：可能已被并发任务下完，或已有更高音质可复用。
        if let Some(p) = self.audio_cached_path(id, quality) {
            return Ok(p);
        }

        let client = download_client()?;
        let resp = client
            .get(url)
            .header(reqwest::header::USER_AGENT, DOWNLOAD_UA)
            .header(reqwest::header::REFERER, DOWNLOAD_REFERER)
            .header(reqwest::header::ACCEPT, "*/*")
            .header(reqwest::header::ACCEPT_ENCODING, "identity")
            .send()
            .await
            .map_err(|e| e.without_url().to_string())?;
        if !resp.status().is_success() {
            return Err(format!("下载失败 HTTP {}", resp.status()));
        }
        let ctype = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_string();
        if is_rejected_content_type(&ctype) {
            return Err(format!("非音频 Content-Type: {ctype}"));
        }
        if let Some(len) = resp.content_length() {
            if len < MIN_AUDIO_BYTES {
                return Err(format!("响应过小：Content-Length={len}"));
            }
        }
        let ext = ext_from_ctype_or_url(&ctype, url);
        let dest_name = format!("{id}_{quality}.{ext}");
        let dest = self.audio_dir().join(&dest_name);
        let tmp = self.audio_dir().join(format!(
            "{id}_{quality}.{ext}.{}.{}.part",
            std::process::id(),
            now_secs()
        ));

        let expected_len = resp.content_length();
        let mut stream = resp.bytes_stream();
        let mut file = tokio::fs::File::create(&tmp)
            .await
            .map_err(|e| e.to_string())?;
        use tokio::io::AsyncWriteExt;
        let mut written: u64 = 0;
        let write_result: Result<(), String> = async {
            while let Some(chunk) = stream.next().await {
                let chunk = chunk.map_err(|e| e.without_url().to_string())?;
                written += chunk.len() as u64;
                file.write_all(&chunk).await.map_err(|e| e.to_string())?;
            }
            file.flush().await.map_err(|e| e.to_string())?;
            Ok(())
        }
        .await;
        drop(file);
        if let Err(e) = write_result {
            let _ = fs::remove_file(&tmp);
            return Err(e);
        }
        if let Err(e) = validate_downloaded(&tmp, written, expected_len) {
            let _ = fs::remove_file(&tmp);
            return Err(e);
        }
        // 在 commit_lock 保护下原子检查 epoch/gen + rename + touch_lru，杜绝 clear() 后复活。
        {
            let epoch = self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());
            if *epoch != start_epoch || slot.gen.load(Ordering::SeqCst) != start_gen {
                let _ = fs::remove_file(&tmp);
                return Err("下载已取消".into());
            }
            if let Err(err) = fs::rename(&tmp, &dest) {
                let _ = fs::remove_file(&dest);
                if let Err(err2) = fs::rename(&tmp, &dest) {
                    let _ = fs::remove_file(&tmp);
                    return Err(format!("{err}; retry: {err2}"));
                }
            }
            if let Some(rank) = quality_rank(quality) {
                self.index_upsert(id, rank, dest_name.clone(), dest.clone(), written, true);
            }
            // 正常提交只标脏并按 5s 节流批量落盘，避免每次下载重写整份 .lru.json。
            self.touch_lru(&dest, false);
        }
        self.enforce_audio_limit_except(max_bytes, Some(&dest_name));
        Ok(dest)
    }

    pub fn enforce_audio_limit(&self, max_bytes: u64) {
        self.enforce_audio_limit_except(max_bytes, None);
    }

    fn refresh_index_if_dir_changed(&self) {
        let cur_mtime = self.dir_mtime();
        let changed = {
            let idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            idx.dir_mtime != cur_mtime
        };
        if changed {
            self.rebuild_audio_index();
        }
    }

    fn enforce_audio_limit_except(&self, max_bytes: u64, keep_name: Option<&str>) {
        if max_bytes == 0 {
            return;
        }
        self.ensure_initialized();
        self.refresh_index_if_dir_changed();
        // 快速路径：增量维护的目录总字节数未超限，O(1) 返回，跳过全目录 read_dir + metadata。
        {
            let idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            if idx.total_bytes <= max_bytes {
                return;
            }
        }
        let _commit = self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());
        self.refresh_index_if_dir_changed();
        {
            let idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            if idx.total_bytes <= max_bytes {
                return;
            }
        }
        let dir = self.audio_dir();
        let lru = self.lru.lock().unwrap_or_else(|e| e.into_inner()).map.clone();
        let mut files: Vec<(PathBuf, String, u64, u64)> = Vec::new();
        let Ok(rd) = fs::read_dir(&dir) else {
            return;
        };
        for e in rd.flatten() {
            let path = e.path();
            if !is_cached_audio(&path) {
                continue;
            }
            let Ok(meta) = e.metadata() else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            let name = e.file_name().to_string_lossy().to_string();
            let accessed = lru.get(&name).copied().unwrap_or_else(|| {
                meta.accessed()
                    .or_else(|_| meta.modified())
                    .ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_millis() as u64)
                    .unwrap_or(0)
            });
            files.push((path, name, meta.len(), accessed));
        }
        let mut total: u64 = files.iter().map(|(_, _, n, _)| *n).sum();
        if total <= max_bytes {
            let mtime = self.dir_mtime();
            let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            idx.dir_mtime = mtime;
            idx.total_bytes = total;
            return;
        }
        files.sort_by_key(|(_, _, _, t)| *t); // oldest first
        let mut removed = Vec::new();
        for (path, name, len, _) in files {
            if total <= max_bytes {
                break;
            }
            if keep_name == Some(name.as_str()) {
                continue;
            }
            if fs::remove_file(&path).is_ok() {
                total = total.saturating_sub(len);
                removed.push(name);
            }
        }
        drop(lru);
        self.index_remove_names(&removed);
        self.lru_remove_names(&removed);
        let mtime = self.dir_mtime();
        let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
        idx.dir_mtime = mtime;
        idx.total_bytes = total;
    }

    pub fn stats(&self) -> CacheStats {
        let meta_bytes = dir_size(&self.root.join("meta")) + dir_size(&self.root.join("covers"));
        let (audio_bytes, audio_files) = dir_size_count(&self.audio_dir());
        CacheStats {
            total_bytes: meta_bytes + audio_bytes,
            meta_bytes,
            audio_bytes,
            audio_files,
        }
    }

    pub fn clear(&self) -> Result<(), String> {
        let mut epoch = self.commit_lock.lock().unwrap_or_else(|e| e.into_inner());
        *epoch += 1;
        // 作废所有在途下载，避免清完后又被 rename 写回。
        {
            let map = self.slots.lock().unwrap_or_else(|e| e.into_inner());
            for s in map.values() {
                s.gen.fetch_add(1, Ordering::SeqCst);
            }
        }
        for sub in ["meta", "audio", "covers"] {
            let p = self.root.join(sub);
            if p.exists() {
                fs::remove_dir_all(&p).map_err(|e| e.to_string())?;
            }
            fs::create_dir_all(&p).map_err(|e| e.to_string())?;
        }
        {
            let mut idx = self.audio_index.lock().unwrap_or_else(|e| e.into_inner());
            idx.by_id.clear();
            idx.total_bytes = 0;
            idx.dir_mtime = self.dir_mtime();
        }
        {
            let mut lru = self.lru.lock().unwrap_or_else(|e| e.into_inner());
            lru.map.clear();
            lru.dirty = false;
            lru.loaded = true;
            lru.last_flush_ms = now_millis();
        }
        Ok(())
    }
}

fn is_part_file(path: &Path) -> bool {
    path.extension().and_then(|x| x.to_str()) == Some("part")
        || path
            .file_name()
            .and_then(|x| x.to_str())
            .is_some_and(|n| n.ends_with(".part"))
}

fn is_lru_index(path: &Path) -> bool {
    path.file_name().and_then(|n| n.to_str()) == Some(".lru.json")
}

/// 计入 LRU / 用量的完整音频缓存文件（排除 .part 与索引）。
fn is_cached_audio(path: &Path) -> bool {
    !is_part_file(path) && !is_lru_index(path)
}

fn load_lru_file(path: &Path) -> HashMap<String, u64> {
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// 解析 `{id}_{quality}.{ext}`（不含 `.part`），供构建全目录内存索引。
fn parse_any_audio_filename(name: &str) -> Option<(i64, usize)> {
    if name.ends_with(".part") {
        return None;
    }
    let (id_str, rest) = name.split_once('_')?;
    let id = id_str.parse::<i64>().ok()?;
    let (quality, ext) = rest.split_once('.')?;
    if ext.is_empty() {
        return None;
    }
    let rank = quality_rank(quality)?;
    Some((id, rank))
}

/// `{id}_{quality}.{ext}`，也接受清扫时的 `{id}_{quality}.{ext}.{pid}.{ts}.part`。
/// 要求 `{id}_` 后面紧跟已知音质名，避免 `42` 误匹配 `420_exhigh.mp3`。
fn parse_audio_filename(name: &str, id: i64) -> Option<(&str, &str)> {
    let rest = name.strip_prefix(&format!("{id}_"))?;
    let rest = rest.strip_suffix(".part").unwrap_or(rest);
    let (quality, ext) = rest.split_once('.')?;
    if quality.is_empty() || ext.is_empty() {
        return None;
    }
    if quality_rank(quality).is_none() {
        return None;
    }
    Some((quality, ext))
}

fn is_rejected_content_type(ctype: &str) -> bool {
    let c = ctype.to_ascii_lowercase();
    if c.is_empty() || c.contains("octet-stream") || c.contains("audio/") {
        return false;
    }
    c.contains("json")
        || c.contains("html")
        || c.contains("javascript")
        || c.contains("xml")
        || c.contains("text/plain")
        || c.contains("text/css")
}

fn looks_like_text_error(buf: &[u8]) -> bool {
    let start = buf
        .iter()
        .position(|&b| !b.is_ascii_whitespace())
        .map(|i| &buf[i..])
        .unwrap_or(buf);
    start.starts_with(b"<") || start.starts_with(b"{") || start.starts_with(b"[")
}

fn looks_like_audio(buf: &[u8]) -> bool {
    if buf.len() < 12 {
        return false;
    }
    if buf.starts_with(b"ID3") || buf.starts_with(b"fLaC") || buf.starts_with(b"OggS") {
        return true;
    }
    if buf.starts_with(b"APETAGEX") {
        return true;
    }
    // MP3 / AAC ADTS 帧同步
    if buf[0] == 0xFF && (buf[1] & 0xE0) == 0xE0 {
        return true;
    }
    // MP4 / M4A
    if &buf[4..8] == b"ftyp" {
        return true;
    }
    // WAV
    if buf.starts_with(b"RIFF") && &buf[8..12] == b"WAVE" {
        return true;
    }
    false
}

fn peek_head(path: &Path, n: usize) -> Option<Vec<u8>> {
    use std::io::Read;
    let mut f = fs::File::open(path).ok()?;
    let mut buf = vec![0u8; n];
    let k = f.read(&mut buf).ok()?;
    buf.truncate(k);
    Some(buf)
}

fn validate_audio_file(path: &Path) -> Result<(), String> {
    let meta = fs::metadata(path).map_err(|e| e.to_string())?;
    if !meta.is_file() {
        return Err("不是文件".into());
    }
    let len = meta.len();
    if len == 0 {
        return Err("文件为空".into());
    }
    if len < MIN_AUDIO_BYTES {
        return Err(format!("文件过小：{len} 字节"));
    }
    let head = peek_head(path, 16).unwrap_or_default();
    if looks_like_text_error(&head) {
        return Err("文件内容不是音频".into());
    }
    if !looks_like_audio(&head) {
        // 体积足够且不是文本错误页时放行（少见容器），否则拒绝。
        if len < 32 * 1024 {
            return Err("无法识别音频格式".into());
        }
    }
    Ok(())
}

fn validate_downloaded(tmp: &Path, written: u64, expected_len: Option<u64>) -> Result<(), String> {
    if written == 0 {
        return Err("下载文件为空".into());
    }
    if written < MIN_AUDIO_BYTES {
        return Err(format!("下载过小：{written} 字节"));
    }
    if let Some(exp) = expected_len {
        if written != exp {
            return Err(format!(
                "下载不完整：Content-Length={exp}，实际写入={written}"
            ));
        }
    }
    validate_audio_file(tmp)
}

fn ext_from_ctype_or_url(ctype: &str, url: &str) -> &'static str {
    let c = ctype.to_ascii_lowercase();
    if c.contains("flac") {
        return "flac";
    }
    if c.contains("mp4") || c.contains("m4a") || c.contains("aac") {
        return "m4a";
    }
    if c.contains("mpeg") || c.contains("mp3") {
        return "mp3";
    }
    if c.contains("ogg") {
        return "ogg";
    }
    if c.contains("wav") {
        return "wav";
    }
    let u = url.to_ascii_lowercase();
    let path = u.split(['?', '#']).next().unwrap_or(&u);
    if path.ends_with(".flac") || path.contains(".flac") {
        return "flac";
    }
    if path.ends_with(".m4a")
        || path.ends_with(".mp4")
        || path.contains(".m4a")
        || path.contains(".mp4")
    {
        return "m4a";
    }
    if path.contains(".ogg") {
        return "ogg";
    }
    "mp3"
}

fn dir_size(path: &Path) -> u64 {
    let Ok(rd) = fs::read_dir(path) else {
        return 0;
    };
    rd.flatten()
        .filter_map(|e| e.metadata().ok())
        .filter(|m| m.is_file())
        .map(|m| m.len())
        .sum()
}

fn dir_size_count(path: &Path) -> (u64, u32) {
    let Ok(rd) = fs::read_dir(path) else {
        return (0, 0);
    };
    let mut bytes = 0u64;
    let mut n = 0u32;
    for e in rd.flatten() {
        if !is_cached_audio(&e.path()) {
            continue;
        }
        if let Ok(m) = e.metadata() {
            if m.is_file() {
                bytes += m.len();
                n += 1;
            }
        }
    }
    (bytes, n)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::thread;

    fn tmp_cache() -> (NetCache, tempfile_dir::Tmp) {
        let t = tempfile_dir::Tmp::new();
        (NetCache::new(t.path.clone()), t)
    }

    /// 极小临时目录工具，避免额外 dev-dependency。
    mod tempfile_dir {
        use std::path::PathBuf;
        pub struct Tmp {
            pub path: PathBuf,
        }
        impl Tmp {
            pub fn new() -> Self {
                let path = std::env::temp_dir().join(format!(
                    "slim-music-cache-test-{}-{}",
                    std::process::id(),
                    super::now_secs_unique()
                ));
                std::fs::create_dir_all(&path).unwrap();
                Self { path }
            }
        }
        impl Drop for Tmp {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.path);
            }
        }
    }

    fn now_secs_unique() -> u128 {
        static N: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let t = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        t + u128::from(N.fetch_add(1, Ordering::SeqCst))
    }

    fn fake_mp3(n: usize) -> Vec<u8> {
        let mut v = b"ID3".to_vec();
        v.resize(n.max(12), 0x00);
        v
    }

    fn write_audio(cache: &NetCache, id: i64, quality: &str, ext: &str, n: usize) -> PathBuf {
        let p = cache.audio_dir().join(format!("{id}_{quality}.{ext}"));
        fs::write(&p, fake_mp3(n)).unwrap();
        p
    }

    #[test]
    fn quality_rank_order() {
        assert!(quality_rank("standard").unwrap() < quality_rank("higher").unwrap());
        assert!(quality_rank("higher").unwrap() < quality_rank("exhigh").unwrap());
        assert!(quality_rank("exhigh").unwrap() < quality_rank("lossless").unwrap());
        assert!(quality_rank("lossless").unwrap() < quality_rank("hires").unwrap());
        assert!(quality_rank("foo").is_none());
    }

    #[test]
    fn parse_filename_and_ignore_part() {
        assert_eq!(
            parse_audio_filename("42_exhigh.mp3", 42),
            Some(("exhigh", "mp3"))
        );
        assert_eq!(
            parse_audio_filename("42_exhigh.mp3.123.99.part", 42).map(|(q, _)| q),
            Some("exhigh")
        );
        // 不会把 420_exhigh 当成 42_
        assert!(parse_audio_filename("420_exhigh.mp3", 42).is_none());
        assert!(parse_audio_filename("42_unknown.mp3", 42).is_none());
    }

    #[test]
    fn looks_like_audio_and_errors() {
        assert!(looks_like_audio(&fake_mp3(16)));
        assert!(looks_like_audio(b"fLaC........"));
        assert!(looks_like_audio(b"OggS........"));
        let mut m4a = vec![0u8; 16];
        m4a[4..8].copy_from_slice(b"ftyp");
        assert!(looks_like_audio(&m4a));
        assert!(looks_like_text_error(b"  {\"code\":404}"));
        assert!(looks_like_text_error(b"<html>err</html>"));
        assert!(is_rejected_content_type("application/json"));
        assert!(is_rejected_content_type("text/html; charset=utf-8"));
        assert!(!is_rejected_content_type("audio/mpeg"));
        assert!(!is_rejected_content_type("application/octet-stream"));
        assert!(!is_rejected_content_type(""));
    }

    #[test]
    fn exact_hit_and_rejects_tiny_or_html() {
        let (c, _t) = tmp_cache();
        write_audio(&c, 7, "exhigh", "mp3", 16 * 1024);
        let hit = c.audio_cached_path(7, "exhigh").unwrap();
        assert!(hit.to_string_lossy().ends_with("7_exhigh.mp3"));

        // 过小
        let tiny = c.audio_dir().join("8_exhigh.mp3");
        fs::write(&tiny, fake_mp3(100)).unwrap();
        assert!(c.audio_cached_path(8, "exhigh").is_none());
        assert!(!tiny.exists(), "损坏文件应被删除");

        // HTML 错误页
        let html = c.audio_dir().join("9_exhigh.mp3");
        fs::write(&html, b"<html>forbidden</html>".repeat(800)).unwrap();
        assert!(c.audio_cached_path(9, "exhigh").is_none());
        assert!(!html.exists());
    }

    #[test]
    fn higher_quality_reused_never_lower() {
        let (c, _t) = tmp_cache();
        write_audio(&c, 1, "exhigh", "mp3", 16 * 1024);
        // 用户选 standard / higher，可复用 exhigh
        let p = c.audio_cached_path(1, "standard").unwrap();
        assert!(p.to_string_lossy().contains("1_exhigh."));
        let p2 = c.audio_cached_path(1, "higher").unwrap();
        assert!(p2.to_string_lossy().contains("1_exhigh."));
        // 用户选 lossless，不能用 exhigh
        assert!(c.audio_cached_path(1, "lossless").is_none());
        assert!(c.audio_cached_path(1, "hires").is_none());

        // 同时有 higher 与 hires 时，选 standard 应取刚好更高的 higher，而不是跨到 hires
        write_audio(&c, 2, "higher", "mp3", 16 * 1024);
        write_audio(&c, 2, "hires", "flac", 16 * 1024);
        let p = c.audio_cached_path(2, "standard").unwrap();
        assert!(p.to_string_lossy().contains("2_higher."));
    }

    #[test]
    fn ignore_part_and_prefix_collision() {
        let (c, _t) = tmp_cache();
        fs::write(c.audio_dir().join("5_exhigh.mp3.part"), fake_mp3(16 * 1024)).unwrap();
        assert!(c.audio_cached_path(5, "exhigh").is_none());
        write_audio(&c, 51, "exhigh", "mp3", 16 * 1024);
        assert!(c.audio_cached_path(5, "exhigh").is_none());
        assert!(c.audio_cached_path(51, "exhigh").is_some());
    }

    #[test]
    fn lru_evicts_oldest() {
        let (c, _t) = tmp_cache();
        let a = write_audio(&c, 1, "exhigh", "mp3", 20 * 1024);
        thread::sleep(std::time::Duration::from_millis(20));
        let b = write_audio(&c, 2, "exhigh", "mp3", 20 * 1024);
        thread::sleep(std::time::Duration::from_millis(20));
        // 访问 a，使其比 b 新
        assert!(c.audio_cached_path(1, "exhigh").is_some());
        thread::sleep(std::time::Duration::from_millis(20));
        // 上限刚好只容下一个 20KB 文件（再加一点余量不够两个）
        c.enforce_audio_limit(28 * 1024);
        assert!(a.exists(), "最近访问的应保留");
        assert!(!b.exists(), "更久未访问的应淘汰");
    }

    #[test]
    fn stats_skip_part_and_clear_drops_audio() {
        let (c, _t) = tmp_cache();
        write_audio(&c, 1, "exhigh", "mp3", 16 * 1024);
        fs::write(c.audio_dir().join("1_exhigh.mp3.part"), fake_mp3(16 * 1024)).unwrap();
        let s = c.stats();
        assert_eq!(s.audio_files, 1);
        assert!(s.audio_bytes >= 16 * 1024);
        c.clear().unwrap();
        let s = c.stats();
        assert_eq!(s.audio_files, 0);
        assert_eq!(s.audio_bytes, 0);
        assert!(c.audio_cached_path(1, "exhigh").is_none());
    }

    #[test]
    fn invalidate_song_removes_all_qualities() {
        let (c, _t) = tmp_cache();
        write_audio(&c, 3, "standard", "mp3", 16 * 1024);
        write_audio(&c, 3, "hires", "flac", 16 * 1024);
        write_audio(&c, 4, "exhigh", "mp3", 16 * 1024);
        c.invalidate_song_audio(3);
        assert!(c.audio_cached_path(3, "standard").is_none());
        assert!(c.audio_cached_path(3, "hires").is_none());
        assert!(c.audio_cached_path(4, "exhigh").is_some());
    }

    fn serve_bytes(status: &str, ctype: &str, body: Vec<u8>, extra: &str) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let status = status.to_string();
        let ctype = ctype.to_string();
        let extra = extra.to_string();
        thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let _ = s.read(&mut buf);
            let header = format!(
                "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nConnection: close\r\n{extra}\r\n",
                body.len()
            );
            let _ = s.write_all(header.as_bytes());
            let _ = s.write_all(&body);
        });
        format!("http://{addr}/song.mp3")
    }

    #[tokio::test]
    async fn download_saves_valid_mp3_and_rejects_html() {
        let (c, _t) = tmp_cache();
        let body = fake_mp3(16 * 1024);
        let url = serve_bytes("200 OK", "audio/mpeg", body, "");
        let p = c
            .download_audio(11, "exhigh", &url, 100 * 1024 * 1024)
            .await
            .expect("download ok");
        assert!(p.ends_with("11_exhigh.mp3"));
        assert!(c.audio_cached_path(11, "exhigh").is_some());

        let url = serve_bytes("200 OK", "text/html", b"<html>error</html>".repeat(600), "");
        let err = c
            .download_audio(12, "exhigh", &url, 100 * 1024 * 1024)
            .await
            .unwrap_err();
        assert!(
            err.contains("Content-Type") || err.contains("不是音频") || err.contains("过小"),
            "unexpected: {err}"
        );
        assert!(c.audio_cached_path(12, "exhigh").is_none());
    }

    #[tokio::test]
    async fn download_rejects_tiny_and_http_error() {
        let (c, _t) = tmp_cache();
        let url = serve_bytes("200 OK", "audio/mpeg", fake_mp3(100), "");
        assert!(c
            .download_audio(13, "exhigh", &url, 100 * 1024 * 1024)
            .await
            .is_err());
        assert!(c.audio_cached_path(13, "exhigh").is_none());

        let url = serve_bytes("403 Forbidden", "text/html", b"<h1>no</h1>".to_vec(), "");
        let err = c
            .download_audio(14, "exhigh", &url, 100 * 1024 * 1024)
            .await
            .unwrap_err();
        assert!(err.contains("403"), "{err}");
        assert!(c.audio_cached_path(14, "exhigh").is_none());
    }

    #[tokio::test]
    async fn download_reuses_higher_without_new_file() {
        let (c, _t) = tmp_cache();
        write_audio(&c, 20, "hires", "flac", 16 * 1024);
        // 即使 URL 不可达，也应直接复用更高音质
        let p = c
            .download_audio(20, "standard", "http://127.0.0.1:1/nope", 100 * 1024 * 1024)
            .await
            .unwrap();
        assert!(p.to_string_lossy().contains("20_hires."));
    }

    #[test]
    fn deferred_new_purges_part_and_builds_index_lazily() {
        let t = tempfile_dir::Tmp::new();
        let audio_dir = t.path.join("cache").join("audio");
        std::fs::create_dir_all(&audio_dir).unwrap();
        let f = audio_dir.join("7_exhigh.mp3");
        fs::write(&f, fake_mp3(16 * 1024)).unwrap();
        let part = audio_dir.join("7_exhigh.mp3.123.456.part");
        fs::write(&part, fake_mp3(16 * 1024)).unwrap();

        let c = NetCache::new_deferred(t.path.clone());
        assert!(part.exists(), "延迟初始化构造时不应扫描/清理音频目录");
        assert_eq!(c.audio_cached_path(7, "exhigh"), Some(f));
        assert!(!part.exists(), "首次音频访问时应清理残留 .part");
    }

    #[tokio::test]
    async fn download_under_limit_skips_lru_flush_and_updates_total_bytes() {
        let (c, _t) = tmp_cache();
        {
            let mut lru = c.lru.lock().unwrap();
            lru.last_flush_ms = now_millis();
        }
        let url = serve_bytes("200 OK", "audio/mpeg", fake_mp3(16 * 1024), "");
        let p = c
            .download_audio(15, "exhigh", &url, 100 * 1024 * 1024)
            .await
            .expect("download ok");
        assert!(p.is_file());
        assert!(
            !c.audio_dir().join(".lru.json").exists(),
            "额度充足时下载不应强制重写 .lru.json"
        );
        let size = fs::metadata(&p).unwrap().len();
        {
            let idx = c.audio_index.lock().unwrap();
            assert_eq!(idx.total_bytes, size);
        }
        // 收紧额度后仍能按 LRU 淘汰并同步总字节数
        c.enforce_audio_limit(size.saturating_sub(1));
        assert!(!p.exists());
        let idx = c.audio_index.lock().unwrap();
        assert_eq!(idx.total_bytes, 0);
    }
}
