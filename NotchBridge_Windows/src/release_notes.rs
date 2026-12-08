//! 릴리스 노트(v0.1.3 B6) — 저장소의 `Notch_Management/RELEASES.md`를 빌드 때 실행 파일에 넣고(내용을 만들지 않음),
//! 머리말 `## v<버전>_B<빌드> — 제목` 단위로 나눠 이 빌드 항목과 이전 항목을 보인다. Mac `ReleaseNotesParser`와 같은 머리말 규칙.

/// 빌드 때 넣은 RELEASES.md 원문.
pub const RELEASES_MD: &str = include_str!("../../Notch_Management/RELEASES.md");

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    /// "v0.1.3_B6"
    pub id: String,
    pub title: String,
    /// 머리말 아래 줄(빈 줄 제외, 원문 그대로).
    pub lines: Vec<String>,
}

pub fn parse(markdown: &str) -> Vec<Entry> {
    let mut out: Vec<Entry> = vec![];
    for line in markdown.lines() {
        if let Some(head) = line.strip_prefix("## ") {
            let (id, title) = match head.split_once(" — ") {
                Some((id, title)) => (id.trim(), title.trim()),
                None => (head.trim(), ""),
            };
            if id.starts_with('v') && id.contains("_B") {
                out.push(Entry { id: id.to_string(), title: title.to_string(), lines: vec![] });
                continue;
            }
        }
        if let Some(e) = out.last_mut()
            && !line.trim().is_empty()
        {
            e.lines.push(line.to_string());
        }
    }
    out
}

/// 이 실행 파일의 릴리스 식별자("v0.1.3_B6"). 개발 빌드(빌드 번호 모름)는 None.
pub fn current_id() -> Option<String> {
    match crate::RELEASE_BUILD {
        "0" | "" => None,
        b => Some(format!("v{}_B{b}", env!("CARGO_PKG_VERSION"))),
    }
}

/// 이 빌드 항목(가까운 항목으로 대신하지 않는다 — 없으면 None).
pub fn current() -> Option<Entry> {
    let id = current_id()?;
    parse(RELEASES_MD).into_iter().find(|e| e.id == id)
}

/// 이 빌드 다음(이전 빌드) 항목 최대 `n`개.
pub fn earlier(n: usize) -> Vec<Entry> {
    let all = parse(RELEASES_MD);
    let start = current_id().and_then(|id| all.iter().position(|e| e.id == id)).map(|i| i + 1).unwrap_or(0);
    all.into_iter().skip(start).take(n).collect()
}

/// 화면용 한 줄: 머리 기호·들여쓰기를 글머리로, 강조 기호(`**`, 백틱)는 뺀다.
pub fn display_line(line: &str) -> String {
    let clean = line.replace("**", "").replace('`', "");
    let indent = clean.len() - clean.trim_start().len();
    let body = clean.trim_start();
    match (indent, body.strip_prefix("- ")) {
        (0, Some(rest)) => format!("• {rest}"),
        (_, Some(rest)) => format!("{}◦ {rest}", "    ".repeat(indent / 2)),
        _ => format!("{}{body}", "    ".repeat((indent / 2).max(1))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_entries_and_finds_this_build() {
        let md = "# History\n\n## v9.9.9_B2 — 제목 둘\n\n- 상태: 게시\n  이어짐\n- 추가: 기능\n  - 하위\n\n## v9.9.9_B1\n- 게시: 예전\n";
        let e = parse(md);
        assert_eq!(e.len(), 2);
        assert_eq!((e[0].id.as_str(), e[0].title.as_str()), ("v9.9.9_B2", "제목 둘"));
        assert_eq!(e[0].lines.len(), 4);
        assert_eq!(display_line(&e[0].lines[0]), "• 상태: 게시");
        assert_eq!(display_line(&e[0].lines[1]), "    이어짐");
        assert_eq!(display_line(&e[0].lines[3]), "    ◦ 하위");
        // 저장소의 RELEASES.md에 이 빌드 항목이 있다(릴리스 노트 화면이 비지 않는다).
        let cur = current().expect("RELEASES.md has an entry for this build");
        assert!(!cur.title.is_empty() && !cur.lines.is_empty());
        assert!(earlier(3).iter().all(|x| x.id != cur.id));
    }
}
