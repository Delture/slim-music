//! 设置与登录 cookie 持久化（应用数据目录下的 JSON 文件）。
use serde::{Deserialize, Serialize};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex as StdMutex,
    },
};

static ATOMIC_SEQ: AtomicU64 = AtomicU64::new(0);

/// 原子写文件：先写同目录临时文件再 rename，避免崩溃/并发读到半截 JSON。
pub(crate) fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    let seq = ATOMIC_SEQ.fetch_add(1, Ordering::Relaxed);
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("tmp");
    let tmp = path.with_file_name(format!(".{name}.{}.{seq}.tmp", std::process::id()));
    fs::write(&tmp, bytes).map_err(|e| e.to_string())?;
    match fs::rename(&tmp, path) {
        Ok(()) => Ok(()),
        Err(_) => {
            // Windows 目标已存在时 rename 可能失败，回退先删再 rename
            let _ = fs::remove_file(path);
            fs::rename(&tmp, path).map_err(|e| {
                let _ = fs::remove_file(&tmp);
                e.to_string()
            })
        }
    }
}

pub const QUALITY_LEVELS: [&str; 5] = ["standard", "higher", "exhigh", "lossless", "hires"];

/// 音频磁盘缓存上限（MB）：默认 2 GB，最小 100 MB，最大 50 GB。
pub const AUDIO_CACHE_MAX_MB_DEFAULT: u64 = 2048;
pub const AUDIO_CACHE_MAX_MB_MIN: u64 = 100;
pub const AUDIO_CACHE_MAX_MB_MAX: u64 = 50 * 1024;

pub fn clamp_audio_cache_max_mb(mb: u64) -> u64 {
    if mb == 0 {
        return AUDIO_CACHE_MAX_MB_DEFAULT;
    }
    mb.clamp(AUDIO_CACHE_MAX_MB_MIN, AUDIO_CACHE_MAX_MB_MAX)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// 网易云音质：standard / higher / exhigh / lossless / hires
    pub quality: String,
    /// 本地音乐文件夹
    pub local_folders: Vec<String>,
    pub volume: f64,
    /// 随机播放
    #[serde(default)]
    pub shuffle: bool,
    /// off / all / one
    #[serde(default = "default_repeat")]
    pub repeat: String,
    /// 启用歌单/音频本地缓存
    pub cache_enabled: bool,
    /// 音频缓存上限（MB）
    pub audio_cache_max_mb: u64,
    /// 强调色：red（网易云红）/ terracotta（陶土橙）
    #[serde(default = "default_accent")]
    pub accent: String,
    /// 主题外观：system / light / dark
    #[serde(default = "default_theme_appearance")]
    pub theme_appearance: String,
}

fn default_repeat() -> String {
    "off".into()
}

fn default_accent() -> String {
    "red".into()
}

fn default_theme_appearance() -> String {
    "system".into()
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            quality: "exhigh".into(),
            local_folders: vec![],
            volume: 0.8,
            shuffle: false,
            repeat: "off".into(),
            cache_enabled: true,
            audio_cache_max_mb: AUDIO_CACHE_MAX_MB_DEFAULT,
            accent: "red".into(),
            theme_appearance: "system".into(),
        }
    }
}

