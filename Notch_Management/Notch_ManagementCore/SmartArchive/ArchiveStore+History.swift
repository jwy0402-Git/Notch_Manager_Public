import Foundation

// MARK: - Smart Archive — 송수신 이력 · 검색 · 삭제
//
// 영구 이력은 NotchBridge 엔진을 바꾸지 않고 끝난 전송(완료·실패·취소)의 기록을 받아 쌓는다(전송 ID로 upsert —
// 재시도는 같은 ID라 행이 늘지 않는다). 엔진의 최근 기록(최대 200건)과 별개라 무기한 남는다.
// 사용자가 지운 항목은 tombstone으로 남겨, 엔진 기록에서 다시 만들어지지 않게 한다.

nonisolated enum ArchiveHistoryScope: Equatable, Sendable {
    case items([String])
    case dateRange(Date, Date)
    case direction(ArchiveDirection)
    case all
}

nonisolated struct ArchiveDeletionImpact: Equatable, Sendable {
    var items = 0
    var sessions = 0
}

nonisolated extension ArchiveStore {
    static let legacyImportKey = "migration.legacyTransferHistory.v1"

    // MARK: 기록

    /// 끝난 전송 하나를 이력에 반영한다. 진행 중인 전송은 반영하지 않는다(false). 지운 항목은 다시 만들지 않는다.
    @discardableResult
    func commitTransfer(_ record: BridgeTransferRecord, localDevice: String,
                        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> Bool {
        guard let result = Self.result(of: record.state) else { return false }
        return try db.transaction { db in
            let itemIDs = record.files.indices.map { "\(record.id.uuidString)#\($0)" }
            let tombstoned = try Set(db.query("SELECT item_id FROM transfer_tombstones WHERE item_id IN (\(Self.placeholders(itemIDs.count)))",
                                              itemIDs.map { .text($0) }).compactMap { $0.string("item_id") })
            guard tombstoned.count < itemIDs.count else { return false }
            let direction = ArchiveDirection(record.direction)
            try db.execute("""
                INSERT INTO transfer_sessions (id, direction, peer_alias, peer_fingerprint, local_device, started_at, completed_at,
                    file_count, total_bytes, result, error_code) VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET completed_at = excluded.completed_at, result = excluded.result,
                    error_code = excluded.error_code, peer_alias = excluded.peer_alias
                """, [.text(record.id.uuidString), .text(direction.rawValue), .text(record.peerAlias), .text(record.peerFingerprint),
                      .text(localDevice), ArchiveSQLValue(record.createdAt), ArchiveSQLValue(record.updatedAt),
                      .int(Int64(record.files.count)), .int(record.totalBytes), .text(result.rawValue),
                      ArchiveSQLValue(record.errorCode?.rawValue)])
            for (index, file) in record.files.enumerated() where !tombstoned.contains(itemIDs[index]) {
                let fileID = try self.linkFile(file, direction: direction, result: result, record: record, exists: exists)
                try db.execute("""
                    INSERT INTO transfer_items (id, session_id, file_id, file_name, size, mime, ext, transferred_at, source_path,
                        destination_path, status, error_code, sha256) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET file_id = COALESCE(excluded.file_id, transfer_items.file_id),
                        transferred_at = excluded.transferred_at, destination_path = excluded.destination_path,
                        status = excluded.status, error_code = excluded.error_code, sha256 = COALESCE(excluded.sha256, transfer_items.sha256)
                    """, [.text(itemIDs[index]), .text(record.id.uuidString), ArchiveSQLValue(fileID), .text(file.fileName),
                          .int(file.size), .text(file.mimeType), .text((file.fileName as NSString).pathExtension.lowercased()),
                          ArchiveSQLValue(record.updatedAt), ArchiveSQLValue(direction == .sent ? file.path : nil),
                          ArchiveSQLValue(direction == .received ? file.path : nil), .text(result.rawValue),
                          ArchiveSQLValue(record.errorCode?.rawValue), ArchiveSQLValue(file.sha256)])
            }
            try self.reindexItems(itemIDs.filter { !tombstoned.contains($0) })
            return true
        }
    }

    /// 수신 완료 파일은 확정 경로의 파일 레코드에 잇는다(없으면 만든다). 송신은 아는 파일일 때만 잇는다.
    private func linkFile(_ file: BridgeTransferFile, direction: ArchiveDirection, result: ArchiveTransferResult,
                          record: BridgeTransferRecord, exists: (String) -> Bool) throws -> String? {
        guard let path = file.path else { return nil }
        if var known = try self.file(atPath: path) {
            if direction == .received {
                known.source = .received
                known.sourceDevice = record.peerAlias
                known.sessionID = record.id.uuidString
                if known.sha256 == nil { known.sha256 = file.sha256 }
                if known.inboxEnteredAt == nil, result == .completed {
                    known.inboxEnteredAt = record.updatedAt
                    known.inboxEnteredSource = .transfer
                }
                try update(known)
            }
            return known.id
        }
        guard direction == .received, result == .completed, exists(path) else { return nil }
        var created = Self.newRecord(for: ArchiveInboxFile(path: path, name: (path as NSString).lastPathComponent,
                                                           size: file.size, addedAt: record.updatedAt,
                                                           origin: record.peerAlias, isDirectory: false))
        created.sha256 = file.sha256
        created.sessionID = record.id.uuidString
        created.inboxEnteredAt = record.updatedAt
        created.inboxEnteredSource = .transfer
        try insert(created)
        return created.id
    }

    /// 이전 버전의 엔진 기록(transfer-history.json)을 한 번만 옮긴다. 이미 옮겼으면 아무것도 하지 않는다.
    @discardableResult
    func importLegacyHistory(_ records: [BridgeTransferRecord], localDevice: String,
                             exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> (imported: Int, skipped: Int) {
        guard try setting(Self.legacyImportKey) == nil else { return (0, 0) }
        var imported = 0
        for record in records where try commitTransfer(record, localDevice: localDevice, exists: exists) { imported += 1 }
        try setSetting(Self.legacyImportKey, "\(imported)/\(records.count)")
        return (imported, records.count - imported)
    }

    static func result(of state: BridgeTransferState) -> ArchiveTransferResult? {
        switch state {
        case .completed: return .completed
        case .failed: return .failed
        case .cancelled: return .cancelled
        default: return nil
        }
    }

    // MARK: 검색

    func history(_ query: ArchiveHistoryQuery) throws -> [ArchiveHistoryEntry] {
        let (clause, params) = Self.whereClause(for: query)
        return try db.perform { db in
            try db.query("""
                SELECT i.*, s.direction, s.peer_alias, s.peer_fingerprint, f.current_path, f.archive_path, f.last_known_path, f.lifecycle,
                    f.location_status, f.category
                FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id
                LEFT JOIN file_records f ON f.id = i.file_id
                WHERE \(clause) ORDER BY i.transferred_at DESC, i.id LIMIT ? OFFSET ?
                """, params + [.int(Int64(query.limit)), .int(Int64(query.offset))])
        }.map(Self.entry(from:))
    }

    func historyCount(_ query: ArchiveHistoryQuery) throws -> Int {
        let (clause, params) = Self.whereClause(for: query)
        return Int(try db.perform { db in
            try db.scalarInt("""
                SELECT COUNT(*) FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id
                LEFT JOIN file_records f ON f.id = i.file_id WHERE \(clause)
                """, params)
        })
    }

    /// 검색어: 3글자 이상은 FTS5 trigram(한국어 부분 문자열), 더 짧으면 LIKE. 낱말마다 AND.
    static func whereClause(for query: ArchiveHistoryQuery) -> (String, [ArchiveSQLValue]) {
        var clauses: [String] = []
        var params: [ArchiveSQLValue] = []
        // 따옴표는 글자로 찾지 않는다(FTS 구문 문자) — 빼고 검색한다.
        // 색인 본문과 같은 정규화(NFC) — 파일 URL에서 온 한글은 NFD라 바이트가 달라 맞지 않았다.
        let terms = query.text.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\"", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        for term in terms where !term.isEmpty {
            if term.count >= 3 {
                clauses.append("i.id IN (SELECT item_id FROM history_fts WHERE history_fts MATCH ?)")
                params.append(.text("body:\"\(term)\""))
            } else {
                clauses.append("i.id IN (SELECT item_id FROM history_fts WHERE body LIKE ? ESCAPE '\\')")
                let escaped = term.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                params.append(.text("%\(escaped)%"))
            }
        }
        switch query.filter {
        case .all: break
        case .sent: clauses.append("s.direction = 'sent'")
        case .received: clauses.append("s.direction = 'received'")
        case .archived: clauses.append("f.lifecycle = 'ARCHIVED'")
        case .failed: clauses.append("i.status IN ('failed','cancelled')")
        }
        if let from = query.from { clauses.append("i.transferred_at >= ?"); params.append(ArchiveSQLValue(from)) }
        if let to = query.to { clauses.append("i.transferred_at < ?"); params.append(ArchiveSQLValue(to)) }
        if let min = query.minSize { clauses.append("i.size >= ?"); params.append(.int(min)) }
        if let max = query.maxSize { clauses.append("i.size <= ?"); params.append(.int(max)) }
        return (clauses.isEmpty ? "1" : clauses.joined(separator: " AND "), params)
    }

    // MARK: 색인

    func reindexHistory(fileID: String) throws {
        let ids = try db.perform { try $0.query("SELECT id FROM transfer_items WHERE file_id = ?", [.text(fileID)]) }
            .compactMap { $0.string("id") }
        try reindexItems(ids)
    }

    /// 검색 본문을 Swift에서 만들어 NFC로 정규화한다(경로 원문은 DB에 그대로 둔다).
    func reindexItems(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try db.perform { db in
            for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
                let marks = Self.placeholders(chunk.count)
                let params = chunk.map { ArchiveSQLValue.text($0) }
                try db.execute("DELETE FROM history_fts WHERE item_id IN (\(marks))", params)
                let rows = try db.query("""
                    SELECT i.id, i.file_name, i.ext, i.mime, i.source_path, i.destination_path, f.current_path, f.archive_path,
                        f.last_known_path, s.peer_alias, s.direction, f.category, f.tags
                    FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id
                    LEFT JOIN file_records f ON f.id = i.file_id WHERE i.id IN (\(marks))
                    """, params)
                try db.executeBatch("INSERT INTO history_fts (item_id, body) VALUES (?, ?)", rows: rows.map { row in
                    let fields = ["file_name", "ext", "mime", "source_path", "destination_path", "current_path", "archive_path",
                                  "last_known_path", "peer_alias", "category"].compactMap { row.string($0) }
                    let tags = (row.string("tags") ?? "").replacingOccurrences(of: "\n", with: " ")
                    let direction = row.string("direction") == "sent" ? "보냄 sent" : "받음 received"
                    let body = (fields + [tags, direction]).joined(separator: " ").precomposedStringWithCanonicalMapping
                    return [.text(row.string("id") ?? ""), .text(body)]
                })
            }
        }
    }

    // MARK: 삭제 (실제 파일은 건드리지 않는다)

    func deletionImpact(_ scope: ArchiveHistoryScope) throws -> ArchiveDeletionImpact {
        let ids = try itemIDs(in: scope)
        guard !ids.isEmpty else { return ArchiveDeletionImpact() }
        let sessions = try db.perform { db in
            try db.scalarInt("SELECT COUNT(DISTINCT session_id) FROM transfer_items WHERE id IN (\(Self.placeholders(ids.count)))",
                             ids.map { .text($0) })
        }
        return ArchiveDeletionImpact(items: ids.count, sessions: Int(sessions))
    }

    /// 이력만 지운다 — 파일·파일 레코드·아카이브 정보·규칙은 그대로다. 지운 항목은 tombstone으로 남긴다.
    @discardableResult
    func deleteHistory(_ scope: ArchiveHistoryScope, now: Date = Date()) throws -> ArchiveDeletionImpact {
        let impact = try deletionImpact(scope)
        let ids = try itemIDs(in: scope)
        guard !ids.isEmpty else { return impact }
        try db.transaction { db in
            for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
                let marks = Self.placeholders(chunk.count)
                try db.executeBatch("INSERT OR IGNORE INTO transfer_tombstones (item_id, deleted_at) VALUES (?, ?)",
                                    rows: chunk.map { [.text($0), ArchiveSQLValue(now)] })
                try db.execute("DELETE FROM history_fts WHERE item_id IN (\(marks))", chunk.map { .text($0) })
                try db.execute("DELETE FROM transfer_items WHERE id IN (\(marks))", chunk.map { .text($0) })
            }
            try db.execute("DELETE FROM transfer_sessions WHERE id NOT IN (SELECT DISTINCT session_id FROM transfer_items)")
        }
        return impact
    }

    private func itemIDs(in scope: ArchiveHistoryScope) throws -> [String] {
        try db.perform { db -> [String] in
            let rows: [ArchiveRow]
            switch scope {
            case .items(let ids):
                guard !ids.isEmpty else { return [] }
                rows = try db.query("SELECT id FROM transfer_items WHERE id IN (\(Self.placeholders(ids.count)))", ids.map { .text($0) })
            case .dateRange(let from, let to):
                rows = try db.query("SELECT id FROM transfer_items WHERE transferred_at >= ? AND transferred_at < ?",
                                    [ArchiveSQLValue(from), ArchiveSQLValue(to)])
            case .direction(let direction):
                rows = try db.query("SELECT i.id FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id WHERE s.direction = ?",
                                    [.text(direction.rawValue)])
            case .all:
                rows = try db.query("SELECT id FROM transfer_items")
            }
            return rows.compactMap { $0.string("id") }
        }
    }

    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: max(count, 1)).joined(separator: ",")
    }

    static func entry(from row: ArchiveRow) -> ArchiveHistoryEntry {
        let item = ArchiveTransferItem(
            id: row.string("id") ?? "", sessionID: row.string("session_id") ?? "", fileID: row.string("file_id"),
            fileName: row.string("file_name") ?? "", size: row.int("size") ?? 0, mime: row.string("mime") ?? "",
            ext: row.string("ext") ?? "", transferredAt: row.date("transferred_at") ?? Date(timeIntervalSince1970: 0),
            sourcePath: row.string("source_path"), destinationPath: row.string("destination_path"),
            status: ArchiveTransferResult(rawValue: row.string("status") ?? "") ?? .failed,
            errorCode: row.string("error_code"), sha256: row.string("sha256"))
        return ArchiveHistoryEntry(
            item: item, direction: ArchiveDirection(rawValue: row.string("direction") ?? "") ?? .received,
            peerAlias: row.string("peer_alias") ?? "", currentPath: row.string("current_path"),
            archivePath: row.string("archive_path"), lastKnownPath: row.string("last_known_path"),
            lifecycle: row.string("lifecycle").flatMap(ArchiveLifecycle.init(rawValue:)),
            locationStatus: row.string("location_status").flatMap(ArchiveLocationStatus.init(rawValue:)),
            category: row.string("category"), peerFingerprint: row.string("peer_fingerprint") ?? "")
    }
}
