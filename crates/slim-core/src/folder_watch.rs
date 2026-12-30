//! 桌面端：监听已添加的本地音乐文件夹，防抖后回调批量路径。
//!
//! 用成熟的 `notify` + `notify-debouncer-mini`：事件先在静默约 1.2s 后合并，
//! 再通过回调交给调用方（如 [`crate::local::Library::apply_paths`]），
//! 避免每个小变动都整库重扫或刷 UI。
use crate::local;
use notify::{RecommendedWatcher, RecursiveMode};
use notify_debouncer_mini::{new_debouncer, DebounceEventResult, DebouncedEventKind, Debouncer};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, TryRecvError};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

const DEBOUNCE: Duration = Duration::from_millis(1200);
/// worker 轮询停止标志的间隔，保证 `Drop` 时不等待防抖窗口。
const WORKER_POLL: Duration = Duration::from_millis(50);

struct WatchInner {
    debouncer: Debouncer<RecommendedWatcher>,
    folders: Vec<String>,
}

pub struct FolderWatcher {
    inner: Mutex<Option<WatchInner>>,
    join: Mutex<Option<JoinHandle<()>>>,
    stop: Arc<AtomicBool>,
}

impl FolderWatcher {
    /// 启动监听线程并订阅 `folders` 中当前存在的目录。
    pub fn start<F>(folders: &[String], on_batch: F) -> Result<Self, String>
    where
        F: Fn(Vec<PathBuf>) + Send + 'static,
    {
        let (tx, rx) = mpsc::channel::<DebounceEventResult>();
        let debouncer = new_debouncer(DEBOUNCE, tx)
            .map_err(|e| format!("本地文件夹监听不可用: {e}"))?;
        let watcher = Self {
            inner: Mutex::new(Some(WatchInner {
                debouncer,
                folders: Vec::new(),
            })),
            join: Mutex::new(None),
            stop: Arc::new(AtomicBool::new(false)),
        };
        watcher.set_folders(folders);
        let stop = watcher.stop.clone();
        let handle = std::thread::Builder::new()
            .name("local-watch".into())
            .spawn(move || worker(stop, rx, on_batch))
            .map_err(|e| format!("启动本地文件夹监听线程失败: {e}"))?;
        *watcher.join.lock().unwrap_or_else(|e| e.into_inner()) = Some(handle);
        Ok(watcher)
    }

    /// 设置变更后更新监听路径：先取消旧订阅，再订阅新目录中实际存在且监听成功的条目。
    pub fn set_folders(&self, folders: &[String]) {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let Some(inner) = guard.as_mut() else {
            return;
        };
        for old in &inner.folders {
            let _ = inner.debouncer.watcher().unwatch(Path::new(old));
        }
        let mut active = Vec::new();
        for folder in folders {
            if active.iter().any(|f| f == folder) {
                continue;
            }
            let p = Path::new(folder);
            if !p.is_dir() {
                continue;
            }
            match inner.debouncer.watcher().watch(p, RecursiveMode::Recursive) {
                Ok(()) => active.push(folder.clone()),
                Err(e) => eprintln!("无法监听本地文件夹 {folder}: {e}"),
            }
        }
        inner.folders = active;
    }
}

impl Drop for FolderWatcher {
    fn drop(&mut self) {
        // 1. 先通知 worker 退出；随后才释放防抖器，避免其持续产出事件。
        self.stop.store(true, Ordering::Release);
        // 2. 在锁内取出并在锁外 drop，关闭 mpsc 发送端；drop 防抖器可能阻塞。
        let taken = {
            let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            guard.take()
        };
        drop(taken);
        // 3. 取回线程句柄；若在 worker 回调线程内触发析构则跳过 join，避免自 join panic。
        let handle = {
            let mut guard = self.join.lock().unwrap_or_else(|e| e.into_inner());
            guard.take()
        };
        if let Some(handle) = handle {
            if handle.thread().id() != std::thread::current().id() {
                let _ = handle.join();
            }
        }
    }
}

fn worker<F>(stop: Arc<AtomicBool>, rx: Receiver<DebounceEventResult>, on_batch: F)
where
    F: Fn(Vec<PathBuf>) + Send + 'static,
{
    loop {
        if stop.load(Ordering::Acquire) {
            break;
        }
        let first = match rx.recv_timeout(WORKER_POLL) {
            Ok(res) => res,
            Err(RecvTimeoutError::Timeout) => continue,
            Err(RecvTimeoutError::Disconnected) => break,
        };
        let mut paths = collect_result_paths(first);
        loop {
            if stop.load(Ordering::Acquire) {
                return;
            }
            match rx.try_recv() {
                Ok(more) => paths.extend(collect_result_paths(more)),
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => break,
            }
        }
        let batch = filter_and_dedup_paths(paths);
        if !batch.is_empty() {
            on_batch(batch);
        }
    }
}

