import Foundation

// MARK: - Smart Archive — 모음(Collection) · 소속(Membership) (v0.1.2_B3)
//
// 모음은 사용자가 의미를 정하는 분류다. 날짜·장소·전송 세션이 달라도 같은 모음에 넣을 수 있고, 한 파일이 여러 모음에 속할 수 있다(다대다).
// 실제 파일은 한 곳에만 있다 — 여러 모음 소속은 DB 관계일 뿐 복사하지 않는다. 모음 이름과 보관 폴더(archive_folder)는 별개다:
// 이 파일의 이름 바꾸기 API는 이름만 바꾼다. 실제 폴더까지 바꾸는 이름 변경은 재분류 계획 → 저널 이동기로 한다(v4, ArchiveReclassification).
//
// 소속 쓰기는 이 파일의 API로만 한다(단일 작성 경로). 출처 우선순위: user(직접 지정) > rule(규칙 제안을 승인) > legacy(이전 보관 폴더 연결).
// 사용자가 뺀 파일은 제외 기록을 남겨 규칙이 다시 제안하지 않게 한다. 모음을 지우면 소속·제외·규칙 대상을 한 트랜잭션으로 함께 지운다
// (Travel Atlas에서 연결만 지우고 수동 지정이 남아 사라진 대상을 가리키던 결함을 피한다).

nonisolated enum ArchiveMembershipSource: String, Sendable, CaseIterable {
    case user, rule, legacy

    var rank: Int {
        switch self {
        case .user: return 3
        case .rule: return 2
        case .legacy: return 1
        }
    }

    var label: String {
        switch self {
        case .user: return "직접 지정"
        case .rule: return "규칙 제안 승인"
        case .legacy: return "이전 보관 폴더"
        }
    }
}

nonisolated enum ArchiveCollectionOrigin: String, Sendable {
    case user, legacy
}

nonisolated struct ArchiveCollection: Equatable, Sendable, Identifiable, Hashable {
    var id: String
    var name: String
    var note: String?
    var coverFileID: String?
    /// 보관 위치 아래의 실제 폴더(상대 경로). 처음 보관할 때 정해지고 이름을 바꿔도 그대로다. nil이면 아직 보관하지 않음.
    var archiveFolder: String?
    /// 보관할 때 연/월 하위 폴더를 만든다(Mode B). 사용자가 직접 만든 모음은 기본 꺼짐.
    var dateSubfolders: Bool
    var origin: ArchiveCollectionOrigin
    var createdAt: Date
    var updatedAt: Date
    /// 이전 보관 모음의 실제 폴더(보관 위치 기준 상대) — 옮기기 전까지 이 폴더가 실제 위치다(v4).
    var legacyKey: String? = nil
    /// 세부 모음이면 상위 모음(v5). 세부 모음의 폴더는 상위 모음 폴더 안의 하위 폴더다.
    var parentID: String? = nil

    /// 화면에 보일 이름 — 세부 모음은 "상위 · 세부"로 저장되므로 세부 이름만.
    var displayName: String {
        guard parentID != nil, let range = name.range(of: " · ", options: .backwards) else { return name }
        return String(name[range.upperBound...])
    }

    /// 실제 보관 폴더(상대): 정해진 보관 폴더, 없으면 이전 보관 폴더. 둘 다 없으면 아직 보관 전(가상 그룹).
    var physicalFolder: String? { archiveFolder ?? (origin == .legacy ? legacyKey : nil) }
}

nonisolated struct ArchiveCollectionSummary: Equatable, Sendable, Identifiable {
    var collection: ArchiveCollection
    var count: Int
    var inboxCount: Int
    var archivedCount: Int
    var totalBytes: Int64
    var firstDate: Date?
    var lastDate: Date?
    var gpsCount: Int
    var sources: [ArchiveMembershipSource: Int]
    var coverPath: String?
    /// 이 모음 폴더에 실제로 보관된 파일 수(물리 모음 = 이 모음). 나머지 보관 파일은 가상 소속(v4).
    var storedCount: Int = 0

    var id: String { collection.id }
}

