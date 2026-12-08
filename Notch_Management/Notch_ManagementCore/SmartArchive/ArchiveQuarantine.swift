import Foundation

// MARK: - Smart Archive — 중복 정리 보관함 (v0.1.2_B3 동일 빌드 수리 2차, 스키마 v5)
//
// 격리는 삭제가 아니다. 중복본을 보관 위치 안의 `_중복 정리 보관함/<모음 폴더>/`로 저널 이동기를 통해 옮긴다(quarantine 작업):
//   · 원래 경로·대표본·이유를 quarantine_entries에 남기고, 상태는 이동이 확정되는 같은 트랜잭션에서 바뀐다(pending → quarantined).
//   · 소속·물리 모음 정리(전·후 상태)는 change_json으로 함께 확정 — 복원(quarantineRestore = Undo 경로)이 전 상태로 되돌린다.
// 최종 삭제(purge)는 사용자가 한 번 승인한 묶음에 대해, 파일마다 다시 확인한 뒤에만 지운다:
//   격리본이 그대로(해시 동일)이고, 대표본이 디스크에 있으며(exact이면 대표본 해시 = 격리본 해시), 진행 중 작업이 없을 때.
// 확보 용량은 세 가지를 구분한다 — 예상(논리 크기 합) · 격리 중(보관함에 있는 논리 크기) · 실제 확보(삭제 전후 볼륨 여유 공간 차이).
// APFS 복제·하드 링크·압축 때문에 논리 크기 합과 실제 확보 공간은 다를 수 있다.

nonisolated enum ArchiveQuarantine {
    /// 보관 위치 바로 아래의 보관함 폴더. 모음 폴더 이름으로는 쓸 수 없다(ArchiveCollectionName.folderName이 피한다).
    static let folderName = "_중복 정리 보관함"

    static func folder(root: String) -> String { (root as NSString).appendingPathComponent(folderName) }

    /// 격리 대상 폴더 — 원래 보관 위치의 상대 경로(모음 폴더 구조)를 보관함 안에 그대로 둔다.
    static func destinationDirectory(for archivedPath: String, root: String) -> String {
        let base = root.hasSuffix("/") ? root : root + "/"
        let directory = (archivedPath as NSString).deletingLastPathComponent
        let relative = ArchiveCollectionName.key(directory).hasPrefix(ArchiveCollectionName.key(base))
            ? String(directory.dropFirst(base.count)) : ""
        return relative.isEmpty ? folder(root: root) : (folder(root: root) as NSString).appendingPathComponent(relative)
    }

    /// 경로가 보관함 안인가(대소문자·NFC/NFD 무시) — 폴더 스캔·계획에서 제외할 때 쓴다.
    static func contains(_ path: String, root: String) -> Bool {
        let key = ArchiveCollectionName.key(path)
        let base = ArchiveCollectionName.key(folder(root: root))
        return key == base || key.hasPrefix(base + "/")
    }
}

nonisolated enum ArchiveQuarantineState: String, Sendable {
    case pending, quarantined, restored, deleted
}

nonisolated struct ArchiveQuarantineEntry: Equatable, Sendable, Identifiable {
    var id: String { fileID }
    var fileID: String
    var fileName: String
    var representativeID: String?
    var collectionID: String?
    var reason: String
    var originalPath: String
    var quarantinePath: String
    var size: Int64
    var sha256: String?
    var state: ArchiveQuarantineState
    var batchID: String?
    var quarantinedAt: Date
    var resolvedAt: Date?
    var reclaimedBytes: Int64?
}

nonisolated struct ArchiveQuarantineSummary: Equatable, Sendable {
    var files = 0
    var groups = 0
    /// 지금 보관함에 있는 격리본의 논리 크기 합(= 최종 삭제 시 예상 확보 용량, 실제와 다를 수 있음).
    var quarantinedBytes: Int64 = 0
    var restored = 0
    var deleted = 0
    /// 지금까지 최종 삭제로 실제 확보한 용량(삭제 전후 볼륨 여유 공간 차이의 합).
    var reclaimedBytes: Int64 = 0
}

/// 최종 삭제 결과 — 실제 확보 용량은 볼륨 여유 공간 차이(다른 앱의 쓰기에 영향을 받을 수 있음).
nonisolated struct ArchivePurgeResult: Equatable, Sendable {
    var deleted: [String] = []
    var kept: [(fileID: String, reason: String)] = []
    var logicalBytes: Int64 = 0
    var reclaimedBytes: Int64?

    static func == (a: ArchivePurgeResult, b: ArchivePurgeResult) -> Bool {
        a.deleted == b.deleted && a.kept.map(\.fileID) == b.kept.map(\.fileID) && a.logicalBytes == b.logicalBytes && a.reclaimedBytes == b.reclaimedBytes
    }
}

