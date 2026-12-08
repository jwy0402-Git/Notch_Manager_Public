import Foundation

// MARK: - Smart Archive — 수신함 표시 · 파일 없는 소속(Ghost) · 이미 보관된 내용 (v0.1.2_B3 동일 빌드 수리 2차, 스키마 v5)
//
// 수신함은 "정리할 파일" 작업 공간이다. 표시 여부는 파일 상태와 따로 둔다:
//   전송 상태(이력) · 보관 상태(lifecycle) · 수신함 표시(inbox_hidden_at) · 모음 소속(collection_members) · 실제 파일(경로·존재)
// "수신함에서 숨기기"는 DB 표시만 바꾼다 — 파일·소속·이력은 그대로다. 보관이 확정되면 파일이 보관 위치로 옮겨져 수신함에서 빠지고,
// 되돌리기로 수신함에 돌아오면 숨김을 풀어 다시 보인다(실제 상태로 재평가).
// Ghost 원인(실사용 DB로 확인): 이전 빌드의 ✕·삭제·비우기가 파일을 영구 삭제하고 레코드만 REMOVED로 바꿔, 모음 소속이 파일 없는 레코드를 가리켰다.
// 이제 파일 없는 소속은 숨기지 않고 "파일 없음"으로 보이며, 같은 내용(SHA-256)이 남아 있는지 함께 알린다. 정리는 사용자가 승인할 때만(저널 reassign).

/// 모음 소속인데 실제 파일이 없는 항목.
nonisolated struct ArchiveMissingMember: Equatable, Sendable, Identifiable {
    var id: String { fileID }
    var fileID: String
    var fileName: String
    var lifecycle: ArchiveLifecycle
    var lastKnownPath: String
    /// 같은 내용(SHA-256)으로 디스크에 남아 있는 다른 레코드.
    var twinID: String?
    var twinPath: String?
    /// 그 같은 내용의 파일이 이 모음 소속인가.
    var twinInCollection: Bool
}

/// 수신함 파일과 같은 내용이 이미 보관되어 있음.
nonisolated struct ArchiveArchivedTwin: Equatable, Sendable {
    var archivedID: String
    var archivedPath: String
    var collectionName: String?
}

nonisolated extension ArchiveStore {
    // MARK: 수신함 숨김

    /// 경로의 수신함 레코드를 숨기거나 다시 보이게 한다(파일은 건드리지 않음). 바뀐 레코드 수.
    @discardableResult
    func setInboxHidden(paths: [String], hidden: Bool, now: Date = Date()) throws -> Int {
        let states = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        var changed = 0
        try db.transaction { db in
            for path in Set(paths) {
                try db.execute("UPDATE file_records SET inbox_hidden_at = ? WHERE current_path = ? AND lifecycle IN (\(states))",
                               [hidden ? ArchiveSQLValue(now) : .null, .text(path)])
                changed += Int(try db.scalarInt("SELECT changes()"))
            }
        }
        return changed
    }

    /// 숨긴 수신함 파일의 경로.
    func hiddenInboxPaths() throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT current_path FROM file_records WHERE inbox_hidden_at IS NOT NULL AND current_path IS NOT NULL") }
            .compactMap { $0.string("current_path") })
    }

    /// 보관·되돌리기로 위치가 바뀐 레코드의 숨김을 푼다(이동 확정 트랜잭션 안에서 부른다).
    func clearInboxHidden(fileID: String) throws {
        try db.perform { try $0.execute("UPDATE file_records SET inbox_hidden_at = NULL WHERE id = ?", [.text(fileID)]) }
    }

    // MARK: 파일 없는 소속

    /// 모음 소속 중 실제 파일이 없는 레코드 — 같은 내용이 디스크에 남아 있으면 그 파일도 알린다.
    func missingMembers(of collectionID: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> [ArchiveMissingMember] {
        let members = try files(where: "id IN (SELECT file_id FROM collection_members WHERE collection_id = ?)", [.text(collectionID)])
        let memberIDs = Set(members.map(\.id))
        var result: [ArchiveMissingMember] = []
        for record in members {
            let path = record.currentPath
            let missing = path == nil || record.locationStatus == .missing || !(path.map(exists) ?? false)
            guard missing, !record.lifecycle.isMoving, record.lifecycle != .quarantined else { continue }
            var twin: ArchiveFileRecord?
            if let sha = record.sha256 {
                twin = try files(where: "sha256 = ? AND id <> ? AND current_path IS NOT NULL AND lifecycle NOT IN ('REMOVED','DELETED')",
                                 [.text(sha), .text(record.id)], orderBy: "lifecycle = 'ARCHIVED' DESC, received_at DESC")
                    .first { $0.currentPath.map(exists) ?? false }
            }
            result.append(ArchiveMissingMember(fileID: record.id, fileName: record.fileName, lifecycle: record.lifecycle,
                                               lastKnownPath: path ?? record.lastKnownPath, twinID: twin?.id, twinPath: twin?.currentPath,
                                               twinInCollection: twin.map { memberIDs.contains($0.id) } ?? false))
        }
        return result.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    // MARK: 이미 보관된 내용

    /// 수신함 파일 중 같은 내용(SHA-256)이 이미 보관된 것 — 경로 → 보관본.
    func archivedTwinsOfInbox() throws -> [String: ArchiveArchivedTwin] {
        let states = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        let rows = try db.perform {
            try $0.query("""
                SELECT r.current_path AS inbox_path, a.id AS archived_id, a.current_path AS archived_path,
                       (SELECT c.name FROM collections c WHERE c.id = a.primary_collection_id) AS collection_name
                FROM file_records r JOIN file_records a ON a.sha256 = r.sha256 AND a.id <> r.id AND a.lifecycle = 'ARCHIVED' AND a.current_path IS NOT NULL
                WHERE r.lifecycle IN (\(states)) AND r.current_path IS NOT NULL AND r.sha256 IS NOT NULL
                ORDER BY a.received_at DESC
                """)
        }
        var result: [String: ArchiveArchivedTwin] = [:]
        for row in rows {
            guard let path = row.string("inbox_path"), result[path] == nil, let id = row.string("archived_id"),
                  let archived = row.string("archived_path") else { continue }
            result[path] = ArchiveArchivedTwin(archivedID: id, archivedPath: archived, collectionName: row.string("collection_name"))
        }
        return result
    }
}
