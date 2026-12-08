import Foundation

// MARK: - Smart Archive — Auto-Review 실행 (v0.1.2_B3 동일 빌드 수리 2차)
//
// 보관 완료 → 무결성(파일 존재) 확인 → 완전 동일 중복 계획·격리 → 사진 특징(캐시: 새 파일만 계산) → 유사 사진 그룹(검토 대기)
// → 세부 분류 추천 → SUGGESTIONS_READY(요약). 어느 단계가 실패해도 FAILED로 남기고, 이미 끝난 보관·격리는 되돌리지 않는다.
// 유사 사진·세부 분류는 화면을 열 때 캐시된 특징으로 다시 계산한다(빠름) — 결과를 표시하는 것만으로 파일을 옮기지 않는다.

nonisolated enum ArchiveAutoReviewRunner {
    /// 2(Build 4 개선): 유사 그룹을 완전 연결로 묶고, 같은 사진 연결에 시간 조건 — 이전 버전으로 분석한 모음은 "다시 분석"하면 새 방식으로 묶인다.
    static let algorithmVersion = 2

    struct Options {
        var trigger: String = "manual"
        var quarantineExact = true
        var visionPrint = true
        var cancelled: () -> Bool = { false }
        /// 파일 이동(격리)을 앱의 이동 큐와 직렬화한다 — 사용자의 보관·재분류와 겹치지 않게. 기본은 그대로 실행.
        var serialize: (() -> Void) -> Void = { $0() }
        /// 보관 직후 자동 실행: 이번에 들어온 파일이 포함된 완전 동일 그룹만 격리한다(기존 파일끼리의 중복은 사용자가 시작한 분석에서만).
        /// nil이면 모음 전체(사용자가 시작한 분석).
        var focusFileIDs: Set<String>? = nil
        /// 사진 특징 계산 진행(처리한 사진 수, 전체 사진 수) — 실제 처리 개수만 알린다(Activity Glow 진행률, Build 4).
        var progress: (Int, Int) -> Void = { _, _ in }
    }

    @discardableResult
    static func run(collectionID: String, store: ArchiveStore, mover: ArchiveMover, root: String, options: Options = Options(),
                    now: @escaping () -> Date = Date.init) -> ArchiveReviewSummary? {
        do {
            try store.setReviewState(collectionID, .analyzing, trigger: options.trigger, version: algorithmVersion, error: nil, now: now())
            var summary = ArchiveReviewSummary()
            let members = try store.members(of: collectionID)
            let missing = try store.missingMembers(of: collectionID)
            if !missing.isEmpty { summary.notes.append("파일 없는 소속 \(missing.count)개(정리는 모음 화면에서 승인)") }

            // 완전 동일 중복
            var plan = ArchiveExactPlan()
            var run = ArchiveQuarantineRunResult(batchID: "")
            var stepError: Error?
            // 계획(진행 중 작업 확인 포함)과 격리를 이동 큐 안에서 한 번에 — 그 사이 다른 이동이 끼어들지 않는다.
            options.serialize {
                do {
                    let context = ArchiveDuplicateContext(collectionID: collectionID, pinned: try store.keepPinnedIDs(), primaryByFile: try store.primaryCollectionIDs(),
                                                          activeFileIDs: try store.activeOperationFileIDs(), membershipCounts: try store.membershipCounts(),
                                                          cancelled: options.cancelled)
                    plan = ArchiveDuplicateDetector.exactPlan(members: members, context: context)
                    let groups = focused(plan.groups, options.focusFileIDs)
                    if options.quarantineExact, groups.contains(where: { !$0.duplicateIDs.isEmpty }) {
                        run = ArchiveDuplicateExecutor.quarantine(groups: groups, reason: "exact", collectionID: collectionID, root: root,
                                                                  store: store, mover: mover, verifyRepresentative: verify)
                    }
                } catch {
                    stepError = error
                }
            }
            if let stepError { throw stepError }
            summary.exactGroups = plan.groups.count
            summary.exactHeld = plan.heldCount
            let untouched = plan.groups.count - focused(plan.groups, options.focusFileIDs).count
            if options.quarantineExact, untouched > 0 {
                summary.notes.append("이번에 보관한 파일과 관계없는 기존 중복 \(untouched)그룹은 자동으로 옮기지 않음 — '다시 분석'으로 정리")
            } else if !options.quarantineExact, !plan.groups.isEmpty {
                summary.notes.append("완전 동일 \(plan.groups.count)그룹 — 자동으로 옮기지 않음('다시 분석'으로 정리)")
            }
            if options.quarantineExact, plan.quarantineCount > 0 {
                summary.exactQuarantined = run.quarantined.count
                summary.exactHeld += run.failed.count
                let sizes = Dictionary(plan.groups.flatMap { g in g.duplicateIDs.map { ($0, g.size) } }, uniquingKeysWith: { a, _ in a })
                summary.exactBytes = run.quarantined.reduce(0) { $0 + (sizes[$1] ?? 0) }
                if !run.quarantined.isEmpty { summary.notes.append("완전 동일 파일 \(run.quarantined.count)개를 정리 보관함으로 옮김(복원 가능)") }
            }
            if options.cancelled() { throw CancellationError() }

            // 특징(증분)
            let current = try store.members(of: collectionID).filter { $0.lifecycle == .archived }
            let computed = try features(for: current, store: store, visionPrint: options.visionPrint, cancelled: options.cancelled, progress: options.progress)
            summary.analyzedFiles = current.count
            summary.newFiles = computed
            // Build 4: 분석 시점의 유사 사진 그룹 목록을 저장한다(연속 검토 화면이 바로 열리고 그룹 ID가 고정된다). 선택·상태는 그대로.
            let groups = try computeSimilarGroups(collectionID: collectionID, store: store)
            try store.saveSimilarGroups(groups.groups, collectionID: collectionID, firstCapture: groups.firstCapture)
            summary.similarGroups = groups.groups.count
            summary.subgroupMethods = try subgroupSuggestions(collectionID: collectionID, store: store).count
            try store.setReviewState(collectionID, .suggestionsReady, summary: summary, error: nil, now: now())
            return summary
        } catch {
            try? store.setReviewState(collectionID, .failed, error: (error is CancellationError) ? "중단됨 — 다시 시작할 수 있습니다" : "\(error)", now: now())
            return nil
        }
    }

    /// 자동 실행 범위 — 집중 파일이 하나라도 든 그룹만(대표본·중복본·보류 포함). nil이면 전부.
    static func focused(_ groups: [ArchiveExactGroup], _ focus: Set<String>?) -> [ArchiveExactGroup] {
        guard let focus else { return groups }
        return groups.filter { g in ([g.representativeID] + g.duplicateIDs + g.held.map(\.fileID)).contains(where: focus.contains) }
    }

    /// 대표본 재확인 — 디스크에 있고 지금 내용이 그룹 해시와 같다.
    static func verify(_ rep: ArchiveFileRecord, _ sha: String) -> Bool {
        guard let path = rep.currentPath, FileManager.default.fileExists(atPath: path) else { return false }
        return (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: path))) == sha
    }

    /// 최종 삭제 직전 재확인 — 사유(문자열)를 돌려주면 그 파일은 지우지 않는다.
    static func purgeCheck(store: ArchiveStore) -> (ArchiveQuarantineEntry) -> String? {
        { entry in
            guard let repID = entry.representativeID, let rep = try? store.file(id: repID), let repPath = rep.currentPath,
                  FileManager.default.fileExists(atPath: repPath), rep.lifecycle == .archived else { return "보존 대표본을 찾을 수 없음" }
            guard let current = try? ArchiveHashing.sha256(of: URL(fileURLWithPath: entry.quarantinePath)) else { return "격리본을 읽을 수 없음" }
            if let expected = entry.sha256, current != expected { return "격리 후 격리본 내용이 바뀜" }
            if entry.reason == "exact", (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: repPath))) != current { return "대표본 내용이 격리본과 다름" }
            if (try? store.activeOperationFileIDs())?.contains(entry.fileID) == true { return "진행 중인 작업에 포함" }
            return nil
        }
    }

    /// 사진 특징을 계산해 캐시한다(내용 해시·버전이 같으면 건너뜀). 새로 계산한 수.
    @discardableResult
    static func features(for records: [ArchiveFileRecord], store: ArchiveStore, visionPrint: Bool = true, cancelled: () -> Bool = { false },
                         progress: (Int, Int) -> Void = { _, _ in }) throws -> Int {
        var computed = 0
        let photos = records.filter { ArchiveFileKind.of(ext: $0.metadata.ext.isEmpty ? ($0.fileName as NSString).pathExtension : $0.metadata.ext) == .photo }
        progress(0, photos.count)
        for (index, record) in photos.enumerated() {
            if cancelled() { throw CancellationError() }
            defer { progress(index + 1, photos.count) }
            guard let path = record.currentPath else { continue }
            if try store.cachedFeatures(fileID: record.id, contentSHA: record.sha256) != nil { continue }
            guard let f = ArchiveImageAnalyzer.features(of: URL(fileURLWithPath: path), visionPrint: visionPrint) else { continue }
            try store.saveFeatures(f, fileID: record.id, contentSHA: record.sha256)
            computed += 1
        }
        return computed
    }

    /// 아직 결정하지 않은 유사 사진 그룹(검토 완료·건너뜀으로 정한 그룹은 다시 묻지 않음).
    static func pendingSimilarGroups(collectionID: String, store: ArchiveStore) throws -> [ArchiveSimilarGroup] {
        let decided = try store.reviewDecisions(collectionID: collectionID)
        return try computeSimilarGroups(collectionID: collectionID, store: store).groups.filter { decided[$0.key] == nil }
    }

    /// 캐시된 특징으로 유사 사진 그룹을 계산한다(촬영 시각순으로 정렬 — 화면 순서·그룹 번호의 기준).
    static func computeSimilarGroups(collectionID: String, store: ArchiveStore) throws -> (groups: [ArchiveSimilarGroup], firstCapture: [String: Date]) {
        var captures: [String: Date] = [:]
        let items = try store.members(of: collectionID).filter { $0.lifecycle == .archived && $0.currentPath != nil }.compactMap { r -> ArchiveSimilarItem? in
            guard let f = try store.cachedFeatures(fileID: r.id, contentSHA: r.sha256) else { return nil }
            if let d = r.metadata.captureDate { captures[r.id] = d }
            return ArchiveSimilarItem(fileID: r.id, fileName: r.fileName, size: r.size, captureDate: r.metadata.captureDate, features: f)
        }
        let groups = ArchiveSimilarity.groups(items, distance: ArchiveImageAnalyzer.memoizedDistance())
        var first: [String: Date] = [:]
        for g in groups { first[g.key] = g.fileIDs.compactMap { captures[$0] }.min() }
        let ordered = groups.sorted { (first[$0.key] ?? .distantFuture, $0.key) < (first[$1.key] ?? .distantFuture, $1.key) }
        return (ordered, first)
    }

    /// 세부 분류 추천 — 아직 세부 모음에 들지 않은 낱개 파일과 폴더 항목 안 파일 대상(v0.1.3 B9: `ArchiveCollectionClassifier`).
    /// B8까지는 이 모음 폴더에 보관된 낱개 파일만 봤고 폴더 항목은 통째로 빠졌다.
    static func subgroupSuggestions(collectionID: String, store: ArchiveStore) throws -> [ArchiveSubgroupSuggestion] {
        try ArchiveCollectionClassifier.analysis(collectionID: collectionID, store: store).suggestions
    }
}
