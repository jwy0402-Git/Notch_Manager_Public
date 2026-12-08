import Foundation

// MARK: - Smart Archive — 사용자 정의 아카이브 규칙
//
// 조건은 모두 만족해야 일치한다(AND). 비어 있는 조건은 검사하지 않는다. 규칙 충돌은 우선순위(작을수록 먼저)로 정하고
// 나머지는 후보로 보여 준다. 폴더 템플릿 토큰: {root} {category} {yyyy} {MM} {dd} {yyyy-MM} {yyyy-MM-dd} {device} {type}

nonisolated enum ArchiveFileKind: String, Codable, Sendable, CaseIterable {
    case photo, video, document, archive, audio, other

    static func of(ext: String) -> ArchiveFileKind {
        switch ext.lowercased() {
        case "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "dng", "raw", "cr2", "nef", "arw":
            return .photo
        case "mp4", "mov", "m4v", "mkv", "avi", "webm", "3gp", "mts", "wmv":
            return .video
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "rtf", "hwp", "hwpx", "csv":
            return .document
        case "zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "dmg", "apk":
            return .archive
        case "mp3", "m4a", "aac", "wav", "flac", "ogg", "aiff":
            return .audio
        default:
            return .other
        }
    }

    var label: String {
        switch self {
        case .photo: return "사진"
        case .video: return "동영상"
        case .document: return "문서"
        case .archive: return "압축 파일"
        case .audio: return "오디오"
        case .other: return "기타"
        }
    }
}

nonisolated struct ArchiveRuleConditions: Codable, Equatable, Sendable {
    var fileKinds: [ArchiveFileKind] = []
    /// 파일명 패턴 — `*` 와일드카드, 대소문자 무시. 와일드카드가 없으면 "포함".
    var filenamePattern: String?
    /// 촬영일(없으면 수신일) 기준 기간.
    var from: Date?
    var to: Date?
    var sourceDevice: String?
    var sessionID: String?
    var tag: String?
    var latitude: Double?
    var longitude: Double?
    var radiusMeters: Double?

    var count: Int {
        [!fileKinds.isEmpty, filenamePattern?.isEmpty == false, from != nil || to != nil, sourceDevice?.isEmpty == false,
         sessionID != nil, tag?.isEmpty == false, latitude != nil && longitude != nil && radiusMeters != nil]
            .filter { $0 }.count
    }
}