fn collect_result_paths(res: DebounceEventResult) -> Vec<PathBuf> {
    match res {
        Ok(events) => collect_paths(events),
        Err(e) => {
            eprintln!("本地文件夹监听: {e}");
            Vec::new()
        }
    }
}

fn collect_paths(events: Vec<notify_debouncer_mini::DebouncedEvent>) -> Vec<PathBuf> {
    events
        .into_iter()
        // 仍在连续写入（拷贝大文件）时先跳过，等静默后的最终 Any
        .filter(|e| e.kind != DebouncedEventKind::AnyContinuous)
        .map(|e| e.path)
        .collect()
}

fn is_interesting(p: &Path) -> bool {
    let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
    if name.is_empty() {
        return false;
    }
    if name.starts_with('.')
        || name.eq_ignore_ascii_case("Thumbs.db")
        || name.eq_ignore_ascii_case("desktop.ini")
    {
        return false;
    }
    let ext = p
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if matches!(
        ext.as_str(),
        "tmp" | "part" | "crdownload" | "download" | "partial" | "bak" | "old"
    ) {
        return false;
    }
    // 已删除的路径无法判断类型，交给 apply_paths 对照索引处理
    if !p.exists() {
        return true;
    }
    if p.is_dir() {
        return true;
    }
    local::has_audio_ext(p)
        || local::is_lrc_path(p)
        || local::is_folder_cover_path(p)
}

fn filter_and_dedup_paths(mut paths: Vec<PathBuf>) -> Vec<PathBuf> {
    paths.retain(|p| is_interesting(p));
    paths.sort();
    paths.dedup();
    paths
}

#[cfg(test)]
mod tests {
    use super::*;
    use notify_debouncer_mini::DebouncedEvent;

    fn temp_dir(tag: &str) -> PathBuf {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!(
            "slim-core-fw-unit-{tag}-{}-{stamp}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn collect_paths_skips_continuous_events() {
        let events = vec![
            DebouncedEvent {
                path: PathBuf::from("/m/a.mp3"),
                kind: DebouncedEventKind::Any,
            },
            DebouncedEvent {
                path: PathBuf::from("/m/b.mp3"),
                kind: DebouncedEventKind::AnyContinuous,
            },
            DebouncedEvent {
                path: PathBuf::from("/m/c.lrc"),
                kind: DebouncedEventKind::Any,
            },
        ];
        assert_eq!(
            collect_paths(events),
            vec![PathBuf::from("/m/a.mp3"), PathBuf::from("/m/c.lrc")]
        );
    }

    #[test]
    fn is_interesting_filters_noise_and_allows_library_events() {
        let dir = temp_dir("interesting");
        // 隐藏文件与系统缩略图缓存
        assert!(!is_interesting(&dir.join(".hidden.mp3")));
        assert!(!is_interesting(&dir.join("Thumbs.db")));
        assert!(!is_interesting(&dir.join("desktop.ini")));
        // 未完成 / 备份文件扩展名
        for ext in [
            "tmp",
            "part",
            "crdownload",
            "download",
            "partial",
            "bak",
            "old",
        ] {
            assert!(!is_interesting(&dir.join(format!("song.mp3.{ext}"))));
        }
        // 已删除路径放行（交由 apply_paths 对照索引）
        assert!(is_interesting(&dir.join("missing.mp3")));
        // 目录放行
        let sub = dir.join("album");
        std::fs::create_dir_all(&sub).unwrap();
        assert!(is_interesting(&sub));
        // 真实文件：音频 / 歌词 / 封面放行，普通文本忽略
        for ok_name in [
            "song.mp3",
            "song.FLAC",
            "lyric.lrc",
            "cover.jpg",
            "Folder.PNG",
        ] {
            let p = dir.join(ok_name);
            std::fs::write(&p, b"x").unwrap();
            assert!(is_interesting(&p), "应放行 {ok_name}");
        }
        for bad_name in ["notes.txt", "readme.md", "cover.jpg.bak"] {
            let p = dir.join(bad_name);
            std::fs::write(&p, b"x").unwrap();
            assert!(!is_interesting(&p), "应忽略 {bad_name}");
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn filter_and_dedup_paths_retains_sorted_unique() {
        let dir = temp_dir("dedup");
        let b = dir.join("b.mp3");
        let a = dir.join("a.mp3");
        let hidden = dir.join(".hidden.mp3");
        let tmp = dir.join("a.mp3.tmp");
        let paths = vec![b.clone(), a.clone(), hidden, a.clone(), tmp];
        assert_eq!(filter_and_dedup_paths(paths), vec![a, b]);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
