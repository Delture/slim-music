use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use minisign_verify::{PublicKey, Signature};
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::Path;

/// 内嵌的 Tauri 更新公钥（与 v0.13.7 保持一致，内容为 Base64 编码的 minisign 公钥文本）。
pub const EMBEDDED_PUBLIC_KEY_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IDUyODY2ODBBNkM3OENFMEYKUldRUHpuaHNDbWlHVW1EYUdBdENoUHZiQlBLWmpJVDRidEtxeEUzWEp2QVBTTFlpeC9vakpNYTQK";

/// 更新包大小上限：512 MiB。
pub const MAX_ARTIFACT_BYTES: u64 = 512 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VerifyError {
    pub code: &'static str,
    pub message: String,
}

impl VerifyError {
    fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    fn invalid_signature() -> Self {
        Self::new("SIGNATURE_INVALID", "更新签名校验失败")
    }
}

/// 规范化版本号：去掉首尾空白及最多一个前导 `v` / `V`；结果为空时返回 `None`。
pub(crate) fn normalize_version(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let without_prefix = trimmed
        .strip_prefix('v')
        .or_else(|| trimmed.strip_prefix('V'))
        .unwrap_or(trimmed);
    if without_prefix.is_empty() {
        None
    } else {
        Some(without_prefix.to_owned())
    }
}

/// 从已通过密码学验签的 trusted comment 中提取版本号。
///
/// trusted comment 以空白（制表符或空格）分隔，版本字段形如 `version:1.2.3`。
fn signed_version_from_trusted_comment(trusted_comment: &str) -> Option<&str> {
    let raw = trusted_comment
        .split_whitespace()
        .find_map(|token| token.strip_prefix("version:"))?;
    let normalized = raw
        .strip_prefix('v')
        .or_else(|| raw.strip_prefix('V'))
        .unwrap_or(raw);
    if normalized.is_empty() {
        None
    } else {
        Some(normalized)
    }
}

fn decode_base64_text(encoded: &str) -> Option<String> {
    let bytes = STANDARD.decode(encoded.trim().as_bytes()).ok()?;
    String::from_utf8(bytes).ok()
}

fn verify_artifact_stream(
    file: &mut File,
    public_key: &PublicKey,
    signature: &Signature,
) -> Result<(), VerifyError> {
    let mut verifier = public_key
        .verify_stream(signature)
        .map_err(|_| VerifyError::invalid_signature())?;

    let mut buffer = [0u8; 64 * 1024];
    loop {
        match file.read(&mut buffer) {
            Ok(0) => break,
            Ok(read) => verifier.update(&buffer[..read]),
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => {
                return Err(VerifyError::new(
                    "ARTIFACT_UNREADABLE",
                    format!("读取更新包失败：{error}"),
                ));
            }
        }
    }

    verifier
        .finalize()
        .map_err(|_| VerifyError::invalid_signature())
}

