//! 各平台应用数据与缓存目录派生（对齐 Tauri 2 存量路径与 `dev.slimmusic.app` 应用标识）。
use std::{
    fs,
    path::{Path, PathBuf},
};

pub const APP_IDENTIFIER: &str = "dev.slimmusic.app";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppPaths {
    data_dir: PathBuf,
    cache_base_dir: PathBuf,
}

impl AppPaths {
    pub fn desktop(data_dir: PathBuf) -> Self {
        let cache_base_dir = data_dir.clone();
        Self {
            data_dir,
            cache_base_dir,
        }
    }

    pub fn mobile(data_dir: PathBuf, cache_base_dir: PathBuf) -> Self {
        Self {
            data_dir,
            cache_base_dir,
        }
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    pub fn desktop_default() -> Result<Self, String> {
        let data_dir = dirs::data_dir()
            .ok_or_else(|| "无法确定应用数据目录".to_string())?
            .join(APP_IDENTIFIER);
        Ok(Self::desktop(data_dir))
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn cache_base_dir(&self) -> &Path {
        &self.cache_base_dir
    }

    pub fn settings_file(&self) -> PathBuf {
        self.data_dir.join("settings.json")
    }

    pub fn cookie_file(&self) -> PathBuf {
        self.data_dir.join("cookie.txt")
    }

    pub fn playback_file(&self) -> PathBuf {
        self.data_dir.join("playback.json")
    }

    pub fn local_playlists_file(&self) -> PathBuf {
        self.data_dir.join("local_playlists.json")
    }

    pub fn local_index_file(&self) -> PathBuf {
        self.data_dir.join("local_index.json")
    }

    pub fn play_log_file(&self) -> PathBuf {
        self.data_dir.join("play-log.txt")
    }

    /// 最终网络缓存根：cache_base_dir/cache（注意：NetCache::new 接收 cache_base_dir，切勿传入此路径）
    pub fn net_cache_dir(&self) -> PathBuf {
        self.cache_base_dir.join("cache")
    }

    /// 本地封面目录：cache_base_dir/local_covers
    pub fn cover_cache_dir(&self) -> PathBuf {
        self.cache_base_dir.join("local_covers")
    }

    pub fn ensure_base_dirs(&self) -> Result<(), String> {
        let dirs = [
            self.data_dir.clone(),
            self.cache_base_dir.clone(),
            self.net_cache_dir(),
            self.cover_cache_dir(),
        ];
        for dir in dirs {
            fs::create_dir_all(&dir)
                .map_err(|e| format!("创建目录失败 {}: {e}", dir.display()))?;
        }
        Ok(())
    }
}

pub fn macos_paths(home: &Path) -> AppPaths {
    AppPaths::desktop(
        home.join("Library")
            .join("Application Support")
            .join(APP_IDENTIFIER),
    )
}

pub fn windows_paths(roaming_app_data: &Path) -> AppPaths {
    AppPaths::desktop(roaming_app_data.join(APP_IDENTIFIER))
}

pub fn linux_paths(home: &Path, xdg_data_home: Option<&Path>) -> AppPaths {
    let base = xdg_data_home
        .filter(|p| p.is_absolute())
        .map(Path::to_path_buf)
        .unwrap_or_else(|| home.join(".local").join("share"));
    AppPaths::desktop(base.join(APP_IDENTIFIER))
}

pub fn android_paths(activity_data_dir: PathBuf, activity_cache_dir: PathBuf) -> AppPaths {
    AppPaths::mobile(activity_data_dir, activity_cache_dir)
}
