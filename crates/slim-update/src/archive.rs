use flate2::read::GzDecoder;
use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use tar::EntryType;

/// 解压后所有普通文件内容的总字节上限：2 GiB。
pub(crate) const MAX_ARCHIVE_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
/// 归档条目数量上限。
pub(crate) const MAX_ARCHIVE_ENTRIES: usize = 100_000;

const APP_DIR_NAME: &[u8] = b"SlimMusic.app";

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ArchiveError {
    pub code: &'static str,
    pub message: String,
}

impl ArchiveError {
    fn invalid(message: impl Into<String>) -> Self {
        Self {
            code: "ARCHIVE_INVALID",
            message: message.into(),
        }
    }

    fn io(message: impl Into<String>) -> Self {
        Self {
            code: "IO_ERROR",
            message: message.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct SwapError {
    pub code: &'static str,
    pub message: String,
}

impl SwapError {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    fn swap_failed(message: impl Into<String>) -> Self {
        Self::new("MACOS_SWAP_FAILED", message)
    }

    fn rollback_failed(message: impl Into<String>) -> Self {
        Self::new("MACOS_ROLLBACK_FAILED", message)
    }
}

#[derive(Debug)]
struct SafePath {
    segments: Vec<Vec<u8>>,
}

impl SafePath {
    fn is_root(&self) -> bool {
        self.segments.len() == 1
    }

    fn key(&self) -> Vec<u8> {
        let mut key = Vec::new();
        for (index, segment) in self.segments.iter().enumerate() {
            if index > 0 {
                key.push(b'/');
            }
            key.extend_from_slice(segment);
        }
        key
    }

    fn relative_path(&self) -> PathBuf {
        let mut path = PathBuf::new();
        for segment in &self.segments {
            push_segment(&mut path, segment);
        }
        path
    }

    fn full_path(&self, dest_root: &Path) -> PathBuf {
        dest_root.join(self.relative_path())
    }
}

fn has_windows_drive_prefix(bytes: &[u8]) -> bool {
    bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':'
}

fn validate_entry_path(raw: &[u8], entry_type: EntryType) -> Result<SafePath, ArchiveError> {
    if raw.is_empty() {
        return Err(ArchiveError::invalid("归档条目路径为空"));
    }
    if raw.contains(&0) {
        return Err(ArchiveError::invalid("归档条目路径包含 NUL 字节"));
    }
    if raw.contains(&b'\\') {
        return Err(ArchiveError::invalid("归档条目路径包含 Windows 路径分隔符"));
    }
    if raw[0] == b'/' {
        return Err(ArchiveError::invalid("归档条目路径不能是绝对路径"));
    }
    if has_windows_drive_prefix(raw) {
        return Err(ArchiveError::invalid(
            "归档条目路径不能包含 Windows 盘符前缀",
        ));
    }

    let mut path_bytes = raw;
    if path_bytes.ends_with(b"/") {
        if !entry_type.is_dir() {
            return Err(ArchiveError::invalid("非目录归档条目路径不能以 / 结尾"));
        }
        path_bytes = &path_bytes[..path_bytes.len() - 1];
        if path_bytes.is_empty() || path_bytes.ends_with(b"/") {
            return Err(ArchiveError::invalid("归档条目路径包含空路径段"));
        }
    }

    let mut segments = Vec::new();
    for part in path_bytes.split(|byte| *byte == b'/') {
        if part.is_empty() {
            return Err(ArchiveError::invalid("归档条目路径包含空路径段"));
        }
        if part == b".".as_slice() || part == b"..".as_slice() {
            return Err(ArchiveError::invalid("归档条目路径包含 . 或 .. 路径段"));
        }
        segments.push(part.to_vec());
    }

    if segments.first().map(Vec::as_slice) != Some(APP_DIR_NAME) {
        return Err(ArchiveError::invalid(
            "归档顶层仅允许一个 SlimMusic.app 目录",
        ));
    }

    Ok(SafePath { segments })
}

fn validate_symlink_target(entry: &SafePath, target: &[u8]) -> Result<(), ArchiveError> {
    if target.is_empty() {
        return Err(ArchiveError::invalid("符号链接目标为空"));
    }
    if target.contains(&0) {
        return Err(ArchiveError::invalid("符号链接目标包含 NUL 字节"));
    }
    if target.contains(&b'\\') {
        return Err(ArchiveError::invalid("符号链接目标包含 Windows 路径分隔符"));
    }
    if target[0] == b'/' {
        return Err(ArchiveError::invalid("符号链接目标必须是相对路径"));
    }
    if has_windows_drive_prefix(target) {
        return Err(ArchiveError::invalid(
            "符号链接目标不能包含 Windows 盘符前缀",
        ));
    }
    if target.ends_with(b"/") {
        return Err(ArchiveError::invalid("符号链接目标不能以 / 结尾"));
    }

    // 符号链接目标相对于链接所在目录解析；任何阶段都不能越过 SlimMusic.app 根。
    let mut stack: Vec<&[u8]> = entry.segments[..entry.segments.len() - 1]
        .iter()
        .map(Vec::as_slice)
        .collect();
    for part in target.split(|byte| *byte == b'/') {
        if part.is_empty() {
            return Err(ArchiveError::invalid("符号链接目标包含空路径段"));
        }
        if part == b".".as_slice() {
            continue;
        }
        if part == b"..".as_slice() {
            if stack.len() <= 1 {
                return Err(ArchiveError::invalid("符号链接目标逃出 SlimMusic.app"));
            }
            stack.pop();
            continue;
        }
        stack.push(part);
    }

    if stack.first().map(|segment| *segment) != Some(APP_DIR_NAME) {
        return Err(ArchiveError::invalid("符号链接目标逃出 SlimMusic.app"));
    }
    Ok(())
}

fn push_segment(path: &mut PathBuf, segment: &[u8]) {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        path.push(std::ffi::OsStr::from_bytes(segment));
    }
    #[cfg(not(unix))]
    {
        path.push(String::from_utf8_lossy(segment).as_ref());
    }
}

fn create_dir_with_mode(path: &Path, mode: u32) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        fs::DirBuilder::new().mode(mode).create(path)
    }
    #[cfg(not(unix))]
    {
        let _ = mode;
        fs::create_dir(path)
    }
}