nonisolated extension ArchiveStore {
    // MARK: 보관함 항목

    /// 이동 확정과 같은 트랜잭션에서 보관함 항목 상태를 맞춘다(여러 번 불러도 같다).
    func markQuarantineEntry(for op: ArchiveOperation, now: Date) throws {
        switch op.kind {
        case .quarantine:
            try db.perform {
                try $0.execute("UPDATE quarantine_entries SET state = 'quarantined', quarantine_path = ?, resolved_at = NULL WHERE file_id = ? AND state IN ('pending','quarantined')",
                               [.text(op.destinationPath), .text(op.fileID)])
            }
        case .quarantineRestore:
            try db.perform {
                try $0.execute("UPDATE quarantine_entries SET state = 'restored', resolved_at = ? WHERE file_id = ? AND state = 'quarantined'",
                               [ArchiveSQLValue(now), .text(op.fileID)])
            }
        default:
            break
        }
    }

    func quarantineEntries(states: [ArchiveQuarantineState] = [.quarantined], collectionID: String? = nil) throws -> [ArchiveQuarantineEntry] {
        let list = states.map { "'\($0.rawValue)'" }.joined(separator: ",")
        var clause = "q.state IN (\(list))"
        var params: [ArchiveSQLValue] = []
        if let collectionID { clause += " AND q.collection_id = ?"; params.append(.text(collectionID)) }
        return try db.perform {
            try $0.query("SELECT q.*, f.file_name FROM quarantine_entries q JOIN file_records f ON f.id = q.file_id WHERE \(clause) ORDER BY q.quarantined_at DESC, q.file_id", params)
        }.map { row in
            ArchiveQuarantineEntry(
                fileID: row.string("file_id") ?? "", fileName: row.string("file_name") ?? "", representativeID: row.string("representative_id"),
                collectionID: row.string("collection_id"), reason: row.string("reason") ?? "", originalPath: row.string("original_path") ?? "",
                quarantinePath: row.string("quarantine_path") ?? "", size: row.int("size") ?? 0, sha256: row.string("sha256"),
                state: ArchiveQuarantineState(rawValue: row.string("state") ?? "") ?? .quarantined, batchID: row.string("batch_id"),
                quarantinedAt: row.date("quarantined_at") ?? Date(), resolvedAt: row.date("resolved_at"), reclaimedBytes: row.int("reclaimed_bytes"))
        }
    }

    func quarantineSummary(collectionID: String? = nil) throws -> ArchiveQuarantineSummary {
        let all = try quarantineEntries(states: [.quarantined, .restored, .deleted], collectionID: collectionID)
        let active = all.filter { $0.state == .quarantined }
        var summary = ArchiveQuarantineSummary()
        summary.files = active.count
        summary.groups = Set(active.map { $0.representativeID ?? $0.fileID }).count
        summary.quarantinedBytes = active.reduce(0) { $0 + $1.size }
        summary.restored = all.filter { $0.state == .restored }.count
        summary.deleted = all.filter { $0.state == .deleted }.count
        summary.reclaimedBytes = all.compactMap(\.reclaimedBytes).reduce(0, +)
        return summary
    }
}

// MARK: - 격리 · 복원 · 최종 삭제 (저널 이동기)

