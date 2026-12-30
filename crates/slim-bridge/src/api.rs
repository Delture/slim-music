//! Flutter ↔ Rust 薄桥接 API：DTO 映射、边界校验与平台路径适配。
//!
//! 本层不向 `slim-core` 侵入任何 FRB 属性；边界写入拒绝负值/越界数值，
//! 读取存量 JSON 时对 `u64` 做饱和转换到 `i64`，保证 Dart 侧不出现 `BigInt`。

use crate::frb_generated::StreamSink;
use flutter_rust_bridge::frb;
use slim_core::cache::PlaySrc;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use slim_core::local::ApplyResult;
use slim_core::model::{LyricPayload, Profile, Source, Track};
use slim_core::paths::AppPaths;
use slim_core::settings::{PlaybackSession, Settings};
use slim_core::slim::{CoreOptions, SlimCore};
use std::path::PathBuf;

// ==================== DTO ====================

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppPathsDto {
    pub data_dir: String,
    pub cache_base_dir: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackDto {
    pub id: String,
    pub source: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album: String,
    pub duration_ms: i64,
    pub cover: Option<String>,
    pub path: Option<String>,
    pub ncm_id: Option<i64>,
    pub album_artist: Option<String>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<u32>,
    pub genre: Option<String>,
    pub added_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SettingsDto {
    pub quality: String,
    pub local_folders: Vec<String>,
    pub volume: f64,
    pub shuffle: bool,
    pub repeat: String,
    pub cache_enabled: bool,
    pub audio_cache_max_mb: i64,
    pub accent: String,
    pub theme_appearance: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PlaybackSessionDto {
    pub queue: Vec<TrackDto>,
    pub order: Vec<i64>,
    pub pos: i64,
    pub current_time: f64,
    pub was_playing: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProfileDto {
    pub user_id: i64,
    pub nickname: String,
    pub avatar: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LyricLineDto {
    pub time_ms: i64,
    pub text: String,
    pub translation: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LyricPayloadDto {
    pub lines: Vec<LyricLineDto>,
    pub raw: String,
    pub translated: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaySourceDto {
    pub kind: String,
    pub value: String,
    pub from_cache: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LibraryUpdateDto {
    pub library_changed: bool,
    pub lyrics_changed: Vec<String>,
}

// ==================== 数值转换与 DTO 映射 ====================

fn saturating_u64_to_i64(v: u64) -> i64 {
    v.min(i64::MAX as u64) as i64
}

fn saturating_usize_to_i64(v: usize) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

fn normalize_current_time(v: f64) -> f64 {
    if v.is_finite() && v > 0.0 {
        v
    } else {
        0.0
    }
}

impl From<&Track> for TrackDto {
    fn from(t: &Track) -> Self {
        Self {
            id: t.id.clone(),
            source: match t.source {
                Source::Local => "local".to_string(),
                Source::Netease => "netease".to_string(),
            },
            title: t.title.clone(),
            artists: t.artists.clone(),
            album: t.album.clone(),
            duration_ms: saturating_u64_to_i64(t.duration_ms),
            cover: t.cover.clone(),
            path: t.path.clone(),
            ncm_id: t.ncm_id,
            album_artist: t.album_artist.clone(),
            track_no: t.track_no,
            disc_no: t.disc_no,
            year: t.year,
            genre: t.genre.clone(),
            added_ms: t.added_ms.map(saturating_u64_to_i64),
        }
    }
}

impl TryFrom<TrackDto> for Track {
    type Error = String;

    fn try_from(dto: TrackDto) -> Result<Self, Self::Error> {
        if dto.duration_ms < 0 {
            return Err(format!(
                "曲目 {} 的 duration_ms 不能为负数: {}",
                dto.id, dto.duration_ms
            ));
        }
        let source = match dto.source.as_str() {
            "local" => Source::Local,
            "netease" => Source::Netease,
            other => return Err(format!("曲目 {} 的来源无效: {other}", dto.id)),
        };
        let added_ms = match dto.added_ms {
            Some(v) if v < 0 => {
                return Err(format!(
                    "曲目 {} 的 added_ms 不能为负数: {v}",
                    dto.id
                ));
            }
            Some(v) => Some(v as u64),
            None => None,
        };
        Ok(Track {
            id: dto.id,
            source,
            title: dto.title,
            artists: dto.artists,
            album: dto.album,
            duration_ms: dto.duration_ms as u64,
            cover: dto.cover,
            path: dto.path,
            ncm_id: dto.ncm_id,
            album_artist: dto.album_artist,
            track_no: dto.track_no,
            disc_no: dto.disc_no,
            year: dto.year,
            genre: dto.genre,
            added_ms,
        })
    }
}

impl From<&Settings> for SettingsDto {
    fn from(s: &Settings) -> Self {
        Self {
            quality: s.quality.clone(),
            local_folders: s.local_folders.clone(),
            volume: if s.volume.is_finite() { s.volume } else { 0.8 },
            shuffle: s.shuffle,
            repeat: s.repeat.clone(),
            cache_enabled: s.cache_enabled,
            audio_cache_max_mb: saturating_u64_to_i64(s.audio_cache_max_mb),
            accent: s.accent.clone(),
            theme_appearance: s.theme_appearance.clone(),
        }
    }
}

impl TryFrom<SettingsDto> for Settings {
    type Error = String;

    fn try_from(dto: SettingsDto) -> Result<Self, Self::Error> {
        if dto.audio_cache_max_mb < 0 {
            return Err(format!(
                "audio_cache_max_mb 不能为负数: {}",
                dto.audio_cache_max_mb
            ));
        }
        if !dto.volume.is_finite() {
            return Err(format!("音量必须为有限数值: {}", dto.volume));
        }
        if !(0.0..=1.0).contains(&dto.volume) {
            return Err(format!("音量必须在 0.0 到 1.0 之间: {}", dto.volume));
        }
        Ok(Settings {
            quality: dto.quality,
            local_folders: dto.local_folders,
            volume: dto.volume,
            shuffle: dto.shuffle,
            repeat: dto.repeat,
            cache_enabled: dto.cache_enabled,
            audio_cache_max_mb: dto.audio_cache_max_mb as u64,
            accent: dto.accent,
            theme_appearance: dto.theme_appearance,
        })
    }
}

impl From<&PlaybackSession> for PlaybackSessionDto {
    fn from(s: &PlaybackSession) -> Self {
        Self {
            queue: s.queue.iter().map(TrackDto::from).collect(),
            order: s
                .order
                .iter()
                .map(|&idx| saturating_usize_to_i64(idx))
                .collect(),
            pos: i64::from(s.pos),
            current_time: normalize_current_time(s.current_time),
            was_playing: s.was_playing,
        }
    }
}

impl TryFrom<PlaybackSessionDto> for PlaybackSession {
    type Error = String;

    fn try_from(dto: PlaybackSessionDto) -> Result<Self, Self::Error> {
        let queue = dto
            .queue
            .into_iter()
            .map(Track::try_from)
            .collect::<Result<Vec<_>, _>>()?;
        let order = dto
            .order
            .into_iter()
            .enumerate()
            .map(|(i, v)| {
                if v < 0 {
                    return Err(format!("播放顺序 order[{i}] 不能为负数: {v}"));
                }
                usize::try_from(v)
                    .map_err(|_| format!("播放顺序 order[{i}] 超出目标平台范围: {v}"))
            })
            .collect::<Result<Vec<_>, _>>()?;
        if dto.pos < -1 {
            return Err(format!("播放位置 pos 不能小于 -1: {}", dto.pos));
        }
        if dto.pos > i64::from(i32::MAX) {
            return Err(format!("播放位置 pos 超出 i32 范围: {}", dto.pos));
        }
        Ok(PlaybackSession {
            queue,
            order,
            pos: dto.pos as i32,
            current_time: normalize_current_time(dto.current_time),
            was_playing: dto.was_playing,
        })
    }
}

impl From<&Profile> for ProfileDto {
    fn from(p: &Profile) -> Self {
        Self {
            user_id: p.user_id,
            nickname: p.nickname.clone(),
            avatar: p.avatar.clone(),
        }
    }
}

impl From<&LyricPayload> for LyricPayloadDto {
    fn from(p: &LyricPayload) -> Self {
        Self {
            lines: p
                .lines
                .iter()
                .map(|line| LyricLineDto {
                    time_ms: saturating_u64_to_i64(line.time_ms),
                    text: line.text.clone(),
                    translation: line.translation.clone(),
                })
                .collect(),
            raw: p.raw.clone(),
            translated: p.translated.clone(),
        }
    }
}

impl From<PlaySrc> for PlaySourceDto {
    fn from(src: PlaySrc) -> Self {
        Self {
            kind: src.kind,
            value: src.value,
            from_cache: src.from_cache,
        }
    }
}

// ==================== 生命周期 ====================

/// 桌面端默认应用数据/缓存目录（对齐 Tauri 2 的 `dev.slimmusic.app` 路径）。
pub fn default_desktop_paths() -> Result<AppPathsDto, String> {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let paths = AppPaths::desktop_default()?;
        Ok(AppPathsDto {
            data_dir: paths.data_dir().to_string_lossy().into_owned(),
            cache_base_dir: paths.cache_base_dir().to_string_lossy().into_owned(),
        })
    }
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        Err("移动端不支持桌面默认路径，请通过平台通道获取应用目录".to_string())
    }
}

/// 打开核心并返回不透明句柄；`CoreHandle` 负责持有 `SlimCore` 生命周期。
pub fn open_core(
    data_dir: String,
    cache_base_dir: String,
    watch_local_folders: bool,
) -> Result<CoreHandle, String> {
    if data_dir.trim().is_empty() {
        return Err("data_dir 不能为空".to_string());
    }
    if cache_base_dir.trim().is_empty() {
        return Err("cache_base_dir 不能为空".to_string());
    }
    let paths = AppPaths::mobile(PathBuf::from(data_dir), PathBuf::from(cache_base_dir));
    let core = SlimCore::open_with_options(
        paths,
        CoreOptions {
            watch_local_folders,
        },
    )?;
    Ok(CoreHandle { core })
}

#[frb(opaque)]
pub struct CoreHandle {
    core: SlimCore,
}

impl CoreHandle {
    // ==================== 设置、播放会话 ====================

    pub fn get_settings(&self) -> SettingsDto {
        SettingsDto::from(&self.core.get_settings())
    }

    pub fn save_settings(&self, settings: SettingsDto) -> Result<(), String> {
        let settings = Settings::try_from(settings)?;
        self.core.save_settings(settings)
    }

    pub fn get_playback_session(&self) -> PlaybackSessionDto {
        PlaybackSessionDto::from(&self.core.get_playback_session())
    }

    pub fn save_playback_session(&self, session: PlaybackSessionDto) -> Result<(), String> {
        let session = PlaybackSession::try_from(session)?;
        self.core.save_playback_session(session)
    }

    // ==================== 播放源 ====================

    pub async fn song_play_src(
        &self,
        ncm_id: i64,
        refresh: bool,
    ) -> Result<Option<PlaySourceDto>, String> {
        let core = self.core.clone();
        let src = core.song_play_src(ncm_id, refresh).await?;
        Ok(src.map(PlaySourceDto::from))
    }

    pub async fn prefetch_song_audio(&self, ncm_id: i64) -> Result<bool, String> {
        let core = self.core.clone();
        core.prefetch_song_audio(ncm_id).await
    }

    // ==================== 会话 / 账号 ====================

    pub async fn profile(&self) -> Result<Option<ProfileDto>, String> {
        let core = self.core.clone();
        let profile = core.profile().await?;
        Ok(profile.as_ref().map(ProfileDto::from))
    }

    pub async fn liked_ids(&self) -> Result<Vec<i64>, String> {
        let core = self.core.clone();
        core.liked_ids().await
    }

    pub async fn like_track(&self, ncm_id: i64, like: bool) -> Result<(), String> {
        let core = self.core.clone();
        core.like_track(ncm_id, like).await
    }

    pub async fn logout(&self) -> Result<(), String> {
        let core = self.core.clone();
        core.logout().await
    }

    // ==================== 歌词 ====================

    pub async fn get_lyric(&self, ncm_id: i64) -> Result<LyricPayloadDto, String> {
        let core = self.core.clone();
        let payload = core.get_lyric(ncm_id).await?;
        Ok(LyricPayloadDto::from(&payload))
    }

    pub fn get_local_lyric_file(&self, path: String) -> Result<LyricPayloadDto, String> {
        let payload = self.core.get_local_lyric_file(path)?;
        Ok(LyricPayloadDto::from(&payload))
    }

    // ==================== 曲库更新广播 ====================

    pub fn subscribe_library_updates(
        &self,
        sink: StreamSink<LibraryUpdateDto>,
    ) -> Result<(), String> {
        #[cfg(any(target_os = "android", target_os = "ios"))]
        {
            // 移动端不使用桌面文件夹监听：直接释放 sink 关闭 Dart 流，避免永久挂起等待。
            drop(sink);
            Ok(())
        }
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        {
            let mut rx = self.core.subscribe_library_updates();
            std::thread::Builder::new()
                .name("slim-bridge-library-updates".to_string())
                .spawn(move || {
                    pump_library_updates(&mut rx, |dto| sink.add(dto).is_ok());
                })
                .map_err(|e| format!("启动曲库更新监听线程失败: {e}"))?;
            Ok(())
        }
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub(crate) fn pump_library_updates(
    rx: &mut tokio::sync::broadcast::Receiver<ApplyResult>,
    mut send: impl FnMut(LibraryUpdateDto) -> bool,
) {
    loop {
        match rx.blocking_recv() {
            Ok(result) => {
                let dto = LibraryUpdateDto {
                    library_changed: result.library_changed,
                    lyrics_changed: result.lyrics_changed,
                };
                if !send(dto) {
                    return;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                // 事件积压被丢弃时合并推送一次曲库变更，由监听方刷新全量列表。
                if !send(LibraryUpdateDto {
                    library_changed: true,
                    lyrics_changed: Vec::new(),
                }) {
                    return;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Closed) => return,
        }
    }
}
