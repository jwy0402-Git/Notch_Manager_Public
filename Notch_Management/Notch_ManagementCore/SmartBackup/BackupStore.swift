import Foundation

// MARK: - Smart Backup — 이 Mac의 상태(archive.sqlite v7 표)
//
// 기준은 외장 매체의 매니페스트(`BackupManifestStore`). 여기에는 대상·프로필·작업 기록·검사 요약·정리 작업·해시 캐시만 둔다.
// 같은 연결(ArchiveDatabase)을 선반과 함께 쓴다 — perform/transaction 안에서 해시·파일 복사를 하지 않는다.

nonisolated enum BackupSessionKind: String, Codable, Sendable { case backup, restore, cleanup, audit }

/// 작업 기록 한 줄(백업·복원·정리). 파일별 상세는 매체의 저널·세대 파일에 있다.
nonisolated struct BackupSessionRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var kind: BackupSessionKind
    var profileID: String?
    var profileRevision: Int?
    var profileSnapshot: BackupProfile?
    var destinationID: String?
    var backupRootID: String?
    var generationSequence: Int?
    var state: BackupJobState
    var startedAt: Date
    var completedAt: Date?
    var itemsTotal = 0
    var itemsCopied = 0
    var itemsReused = 0
    var itemsVerified = 0
    var itemsFailed = 0
    var bytesExpected: Int64 = 0
    var bytesWritten: Int64 = 0
    /// 화면용 요약(JSON — 예: 실패 항목·충돌·제외 사유).
    var summary: [String: String] = [:]
    var error: String?
}

nonisolated struct BackupScanRecord: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var rootPath: String
    var destinationID: String?
    var managed: Bool
    var state: BackupJobState
    var startedAt: Date
    var completedAt: Date?
    var report: DuplicateScanReport?
}

