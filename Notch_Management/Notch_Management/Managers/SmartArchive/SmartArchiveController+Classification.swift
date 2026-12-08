import Foundation

// MARK: - 폴더를 아는 세부 분류(v0.1.3 B9) — 분석 · 추천 · 계획 · 적용 · 되돌리기
//
// 폴더 읽기(메타데이터 추출·해시)는 오래 걸릴 수 있어 메인 스레드 밖에서 돌리고, 진행 상황만 메인으로 알린다. 중단할 수 있다.
// 분류는 보관과 따로다: 보관 계획이 "이동 0"이어도 분류 계획이 유효하면 적용할 수 있다.

/// 분석 범위.
enum ClassificationAnalysisScope: Equatable {
    /// 모음의 폴더 전부 — 바뀐 파일만 다시 읽는다.
    case changed
    /// 캐시를 버리고 전부 다시 읽는다.
    case full
    /// 실패했거나 일부만 분석된 폴더만.
    case failed
    /// 고른 폴더만.
    case folders(Set<String>)
}

/// 진행 중인 폴더 분석(화면 표시용).
struct ClassificationAnalysisProgress: Equatable {
    var collectionID: String
    var done = 0
    var total = 0
    var folder = ""
}

/// 분석 중단 신호 — 폴더 읽기 루프가 파일마다 확인한다.
nonisolated final class ClassificationCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

extension SmartArchiveController {
    /// 분류 화면의 전부(추천·항목·집계·폴더 상태) — DB와 캐시만 읽는다.
    func classificationAnalysis(_ collectionID: String, folderIDs: Set<String>? = nil,
                                completion: @escaping @MainActor (ArchiveClassificationAnalysis?, ArchiveClassificationApplication?) -> Void) {
        guard let store else { return }
        reviewQueue.async {
            let analysis = try? ArchiveCollectionClassifier.analysis(collectionID: collectionID, store: store, folderIDs: folderIDs)
            // 버튼의 숫자(저장된 추천 방법 수)를 지금 값으로 맞춘다 — 범위를 좁힌 계산으로는 덮지 않는다.
            if let analysis, folderIDs == nil {
                try? ArchiveAutoReviewRunner.refreshSubgroupMethodCount(collectionID: collectionID, count: analysis.suggestions.count, store: store)
            }
            let last = (try? store.lastClassificationApplication(parentID: collectionID)).flatMap { $0 }
            Task { @MainActor in completion(analysis, last) }
        }
    }

    /// 폴더 항목 안을 읽는다(읽기 전용). 진행은 `classificationProgress`로, 끝나면 보고와 함께 부른다.
    func analyzeFolders(_ collectionID: String, scope: ClassificationAnalysisScope,
                        completion: @escaping @MainActor (ArchiveNestedAnalysisReport?, String?) -> Void) {
        guard let store, classificationProgress == nil else { return }
        let flag = ClassificationCancelFlag()
        classificationCancel = flag
        classificationProgress = ClassificationAnalysisProgress(collectionID: collectionID)
        beginActivity(.autoReviewAnalyzing, id: Self.classificationActivityID(collectionID), detail: "폴더 안 파일 분석")
        var options = ArchiveNestedAnalyzer.Options()
        switch scope {
        case .changed: break
        case .full: options.full = true
        case .failed: options.failedOnly = true
        case .folders(let ids): options.folderIDs = ids
        }
        options.cancelled = { flag.isCancelled }
        options.progress = { [weak self] done, total, folder in
            guard done == total || done % 10 == 0 else { return }   // 파일마다 화면을 깨우지 않는다
            Task { @MainActor [weak self] in
                guard let self, self.classificationProgress?.collectionID == collectionID else { return }
                self.classificationProgress = ClassificationAnalysisProgress(collectionID: collectionID, done: done, total: total, folder: folder)
            }
        }
        let run = options
        Task.detached(priority: .utility) {
            let report: ArchiveNestedAnalysisReport?
            var failure: String?
            do { report = try await ArchiveNestedAnalyzer.analyze(collectionID: collectionID, store: store, options: run) }
            catch { report = nil; failure = "\(error)" }
            let (finished, error) = (report, failure)
            await MainActor.run {
                self.classificationProgress = nil
                self.classificationCancel = nil
                self.endActivity(.autoReviewAnalyzing, id: Self.classificationActivityID(collectionID), failed: finished == nil,
                                 detail: finished.map { $0.cancelled ? "분석 중단" : "폴더 \($0.folders)개 분석" } ?? "분석 실패")
                completion(finished, error)
            }
        }
    }

    func cancelFolderAnalysis() { classificationCancel?.cancel() }

    nonisolated static func classificationActivityID(_ collectionID: String) -> String { "classification-\(collectionID)" }

