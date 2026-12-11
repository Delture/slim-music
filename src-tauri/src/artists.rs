//! 艺人名称拆分，以及含分隔符的官方名例外名单。
//!
//! 本地扫描、Android MediaStore 与 `local_enrich`（含网易云曲目补索引）都走这里，
//! 保证各音源拆分规则一致。例外名单只收录能核验的官方艺人/乐队名，按完整名称精确匹配，
//! 不是松散子串——以免挡住「A、B」这种正常合作拆分。

/// 分隔符：斜线、各类分号/逗号、顿号、NUL（部分标签用 `\0` 拼多名）。
const DELIMS: [char; 7] = ['/', ';', '；', '、', ',', '，', '\0'];

/// 按所含分隔符分桶的官方艺人例外名单（每桶已按字节长度降序预排）。
/// 只有当输入串实际包含对应分隔符时才检查该桶，消除无关字符串的 O(22 × N) 扫描。
const EXCEPTIONS_IDEO: &[&str] = &[
    "神様、僕は気づいてしまった",         // 39B | MB 032f2f38-8d11-43e2-ad0e-949eb1bb9f9a
    "7秒後、君が好きになる。",             // 34B | MB e1912bed-ff04-4f86-95c0-e5b6bbc499ed
    "午前四時、朝焼けにツキ",               // 33B | MB 578a146e-6cbe-4c84-bd87-a0588f39b82c
    "おどろき、等々力、六本木!!",           // 32B | MB c712623a-854d-4815-b1f7-1a81018a35d7
    "神啊、我已经察觉到了",                 // 30B | 网易云官方译名
    "東京、君がいない街",                   // 27B | MB 4804ae20-6116-4f92-a061-658f8ec48116
    "宙の時刻表、最終便",                   // 27B | MB 5630cf09-6f30-43a9-bec7-9b0193ef0ae6
    "さっきの女の子、",                     // 24B | MB 8769d3d1-a069-482e-9f99-b6896c772e69
    "終生、顔を成し。",                     // 24B | MB fe6edebe-4242-4660-8140-ab307f0a2352
    "ワタシは雨、",                         // 18B | MB 5db6daaf-8cab-4c27-8357-bc082129b325
];

const EXCEPTIONS_COMMA: &[&str] = &[
    "Hamilton, Joe Frank & Reynolds",       // 30B | MB a2fcf471-0fca-44b1-b074-ec45ad59e205
    "Crosby, Stills, Nash & Young",         // 28B | MB 46a782ea-4308-476b-abd1-a91b197f3037
    "Emerson, Lake & Palmer",               // 22B | MB ad996aef-cc1c-42ac-af5c-619c370f4b8a
    "Emerson, Lake & Powell",               // 22B | MB 9a78e16a-2e3b-44b5-8aee-4546f4f4177f
    "Crosby, Stills & Nash",                // 21B | MB cfafad90-b736-4c74-8ded-f3f4d7b2c792
    "Blood, Sweat & Tears",                 // 20B | MB f81d592c-993f-4693-b53a-57db5a6257b9
    "Peter, Paul and Mary",                 // 20B | MB 3d621c94-2356-4532-ad52-79e0ef73e20c
    "Earth, Wind & Fire",                   // 18B | MB 535afeda-2538-435d-9dd1-5e10be586774
    "10,000 Maniacs",                       // 14B | MB b9a06530-1241-4162-836f-7b8e79deaa58
];

const EXCEPTIONS_SLASH: &[&str] = &[
    "AC/DC",                                //  5B | MB 66c662b6-6e2f-4930-8610-912e24c63ed1
    "TR/ST",                                //  5B | MB b8e3d1ae-5983-4af1-b226-aa009b294111
    "K/DA",                                 //  4B | MB 35f3e736-e27b-4a26-892c-c00179d163d5
];

fn is_boundary(c: char) -> bool {
    c.is_whitespace() || DELIMS.contains(&c) || matches!(c, '(' | ')' | '[' | ']' | '（' | '）')
}

