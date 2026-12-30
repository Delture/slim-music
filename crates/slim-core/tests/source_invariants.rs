//! 安全与结构不变量门禁（继承冻结版 TS `structural_invariants.test.ts` 的 Rust 侧约束）。
//! 只读扫描 `crates/slim-core/src/`，不修改任何源码。

use std::{
    fs,
    path::{Path, PathBuf},
};

fn manifest_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn src_root() -> PathBuf {
    manifest_root().join("src")
}

fn collect_rs_files(dir: &Path, out: &mut Vec<PathBuf>) {
    let mut entries: Vec<PathBuf> = fs::read_dir(dir)
        .unwrap_or_else(|e| panic!("无法读取目录 {}: {e}", dir.display()))
        .map(|e| e.expect("读取目录项失败").path())
        .collect();
    entries.sort();
    for path in entries {
        if path.is_dir() {
            collect_rs_files(&path, out);
        } else if path.extension().and_then(|ext| ext.to_str()) == Some("rs") {
            out.push(path);
        }
    }
}

fn rel_display(path: &Path) -> String {
    let root = manifest_root();
    path.strip_prefix(&root)
        .unwrap_or(path)
        .display()
        .to_string()
}

/// 去掉 Rust 行注释与嵌套块注释，保留字符串/字符字面量与换行，便于只检代码行。
fn strip_rust_comments(src: &str) -> String {
    let chars: Vec<char> = src.chars().collect();
    let len = chars.len();
    let mut out = String::with_capacity(src.len());
    let mut i = 0usize;
    let mut block_depth = 0usize;

    while i < len {
        if block_depth > 0 {
            if i + 1 < len && chars[i] == '/' && chars[i + 1] == '*' {
                block_depth += 1;
                out.push(' ');
                out.push(' ');
                i += 2;
            } else if i + 1 < len && chars[i] == '*' && chars[i + 1] == '/' {
                block_depth -= 1;
                out.push(' ');
                out.push(' ');
                i += 2;
            } else {
                out.push(if chars[i] == '\n' { '\n' } else { ' ' });
                i += 1;
            }
            continue;
        }

        if i + 1 < len && chars[i] == '/' && chars[i + 1] == '/' {
            while i < len && chars[i] != '\n' {
                out.push(' ');
                i += 1;
            }
            continue;
        }

        if i + 1 < len && chars[i] == '/' && chars[i + 1] == '*' {
            block_depth = 1;
            out.push(' ');
            out.push(' ');
            i += 2;
            continue;
        }

        // 原始字符串 r"...", r#"..."#, br"..."
        if chars[i] == 'r' {
            let mut j = i + 1;
            let mut hashes = 0usize;
            while j < len && chars[j] == '#' {
                hashes += 1;
                j += 1;
            }
            if j < len && chars[j] == '"' {
                for c in &chars[i..=j] {
                    out.push(*c);
                }
                j += 1;
                while j < len {
                    if chars[j] == '"'
                        && (0..hashes).all(|h| j + 1 + h < len && chars[j + 1 + h] == '#')
                    {
                        for c in &chars[j..=j + hashes] {
                            out.push(*c);
                        }
                        j += hashes + 1;
                        break;
                    }
                    out.push(chars[j]);
                    j += 1;
                }
                i = j;
                continue;
            }
        }

        // 普通字符串字面量，内部 // 与 /* 不视为注释
        if chars[i] == '"' {
            out.push('"');
            i += 1;
            while i < len {
                let c = chars[i];
                out.push(c);
                i += 1;
                if c == '\\' && i < len {
                    out.push(chars[i]);
                    i += 1;
                } else if c == '"' {
                    break;
                }
            }
            continue;
        }

        // 字符字面量（避免把 '"' 当作字符串起点）
        if chars[i] == '\'' {
            if i + 2 < len && chars[i + 1] != '\\' && chars[i + 2] == '\'' {
                out.push(chars[i]);
                out.push(chars[i + 1]);
                out.push(chars[i + 2]);
                i += 3;
                continue;
            }
            if i + 1 < len && chars[i + 1] == '\\' {
                let mut j = i + 2;
                let mut closed = false;
                while j < len && j <= i + 12 {
                    if chars[j] == '\'' {
                        for c in &chars[i..=j] {
                            out.push(*c);
                        }
                        j += 1;
                        closed = true;
                        break;
                    }
                    if chars[j] == '\n' {
                        break;
                    }
                    j += 1;
                }
                if closed {
                    i = j;
                    continue;
                }
            }
        }

        out.push(chars[i]);
        i += 1;
    }
    out
}