fn set_mode(path: &Path, mode: u32) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(mode & 0o777))
    }
    #[cfg(not(unix))]
    {
        let _ = (path, mode);
        Ok(())
    }
}

fn create_regular_file_new(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
}

fn create_symlink_entry(target: &[u8], link_path: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::ffi::OsStrExt;
        std::os::unix::fs::symlink(std::ffi::OsStr::from_bytes(target), link_path)
    }
    #[cfg(not(unix))]
    {
        let _ = (target, link_path);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "当前平台测试环境不支持创建符号链接",
        ))
    }
}

fn ensure_directory(path: &Path) -> Result<(), ArchiveError> {
    match fs::symlink_metadata(path) {
        Ok(meta) => {
            if meta.file_type().is_symlink() || !meta.is_dir() {
                return Err(ArchiveError::invalid("归档目录条目与已有路径冲突"));
            }
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            create_dir_with_mode(path, 0o755).map_err(|error| {
                ArchiveError::io(format!("创建目录 {} 失败：{error}", path.display()))
            })?;
            set_mode(path, 0o755).map_err(|error| {
                ArchiveError::io(format!("设置目录权限 {} 失败：{error}", path.display()))
            })?;
        }
        Err(error) => {
            return Err(ArchiveError::io(format!(
                "读取路径 {} 失败：{error}",
                path.display()
            )));
        }
    }
    Ok(())
}