nonisolated enum ArchiveCollectionError: Error, Equatable, CustomStringConvertible {
    case emptyName
    case duplicateName(String)
    case notFound
    case folderInUse(String)

    var description: String {
        switch self {
        case .emptyName: return "모음 이름을 입력하세요"
        case .duplicateName(let name): return "같은 이름의 모음이 있습니다: \(name)"
        case .notFound: return "모음을 찾을 수 없습니다"
        case .folderInUse(let name): return "다른 모음('\(name)')이 같은 보관 폴더를 씁니다"
        }
    }
}

/// 이름·폴더 규칙. 비교는 NFC + 소문자(SQLite NOCASE는 ASCII만 접는다), 폴더는 APFS 기본(대소문자 무시)에 맞춰 같은 키로 본다.
nonisolated enum ArchiveCollectionName {
    static let maxLength = 60

    static func normalize(_ raw: String) -> String? {
        let scalars = raw.precomposedStringWithCanonicalMapping.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let collapsed = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
    }

    static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    /// 폴더 이름 한 칸 — 경로 구분자·콜론은 '-', 앞뒤 공백·점 제거, 비면 "모음".
    static func folderName(_ name: String) -> String {
        let base = normalize(name) ?? ""
        var cleaned = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " .")).trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned == ".." { return "모음" }
        // 중복 정리 보관함 폴더 이름은 모음 폴더로 쓰지 않는다(보관함과 섞이지 않게).
        return key(cleaned) == key(ArchiveQuarantine.folderName) ? cleaned + " (모음)" : cleaned
    }

    static func folderKey(_ folder: String) -> String { key(folder) }
}

