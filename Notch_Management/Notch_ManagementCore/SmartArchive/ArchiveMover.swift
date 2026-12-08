import Foundation

// MARK: - Smart Archive — 승인된 파일의 안전한 이동 (작업 저널 · 복구 · Undo)
//
// DB와 파일 시스템 이동은 하나의 원자적 트랜잭션이 아니다. 단계마다 저널(archive_operations.state)을 먼저 남기고,
// 재시작하면 `recover()`가 남은 작업을 끝까지 진행하거나(목적지가 검증됨) 되돌린다(원본이 그대로).
//   같은 볼륨:  planned → moving → finalized → committed            (이름 바꾸기, 복사 없음)
//   다른 볼륨:  planned → copying → copied → verified → finalized → sourceRemoved → committed
//               (용량 확인 → 임시 복사 → SHA-256 대조 → 이름 확정 → DB 위치 갱신 → 원본 재검증 → 원본 정리)
// 원칙: 목적지를 덮어쓰지 않는다. 목적지 무결성을 확인하기 전에는 원본을 지우지 않는다. 승인 없이는 부르지 않는다.
// 재분류(v0.1.2_B3 수리): 작업에 붙은 소속·물리 모음 변경(change_json)은 "DB 위치 갱신"과 같은 트랜잭션에서 적용한다 —
// 복구·Undo도 같은 경로라 Finder 위치와 DB 소속이 어긋나지 않는다. 판단이 불확실하면 원본을 지우지 않고 recovery_required로 남긴다.

/// archive: 수신함 → 보관 · undo: 보관 → 수신함 · relocate: 보관 → 다른 보관 폴더(사용자가 승인한 경우만, v0.1.2_B3)
/// · relocateUndo: 재배치를 되돌림(이전 보관 폴더로, 보관 상태 유지)
/// · reassign: 파일은 그대로, 소속·물리 모음만 바꿈(이미 대상 폴더에 있는 파일) · reassignUndo: 그 되돌림.
/// · quarantine: 보관 → 중복 정리 보관함(격리, 복원 가능) · quarantineRestore: 격리 → 원래 보관 위치(수리 2차)
/// · purge: 격리본 최종 삭제(사용자 최종 승인 · 대표본 재검증 뒤에만, Undo 없음).
nonisolated enum ArchiveOperationKind: String, Sendable {
    case archive, undo, relocate, relocateUndo, reassign, reassignUndo, quarantine, quarantineRestore, purge

    /// 시작할 때의 파일 상태 — 실패·중단 정리 때 되돌릴 상태.
    var startLifecycle: ArchiveLifecycle {
        switch self {
        case .archive: return .registered
        case .quarantineRestore, .purge: return .quarantined
        default: return .archived
        }
    }
    /// 끝났을 때의 파일 상태.
    var endLifecycle: ArchiveLifecycle {
        switch self {
        case .undo: return .registered
        case .quarantine: return .quarantined
        case .purge: return .deleted
        default: return .archived
        }
    }
    /// 파일을 실제로 옮기지 않는 작업.
    var isReassign: Bool { self == .reassign || self == .reassignUndo }
    /// Undo 대상이 되는 작업(격리는 복원으로 되돌린다). 최종 삭제는 되돌릴 수 없다.
    static let undoableRaw = "'archive','relocate','reassign','quarantine'"

    var undoKind: ArchiveOperationKind {
        switch self {
        case .relocate: return .relocateUndo
        case .reassign: return .reassignUndo
        case .quarantine: return .quarantineRestore
        default: return .undo
        }
    }
}

nonisolated enum ArchiveOperationState: String, Sendable, CaseIterable {
    case planned, moving, copying, copied, verified, finalized
    case sourceRemoved = "source_removed"
    case committed, failed
    case rolledBack = "rolled_back"
    /// 자동으로 판단할 수 없다 — 원본·목적지를 지우지 않고 사용자 확인을 기다린다(복구가 다시 건드리지 않음).
    case recoveryRequired = "recovery_required"

    var isTerminal: Bool { self == .committed || self == .failed || self == .rolledBack || self == .recoveryRequired }
    static let terminalRaw = "'committed','failed','rolled_back','recovery_required'"
}