/// 确认目标的所有父组件都存在、是目录且不是符号链接；必要时创建缺失目录。
fn ensure_safe_parent_dirs(dest_root: &Path, segments: &[Vec<u8>]) -> Result<(), ArchiveError> {
    let parent_count = segments.len().saturating_sub(1);
    let mut current = dest_root.to_path_buf();
    for segment in &segments[..parent_count] {
        push_segment(&mut current, segment);
        match fs::symlink_metadata(&current) {
            Ok(meta) => {
                if meta.file_type().is_symlink() {
                    return Err(ArchiveError::invalid("归档条目的父路径包含符号链接"));
                }
                if !meta.is_dir() {
                    return Err(ArchiveError::invalid("归档条目的父路径不是目录"));
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                create_dir_with_mode(&current, 0o755).map_err(|error| {
                    ArchiveError::io(format!("创建目录 {} 失败：{error}", current.display()))
                })?;
                set_mode(&current, 0o755).map_err(|error| {
                    ArchiveError::io(format!("设置目录权限 {} 失败：{error}", current.display()))
                })?;
            }
            Err(error) => {
                return Err(ArchiveError::io(format!(
                    "读取路径 {} 失败：{error}",
                    current.display()
                )));
            }
        }
    }
    Ok(())
}

fn write_regular_file<R: Read>(
    reader: &mut R,
    path: &Path,
    declared_size: u64,
    file_mode: u32,
) -> Result<(), ArchiveError> {
    let mut output = create_regular_file_new(path).map_err(|error| {
        if error.kind() == io::ErrorKind::AlreadyExists {
            ArchiveError::invalid("归档包含重复条目或目标路径已存在")
        } else {
            ArchiveError::io(format!("创建文件 {} 失败：{error}", path.display()))
        }
    })?;

    let mut buffer = [0u8; 64 * 1024];
    let mut written = 0u64;
    loop {
        match reader.read(&mut buffer) {
            Ok(0) => break,
            Ok(read) => {
                let read = read as u64;
                written = written
                    .checked_add(read)
                    .ok_or_else(|| ArchiveError::invalid("归档条目大小溢出"))?;
                if written > declared_size {
                    return Err(ArchiveError::invalid("归档条目数据超过声明大小"));
                }
                output
                    .write_all(&buffer[..read as usize])
                    .map_err(|error| {
                        ArchiveError::io(format!("写入文件 {} 失败：{error}", path.display()))
                    })?;
            }
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => {
                return Err(ArchiveError::invalid(format!(
                    "读取归档条目数据失败：{error}"
                )));
            }
        }
    }

    if written != declared_size {
        return Err(ArchiveError::invalid("归档条目数据长度与头部声明不一致"));
    }
    drop(output);

    set_mode(path, file_mode & 0o777).map_err(|error| {
        ArchiveError::io(format!("设置文件权限 {} 失败：{error}", path.display()))
    })?;
    Ok(())
}

/// 安全解压更新归档（tar.gz）到 `dest_root`，返回解压后的 `SlimMusic.app` 路径。
pub(crate) fn extract_app_archive(
    archive_path: &Path,
    dest_root: &Path,
) -> Result<PathBuf, ArchiveError> {
    let archive_file = File::open(archive_path).map_err(|error| {
        ArchiveError::io(format!(
            "打开更新归档 {} 失败：{error}",
            archive_path.display()
        ))
    })?;
    fs::create_dir_all(dest_root).map_err(|error| {
        ArchiveError::io(format!(
            "创建解压目录 {} 失败：{error}",
            dest_root.display()
        ))
    })?;

    let root_path = dest_root.join("SlimMusic.app");
    if fs::symlink_metadata(&root_path).is_ok() {
        return Err(ArchiveError::invalid("解压目标已存在 SlimMusic.app"));
    }

    let decoder = GzDecoder::new(archive_file);
    let mut tar_archive = tar::Archive::new(decoder);
    let mut entry_count = 0usize;
    let mut total_bytes = 0u64;
    let mut seen_paths: HashSet<Vec<u8>> = HashSet::new();

    {
        let entries = tar_archive
            .entries()
            .map_err(|error| ArchiveError::invalid(format!("无法读取 tar 归档：{error}")))?;

        for entry_result in entries {
            let mut entry = entry_result
                .map_err(|error| ArchiveError::invalid(format!("tar 条目损坏：{error}")))?;

            entry_count += 1;
            if entry_count > MAX_ARCHIVE_ENTRIES {
                return Err(ArchiveError::invalid("归档条目数量超过上限"));
            }

            let entry_type = entry.header().entry_type();
            let raw_mode = entry
                .header()
                .mode()
                .map_err(|error| ArchiveError::invalid(format!("归档条目权限字段无效：{error}")))?;
            if raw_mode & 0o6000 != 0 {
                return Err(ArchiveError::invalid(
                    "归档条目包含 setuid 或 setgid 权限位",
                ));
            }

            #[derive(Clone, Copy)]
            enum EntryKind {
                File,
                Directory,
                Symlink,
            }

            let kind = if entry_type.is_file() || entry_type.is_contiguous() {
                EntryKind::File
            } else if entry_type.is_dir() {
                EntryKind::Directory
            } else if entry_type.is_symlink() {
                EntryKind::Symlink
            } else if entry_type.is_hard_link() {
                return Err(ArchiveError::invalid("拒绝归档中的硬链接条目"));
            } else if entry_type.is_character_special()
                || entry_type.is_block_special()
                || entry_type.is_fifo()
            {
                return Err(ArchiveError::invalid("拒绝归档中的设备节点或 FIFO 条目"));
            } else {
                return Err(ArchiveError::invalid("拒绝不支持的归档条目类型"));
            };

            let raw_path = entry.path_bytes().into_owned();
            let safe_path = validate_entry_path(&raw_path, entry_type)?;
            if !seen_paths.insert(safe_path.key()) {
                return Err(ArchiveError::invalid("归档包含重复条目"));
            }
            if safe_path.is_root() && !matches!(kind, EntryKind::Directory) {
                return Err(ArchiveError::invalid("SlimMusic.app 顶层条目必须是目录"));
            }

            match kind {
                EntryKind::Directory => {
                    ensure_safe_parent_dirs(dest_root, &safe_path.segments)?;
                    let full_path = safe_path.full_path(dest_root);
                    ensure_directory(&full_path)?;
                    if safe_path.is_root() {
                        set_mode(&full_path, 0o755).map_err(|error| {
                            ArchiveError::io(format!(
                                "设置目录权限 {} 失败：{error}",
                                full_path.display()
                            ))
                        })?;
                    }
                }
                EntryKind::File => {
                    let size = entry.size();
                    total_bytes = total_bytes
                        .checked_add(size)
                        .filter(|total| *total <= MAX_ARCHIVE_TOTAL_BYTES)
                        .ok_or_else(|| ArchiveError::invalid("解压总字节数超过 2 GiB 上限"))?;

                    ensure_safe_parent_dirs(dest_root, &safe_path.segments)?;
                    let full_path = safe_path.full_path(dest_root);
                    write_regular_file(&mut entry, &full_path, size, raw_mode)?;
                }
                EntryKind::Symlink => {
                    let link_target = entry
                        .link_name_bytes()
                        .map(|value| value.into_owned())
                        .ok_or_else(|| ArchiveError::invalid("符号链接条目缺少目标"))?;
                    validate_symlink_target(&safe_path, &link_target)?;
                    ensure_safe_parent_dirs(dest_root, &safe_path.segments)?;
                    let full_path = safe_path.full_path(dest_root);
                    match create_symlink_entry(&link_target, &full_path) {
                        Ok(()) => {}
                        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                            return Err(ArchiveError::invalid("归档包含重复条目或目标路径已存在"));
                        }
                        Err(error) => {
                            return Err(ArchiveError::io(format!(
                                "创建符号链接 {} 失败：{error}",
                                full_path.display()
                            )));
                        }
                    }
                }
            }
        }
    }

    if entry_count == 0 {
        return Err(ArchiveError::invalid("归档为空"));
    }

    match fs::symlink_metadata(&root_path) {
        Ok(meta) if !meta.file_type().is_symlink() && meta.is_dir() => {}
        _ => return Err(ArchiveError::invalid("归档缺少 SlimMusic.app 目录")),
    }
    set_mode(&root_path, 0o755).map_err(|error| {
        ArchiveError::io(format!(
            "设置目录权限 {} 失败：{error}",
            root_path.display()
        ))
    })?;

    // 读完 gzip 尾部，确保 CRC 与压缩流完整。
    let mut decoder = tar_archive.into_inner();
    let mut drain = [0u8; 8192];
    loop {
        match decoder.read(&mut drain) {
            Ok(0) => break,
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => {
                return Err(ArchiveError::invalid(format!(
                    "gzip 压缩流校验失败：{error}"
                )));
            }
        }
    }

    Ok(root_path)
}