nonisolated extension ArchiveMover {
    /// 보관 → 보관함. 소속 정리는 `change`(전·후)로 함께 확정한다.
    func quarantine(_ items: [(fileID: String, info: ArchiveQuarantineInfo, change: ArchiveAssignmentChange?)], root: String,
                    batchID: String = UUID().uuidString) -> [ArchiveMoveOutcome] {
        let requests = items.compactMap { item -> ArchiveMoveRequest? in
            guard let record = try? store.file(id: item.fileID), let path = record.currentPath else { return nil }
            return ArchiveMoveRequest(fileID: item.fileID, destinationDirectory: ArchiveQuarantine.destinationDirectory(for: path, root: root),
                                      change: item.change, quarantine: item.info)
        }
        let missing = Set(items.map(\.fileID)).subtracting(requests.map(\.fileID))
        return archive(requests, batchID: batchID) + missing.sorted().map { ArchiveMoveOutcome(fileID: $0, error: .fileNotFound) }
    }

    /// 격리본을 원래 보관 위치로 — 그 격리를 만든 작업을 Undo 경로로 되돌린다(원래 위치에 다른 파일이 있으면 덮어쓰지 않음).
    func restore(fileIDs: [String]) -> [ArchiveMoveOutcome] {
        var outcomes: [ArchiveMoveOutcome] = []
        let wanted = Set(fileIDs)
        let ops = (try? store.operations(where: "kind = 'quarantine' AND state = 'committed' AND undone_by IS NULL")) ?? []
        let latest = Dictionary(ops.filter { wanted.contains($0.fileID) }.map { ($0.fileID, $0) }, uniquingKeysWith: { a, b in a.createdAt >= b.createdAt ? a : b })
        for (batch, group) in Dictionary(grouping: latest.values, by: \.batchID) {
            let only = Set(group.map(\.fileID))
            outcomes += undo(batchID: batch, only: only)
        }
        outcomes += wanted.subtracting(latest.keys).sorted().map { ArchiveMoveOutcome(fileID: $0, error: .nothingToUndo) }
        return outcomes
    }

    /// 최종 삭제 — 사용자가 승인한 격리본만. 파일마다 `verify`(대표본·해시)를 다시 통과해야 지운다. 실패한 항목은 그대로 남긴다.
    func purge(fileIDs: [String], verify: (ArchiveQuarantineEntry) -> String?, volumeFree: (String) -> Int64? = { ArchiveVolumes.availableCapacity(at: URL(fileURLWithPath: $0)) }) -> ArchivePurgeResult {
        var result = ArchivePurgeResult()
        let entries = Dictionary(((try? store.quarantineEntries()) ?? []).map { ($0.fileID, $0) }, uniquingKeysWith: { a, _ in a })
        var freeBefore: Int64?
        var probe: String?
        for id in fileIDs {
            guard let entry = entries[id] else { result.kept.append((id, "보관함에 없는 항목입니다")); continue }
            if let reason = verify(entry) { result.kept.append((id, reason)); continue }
            if probe == nil { probe = (entry.quarantinePath as NSString).deletingLastPathComponent; freeBefore = volumeFree(probe ?? "") }
            do {
                try purgeOne(entry)
                result.deleted.append(id)
                result.logicalBytes += entry.size
            } catch let error as ArchiveFaultSimulation {
                result.kept.append((id, "중단됨(\(error.point.rawValue))"))
                break
            } catch {
                result.kept.append((id, (error as? ArchiveMoveError)?.description ?? "\(error)"))
            }
        }
        if let probe, let before = freeBefore, let after = volumeFree(probe), !result.deleted.isEmpty {
            result.reclaimedBytes = max(0, after - before)
            if let first = result.deleted.first {
                try? store.db.perform { try $0.execute("UPDATE quarantine_entries SET reclaimed_bytes = ? WHERE file_id = ?", [.int(result.reclaimedBytes ?? 0), .text(first)]) }
            }
        }
        return result
    }

    private func purgeOne(_ entry: ArchiveQuarantineEntry) throws {
        let fm = FileManager.default
        guard var record = try store.file(id: entry.fileID), record.lifecycle == .quarantined, let path = record.currentPath else {
            throw ArchiveMoveError.notMovable((try? store.file(id: entry.fileID))?.lifecycle ?? .deleted)
        }
        guard fm.fileExists(atPath: path) else { throw ArchiveMoveError.sourceMissing(path) }
        if (try? fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink { throw ArchiveMoveError.unsupportedSource(path) }
        var op = ArchiveOperation(id: UUID().uuidString, batchID: UUID().uuidString, fileID: record.id, kind: .purge, sourcePath: path,
                                  destinationPath: "", tempPath: nil, crossVolume: false, expectedSHA: entry.sha256 ?? record.sha256,
                                  state: .planned, error: nil, createdAt: now(), updatedAt: now(), undoneBy: nil)
        record.lifecycle = .moving
        try store.db.transaction { _ in
            try store.insertOperation(op)
            try store.update(record)
        }
        try fault?(.afterPlan)
        do {
            try fm.removeItem(atPath: path)
        } catch {
            op.state = .failed
            op.error = "삭제하지 못했습니다: \(error.localizedDescription)"
            try? store.updateOperation(op)
            record.lifecycle = .quarantined
            try? store.update(record)
            throw ArchiveMoveError.interrupted(op.error ?? "")
        }
        try fault?(.afterRename)
        try commitPurge(&op)
    }

    private func commitPurge(_ op: inout ArchiveOperation) throws {
        let at = now()
        try store.db.transaction { db in
            guard var record = try store.file(id: op.fileID) else { return }
            record.lifecycle = .deleted
            record.lastKnownPath = op.sourcePath
            record.currentPath = nil
            record.locationStatus = .missing
            try store.update(record)
            try db.execute("UPDATE quarantine_entries SET state = 'deleted', resolved_at = ? WHERE file_id = ?", [ArchiveSQLValue(at), .text(op.fileID)])
            op.state = .committed
            op.updatedAt = at
            try store.updateOperation(op)
        }
    }

    /// 재시작 복구 — 지운 뒤 기록 전에 꺼졌으면(파일 없음) 삭제로 확정, 지우기 전이면 격리 상태로 되돌린다(파일 그대로).
    func recoverPurge(_ stored: ArchiveOperation) -> ArchiveMoveOutcome {
        var op = stored
        if !FileManager.default.fileExists(atPath: op.sourcePath) {
            do {
                try commitPurge(&op)
                return ArchiveMoveOutcome(fileID: op.fileID, operationID: op.id, destination: nil)
            } catch {
                return ArchiveMoveOutcome(fileID: op.fileID, operationID: op.id, error: .interrupted("\(error)"))
            }
        }
        op.state = .failed
        op.error = ArchiveMoveError.interrupted("삭제 전에 중단 — 격리본 유지").description
        op.updatedAt = now()
        try? store.updateOperation(op)
        if var record = try? store.file(id: op.fileID) {
            record.lifecycle = .quarantined
            try? store.update(record)
        }
        return ArchiveMoveOutcome(fileID: op.fileID, operationID: op.id, error: .interrupted("삭제 전에 중단 — 격리본 유지"))
    }
}