nonisolated struct ArchiveOperation: Equatable, Sendable, Identifiable {
    var id: String
    var batchID: String
    var fileID: String
    var kind: ArchiveOperationKind
    var sourcePath: String
    var destinationPath: String
    var tempPath: String?
    var crossVolume: Bool
    var expectedSHA: String?
    var state: ArchiveOperationState
    var error: String?
    var createdAt: Date
    var updatedAt: Date
    var undoneBy: String?
    /// 확정과 함께 적용할 소속·물리 모음 변경(전·후).
    var change: ArchiveAssignmentChange? = nil
    /// Undo 작업이면 되돌리는 원래 작업.
    var undoOf: String? = nil
}

nonisolated struct ArchiveMoveRequest: Equatable, Sendable {
    var fileID: String
    var destinationDirectory: String
    /// 이미 보관된 파일도 옮긴다(재배치). 사용자가 보관 계획에서 명시적으로 켠 경우에만 true.
    var relocateArchived = false
    /// 확정과 함께 적용할 소속·물리 모음 변경.
    var change: ArchiveAssignmentChange? = nil
    /// 중복 격리(보관 → 중복 정리 보관함) — 있으면 작업 종류가 quarantine이고 보관함 항목을 같은 트랜잭션에서 남긴다.
    var quarantine: ArchiveQuarantineInfo? = nil
}

/// 격리 항목의 근거 — 대표본·모음·이유(exact: SHA-256 동일 / similar: 사용자가 고른 유사 사진).
nonisolated struct ArchiveQuarantineInfo: Equatable, Sendable {
    var representativeID: String?
    var collectionID: String?
    var reason: String
}

nonisolated enum ArchiveMoveError: Error, Equatable, CustomStringConvertible {
    case fileNotFound
    case notMovable(ArchiveLifecycle)
    case sourceMissing(String)
    case insufficientSpace(needed: Int64, available: Int64)
    case checksumMismatch
    case destinationOccupied(String)
    case nothingToUndo
    case interrupted(String)
    case unsupportedSource(String)
    case sourceChanged(String)
    case recoveryRequired(String)

    var description: String {
        switch self {
        case .fileNotFound: return "파일 기록이 없습니다"
        case .notMovable(let state): return "지금 옮길 수 없는 상태입니다(\(state.rawValue))"
        case .sourceMissing(let path): return "원본이 없습니다: \(path)"
        case .insufficientSpace(let needed, let available):
            return "목적지 공간이 부족합니다(필요 \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)), 남음 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)))"
        case .checksumMismatch: return "복사본 SHA-256이 원본과 달라 원본을 남겼습니다"
        case .destinationOccupied(let path): return "이전 위치에 다른 파일이 있어 덮어쓰지 않았습니다: \(path)"
        case .nothingToUndo: return "되돌릴 작업이 없습니다"
        case .interrupted(let reason): return "중단됨: \(reason)"
        case .unsupportedSource(let path): return "심볼릭 링크는 옮기지 않습니다(원본을 따라가지 않음): \(path)"
        case .sourceChanged(let path): return "옮기는 동안 원본 내용이 바뀌어 원본을 지우지 않고 남겼습니다(확인 필요): \(path)"
        case .recoveryRequired(let reason): return "확인 필요: \(reason)"
        }
    }
}

/// 테스트가 단계 사이에서 "앱이 꺼진" 상황을 만든다 — 이 지점에서 던지면 이후 단계가 실행되지 않는다.
nonisolated enum ArchiveFaultPoint: String, Sendable, CaseIterable {
    case afterPlan, afterRename, afterCopy, afterVerify, afterFinalize, afterLocationUpdate
}

nonisolated struct ArchiveMoveOutcome: Equatable, Sendable {
    var fileID: String
    var operationID: String?
    var destination: String?
    var error: ArchiveMoveError?
}

