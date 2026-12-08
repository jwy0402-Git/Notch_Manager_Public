import Foundation

// MARK: - Smart Archive — 물리 소유 모음 · 재분류 상태 (v0.1.2_B3 동일 빌드 수리, 스키마 v4)
//
// 한 파일은 실제로 한 곳에만 있다. 그 위치를 정하는 모음이 "물리 모음"(primary_collection_id)이고, 다른 모음 소속은 가상이다(복사 없음).
//   이동(Move) = 물리 모음과 실제 경로를 바꾼다 · 추가(Add) = 소속만 더한다(경로 그대로).
// 재분류의 DB 변경(소속·제외·물리 모음·모음 이름/폴더)은 파일 이동이 확정되는 바로 그 트랜잭션에서 적용한다(ArchiveMover.commitLocation).
// 그래서 앱이 중간에 꺼져도 "Finder 위치"와 "DB 소속"이 어긋나지 않고, 복구·Undo가 같은 경로로 전·후 상태를 맞춘다.
// 적용은 여러 번 해도 결과가 같다(멱등) — 상태를 "덧붙이는" 대신 "이 값이어야 한다"로 적는다.

nonisolated struct ArchiveMembershipState: Codable, Equatable, Sendable {
    var collectionID: String
    /// nil이면 소속 없음.
    var source: String?
    var excluded: Bool
}

nonisolated struct ArchiveCollectionState: Codable, Equatable, Sendable {
    var collectionID: String
    var name: String
    var archiveFolder: String?
}

nonisolated struct ArchiveAssignmentState: Codable, Equatable, Sendable {
    var primaryCollectionID: String?
    var memberships: [ArchiveMembershipState] = []
    var collections: [ArchiveCollectionState] = []
}

nonisolated struct ArchiveAssignmentChange: Codable, Equatable, Sendable {
    var before: ArchiveAssignmentState
    var after: ArchiveAssignmentState

    /// Undo 작업은 전·후를 바꿔 적용한다.
    var reversed: ArchiveAssignmentChange { ArchiveAssignmentChange(before: after, after: before) }

    var json: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }

    static func decode(_ json: String?) -> ArchiveAssignmentChange? {
        guard let data = json?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ArchiveAssignmentChange.self, from: data)
    }
}

/// 모음의 실제 폴더(보관 위치 기준 상대 경로). 사용자 모음은 `archive_folder`, 이전 보관 모음은 아직 옮기지 않았으면 `legacy_key`.
nonisolated struct ArchivePhysicalFolder: Equatable, Sendable {
    var collectionID: String
    var name: String
    var folder: String
    /// 세부 모음이면 상위 모음(v5).
    var parentID: String? = nil
}

nonisolated extension Array where Element == ArchivePhysicalFolder {
    /// 폴더 충돌 검사에 쓸 다른 모음 폴더 — 자기 자신과, 상위·세부 모음 관계(하위 폴더가 정상인 관계)는 뺀다.
    func conflictMap(excluding collectionID: String?, parentID: String?) -> [String: String] {
        Dictionary(filter { f in
            f.collectionID != collectionID && (parentID == nil || f.collectionID != parentID) && (collectionID == nil || f.parentID != collectionID)
        }.map { (ArchiveCollectionName.folderKey($0.folder), $0.name) }, uniquingKeysWith: { a, _ in a })
    }
}

nonisolated enum ArchiveAssignmentError: Error, Equatable, CustomStringConvertible {
    case storedInCollection(Int)
    case hasStoredFiles(Int)
    case hasSubgroups(Int)

    var description: String {
        switch self {
        case .storedInCollection(let n):
            return "고른 파일 중 \(n)개는 이 모음 폴더에 실제로 보관되어 있습니다 — 빼려면 '다른 모음으로 이동'을 쓰세요(Finder 위치와 어긋나지 않게)"
        case .hasStoredFiles(let n):
            return "이 모음 폴더에 실제로 보관된 파일이 \(n)개 있습니다 — 먼저 다른 모음으로 옮긴 뒤 지울 수 있습니다(파일은 지우지 않습니다)"
        case .hasSubgroups(let n):
            return "이 모음에 세부 모음이 \(n)개 있습니다 — 세부 모음을 먼저 정리한 뒤 지우거나 합칠 수 있습니다(파일은 지우지 않습니다)"
        }
    }
}