/// 生成与目标 `.app` 同父目录、同卷的旧版本保留路径：`<name> (previous version).app`。
pub(crate) fn previous_version_path(target: &Path) -> PathBuf {
    let file_name = target
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_else(|| "SlimMusic.app".to_owned());
    let stem = file_name
        .strip_suffix(".app")
        .unwrap_or(file_name.as_str())
        .to_owned();
    target.with_file_name(format!("{stem} (previous version).app"))
}

fn absolute_lexical(path: &Path) -> PathBuf {
    if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    }
}

/// 两步替换（可注入 rename 操作，便于跨平台测试回滚路径）。
fn swap_two_step_with<R>(
    staged: &Path,
    target: &Path,
    backup: &Path,
    mut rename: R,
) -> Result<(), SwapError>
where
    R: FnMut(&Path, &Path) -> io::Result<()>,
{
    match fs::symlink_metadata(backup) {
        Ok(_) => {
            return Err(SwapError::swap_failed(format!(
                "上一版本备份路径已存在：{}",
                absolute_lexical(backup).display()
            )));
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => {
            return Err(SwapError::swap_failed(format!(
                "无法检查备份路径 {}：{error}",
                backup.display()
            )));
        }
    }

    if let Err(error) = rename(target, backup) {
        return Err(SwapError::swap_failed(format!(
            "无法备份当前版本到 {}：{error}",
            backup.display()
        )));
    }

    if let Err(swap_error) = rename(staged, target) {
        return match rename(backup, target) {
            Ok(()) => Err(SwapError::swap_failed(format!(
                "替换新版本失败：{swap_error}；已自动回滚到原版本"
            ))),
            Err(rollback_error) => {
                let backup_abs = absolute_lexical(backup);
                Err(SwapError::rollback_failed(format!(
                    "替换新版本失败：{swap_error}；回滚原版本失败：{rollback_error}；原版本已保留在 {}",
                    backup_abs.display()
                )))
            }
        };
    }

    Ok(())
}

fn cleanup_path_best_effort(path: &Path) {
    match fs::symlink_metadata(path) {
        Ok(meta) if meta.file_type().is_dir() && !meta.file_type().is_symlink() => {
            let _ = fs::remove_dir_all(path);
        }
        Ok(_) => {
            let _ = fs::remove_file(path);
        }
        Err(_) => {}
    }
}

fn finalize_success(target: &Path, cleanup_paths: &[&Path]) -> Result<(), SwapError> {
    set_mode(target, 0o755).map_err(|error| {
        SwapError::new("IO_ERROR", format!("无法设置新版本应用目录权限：{error}"))
    })?;
    for path in cleanup_paths {
        cleanup_path_best_effort(path);
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn swap_native(staged: &Path, target: &Path) -> io::Result<bool> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let staged_c = CString::new(staged.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "路径包含 NUL"))?;
    let target_c = CString::new(target.as_os_str().as_bytes())
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "路径包含 NUL"))?;
    let result =
        unsafe { libc::renamex_np(staged_c.as_ptr(), target_c.as_ptr(), libc::RENAME_SWAP) };
    Ok(result == 0)
}