/// 提取代码中所有 `eprintln!(...)` 参数（括号配对，粗粒度跳过字符串内括号）。
fn eprintln_calls(code: &str) -> Vec<(usize, String)> {
    let mut calls = Vec::new();
    let mut search_from = 0usize;
    while let Some(rel) = code[search_from..].find("eprintln!") {
        let start = search_from + rel;
        let line = code[..start].bytes().filter(|&b| b == b'\n').count() + 1;
        let rest = &code[start..];
        let Some(paren_rel) = rest.find('(') else {
            search_from = start + "eprintln!".len();
            continue;
        };
        let mut depth = 0usize;
        let mut in_str = false;
        let mut escaped = false;
        let mut end = rest.len();
        for (idx, ch) in rest[paren_rel..].char_indices() {
            let abs = paren_rel + idx;
            if in_str {
                if escaped {
                    escaped = false;
                } else if ch == '\\' {
                    escaped = true;
                } else if ch == '"' {
                    in_str = false;
                }
            } else if ch == '"' {
                in_str = true;
            } else if ch == '(' {
                depth += 1;
            } else if ch == ')' {
                depth -= 1;
                if depth == 0 {
                    end = abs + ch.len_utf8();
                    break;
                }
            }
        }
        calls.push((line, rest[paren_rel..end].to_string()));
        search_from = start + end;
    }
    calls
}

/// 判断格式化参数中是否使用 `{u}` / `{url}`（含格式说明符，如 `{url:?}`）打印 URL 变量。
fn prints_url_variable(args: &str) -> bool {
    let chars: Vec<char> = args.chars().collect();
    let mut i = 0usize;
    while i < chars.len() {
        if chars[i] == '{' {
            if i + 1 < chars.len() && chars[i + 1] == '{' {
                i += 2;
                continue;
            }
            if let Some(rel) = chars[i + 1..].iter().position(|&c| c == '}') {
                let inner: String = chars[i + 1..i + 1 + rel].iter().collect();
                let name = inner.split(':').next().unwrap_or("").trim();
                if name == "u" || name == "url" {
                    return true;
                }
                i = i + 1 + rel + 1;
                continue;
            }
        }
        i += 1;
    }
    false
}

fn all_src_files() -> Vec<(String, String)> {
    let mut files = Vec::new();
    collect_rs_files(&src_root(), &mut files);
    assert!(!files.is_empty(), "未扫描到任何 crates/slim-core/src/*.rs");
    files
        .into_iter()
        .map(|path| {
            let rel = rel_display(&path);
            let src = fs::read_to_string(&path)
                .unwrap_or_else(|e| panic!("读取 {rel} 失败: {e}"));
            (rel, src)
        })
        .collect()
}

#[test]
fn cache_download_errors_never_leak_signed_url() {
    let cache_path = src_root().join("cache.rs");
    let src = fs::read_to_string(&cache_path)
        .unwrap_or_else(|e| panic!("读取 {} 失败: {e}", cache_path.display()));
    assert!(
        src.contains("e.without_url()"),
        "cache.rs 必须调用 e.without_url() 脱敏 reqwest 错误中的带签名 URL"
    );

    let code = strip_rust_comments(&src);
    let compact: String = code.chars().filter(|c| !c.is_whitespace()).collect();
    let mut from = 0usize;
    while let Some(rel) = compact[from..].find(".send()") {
        let start = from + rel;
        let window_end = (start + 100).min(compact.len());
        let window = &compact[start..window_end];
        assert!(
            !window.contains(".map_err(|e|e.to_string())"),
            "cache.rs 中 .send() 后不得直接 map_err 为字符串（会泄露带签名 URL）：{window}"
        );
        from = start + ".send()".len();
    }
}

#[test]
fn all_src_files_never_log_signed_url_variables() {
    for (rel, src) in all_src_files() {
        let code = strip_rust_comments(&src);
        for (line, args) in eprintln_calls(&code) {
            assert!(
                !prints_url_variable(&args),
                "{rel}:{line} 的 eprintln! 不得打印 {{u}} 或 {{url}} 变量：{args}"
            );
        }
    }
}

#[test]
fn all_src_files_have_no_tauri_code_references() {
    for (rel, src) in all_src_files() {
        let code = strip_rust_comments(&src);
        for (idx, line) in code.lines().enumerate() {
            assert!(
                !line.contains("use tauri") && !line.contains("tauri::"),
                "{rel}:{} 出现 tauri 代码引用：{}",
                idx + 1,
                line.trim()
            );
        }
    }
}