nonisolated extension ArchiveStore {
    static let primaryBackfillKey = "migration.primaryCollections.v1"

    // MARK: 조회

    func primaryCollectionID(of fileID: String) throws -> String? {
        try db.perform { try $0.query("SELECT primary_collection_id FROM file_records WHERE id = ?", [.text(fileID)]) }
            .first?.string("primary_collection_id")
    }

    /// 파일 → 물리 모음(있는 것만).
    func primaryCollectionIDs() throws -> [String: String] {
        var result: [String: String] = [:]
        for row in try db.perform({ try $0.query("SELECT id, primary_collection_id FROM file_records WHERE primary_collection_id IS NOT NULL") }) {
            if let id = row.string("id"), let c = row.string("primary_collection_id") { result[id] = c }
        }
        return result
    }

    /// 이 모음 폴더에 실제로 보관된 파일(물리 모음 = 이 모음).
    func storedFileIDs(in collectionID: String) throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT id FROM file_records WHERE primary_collection_id = ?", [.text(collectionID)]) }
            .compactMap { $0.string("id") })
    }

    /// 모음별 실제 폴더 — 폴더 충돌(다른 모음·이전 보관 폴더와 겹침) 검사에 쓴다.
    func physicalFolders() throws -> [ArchivePhysicalFolder] {
        try db.perform { try $0.query("SELECT id, name, archive_folder, origin, legacy_key, parent_id FROM collections") }.compactMap { row in
            guard let id = row.string("id") else { return nil }
            let folder = row.string("archive_folder") ?? (row.string("origin") == ArchiveCollectionOrigin.legacy.rawValue ? row.string("legacy_key") : nil)
            return folder.map { ArchivePhysicalFolder(collectionID: id, name: row.string("name") ?? "", folder: $0, parentID: row.string("parent_id")) }
        }
    }

    /// 지금 상태를 적는다(전 상태). 모음 ID 목록의 소속·제외와 물리 모음, 그리고 `collectionStates`의 이름·폴더.
    func assignmentSnapshot(fileID: String, collectionIDs: [String], collectionStates: [String] = []) throws -> ArchiveAssignmentState {
        try db.perform { db in
            var seen = Set<String>()
            var memberships: [ArchiveMembershipState] = []
            for id in collectionIDs where seen.insert(id).inserted {
                let source = try db.query("SELECT source FROM collection_members WHERE collection_id = ? AND file_id = ?", [.text(id), .text(fileID)])
                    .first?.string("source")
                let excluded = try db.scalarInt("SELECT COUNT(*) FROM collection_exclusions WHERE collection_id = ? AND file_id = ?",
                                                [.text(id), .text(fileID)]) > 0
                memberships.append(ArchiveMembershipState(collectionID: id, source: source, excluded: excluded))
            }
            let states = try collectionStates.compactMap { id in
                try self.collection(id: id).map { ArchiveCollectionState(collectionID: $0.id, name: $0.name, archiveFolder: $0.archiveFolder) }
            }
            return ArchiveAssignmentState(primaryCollectionID: try self.primaryCollectionID(of: fileID), memberships: memberships, collections: states)
        }
    }

    /// 최근 작업(새것부터) — 이동 기록 화면.
    func recentOperations(limit: Int) throws -> [ArchiveOperation] {
        try operations(where: "id IN (SELECT id FROM archive_operations ORDER BY created_at DESC, id DESC LIMIT ?)", [.int(Int64(max(1, limit)))]).reversed()
    }

    // MARK: 재분류 변경 만들기

    /// 이동(Move · 합치기 · 나누기): 대상 모음에 직접 지정, 원래 모음(들)에서는 빼고 제외를 남긴다. 실제로 옮기면 물리 모음 = 대상.
    func moveChange(fileID: String, target: String, sources: [String], physical: Bool) throws -> ArchiveAssignmentChange {
        let before = try assignmentSnapshot(fileID: fileID, collectionIDs: [target] + sources.filter { $0 != target })
        var after = before
        after.memberships = before.memberships.map { m in
            if m.collectionID == target { return ArchiveMembershipState(collectionID: target, source: ArchiveMembershipSource.user.rawValue, excluded: false) }
            return m.source == nil ? m : ArchiveMembershipState(collectionID: m.collectionID, source: nil, excluded: true)
        }
        if physical { after.primaryCollectionID = target }
        return ArchiveAssignmentChange(before: before, after: after)
    }

    /// 모음 보관(보관하기): 소속은 그대로, 물리 모음 = 이 모음.
    func storeChange(fileID: String, collectionID: String) throws -> ArchiveAssignmentChange {
        let before = try assignmentSnapshot(fileID: fileID, collectionIDs: [])
        var after = before
        after.primaryCollectionID = collectionID
        return ArchiveAssignmentChange(before: before, after: after)
    }

    /// 이름 바꾸기(실제 폴더 포함): 모음 이름·폴더를 바꾸고 물리 모음은 그대로.
    func renameChange(fileID: String, collectionID: String, newName: String, newFolder: String) throws -> ArchiveAssignmentChange {
        let before = try assignmentSnapshot(fileID: fileID, collectionIDs: [], collectionStates: [collectionID])
        var after = before
        after.primaryCollectionID = collectionID
        after.collections = [ArchiveCollectionState(collectionID: collectionID, name: newName, archiveFolder: newFolder)]
        return ArchiveAssignmentChange(before: before, after: after)
    }

    // MARK: 적용 (멱등)

    /// 상태를 적용한다. 그 사이 지워진 모음은 건너뛴다. 이름은 다른 모음이 이미 쓰고 있으면 바꾸지 않는다(폴더는 바꾼다).
    func applyAssignment(_ state: ArchiveAssignmentState, fileID: String, now: Date = Date()) throws {
        try db.transaction { db in
            func exists(_ id: String) throws -> Bool { try db.scalarInt("SELECT COUNT(*) FROM collections WHERE id = ?", [.text(id)]) > 0 }
            for c in state.collections where try exists(c.collectionID) {
                let key = ArchiveCollectionName.key(c.name)
                let clash = try db.scalarInt("SELECT COUNT(*) FROM collections WHERE name_key = ? AND id <> ?", [.text(key), .text(c.collectionID)]) > 0
                if !clash {
                    try db.execute("UPDATE collections SET name = ?, name_key = ? WHERE id = ?", [.text(c.name), .text(key), .text(c.collectionID)])
                }
                try db.execute("UPDATE collections SET archive_folder = ?, updated_at = ? WHERE id = ?",
                               [ArchiveSQLValue(c.archiveFolder), ArchiveSQLValue(now), .text(c.collectionID)])
            }
            for m in state.memberships where try exists(m.collectionID) {
                if let source = m.source {
                    try db.execute("""
                        INSERT INTO collection_members (collection_id, file_id, source, reason, created_at) VALUES (?,?,?,?,?)
                        ON CONFLICT(collection_id, file_id) DO UPDATE SET source = excluded.source
                        """, [.text(m.collectionID), .text(fileID), .text(source), .text("재분류"), ArchiveSQLValue(now)])
                } else {
                    try db.execute("DELETE FROM collection_members WHERE collection_id = ? AND file_id = ?", [.text(m.collectionID), .text(fileID)])
                }
                if m.excluded {
                    try db.execute("INSERT OR IGNORE INTO collection_exclusions (collection_id, file_id, created_at) VALUES (?,?,?)",
                                   [.text(m.collectionID), .text(fileID), ArchiveSQLValue(now)])
                } else {
                    try db.execute("DELETE FROM collection_exclusions WHERE collection_id = ? AND file_id = ?", [.text(m.collectionID), .text(fileID)])
                }
                try db.execute("UPDATE collections SET updated_at = ? WHERE id = ?", [ArchiveSQLValue(now), .text(m.collectionID)])
            }
            let primary = try state.primaryCollectionID.flatMap { try exists($0) ? $0 : nil }
            try db.execute("UPDATE file_records SET primary_collection_id = ? WHERE id = ?", [ArchiveSQLValue(primary), .text(fileID)])
        }
    }

    // MARK: 기존 데이터 연결 (한 번)

    /// v4 이전에 모음 폴더(또는 이전 보관 폴더)에 보관된 파일의 물리 모음을 채운다. 파일은 옮기지 않는다. 한 번만(설정 표식).
    /// 그 모음의 소속이면서 실제 경로가 그 모음 폴더 안인 보관 파일만 — 폴더가 겹치면 가장 깊은 폴더.
    @discardableResult
    func backfillPrimaryCollections(root: String) throws -> Int {
        guard try setting(Self.primaryBackfillKey) == nil else { return 0 }
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        let folders = try physicalFolders().map { (id: $0.collectionID, key: ArchiveCollectionName.key((base as NSString).appendingPathComponent($0.folder))) }
        var memberOf: [String: Set<String>] = [:]
        for row in try db.perform({ try $0.query("SELECT collection_id, file_id FROM collection_members") }) {
            if let c = row.string("collection_id"), let f = row.string("file_id") { memberOf[f, default: []].insert(c) }
        }
        var assigned = 0
        try db.transaction { db in
            for record in try self.files(where: "lifecycle = 'ARCHIVED' AND primary_collection_id IS NULL AND current_path IS NOT NULL") {
                let directory = ArchiveCollectionName.key(((record.currentPath ?? "") as NSString).deletingLastPathComponent)
                let candidates = folders.filter { f in
                    (memberOf[record.id] ?? []).contains(f.id) && (directory == f.key || directory.hasPrefix(f.key + "/"))
                }
                guard let best = candidates.max(by: { $0.key.count < $1.key.count }) else { continue }
                try db.execute("UPDATE file_records SET primary_collection_id = ? WHERE id = ?", [.text(best.id), .text(record.id)])
                assigned += 1
            }
            try self.setSetting(Self.primaryBackfillKey, "\(assigned) files")
        }
        return assigned
    }
}
