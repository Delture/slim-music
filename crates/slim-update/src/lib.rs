//! SlimMusic 桌面端应用内更新校验与安装。
//!
//! 公开入口仅暴露预检与安装结果模型；签名校验、归档解压和各平台安装逻辑均在内部实现。

pub mod verify;
pub mod windows;
pub use verify::{verify_file_signature, verify_file_signature_with_pubkey};

#[cfg(any(target_os = "macos", test))]
pub(crate) mod archive;

#[cfg(target_os = "macos")]
mod macos;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdatePreflightResult {
    pub ok: bool,
    pub code: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateInstallResult {
    pub ok: bool,
    pub quit_now: bool,
    pub code: String,
    pub message: String,
}

pub(crate) fn preflight_result(
    ok: bool,
    code: &str,
    message: impl Into<String>,
) -> UpdatePreflightResult {
    UpdatePreflightResult {
        ok,
        code: code.to_owned(),
        message: message.into(),
    }
}

pub(crate) fn install_result(
    ok: bool,
    quit_now: bool,
    code: &str,
    message: impl Into<String>,
) -> UpdateInstallResult {
    UpdateInstallResult {
        ok,
        quit_now,
        code: code.to_owned(),
        message: message.into(),
    }
}

#[cfg(target_os = "macos")]
pub fn desktop_update_preflight() -> UpdatePreflightResult {
    macos::desktop_update_preflight()
}

#[cfg(target_os = "windows")]
pub fn desktop_update_preflight() -> UpdatePreflightResult {
    windows::desktop_update_preflight()
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
pub fn desktop_update_preflight() -> UpdatePreflightResult {
    preflight_result(false, "UNSUPPORTED_PLATFORM", "当前平台不支持应用内更新")
}

#[cfg(target_os = "macos")]
pub fn desktop_update_install(
    artifact_path: &str,
    signature: &str,
    expected_version: &str,
) -> UpdateInstallResult {
    macos::desktop_update_install(artifact_path, signature, expected_version)
}

#[cfg(target_os = "windows")]
pub fn desktop_update_install(
    artifact_path: &str,
    signature: &str,
    expected_version: &str,
) -> UpdateInstallResult {
    windows::desktop_update_install(artifact_path, signature, expected_version)
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
pub fn desktop_update_install(
    _artifact_path: &str,
    _signature: &str,
    _expected_version: &str,
) -> UpdateInstallResult {
    install_result(
        false,
        false,
        "UNSUPPORTED_PLATFORM",
        "当前平台不支持应用内更新",
    )
}

#[cfg(any(target_os = "macos", target_os = "windows", test))]
mod staging {
    use crate::verify;
    use base64::Engine as _;
    use std::fs::{self, File, OpenOptions};
    use std::io::{self, Read, Write};
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    /// 私有暂存副本，未调用 `keep_for_installer` 时在析构时清理整个暂存目录。
    #[derive(Debug)]
    pub(crate) struct StagedArtifact {
        pub dir: PathBuf,
        pub path: PathBuf,
        keep: bool,
    }

    impl StagedArtifact {
        #[cfg(any(target_os = "windows", test))]
        pub(crate) fn keep_for_installer(&mut self) {
            self.keep = true;
        }
    }

    impl Drop for StagedArtifact {
        fn drop(&mut self) {
            if !self.keep {
                let _ = fs::remove_dir_all(&self.dir);
            }
        }
    }

    #[derive(Debug, Clone, PartialEq, Eq)]
    pub(crate) struct StageError {
        pub code: &'static str,
        pub message: String,
    }

    impl StageError {
        fn new(code: &'static str, message: impl Into<String>) -> Self {
            Self {
                code,
                message: message.into(),
            }
        }
    }

    static RANDOM_COUNTER: AtomicU64 = AtomicU64::new(0);

    fn random_token() -> String {
        let mut bytes = [0u8; 16];
        #[cfg_attr(not(unix), allow(unused_mut))]
        let mut filled = false;

        #[cfg(unix)]
        {
            if let Ok(mut urandom) = File::open("/dev/urandom") {
                if urandom.read_exact(&mut bytes).is_ok() {
                    filled = true;
                }
            }
        }

        if !filled {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|duration| duration.as_nanos())
                .unwrap_or(0);
            let counter = RANDOM_COUNTER.fetch_add(1, Ordering::Relaxed) as u128;
            let stack_value = 0u8;
            let address = &stack_value as *const u8 as usize as u128;
            let mixed = nanos ^ ((std::process::id() as u128) << 64) ^ (counter << 32) ^ address;
            bytes.copy_from_slice(&mixed.to_le_bytes());
        }

        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
    }

    #[cfg(unix)]
    fn create_private_dir(path: &Path) -> io::Result<()> {
        use std::os::unix::fs::DirBuilderExt;
        fs::DirBuilder::new().mode(0o700).create(path)
    }

    #[cfg(not(unix))]
    fn create_private_dir(path: &Path) -> io::Result<()> {
        fs::create_dir(path)
    }

    /// 在指定父目录创建带随机后缀的私有目录（Unix 权限 0700）。
    pub(crate) fn create_private_temp_dir(parent: &Path, prefix: &str) -> io::Result<PathBuf> {
        for _ in 0..32 {
            let name = format!("{prefix}-{}-{}", std::process::id(), random_token());
            let path = parent.join(name);
            match create_private_dir(&path) {
                Ok(()) => return Ok(path),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(error),
            }
        }
        Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            "无法创建唯一的临时目录",
        ))
    }