nonisolated struct ArchiveRule: Codable, Equatable, Sendable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var category: String
    var conditions: ArchiveRuleConditions
    var template: String
    var priority: Int
    var enabled: Bool = true
    var createdAt: Date = Date()
    /// 일치하는 파일을 이 모음에 "추가 제안"한다(이동하지 않음, 사용자 승인 후 소속). nil이면 기존처럼 폴더 정리 제안.
    var targetCollectionID: String? = nil

    /// 일치하면 근거 목록, 아니면 nil.
    func match(_ record: ArchiveFileRecord) -> [String]? {
        guard enabled, conditions.count > 0 else { return nil }
        var evidence: [String] = []
        let c = conditions
        if !c.fileKinds.isEmpty {
            let kind = ArchiveFileKind.of(ext: record.metadata.ext.isEmpty ? (record.fileName as NSString).pathExtension : record.metadata.ext)
            guard c.fileKinds.contains(kind) else { return nil }
            evidence.append("형식 \(kind.label)")
        }
        if let pattern = c.filenamePattern, !pattern.isEmpty {
            guard Self.wildcard(pattern, matches: record.fileName) else { return nil }
            evidence.append("파일명 '\(pattern)'")
        }
        if c.from != nil || c.to != nil {
            let date = record.metadata.captureDate ?? record.receivedAt
            if let from = c.from, date < from { return nil }
            if let to = c.to, date >= to { return nil }
            evidence.append(record.metadata.captureDate == nil ? "수신일이 기간 안" : "촬영일이 기간 안")
        }
        if let device = c.sourceDevice, !device.isEmpty {
            guard record.sourceDevice?.localizedCaseInsensitiveContains(device) == true else { return nil }
            evidence.append("보낸 기기 \(device)")
        }
        if let session = c.sessionID {
            guard record.sessionID == session else { return nil }
            evidence.append("지정한 수신 세션")
        }
        if let tag = c.tag, !tag.isEmpty {
            guard record.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { return nil }
            evidence.append("태그 \(tag)")
        }
        if let lat = c.latitude, let lon = c.longitude, let radius = c.radiusMeters {
            guard let rLat = record.metadata.latitude, let rLon = record.metadata.longitude, record.metadata.hasGPS,
                  ArchiveGeo.distance((lat, lon), (rLat, rLon)) <= radius else { return nil }
            evidence.append("지정 위치 반경 \(Int(radius))m 안")
        }
        return evidence
    }

    static func wildcard(_ pattern: String, matches name: String) -> Bool {
        guard pattern.contains("*") || pattern.contains("?") else { return name.localizedCaseInsensitiveContains(pattern) }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
        return name.range(of: "^\(escaped)$", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

nonisolated enum ArchiveTemplate {
    static let defaultTemplate = "{root}/{category}/{yyyy}/{yyyy-MM}"

    /// 템플릿을 폴더 경로로. 경로 구분자·상위 이동(..)은 값에서 지운다(템플릿 밖으로 나가지 않게).
    static func render(_ template: String, root: String, category: String, record: ArchiveFileRecord,
                       calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let date = record.metadata.captureDate ?? record.receivedAt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let yyyy = String(format: "%04d", parts.year ?? 0)
        let mm = String(format: "%02d", parts.month ?? 0)
        let dd = String(format: "%02d", parts.day ?? 0)
        let kind = ArchiveFileKind.of(ext: record.metadata.ext.isEmpty ? (record.fileName as NSString).pathExtension : record.metadata.ext)
        let tokens: [(String, String)] = [
            ("{yyyy-MM-dd}", "\(yyyy)-\(mm)-\(dd)"), ("{yyyy-MM}", "\(yyyy)-\(mm)"), ("{yyyy}", yyyy), ("{MM}", mm), ("{dd}", dd),
            ("{category}", sanitize(category)), ("{device}", sanitize(record.sourceDevice ?? "Mac")), ("{type}", kind.label),
        ]
        var path = template
        for (token, value) in tokens { path = path.replacingOccurrences(of: token, with: value) }
        let relative = path.replacingOccurrences(of: "{root}", with: "").split(separator: "/")
            .map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return ([root.hasSuffix("/") ? String(root.dropLast()) : root] + relative).joined(separator: "/")
    }

    static func sanitize(_ value: String) -> String {
        let cleaned = value.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "Untitled" : cleaned
    }
}

// MARK: - 규칙 저장

nonisolated extension ArchiveStore {
    func rules() throws -> [ArchiveRule] {
        try db.perform { try $0.query("SELECT * FROM archive_rules ORDER BY priority, created_at") }.compactMap { row in
            guard let data = row.string("conditions")?.data(using: .utf8),
                  let conditions = try? JSONDecoder().decode(ArchiveRuleConditions.self, from: data) else { return nil }
            return ArchiveRule(id: row.string("id") ?? "", name: row.string("name") ?? "", category: row.string("category") ?? "",
                               conditions: conditions, template: row.string("template") ?? ArchiveTemplate.defaultTemplate,
                               priority: Int(row.int("priority") ?? 0), enabled: (row.int("enabled") ?? 0) != 0,
                               createdAt: row.date("created_at") ?? Date(), targetCollectionID: row.string("target_collection_id"))
        }
    }

    func saveRule(_ rule: ArchiveRule) throws {
        let conditions = String(data: try JSONEncoder().encode(rule.conditions), encoding: .utf8) ?? "{}"
        try db.perform { db in
            try db.execute("""
                INSERT INTO archive_rules (id, name, category, conditions, template, priority, enabled, created_at, target_collection_id)
                VALUES (?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, category = excluded.category, conditions = excluded.conditions,
                    template = excluded.template, priority = excluded.priority, enabled = excluded.enabled,
                    target_collection_id = excluded.target_collection_id
                """, [.text(rule.id), .text(rule.name), .text(rule.category), .text(conditions), .text(rule.template),
                      .int(Int64(rule.priority)), ArchiveSQLValue(rule.enabled), ArchiveSQLValue(rule.createdAt),
                      ArchiveSQLValue(rule.targetCollectionID)])
        }
    }

    func deleteRule(id: String) throws {
        try db.perform { try $0.execute("DELETE FROM archive_rules WHERE id = ?", [.text(id)]) }
    }

    func decision(for key: String) throws -> String? {
        try db.perform { try $0.query("SELECT decision FROM classification_decisions WHERE proposal_key = ?", [.text(key)]) }
            .first?.string("decision")
    }

    func dismissedProposalKeys() throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT proposal_key FROM classification_decisions WHERE decision = 'dismissed'") }
            .compactMap { $0.string("proposal_key") })
    }

    func setDecision(_ decision: String, for key: String, now: Date = Date()) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO classification_decisions (proposal_key, decision, decided_at) VALUES (?,?,?)
                ON CONFLICT(proposal_key) DO UPDATE SET decision = excluded.decision, decided_at = excluded.decided_at
                """, [.text(key), .text(decision), ArchiveSQLValue(now)])
        }
    }
}
