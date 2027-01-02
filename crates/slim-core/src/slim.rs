//! SlimCore 业务门面：脱离桌面壳层的统一入口，供 Flutter v2 与集成测试直接调用。
//!
//! 并发约定：
//! - `settings` / `cookie` 使用标准库互斥锁，只在同步短临界区内访问，绝不跨 `.await` 持锁；
//! - 桌面端文件夹监听回调只捕获本地服务与广播发送端，反向依赖由独立子状态 `LocalService` 隔离；
//! - `CoreInner` 将监听器声明为首字段，确保析构时先停止并回收监听线程。

use crate::cache::{CacheHit, CacheStats, NetCache, PlaySrc};
use crate::local::{self, Library, LocalTrack, SharedLocalTracks};
#[cfg(any(test, not(any(target_os = "android", target_os = "ios"))))]
use crate::local::ApplyResult;
use crate::local_playlists::{LocalPlaylist, LocalPlaylistStore, SharedLocalPlaylists};
use crate::model::{LyricPayload, Playlist, Profile, Track};
use crate::ncm;
use crate::paths::AppPaths;
use crate::settings::{normalize_settings, PlaybackSession, Settings, Store, QUALITY_LEVELS};
use std::path::Path;
#[cfg(any(test, not(any(target_os = "android", target_os = "ios"))))]
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex as StdMutex};

#[cfg(not(any(target_os = "android", target_os = "ios")))]
use crate::folder_watch::FolderWatcher;

pub type CoreResult<T> = Result<T, String>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoreOptions {
    pub watch_local_folders: bool,
}

impl Default for CoreOptions {
    fn default() -> Self {
        Self {
            watch_local_folders: true,
        }
    }
}

struct LocalGate {
    folders: Vec<String>,
}

/// 本地曲库子状态：用同一把互斥门串行化目录配置读写、扫描与监听增量应用。
/// 监听回调只持有本服务的 `Arc`，不会反向引用核心整体或监听器自身。
struct LocalService {
    library: Library,
    gate: StdMutex<LocalGate>,
}