/// 原子替换目标 `.app`，必要时退化为两步 rename 并在失败时回滚。
pub(crate) fn swap_app_bundle(staged: &Path, target: &Path) -> Result<(), SwapError> {
    let backup = previous_version_path(target);

    #[cfg(target_os = "macos")]
    {
        match swap_native(staged, target) {
            Ok(true) => {
                // RENAME_SWAP 成功后旧版本位于 staged 路径，可直接清理。
                return finalize_success(target, &[staged]);
            }
            Ok(false) => {}
            Err(error) => {
                return Err(SwapError::swap_failed(format!("原子替换失败：{error}")));
            }
        }
    }

    swap_two_step_with(staged, target, &backup, |from, to| fs::rename(from, to))?;
    finalize_success(target, &[backup.as_path()])
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use tempfile::tempdir;

    #[derive(Clone)]
    struct RawEntry {
        path: Vec<u8>,
        kind: u8,
        mode: u32,
        data: Vec<u8>,
        link: Vec<u8>,
        declared_size: Option<u64>,
    }

    impl RawEntry {
        fn file(path: &str, data: &[u8], mode: u32) -> Self {
            Self {
                path: path.as_bytes().to_vec(),
                kind: b'0',
                mode,
                data: data.to_vec(),
                link: Vec::new(),
                declared_size: None,
            }
        }

        fn dir(path: &str, mode: u32) -> Self {
            Self {
                path: path.as_bytes().to_vec(),
                kind: b'5',
                mode,
                data: Vec::new(),
                link: Vec::new(),
                declared_size: None,
            }
        }

        fn symlink(path: &str, target: &str) -> Self {
            Self {
                path: path.as_bytes().to_vec(),
                kind: b'2',
                mode: 0o777,
                data: Vec::new(),
                link: target.as_bytes().to_vec(),
                declared_size: None,
            }
        }

        fn hardlink(path: &str, target: &str) -> Self {
            Self {
                path: path.as_bytes().to_vec(),
                kind: b'1',
                mode: 0o644,
                data: Vec::new(),
                link: target.as_bytes().to_vec(),
                declared_size: None,
            }
        }

        fn fifo(path: &str) -> Self {
            Self {
                path: path.as_bytes().to_vec(),
                kind: b'6',
                mode: 0o644,
                data: Vec::new(),
                link: Vec::new(),
                declared_size: None,
            }
        }
    }

    fn write_octal(field: &mut [u8], value: u64) {
        let width = field.len() - 1;
        let formatted = format!("{value:0width$o}");
        field[..width].copy_from_slice(formatted.as_bytes());
        field[width] = 0;
    }

    fn raw_header(entry: &RawEntry, size: u64) -> [u8; 512] {
        let mut header = [0u8; 512];
        let name_len = entry.path.len().min(100);
        header[..name_len].copy_from_slice(&entry.path[..name_len]);
        write_octal(&mut header[100..108], entry.mode as u64);
        write_octal(&mut header[108..116], 0);
        write_octal(&mut header[116..124], 0);
        write_octal(&mut header[124..136], size);
        write_octal(&mut header[136..148], 0);
        header[148..156].fill(b' ');
        header[156] = entry.kind;
        let link_len = entry.link.len().min(100);
        header[157..157 + link_len].copy_from_slice(&entry.link[..link_len]);
        header[257..263].copy_from_slice(b"ustar\0");
        header[263..265].copy_from_slice(b"00");
        let checksum: u32 = header.iter().map(|byte| *byte as u32).sum();
        let formatted = format!("{checksum:06o}\0 ");
        header[148..156].copy_from_slice(formatted.as_bytes());
        header
    }

    fn build_tar_gz(entries: &[RawEntry]) -> Vec<u8> {
        let mut tar_bytes = Vec::new();
        for entry in entries {
            let size = entry.declared_size.unwrap_or(entry.data.len() as u64);
            tar_bytes.extend_from_slice(&raw_header(entry, size));
            // 仅用于测试超限声明的条目允许不写出正文。
            if entry.declared_size.is_none() {
                tar_bytes.extend_from_slice(&entry.data);
                let remainder = entry.data.len() % 512;
                if remainder != 0 {
                    tar_bytes.resize(tar_bytes.len() + (512 - remainder), 0);
                }
            }
        }
        tar_bytes.resize(tar_bytes.len() + 1024, 0);

        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(&tar_bytes).unwrap();
        encoder.finish().unwrap()
    }

    fn archive_path(dir: &tempfile::TempDir, entries: &[RawEntry]) -> PathBuf {
        let archive = dir.path().join("update.app.tar.gz");
        fs::write(&archive, build_tar_gz(entries)).unwrap();
        archive
    }

    fn extract_failure(entries: &[RawEntry]) -> ArchiveError {
        let dir = tempdir().unwrap();
        let archive = archive_path(&dir, entries);
        let out = dir.path().join("out");
        extract_app_archive(&archive, &out).unwrap_err()
    }

    #[test]
    fn extracts_valid_app_bundle_and_preserves_file_modes() {
        let dir = tempdir().unwrap();
        let mut entries = vec![
            RawEntry::dir("SlimMusic.app/", 0o755),
            RawEntry::dir("SlimMusic.app/Contents/", 0o755),
            RawEntry::dir("SlimMusic.app/Contents/MacOS/", 0o755),
            RawEntry::file(
                "SlimMusic.app/Contents/MacOS/SlimMusic",
                b"#!/bin/sh\necho slim\n",
                0o755,
            ),
            RawEntry::file(
                "SlimMusic.app/Contents/Info.plist",
                b"<plist><dict/></plist>",
                0o644,
            ),
        ];
        #[cfg(unix)]
        entries.push(RawEntry::symlink(
            "SlimMusic.app/Contents/Current",
            "MacOS/SlimMusic",
        ));
        let archive = archive_path(&dir, &entries);
        let out = dir.path().join("out");
        let app = extract_app_archive(&archive, &out).unwrap();
        assert_eq!(app, out.join("SlimMusic.app"));
        assert!(app.is_dir());

        let exe = app.join("Contents/MacOS/SlimMusic");
        assert_eq!(fs::read(&exe).unwrap(), b"#!/bin/sh\necho slim\n");
        let plist = app.join("Contents/Info.plist");
        assert_eq!(fs::read(&plist).unwrap(), b"<plist><dict/></plist>");

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&exe).unwrap().permissions().mode() & 0o777,
                0o755
            );
            assert_eq!(
                fs::metadata(&plist).unwrap().permissions().mode() & 0o777,
                0o644
            );
            assert_eq!(
                fs::metadata(&app).unwrap().permissions().mode() & 0o777,
                0o755
            );
        }

        #[cfg(unix)]
        {
            let link = app.join("Contents/Current");
            assert!(fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink());
            assert_eq!(
                fs::read_link(&link).unwrap(),
                PathBuf::from("MacOS/SlimMusic")
            );
        }
    }

    #[test]
    fn allows_implicit_root_directory_without_explicit_dir_entries() {
        let dir = tempdir().unwrap();
        let archive = archive_path(
            &dir,
            &[RawEntry::file(
                "SlimMusic.app/Contents/Info.plist",
                b"plist",
                0o644,
            )],
        );
        let app = extract_app_archive(&archive, &dir.path().join("out")).unwrap();
        assert_eq!(fs::read(app.join("Contents/Info.plist")).unwrap(), b"plist");
    }

    #[test]
    fn rejects_parent_directory_traversal() {
        let error = extract_failure(&[RawEntry::file(
            "SlimMusic.app/../../../escape.txt",
            b"evil",
            0o644,
        )]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[test]
    fn rejects_absolute_and_windows_paths() {
        for path in [
            "/tmp/SlimMusic.app/evil",
            "C:/SlimMusic.app/evil",
            "C:\\SlimMusic.app\\evil",
            "\\\\server\\share\\SlimMusic.app\\evil",
            "SlimMusic.app\\Contents\\evil",
        ] {
            let error = extract_failure(&[RawEntry::file(path, b"evil", 0o644)]);
            assert_eq!(error.code, "ARCHIVE_INVALID", "path={path}");
        }
    }

    #[test]
    fn rejects_escaping_symlink_target() {
        for target in [
            "../../../etc/passwd",
            "../../outside",
            "../..",
            "/etc/passwd",
            "C:/Windows/win.ini",
        ] {
            let error =
                extract_failure(&[RawEntry::symlink("SlimMusic.app/Contents/escape", target)]);
            assert_eq!(error.code, "ARCHIVE_INVALID", "target={target}");
        }

        let error = extract_failure(&[RawEntry::symlink("SlimMusic.app/escape", "..")]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[cfg(unix)]
    #[test]
    fn rejects_write_through_symlink_parent() {
        let dir = tempdir().unwrap();
        let archive = archive_path(
            &dir,
            &[
                RawEntry::dir("SlimMusic.app/", 0o755),
                RawEntry::dir("SlimMusic.app/Contents/", 0o755),
                RawEntry::symlink("SlimMusic.app/link", "Contents"),
                RawEntry::file("SlimMusic.app/link/evil.txt", b"evil", 0o644),
            ],
        );
        let out = dir.path().join("out");
        let error = extract_app_archive(&archive, &out).unwrap_err();
        assert_eq!(error.code, "ARCHIVE_INVALID");
        let app = out.join("SlimMusic.app");
        assert!(!app.join("Contents/evil.txt").exists());
        assert!(!app.join("link/evil.txt").exists());
        assert!(fs::symlink_metadata(app.join("link"))
            .unwrap()
            .file_type()
            .is_symlink());
    }

    #[test]
    fn rejects_hard_links_and_special_nodes() {
        let error = extract_failure(&[
            RawEntry::file("SlimMusic.app/Contents/Info.plist", b"x", 0o644),
            RawEntry::hardlink(
                "SlimMusic.app/Contents/hard",
                "SlimMusic.app/Contents/Info.plist",
            ),
        ]);
        assert_eq!(error.code, "ARCHIVE_INVALID");

        let error = extract_failure(&[RawEntry::fifo("SlimMusic.app/Contents/pipe")]);
        assert_eq!(error.code, "ARCHIVE_INVALID");

        let mut char_device = RawEntry::fifo("SlimMusic.app/Contents/chardev");
        char_device.kind = b'3';
        let error = extract_failure(&[char_device]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[test]
    fn rejects_duplicate_entries() {
        let error = extract_failure(&[
            RawEntry::file("SlimMusic.app/Contents/Info.plist", b"a", 0o644),
            RawEntry::file("SlimMusic.app/Contents/Info.plist", b"b", 0o644),
        ]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[test]
    fn rejects_setuid_and_setgid_permissions() {
        for mode in [0o4755, 0o2755, 0o6755] {
            let error = extract_failure(&[RawEntry::file(
                "SlimMusic.app/Contents/MacOS/SlimMusic",
                b"x",
                mode,
            )]);
            assert_eq!(error.code, "ARCHIVE_INVALID", "mode={mode:o}");
        }

        let error = extract_failure(&[RawEntry::dir("SlimMusic.app/", 0o2755)]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[test]
    fn rejects_multiple_top_level_directories() {
        let error = extract_failure(&[
            RawEntry::dir("SlimMusic.app/", 0o755),
            RawEntry::dir("Other.app/", 0o755),
        ]);
        assert_eq!(error.code, "ARCHIVE_INVALID");

        let error = extract_failure(&[
            RawEntry::dir("SlimMusic.app/", 0o755),
            RawEntry::file("README.txt", b"extra", 0o644),
        ]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    #[test]
    fn rejects_declared_total_size_over_limit() {
        let mut huge = RawEntry::file("SlimMusic.app/Contents/huge.bin", b"", 0o644);
        huge.declared_size = Some(MAX_ARCHIVE_TOTAL_BYTES + 1);
        let error = extract_failure(&[huge]);
        assert_eq!(error.code, "ARCHIVE_INVALID");
    }

    fn setup_swap_dirs() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempdir().unwrap();
        let target = dir.path().join("SlimMusic.app");
        fs::create_dir(&target).unwrap();
        fs::write(target.join("old.txt"), b"old").unwrap();
        let work = dir.path().join(".work");
        let staged = work.join("SlimMusic.app");
        fs::create_dir_all(&staged).unwrap();
        fs::write(staged.join("new.txt"), b"new").unwrap();
        (dir, target, staged)
    }

    #[test]
    fn swap_bundle_replaces_target_and_cleans_backup() {
        let (dir, target, staged) = setup_swap_dirs();
        swap_app_bundle(&staged, &target).unwrap();
        assert_eq!(fs::read(target.join("new.txt")).unwrap(), b"new");
        assert!(!target.join("old.txt").exists());
        assert!(!staged.exists());
        assert!(!previous_version_path(&target).exists());

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&target).unwrap().permissions().mode() & 0o777,
                0o755
            );
        }

        let _ = dir;
    }

    #[test]
    fn swap_failure_rolls_back_to_original_target() {
        let (dir, target, staged) = setup_swap_dirs();
        let backup = previous_version_path(&target);
        let mut calls = 0usize;
        let result = swap_two_step_with(&staged, &target, &backup, |from, to| {
            calls += 1;
            match calls {
                2 => Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "模拟替换失败",
                )),
                _ => fs::rename(from, to),
            }
        });
        let error = result.unwrap_err();
        assert_eq!(error.code, "MACOS_SWAP_FAILED");
        assert_eq!(fs::read(target.join("old.txt")).unwrap(), b"old");
        assert!(!target.join("new.txt").exists());
        assert!(!backup.exists());
        assert_eq!(fs::read(staged.join("new.txt")).unwrap(), b"new");
        assert_eq!(calls, 3);
        let _ = dir;
    }

    #[test]
    fn swap_failure_with_failed_rollback_preserves_previous_version_backup() {
        let (dir, target, staged) = setup_swap_dirs();
        let backup = previous_version_path(&target);
        assert_eq!(
            backup.file_name().unwrap().to_string_lossy(),
            "SlimMusic (previous version).app"
        );

        let mut calls = 0usize;
        let result = swap_two_step_with(&staged, &target, &backup, |from, to| {
            calls += 1;
            match calls {
                1 => fs::rename(from, to),
                2 => Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "模拟替换失败",
                )),
                _ => Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "模拟回滚失败",
                )),
            }
        });
        let error = result.unwrap_err();
        assert_eq!(error.code, "MACOS_ROLLBACK_FAILED");
        assert!(
            error.message.contains(&backup.display().to_string()),
            "message={}",
            error.message
        );
        assert!(!target.exists());
        assert_eq!(fs::read(backup.join("old.txt")).unwrap(), b"old");
        assert_eq!(fs::read(staged.join("new.txt")).unwrap(), b"new");
        assert_eq!(calls, 3);
        let _ = dir;
    }

    #[test]
    fn swap_backup_failure_leaves_target_untouched() {
        let (dir, target, staged) = setup_swap_dirs();
        let backup = previous_version_path(&target);
        let error = swap_two_step_with(&staged, &target, &backup, |_from, _to| {
            Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "模拟备份失败",
            ))
        })
        .unwrap_err();
        assert_eq!(error.code, "MACOS_SWAP_FAILED");
        assert_eq!(fs::read(target.join("old.txt")).unwrap(), b"old");
        assert!(!backup.exists());
        assert_eq!(fs::read(staged.join("new.txt")).unwrap(), b"new");
        let _ = dir;
    }
}
