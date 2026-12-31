use slim_update::verify::verify_file_signature;
use std::ffi::OsString;
use std::fs;
use std::path::PathBuf;
use std::process::ExitCode;

const USAGE: &str =
    "用法: verify_update_sig --artifact <path> --signature <sig_file_path> --version <ver>";

fn usage_error(message: &str) -> ExitCode {
    eprintln!("参数错误：{message}");
    eprintln!("{USAGE}");
    ExitCode::from(2)
}

fn main() -> ExitCode {
    let mut arguments = std::env::args_os().skip(1);
    let mut artifact: Option<OsString> = None;
    let mut signature_file: Option<OsString> = None;
    let mut version: Option<String> = None;

    while let Some(argument) = arguments.next() {
        match argument.to_str() {
            Some("--artifact") => {
                if artifact.is_some() {
                    return usage_error("--artifact 重复");
                }
                let Some(value) = arguments.next() else {
                    return usage_error("--artifact 缺少路径");
                };
                artifact = Some(value);
            }
            Some("--signature") => {
                if signature_file.is_some() {
                    return usage_error("--signature 重复");
                }
                let Some(value) = arguments.next() else {
                    return usage_error("--signature 缺少签名文件路径");
                };
                signature_file = Some(value);
            }
            Some("--version") => {
                if version.is_some() {
                    return usage_error("--version 重复");
                }
                let Some(value) = arguments.next() else {
                    return usage_error("--version 缺少版本号");
                };
                match value.into_string() {
                    Ok(value) => version = Some(value),
                    Err(_) => return usage_error("--version 不是有效的 UTF-8 文本"),
                }
            }
            Some("-h") | Some("--help") => {
                println!("{USAGE}");
                return ExitCode::SUCCESS;
            }
            _ => return usage_error("存在未知或非 UTF-8 参数"),
        }
    }

    let Some(artifact) = artifact else {
        return usage_error("缺少 --artifact");
    };
    let Some(signature_file) = signature_file else {
        return usage_error("缺少 --signature");
    };
    let Some(version) = version else {
        return usage_error("缺少 --version");
    };

    let signature_path = PathBuf::from(signature_file);
    let signature_bytes = match fs::read(&signature_path) {
        Ok(bytes) => bytes,
        Err(error) => {
            eprintln!(
                "SIGNATURE_MISSING: 无法读取签名文件 {}：{error}",
                signature_path.display()
            );
            return ExitCode::from(1);
        }
    };
    let signature = match String::from_utf8(signature_bytes) {
        Ok(text) => text,
        Err(_) => {
            eprintln!("SIGNATURE_INVALID: 签名文件不是有效的 UTF-8 文本");
            return ExitCode::from(1);
        }
    };

    match verify_file_signature(PathBuf::from(artifact), &signature, &version) {
        Ok(()) => {
            println!("OK");
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("{}: {}", error.code, error.message);
            ExitCode::from(1)
        }
    }
}
