use crate::archive::{extract_app_archive, swap_app_bundle};
use crate::staging::{create_private_temp_dir, stage_private_artifact};
use crate::verify::{normalize_version, verify_file_signature};
use crate::{install_result, preflight_result, UpdateInstallResult, UpdatePreflightResult};
use plist::Dictionary;
use std::ffi::CString;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

const BUNDLE_IDENTIFIER: &str = "dev.slimmusic.app";

struct MacFailure {
    code: &'static str,
    message: String,
}

impl MacFailure {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

struct CleanupDir(PathBuf);

impl Drop for CleanupDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn read_plist_dictionary(path: &Path) -> Result<Dictionary, String> {
    let value = plist::Value::from_file(path)
        .map_err(|error| format!("读取应用信息文件 {} 失败：{error}", path.display()))?;
    value
        .into_dictionary()
        .ok_or_else(|| "应用 Info.plist 根节点不是字典".to_owned())
}

fn dictionary_string(dictionary: &Dictionary, key: &str) -> Option<String> {
    dictionary
        .get(key)
        .and_then(|value| value.as_string())
        .map(ToOwned::to_owned)
}

fn locate_app_bundle(executable: &Path) -> Option<PathBuf> {
    let mut current = executable.parent()?;
    loop {
        let is_app_directory =
            current.extension().and_then(|ext| ext.to_str()) == Some("app") && current.is_dir();
        if is_app_directory {
            let info_plist = current.join("Contents").join("Info.plist");
            if info_plist.is_file() {
                return Some(current.to_path_buf());
            }
        }
        current = current.parent()?;
    }
}

fn validate_installed_bundle(app: &Path) -> Result<(), MacFailure> {
    let info_plist = app.join("Contents").join("Info.plist");
    let dictionary = read_plist_dictionary(&info_plist)
        .map_err(|message| MacFailure::new("MACOS_BUNDLE_INVALID", message))?;
    match dictionary_string(&dictionary, "CFBundleIdentifier").as_deref() {
        Some(BUNDLE_IDENTIFIER) => Ok(()),
        _ => Err(MacFailure::new(
            "MACOS_BUNDLE_INVALID",
            "应用包 CFBundleIdentifier 不是 dev.slimmusic.app",
        )),
    }
}

fn ensure_volume_writable(app: &Path) -> Result<(), MacFailure> {
    let path_c = CString::new(app.as_os_str().as_bytes())
        .map_err(|_| MacFailure::new("INTERNAL_ERROR", "应用路径包含 NUL 字节"))?;
    let mut stats = std::mem::MaybeUninit::<libc::statfs>::uninit();
    let result = unsafe { libc::statfs(path_c.as_ptr(), stats.as_mut_ptr()) };
    if result != 0 {
        let error = std::io::Error::last_os_error();
        return Err(MacFailure::new(
            "INTERNAL_ERROR",
            format!("无法读取应用所在卷状态：{error}"),
        ));
    }
    let stats = unsafe { stats.assume_init() };
    if (stats.f_flags & (libc::MNT_RDONLY as u32)) != 0 {
        return Err(MacFailure::new(
            "MACOS_READ_ONLY",
            "应用所在卷为只读，无法安装更新",
        ));
    }
    Ok(())
}

fn probe_parent_writable(parent: &Path) -> Result<(), MacFailure> {
    let probe = create_private_temp_dir(parent, ".slimmusic-update-probe").map_err(|error| {
        MacFailure::new("MACOS_NOT_WRITABLE", format!("应用所在目录不可写：{error}"))
    })?;
    if let Err(error) = fs::remove_dir(&probe) {
        let _ = fs::remove_dir(&probe);
        return Err(MacFailure::new(
            "MACOS_NOT_WRITABLE",
            format!("应用所在目录无法删除探针目录：{error}"),
        ));
    }
    Ok(())
}

fn inspect_install_environment() -> Result<PathBuf, MacFailure> {
    let executable = std::env::current_exe().map_err(|error| {
        MacFailure::new(
            "INTERNAL_ERROR",
            format!("无法获取当前可执行文件路径：{error}"),
        )
    })?;
    let executable = fs::canonicalize(&executable).map_err(|error| {
        MacFailure::new(
            "MACOS_BUNDLE_INVALID",
            format!("无法规范化当前可执行文件路径：{error}"),
        )
    })?;
    let app = locate_app_bundle(&executable).ok_or_else(|| {
        MacFailure::new(
            "MACOS_BUNDLE_INVALID",
            "未找到包含 Contents/Info.plist 的 .app 应用包",
        )
    })?;
    validate_installed_bundle(&app)?;

    if app.to_string_lossy().contains("AppTranslocation")
        || executable.to_string_lossy().contains("AppTranslocation")
    {
        return Err(MacFailure::new(
            "MACOS_APP_TRANSLOCATED",
            "应用正在从 App Translocation 路径运行，请先将应用移动到“应用程序”目录",
        ));
    }

    ensure_volume_writable(&app)?;
    let parent = app
        .parent()
        .ok_or_else(|| MacFailure::new("MACOS_BUNDLE_INVALID", "应用包没有父目录"))?;
    probe_parent_writable(parent)?;
    Ok(app)
}

fn validate_new_bundle(app: &Path, expected_version: &str) -> Result<(), MacFailure> {
    let root_meta = fs::symlink_metadata(app).map_err(|error| {
        MacFailure::new(
            "NEW_BUNDLE_INVALID",
            format!("无法读取新版本应用包：{error}"),
        )
    })?;
    if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            "新版本 SlimMusic.app 不是目录",
        ));
    }

    let info_plist = app.join("Contents").join("Info.plist");
    let dictionary = read_plist_dictionary(&info_plist)
        .map_err(|message| MacFailure::new("NEW_BUNDLE_INVALID", message))?;

    if dictionary_string(&dictionary, "CFBundleIdentifier").as_deref() != Some(BUNDLE_IDENTIFIER) {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            "新版本应用包 CFBundleIdentifier 不是 dev.slimmusic.app",
        ));
    }
    let bundle_version =
        dictionary_string(&dictionary, "CFBundleShortVersionString").ok_or_else(|| {
            MacFailure::new(
                "NEW_BUNDLE_INVALID",
                "新版本缺少 CFBundleShortVersionString",
            )
        })?;
    if bundle_version != expected_version {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            format!(
                "新版本应用包版本不匹配：Info.plist 为 {bundle_version}，预期为 {expected_version}"
            ),
        ));
    }

    let executable_name = dictionary_string(&dictionary, "CFBundleExecutable")
        .ok_or_else(|| MacFailure::new("NEW_BUNDLE_INVALID", "新版本缺少 CFBundleExecutable"))?;
    if executable_name.is_empty()
        || executable_name == "."
        || executable_name == ".."
        || executable_name.contains('/')
        || executable_name.contains('\\')
    {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            "新版本 CFBundleExecutable 名称无效",
        ));
    }
    let executable_path = app.join("Contents").join("MacOS").join(&executable_name);
    let executable_meta = fs::symlink_metadata(&executable_path).map_err(|error| {
        MacFailure::new(
            "NEW_BUNDLE_INVALID",
            format!("无法读取新版本可执行文件：{error}"),
        )
    })?;
    if executable_meta.file_type().is_symlink() || !executable_meta.is_file() {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            "新版本 CFBundleExecutable 不是普通文件",
        ));
    }
    if executable_meta.permissions().mode() & 0o111 == 0 {
        return Err(MacFailure::new(
            "NEW_BUNDLE_INVALID",
            "新版本主程序没有可执行权限",
        ));
    }

    let codesign_output = Command::new("/usr/bin/codesign")
        .arg("--verify")
        .arg("--deep")
        .arg("--strict")
        .arg(app)
        .output()
        .map_err(|error| {
            MacFailure::new(
                "NEW_BUNDLE_INVALID",
                format!("无法执行 codesign 校验：{error}"),
            )
        })?;
    if !codesign_output.status.success() {
        let stderr = String::from_utf8_lossy(&codesign_output.stderr)
            .trim()
            .to_owned();
        let message = if stderr.is_empty() {
            "新版本应用包 codesign 校验失败".to_owned()
        } else {
            format!("新版本应用包 codesign 校验失败：{stderr}")
        };
        return Err(MacFailure::new("NEW_BUNDLE_INVALID", message));
    }

    Ok(())
}