    /// 계획(Dry Run) — 아무것도 바꾸지 않는다.
    func planClassification(_ parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], mode: ArchiveClassificationMode,
                            completion: @escaping @MainActor (ArchiveClassificationPlan?) -> Void) {
        guard let store else { return }
        let root = archiveRoot.path
        work.async {
            let effective = (try? store.collection(id: parent.id)).flatMap { $0 } ?? parent
            let plan = try? ArchiveClassificationPlanner.plan(parent: effective, drafts: drafts, mode: mode, store: store, root: root)
            Task { @MainActor in completion(plan) }
        }
    }

    func applyClassification(_ parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], mode: ArchiveClassificationMode, method: String?,
                             completion: @escaping @MainActor (ArchiveClassificationResult) -> Void) {
        guard let store, let mover, !isWorking else { return }
        isWorking = true
        // 파일을 옮기는 방식일 때만 "보관 중"으로 알린다(소속만 바꾸는 적용은 바로 끝난다).
        if mode == .physical { beginActivity(.archiving, detail: "\(parent.name) · 세부 분류") }
        let root = archiveRoot.path
        work.async {
            let effective = (try? store.collection(id: parent.id)).flatMap { $0 } ?? parent
            let result = ArchiveClassificationExecutor.apply(parent: effective, drafts: drafts, mode: mode, method: method, store: store, mover: mover, root: root)
            if result.applied > 0 { try? store.setReviewState(parent.id, .applied) }
            Task { @MainActor in
                self.isWorking = false
                if mode == .physical {
                    self.endActivity(.archiving, failed: result.applied == 0 && !result.failures.isEmpty, detail: "\(parent.name) · 세부 분류 \(result.applied)개")
                }
                self.afterFileMovement()
                completion(result)
            }
        }
    }

    func undoClassification(_ applicationID: String, completion: @escaping @MainActor (ArchiveClassificationUndoResult) -> Void) {
        guard let store, let mover, !isWorking else { return }
        isWorking = true
        beginActivity(.restoring, detail: "세부 분류 되돌리기")
        let root = archiveRoot.path
        work.async {
            let result = ArchiveClassificationExecutor.undo(applicationID: applicationID, store: store, mover: mover, root: root)
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.restoring, failed: !result.failures.isEmpty, detail: "세부 분류 되돌리기")
                self.afterFileMovement()
                completion(result)
            }
        }
    }

    /// 세부 모음에 논리로 든 폴더 안 파일(지금 경로로 풀어서). 원본을 찾을 수 없으면 `path`가 nil이다.
    func nestedMembers(of collectionID: String, completion: @escaping @MainActor ([ArchiveClassificationItem]) -> Void) {
        guard let store else { return }
        work.async {
            var folders: [String: ArchiveFileRecord?] = [:]
            var entries: [String: [String: ArchiveNestedEntry]] = [:]
            let items = ((try? store.nestedMembers(of: collectionID)) ?? []).map { member -> ArchiveClassificationItem in
                if folders[member.folderID] == nil {
                    folders[member.folderID] = try? store.file(id: member.folderID)
                    entries[member.folderID] = Dictionary(((try? store.nestedEntries(folderID: member.folderID)) ?? []).map { ($0.relativePath, $0) }, uniquingKeysWith: { a, _ in a })
                }
                let folder = folders[member.folderID] ?? nil
                let entry = entries[member.folderID]?[member.relativePath]
                let path = folder?.currentPath.map { ($0 as NSString).appendingPathComponent(member.relativePath) }
                let parent = (member.relativePath as NSString).deletingLastPathComponent
                return ArchiveClassificationItem(
                    id: member.id, fileName: (member.relativePath as NSString).lastPathComponent,
                    path: path.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }, captureDate: entry?.captureDate,
                    captureSource: entry?.captureSource ?? .unknown, kind: ArchiveFileKind.of(ext: (member.relativePath as NSString).pathExtension),
                    size: entry?.size ?? 0, folderID: member.folderID, relativePath: member.relativePath,
                    sourceGroup: folder.map { parent.isEmpty ? $0.fileName : $0.fileName + "/" + parent })
            }
            Task { @MainActor in completion(items) }
        }
    }

    /// 논리 소속 하나를 뺀다(파일은 그대로).
    func removeNestedMember(_ item: ArchiveClassificationItem, parentID: String, completion: @escaping @MainActor () -> Void) {
        guard let store, let folderID = item.folderID, let relative = item.relativePath else { return }
        work.async {
            _ = try? store.removeNestedMember(parentID: parentID, folderID: folderID, relativePath: relative)
            Task { @MainActor in
                self.scheduleRefresh()
                completion()
            }
        }
    }
}