    /// 校验更新包路径与文件属性，并流式复制到应用私有随机暂存目录。
    pub(crate) fn stage_private_artifact(
        artifact_path: &str,
        copy_name: &str,
    ) -> Result<StagedArtifact, StageError> {
        if artifact_path.is_empty() || !Path::new(artifact_path).is_absolute() {
            return Err(StageError::new(
                "INVALID_ARGUMENT",
                "更新包路径必须为绝对路径",
            ));
        }

        let source_path = Path::new(artifact_path);
        let link_meta = fs::symlink_metadata(source_path).map_err(|error| {
            StageError::new(
                "ARTIFACT_UNREADABLE",
                format!("无法读取更新包 {}：{error}", source_path.display()),
            )
        })?;
        if !link_meta.file_type().is_file() {
            return Err(StageError::new(
                "ARTIFACT_NOT_REGULAR_FILE",
                "更新包不是普通文件",
            ));
        }
        if link_meta.len() > verify::MAX_ARTIFACT_BYTES {
            return Err(StageError::new(
                "ARTIFACT_TOO_LARGE",
                "更新包超过 512 MiB 上限",
            ));
        }

        let mut source = File::open(source_path).map_err(|error| {
            StageError::new(
                "ARTIFACT_UNREADABLE",
                format!("无法读取更新包 {}：{error}", source_path.display()),
            )
        })?;
        let file_meta = source.metadata().map_err(|error| {
            StageError::new(
                "ARTIFACT_UNREADABLE",
                format!("无法读取更新包元数据：{error}"),
            )
        })?;
        if !file_meta.is_file() {
            return Err(StageError::new(
                "ARTIFACT_NOT_REGULAR_FILE",
                "更新包不是普通文件",
            ));
        }
        if file_meta.len() > verify::MAX_ARTIFACT_BYTES {
            return Err(StageError::new(
                "ARTIFACT_TOO_LARGE",
                "更新包超过 512 MiB 上限",
            ));
        }

        let temp_root = std::env::temp_dir();
        let dir = create_private_temp_dir(&temp_root, "slimmusic-update").map_err(|error| {
            StageError::new("IO_ERROR", format!("无法创建私有暂存目录：{error}"))
        })?;
        let dest_path = dir.join(copy_name);
        let mut staged = StagedArtifact {
            dir,
            path: dest_path.clone(),
            keep: false,
        };

        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut output = options.open(&dest_path).map_err(|error| {
            StageError::new(
                "IO_ERROR",
                format!("无法创建暂存副本 {}：{error}", dest_path.display()),
            )
        })?;

        let mut buffer = [0u8; 64 * 1024];
        let mut copied = 0u64;
        loop {
            match source.read(&mut buffer) {
                Ok(0) => break,
                Ok(read) => {
                    copied = copied.checked_add(read as u64).ok_or_else(|| {
                        StageError::new("ARTIFACT_TOO_LARGE", "更新包超过 512 MiB 上限")
                    })?;
                    if copied > verify::MAX_ARTIFACT_BYTES {
                        return Err(StageError::new(
                            "ARTIFACT_TOO_LARGE",
                            "更新包超过 512 MiB 上限",
                        ));
                    }
                    output.write_all(&buffer[..read]).map_err(|error| {
                        StageError::new(
                            "IO_ERROR",
                            format!("写入暂存副本 {} 失败：{error}", dest_path.display()),
                        )
                    })?;
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                Err(error) => {
                    return Err(StageError::new(
                        "ARTIFACT_UNREADABLE",
                        format!("读取更新包失败：{error}"),
                    ));
                }
            }
        }

        staged.path = dest_path;
        Ok(staged)
    }
}

#[cfg(test)]
mod tests {
    use super::staging::stage_private_artifact;
    use super::*;
    use std::fs::{self, File};
    use tempfile::tempdir;

