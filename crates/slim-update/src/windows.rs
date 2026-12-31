use std::path::Path;

#[cfg(target_os = "windows")]
use crate::staging::stage_private_artifact;
#[cfg(target_os = "windows")]
use crate::{
    install_result, preflight_result, verify::verify_file_signature, UpdateInstallResult,
    UpdatePreflightResult,
};

#[cfg(target_os = "windows")]
const UNINSTALL_KEY: &str =
    r"Software\Microsoft\Windows\CurrentVersion\Uninstall\dev.slimmusic.app";

fn normalize_windows_path(raw: &str) -> Option<String> {
    let mut path = raw.replace('/', "\\");
    if let Some(rest) = path.strip_prefix("\\\\?\\UNC\\") {
        path = format!("\\\\{rest}");
    } else if let Some(rest) = path.strip_prefix("\\\\?\\") {
        path = rest.to_owned();
    }
    while path.ends_with('\\') {
        path.pop();
    }
    if path.is_empty() {
        None
    } else {
        Some(path.to_lowercase())
    }
}

/// 判断当前可执行文件目录是否与卸载登记表里的受管安装目录一致。
///
/// 比较前会去掉可选的 `\\?\` 前缀、把 `/` 统一为 `\`、去掉尾部斜杠，并按 Windows 习惯做大小写不敏感比较。
pub fn is_managed_install_dir(exe_dir: &Path, install_location: Option<&str>) -> bool {
    let Some(install_location) = install_location else {
        return false;
    };
    let Some(install_dir) = normalize_windows_path(install_location) else {
        return false;
    };
    let exe_text = exe_dir.to_string_lossy();
    let Some(exe_dir) = normalize_windows_path(&exe_text) else {
        return false;
    };
    install_dir == exe_dir
}

#[cfg(target_os = "windows")]
fn read_install_location() -> Result<Option<String>, String> {
    use winreg::enums::{HKEY_CURRENT_USER, KEY_READ};
    use winreg::RegKey;

    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let key = match hkcu.open_subkey_with_flags(UNINSTALL_KEY, KEY_READ) {
        Ok(key) => key,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(format!("读取卸载登记信息失败：{error}")),
    };
    match key.get_value::<String, _>("InstallLocation") {
        Ok(value) => Ok(Some(value)),
        Err(error)
            if error.kind() == std::io::ErrorKind::NotFound
                || error.kind() == std::io::ErrorKind::InvalidData =>
        {
            Ok(None)
        }
        Err(error) => Err(format!("读取 InstallLocation 失败：{error}")),
    }
}

/// `Ok(Some(dir))` 表示受管安装；`Ok(None)` 表示便携版或未登记；`Err` 表示内部错误。
#[cfg(target_os = "windows")]
fn managed_install_dir() -> Result<Option<std::path::PathBuf>, String> {
    let exe =
        std::env::current_exe().map_err(|error| format!("无法获取当前可执行文件路径：{error}"))?;
    let exe_dir = exe
        .parent()
        .ok_or_else(|| "当前可执行文件没有所在目录".to_owned())?;
    let install_location = read_install_location()?;
    if is_managed_install_dir(exe_dir, install_location.as_deref()) {
        Ok(Some(exe_dir.to_path_buf()))
    } else {
        Ok(None)
    }
}

#[cfg(target_os = "windows")]
pub(crate) fn desktop_update_preflight() -> UpdatePreflightResult {
    match managed_install_dir() {
        Ok(Some(_)) => preflight_result(true, "OK", "当前为受管安装，可执行应用内更新"),
        Ok(None) => preflight_result(
            false,
            "WINDOWS_PORTABLE",
            "当前为便携版或安装目录未登记，无法执行应用内自动更新",
        ),
        Err(message) => preflight_result(false, "INTERNAL_ERROR", message),
    }
}

#[cfg(target_os = "windows")]
pub(crate) fn desktop_update_install(
    artifact_path: &str,
    signature: &str,
    expected_version: &str,
) -> UpdateInstallResult {
    if artifact_path.is_empty() || !Path::new(artifact_path).is_absolute() {
        return install_result(false, false, "INVALID_ARGUMENT", "更新包路径必须为绝对路径");
    }

    match managed_install_dir() {
        Ok(Some(_)) => {}
        Ok(None) => {
            return install_result(
                false,
                false,
                "WINDOWS_PORTABLE",
                "当前为便携版或安装目录未登记，无法执行应用内自动更新",
            );
        }
        Err(message) => return install_result(false, false, "INTERNAL_ERROR", message),
    }

    let mut staged = match stage_private_artifact(artifact_path, "installer.exe") {
        Ok(staged) => staged,
        Err(error) => return install_result(false, false, error.code, error.message),
    };

    if let Err(error) = verify_file_signature(&staged.path, signature, expected_version) {
        return install_result(false, false, error.code, error.message);
    }

    let mut command = std::process::Command::new(&staged.path);
    command
        .arg("/S")
        .arg("/UPDATE")
        .arg("/R")
        .arg(format!("/WAITPID={}", std::process::id()));
    command.current_dir(&staged.dir);

    match command.spawn() {
        Ok(_child) => {
            staged.keep_for_installer();
            install_result(
                true,
                true,
                "WINDOWS_INSTALLER_STARTED",
                "更新安装程序已启动，将等待当前应用退出后继续安装",
            )
        }
        Err(error) => install_result(
            false,
            false,
            "WINDOWS_INSTALLER_LAUNCH_FAILED",
            format!("无法启动更新安装程序：{error}"),
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_managed_install_dir_with_case_slash_and_prefix_normalization() {
        let exe_dir = Path::new(r"C:\Program Files\SlimMusic");

        assert!(is_managed_install_dir(
            exe_dir,
            Some(r"c:\program files\slimmusic\")
        ));
        assert!(is_managed_install_dir(
            exe_dir,
            Some(r"\\?\C:\Program Files\SlimMusic")
        ));
        assert!(is_managed_install_dir(
            exe_dir,
            Some(r"C:/Program Files/SlimMusic/")
        ));
        assert!(is_managed_install_dir(
            Path::new(r"\\?\c:\program files\slimmusic\"),
            Some(r"C:\PROGRAM FILES\SLIMMUSIC")
        ));
        assert!(is_managed_install_dir(
            Path::new(r"\\server\share\SlimMusic"),
            Some(r"\\?\UNC\server\share\slimmusic\")
        ));
    }

    #[test]
    fn rejects_portable_or_mismatched_install_dir() {
        let exe_dir = Path::new(r"C:\Users\me\Downloads\SlimMusic");

        assert!(!is_managed_install_dir(exe_dir, None));
        assert!(!is_managed_install_dir(exe_dir, Some("")));
        assert!(!is_managed_install_dir(
            exe_dir,
            Some(r"C:\Users\me\AppData\Local\SlimMusic")
        ));
        assert!(!is_managed_install_dir(
            exe_dir,
            Some(r"C:\Users\me\Downloads\SlimMusic2")
        ));
        assert!(!is_managed_install_dir(
            Path::new(r"C:\Program Files\SlimMusic"),
            Some(r"D:\Program Files\SlimMusic")
        ));
    }
}