/// 使用指定公钥校验更新包的 minisign 签名与版本绑定。
///
/// `signature` 为 Base64 编码的 minisign 签名文本，`pubkey_b64` 为 Base64 编码的
/// minisign 公钥文本，均与 Tauri 更新清单中的格式一致。
pub fn verify_file_signature_with_pubkey<P: AsRef<Path>>(
    path: P,
    signature: &str,
    expected_version: &str,
    pubkey_b64: &str,
) -> Result<(), VerifyError> {
    let expected_version = normalize_version(expected_version)
        .ok_or_else(|| VerifyError::new("INVALID_ARGUMENT", "目标版本不能为空"))?;

    let signature_b64 = signature.trim();
    if signature_b64.is_empty() {
        return Err(VerifyError::new("SIGNATURE_MISSING", "缺少更新签名"));
    }

    let path = path.as_ref();
    let link_meta = fs::symlink_metadata(path).map_err(|error| {
        VerifyError::new(
            "ARTIFACT_UNREADABLE",
            format!("无法读取更新包 {}：{error}", path.display()),
        )
    })?;
    if !link_meta.file_type().is_file() {
        return Err(VerifyError::new(
            "ARTIFACT_NOT_REGULAR_FILE",
            "更新包不是普通文件",
        ));
    }
    if link_meta.len() > MAX_ARTIFACT_BYTES {
        return Err(VerifyError::new(
            "ARTIFACT_TOO_LARGE",
            "更新包超过 512 MiB 上限",
        ));
    }

    let mut file = File::open(path).map_err(|error| {
        VerifyError::new(
            "ARTIFACT_UNREADABLE",
            format!("无法读取更新包 {}：{error}", path.display()),
        )
    })?;
    let file_meta = file.metadata().map_err(|error| {
        VerifyError::new(
            "ARTIFACT_UNREADABLE",
            format!("无法读取更新包元数据：{error}"),
        )
    })?;
    if !file_meta.is_file() {
        return Err(VerifyError::new(
            "ARTIFACT_NOT_REGULAR_FILE",
            "更新包不是普通文件",
        ));
    }
    if file_meta.len() > MAX_ARTIFACT_BYTES {
        return Err(VerifyError::new(
            "ARTIFACT_TOO_LARGE",
            "更新包超过 512 MiB 上限",
        ));
    }

    let pubkey_text = decode_base64_text(pubkey_b64).ok_or_else(VerifyError::invalid_signature)?;
    let public_key =
        PublicKey::decode(&pubkey_text).map_err(|_| VerifyError::invalid_signature())?;

    let signature_text =
        decode_base64_text(signature_b64).ok_or_else(VerifyError::invalid_signature)?;
    let signature_value =
        Signature::decode(&signature_text).map_err(|_| VerifyError::invalid_signature())?;

    // verify_stream 只接受 prehashed 签名（签名行以 RU 开头），legacy 签名会被拒绝。
    verify_artifact_stream(&mut file, &public_key, &signature_value)?;

    // 仅在密码学验签通过后，才信任 trusted comment 中的版本字段。
    let signed_version = signed_version_from_trusted_comment(signature_value.trusted_comment())
        .ok_or_else(|| VerifyError::new("SIGNATURE_VERSION_MISSING", "更新签名未绑定版本号"))?;
    if signed_version != expected_version {
        return Err(VerifyError::new(
            "SIGNATURE_VERSION_MISMATCH",
            format!("更新签名版本不匹配：签名为 {signed_version}，预期为 {expected_version}"),
        ));
    }

    Ok(())
}

