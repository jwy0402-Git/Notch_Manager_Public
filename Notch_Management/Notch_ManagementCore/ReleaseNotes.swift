import Foundation

// MARK: - Release Notes — RELEASES.md 해석 (v0.1.2_B3)
//
// 앱의 Version · Build 표시를 누르면 보이는 릴리스 노트의 유일한 출처는 저장소의 `RELEASES.md`다(앱 번들 Resources에 그대로 복사).
// 이 파일은 내용을 만들지 않는다 — 각 항목의 머리말(추가·변경·수리·알려진 한계·상태 …)을 지시서의 구조(Added · Improved · Fixed ·
// Known Issues · Release Status)로 분류만 한다. 분류되지 않는 머리말은 "세부"로 그대로 보인다. 날짜는 상태/게시 문장에 적힌 것만 쓴다.

nonisolated struct ReleaseNoteItem: Equatable, Sendable {
    /// 머리말의 괄호 안(예: "모음 Collection", "동일 빌드 수리 후보 — 게시본에 없음"). 없으면 nil.
    var qualifier: String?
    var text: String
    /// 같은 Version·Build로 만든 미게시 수리 후보 항목 — 게시본에는 없다.
    var isRepairCandidate: Bool { qualifier?.contains("수리 후보") == true }
}

nonisolated struct ReleaseNoteEntry: Equatable, Sendable, Identifiable {
    var version: String
    var build: Int
    var title: String?
    var releaseDate: String?
    var status: [ReleaseNoteItem] = []
    var added: [ReleaseNoteItem] = []
    var improved: [ReleaseNoteItem] = []
    var fixed: [ReleaseNoteItem] = []
    var knownIssues: [ReleaseNoteItem] = []
    /// 위 분류에 들지 않는 머리말(데이터·QA·Android 등) — 머리말과 함께 그대로.
    var details: [(label: String, item: ReleaseNoteItem)] = []

    var id: String { "v\(version)_B\(build)" }
    var identity: String { id }

    static func == (a: ReleaseNoteEntry, b: ReleaseNoteEntry) -> Bool {
        a.version == b.version && a.build == b.build && a.title == b.title && a.releaseDate == b.releaseDate && a.status == b.status
            && a.added == b.added && a.improved == b.improved && a.fixed == b.fixed && a.knownIssues == b.knownIssues
            && a.details.map(\.label) == b.details.map(\.label) && a.details.map(\.item) == b.details.map(\.item)
    }
}

nonisolated enum ReleaseNotesParser {
    static func parse(_ markdown: String) -> [ReleaseNoteEntry] {
        var entries: [ReleaseNoteEntry] = []
        var current: ReleaseNoteEntry?
        var bullet: String?

        func flushBullet() {
            guard let text = bullet, current != nil else { bullet = nil; return }
            classify(text, into: &current!)
            bullet = nil
        }
        func flushEntry() {
            flushBullet()
            if var entry = current {
                entry.releaseDate = releaseDate(in: entry)
                entries.append(entry)
            }
            current = nil
        }

        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("## ") {
                flushEntry()
                current = header(String(raw.dropFirst(3)))
                continue
            }
            guard current != nil else { continue }
            if raw.hasPrefix("- ") {
                flushBullet()
                bullet = String(raw.dropFirst(2))
            } else if !line.isEmpty, bullet != nil {
                // 들여쓴 줄은 앞 항목의 이어지는 문장(하위 목록은 줄을 바꿔 붙인다).
                bullet! += line.hasPrefix("- ") ? "\n· " + line.dropFirst(2) : " " + line
            } else if line.isEmpty {
                flushBullet()
            }
        }
        flushEntry()
        return entries
    }

    /// 현재 번들의 Version · Build와 정확히 같은 항목만 돌려준다(가까운 항목으로 대신하지 않는다).
    static func entry(in entries: [ReleaseNoteEntry], version: String, build: Int) -> ReleaseNoteEntry? {
        entries.first { $0.version == version && $0.build == build }
    }

    // MARK: 내부

    static func header(_ text: String) -> ReleaseNoteEntry? {
        let pattern = #"^v(\d+\.\d+\.\d+)_B(\d+)(?:\s+—\s+(.+))?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let versionRange = Range(match.range(at: 1), in: text), let buildRange = Range(match.range(at: 2), in: text),
              let build = Int(text[buildRange]) else { return nil }
        let title = Range(match.range(at: 3), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
        return ReleaseNoteEntry(version: String(text[versionRange]), build: build, title: title)
    }

    /// "머리말(한정어): 내용" — 머리말은 짧고 코드 표기가 없을 때만 인정한다.
    static func split(_ text: String) -> (label: String?, qualifier: String?, body: String) {
        guard let colon = text.firstIndex(of: ":") else { return (nil, nil, text) }
        let head = String(text[..<colon])
        guard head.count <= 40, !head.contains("`"), !head.contains(". ") else { return (nil, nil, text) }
        let body = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        if let open = head.firstIndex(of: "("), head.hasSuffix(")") {
            let label = String(head[..<open]).trimmingCharacters(in: .whitespaces)
            let qualifier = String(head[head.index(after: open)..<head.index(before: head.endIndex)])
            return (label, qualifier, body)
        }
        return (head.trimmingCharacters(in: .whitespaces), nil, body)
    }

    static func classify(_ text: String, into entry: inout ReleaseNoteEntry) {
        let (label, qualifier, body) = split(text)
        guard let label else {
            entry.details.append(("세부", ReleaseNoteItem(qualifier: nil, text: text)))
            return
        }
        let item = ReleaseNoteItem(qualifier: qualifier, text: body)
        if label.hasPrefix("상태") || label.hasPrefix("게시") { entry.status.append(item) }
        else if label.hasPrefix("추가") { entry.added.append(item) }
        else if label.hasPrefix("변경") || label.hasPrefix("개선") || label.hasPrefix("제거") {
            entry.improved.append(label.hasPrefix("제거") ? ReleaseNoteItem(qualifier: ["제거", qualifier].compactMap { $0 }.joined(separator: " · "), text: body) : item)
        }
        else if label.hasPrefix("수리") { entry.fixed.append(item) }
        else if label.hasPrefix("알려진 한계") || label.hasPrefix("지원하지 않음") || label.hasPrefix("미검증") { entry.knownIssues.append(item) }
        else { entry.details.append((label, item)) }
    }

    /// 상태·게시 문장에 적힌 게시 시각만 — "게시 2026-11-03 09:15 KST" 또는 "게시: 2026-10-30 16:22 KST".
    static func releaseDate(in entry: ReleaseNoteEntry) -> String? {
        // "게시:" 머리말은 분류할 때 떼어지므로 문장 맨 앞의 날짜도 인정한다.
        let pattern = #"(?:게시:?\s*|^)(\d{4}-\d{2}-\d{2})(?:\s+(\d{2}:\d{2}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for item in entry.status {
            let text = item.text
            if let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let day = Range(match.range(at: 1), in: text) {
                let time = Range(match.range(at: 2), in: text).map { " " + text[$0] } ?? ""
                return String(text[day]) + time
            }
        }
        return nil
    }
}