/// 归一化设置字段：未知枚举值回退默认，音量与缓存上限夹到合法区间。
pub(crate) fn normalize_settings(mut s: Settings) -> Settings {
    if !QUALITY_LEVELS.contains(&s.quality.as_str()) {
        s.quality = "exhigh".into();
    }
    if !matches!(s.repeat.as_str(), "off" | "all" | "one") {
        s.repeat = "off".into();
    }
    if !matches!(s.accent.as_str(), "red" | "terracotta") {
        s.accent = "red".into();
    }
    if !matches!(s.theme_appearance.as_str(), "system" | "light" | "dark") {
        s.theme_appearance = "system".into();
    }
    if !s.volume.is_finite() {
        s.volume = 0.8;
    } else {
        s.volume = s.volume.clamp(0.0, 1.0);
    }
    s.audio_cache_max_mb = clamp_audio_cache_max_mb(s.audio_cache_max_mb);
    s
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct PlaybackSession {
    pub queue: Vec<crate::model::Track>,
    /// queue 下标序列（含随机顺序）
    pub order: Vec<usize>,
    /// order 中的位置
    pub pos: i32,
    pub current_time: f64,
    pub was_playing: bool,
}

fn track_playable(t: &crate::model::Track) -> bool {
    match t.source {
        crate::model::Source::Local => t
            .path
            .as_ref()
            .map(|p| p.starts_with("content://") || Path::new(p).is_file())
            .unwrap_or(false),
        crate::model::Source::Netease => t.ncm_id.is_some(),
    }
}

/// 去掉失效本地路径 / 缺 id 的网易云曲目，并重映射 order（严格双射，有限非负进度）
pub fn sanitize_session(mut s: PlaybackSession) -> PlaybackSession {
    const MAX: usize = 500;
    if s.queue.len() > MAX {
        s.queue.truncate(MAX);
    }
    let mut map = vec![None; s.queue.len()];
    let mut new_q = Vec::with_capacity(s.queue.len());
    for (i, t) in s.queue.into_iter().enumerate() {
        if track_playable(&t) {
            map[i] = Some(new_q.len());
            new_q.push(t);
        }
    }
    // 记住原 pos 指向的曲目映射后的新下标，避免前序曲目被删导致 pos 错位
    let orig_cur_new_idx = if s.pos >= 0 {
        s.order
            .get(s.pos as usize)
            .and_then(|&qi| map.get(qi).copied().flatten())
    } else {
        None
    };

    let mut seen = vec![false; new_q.len()];
    let mut new_order = Vec::with_capacity(new_q.len());
    for &qi in &s.order {
        if let Some(Some(ni)) = map.get(qi) {
            if !seen[*ni] {
                seen[*ni] = true;
                new_order.push(*ni);
            }
        }
    }
    for (i, &is_seen) in seen.iter().enumerate() {
        if !is_seen {
            new_order.push(i);
        }
    }

    let pos = if new_order.is_empty() {
        -1
    } else if let Some(target_ni) = orig_cur_new_idx {
        new_order
            .iter()
            .position(|&x| x == target_ni)
            .map(|i| i as i32)
            .unwrap_or(0)
    } else if s.pos >= 0 && (s.pos as usize) < new_order.len() {
        s.pos
    } else {
        0
    };
    let current_time = if s.current_time.is_finite() && s.current_time > 0.0 {
        s.current_time
    } else {
        0.0
    };
    PlaybackSession {
        queue: new_q,
        order: new_order,
        pos,
        current_time,
        was_playing: s.was_playing,
    }
}

pub struct Store {
    pub dir: PathBuf,
    log_lock: StdMutex<()>,
}

impl Store {
    pub fn new(dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&dir);
        Self {
            dir,
            log_lock: StdMutex::new(()),
        }
    }
    fn file(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }
    pub fn load_settings(&self) -> Settings {
        let s: Settings = fs::read_to_string(self.file("settings.json"))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        normalize_settings(s)
    }
    pub fn save_settings(&self, s: &Settings) -> Result<(), String> {
        if !QUALITY_LEVELS.contains(&s.quality.as_str()) {
            return Err(format!("未知音质: {}", s.quality));
        }
        let normalized = normalize_settings(s.clone());
        let json = serde_json::to_string_pretty(&normalized).map_err(|e| e.to_string())?;
        atomic_write(&self.file("settings.json"), json.as_bytes())
    }
    pub fn load_cookie(&self) -> Option<String> {
        fs::read_to_string(self.file("cookie.txt"))
            .ok()
            .filter(|s| !s.trim().is_empty())
    }
    pub fn save_cookie(&self, cookie: Option<&str>) -> Result<(), String> {
        let p = self.file("cookie.txt");
        match cookie {
            Some(c) => atomic_write(&p, c.as_bytes()),
            None => {
                let _ = fs::remove_file(p);
                Ok(())
            }
        }
    }
    pub fn load_playback(&self) -> PlaybackSession {
        fs::read_to_string(self.file("playback.json"))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .map(sanitize_session)
            .unwrap_or_default()
    }
    pub fn save_playback(&self, s: &PlaybackSession) -> Result<(), String> {
        let clean = sanitize_session(s.clone());
        let json = serde_json::to_string_pretty(&clean).map_err(|e| e.to_string())?;
        atomic_write(&self.file("playback.json"), json.as_bytes())
    }

    /// 追加播放诊断日志；超过约 256KB 时截断保留后半段。
    pub fn append_play_log(&self, text: &str) -> Result<(), String> {
        if text.is_empty() {
            return Ok(());
        }
        let _guard = self.log_lock.lock().unwrap_or_else(|e| e.into_inner());
        let path = self.file("play-log.txt");
        {
            use std::io::Write;
            let mut f = fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(&path)
                .map_err(|e| e.to_string())?;
            f.write_all(text.as_bytes()).map_err(|e| e.to_string())?;
        }
        const MAX: u64 = 256 * 1024;
        let meta = fs::metadata(&path).map_err(|e| e.to_string())?;
        if meta.len() > MAX {
            let raw = fs::read(&path).map_err(|e| e.to_string())?;
            let keep = &raw[raw.len() / 2..];
            // 尽量从下一行开始，避免截断半行
            let start = keep
                .iter()
                .position(|&b| b == b'\n')
                .map(|i| i + 1)
                .unwrap_or(0);
            atomic_write(&path, &keep[start..])?;
        }
        Ok(())
    }

    pub fn read_play_log(&self) -> String {
        let _guard = self.log_lock.lock().unwrap_or_else(|e| e.into_inner());
        fs::read_to_string(self.file("play-log.txt")).unwrap_or_default()
    }

    pub fn clear_play_log(&self) -> Result<(), String> {
        let _guard = self.log_lock.lock().unwrap_or_else(|e| e.into_inner());
        let p = self.file("play-log.txt");
        if p.exists() {
            fs::remove_file(p).map_err(|e| e.to_string())?;
        }
        Ok(())
    }
}