nonisolated final class BackupStore: @unchecked Sendable {
    let db: ArchiveDatabase

    init(database: ArchiveDatabase) throws {
        db = database
        try ArchiveSchema.migrate(db)
    }

    static func inMemory() throws -> BackupStore { try BackupStore(database: ArchiveDatabase(url: nil)) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    static func json<T: Encodable>(_ value: T?) -> ArchiveSQLValue {
        guard let value, let data = try? encoder.encode(value) else { return .null }
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private static func time(_ date: Date?) -> ArchiveSQLValue { date.map { .real($0.timeIntervalSince1970) } ?? .null }
    private static func date(_ row: ArchiveRow, _ name: String) -> Date? { row.double(name).map { Date(timeIntervalSince1970: $0) } }

    // MARK: 대상

    func save(_ d: BackupDestination, now: Date = Date()) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO backup_destinations (id, backup_root_id, volume_uuid, volume_name, mount_path, root_relative_path, bookmark,
                    file_system, capabilities_json, last_verified_at, availability, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET backup_root_id=excluded.backup_root_id, volume_uuid=excluded.volume_uuid,
                    volume_name=excluded.volume_name, mount_path=excluded.mount_path, root_relative_path=excluded.root_relative_path,
                    bookmark=excluded.bookmark, file_system=excluded.file_system, capabilities_json=excluded.capabilities_json,
                    last_verified_at=excluded.last_verified_at, availability=excluded.availability, updated_at=excluded.updated_at
                """, [.text(d.id), .text(d.backupRootID), ArchiveSQLValue(d.volumeUUID), .text(d.lastKnownVolumeName), .text(d.lastKnownMountPath),
                      .text(d.rootRelativePath), d.bookmark.map { .blob($0) } ?? .null, .text(d.fileSystem), Self.json(d.capabilities),
                      Self.time(d.lastVerifiedAt), .text(d.availability.rawValue), Self.time(d.createdAt), Self.time(now)])
        }
    }

    func destinations() throws -> [BackupDestination] {
        try db.perform { try $0.query("SELECT * FROM backup_destinations ORDER BY updated_at DESC") }.compactMap { r in
            guard let id = r.string("id"), let root = r.string("backup_root_id") else { return nil }
            return BackupDestination(
                id: id, backupRootID: root, volumeUUID: r.string("volume_uuid"), lastKnownVolumeName: r.string("volume_name") ?? "",
                lastKnownMountPath: r.string("mount_path") ?? "", rootRelativePath: r.string("root_relative_path") ?? "",
                bookmark: r.data("bookmark"), fileSystem: r.string("file_system") ?? "",
                capabilities: Self.decode(BackupCapabilities.self, r.string("capabilities_json")),
                lastVerifiedAt: Self.date(r, "last_verified_at"),
                availability: BackupAvailability(rawValue: r.string("availability") ?? "") ?? .offline,
                createdAt: Self.date(r, "created_at") ?? Date())
        }
    }

    func destination(id: String) throws -> BackupDestination? { try destinations().first { $0.id == id } }

    // MARK: 프로필

    func save(_ p: BackupProfile) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO backup_profiles (id, name, destination_id, profile_json, revision, enabled, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET name=excluded.name, destination_id=excluded.destination_id, profile_json=excluded.profile_json,
                    revision=excluded.revision, enabled=excluded.enabled, updated_at=excluded.updated_at
                """, [.text(p.id), .text(p.name), .text(p.destinationID), Self.json(p), .int(Int64(p.revision)), .int(p.enabled ? 1 : 0),
                      Self.time(p.createdAt), Self.time(p.updatedAt)])
        }
    }

    func profiles() throws -> [BackupProfile] {
        try db.perform { try $0.query("SELECT profile_json FROM backup_profiles ORDER BY updated_at DESC") }
            .compactMap { Self.decode(BackupProfile.self, $0.string("profile_json")) }
    }

    func deleteProfile(id: String) throws {
        try db.perform { try $0.execute("DELETE FROM backup_profiles WHERE id = ?", [.text(id)]) }
    }

    // MARK: 작업 기록

    func save(_ s: BackupSessionRecord) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO backup_sessions (id, kind, profile_id, profile_revision, profile_snapshot_json, destination_id, backup_root_id,
                    generation_sequence, state, started_at, completed_at, items_total, items_copied, items_reused, items_verified, items_failed,
                    bytes_expected, bytes_written, summary_json, error)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET state=excluded.state, completed_at=excluded.completed_at, generation_sequence=excluded.generation_sequence,
                    items_total=excluded.items_total, items_copied=excluded.items_copied, items_reused=excluded.items_reused,
                    items_verified=excluded.items_verified, items_failed=excluded.items_failed, bytes_expected=excluded.bytes_expected,
                    bytes_written=excluded.bytes_written, summary_json=excluded.summary_json, error=excluded.error
                """, [.text(s.id), .text(s.kind.rawValue), ArchiveSQLValue(s.profileID), s.profileRevision.map { .int(Int64($0)) } ?? .null,
                      Self.json(s.profileSnapshot), ArchiveSQLValue(s.destinationID), ArchiveSQLValue(s.backupRootID),
                      s.generationSequence.map { .int(Int64($0)) } ?? .null, .text(s.state.rawValue), Self.time(s.startedAt), Self.time(s.completedAt),
                      .int(Int64(s.itemsTotal)), .int(Int64(s.itemsCopied)), .int(Int64(s.itemsReused)), .int(Int64(s.itemsVerified)),
                      .int(Int64(s.itemsFailed)), .int(s.bytesExpected), .int(s.bytesWritten), Self.json(s.summary), ArchiveSQLValue(s.error)])
        }
    }

    func sessions(kind: BackupSessionKind? = nil, limit: Int = 200) throws -> [BackupSessionRecord] {
        let rows = try db.perform { db in
            try kind.map { try db.query("SELECT * FROM backup_sessions WHERE kind = ? ORDER BY started_at DESC LIMIT ?", [.text($0.rawValue), .int(Int64(limit))]) }
                ?? db.query("SELECT * FROM backup_sessions ORDER BY started_at DESC LIMIT ?", [.int(Int64(limit))])
        }
        return rows.compactMap { r in
            guard let id = r.string("id"), let kind = BackupSessionKind(rawValue: r.string("kind") ?? ""),
                  let state = BackupJobState(rawValue: r.string("state") ?? "") else { return nil }
            return BackupSessionRecord(
                id: id, kind: kind, profileID: r.string("profile_id"), profileRevision: r.int("profile_revision").map(Int.init),
                profileSnapshot: Self.decode(BackupProfile.self, r.string("profile_snapshot_json")), destinationID: r.string("destination_id"),
                backupRootID: r.string("backup_root_id"), generationSequence: r.int("generation_sequence").map(Int.init), state: state,
                startedAt: Self.date(r, "started_at") ?? Date(), completedAt: Self.date(r, "completed_at"),
                itemsTotal: Int(r.int("items_total") ?? 0), itemsCopied: Int(r.int("items_copied") ?? 0), itemsReused: Int(r.int("items_reused") ?? 0),
                itemsVerified: Int(r.int("items_verified") ?? 0), itemsFailed: Int(r.int("items_failed") ?? 0),
                bytesExpected: r.int("bytes_expected") ?? 0, bytesWritten: r.int("bytes_written") ?? 0,
                summary: Self.decode([String: String].self, r.string("summary_json")) ?? [:], error: r.string("error"))
        }
    }

    /// 앱이 중간에 끝나 진행 중으로 남은 작업을 `interrupted`로(시작할 때 한 번 — 매체 쪽 복구는 저널이 맡는다).
    @discardableResult
    func markStaleSessionsInterrupted(now: Date = Date()) throws -> Int {
        try db.perform { db in
            let active = "'scanning','analyzing','copying','verifying','committing','ready','created'"
            let n = try db.scalarInt("SELECT COUNT(*) FROM backup_sessions WHERE state IN (\(active))")
            try db.execute("UPDATE backup_sessions SET state = 'interrupted', completed_at = ? WHERE state IN (\(active))", [.real(now.timeIntervalSince1970)])
            return Int(n)
        }
    }

    // MARK: 검사 요약

    func save(_ s: BackupScanRecord) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO backup_scans (id, root_path, destination_id, managed, state, started_at, completed_at, report_json) VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET state=excluded.state, completed_at=excluded.completed_at, report_json=excluded.report_json
                """, [.text(s.id), .text(s.rootPath), ArchiveSQLValue(s.destinationID), .int(s.managed ? 1 : 0), .text(s.state.rawValue),
                      Self.time(s.startedAt), Self.time(s.completedAt), Self.json(s.report)])
        }
    }

    func scans(limit: Int = 50) throws -> [BackupScanRecord] {
        try db.perform { try $0.query("SELECT * FROM backup_scans ORDER BY started_at DESC LIMIT ?", [.int(Int64(limit))]) }.compactMap { r in
            guard let id = r.string("id"), let state = BackupJobState(rawValue: r.string("state") ?? "") else { return nil }
            return BackupScanRecord(id: id, rootPath: r.string("root_path") ?? "", destinationID: r.string("destination_id"),
                                    managed: (r.int("managed") ?? 0) != 0, state: state, startedAt: Self.date(r, "started_at") ?? Date(),
                                    completedAt: Self.date(r, "completed_at"), report: Self.decode(DuplicateScanReport.self, r.string("report_json")))
        }
    }

    // MARK: 정리 작업(일반 JSON — 형식은 BackupCleanup이 정한다)

    func saveCleanup(id: String, scanID: String?, destinationID: String?, backupRootID: String?, state: String, approvedAt: Date?,
                     startedAt: Date?, completedAt: Date?, entriesJSON: String, validationJSON: String?, resultJSON: String?) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO backup_cleanup_operations (id, scan_id, destination_id, backup_root_id, state, approved_at, started_at, completed_at,
                    entries_json, validation_json, result_json) VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET state=excluded.state, approved_at=excluded.approved_at, started_at=excluded.started_at,
                    completed_at=excluded.completed_at, validation_json=excluded.validation_json, result_json=excluded.result_json
                """, [.text(id), ArchiveSQLValue(scanID), ArchiveSQLValue(destinationID), ArchiveSQLValue(backupRootID), .text(state),
                      Self.time(approvedAt), Self.time(startedAt), Self.time(completedAt), .text(entriesJSON), ArchiveSQLValue(validationJSON),
                      ArchiveSQLValue(resultJSON)])
        }
    }

    func cleanupRows(limit: Int = 50) throws -> [ArchiveRow] {
        try db.perform { try $0.query("SELECT * FROM backup_cleanup_operations ORDER BY COALESCE(started_at, approved_at) DESC LIMIT ?", [.int(Int64(limit))]) }
    }
}

// MARK: - DB에 두는 해시 캐시(신뢰 조건: 경로·크기·수정 시각 ns·파일 식별자가 모두 같을 때만)

nonisolated final class DatabaseBackupHashCache: BackupHashCache, @unchecked Sendable {
    let db: ArchiveDatabase
    init(db: ArchiveDatabase) { self.db = db }

    func lookup(_ key: BackupHashCacheKey) -> String? {
        try? db.perform {
            try $0.query("SELECT sha256 FROM backup_hash_cache WHERE path = ? AND size = ? AND modified_ns = ? AND file_identity = ?",
                         [.text(key.path), .int(key.size), .int(key.modifiedNs), .text(key.fileIdentity ?? "")])
        }.first?.string("sha256")
    }

    func store(_ key: BackupHashCacheKey, sha256: String) {
        try? db.perform { db in
            // 같은 경로의 낡은 값은 지운다(파일이 바뀌면 키가 달라져 쌓이기만 하므로).
            try db.execute("DELETE FROM backup_hash_cache WHERE path = ?", [.text(key.path)])
            try db.execute("INSERT OR REPLACE INTO backup_hash_cache (path, size, modified_ns, file_identity, sha256, updated_at) VALUES (?,?,?,?,?,?)",
                           [.text(key.path), .int(key.size), .int(key.modifiedNs), .text(key.fileIdentity ?? ""), .text(sha256),
                            .real(Date().timeIntervalSince1970)])
        }
    }
}