    #[test]
    fn stages_private_copy_and_removes_it_on_drop() {
        let dir = tempdir().unwrap();
        let source = dir.path().join("update.exe");
        fs::write(&source, b"installer-bytes").unwrap();

        let staged = stage_private_artifact(source.to_str().unwrap(), "installer.exe").unwrap();
        let staged_dir = staged.dir.clone();
        let staged_file = staged.path.clone();
        assert_eq!(fs::read(&staged_file).unwrap(), b"installer-bytes");
        assert!(staged_file.starts_with(&staged_dir));
        assert_eq!(staged_file.file_name().unwrap(), "installer.exe");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&staged_dir).unwrap().permissions().mode() & 0o777,
                0o700
            );
            assert_eq!(
                fs::metadata(&staged_file).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        drop(staged);
        assert!(!staged_dir.exists());

        let mut kept = stage_private_artifact(source.to_str().unwrap(), "installer.exe").unwrap();
        let kept_dir = kept.dir.clone();
        kept.keep_for_installer();
        drop(kept);
        assert!(kept_dir.exists());
        fs::remove_dir_all(kept_dir).unwrap();
    }

    #[test]
    fn rejects_invalid_artifact_inputs_before_copying() {
        let dir = tempdir().unwrap();
        let source = dir.path().join("update.exe");
        fs::write(&source, b"bytes").unwrap();

        let error = stage_private_artifact("relative/update.exe", "installer.exe").unwrap_err();
        assert_eq!(error.code, "INVALID_ARGUMENT");

        let error = stage_private_artifact("", "installer.exe").unwrap_err();
        assert_eq!(error.code, "INVALID_ARGUMENT");

        let error =
            stage_private_artifact(dir.path().to_str().unwrap(), "installer.exe").unwrap_err();
        assert_eq!(error.code, "ARTIFACT_NOT_REGULAR_FILE");

        let missing = dir.path().join("missing.exe");
        let error = stage_private_artifact(missing.to_str().unwrap(), "installer.exe").unwrap_err();
        assert_eq!(error.code, "ARTIFACT_UNREADABLE");

        let huge = dir.path().join("huge.exe");
        let file = File::create(&huge).unwrap();
        file.set_len(verify::MAX_ARTIFACT_BYTES + 1).unwrap();
        drop(file);
        let error = stage_private_artifact(huge.to_str().unwrap(), "installer.exe").unwrap_err();
        assert_eq!(error.code, "ARTIFACT_TOO_LARGE");

        #[cfg(unix)]
        {
            let link = dir.path().join("link.exe");
            std::os::unix::fs::symlink(&source, &link).unwrap();
            let error =
                stage_private_artifact(link.to_str().unwrap(), "installer.exe").unwrap_err();
            assert_eq!(error.code, "ARTIFACT_NOT_REGULAR_FILE");
        }
    }

    #[test]
    fn unsupported_platform_reports_stable_codes() {
        if cfg!(any(target_os = "macos", target_os = "windows")) {
            return;
        }
        let preflight = desktop_update_preflight();
        assert!(!preflight.ok);
        assert_eq!(preflight.code, "UNSUPPORTED_PLATFORM");

        let install = desktop_update_install("", "", "");
        assert!(!install.ok);
        assert!(!install.quit_now);
        assert_eq!(install.code, "UNSUPPORTED_PLATFORM");
    }
}