nonisolated final class ArchiveMover: @unchecked Sendable {
    let store: ArchiveStore
    var fault: ((ArchiveFaultPoint) throws -> Void)?
    var capacity: (URL) -> Int64? = ArchiveVolumes.availableCapacity(at:)
    var sameVolume: (URL, URL) -> Bool = ArchiveVolumes.isSameVolume
    var now: () -> Date = Date.init
    private let fm = FileManager.default
    /// 용량 여유 — 필요한 크기에 더해 남긴다.
    static let capacityMargin: Int64 = 64 << 20

    init(store: ArchiveStore) { self.store = store }

    // MARK: 아카이브

    func archive(_ requests: [ArchiveMoveRequest], batchID: String = UUID().uuidString) -> [ArchiveMoveOutcome] {
        requests.map { request in
            do {
                let operation = try archiveOne(request, batchID: batchID)
                return ArchiveMoveOutcome(fileID: request.fileID, operationID: operation.id, destination: operation.destinationPath)
            } catch let error as ArchiveMoveError {
                return ArchiveMoveOutcome(fileID: request.fileID, error: error)
            } catch {
                return ArchiveMoveOutcome(fileID: request.fileID, error: .interrupted(String(describing: error)))
            }
        }
    }

    private func archiveOne(_ request: ArchiveMoveRequest, batchID: String) throws -> ArchiveOperation {
        guard var record = try store.file(id: request.fileID) else { throw ArchiveMoveError.fileNotFound }
        let relocating = request.relocateArchived && record.lifecycle == .archived
        let quarantining = request.quarantine != nil
        if quarantining {
            guard record.lifecycle == .archived else { throw ArchiveMoveError.notMovable(record.lifecycle) }
        } else if !(record.lifecycle.isInInbox || record.lifecycle == .outsideInbox || relocating) {
            throw ArchiveMoveError.notMovable(record.lifecycle)
        }
        guard let source = record.currentPath, fm.fileExists(atPath: source) else {
            throw ArchiveMoveError.sourceMissing(record.currentPath ?? record.lastKnownPath)
        }
        // 심볼릭 링크는 따라가지 않는다(attributesOfItem은 링크 자체를 본다).
        if (try? fm.attributesOfItem(atPath: source)[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw ArchiveMoveError.unsupportedSource(source)
        }
        let directory = URL(fileURLWithPath: request.destinationDirectory, isDirectory: true)
        // 폴더 항목(v0.1.3 B8)은 통째로 옮긴다 — 대상이 그 폴더 자신이거나 안쪽이면 옮길 수 없다(만들기 전에 막는다).
        let sourceIsDirectory = ArchiveTree.isDirectory(source)
        if sourceIsDirectory && ArchiveTree.isSameOrInside(directory.path, source) { throw ArchiveMoveError.unsupportedSource(source) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = ArchiveTree.uniqueURL(in: directory, name: (source as NSString).lastPathComponent, isDirectory: sourceIsDirectory).path
        var operation = ArchiveOperation(
            id: UUID().uuidString, batchID: batchID, fileID: record.id,
            kind: quarantining ? .quarantine : relocating ? .relocate : .archive, sourcePath: source,
            destinationPath: destination, tempPath: nil, crossVolume: !sameVolume(URL(fileURLWithPath: source), directory),
            expectedSHA: sourceIsDirectory ? nil : record.sha256, state: .planned, error: nil, createdAt: now(), updatedAt: now(), undoneBy: nil,
            change: request.change)
        record.lifecycle = .moving
        try store.db.transaction { db in
            try store.insertOperation(operation)
            try store.update(record)
            if let info = request.quarantine {
                try db.execute("""
                    INSERT INTO quarantine_entries (file_id, representative_id, collection_id, reason, original_path, quarantine_path, size, sha256,
                        state, batch_id, quarantined_at, resolved_at, reclaimed_bytes) VALUES (?,?,?,?,?,?,?,?,'pending',?,?,NULL,NULL)
                    ON CONFLICT(file_id) DO UPDATE SET representative_id = excluded.representative_id, collection_id = excluded.collection_id,
                        reason = excluded.reason, original_path = excluded.original_path, quarantine_path = excluded.quarantine_path,
                        size = excluded.size, sha256 = excluded.sha256, state = 'pending', batch_id = excluded.batch_id,
                        quarantined_at = excluded.quarantined_at, resolved_at = NULL, reclaimed_bytes = NULL
                    """, [.text(record.id), ArchiveSQLValue(info.representativeID), ArchiveSQLValue(info.collectionID), .text(info.reason),
                          .text(source), .text(destination),
                          .int((try? fm.attributesOfItem(atPath: source)[.size] as? NSNumber)?.int64Value ?? record.size),
                          ArchiveSQLValue(record.sha256), .text(batchID),
                          ArchiveSQLValue(now())])
            }
        }
        do {
            try fault?(.afterPlan)
            try execute(&operation)
            return operation
        } catch let error as ArchiveFaultSimulation {
            throw error   // 테스트: 앱이 꺼진 것처럼 그대로 둔다(복구가 처리).
        } catch {
            rollBack(&operation, error: error)
            throw error
        }
    }

    // MARK: 재분류 — 파일 이동 없음

    /// 파일은 그대로 두고 소속·물리 모음만 바꾼다(이미 대상 폴더에 있는 파일). 저널에 남겨 Undo할 수 있다.
    func reassign(_ items: [(fileID: String, change: ArchiveAssignmentChange)], batchID: String = UUID().uuidString) -> [ArchiveMoveOutcome] {
        items.map { item in
            do {
                guard let record = try store.file(id: item.fileID) else { throw ArchiveMoveError.fileNotFound }
                guard !record.lifecycle.isMoving else { throw ArchiveMoveError.notMovable(record.lifecycle) }
                let path = record.currentPath ?? record.lastKnownPath
                let op = ArchiveOperation(id: UUID().uuidString, batchID: batchID, fileID: record.id, kind: .reassign, sourcePath: path,
                                          destinationPath: path, tempPath: nil, crossVolume: false, expectedSHA: record.sha256,
                                          state: .committed, error: nil, createdAt: now(), updatedAt: now(), undoneBy: nil, change: item.change)
                try store.db.transaction { _ in
                    try store.insertOperation(op)
                    try store.applyAssignment(item.change.after, fileID: record.id, now: now())
                }
                return ArchiveMoveOutcome(fileID: record.id, operationID: op.id, destination: path)
            } catch {
                return ArchiveMoveOutcome(fileID: item.fileID, error: (error as? ArchiveMoveError) ?? .interrupted("\(error)"))
            }
        }
    }

    /// 저널 상태에서 끝까지 진행한다(복구도 이 경로를 쓴다).
    private func execute(_ op: inout ArchiveOperation) throws {
        if !op.crossVolume {
            if op.state == .planned {
                try advance(&op, to: .moving)
                try fm.moveItem(atPath: op.sourcePath, toPath: op.destinationPath)
                try fault?(.afterRename)
                try advance(&op, to: .finalized)
            }
        } else {
            try copyAndVerify(&op)
            if op.state == .verified {
                try fm.moveItem(atPath: op.tempPath ?? "", toPath: op.destinationPath)
                try advance(&op, to: .finalized)
                try fault?(.afterFinalize)
            }
        }
        if op.state == .finalized {
            try commitLocation(op)
            try fault?(.afterLocationUpdate)
            if op.crossVolume {
                if fm.fileExists(atPath: op.sourcePath) {
                    // 원본이 작업 시작 때와 같은지 다시 확인한 뒤에만 지운다(그 사이 바뀌었으면 둘 다 남긴다).
                    let current = try? ArchiveTree.contentDigest(of: op.sourcePath)
                    guard let expected = op.expectedSHA, current == expected else {
                        op.error = ArchiveMoveError.sourceChanged(op.sourcePath).description
                        try advance(&op, to: .recoveryRequired)
                        throw ArchiveMoveError.sourceChanged(op.sourcePath)
                    }
                    try fm.removeItem(atPath: op.sourcePath)
                }
                try advance(&op, to: .sourceRemoved)
            }
        }
        if op.state == .finalized || op.state == .sourceRemoved {
            try commitLocation(op)
            try advance(&op, to: .committed)
            try markOriginalUndone(op)
        }
    }

    private func copyAndVerify(_ op: inout ArchiveOperation) throws {
        guard op.state == .planned else { return }
        let size: Int64
        if ArchiveTree.isDirectory(op.sourcePath) {
            // 폴더: 안의 파일 크기 합. 다 읽지 못하면 옮기지 않는다(크기·내용을 추측하지 않음).
            guard let summary = ArchiveTree.measure(op.sourcePath) else { throw ArchiveMoveError.unsupportedSource(op.sourcePath) }
            size = summary.bytes
        } else {
            size = ((try? fm.attributesOfItem(atPath: op.sourcePath))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let directory = URL(fileURLWithPath: op.destinationPath).deletingLastPathComponent()
        if let available = capacity(directory), available < size + Self.capacityMargin {
            throw ArchiveMoveError.insufficientSpace(needed: size + Self.capacityMargin, available: available)
        }
        op.tempPath = directory.appendingPathComponent(".notchmanager-archive-\(op.id).part").path
        try advance(&op, to: .copying)
        try fm.copyItem(atPath: op.sourcePath, toPath: op.tempPath ?? "")
        try advance(&op, to: .copied)
        try fault?(.afterCopy)
        let expected = try op.expectedSHA ?? ArchiveTree.contentDigest(of: op.sourcePath)
        let actual = try ArchiveTree.contentDigest(of: op.tempPath ?? "")
        guard actual == expected else { throw ArchiveMoveError.checksumMismatch }
        op.expectedSHA = expected
        try advance(&op, to: .verified)
        try fault?(.afterVerify)
    }

    /// 파일 레코드의 위치를 목적지로 바꾸고, 붙은 재분류 변경을 같은 트랜잭션에서 적용한다(여러 번 불러도 결과가 같다).
    private func commitLocation(_ op: ArchiveOperation) throws {
        try store.db.transaction { _ in
            guard var record = try store.file(id: op.fileID) else { return }
            record.currentPath = op.destinationPath
            record.lastKnownPath = op.destinationPath
            record.locationStatus = .verified
            record.bookmark = ArchiveLocator.bookmark(for: op.destinationPath)
            record.volumeUUID = ArchiveVolumes.uuid(of: URL(fileURLWithPath: op.destinationPath))
            record.lastVerified = now()
            record.lifecycle = op.kind.endLifecycle
            switch op.kind.endLifecycle {
            case .archived: record.archivePath = op.destinationPath
            case .registered: record.archivePath = nil
            default: break   // 격리: archive_path는 원래 보관 위치로 남긴다(복원 근거)
            }
            // 폴더의 트리 지문은 레코드에 남기지 않는다(파일 SHA-256 자리 — 중복 판정에 섞이지 않게, 내용이 바뀌면 낡는다).
            if let sha = op.expectedSHA, record.sha256 == nil, !record.isDirectory { record.sha256 = sha }
            try store.update(record)
            if let change = op.change { try store.applyAssignment(change.after, fileID: op.fileID, now: now()) }
            try store.markQuarantineEntry(for: op, now: now())
            // 보관(수신함을 떠남)·되돌리기(수신함으로 돌아옴) — 수신함 숨김은 실제 위치에 맞춰 다시 정한다(돌아오면 보인다).
            if op.kind == .archive || op.kind == .undo { try store.clearInboxHidden(fileID: op.fileID) }
        }
    }

    /// Undo 작업이 끝나면 원래 작업에 표시한다(복구가 Undo를 끝낸 경우에도).
    private func markOriginalUndone(_ op: ArchiveOperation) throws {
        guard let original = op.undoOf else { return }
        try store.db.perform { try $0.execute("UPDATE archive_operations SET undone_by = ? WHERE id = ? AND undone_by IS NULL", [.text(op.id), .text(original)]) }
    }

    func advance(_ op: inout ArchiveOperation, to state: ArchiveOperationState) throws {
        op.state = state
        op.updatedAt = now()
        try store.updateOperation(op)
    }

    /// 실패 정리 — 임시 파일만 지우고, 원본이 제자리에 있으면 레코드를 시작 상태로 돌린다. 목적지 확정 뒤에는 되돌리지 않는다(복구가 진행).
    /// 원본도 목적지도 없으면 추측하지 않고 recovery_required로 남긴다(레코드는 시작 상태·파일 없음).
    private func rollBack(_ op: inout ArchiveOperation, error: Error) {
        if let temp = op.tempPath, fm.fileExists(atPath: temp) { try? fm.removeItem(atPath: temp) }
        let sourceIntact = fm.fileExists(atPath: op.sourcePath)
        let destinationExists = fm.fileExists(atPath: op.destinationPath)
        if op.state == .finalized || op.state == .sourceRemoved || op.state == .recoveryRequired || (!sourceIntact && destinationExists) {
            op.error = (error as? ArchiveMoveError)?.description ?? String(describing: error)
            try? store.updateOperation(op)
            return
        }
        op.state = sourceIntact ? .failed : .recoveryRequired
        op.error = sourceIntact ? ((error as? ArchiveMoveError)?.description ?? String(describing: error))
                                : ArchiveMoveError.recoveryRequired("원본·목적지를 모두 찾을 수 없습니다: \(op.sourcePath)").description
        op.updatedAt = now()
        try? store.updateOperation(op)
        if op.kind == .quarantine {
            try? store.db.perform { try $0.execute("DELETE FROM quarantine_entries WHERE file_id = ? AND state = 'pending'", [.text(op.fileID)]) }
        }
        if var record = try? store.file(id: op.fileID) {
            record.lifecycle = op.kind.startLifecycle
            if sourceIntact {
                record.currentPath = op.sourcePath
            } else {
                record.locationStatus = .missing
            }
            try? store.update(record)
        }
    }

    // MARK: 복구

    /// 앱 시작 시 끝나지 않은 작업을 정리한다. 목적지가 확정·검증된 작업은 끝까지 진행하고, 그 전 단계는 되돌린다.
    @discardableResult
    func recover() -> [ArchiveMoveOutcome] {
        sweepOrphanTemps()
        guard let pending = try? store.operations(where: "state NOT IN (\(ArchiveOperationState.terminalRaw))") else { return [] }
        return pending.map { stored in
            var op = stored
            if op.kind == .purge { return recoverPurge(op) }
            do {
                switch op.state {
                case .planned, .copying, .copied:
                    throw ArchiveMoveError.interrupted("복사·검증 전에 중단 — 원본 유지")
                case .moving:
                    if fm.fileExists(atPath: op.destinationPath) && !fm.fileExists(atPath: op.sourcePath) {
                        try advance(&op, to: .finalized)
                    } else {
                        throw ArchiveMoveError.interrupted("이름 바꾸기 전에 중단 — 원본 유지")
                    }
                case .verified:
                    if let temp = op.tempPath, fm.fileExists(atPath: temp),
                       try ArchiveTree.contentDigest(of: temp) == op.expectedSHA {
                        try fm.moveItem(atPath: temp, toPath: op.destinationPath)
                        try advance(&op, to: .finalized)
                    } else if !fm.fileExists(atPath: op.destinationPath) {
                        throw ArchiveMoveError.interrupted("검증된 복사본이 없음 — 원본 유지")
                    } else {
                        try advance(&op, to: .finalized)
                    }
                default:
                    break
                }
                try execute(&op)
                return ArchiveMoveOutcome(fileID: op.fileID, operationID: op.id, destination: op.destinationPath)
            } catch {
                rollBack(&op, error: error)
                return ArchiveMoveOutcome(fileID: op.fileID, operationID: op.id, error: (error as? ArchiveMoveError) ?? .interrupted("\(error)"))
            }
        }
    }

    /// 끝난(실패·되돌림·확인 필요) 작업이 남긴 이 앱의 임시 복사본만 지운다 — 예: 다른 볼륨이 분리된 채 정리된 뒤 다시 연결된 경우.
    /// 이름이 `.notchmanager-archive-<작업 ID>.part`인 파일만 대상이다(사용자 파일 아님, 원본은 따로 남아 있다).
    private func sweepOrphanTemps() {
        guard let finished = try? store.operations(where: "state IN ('failed','rolled_back','recovery_required') AND temp_path IS NOT NULL") else { return }
        for op in finished {
            guard let temp = op.tempPath, (temp as NSString).lastPathComponent == ".notchmanager-archive-\(op.id).part",
                  fm.fileExists(atPath: temp) else { continue }
            try? fm.removeItem(atPath: temp)
        }
    }

    // MARK: Undo

    /// 배치 하나를 되돌린다. 이전 경로에 다른 파일이 있으면 덮어쓰지 않고 그 항목만 실패로 알린다.
    /// 재분류 변경은 전·후를 바꿔(원래 소속·물리 모음·모음 이름/폴더로) 같은 트랜잭션에서 되돌린다.
    /// `only`가 있으면 그 파일들의 작업만 되돌린다(격리 선택 복원).
    func undo(batchID: String, only: Set<String>? = nil) -> [ArchiveMoveOutcome] {
        guard let all = try? store.operations(where: "batch_id = ? AND kind IN (\(ArchiveOperationKind.undoableRaw)) AND state = 'committed' AND undone_by IS NULL",
                                              [.text(batchID)]), case let operations = all.filter({ only?.contains($0.fileID) ?? true }), !operations.isEmpty else {
            return [ArchiveMoveOutcome(fileID: "", error: .nothingToUndo)]
        }
        let undoBatch = UUID().uuidString
        return operations.map { original in
            do {
                if original.kind == .reassign { return try undoReassign(original, batchID: undoBatch) }
                guard let record = try store.file(id: original.fileID), record.lifecycle == original.kind.endLifecycle,
                      let current = record.currentPath, fm.fileExists(atPath: current) else {
                    throw ArchiveMoveError.sourceMissing(original.destinationPath)
                }
                guard !fm.fileExists(atPath: original.sourcePath) else { throw ArchiveMoveError.destinationOccupied(original.sourcePath) }
                let parent = URL(fileURLWithPath: original.sourcePath).deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                var op = ArchiveOperation(
                    id: UUID().uuidString, batchID: undoBatch, fileID: record.id, kind: original.kind.undoKind,
                    sourcePath: current,
                    destinationPath: original.sourcePath, tempPath: nil,
                    crossVolume: !sameVolume(URL(fileURLWithPath: current), parent),
                    expectedSHA: record.isDirectory ? nil : (record.sha256 ?? original.expectedSHA),
                    state: .planned, error: nil, createdAt: now(), updatedAt: now(), undoneBy: nil,
                    change: original.change?.reversed, undoOf: original.id)
                var moving = record
                moving.lifecycle = .moving
                try store.db.transaction { _ in
                    try store.insertOperation(op)
                    try store.update(moving)
                }
                do {
                    try execute(&op)
                } catch let error as ArchiveFaultSimulation {
                    throw error   // 테스트: Undo 도중 앱이 꺼진 것처럼 그대로 둔다(복구가 끝내고 undone_by를 채운다).
                } catch {
                    rollBack(&op, error: error)
                    throw error
                }
                return ArchiveMoveOutcome(fileID: record.id, operationID: op.id, destination: op.destinationPath)
            } catch {
                return ArchiveMoveOutcome(fileID: original.fileID, operationID: original.id,
                                          error: (error as? ArchiveMoveError) ?? .interrupted("\(error)"))
            }
        }
    }

    private func undoReassign(_ original: ArchiveOperation, batchID: String) throws -> ArchiveMoveOutcome {
        guard let record = try store.file(id: original.fileID) else { throw ArchiveMoveError.fileNotFound }
        guard !record.lifecycle.isMoving else { throw ArchiveMoveError.notMovable(record.lifecycle) }
        let path = record.currentPath ?? record.lastKnownPath
        let op = ArchiveOperation(id: UUID().uuidString, batchID: batchID, fileID: record.id, kind: .reassignUndo, sourcePath: path,
                                  destinationPath: path, tempPath: nil, crossVolume: false, expectedSHA: record.sha256, state: .committed,
                                  error: nil, createdAt: now(), updatedAt: now(), undoneBy: nil, change: original.change?.reversed,
                                  undoOf: original.id)
        try store.db.transaction { _ in
            try store.insertOperation(op)
            if let change = op.change { try store.applyAssignment(change.after, fileID: record.id, now: now()) }
            try markOriginalUndone(op)
        }
        return ArchiveMoveOutcome(fileID: record.id, operationID: op.id, destination: path)
    }
}

/// 테스트용 "앱 종료" — 이 오류는 정리(rollBack)하지 않고 그대로 둔다.
nonisolated struct ArchiveFaultSimulation: Error, Equatable {
    let point: ArchiveFaultPoint
}

// MARK: - 저널 저장

nonisolated extension ArchiveStore {
    func insertOperation(_ op: ArchiveOperation) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO archive_operations (id, batch_id, file_id, kind, source_path, destination_path, temp_path, cross_volume,
                    expected_sha, state, error, created_at, updated_at, undone_by, change_json, undo_of) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, Self.values(of: op))
        }
    }

    func updateOperation(_ op: ArchiveOperation) throws {
        try db.perform { db in
            try db.execute("""
                UPDATE archive_operations SET temp_path = ?, expected_sha = ?, state = ?, error = ?, updated_at = ?, undone_by = ?
                WHERE id = ?
                """, [ArchiveSQLValue(op.tempPath), ArchiveSQLValue(op.expectedSHA), .text(op.state.rawValue),
                      ArchiveSQLValue(op.error), ArchiveSQLValue(op.updatedAt), ArchiveSQLValue(op.undoneBy), .text(op.id)])
        }
    }

    func operations(where clause: String = "1", _ params: [ArchiveSQLValue] = []) throws -> [ArchiveOperation] {
        try db.perform { try $0.query("SELECT * FROM archive_operations WHERE \(clause) ORDER BY created_at, id", params) }
            .map { row in
                ArchiveOperation(
                    id: row.string("id") ?? "", batchID: row.string("batch_id") ?? "", fileID: row.string("file_id") ?? "",
                    kind: ArchiveOperationKind(rawValue: row.string("kind") ?? "") ?? .archive,
                    sourcePath: row.string("source_path") ?? "", destinationPath: row.string("destination_path") ?? "",
                    tempPath: row.string("temp_path"), crossVolume: (row.int("cross_volume") ?? 0) != 0,
                    expectedSHA: row.string("expected_sha"),
                    state: ArchiveOperationState(rawValue: row.string("state") ?? "") ?? .failed, error: row.string("error"),
                    createdAt: row.date("created_at") ?? Date(), updatedAt: row.date("updated_at") ?? Date(),
                    undoneBy: row.string("undone_by"), change: ArchiveAssignmentChange.decode(row.string("change_json")),
                    undoOf: row.string("undo_of"))
            }
    }

    /// 진행 중인 아카이브 작업이 있는지 — 초기화·삭제를 막는다.
    func hasActiveOperations() throws -> Bool {
        // 진행 중인 Smart Backup 작업(v0.1.3 B7)도 포함 — 중단된 작업은 복구가 interrupted로 바꾼 뒤에는 막지 않는다.
        try db.perform {
            try $0.scalarInt("SELECT COUNT(*) FROM archive_operations WHERE state NOT IN (\(ArchiveOperationState.terminalRaw))")
                + $0.scalarInt("SELECT COUNT(*) FROM backup_sessions WHERE state IN ('scanning','analyzing','copying','verifying','committing')")
        } > 0
    }

    /// 가장 최근에 끝난(되돌리지 않은) 아카이브 배치 — Undo 대상.
    func lastUndoableBatch() throws -> String? {
        try db.perform {
            try $0.query("SELECT batch_id FROM archive_operations WHERE kind IN (\(ArchiveOperationKind.undoableRaw)) AND state = 'committed' AND undone_by IS NULL ORDER BY updated_at DESC LIMIT 1")
        }.first?.string("batch_id")
    }

    static func values(of op: ArchiveOperation) -> [ArchiveSQLValue] {
        [.text(op.id), .text(op.batchID), .text(op.fileID), .text(op.kind.rawValue), .text(op.sourcePath), .text(op.destinationPath),
         ArchiveSQLValue(op.tempPath), ArchiveSQLValue(op.crossVolume), ArchiveSQLValue(op.expectedSHA), .text(op.state.rawValue),
         ArchiveSQLValue(op.error), ArchiveSQLValue(op.createdAt), ArchiveSQLValue(op.updatedAt), ArchiveSQLValue(op.undoneBy),
         ArchiveSQLValue(op.change?.json), ArchiveSQLValue(op.undoOf)]
    }
}
