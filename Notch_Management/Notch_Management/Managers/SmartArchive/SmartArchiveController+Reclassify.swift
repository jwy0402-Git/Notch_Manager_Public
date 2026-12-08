import AppKit

// MARK: - SmartArchiveController — 재분류(이동·추가·합치기·나누기·이름 바꾸기) · 이동 기록 (v0.1.2_B3 동일 빌드 수리)
//
// 계획(Dry Run)은 work 큐에서 만들고 파일 시스템을 바꾸지 않는다. 실행은 사용자가 검토 화면에서 승인했을 때만, Core의
// `ArchiveReclassifyExecutor` 한 경로로 한다(저널 이동기 · 확정 트랜잭션에서 소속·물리 모음 적용 · 복구 · Undo).
// 화면은 결과를 `lastBatch`로 받아 되돌리기·실패 다시 시도를 보인다.

/// 재분류 화면에 넘기는 요청.
struct ReclassifyRequest: Identifiable, Equatable {
    enum Kind: Equatable {
        /// 고른 파일(nil이면 원래 모음 전체)을 다른 모음으로 — 대상은 화면에서 고른다.
        case move
        /// 고른 파일로 새 모음을 만들어 옮긴다(나누기).
        case newCollection
        /// 여러 모음을 하나로 통합(원래 모음은 남는다).
        case merge
        /// 모음 이름과 실제 폴더를 바꾼다.
        case rename(collectionID: String, newName: String)
    }

    var kind: Kind
    var sources: [String]
    var fileIDs: [String]?
    var presetTarget: String? = nil
    let id = UUID()

    static func == (a: ReclassifyRequest, b: ReclassifyRequest) -> Bool { a.id == b.id }

    var title: String {
        switch kind {
        case .move: return fileIDs == nil ? "전체 파일을 다른 모음으로 이동" : "다른 모음으로 이동"
        case .newCollection: return "새 모음 만들기 — 고른 파일 옮기기"
        case .merge: return "모음 통합"
        case .rename: return "이름 바꾸기 — 실제 보관 폴더 포함"
        }
    }
}

/// 이동 기록 한 줄(작업 하나).
struct ArchiveMoveHistoryRow: Identifiable, Equatable {
    var operation: ArchiveOperation
    var fileName: String
    var currentPath: String?
    var id: String { operation.id }
}

extension SmartArchiveController {
    // MARK: 계획

