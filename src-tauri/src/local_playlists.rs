//! 本地播放列表（Walkman 式）：与网易云歌单、当前播放队列都无关，写时复制 Arc 内存态 + 原子 JSON 持久化。
use crate::{model::Track, settings::atomic_write};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    ops::Deref,
    path::PathBuf,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{SystemTime, UNIX_EPOCH},
};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalPlaylist {
    pub id: String,
    pub name: String,
    pub tracks: Vec<Track>,
    pub updated_at: u64,
}

/// 零深拷贝共享播放列表切片，读路径 O(1) 克隆 Arc。
#[derive(Clone, Default)]
pub struct SharedLocalPlaylists(pub Arc<Vec<LocalPlaylist>>);

impl Deref for SharedLocalPlaylists {
    type Target = [LocalPlaylist];
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl Serialize for SharedLocalPlaylists {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.0.as_slice().serialize(serializer)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct FileData {
    playlists: Vec<LocalPlaylist>,
}

static ID_SEQ: AtomicU64 = AtomicU64::new(0);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

fn new_id() -> String {
    let seq = ID_SEQ.fetch_add(1, Ordering::Relaxed);
    format!("lp-{}-{:04}", now_ms(), seq % 10_000)
}

pub struct LocalPlaylistStore {
    path: PathBuf,
    data: Mutex<Arc<Vec<LocalPlaylist>>>,
}

impl LocalPlaylistStore {
    pub fn new(dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&dir);
        let path = dir.join("local_playlists.json");
        let initial: FileData = fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default();
        Self {
            path,
            data: Mutex::new(Arc::new(initial.playlists)),
        }
    }

    fn save(&self, playlists: &[LocalPlaylist]) -> Result<(), String> {
        #[derive(Serialize)]
        struct FileDataRef<'a> {
            playlists: &'a [LocalPlaylist],
        }
        let json =
            serde_json::to_string_pretty(&FileDataRef { playlists }).map_err(|e| e.to_string())?;
        atomic_write(&self.path, json.as_bytes())
    }

    fn mutate_playlist<F>(&self, id: &str, f: F) -> Result<LocalPlaylist, String>
    where
        F: FnOnce(&mut LocalPlaylist) -> Result<(), String>,
    {
        let mut guard = self.data.lock().unwrap_or_else(|e| e.into_inner());
        let list = Arc::make_mut(&mut *guard);
        let pl = list
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or_else(|| "播放列表不存在".to_string())?;
        f(pl)?;
        pl.updated_at = now_ms();
        let out = pl.clone();
        self.save(list)?;
        Ok(out)
    }

    pub fn list(&self) -> SharedLocalPlaylists {
        SharedLocalPlaylists(self.data.lock().unwrap_or_else(|e| e.into_inner()).clone())
    }

    pub fn create(&self, name: String) -> Result<LocalPlaylist, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("名称不能为空".into());
        }
        let mut guard = self.data.lock().unwrap_or_else(|e| e.into_inner());
        let list = Arc::make_mut(&mut *guard);
        let pl = LocalPlaylist {
            id: new_id(),
            name: name.to_string(),
            tracks: vec![],
            updated_at: now_ms(),
        };
        list.push(pl.clone());
        self.save(list)?;
        Ok(pl)
    }

    pub fn rename(&self, id: &str, name: String) -> Result<LocalPlaylist, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("名称不能为空".into());
        }
        let owned = name.to_string();
        self.mutate_playlist(id, |pl| {
            pl.name = owned;
            Ok(())
        })
    }

    pub fn delete(&self, id: &str) -> Result<(), String> {
        let mut guard = self.data.lock().unwrap_or_else(|e| e.into_inner());
        let list = Arc::make_mut(&mut *guard);
        let before = list.len();
        list.retain(|p| p.id != id);
        if list.len() == before {
            return Err("播放列表不存在".into());
        }
        self.save(list)
    }

    /// 追加一首（同 id 可重复添加，Walkman 式允许重复）
    pub fn add_track(&self, id: &str, track: Track) -> Result<LocalPlaylist, String> {
        self.mutate_playlist(id, |pl| {
            pl.tracks.push(track);
            Ok(())
        })
    }

    /// 按出现位置删除一首（仅当该位置确为 track_id 时才按 index 删；否则按 track_id 查找，避免筛选下标错删）
    pub fn remove_track(
        &self,
        id: &str,
        track_id: &str,
        index: Option<usize>,
    ) -> Result<LocalPlaylist, String> {
        self.mutate_playlist(id, |pl| {
            if let Some(i) = index {
                if pl.tracks.get(i).is_some_and(|t| t.id == track_id) {
                    pl.tracks.remove(i);
                    return Ok(());
                }
            }
            if let Some(i) = pl.tracks.iter().position(|t| t.id == track_id) {
                pl.tracks.remove(i);
                Ok(())
            } else {
                Err("列表中没有这首歌".into())
            }
        })
    }

    pub fn move_track(&self, id: &str, from: usize, to: usize) -> Result<LocalPlaylist, String> {
        self.mutate_playlist(id, |pl| {
            let len = pl.tracks.len();
            if from >= len || to >= len {
                return Err("索引无效".into());
            }
            let t = pl.tracks.remove(from);
            pl.tracks.insert(to, t);
            Ok(())
        })
    }
}