nonisolated extension ArchiveStore {
    static let legacyCollectionsKey = "migration.legacyCollections.v1"

    // MARK: 조회

    func collections() throws -> [ArchiveCollection] {
        try db.perform { try $0.query("SELECT * FROM collections ORDER BY updated_at DESC") }.map(Self.collection(from:))
    }

    func collection(id: String) throws -> ArchiveCollection? {
        try db.perform { try $0.query("SELECT * FROM collections WHERE id = ?", [.text(id)]) }.first.map(Self.collection(from:))
    }

    /// 모음의 파일 — 촬영일(없으면 수신일) 순.
    func members(of collectionID: String) throws -> [ArchiveFileRecord] {
        let columns = Self.fileColumns.split(separator: ",").map { "f." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ", ")
        return try db.perform {
            try $0.query("""
                SELECT \(columns) FROM collection_members m JOIN file_records f ON f.id = m.file_id
                WHERE m.collection_id = ? ORDER BY COALESCE(f.capture_date, f.received_at), f.file_name
                """, [.text(collectionID)])
        }.map(Self.record(from:))
    }

    func membershipSources(of collectionID: String) throws -> [String: ArchiveMembershipSource] {
        try Dictionary(db.perform { try $0.query("SELECT file_id, source FROM collection_members WHERE collection_id = ?", [.text(collectionID)]) }
            .compactMap { row in row.string("file_id").map { ($0, ArchiveMembershipSource(rawValue: row.string("source") ?? "") ?? .user) } },
            uniquingKeysWith: { a, _ in a })
    }

    /// 파일별 소속 모음 이름 — 트레이 행·상세에 보인다.
    func collectionNamesByFile() throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for row in try db.perform({ try $0.query("""
            SELECT m.file_id, c.name FROM collection_members m JOIN collections c ON c.id = m.collection_id ORDER BY c.name
            """) }) {
            if let file = row.string("file_id"), let name = row.string("name") { result[file, default: []].append(name) }
        }
        return result
    }

    /// 사용자 결정(직접 지정·규칙 승인)이 있는 파일 — 자동 묶음 제안에서 뺀다(사용자 지정 우선).
    func userAssignedFileIDs() throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT DISTINCT file_id FROM collection_members WHERE source IN ('user','rule')") }
            .compactMap { $0.string("file_id") })
    }

    /// 모음별 제외(사용자가 뺀) 파일 — 규칙이 다시 제안하지 않게.
    func collectionExclusions() throws -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for row in try db.perform({ try $0.query("SELECT collection_id, file_id FROM collection_exclusions") }) {
            if let c = row.string("collection_id"), let f = row.string("file_id") { result[c, default: []].insert(f) }
        }
        return result
    }

    func collectionSummaries() throws -> [ArchiveCollectionSummary] {
        let collections = try self.collections()
        guard !collections.isEmpty else { return [] }
        let inbox = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        let rows = try db.perform { try $0.query("""
            SELECT m.collection_id AS cid, COUNT(*) AS n, SUM(f.lifecycle IN (\(inbox))) AS inbox, SUM(f.lifecycle = 'ARCHIVED') AS archived,
                SUM(f.size) AS bytes, MIN(COALESCE(f.capture_date, f.received_at)) AS first, MAX(COALESCE(f.capture_date, f.received_at)) AS last,
                SUM(f.gps_lat IS NOT NULL) AS gps, SUM(m.source = 'user') AS su, SUM(m.source = 'rule') AS sr, SUM(m.source = 'legacy') AS sl,
                SUM(f.primary_collection_id = m.collection_id) AS stored
            FROM collection_members m JOIN file_records f ON f.id = m.file_id GROUP BY m.collection_id
            """) }
        let covers = try db.perform { try $0.query("""
            SELECT m.collection_id AS cid, COALESCE(f.current_path, f.last_known_path) AS path FROM collection_members m
            JOIN file_records f ON f.id = m.file_id WHERE f.is_directory = 0 GROUP BY m.collection_id HAVING MIN(COALESCE(f.capture_date, f.received_at))
            """) }
        let coverByID = Dictionary(covers.compactMap { r in r.string("cid").map { ($0, r.string("path")) } }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(rows.compactMap { r in r.string("cid").map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        return collections.map { c in
            let r = byID[c.id]
            var sources: [ArchiveMembershipSource: Int] = [:]
            for (key, source) in [("su", ArchiveMembershipSource.user), ("sr", .rule), ("sl", .legacy)] {
                if let n = r?.int(key), n > 0 { sources[source] = Int(n) }
            }
            return ArchiveCollectionSummary(collection: c, count: Int(r?.int("n") ?? 0), inboxCount: Int(r?.int("inbox") ?? 0),
                                            archivedCount: Int(r?.int("archived") ?? 0), totalBytes: r?.int("bytes") ?? 0,
                                            firstDate: r?.date("first"), lastDate: r?.date("last"), gpsCount: Int(r?.int("gps") ?? 0),
                                            sources: sources, coverPath: coverByID[c.id] ?? nil, storedCount: Int(r?.int("stored") ?? 0))
        }
    }

    // MARK: 만들기 · 이름 · 정책

    @discardableResult
    func createCollection(name rawName: String, fileIDs: [String] = [], source: ArchiveMembershipSource = .user, reason: String? = nil,
                          origin: ArchiveCollectionOrigin = .user, legacyKey: String? = nil, archiveFolder: String? = nil,
                          now: Date = Date()) throws -> ArchiveCollection {
        guard let name = ArchiveCollectionName.normalize(rawName) else { throw ArchiveCollectionError.emptyName }
        let collection = ArchiveCollection(id: UUID().uuidString, name: name, note: nil, coverFileID: nil, archiveFolder: archiveFolder,
                                           dateSubfolders: false, origin: origin, createdAt: now, updatedAt: now)
        try db.transaction { db in
            if let existing = try self.collectionNamed(name) { throw ArchiveCollectionError.duplicateName(existing.name) }
            try db.execute("""
                INSERT INTO collections (id, name, name_key, note, cover_file_id, archive_folder, date_subfolders, origin, legacy_key, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                """, [.text(collection.id), .text(name), .text(ArchiveCollectionName.key(name)), .null, .null, ArchiveSQLValue(archiveFolder),
                      .int(0), .text(origin.rawValue), ArchiveSQLValue(legacyKey), ArchiveSQLValue(now), ArchiveSQLValue(now)])
            try self.writeMembers(collectionID: collection.id, fileIDs: fileIDs, source: source, reason: reason, now: now)
        }
        return collection
    }

    /// 이름만 바꾼다 — ID·소속·보관 폴더는 그대로(파일을 옮기지 않는다).
    func renameCollection(id: String, to rawName: String, now: Date = Date()) throws {
        guard let name = ArchiveCollectionName.normalize(rawName) else { throw ArchiveCollectionError.emptyName }
        try db.transaction { db in
            guard try self.collection(id: id) != nil else { throw ArchiveCollectionError.notFound }
            if let existing = try self.collectionNamed(name), existing.id != id { throw ArchiveCollectionError.duplicateName(existing.name) }
            try db.execute("UPDATE collections SET name = ?, name_key = ?, updated_at = ? WHERE id = ?",
                           [.text(name), .text(ArchiveCollectionName.key(name)), ArchiveSQLValue(now), .text(id)])
        }
    }

    func setDateSubfolders(id: String, _ on: Bool, now: Date = Date()) throws {
        try db.perform { try $0.execute("UPDATE collections SET date_subfolders = ?, updated_at = ? WHERE id = ?",
                                        [.int(on ? 1 : 0), ArchiveSQLValue(now), .text(id)]) }
    }

    /// 보관 폴더를 정한다(처음 보관할 때 또는 사용자가 직접 바꿀 때). 다른 모음이 같은 폴더를 쓰면 거부.
    func setArchiveFolder(id: String, _ rawFolder: String, now: Date = Date()) throws {
        let folder = ArchiveCollectionName.folderName(rawFolder)
        try db.transaction { db in
            for other in try self.collections() where other.id != id {
                if let used = other.archiveFolder, ArchiveCollectionName.folderKey(used) == ArchiveCollectionName.folderKey(folder) {
                    throw ArchiveCollectionError.folderInUse(other.name)
                }
            }
            try db.execute("UPDATE collections SET archive_folder = ?, updated_at = ? WHERE id = ?", [.text(folder), ArchiveSQLValue(now), .text(id)])
        }
    }

    /// 실제로 보관된 파일이 없는 모음의 보관 폴더를 비운다(다음 보관 때 이름에서 다시 정한다).
    func clearArchiveFolder(id: String, now: Date = Date()) throws {
        // 세부 모음이 있는 상위 모음의 폴더는 비우지 않는다(세부 모음 폴더가 그 안에 있다).
        try db.perform { try $0.execute("UPDATE collections SET archive_folder = NULL, updated_at = ? WHERE id = ? AND NOT EXISTS (SELECT 1 FROM collections c WHERE c.parent_id = ?)",
                                        [ArchiveSQLValue(now), .text(id), .text(id)]) }
    }

    // MARK: 소속 (단일 작성 경로)

    /// 파일을 모음에 넣는다. 직접 지정은 규칙·이전 연결을 "직접 지정"으로 올리고 제외 기록을 지운다.
    /// 규칙 제안은 사용자가 뺀(제외) 파일을 넣지 않는다.
    func addMembers(collectionID: String, fileIDs: [String], source: ArchiveMembershipSource = .user, reason: String? = nil,
                    now: Date = Date()) throws {
        try db.transaction { _ in
            guard try self.collection(id: collectionID) != nil else { throw ArchiveCollectionError.notFound }
            try self.writeMembers(collectionID: collectionID, fileIDs: fileIDs, source: source, reason: reason, now: now)
        }
    }

    /// 모음에서 뺀다(파일은 그대로). 다시 제안되지 않게 제외를 남긴다.
    /// 이 모음 폴더에 실제로 보관된 파일(물리 모음 = 이 모음)은 빼지 않는다 — Finder 위치와 어긋나므로 "다른 모음으로 이동"을 쓴다(v4).
    func removeMembers(collectionID: String, fileIDs: [String], now: Date = Date()) throws {
        try db.transaction { db in
            let stored = try self.storedFileIDs(in: collectionID).intersection(fileIDs)
            if !stored.isEmpty { throw ArchiveAssignmentError.storedInCollection(stored.count) }
            for id in fileIDs {
                try db.execute("DELETE FROM collection_members WHERE collection_id = ? AND file_id = ?", [.text(collectionID), .text(id)])
                try db.execute("INSERT OR IGNORE INTO collection_exclusions (collection_id, file_id, created_at) VALUES (?,?,?)",
                               [.text(collectionID), .text(id), ArchiveSQLValue(now)])
            }
            try db.execute("UPDATE collections SET updated_at = ? WHERE id = ?", [ArchiveSQLValue(now), .text(collectionID)])
        }
    }

    /// 모음 삭제 정책: 모음·소속·제외·규칙의 대상 지정만 지운다. 파일과 보관 폴더는 그대로.
    /// 이 모음 폴더에 실제로 보관된 파일이 있으면 지우지 않는다 — 먼저 다른 모음으로 옮긴다(v4, 모음 삭제 ≠ 파일 삭제).
    func deleteCollection(id: String) throws {
        try db.transaction { db in
            let stored = try self.storedFileIDs(in: id)
            if !stored.isEmpty { throw ArchiveAssignmentError.hasStoredFiles(stored.count) }
            let children = try db.scalarInt("SELECT COUNT(*) FROM collections WHERE parent_id = ?", [.text(id)])
            if children > 0 { throw ArchiveAssignmentError.hasSubgroups(Int(children)) }
            try db.execute("DELETE FROM collection_members WHERE collection_id = ?", [.text(id)])
            try db.execute("DELETE FROM collection_exclusions WHERE collection_id = ?", [.text(id)])
            try db.execute("UPDATE archive_rules SET target_collection_id = NULL WHERE target_collection_id = ?", [.text(id)])
            try db.execute("DELETE FROM collections WHERE id = ?", [.text(id)])
        }
    }

    /// source를 target에 합친다 — 소속은 합집합(더 강한 출처 유지), 규칙 대상은 target으로, source 모음은 지운다.
    func mergeCollection(_ sourceID: String, into targetID: String, now: Date = Date()) throws {
        guard sourceID != targetID else { return }
        try db.transaction { db in
            // 실제로 보관된 파일이 있는 모음은 지우며 합치지 않는다 — 화면은 실제 이동(재분류 계획)으로 합친다(v4).
            let stored = try self.storedFileIDs(in: sourceID)
            if !stored.isEmpty { throw ArchiveAssignmentError.hasStoredFiles(stored.count) }
            let children = try db.scalarInt("SELECT COUNT(*) FROM collections WHERE parent_id = ?", [.text(sourceID)])
            if children > 0 { throw ArchiveAssignmentError.hasSubgroups(Int(children)) }
            guard try self.collection(id: sourceID) != nil, try self.collection(id: targetID) != nil else { throw ArchiveCollectionError.notFound }
            for (file, source) in try self.membershipSources(of: sourceID) {
                try self.writeMembers(collectionID: targetID, fileIDs: [file], source: source, reason: "모음 합치기", now: now)
            }
            try db.execute("UPDATE archive_rules SET target_collection_id = ? WHERE target_collection_id = ?", [.text(targetID), .text(sourceID)])
            try db.execute("DELETE FROM collection_members WHERE collection_id = ?", [.text(sourceID)])
            try db.execute("DELETE FROM collection_exclusions WHERE collection_id = ?", [.text(sourceID)])
            try db.execute("DELETE FROM collections WHERE id = ?", [.text(sourceID)])
        }
    }

    /// 고른 파일을 새 모음으로 나눈다 — 새 모음에 직접 지정으로 넣고 원래 모음에서는 뺀다(제외 기록).
    @discardableResult
    func splitCollection(_ id: String, fileIDs: [String], newName: String, now: Date = Date()) throws -> ArchiveCollection {
        var created: ArchiveCollection?
        try db.transaction { _ in
            created = try self.createCollection(name: newName, fileIDs: fileIDs, reason: "모음 나누기", now: now)
            try self.removeMembers(collectionID: id, fileIDs: fileIDs, now: now)
        }
        return created!
    }

    // MARK: 이전 보관 폴더 연결 (한 번)

    /// v3 이전에 보관한 파일을 실제 폴더별 "이전 보관" 모음에 연결한다. 파일은 옮기지 않는다. 한 번만 실행(설정 표식) —
    /// 사용자가 지운 연결을 다시 만들지 않는다.
    @discardableResult
    func linkLegacyArchiveFolders(root: String, now: Date = Date()) throws -> Int {
        guard try setting(Self.legacyCollectionsKey) == nil else { return 0 }
        let archived = try files(where: "lifecycle = 'ARCHIVED' AND archive_path IS NOT NULL")
            .filter { !ArchiveQuarantine.contains($0.archivePath ?? "", root: root) }
        let base = root.hasSuffix("/") ? root : root + "/"
        let groups = Dictionary(grouping: archived) { record -> String in
            let directory = ((record.archivePath ?? "") as NSString).deletingLastPathComponent
            return directory.hasPrefix(base) ? String(directory.dropFirst(base.count)) : directory
        }
        var created = 0
        try db.transaction { _ in
            for (folder, records) in groups.sorted(by: { $0.key < $1.key }) {
                let label = folder.split(separator: "/").joined(separator: " ")
                var name = "\(label) (이전 보관)"
                var suffix = 2
                while try self.collectionNamed(name) != nil { name = "\(label) (이전 보관 \(suffix))"; suffix += 1 }
                try self.createCollection(name: name, fileIDs: records.map(\.id), source: .legacy, reason: "이전 보관 폴더 \(folder)",
                                          origin: .legacy, legacyKey: folder, now: now)
                created += 1
            }
            try self.setSetting(Self.legacyCollectionsKey, "\(created) collections / \(archived.count) files")
        }
        return created
    }

    // MARK: 내부

    private func collectionNamed(_ name: String) throws -> ArchiveCollection? {
        try db.perform { try $0.query("SELECT * FROM collections WHERE name_key = ?", [.text(ArchiveCollectionName.key(name))]) }
            .first.map(Self.collection(from:))
    }

    private func writeMembers(collectionID: String, fileIDs: [String], source: ArchiveMembershipSource, reason: String?, now: Date) throws {
        guard !fileIDs.isEmpty else { return }
        let existing = try membershipSources(of: collectionID)
        let excluded = try collectionExclusions()[collectionID] ?? []
        try db.perform { db in
            for id in Set(fileIDs) {
                if source == .user {
                    try db.execute("DELETE FROM collection_exclusions WHERE collection_id = ? AND file_id = ?", [.text(collectionID), .text(id)])
                } else if excluded.contains(id) {
                    continue
                }
                if let current = existing[id] {
                    guard source.rank > current.rank else { continue }
                    try db.execute("UPDATE collection_members SET source = ?, reason = COALESCE(?, reason) WHERE collection_id = ? AND file_id = ?",
                                   [.text(source.rawValue), ArchiveSQLValue(reason), .text(collectionID), .text(id)])
                } else {
                    try db.execute("INSERT INTO collection_members (collection_id, file_id, source, reason, created_at) VALUES (?,?,?,?,?)",
                                   [.text(collectionID), .text(id), .text(source.rawValue), ArchiveSQLValue(reason), ArchiveSQLValue(now)])
                }
            }
            try db.execute("UPDATE collections SET updated_at = ? WHERE id = ?", [ArchiveSQLValue(now), .text(collectionID)])
        }
    }

    static func collection(from row: ArchiveRow) -> ArchiveCollection {
        ArchiveCollection(id: row.string("id") ?? "", name: row.string("name") ?? "", note: row.string("note"),
                          coverFileID: row.string("cover_file_id"), archiveFolder: row.string("archive_folder"),
                          dateSubfolders: (row.int("date_subfolders") ?? 0) != 0,
                          origin: ArchiveCollectionOrigin(rawValue: row.string("origin") ?? "") ?? .user,
                          createdAt: row.date("created_at") ?? Date(), updatedAt: row.date("updated_at") ?? Date(),
                          legacyKey: row.string("legacy_key"), parentID: row.string("parent_id"))
    }
}