/// ASCII 大小写不敏感替换 `" feat. "` / `" ft. "` / `" featuring "` 为 `"/"`。
fn replace_feat_separators(s: &str) -> std::borrow::Cow<'_, str> {
    let bytes = s.as_bytes();
    if !bytes.contains(&b' ') || !bytes.iter().any(|&b| b == b'f' || b == b'F') {
        return std::borrow::Cow::Borrowed(s);
    }
    const SEPS: [&[u8]; 3] = [b" featuring ", b" feat. ", b" ft. "];
    let mut out: Option<String> = None;
    let mut i = 0;
    let mut last = 0;
    while i < bytes.len() {
        if bytes[i] == b' ' {
            let mut matched = 0usize;
            for sep in SEPS {
                if i + sep.len() <= bytes.len() && bytes[i..i + sep.len()].eq_ignore_ascii_case(sep)
                {
                    matched = sep.len();
                    break;
                }
            }
            if matched > 0 {
                let buf = out.get_or_insert_with(|| String::with_capacity(s.len()));
                buf.push_str(&s[last..i]);
                buf.push('/');
                i += matched;
                last = i;
                continue;
            }
        }
        i += 1;
    }
    match out {
        Some(mut buf) => {
            buf.push_str(&s[last..]);
            std::borrow::Cow::Owned(buf)
        }
        None => std::borrow::Cow::Borrowed(s),
    }
}

fn scan_bucket(s: &str, bucket: &[&str], spans: &mut Vec<(usize, usize, bool)>) {
    let sb = s.as_bytes();
    for &needle in bucket {
        let nlen = needle.len();
        if nlen > sb.len() {
            continue;
        }
        let first_b = needle.as_bytes()[0];
        let ends_with_delim = needle.chars().next_back().is_some_and(|c| DELIMS.contains(&c));
        let mut i = 0;
        while i + nlen <= sb.len() {
            // 首字节快速过滤（ASCII 忽略大小写，非 ASCII 精确比对首字节）
            if sb[i].eq_ignore_ascii_case(&first_b)
                && s.is_char_boundary(i)
                && s.is_char_boundary(i + nlen)
            {
                let end = i + nlen;
                if s[i..end].eq_ignore_ascii_case(needle)
                    && !spans.iter().any(|&(a, b, _)| i < b && end > a)
                {
                    let left_ok =
                        i == 0 || s[..i].chars().next_back().is_some_and(is_boundary);
                    let right_ok = ends_with_delim
                        || end == s.len()
                        || s[end..].chars().next().is_some_and(is_boundary);
                    if left_ok && right_ok {
                        spans.push((i, end, ends_with_delim));
                        i = end;
                        continue;
                    }
                }
            }
            i += 1;
        }
    }
}

/// 查找所有不重叠的官方例外名受保护字节区间 `(start, end, ends_with_delim)`，无占位符，绝不破坏 PUA 字符。
fn find_protected_spans(s: &str) -> Vec<(usize, usize, bool)> {
    let mut spans: Vec<(usize, usize, bool)> = Vec::new();
    let bytes = s.as_bytes();
    if s.contains('、') {
        scan_bucket(s, EXCEPTIONS_IDEO, &mut spans);
    }
    if bytes.contains(&b',') {
        scan_bucket(s, EXCEPTIONS_COMMA, &mut spans);
    }
    if bytes.contains(&b'/') {
        scan_bucket(s, EXCEPTIONS_SLASH, &mut spans);
    }
    if spans.len() > 1 {
        spans.sort_unstable_by_key(|&(a, _, _)| a);
    }
    spans
}