impl LocalService {
    fn new(data_dir: &Path, cache_dir: &Path, folders: Vec<String>) -> Self {
        Self {
            library: Library::new_lazy(data_dir, cache_dir),
            gate: StdMutex::new(LocalGate { folders }),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, LocalGate> {
        self.gate.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn cached(&self) -> SharedLocalTracks {
        let _gate = self.lock();
        self.library.cached()
    }

    fn scan(&self) -> SharedLocalTracks {
        let gate = self.lock();
        self.library.scan(&gate.folders)
    }

    /// 原子替换配置目录并立即裁剪目录外曲目。
    fn replace_folders(&self, folders: Vec<String>) {
        let mut gate = self.lock();
        gate.folders = folders;
        self.library.prune_outside_folders(&gate.folders);
    }

    #[cfg(any(test, not(any(target_os = "android", target_os = "ios"))))]
    fn apply_watched_paths(&self, paths: &[PathBuf]) -> ApplyResult {
        let gate = self.lock();
        self.library.apply_paths(&gate.folders, paths)
    }
}

struct CoreInner {
    // 必须保持为首字段：析构时最先停止监听器并 join 工作线程。
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    watcher: StdMutex<Option<FolderWatcher>>,
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    watch_enabled: bool,
    paths: AppPaths,
    store: Store,
    cache: NetCache,
    local_pls: std::sync::OnceLock<LocalPlaylistStore>,
    local: Arc<LocalService>,
    cookie: StdMutex<Option<String>>,
    profile_cache: StdMutex<Option<(String, Profile)>>,
    profile_revalidated: AtomicBool,
    liked_revalidated: AtomicBool,
    settings: StdMutex<Settings>,
    save_settings_lock: StdMutex<()>,
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    updates: tokio::sync::broadcast::Sender<ApplyResult>,
}

const DAILY_CACHE_TTL_SECS: u64 = 6 * 3600;

/// 不可逆的账号隔离缓存键（SipHash + FNV）：不暴露原始 cookie，也不落日志。
fn cookie_hash_hex(cookie: Option<&str>) -> String {
    use std::collections::hash_map::DefaultHasher;
    use std::hash::{Hash, Hasher};
    let mut sip = DefaultHasher::new();
    let fnv_val = match cookie {
        Some(c) => {
            1u8.hash(&mut sip);
            c.hash(&mut sip);
            local::fnv(c)
        }
        None => {
            0u8.hash(&mut sip);
            0u64
        }
    };
    format!("{:016x}{:016x}", sip.finish(), fnv_val)
}

#[derive(Clone)]
pub struct SlimCore {
    inner: Arc<CoreInner>,
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn send_library_update(
    updates: &tokio::sync::broadcast::Sender<ApplyResult>,
    result: ApplyResult,
) {
    if result.library_changed || !result.lyrics_changed.is_empty() {
        let _ = updates.send(result);
    }
}

impl SlimCore {
    pub fn open(paths: AppPaths) -> CoreResult<Self> {
        Self::open_with_options(paths, CoreOptions::default())
    }

    pub fn open_with_options(paths: AppPaths, options: CoreOptions) -> CoreResult<Self> {
        paths.ensure_base_dirs()?;
        let store = Store::new(paths.data_dir().to_path_buf());
        // 轻量启动：local_playlists.json / 音频缓存目录索引 / local_index.json / 递归目录监听
        // 均延后到首次实际使用，避免阻塞 sessionController.init() 与首屏渲染。
        let cache = NetCache::new_deferred(paths.cache_base_dir().to_path_buf());
        let settings = store.load_settings();
        let cookie = store.load_cookie();
        // 冷启动瞬时预热磁盘持久化的 Profile 缓存（账号隔离，微秒级读取，彻底消除启动无登录假态卡顿）。
        let initial_profile = cookie.as_deref().and_then(|c| {
            let key = cookie_hash_hex(Some(c));
            cache
                .read_json::<Profile>(&format!("profile_{key}"))
                .map(|hit| (key, hit.data))
        });
        let local = Arc::new(LocalService::new(
            paths.data_dir(),
            paths.cache_base_dir(),
            settings.local_folders.clone(),
        ));

        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        let updates = {
            let (tx, _rx) = tokio::sync::broadcast::channel::<ApplyResult>(64);
            tx
        };

        #[cfg(any(target_os = "android", target_os = "ios"))]
        let _ = options;

        let inner = CoreInner {
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            watcher: StdMutex::new(None),
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            watch_enabled: options.watch_local_folders,
            paths,
            store,
            cache,
            local_pls: std::sync::OnceLock::new(),
            local,
            cookie: StdMutex::new(cookie),
            profile_cache: StdMutex::new(initial_profile),
            profile_revalidated: AtomicBool::new(false),
            liked_revalidated: AtomicBool::new(false),
            settings: StdMutex::new(settings),
            save_settings_lock: StdMutex::new(()),
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            updates,
        };
        Ok(Self {
            inner: Arc::new(inner),
        })
    }

    fn local_playlists_store(&self) -> &LocalPlaylistStore {
        self.inner.local_pls.get_or_init(|| {
            LocalPlaylistStore::new(self.inner.paths.data_dir().to_path_buf())
        })
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    fn ensure_watcher(&self) {
        if !self.inner.watch_enabled {
            return;
        }
        let mut guard = self.inner.watcher.lock().unwrap_or_else(|e| e.into_inner());
        if guard.is_some() {
            return;
        }
        let watch_folders = self.settings_snapshot().local_folders;
        let watch_local = Arc::clone(&self.inner.local);
        let watch_updates = self.inner.updates.clone();
        match FolderWatcher::start(&watch_folders, move |paths| {
            let result = watch_local.apply_watched_paths(&paths);
            send_library_update(&watch_updates, result);
        }) {
            Ok(watcher) => *guard = Some(watcher),
            Err(err) => {
                // 监听不可用不阻断核心启动，仅记录原因。
                eprintln!("本地文件夹监听启动失败: {err}");
            }
        }
    }

    pub fn paths(&self) -> &AppPaths {
        &self.inner.paths
    }

    fn cookie(&self) -> Option<String> {
        self.inner
            .cookie
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn set_cookie(&self, value: Option<String>) {
        *self.inner.cookie.lock().unwrap_or_else(|e| e.into_inner()) = value;
        *self.inner.profile_cache.lock().unwrap_or_else(|e| e.into_inner()) = None;
        self.inner.profile_revalidated.store(false, Ordering::SeqCst);
        self.inner.liked_revalidated.store(false, Ordering::SeqCst);
    }

    fn settings_snapshot(&self) -> Settings {
        self.inner
            .settings
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    // ==================== 认证与网易云账号 ====================

    pub async fn login_qr_key(&self) -> CoreResult<ncm::QrKey> {
        ncm::qr_key().await
    }

    pub async fn login_qr_check(&self, key: String) -> CoreResult<i64> {
        let (code, cookie) = ncm::qr_check(&key).await?;
        if let Some(c) = cookie {
            // 先确保落盘成功，再更新内存态，避免磁盘与内存不一致。
            self.inner.store.save_cookie(Some(&c))?;
            self.set_cookie(Some(c));
        }
        Ok(code)
    }

    pub async fn logout(&self) -> CoreResult<()> {
        let old_cookie = self.cookie();
        self.inner.store.save_cookie(None)?;
        self.set_cookie(None);
        if let Some(ref c) = old_cookie {
            let key = cookie_hash_hex(Some(c));
            self.inner.cache.remove_json(&format!("profile_{key}"));
            self.inner.cache.remove_json(&format!("liked_{key}"));
        }
        Ok(())
    }

    fn spawn_profile_revalidate(&self, cookie_str: String, key: String) {
        if self.inner.profile_revalidated.swap(true, Ordering::SeqCst) {
            return;
        }
        let inner = Arc::clone(&self.inner);
        let _ = tokio::spawn(async move {
            let cookie_opt = Some(cookie_str);
            match ncm::profile(&cookie_opt).await {
                Ok(Some(p)) => {
                    let cur_key = {
                        let c = inner.cookie.lock().unwrap_or_else(|e| e.into_inner());
                        cookie_hash_hex(c.as_deref())
                    };
                    if cur_key != key {
                        return;
                    }
                    let _ = inner.cache.write_json(&format!("profile_{key}"), &p);
                    *inner.profile_cache.lock().unwrap_or_else(|e| e.into_inner()) = Some((key, p));
                }
                Ok(None) => {
                    // 服务端明确返回未登录（cookie 失效）时才清理缓存，网络波动不踢下线。
                    let cur_key = {
                        let c = inner.cookie.lock().unwrap_or_else(|e| e.into_inner());
                        cookie_hash_hex(c.as_deref())
                    };
                    if cur_key == key {
                        inner.cache.remove_json(&format!("profile_{key}"));
                        *inner.profile_cache.lock().unwrap_or_else(|e| e.into_inner()) = None;
                    }
                }
                Err(_) => {
                    // 离线或临时超时允许后续再次校验，同时保留磁盘缓存供秒开展示。
                    inner.profile_revalidated.store(false, Ordering::SeqCst);
                }
            }
        });
    }

    async fn cached_profile(&self, cookie: &Option<String>) -> CoreResult<Option<Profile>> {
        let Some(c) = cookie.as_deref() else {
            return Ok(None);
        };
        let key = cookie_hash_hex(Some(c));
        {
            let guard = self
                .inner
                .profile_cache
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some((cached_key, profile)) = guard.as_ref() {
                if *cached_key == key {
                    let result = profile.clone();
                    drop(guard);
                    self.spawn_profile_revalidate(c.to_string(), key);
                    return Ok(Some(result));
                }
            }
        }
        // 磁盘二级缓存命中：瞬时返回并后台静默校验
        if let Some(hit) = self.inner.cache.read_json::<Profile>(&format!("profile_{key}")) {
            let p = hit.data;
            {
                let mut guard = self
                    .inner
                    .profile_cache
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
                *guard = Some((key.clone(), p.clone()));
            }
            self.spawn_profile_revalidate(c.to_string(), key);
            return Ok(Some(p));
        }
        let profile = ncm::profile(cookie).await?;
        if let Some(ref p) = profile {
            let _ = self.inner.cache.write_json(&format!("profile_{key}"), p);
            let mut guard = self
                .inner
                .profile_cache
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            *guard = Some((key, p.clone()));
            self.inner.profile_revalidated.store(true, Ordering::SeqCst);
        }
        Ok(profile)
    }

    pub async fn profile(&self) -> CoreResult<Option<Profile>> {
        let c = self.cookie();
        self.cached_profile(&c).await
    }

    pub async fn daily_recommend(&self) -> CoreResult<Vec<Track>> {
        let c = self.cookie();
        let enabled = self.settings_snapshot().cache_enabled;
        let key = format!("daily_{}", cookie_hash_hex(c.as_deref()));
        let cached = if enabled {
            self.inner
                .cache
                .read_json::<Vec<Track>>(&key)
                .filter(|hit| !hit.data.is_empty())
        } else {
            None
        };
        if let Some(ref hit) = cached {
            if hit.age_secs < DAILY_CACHE_TTL_SECS {
                return Ok(hit.data.clone());
            }
        }
        match ncm::daily(&c).await {
            Ok(tracks) if !tracks.is_empty() => {
                if enabled {
                    let _ = self.inner.cache.write_json(&key, &tracks);
                }
                Ok(tracks)
            }
            Ok(tracks) => Ok(cached.map(|h| h.data).unwrap_or(tracks)),
            Err(err) => match cached {
                Some(hit) => Ok(hit.data),
                None => Err(err),
            },
        }
    }

    pub async fn search(&self, keywords: String, offset: u32) -> CoreResult<Vec<Track>> {
        let c = self.cookie();
        ncm::search(&c, &keywords, offset).await
    }

    pub async fn liked_ids(&self) -> CoreResult<Vec<i64>> {
        let c = self.cookie();
        let p = self.cached_profile(&c).await?.ok_or("请先登录")?;
        let key = format!("liked_{}", cookie_hash_hex(c.as_deref()));
        if let Some(hit) = self.inner.cache.read_json::<Vec<i64>>(&key) {
            if !self.inner.liked_revalidated.swap(true, Ordering::SeqCst) {
                let inner = Arc::clone(&self.inner);
                let cookie_bg = c.clone();
                let uid = p.user_id;
                let cache_key = key.clone();
                let _ = tokio::spawn(async move {
                    if let Ok(ids) = ncm::liked_ids(&cookie_bg, uid).await {
                        let _ = inner.cache.write_json(&cache_key, &ids);
                    } else {
                        inner.liked_revalidated.store(false, Ordering::SeqCst);
                    }
                });
            }
            return Ok(hit.data);
        }
        let ids = ncm::liked_ids(&c, p.user_id).await?;
        let _ = self.inner.cache.write_json(&key, &ids);
        self.inner.liked_revalidated.store(true, Ordering::SeqCst);
        Ok(ids)
    }

    pub async fn like_track(&self, id: i64, like: bool) -> CoreResult<()> {
        let c = self.cookie();
        ncm::like_track(&c, id, like).await?;
        // 同步更新本地红心缓存，保证下次冷启动零延迟且一致。
        let key = format!("liked_{}", cookie_hash_hex(c.as_deref()));
        if let Some(mut hit) = self.inner.cache.read_json::<Vec<i64>>(&key) {
            if like {
                if !hit.data.contains(&id) {
                    hit.data.push(id);
                }
            } else {
                hit.data.retain(|&x| x != id);
            }
            let _ = self.inner.cache.write_json(&key, &hit.data);
        }
        Ok(())
    }

    pub async fn playlist_create(&self, name: String) -> CoreResult<i64> {
        let c = self.cookie();
        ncm::playlist_create(&c, &name).await
    }

    pub async fn playlist_delete(&self, id: i64) -> CoreResult<()> {
        let c = self.cookie();
        ncm::playlist_delete(&c, id).await
    }

    pub async fn playlist_subscribe(&self, id: i64, subscribe: bool) -> CoreResult<()> {
        let c = self.cookie();
        ncm::playlist_subscribe(&c, id, subscribe).await
    }

    // ==================== 网络缓存与播放源 ====================

    pub async fn my_playlists(&self, refresh: bool) -> CoreResult<CacheHit<Vec<Playlist>>> {
        let enabled = self.settings_snapshot().cache_enabled;
        if enabled && !refresh {
            if let Some(hit) = self.inner.cache.read_json::<Vec<Playlist>>("playlists") {
                return Ok(hit);
            }
        }
        let c = self.cookie();
        let p = self.cached_profile(&c).await?.ok_or("请先登录")?;
        match ncm::user_playlists(&c, p.user_id).await {
            Ok(list) => {
                if enabled {
                    let _ = self.inner.cache.write_json("playlists", &list);
                }
                Ok(CacheHit {
                    data: list,
                    from_cache: false,
                    age_secs: 0,
                })
            }
            Err(e) => {
                if let Some(hit) = self.inner.cache.read_json::<Vec<Playlist>>("playlists") {
                    return Ok(hit);
                }
                Err(e)
            }
        }
    }

    pub async fn playlist_tracks(
        &self,
        id: i64,
        refresh: bool,
        liked: bool,
        uid: Option<i64>,
    ) -> CoreResult<CacheHit<Vec<Track>>> {
        let key = format!("playlist_{id}");
        let enabled = self.settings_snapshot().cache_enabled;
        if enabled && !refresh {
            if let Some(hit) = self.inner.cache.read_json::<Vec<Track>>(&key) {
                // 空缓存可能是之前把失败结果写进去的，不当作命中。
                if !hit.data.is_empty() {
                    return Ok(hit);
                }
            }
        }
        let c = self.cookie();
        let fetched = if liked {
            let uid = match uid.filter(|u| *u > 0) {
                Some(u) => u,
                None => match self.cached_profile(&c).await {
                    Ok(Some(p)) if p.user_id > 0 => p.user_id,
                    _ => 0,
                },
            };
            ncm::liked_tracks(&c, uid, id).await
        } else {
            ncm::playlist_tracks(&c, id).await
        };
        match fetched {
            Ok(tracks) => {
                // 「我喜欢的音乐」拿空时不覆写磁盘缓存，避免偶发空响应毁掉已有缓存。
                if enabled && (!tracks.is_empty() || (refresh && !liked)) {
                    let _ = self.inner.cache.write_json(&key, &tracks);
                }
                Ok(CacheHit {
                    data: tracks,
                    from_cache: false,
                    age_secs: 0,
                })
            }
            Err(e) => {
                if let Some(hit) = self.inner.cache.read_json::<Vec<Track>>(&key) {
                    if !hit.data.is_empty() {
                        return Ok(hit);
                    }
                }
                Err(e)
            }
        }
    }

    /// 播放地址：优先本地音频缓存，否则返回 URL 并在后台下载（播放端不在播放中途切换音源）。
    pub async fn song_play_src(&self, id: i64, refresh: bool) -> CoreResult<Option<PlaySrc>> {
        let (enabled, quality, max_mb) = {
            let s = self
                .inner
                .settings
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            (s.cache_enabled, s.quality.clone(), s.audio_cache_max_mb)
        };
        let max_bytes = max_mb.saturating_mul(1024 * 1024);

        if enabled {
            if refresh {
                // 作废该曲全部音质，避免更高音质的损坏文件被反复命中。
                self.inner.cache.invalidate_song_audio(id);
            } else if let Some(path) = self.inner.cache.audio_cached_path(id, &quality) {
                return Ok(Some(PlaySrc {
                    kind: "file".into(),
                    value: path.to_string_lossy().into(),
                    from_cache: true,
                }));
            }
        }

        let c = self.cookie();
        let url = ncm::song_url(&c, id, &quality).await?;
        let Some(url) = url else {
            return Ok(None);
        };

        if enabled {
            let cache = self.inner.cache.clone();
            let q = quality.clone();
            let u = url.clone();
            let _ = tokio::spawn(async move {
                if let Err(err) = cache.download_audio(id, &q, &u, max_bytes).await {
                    // download_audio 已用 without_url() 去除带签名 URL。
                    eprintln!("[audio-cache] 下载失败 id={id} quality={q}: {err}");
                }
            });
        }

        Ok(Some(PlaySrc {
            kind: "url".into(),
            value: url,
            from_cache: false,
        }))
    }

    /// 预取下一首音频到磁盘缓存：已命中立刻返回 true；否则后台拉直链并下载。
    pub async fn prefetch_song_audio(&self, id: i64) -> CoreResult<bool> {
        let (enabled, quality, max_mb) = {
            let s = self
                .inner
                .settings
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            (s.cache_enabled, s.quality.clone(), s.audio_cache_max_mb)
        };
        if !enabled {
            return Ok(false);
        }
        if self.inner.cache.audio_cached_path(id, &quality).is_some() {
            return Ok(true);
        }
        let max_bytes = max_mb.saturating_mul(1024 * 1024);
        let cache = self.inner.cache.clone();
        let q = quality.clone();
        let c = self.cookie();
        let _ = tokio::spawn(async move {
            if cache.audio_cached_path(id, &q).is_some() {
                return;
            }
            match ncm::song_url(&c, id, &q).await {
                Ok(Some(url)) => {
                    if let Err(err) = cache.download_audio(id, &q, &url, max_bytes).await {
                        eprintln!("[audio-cache] 预取失败 id={id} quality={q}: {err}");
                    }
                }
                Err(err) => {
                    eprintln!("[audio-cache] 预取取链失败 id={id} quality={q}: {err}")
                }
                Ok(None) => {}
            }
        });
        Ok(false)
    }

    pub fn cache_stats(&self) -> CacheStats {
        self.inner.cache.stats()
    }

    pub fn cache_clear(&self) -> CoreResult<CacheStats> {
        self.inner.cache.clear()?;
        Ok(self.inner.cache.stats())
    }

    pub async fn get_lyric(&self, id: i64) -> CoreResult<LyricPayload> {
        let enabled = self.settings_snapshot().cache_enabled;
        let key = format!("lyric_{id}");
        if enabled {
            if let Some(hit) = self.inner.cache.read_json::<LyricPayload>(&key) {
                return Ok(hit.data);
            }
        }
        let c = self.cookie();
        let payload = ncm::lyric(&c, id).await?;
        if enabled {
            let _ = self.inner.cache.write_json(&key, &payload);
        }
        Ok(payload)
    }

    // ==================== 设置、会话、日志 ====================

    pub fn get_settings(&self) -> Settings {
        self.settings_snapshot()
    }

    pub fn save_settings(&self, settings: Settings) -> CoreResult<()> {
        let _guard = self
            .inner
            .save_settings_lock
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if !QUALITY_LEVELS.contains(&settings.quality.as_str()) {
            return Err(format!("未知音质: {}", settings.quality));
        }
        let normalized = normalize_settings(settings);
        // 落盘失败直接早退：内存设置、缓存裁剪、曲库裁剪与监听目录均保持不变。
        self.inner.store.save_settings(&normalized)?;
        let max_bytes = normalized.audio_cache_max_mb.saturating_mul(1024 * 1024);
        let folders = normalized.local_folders.clone();
        let (limit_reduced, folders_changed) = {
            let mut cur = self
                .inner
                .settings
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let limit_reduced = normalized.audio_cache_max_mb < cur.audio_cache_max_mb;
            let folders_changed = normalized.local_folders != cur.local_folders;
            *cur = normalized;
            (limit_reduced, folders_changed)
        };
        if limit_reduced {
            self.inner.cache.enforce_audio_limit(max_bytes);
        }
        if folders_changed {
            self.inner.local.replace_folders(folders.clone());
            #[cfg(not(any(target_os = "android", target_os = "ios")))]
            {
                self.ensure_watcher();
                let guard = self.inner.watcher.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(watcher) = guard.as_ref() {
                    watcher.set_folders(&folders);
                }
            }
        }
        Ok(())
    }

    pub fn get_playback_session(&self) -> PlaybackSession {
        self.inner.store.load_playback()
    }

    pub fn save_playback_session(&self, session: PlaybackSession) -> CoreResult<()> {
        self.inner.store.save_playback(&session)
    }

    pub fn append_play_log(&self, text: &str) -> CoreResult<()> {
        self.inner.store.append_play_log(text)
    }

    pub fn read_play_log(&self) -> String {
        self.inner.store.read_play_log()
    }

    pub fn clear_play_log(&self) -> CoreResult<()> {
        self.inner.store.clear_play_log()
    }

    // ==================== 本地曲库 ====================

    pub fn scan_local(&self) -> SharedLocalTracks {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        self.ensure_watcher();
        self.inner.local.scan()
    }

    pub fn local_cached(&self) -> SharedLocalTracks {
        self.inner.local.cached()
    }

    pub fn local_enrich(tracks: Vec<Track>) -> Vec<LocalTrack> {
        local::enrich(tracks)
    }

    // ==================== 本地歌单 ====================

    pub fn local_playlists_list(&self) -> SharedLocalPlaylists {
        self.local_playlists_store().list()
    }

    pub fn local_playlist_create(&self, name: String) -> CoreResult<LocalPlaylist> {
        self.local_playlists_store().create(name)
    }

    pub fn local_playlist_rename(&self, id: String, name: String) -> CoreResult<LocalPlaylist> {
        self.local_playlists_store().rename(&id, name)
    }

    pub fn local_playlist_delete(&self, id: String) -> CoreResult<()> {
        self.local_playlists_store().delete(&id)
    }

    pub fn local_playlist_add_track(&self, id: String, track: Track) -> CoreResult<LocalPlaylist> {
        self.local_playlists_store().add_track(&id, track)
    }

    pub fn local_playlist_remove_track(
        &self,
        id: String,
        track_id: String,
        index: Option<usize>,
    ) -> CoreResult<LocalPlaylist> {
        self.local_playlists_store()
            .remove_track(&id, &track_id, index)
    }

    pub fn local_playlist_move_track(
        &self,
        id: String,
        from: usize,
        to: usize,
    ) -> CoreResult<LocalPlaylist> {
        self.local_playlists_store().move_track(&id, from, to)
    }

    // ==================== 本地歌词文件 ====================

    /// 桌面本地音频旁同名歌词文件；`content://` 由宿主读取后走本地解析函数，不进入核心。
    pub fn get_local_lyric_file(&self, path: String) -> CoreResult<LyricPayload> {
        let enabled = self.settings_snapshot().cache_enabled;
        // 缓存键含歌词源 mtime：改 .lrc 后不再用旧译文。
        let mtime = local::lyric_source_mtime(&path);
        let key = format!("lyric_local3_{:x}_{mtime}", local::fnv(&path));
        if enabled {
            if let Some(hit) = self.inner.cache.read_json::<LyricPayload>(&key) {
                return Ok(hit.data);
            }
        }
        let loaded = local::load_local_lyric(&path)?;
        if enabled && !loaded.payload.raw.is_empty() {
            let _ = self.inner.cache.write_json(&key, &loaded.payload);
        }
        Ok(loaded.payload)
    }

    // ==================== 桌面监听与更新广播 ====================

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn subscribe_library_updates(&self) -> tokio::sync::broadcast::Receiver<ApplyResult> {
        self.ensure_watcher();
        self.inner.updates.subscribe()
    }

    /// 应用一批监听路径并将有意义的变化广播给订阅者（供单元测试直接调用）。
    #[cfg(test)]
    pub(crate) fn apply_watched_paths(&self, paths: &[PathBuf]) -> ApplyResult {
        let result = self.inner.local.apply_watched_paths(paths);
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        send_library_update(&self.inner.updates, result.clone());
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

    struct TestDir {
        path: PathBuf,
    }

    impl TestDir {
        fn new(tag: &str) -> Self {
            let stamp = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "slim-core-slim-unit-{tag}-{}-{stamp}-{seq}",
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).expect("创建单元测试临时目录失败");
            Self { path }
        }
    }

    impl Drop for TestDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.path);
        }
    }

    #[test]
    fn slim_core_is_send_sync_clone() {
        fn assert_send_sync_clone<T: Send + Sync + Clone>() {}
        assert_send_sync_clone::<SlimCore>();
    }

    #[tokio::test]
    async fn cold_start_preloads_disk_cached_profile_and_logout_clears_it() {
        let tmp = TestDir::new("profile-disk-cache");
        let paths = AppPaths::desktop(tmp.path.join("data"));
        paths.ensure_base_dirs().expect("创建目录失败");

        let store = Store::new(paths.data_dir().to_path_buf());
        let cookie = "MUSIC_U=test_cached_token_123;";
        store.save_cookie(Some(cookie)).expect("写入 cookie 失败");

        let key = cookie_hash_hex(Some(cookie));
        let expected = Profile {
            user_id: 424242,
            nickname: "冷启动秒开用户".into(),
            avatar: Some("https://p3.music.126.net/avatar.jpg".into()),
        };
        let cache = NetCache::new(paths.cache_base_dir().to_path_buf());
        cache
            .write_json(&format!("profile_{key}"), &expected)
            .expect("写入 profile 缓存失败");
        cache
            .write_json(&format!("liked_{key}"), &vec![101i64, 202i64])
            .expect("写入 liked 缓存失败");

        // 冷启动打开核心：应直接从磁盘预热 Profile 与 liked_ids，零网络等待！
        let core = SlimCore::open_with_options(
            paths.clone(),
            CoreOptions {
                watch_local_folders: false,
            },
        )
        .expect("打开核心失败");

        // 标记已校验避免单测后台发真实网络请求
        core.inner.profile_revalidated.store(true, Ordering::SeqCst);
        core.inner.liked_revalidated.store(true, Ordering::SeqCst);

        let loaded = core.profile().await.expect("读取 profile 失败");
        assert_eq!(loaded, Some(expected));
        let liked = core.liked_ids().await.expect("读取 liked_ids 失败");
        assert_eq!(liked, vec![101, 202]);

        // 退出登录后：cookie、内存与磁盘缓存均应清空
        core.logout().await.expect("登出失败");
        assert_eq!(core.profile().await.expect("登出后读取 profile 失败"), None);
        assert!(cache.read_json::<Profile>(&format!("profile_{key}")).is_none());
        assert!(cache.read_json::<Vec<i64>>(&format!("liked_{key}")).is_none());
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn stale_watch_event_after_folder_removed_does_not_restore_or_broadcast() {
        let tmp = TestDir::new("stale-event");
        let paths = AppPaths::desktop(tmp.path.join("data"));
        let core = SlimCore::open_with_options(
            paths,
            CoreOptions {
                watch_local_folders: false,
            },
        )
        .expect("打开核心失败");

        let music = tmp.path.join("music");
        let other = tmp.path.join("other");
        fs::create_dir_all(&music).expect("创建音乐目录失败");
        fs::create_dir_all(&other).expect("创建保留目录失败");
        let song = music.join("周杰伦 - 晴天.mp3");
        fs::write(&song, b"not real audio").expect("写入测试音频失败");

        let mut settings = core.get_settings();
        settings.local_folders = vec![music.to_string_lossy().into_owned()];
        core.save_settings(settings).expect("保存音乐目录失败");
        assert_eq!(core.scan_local().len(), 1, "初始曲库应包含一首曲目");

        let mut updates = core.subscribe_library_updates();
        let mut settings = core.get_settings();
        settings.local_folders = vec![other.to_string_lossy().into_owned()];
        core.save_settings(settings).expect("移除音乐目录失败");
        assert!(core.local_cached().is_empty(), "移除目录后曲目应立即裁剪");
        assert!(
            matches!(
                updates.try_recv(),
                Err(tokio::sync::broadcast::error::TryRecvError::Empty)
            ),
            "保存设置本身不应触发曲库更新广播"
        );

        // 模拟已移除旧目录内文件的迟到事件：既不应写回已裁剪曲目，也不应广播无意义变化。
        let result = core.apply_watched_paths(std::slice::from_ref(&song));
        assert_eq!(result, ApplyResult::default());
        assert!(core.local_cached().is_empty(), "迟到事件不得恢复已裁剪曲目");
        assert!(
            matches!(
                updates.try_recv(),
                Err(tokio::sync::broadcast::error::TryRecvError::Empty)
            ),
            "无变化的监听结果不得广播"
        );

        // 保留目录内的真实新增仍应正常生效并广播，确认通道未被污染。
        let other_song = other.join("夜曲.mp3");
        fs::write(&other_song, b"not real audio").expect("写入新目录测试音频失败");
        let result = core.apply_watched_paths(std::slice::from_ref(&other_song));
        assert!(result.library_changed, "保留目录内新增应标记曲库变化");
        assert!(result.lyrics_changed.is_empty());
        let received = updates
            .try_recv()
            .expect("有意义的变化应通过 updates 广播");
        assert!(received.library_changed);
        assert_eq!(core.local_cached().len(), 1);
        assert_eq!(core.local_cached()[0].track.title, "夜曲");
    }

    #[tokio::test]
    async fn open_with_options_defers_heavy_io_and_isolates_caches() {
        let tmp = TestDir::new("lazy-open");
        let paths = AppPaths::desktop(tmp.path.join("data"));
        std::fs::create_dir_all(paths.data_dir()).unwrap();
        std::fs::write(
            paths.local_playlists_file(),
            r#"{"playlists":[{"id":"lazy-1","name":"懒加载歌单","updatedAt":1,"tracks":[]}]}"#,
        )
        .unwrap();
        let audio_dir = paths.net_cache_dir().join("audio");
        std::fs::create_dir_all(&audio_dir).unwrap();
        let part = audio_dir.join("42_hires.flac.1.2.part");
        std::fs::write(&part, b"fLaC....trailing").unwrap();

        let core = SlimCore::open_with_options(
            paths,
            CoreOptions {
                watch_local_folders: true,
            },
        )
        .expect("延迟初始化打开核心失败");

        // 1) 启动不读本地歌单 / 不扫音频目录 / 不启动监听
        assert!(core.inner.local_pls.get().is_none(), "本地歌单应在首次访问时再加载");
        assert!(part.exists(), "音频目录延迟初始化，不应在 open 时扫目录清理 .part");
        assert!(
            core.inner.watcher.lock().unwrap().is_none(),
            "目录监听应延后到首次扫描或订阅时启动"
        );

        // 按需访问后结果正确
        let pls = core.local_playlists_list();
        assert_eq!(pls.len(), 1);
        assert_eq!(pls[0].name, "懒加载歌单");
        assert!(core.inner.local_pls.get().is_some());
        let mut updates = core.subscribe_library_updates();
        assert!(core.inner.watcher.lock().unwrap().is_some());
        assert!(matches!(
            updates.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ));
        assert!(core.inner.cache.audio_cached_path(42, "hires").is_none());
        assert!(!part.exists(), "首次音频缓存操作应完成延迟初始化并清理 .part");

        // 2) cookie 哈希不可逆、不含原文；每日推荐缓存按账号隔离且新鲜时离线直接命中
        let secret = "MUSIC_U=secret_cookie_value_123";
        let hash_a = cookie_hash_hex(Some(secret));
        let hash_b = cookie_hash_hex(Some("MUSIC_U=another_user_456"));
        let hash_anon = cookie_hash_hex(None);
        assert_ne!(hash_a, hash_b);
        assert_ne!(hash_a, hash_anon);
        assert!(!hash_a.contains("MUSIC_U") && !hash_a.contains("secret"));

        core.set_cookie(Some(secret.to_string()));
        let daily_key = format!("daily_{hash_a}");
        let cached_tracks = vec![Track {
            id: "ncm:1".into(),
            title: "缓存今日推荐".into(),
            ..Default::default()
        }];
        core.inner.cache.write_json(&daily_key, &cached_tracks).unwrap();
        let got = core.daily_recommend().await.expect("新鲜缓存应离线命中");
        assert_eq!(got.len(), 1);
        assert_eq!(got[0].title, "缓存今日推荐");
        assert!(!daily_key.contains("secret"));

        // 3) 会话内 profile 缓存与 cookie 变更失效
        let profile = Profile {
            user_id: 99,
            nickname: "测试用户".into(),
            avatar: None,
        };
        *core.inner.profile_cache.lock().unwrap() = Some((hash_a.clone(), profile.clone()));
        let hit = core
            .cached_profile(&Some(secret.to_string()))
            .await
            .expect("命中缓存 profile 不应访问网络")
            .expect("应返回缓存 profile");
        assert_eq!(hit.user_id, 99);
        assert_eq!(hit.nickname, "测试用户");
        core.set_cookie(None);
        assert!(core.inner.profile_cache.lock().unwrap().is_none());
    }
}