/// 使用内嵌公钥校验更新包签名与版本绑定。
pub fn verify_file_signature<P: AsRef<Path>>(
    path: P,
    signature: &str,
    expected_version: &str,
) -> Result<(), VerifyError> {
    verify_file_signature_with_pubkey(path, signature, expected_version, EMBEDDED_PUBLIC_KEY_B64)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use tempfile::tempdir;

    const TEST_PAYLOAD: &[u8] = b"slim-music synthetic update artifact v1\n";

    const TEST_PUBKEY_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IEIxQ0REMEFFNDAzMDc5OEQKUldTTmVUQkFydEROc1hNZ3ZKazdwck01Z2RjOXlGbk5rcGVxRUFIVkNqQWYyblV6Y3ZCcTd2NXcK";
    const TEST_SIG_VERSION_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVTTmVUQkFydEROc1FkRXRSbmRVZ0ljOWZrWUppRlpwcjNEbkdlcGY1SDhJR2lGMW5na2MrRkdFVzU1QjJhSFcxdVplMXF0ZkJtMlNHRmZZWHpZUFJVNit6OTlWNGJzRHdNPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk4NzM2NzM2CWZpbGU6cGF5bG9hZC5iaW4JdmVyc2lvbjowLjE0LjAKL2tkSjhrcVJ1REs0U3BPM0pDK0NERmoxMTJYWjVGMWJ1VHpQMXJQaE9vaUo4U3JvVktwdUF3THZxdm1jbjhNYzJwV0p6eGR0eXJQM3BvcUFld2x2Qmc9PQo=";
    const TEST_SIG_V_VERSION_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVTTmVUQkFydEROc1NOUFI2YlJCZndFNnBtbUhBUkNKUHkvdVNCN0FPaG1tWHJoeFYySTJxeEJYNFZZekxMWjBubTgwelBDUm1wYUJwNmlqOE5xV1crTi9mbkdqSFVxS3dvPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk4NzM2NzM2CWZpbGU6cGF5bG9hZC5iaW4JdmVyc2lvbjp2MC4xNC4wCk5oeGpsQ1VWeC8xTVJPcFpMdllpYUcrNjluZHNpM3h3ZDk1YUhqSTFtM0x5Z0d5MXdRcmFvLzluSjIyV0RhZnY2RWFBeW5qSHhXVWRQUzBIL09tM0NBPT0K";
    const TEST_SIG_NO_VERSION_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVTTmVUQkFydEROc2ZnNWpKZ2dHa3cvTEwrTU9ZWk8vb0lWWk51bWxjZVZKTzNvVHNqeDM1OWh4WE95WXZ1MW45K2E0OGFWWkp4ZUZWLzNhM002d2c2R05Mc2FJWFhsS2dzPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk4NzM2NzMwCWZpbGU6cGF5bG9hZC5iaW4Kb2dkZUZCNyswbDVSa2tWY2JEUUVmMWxnTFk5blRXUkN5Z2hJTGd5R1VSamNVWjI0bkk1U1NmSVRWdGNmTnVlenllbUh3SmVwbHhSVnRaU0M5UWFoQ0E9PQo=";
    const TEST_WRONG_KEY_SIG_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIHRhdXJpIHNlY3JldCBrZXkKUlVRU2ZxU0lHWERKN0RKNnFoTVlhSGhJbzl0ZUZpVlgvaTBZNDh0cEV0ZTNBZU52V3FsUlVmOGxONkdkTnF6WmhjVTRlbVQ0L3FaakU3Z3JUTklrSjRET3BKRFFuNzcwaEE0PQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNzk4NzM2NzM2CWZpbGU6cGF5bG9hZC5iaW4JdmVyc2lvbjowLjE0LjAKNDY3b0M0a0xQOVBxT2ozZHVTOEw1RjE0UDNtN1VYakc5a3FzOXk2K0ZWckx4SEVUSHY1eE05KzY2dmRwTzhycS9KbjhTVCtMM2Z3bklzV055R1gvQWc9PQo=";

    // minisign-verify 官方测试向量：使用 raw Ed25519（legacy）与 prehashed 两种签名。
    const DOC_PUBKEY_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXkgRTc2MjBGMTg0MkI0RTgxRgpSV1FmNkxSQ0dBOWk1M21sWWVjTzRJelQ1MVRHUHB2V3VjTlNDaDFDQk0wUVRhTG43M1k3R0ZPMwo=";
    const DOC_PREHASHED_NO_VERSION_SIG_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIG1pbmlzaWduIHNlY3JldCBrZXkKUlVRZjZMUkNHQTlpNTU5cjNnN1YxcU55SkRBcEdpcDhNZnFjYWRJZ1Q5Q3VoVjNFTWhIb04xbUdUa1VpZEYvejdTcmxRZ1hkeThvZmpiN2JOSkp5bERPb2NyQ284S0x6WndvPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNTU2MTkzMzM1CWZpbGU6dGVzdAp5L3JVdzJ5OC9oT1VZalpVNzFlSHAvV28xS1o0MGZHeTJWSkVEbDM0WE1KTStUWDQ4U3MvMTd1M0l2SWZiVlIxRmtaWlNOQ2lzUWJ1UVkrYkh3aEVCZz09Cg==";
    const DOC_LEGACY_SIG_B64: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IHNpZ25hdHVyZSBmcm9tIG1pbmlzaWduIHNlY3JldCBrZXkKUldRZjZMUkNHQTlpNTlTTE9GeHo2Tnh2QVNYREplUnR1VHlrd1FlcGJERUd0ODdpZzFCTnBXYVZXdU5ybTczWWlJaUpicTcxV2krZFA5ZUtMOE9DMzUxdndJYXNTU2JYeHdBPQp0cnVzdGVkIGNvbW1lbnQ6IHRpbWVzdGFtcDoxNTU1Nzc5OTY2CWZpbGU6dGVzdApRdEtNWFd5WWN3ZHBaQWxQRjd0RTJFTkprUmQxdWp2S2psajFtOVJ0SFRCblpQYTVXS1U1dVdSczVHb1A1TS9WcUU4MVFGdU1LSTVrL1NmTlFVYU9BQT09Cg==";

    fn write_payload(dir: &tempfile::TempDir, contents: &[u8]) -> std::path::PathBuf {
        let path = dir.path().join("update.bin");
        let mut file = File::create(&path).unwrap();
        file.write_all(contents).unwrap();
        path
    }

    #[test]
    fn accepts_valid_signature_and_normalizes_expected_version() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        assert_eq!(
            verify_file_signature_with_pubkey(
                &path,
                TEST_SIG_VERSION_B64,
                "0.14.0",
                TEST_PUBKEY_B64
            ),
            Ok(())
        );
        assert_eq!(
            verify_file_signature_with_pubkey(
                &path,
                &format!("  {TEST_SIG_VERSION_B64}\n"),
                "  v0.14.0 \t",
                TEST_PUBKEY_B64
            ),
            Ok(())
        );
        assert_eq!(
            verify_file_signature_with_pubkey(
                &path,
                TEST_SIG_VERSION_B64,
                "V0.14.0",
                TEST_PUBKEY_B64
            ),
            Ok(())
        );
    }

    #[test]
    fn accepts_signed_version_with_leading_v() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        assert_eq!(
            verify_file_signature_with_pubkey(
                &path,
                TEST_SIG_V_VERSION_B64,
                "0.14.0",
                TEST_PUBKEY_B64
            ),
            Ok(())
        );
        assert_eq!(
            verify_file_signature_with_pubkey(
                &path,
                TEST_SIG_V_VERSION_B64,
                "v0.14.0",
                TEST_PUBKEY_B64
            ),
            Ok(())
        );
    }

    #[test]
    fn rejects_tampered_artifact() {
        let dir = tempdir().unwrap();
        let mut tampered = TEST_PAYLOAD.to_vec();
        let last = tampered.len() - 2;
        tampered[last] ^= 0x01;
        let path = write_payload(&dir, &tampered);

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_SIG_VERSION_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_INVALID");
    }

    #[test]
    fn rejects_wrong_public_key() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_WRONG_KEY_SIG_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_INVALID");

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_SIG_VERSION_B64,
            "0.14.0",
            "not-a-valid-pubkey",
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_INVALID");
    }

    #[test]
    fn rejects_missing_signed_version() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_SIG_NO_VERSION_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_VERSION_MISSING");

        let doc_path = write_payload(&dir, b"test");
        let error = verify_file_signature_with_pubkey(
            &doc_path,
            DOC_PREHASHED_NO_VERSION_SIG_B64,
            "1.0.0",
            DOC_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_VERSION_MISSING");
    }

    #[test]
    fn rejects_version_mismatch() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_SIG_VERSION_B64,
            "0.14.1",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_VERSION_MISMATCH");

        let error =
            verify_file_signature_with_pubkey(&path, TEST_SIG_VERSION_B64, "0.14", TEST_PUBKEY_B64)
                .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_VERSION_MISMATCH");
    }

    #[test]
    fn rejects_legacy_non_prehashed_signature() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, b"test");

        let error =
            verify_file_signature_with_pubkey(&path, DOC_LEGACY_SIG_B64, "1.0.0", DOC_PUBKEY_B64)
                .unwrap_err();
        assert_eq!(error.code, "SIGNATURE_INVALID");
    }

    #[test]
    fn rejects_empty_signature_and_empty_expected_version() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        for signature in ["", " \n\t "] {
            let error =
                verify_file_signature_with_pubkey(&path, signature, "0.14.0", TEST_PUBKEY_B64)
                    .unwrap_err();
            assert_eq!(error.code, "SIGNATURE_MISSING");
        }

        for version in ["", "   ", "v", " V "] {
            let error = verify_file_signature_with_pubkey(
                &path,
                TEST_SIG_VERSION_B64,
                version,
                TEST_PUBKEY_B64,
            )
            .unwrap_err();
            assert_eq!(error.code, "INVALID_ARGUMENT");
        }
    }

    #[test]
    fn rejects_oversized_artifact_without_reading_contents() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("huge.bin");
        let file = File::create(&path).unwrap();
        file.set_len(MAX_ARTIFACT_BYTES + 1).unwrap();
        drop(file);

        let error = verify_file_signature_with_pubkey(
            &path,
            TEST_SIG_VERSION_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "ARTIFACT_TOO_LARGE");
    }

    #[test]
    fn rejects_non_regular_and_missing_artifact() {
        let dir = tempdir().unwrap();
        let directory = dir.path().join("directory");
        fs::create_dir(&directory).unwrap();

        let error = verify_file_signature_with_pubkey(
            &directory,
            TEST_SIG_VERSION_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "ARTIFACT_NOT_REGULAR_FILE");

        let missing = dir.path().join("missing.bin");
        let error = verify_file_signature_with_pubkey(
            &missing,
            TEST_SIG_VERSION_B64,
            "0.14.0",
            TEST_PUBKEY_B64,
        )
        .unwrap_err();
        assert_eq!(error.code, "ARTIFACT_UNREADABLE");

        #[cfg(unix)]
        {
            let target = write_payload(&dir, TEST_PAYLOAD);
            let link = dir.path().join("link.bin");
            std::os::unix::fs::symlink(&target, &link).unwrap();
            let error = verify_file_signature_with_pubkey(
                &link,
                TEST_SIG_VERSION_B64,
                "0.14.0",
                TEST_PUBKEY_B64,
            )
            .unwrap_err();
            assert_eq!(error.code, "ARTIFACT_NOT_REGULAR_FILE");
        }
    }

    #[test]
    fn rejects_malformed_signature_encoding() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);

        for signature in ["!!!not-base64!!!", "bm90IGEgc2lnbmF0dXJl"] {
            let error =
                verify_file_signature_with_pubkey(&path, signature, "0.14.0", TEST_PUBKEY_B64)
                    .unwrap_err();
            assert_eq!(error.code, "SIGNATURE_INVALID");
        }
    }

    #[test]
    fn parses_version_token_from_whitespace_separated_trusted_comment() {
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1\tfile:a.bin\tversion:1.2.3"),
            Some("1.2.3")
        );
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1 file:a.bin version:v1.2.3"),
            Some("1.2.3")
        );
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1\tfile:a.bin\tversion:V2.0.0"),
            Some("2.0.0")
        );
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1\tfile:a.bin"),
            None
        );
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1\tversion:\tfile:a.bin"),
            None
        );
        assert_eq!(
            signed_version_from_trusted_comment("timestamp:1\tversion:v"),
            None
        );
    }

    #[test]
    fn embedded_public_key_is_valid_minisign_key_text() {
        let decoded = decode_base64_text(EMBEDDED_PUBLIC_KEY_B64).unwrap();
        assert!(PublicKey::decode(&decoded).is_ok());
    }

    #[test]
    fn default_verification_uses_embedded_public_key() {
        let dir = tempdir().unwrap();
        let path = write_payload(&dir, TEST_PAYLOAD);
        let error = verify_file_signature(&path, TEST_SIG_VERSION_B64, "0.14.0").unwrap_err();
        assert_eq!(error.code, "SIGNATURE_INVALID");
    }
}