/// 将标签/元数据里的艺人字符串拆成多名。例外名单中的官方名保持完整。
pub fn split_artists(v: &str) -> Vec<String> {
    let normalized = replace_feat_separators(v);
    let s = normalized.as_ref();
    // 极快路径：单艺人不含任何分隔符时无需扫描 22 条例外名单
    if !s.contains(DELIMS) {
        let trimmed = s.trim();
        return if trimmed.is_empty() {
            Vec::new()
        } else {
            vec![trimmed.to_string()]
        };
    }

    let spans = find_protected_spans(s);
    if spans.is_empty() {
        return s
            .split(DELIMS)
            .map(str::trim)
            .filter(|x| !x.is_empty())
            .map(str::to_string)
            .collect();
    }

    let mut out = Vec::new();
    let mut piece_start = 0usize;
    let mut span_idx = 0usize;
    let mut i = 0usize;
    while i < s.len() {
        if span_idx < spans.len() && i == spans[span_idx].0 {
            let (a, b, ends_with_delim) = spans[span_idx];
            span_idx += 1;
            if ends_with_delim {
                // 如「さっきの女の子、周杰伦」：例外名自带尾部顿号，紧接下一艺人时在例外末尾切开
                let before = s[piece_start..a].trim();
                if !before.is_empty() {
                    out.push(before.to_string());
                }
                let exc = s[a..b].trim();
                if !exc.is_empty() {
                    out.push(exc.to_string());
                }
                piece_start = b;
            }
            i = b;
            continue;
        }
        let ch = s[i..].chars().next().unwrap();
        let next_i = i + ch.len_utf8();
        if DELIMS.contains(&ch) {
            let piece = s[piece_start..i].trim();
            if !piece.is_empty() {
                out.push(piece.to_string());
            }
            piece_start = next_i;
        }
        i = next_i;
    }
    let tail = s[piece_start..].trim();
    if !tail.is_empty() {
        out.push(tail.to_string());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn split_normal_ideographic_comma() {
        assert_eq!(split_artists("蔡依林、周杰伦"), vec!["蔡依林", "周杰伦"]);
        assert_eq!(split_artists("A / B、C feat. D"), vec!["A", "B", "C", "D"]);
        assert_eq!(
            split_artists("蔡依林，周杰伦, X"),
            vec!["蔡依林", "周杰伦", "X"]
        );
        assert_eq!(
            split_artists("Simon & Garfunkel"),
            vec!["Simon & Garfunkel"]
        );
    }

    #[test]
    fn exception_stays_whole() {
        assert_eq!(
            split_artists("神様、僕は気づいてしまった"),
            vec!["神様、僕は気づいてしまった"]
        );
        assert_eq!(split_artists("AC/DC"), vec!["AC/DC"]);
        assert_eq!(
            split_artists("Earth, Wind & Fire"),
            vec!["Earth, Wind & Fire"]
        );
        assert_eq!(split_artists("10,000 Maniacs"), vec!["10,000 Maniacs"]);
        // 保留原文大小写
        assert_eq!(split_artists("ac/dc"), vec!["ac/dc"]);
    }

    #[test]
    fn exception_mixed_with_another_artist() {
        assert_eq!(
            split_artists("神様、僕は気づいてしまった、周杰伦"),
            vec!["神様、僕は気づいてしまった", "周杰伦"]
        );
        assert_eq!(split_artists("AC/DC / 周杰伦"), vec!["AC/DC", "周杰伦"]);
        assert_eq!(
            split_artists("Earth, Wind & Fire feat. 蔡依林"),
            vec!["Earth, Wind & Fire", "蔡依林"]
        );
        assert_eq!(
            split_artists("Crosby, Stills, Nash & Young、Bob Dylan"),
            vec!["Crosby, Stills, Nash & Young", "Bob Dylan"]
        );
    }

    #[test]
    fn exception_is_not_loose_substring() {
        // 不因「AC/DC」而挡住「AC、DC」或「AC/DC」之外的残片
        assert_eq!(split_artists("AC、DC"), vec!["AC", "DC"]);
        // 官方名后面紧跟字母，不是边界，不保护
        assert_eq!(
            split_artists("Earth, Wind & Firestorm"),
            vec!["Earth", "Wind & Firestorm"]
        );
        // 完整名 + 分隔符才保护
        assert_eq!(
            split_artists("Earth, Wind & Fire, 蔡依林"),
            vec!["Earth, Wind & Fire", "蔡依林"]
        );
    }
}