    /// 재분류 계획 — 대상(기존 모음 ID 또는 새 이름)과 파일을 받아 계획을 돌려준다(파일 시스템은 바꾸지 않는다).
    func planReclassification(mode: ArchiveReclassifyMode, targetID: String?, newName: String?, fileIDs: [String],
                              options: ArchiveReclassifyOptions, completion: @escaping @MainActor (ArchiveReclassifyPlan?) -> Void) {
        guard let store else { completion(nil); return }
        let root = archiveRoot.path
        work.async {
            let plan: ArchiveReclassifyPlan? = try? {
                let files = try fileIDs.compactMap { try store.file(id: $0) }
                let target = try targetID.flatMap { try store.collection(id: $0) }
                let folders = try store.physicalFolders()
                let names = Dictionary(try store.collections().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                var context = ArchiveReclassifyContext(root: root, files: files, primaryByFile: try store.primaryCollectionIDs(),
                                                       collectionNames: names, physicalFolders: folders)
                if let target { context.knownContent = try Self.knownContent(store: store, collectionID: target.id) }
                return ArchiveReclassifyPlanner.plan(mode: mode, target: target, newName: newName, context: context, options: options)
            }()
            Task { @MainActor in completion(plan) }
        }
    }

    /// 여러 모음의 파일(겹치면 한 번) — 통합·전체 이동 계획 대상.
    func memberIDs(of collectionIDs: [String], completion: @escaping @MainActor ([String]) -> Void) {
        guard let store else { completion([]); return }
        work.async {
            var seen = Set<String>()
            let ids = collectionIDs.flatMap { ((try? store.members(of: $0)) ?? []).map(\.id) }.filter { seen.insert($0).inserted }
            Task { @MainActor in completion(ids) }
        }
    }

    /// 이 모음 폴더에 실제로 보관된 파일(이름 바꾸기 계획 대상).
    func storedFileIDs(in collectionID: String, completion: @escaping @MainActor ([String]) -> Void) {
        guard let store else { completion([]); return }
        work.async {
            let ids = (try? store.storedFileIDs(in: collectionID)).map { Array($0) } ?? []
            Task { @MainActor in completion(ids) }
        }
    }

    /// 대상 모음에 이미 보관된 파일의 SHA-256 → 경로(다른 이름 같은 내용 알림).
    nonisolated static func knownContent(store: ArchiveStore, collectionID: String) throws -> [String: String] {
        let rows = try store.db.perform {
            try $0.query("SELECT sha256, current_path FROM file_records WHERE primary_collection_id = ? AND sha256 IS NOT NULL AND current_path IS NOT NULL",
                         [.text(collectionID)])
        }
        return Dictionary(rows.compactMap { r in r.string("sha256").flatMap { sha in r.string("current_path").map { (sha, $0) } } },
                          uniquingKeysWith: { a, _ in a })
    }

    // MARK: 실행 (승인 후)

    /// 승인한 계획을 실행한다. 끝나면 결과 배너(되돌리기·실패 다시 시도)와 대상 모음 ID를 돌려준다.
    func executeReclassification(_ plan: ArchiveReclassifyPlan, completion: @escaping @MainActor (ArchiveReclassifyResult?, String?) -> Void) {
        guard let store, let mover, !isWorking else { completion(nil, "다른 이동이 진행 중입니다"); return }
        isWorking = true
        beginActivity(.archiving, detail: "재분류")
        let batchID = UUID().uuidString
        work.async {
            let outcome: Result<ArchiveReclassifyResult, Error> = Result { try ArchiveReclassifyExecutor.execute(plan, store: store, mover: mover, batchID: batchID) }
            let result = try? outcome.get()
            let failureText: String? = {
                guard case .failure(let error) = outcome else { return nil }
                return (error as? ArchiveReclassifyError)?.description ?? (error as? ArchiveCollectionError)?.description ?? "\(error)"
            }()
            let failures = (result?.failures ?? []).map { outcome in
                "\((try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID): \(outcome.error?.description ?? "")"
            }
            let destinations = Array(Set((result?.succeeded ?? []).compactMap { $0.destination.map { ($0 as NSString).deletingLastPathComponent } })).sorted()
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.archiving, failed: result == nil || (!(result?.failures.isEmpty ?? true) && (result?.succeeded.isEmpty ?? true)), detail: "재분류")
                if let result, !result.renamedOnly, !result.outcomes.isEmpty {
                    self.lastBatch = SmartArchiveBatchResult(batchID: result.batchID, moved: result.succeeded.count, failures: failures,
                                                             destinations: destinations, failedFileIDs: result.failures.map(\.fileID),
                                                             collectionID: result.targetCollectionID)
                }
                self.tray?.scan()
                self.scheduleRefresh()
                self.scheduleHistoryQuery(debounce: 0)
                // 다른 모음에서 옮겨 온 파일도 대상 모음의 Auto-Review(증분)에 반영한다.
                if let result, !result.renamedOnly, !result.succeeded.isEmpty, let target = result.targetCollectionID {
                    self.queueAutoReview(target, trigger: "archive", focus: Set(result.succeeded.map(\.fileID)))
                }
                completion(result, failureText)
            }
        }
    }

    // MARK: 이동 기록

    func loadMoveHistory(limit: Int = 400, completion: @escaping @MainActor ([ArchiveMoveHistoryRow], String?) -> Void) {
        guard let store else { completion([], nil); return }
        work.async {
            let ops = (try? store.recentOperations(limit: limit)) ?? []
            let rows = ops.map { op -> ArchiveMoveHistoryRow in
                let record = try? store.file(id: op.fileID)
                return ArchiveMoveHistoryRow(operation: op, fileName: record?.fileName ?? (op.destinationPath as NSString).lastPathComponent,
                                             currentPath: record?.currentPath)
            }
            let undoable = try? store.lastUndoableBatch()
            Task { @MainActor in completion(rows, undoable ?? nil) }
        }
    }

    /// 기록 화면의 되돌리기 — 가장 최근에 끝난(되돌리지 않은) 묶음만.
    func undoBatch(_ batchID: String, completion: @escaping @MainActor ([String]) -> Void) {
        guard let mover, !isWorking else { completion(["다른 이동이 진행 중입니다"]); return }
        isWorking = true
        beginActivity(.restoring, detail: "되돌리기")
        let root = archiveRoot.path
        let store = self.store
        work.async {
            let outcomes = mover.undo(batchID: batchID)
            let failures = outcomes.compactMap { $0.error?.description }
            if let store { ArchiveSubgroupExecutor.cleanupEmptySubgroups(store: store, root: root) }
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.restoring, failed: !failures.isEmpty && failures.count == outcomes.count, detail: "되돌리기")
                if self.lastBatch?.batchID == batchID { self.lastBatch?.undone = true; self.lastBatch?.failures = failures }
                self.afterFileMovement()
                completion(failures)
            }
        }
    }
}
