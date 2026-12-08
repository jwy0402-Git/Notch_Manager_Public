//! 받은 파일 이름 정리 — 경로 조작·Windows 예약 이름·숨김 파일 방어.
//!
//! Mac `BridgeFileName.sanitize`의 규칙(마지막 경로 구성요소, 제어 문자 제거, 앞쪽 `.` 제거, 255바이트)에
//! Windows 규칙을 더한다: `<>:"/\|?*` 금지, 끝 점·공백 제거, CON·PRN·AUX·NUL·COM1~9·LPT1~9 예약 이름 회피,
//! `:`로 시작하는 대체 데이터 스트림 차단. 어느 OS에서 받든 같은 결과를 낸다(시험 가능).

const RESERVED: [&str; 22] = [
    "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3",
    "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
];

pub fn sanitize(raw: &str) -> String {
    // 마지막 경로 구성요소만(`/`·`\`·`:` 모두 구분자로 본다 — 드라이브·스트림 표기 차단)
    let last = raw.rsplit(['/', '\\', ':']).next().unwrap_or("");
    let mut name: String = last
        .chars()
        .filter(|c| !c.is_control())
        .map(|c| if matches!(c, '<' | '>' | '"' | '|' | '?' | '*') { '_' } else { c })
        .collect();
    name = name.trim().to_string();
    while name.starts_with('.') {
        name.remove(0);
    }
    while name.ends_with('.') || name.ends_with(' ') {
        name.pop();
    }
    if name.is_empty() {
        return "file".into();
    }
    let stem = name.split('.').next().unwrap_or("").trim_end().to_ascii_uppercase();
    if RESERVED.contains(&stem.as_str()) {
        name = format!("_{name}");
    }
    truncate(&name, 255)
}

/// 확장자를 지키며 UTF-8 255바이트로 자른다.
fn truncate(name: &str, max: usize) -> String {
    if name.len() <= max {
        return name.to_string();
    }
    let (base, ext) = match name.rfind('.') {
        Some(i) if i > 0 && name.len() - i <= 16 => (&name[..i], &name[i..]),
        _ => (name, ""),
    };
    let mut cut = base.to_string();
    while cut.len() + ext.len() > max {
        cut.pop();
    }
    if cut.is_empty() {
        name.chars().take(64).collect()
    } else {
        format!("{cut}{ext}")
    }
}

/// 이름이 겹치면 "이름 (1).확장자" 식으로 비어 있는 이름을 찾는다(Finder·탐색기와 같은 규칙).
pub fn numbered(name: &str, n: u32) -> String {
    if n == 0 {
        return name.to_string();
    }
    match name.rfind('.') {
        Some(i) if i > 0 => format!("{} ({n}){}", &name[..i], &name[i..]),
        _ => format!("{name} ({n})"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn path_and_stream_tricks_are_removed() {
        assert_eq!(sanitize("../../Windows/System32/evil.dll"), "evil.dll");
        assert_eq!(sanitize("..\\..\\boot.ini"), "boot.ini");
        assert_eq!(sanitize("C:\\Users\\a\\x.txt"), "x.txt");
        assert_eq!(sanitize("photo.jpg:Zone.Identifier"), "Zone.Identifier");
        assert_eq!(sanitize("..."), "file");
        assert_eq!(sanitize(".hidden"), "hidden");
        assert_eq!(sanitize("a\u{0}b\nc.txt"), "abc.txt");
    }

    #[test]
    fn windows_rules() {
        assert_eq!(sanitize("CON"), "_CON");
        assert_eq!(sanitize("nul.txt"), "_nul.txt");
        assert_eq!(sanitize("com1.tar.gz"), "_com1.tar.gz");
        assert_eq!(sanitize("CONSOLE.txt"), "CONSOLE.txt");
        assert_eq!(sanitize("report. "), "report");
        assert_eq!(sanitize("a<b>c|d?e*f\"g.txt"), "a_b_c_d_e_f_g.txt");
    }

    #[test]
    fn unicode_and_length() {
        assert_eq!(sanitize("한글 파일명.pdf"), "한글 파일명.pdf");
        let long = format!("{}.jpg", "가".repeat(200));
        let out = sanitize(&long);
        assert!(out.len() <= 255 && out.ends_with(".jpg"), "{}", out.len());
        assert!(out.is_char_boundary(out.len()));
    }

    #[test]
    fn numbering() {
        assert_eq!(numbered("a.txt", 0), "a.txt");
        assert_eq!(numbered("a.txt", 2), "a (2).txt");
        assert_eq!(numbered("README", 1), "README (1)");
    }
}