fn launch_relaunch(target_app: &Path) -> UpdateInstallResult {
    match Command::new("/usr/bin/open")
        .arg("-n")
        .arg(target_app)
        .output()
    {
        Ok(output) if output.status.success() => install_result(
            true,
            true,
            "MACOS_RELAUNCH_STARTED",
            "新版本已安装并已启动重新打开应用",
        ),
        Ok(output) => {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();
            let message = if stderr.is_empty() {
                format!("新版本已安装，但启动应用失败（退出码：{}）", output.status)
            } else {
                format!("新版本已安装，但启动应用失败：{stderr}")
            };
            install_result(true, false, "MACOS_INSTALLED_LAUNCH_FAILED", message)
        }
        Err(error) => install_result(
            true,
            false,
            "MACOS_INSTALLED_LAUNCH_FAILED",
            format!("新版本已安装，但无法执行 open：{error}"),
        ),
    }
}

pub(crate) fn desktop_update_preflight() -> UpdatePreflightResult {
    match inspect_install_environment() {
        Ok(_) => preflight_result(true, "OK", "当前为受管 macOS 应用，可执行应用内更新"),
        Err(failure) => preflight_result(false, failure.code, failure.message),
    }
}

pub(crate) fn desktop_update_install(
    artifact_path: &str,
    signature: &str,
    expected_version: &str,
) -> UpdateInstallResult {
    if artifact_path.is_empty() || !Path::new(artifact_path).is_absolute() {
        return install_result(false, false, "INVALID_ARGUMENT", "更新包路径必须为绝对路径");
    }

    let target_app = match inspect_install_environment() {
        Ok(app) => app,
        Err(failure) => return install_result(false, false, failure.code, failure.message),
    };

    let staged = match stage_private_artifact(artifact_path, "update.app.tar.gz") {
        Ok(staged) => staged,
        Err(error) => return install_result(false, false, error.code, error.message),
    };

    if let Err(error) = verify_file_signature(&staged.path, signature, expected_version) {
        return install_result(false, false, error.code, error.message);
    }
    let expected_version = match normalize_version(expected_version) {
        Some(version) => version,
        None => return install_result(false, false, "INVALID_ARGUMENT", "目标版本不能为空"),
    };

    let parent = match target_app.parent() {
        Some(parent) => parent,
        None => {
            return install_result(false, false, "MACOS_BUNDLE_INVALID", "应用包没有父目录");
        }
    };
    let work_dir = match create_private_temp_dir(parent, ".slimmusic-update-work") {
        Ok(path) => CleanupDir(path),
        Err(error) => {
            return install_result(
                false,
                false,
                "IO_ERROR",
                format!("无法创建更新工作目录：{error}"),
            );
        }
    };
    let extract_root = work_dir.0.join("extract");
    let staged_app = match extract_app_archive(&staged.path, &extract_root) {
        Ok(path) => path,
        Err(error) => return install_result(false, false, error.code, error.message),
    };

    if let Err(failure) = validate_new_bundle(&staged_app, &expected_version) {
        return install_result(false, false, failure.code, failure.message);
    }

    if let Err(error) = swap_app_bundle(&staged_app, &target_app) {
        return install_result(false, false, error.code, error.message);
    }

    // 新版本已经落盘；以下即使启动失败也绝不回滚。
    launch_relaunch(&target_app)
}
