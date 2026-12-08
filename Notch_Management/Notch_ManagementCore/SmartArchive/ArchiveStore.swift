import Foundation

// MARK: - Smart Archive — 저장소 (파일 레코드 · 수신함 · 분석 대기열 · 설정)
//
// 하나의 SQLite 파일. 경로는 주입한다(앱: Application Support/NotchIsland/SmartArchive, QA: NOTCH_QA_DATA_ROOT, 테스트: 메모리).
// 수신함 동기화는 "추가만" 한다 — 파일을 옮기거나 지우지 않는다. 사라진 파일은 삭제로 단정하지 않고 LEFT_TRAY로 둔다.

nonisolated final class ArchiveStore: @unchecked Sendable {
    let db: ArchiveDatabase

    init(database: ArchiveDatabase) throws {
        db = database
        try ArchiveSchema.migrate(database)
    }

    /// 메모리 DB — 테스트용.
    static func inMemory() throws -> ArchiveStore { try ArchiveStore(database: ArchiveDatabase(url: nil)) }

    // MARK: 파일 레코드

    static let fileColumns = """
    id, file_name, current_path, original_path, last_known_path, archive_path, size, is_directory, sha256, quick_hash,
    source, source_device, session_id, received_at, lifecycle, location_status, bookmark, volume_uuid, last_verified,
    uti, ext, capture_date, capture_offset, capture_source, gps_lat, gps_lon, fs_created, fs_modified, width, height,
    duration, analysis_state, analysis_attempts, analysis_error, category, tags, inbox_entered_at, inbox_entered_source
    """

    static let fileColumnCount = fileColumns.split(separator: ",").count

    func insert(_ record: ArchiveFileRecord) throws {
        try db.perform { db in
            try db.execute("INSERT INTO file_records (\(Self.fileColumns)) VALUES (\(Self.placeholders(Self.fileColumnCount)))",
                           Self.values(of: record))
        }
    }

    func update(_ record: ArchiveFileRecord) throws {
        let assignments = Self.fileColumns.split(separator: ",").dropFirst()
            .map { "\($0.trimmingCharacters(in: .whitespacesAndNewlines)) = ?" }.joined(separator: ", ")
        try db.perform { db in
            try db.execute("UPDATE file_records SET \(assignments) WHERE id = ?", Array(Self.values(of: record).dropFirst()) + [.text(record.id)])
        }
        try reindexHistory(fileID: record.id)
    }

    func file(id: String) throws -> ArchiveFileRecord? {
        try db.perform { try $0.query("SELECT \(Self.fileColumns) FROM file_records WHERE id = ?", [.text(id)]) }
            .first.map(Self.record(from:))
    }

    /// 경로로 찾는다 — Foundation 파일 URL은 한글 경로를 NFD(분해형)로, 송신 기기는 NFC로 줄 수 있어 두 형식을 모두 본다
    /// (SQLite는 바이트 비교). 실제 파일 경로 문자열은 바꾸지 않는다.
    func file(atPath path: String) throws -> ArchiveFileRecord? {
        let variants = Self.unicodeVariants(path)
        return try db.perform {
            try $0.query("SELECT \(Self.fileColumns) FROM file_records WHERE current_path IN (\(Self.placeholders(variants.count)))",
                         variants.map { .text($0) })
        }.first.map(Self.record(from:))
    }

    static func unicodeVariants(_ text: String) -> [String] {
        var seen: [String] = []
        for variant in [text, text.precomposedStringWithCanonicalMapping, text.decomposedStringWithCanonicalMapping]
        where !seen.contains(where: { $0.utf8.elementsEqual(variant.utf8) }) {
            seen.append(variant)
        }
        return seen
    }

    func files(where clause: String = "1", _ params: [ArchiveSQLValue] = [], orderBy: String = "received_at DESC",
               limit: Int? = nil) throws -> [ArchiveFileRecord] {
        let limitClause = limit.map { " LIMIT \($0)" } ?? ""
        return try db.perform {
            try $0.query("SELECT \(Self.fileColumns) FROM file_records WHERE \(clause) ORDER BY \(orderBy)\(limitClause)", params)
        }.map(Self.record(from:))
    }

    /// 현재 수신함(정리할 파일).
    func inboxFiles() throws -> [ArchiveFileRecord] {
        let states = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try files(where: "lifecycle IN (\(states)) AND current_path IS NOT NULL")
    }

    // MARK: 수신함 동기화

    /// File Tray 스캔 결과로 레코드를 맞춘다. 새 경로는 등록, 아는 경로는 크기만 갱신, 수신함에서 사라진 경로는
    /// 저장 폴더 안이면 LEFT_TRAY(파일이 그대로 있으면 건드리지 않음), 저장 폴더 밖(폴더 변경)이면 OUTSIDE_INBOX.
    /// 새 레코드의 수신함 유입 시각은 등록할 때 한 번만 정한다(폴더 시각 → 날짜 폴더 → 처음 본 시각). 아는 경로는 바꾸지 않는다.
    @discardableResult
    func syncInbox(_ files: [ArchiveInboxFile], root: String, now: Date = Date(),
                   exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                   calendar: Calendar = .current) throws -> ArchiveInboxSyncResult {
        try db.transaction { _ in
            var result = ArchiveInboxSyncResult()
            let present = Set(files.map(\.path))
            for file in files {
                if var known = try self.file(atPath: file.path) {
                    var changed = false
                    if known.size != file.size { known.size = file.size; changed = true }
                    if !known.lifecycle.isInInbox && !known.lifecycle.isMoving { known.lifecycle = .registered; changed = true }
                    if changed { try self.update(known); result.updated += 1 }
                } else {
                    try self.insert(Self.newRecord(for: file, now: now, root: root, calendar: calendar))
                    result.inserted += 1
                }
            }
            for record in try self.inboxFiles() where !present.contains(record.currentPath ?? "") {
                guard let path = record.currentPath else { continue }
                let underRoot = Self.isPath(path, inside: root)
                if underRoot && exists(path) { continue }
                var departed = record
                departed.lastKnownPath = path
                if underRoot {
                    departed.lifecycle = .leftTray
                    departed.currentPath = nil
                    departed.locationStatus = .unknown
                } else {
                    departed.lifecycle = .outsideInbox
                    departed.locationStatus = exists(path) ? .verified : .unknown
                    if !exists(path) { departed.currentPath = nil }
                }
                try self.update(departed)
                result.departed += 1
            }
            return result
        }
    }

    /// 사용자가 트레이에서 직접 지운 파일(✕·비우기) — 이력은 남기고 파일 레코드만 REMOVED.
    func markRemoved(paths: [String], now: Date = Date()) throws {
        try markDeparted(paths: paths, lifecycle: .removed, location: .missing)
    }

    /// 트레이에서 바깥으로 끌어 옮긴 파일 — 삭제가 아니다.
    func markLeftTray(paths: [String]) throws {
        try markDeparted(paths: paths, lifecycle: .leftTray, location: .unknown)
    }

    private func markDeparted(paths: [String], lifecycle: ArchiveLifecycle, location: ArchiveLocationStatus) throws {
        try db.transaction { _ in
            for path in paths {
                guard var record = try self.file(atPath: path), !record.lifecycle.isMoving else { continue }
                record.lastKnownPath = path
                record.currentPath = nil
                record.lifecycle = lifecycle
                record.locationStatus = location
                try self.update(record)
            }
        }
    }

    static func newRecord(for file: ArchiveInboxFile, id: String = UUID().uuidString, now: Date = Date(), root: String? = nil,
                          calendar: Calendar = .current) -> ArchiveFileRecord {
        let ext = (file.name as NSString).pathExtension.lowercased()
        let entry = ArchiveInboxEntry.resolve(addedToDirectory: file.addedToDirectoryAt, path: file.path, root: root, now: now,
                                              calendar: calendar, fallback: .observed)
        return ArchiveFileRecord(
            id: id, fileName: file.name, currentPath: file.path, originalPath: file.path, lastKnownPath: file.path,
            archivePath: nil, size: file.size, isDirectory: file.isDirectory, sha256: nil, quickHash: nil,
            source: file.origin == nil ? .dropped : .received, sourceDevice: file.origin, sessionID: nil,
            receivedAt: file.addedAt, lifecycle: .registered, locationStatus: .verified, bookmark: nil, volumeUUID: nil,
            lastVerified: nil, metadata: ArchiveMetadata(ext: ext), analysisState: file.isDirectory ? .skipped : .pending,
            analysisAttempts: 0, analysisError: nil, category: nil, tags: [], inboxEnteredAt: entry.date, inboxEnteredSource: entry.source)
    }

    /// v1에서 넘어와 유입 시각이 비어 있는 수신함 레코드를 채운다(마이그레이션 SQL이 전송 수신 시각을 먼저 채운다).
    /// 근거: 폴더에 들어온 시각 → 날짜 폴더 → 없으면 `unknown`(값은 지금 — 실제 유입 시각이 아님을 출처로 표시). 생성일은 쓰지 않는다.
    @discardableResult
    func backfillInboxEntries(now: Date = Date(), calendar: Calendar = .current, root: String,
                              dateAdded: (String) -> Date?) throws -> Int {
        let states = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        let pending = try files(where: "inbox_entered_at IS NULL AND lifecycle IN (\(states))")
        guard !pending.isEmpty else { return 0 }
        try db.transaction { db in
            for record in pending {
                let entry = ArchiveInboxEntry.resolve(addedToDirectory: record.currentPath.flatMap(dateAdded), path: record.currentPath,
                                                      root: root, now: now, calendar: calendar, fallback: .unknown)
                try db.execute("UPDATE file_records SET inbox_entered_at = ?, inbox_entered_source = ? WHERE id = ? AND inbox_entered_at IS NULL",
                               [ArchiveSQLValue(entry.date), .text(entry.source.rawValue), .text(record.id)])
            }
        }
        return pending.count
    }

    static func isPath(_ path: String, inside root: String) -> Bool {
        let base = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(base)
    }

    // MARK: 분석 대기열

    /// 분석할 파일 — 대기 중이거나(재시작 복원 포함) 실패 3회 미만.
    func pendingAnalysis(limit: Int) throws -> [ArchiveFileRecord] {
        let states = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try files(where: "current_path IS NOT NULL AND lifecycle IN (\(states)) AND (analysis_state = 'pending' OR (analysis_state = 'failed' AND analysis_attempts < 3))",
                         orderBy: "received_at ASC", limit: limit)
    }

    /// 분석 결과는 분석 열만 고친다(한 문장) — 레코드 전체를 다시 쓰면 그 사이의 ✕ 삭제·아카이브 이동 상태를 덮어쓴다
    /// (앱 테스트에서 재현: 분석이 REMOVED를 지워 LEFT_TRAY로 바뀜).
    func saveAnalysis(id: String, metadata m: ArchiveMetadata, sha256: String?, quickHash: String?, error: String?) throws {
        try db.perform { db in
            try db.execute("""
                UPDATE file_records SET uti = ?, ext = ?, capture_date = ?, capture_offset = ?, capture_source = ?, gps_lat = ?,
                    gps_lon = ?, fs_created = ?, fs_modified = ?, width = ?, height = ?, duration = ?,
                    sha256 = COALESCE(sha256, ?), quick_hash = COALESCE(?, quick_hash),
                    analysis_attempts = analysis_attempts + 1, analysis_state = ?, analysis_error = ?
                WHERE id = ?
                """, [ArchiveSQLValue(m.uti), .text(m.ext), ArchiveSQLValue(m.captureDate), ArchiveSQLValue(m.captureOffset),
                      .text(m.captureSource.rawValue), ArchiveSQLValue(m.latitude), ArchiveSQLValue(m.longitude),
                      ArchiveSQLValue(m.fsCreated), ArchiveSQLValue(m.fsModified), ArchiveSQLValue(m.width), ArchiveSQLValue(m.height),
                      ArchiveSQLValue(m.duration), ArchiveSQLValue(sha256), ArchiveSQLValue(quickHash),
                      .text(error == nil ? ArchiveAnalysisState.done.rawValue : ArchiveAnalysisState.failed.rawValue),
                      ArchiveSQLValue(error), .text(id)])
        }
    }

    // MARK: 설정

    func setting(_ key: String) throws -> String? {
        try db.perform { try $0.query("SELECT value FROM settings WHERE key = ?", [.text(key)]) }.first?.string("value")
    }

    func setSetting(_ key: String, _ value: String?) throws {
        try db.perform { db in
            if let value {
                try db.execute("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                               [.text(key), .text(value)])
            } else {
                try db.execute("DELETE FROM settings WHERE key = ?", [.text(key)])
            }
        }
    }

    // MARK: 직렬화

    static func values(of r: ArchiveFileRecord) -> [ArchiveSQLValue] {
        let m = r.metadata
        return [
            .text(r.id), .text(r.fileName), ArchiveSQLValue(r.currentPath), .text(r.originalPath), .text(r.lastKnownPath),
            ArchiveSQLValue(r.archivePath), .int(r.size), ArchiveSQLValue(r.isDirectory), ArchiveSQLValue(r.sha256),
            ArchiveSQLValue(r.quickHash), .text(r.source.rawValue), ArchiveSQLValue(r.sourceDevice), ArchiveSQLValue(r.sessionID),
            ArchiveSQLValue(r.receivedAt), .text(r.lifecycle.rawValue), .text(r.locationStatus.rawValue), ArchiveSQLValue(r.bookmark),
            ArchiveSQLValue(r.volumeUUID), ArchiveSQLValue(r.lastVerified), ArchiveSQLValue(m.uti), .text(m.ext),
            ArchiveSQLValue(m.captureDate), ArchiveSQLValue(m.captureOffset), .text(m.captureSource.rawValue),
            ArchiveSQLValue(m.latitude), ArchiveSQLValue(m.longitude), ArchiveSQLValue(m.fsCreated), ArchiveSQLValue(m.fsModified),
            ArchiveSQLValue(m.width), ArchiveSQLValue(m.height), ArchiveSQLValue(m.duration), .text(r.analysisState.rawValue),
            .int(Int64(r.analysisAttempts)), ArchiveSQLValue(r.analysisError), ArchiveSQLValue(r.category),
            .text(r.tags.joined(separator: "\n")), ArchiveSQLValue(r.inboxEnteredAt), ArchiveSQLValue(r.inboxEnteredSource?.rawValue),
        ]
    }

    static func record(from row: ArchiveRow) -> ArchiveFileRecord {
        let metadata = ArchiveMetadata(
            uti: row.string("uti"), ext: row.string("ext") ?? "", captureDate: row.date("capture_date"),
            captureOffset: row.string("capture_offset"),
            captureSource: ArchiveCaptureSource(rawValue: row.string("capture_source") ?? "") ?? .unknown,
            latitude: row.double("gps_lat"), longitude: row.double("gps_lon"), fsCreated: row.date("fs_created"),
            fsModified: row.date("fs_modified"), width: row.int("width").map(Int.init), height: row.int("height").map(Int.init),
            duration: row.double("duration"))
        return ArchiveFileRecord(
            id: row.string("id") ?? "", fileName: row.string("file_name") ?? "", currentPath: row.string("current_path"),
            originalPath: row.string("original_path") ?? "", lastKnownPath: row.string("last_known_path") ?? "",
            archivePath: row.string("archive_path"), size: row.int("size") ?? 0, isDirectory: (row.int("is_directory") ?? 0) != 0,
            sha256: row.string("sha256"), quickHash: row.string("quick_hash"),
            source: ArchiveFileSource(rawValue: row.string("source") ?? "") ?? .legacy, sourceDevice: row.string("source_device"),
            sessionID: row.string("session_id"), receivedAt: row.date("received_at") ?? Date(timeIntervalSince1970: 0),
            lifecycle: ArchiveLifecycle(rawValue: row.string("lifecycle") ?? "") ?? .registered,
            locationStatus: ArchiveLocationStatus(rawValue: row.string("location_status") ?? "") ?? .unknown,
            bookmark: row.data("bookmark"), volumeUUID: row.string("volume_uuid"), lastVerified: row.date("last_verified"),
            metadata: metadata, analysisState: ArchiveAnalysisState(rawValue: row.string("analysis_state") ?? "") ?? .pending,
            analysisAttempts: Int(row.int("analysis_attempts") ?? 0), analysisError: row.string("analysis_error"),
            category: row.string("category"),
            tags: (row.string("tags") ?? "").split(separator: "\n").map(String.init),
            inboxEnteredAt: row.date("inbox_entered_at"),
            inboxEnteredSource: row.string("inbox_entered_source").flatMap(ArchiveInboxEntrySource.init(rawValue:)))
    }
}
