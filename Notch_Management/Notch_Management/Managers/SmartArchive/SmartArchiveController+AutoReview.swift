import AppKit

// MARK: - SmartArchiveController — 수신함 숨김 · 파일 없는 소속 정리 · Auto-Review · 중복 정리 보관함 · 세부 모음 (v0.1.2_B3 수리 2차)
//
// 원칙: 수신함에서 숨기기는 DB 표시만 바꾼다. 실제 삭제는 사용자가 확인한 뒤 휴지통으로(영구 삭제 아님).
// Auto-Review는 이 빌드에서 완료된 보관 작업(또는 사용자가 시작한 분석)만 대기열에 넣는다 — 기존 모음을 앱 시작 때 자동으로 정리하지 않는다.
// 모든 파일 이동(격리·복원·세부 모음 정리)은 저널 이동기를 거치고, 최종 삭제는 파일마다 대표본을 다시 확인한다.

extension SmartArchiveController {
    nonisolated static let autoReviewKey = "autoReview.enabled"

    // MARK: 수신함 표시

    func setInboxHidden(_ urls: [URL], hidden: Bool) {
        guard let store, !urls.isEmpty else { return }
        let paths = urls.map(ArchivePaths.canonical)
        work.async {
            do { try store.setInboxHidden(paths: paths, hidden: hidden) } catch { NSLog("[SmartArchive] inbox hide failed: %@", "\(error)") }
            Task { @MainActor in self.scheduleRefresh() }
        }
    }

    /// 숨긴 항목 전부 다시 보이기.
    func unhideAllInbox() { setInboxHidden(hiddenInboxPaths.map { URL(fileURLWithPath: $0) }, hidden: false) }

    /// 실제 파일 삭제 확인 화면에 보일 영향 — 모음 소속(파일이 없어도 소속은 남아 "파일 없음"으로 보인다).
    func deletionImpact(_ urls: [URL]) -> (count: Int, bytes: Int64, collections: [String: Int]) {
        var bytes: Int64 = 0
        var collections: [String: Int] = [:]
        for url in urls {
            bytes += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            if let id = recordsByPath[ArchivePaths.canonical(url)]?.id {
                for name in collectionNamesByFile[id] ?? [] { collections[name, default: 0] += 1 }
            }
        }
        return (urls.count, bytes, collections)
    }

    // MARK: 파일 없는 소속(Ghost)

    func loadMissingMembers(_ collectionID: String, completion: @escaping @MainActor ([ArchiveMissingMember]) -> Void) {
        guard let store else { return }
        work.async {
            let missing = (try? store.missingMembers(of: collectionID)) ?? []
            Task { @MainActor in completion(missing) }
        }
    }

    /// 사용자가 승인한 파일 없는 소속 정리 — 소속만 뺀다(저널 reassign · 되돌리기 가능). 파일은 이미 없다.
    func removeMissingMembers(_ collectionID: String, fileIDs: [String], completion: @escaping @MainActor (Int, [String]) -> Void) {
        guard let store, let mover, !fileIDs.isEmpty else { return }
        work.async {
            let items: [(fileID: String, change: ArchiveAssignmentChange)] = fileIDs.compactMap { id in
                guard let before = try? store.assignmentSnapshot(fileID: id, collectionIDs: [collectionID]) else { return nil }
                var after = before
                after.memberships = before.memberships.map { ArchiveMembershipState(collectionID: $0.collectionID, source: nil, excluded: false) }
                return (id, ArchiveAssignmentChange(before: before, after: after))
            }
            let outcomes = mover.reassign(items)
            let failures = outcomes.compactMap { $0.error?.description }
            Task { @MainActor in
                self.scheduleRefresh()
                self.scheduleHistoryQuery(debounce: 0)
                completion(outcomes.count - failures.count, failures)
            }
        }
    }

    // MARK: Auto-Review

    func setAutoReviewEnabled(_ on: Bool) {
        autoReviewEnabled = on
        guard let store else { return }
        work.async { try? store.setSetting(Self.autoReviewKey, on ? "1" : "0") }
    }

    /// 보관 완료("archive")는 이번에 보관된 파일(`focus`)이 든 완전 동일 그룹만 격리한다(기존 파일끼리의 중복은 옮기지 않음).
    /// 사용자가 시작한 분석("manual")은 모음 전체. 재시작 재개("resume")는 대상 파일을 알 수 없어 격리 없이 분석만.
    func queueAutoReview(_ collectionID: String, trigger: String, focus: Set<String> = []) {
        guard let store, let mover else { return }
        if trigger == "archive" && !autoReviewEnabled { return }
        if trigger == "archive" { reviewFocus[collectionID, default: []].formUnion(focus) }
        guard !reviewsInFlight.contains(collectionID) else {
            // 분석 중 — 끝나면 한 번 더(사용자 시작이 우선).
            if reviewRerun[collectionID] != "manual" { reviewRerun[collectionID] = trigger }
            return
        }
        reviewsInFlight.insert(collectionID)
        let root = archiveRoot.path
        let work = self.work
        let focusIDs = trigger == "archive" ? reviewFocus.removeValue(forKey: collectionID) ?? [] : nil
        try? store.setReviewState(collectionID, .queued, trigger: trigger, version: ArchiveAutoReviewRunner.algorithmVersion)
        scheduleRefresh()
        let name = collections.first { $0.collection.id == collectionID }?.collection.name ?? "모음"
        let activityID = Self.reviewActivityID(collectionID)
        beginActivity(.autoReviewAnalyzing, id: activityID, detail: name)
        reviewQueue.async {
            var options = ArchiveAutoReviewRunner.Options()
            options.trigger = trigger
            options.serialize = { block in work.sync(execute: block) }
            options.focusFileIDs = focusIDs
            options.quarantineExact = trigger != "resume"
            // 실제 처리한 사진 수로만 진행률을 알린다(정수 %가 바뀔 때만 메인으로).
            var lastPercent = -1
            options.progress = { done, total in
                guard total > 0 else { return }
                let percent = done * 100 / total
                guard percent != lastPercent else { return }
                lastPercent = percent
                // 사진을 다 본 뒤의 유사 그룹 계산은 진행률을 잴 수 없어 불확정으로 둔다(100%에 멈춘 것처럼 보이지 않게).
                let finished = done >= total
                Task { @MainActor in
                    self.beginActivity(.autoReviewAnalyzing, id: activityID,
                                       detail: finished ? "\(name) · 유사 그룹 계산" : "\(name) · 사진 \(done)/\(total)",
                                       progress: finished ? nil : Double(done) / Double(total))
                }
            }
            let summary = ArchiveAutoReviewRunner.run(collectionID: collectionID, store: store, mover: mover, root: root, options: options)
            let unreviewed = summary == nil ? 0 : ((try? store.similarReview(collectionID: collectionID)).map { ArchiveStore.reviewProgress($0).unreviewed } ?? 0)
            Task { @MainActor in
                self.reviewsInFlight.remove(collectionID)
                self.endActivity(.autoReviewAnalyzing, id: activityID, failed: summary == nil, detail: summary == nil ? "\(name) · Auto-Review 실패" : "\(name) · Auto-Review 완료")
                // 확인할 유사 사진 그룹이 남아 있으면 "검토 대기"(10분 또는 검토 화면을 열 때까지).
                if unreviewed > 0 { self.beginActivity(.awaitingUserReview, id: Self.awaitingActivityID(collectionID), detail: "\(name) · 유사 사진 \(unreviewed)그룹") }
                if (summary?.exactQuarantined ?? 0) > 0 { self.tray?.scan(); self.scheduleHistoryQuery(debounce: 0) }
                self.scheduleRefresh()
                if let next = self.reviewRerun.removeValue(forKey: collectionID) { self.queueAutoReview(collectionID, trigger: next) }
            }
        }
    }

    // MARK: 유사 사진 연속 검토 (Build 4) — 확정은 상태만, 실제 격리는 일괄 적용(승인) 때만

    /// 검토 목록. 업그레이드 전에 분석한 모음은 저장된 특징으로 그룹 목록을 만들어 둔다(다시 분석하지 않음).
    func loadSimilarReview(_ collectionID: String, completion: @escaping @MainActor ([ArchiveReviewGroup], String?) -> Void) {
        guard let store else { return }
        reviewQueue.async {
            if (try? store.similarGroupSnapshot(collectionID: collectionID).isEmpty) ?? true,
               let computed = try? ArchiveAutoReviewRunner.computeSimilarGroups(collectionID: collectionID, store: store), !computed.groups.isEmpty {
                try? store.saveSimilarGroups(computed.groups, collectionID: collectionID, firstCapture: computed.firstCapture)
            }
            let groups = (try? store.similarReview(collectionID: collectionID)) ?? []
            let anchor = (try? store.reviewAnchor(collectionID: collectionID)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
            Task { @MainActor in completion(groups, anchor) }
        }
    }

    /// 선택·확정·건너뛰기·재검토·모두 보존 — 바뀐 그룹만 다시 읽어 돌려준다(오류는 문자열).
    func updateReview(_ collectionID: String, group: ArchiveReviewGroup, action: SimilarReviewAction,
                      completion: @escaping @MainActor (ArchiveReviewGroup?, String?) -> Void) {
        guard let store else { return }
        work.async {
            var failure: String?
            do {
                switch action {
                case .select(let fileID, let selection): try store.setReviewSelection(collectionID: collectionID, group: group, fileID: fileID, selection)
                case .confirm: try store.confirmReview(collectionID: collectionID, group: group)
                case .skip: try store.skipReview(collectionID: collectionID, group: group)
                case .reopen: try store.reopenReview(collectionID: collectionID, groupKey: group.key)
                case .keepAll: try store.keepAllInReview(collectionID: collectionID, group: group)
                }
                if case .select = action {} else { try? store.setReviewAnchor(collectionID: collectionID, groupKey: group.key) }
            } catch {
                failure = (error as? ArchiveReviewError)?.description ?? "\(error)"
            }
            let refreshed = (try? store.similarReview(collectionID: collectionID, keys: [group.key]))?.first
            let message = failure
            Task { @MainActor in
                if case .confirm = action, message == nil { self.scheduleRefresh() }
                completion(refreshed, message)
            }
        }
    }

    func similarApplyPlan(_ collectionID: String, completion: @escaping @MainActor (ArchiveSimilarApplyPlan) -> Void) {
        guard let store else { return }
        work.async {
            let plan = (try? store.similarApplyPlan(collectionID: collectionID)) ?? ArchiveSimilarApplyPlan()
            Task { @MainActor in completion(plan) }
        }
    }

    /// 승인한 일괄 격리 — 기존 격리 엔진(저널·소속 정리·복원 가능). 진행 중에는 Activity를 "격리 중"으로.
    func applySimilarQuarantine(_ collectionID: String, plan: ArchiveSimilarApplyPlan, completion: @escaping @MainActor (ArchiveQuarantineRunResult) -> Void) {
        guard let store, let mover, !isWorking, plan.fileCount > 0 else { return }
        isWorking = true
        beginActivity(.duplicateQuarantining, detail: "유사 사진 \(plan.fileCount)개")
        let root = archiveRoot.path
        work.async {
            let result = ArchiveSimilarApplyExecutor.apply(plan, collectionID: collectionID, root: root, store: store, mover: mover)
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.duplicateQuarantining, failed: !result.failed.isEmpty && result.quarantined.isEmpty, detail: "격리 \(result.quarantined.count)개")
                self.afterFileMovement()
                completion(result)
            }
        }
    }

    func exactReviewGroups(_ collectionID: String, completion: @escaping @MainActor ([ArchiveExactReviewGroup]) -> Void) {
        guard let store else { return }
        work.async {
            let groups = (try? store.exactReviewGroups(collectionID: collectionID)) ?? []
            Task { @MainActor in completion(groups) }
        }
    }

    func setKeepPinned(_ fileIDs: [String], _ pinned: Bool) {
        guard let store else { return }
        work.async { try? store.setKeepPinned(fileIDs, pinned) }
    }

    // MARK: 중복 정리 보관함

    func loadQuarantine(collectionID: String?, completion: @escaping @MainActor ([ArchiveQuarantineEntry], ArchiveQuarantineSummary, [String: ArchiveFileRecord]) -> Void) {
        guard let store else { return }
        work.async {
            let entries = (try? store.quarantineEntries(collectionID: collectionID)) ?? []
            let summary = (try? store.quarantineSummary(collectionID: collectionID)) ?? ArchiveQuarantineSummary()
            let reps = Set(entries.compactMap(\.representativeID))
            let records = Dictionary(reps.compactMap { try? store.file(id: $0) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            Task { @MainActor in completion(entries, summary, records) }
        }
    }

    func restoreQuarantined(_ fileIDs: [String], completion: @escaping @MainActor (Int, [String]) -> Void) {
        guard let mover, let store, !fileIDs.isEmpty else { return }
        let root = archiveRoot.path
        beginActivity(.restoring, detail: "파일 \(fileIDs.count)개")
        work.async {
            let folders = Self.quarantineFolders(fileIDs, store: store)
            let outcomes = mover.restore(fileIDs: fileIDs)
            _ = ArchiveFolderCleanup.removeEmptyFolders(folders, root: root)   // 빈 보관함 하위 폴더만(rmdir)
            // 복원한 사진은 유사 사진 검토에서 "보존"으로(다시 격리 대상으로 남지 않게, Build 4)
            try? store.keepAfterRestore(fileIDs: outcomes.filter { $0.error == nil }.map(\.fileID))
            let failures = outcomes.compactMap { o in o.error.map { "\(o.fileID.isEmpty ? "" : o.fileID): \($0.description)" } }
            Task { @MainActor in
                self.endActivity(.restoring, failed: !failures.isEmpty && failures.count == outcomes.count, detail: "복원 \(outcomes.count - failures.count)개")
                self.afterFileMovement()
                completion(outcomes.count - failures.count, failures)
            }
        }
    }

    /// 최종 삭제 — 화면에서 한 번 승인한 묶음. 파일마다 대표본·해시를 다시 확인하고 통과한 것만 지운다.
    func purgeQuarantined(_ fileIDs: [String], completion: @escaping @MainActor (ArchivePurgeResult) -> Void) {
        guard let store, let mover, !fileIDs.isEmpty else { return }
        let root = archiveRoot.path
        work.async {
            let folders = Self.quarantineFolders(fileIDs, store: store)
            let result = mover.purge(fileIDs: fileIDs, verify: ArchiveAutoReviewRunner.purgeCheck(store: store))
            _ = ArchiveFolderCleanup.removeEmptyFolders(folders, root: root)   // 빈 보관함 하위 폴더만(rmdir)
            Task { @MainActor in
                self.afterFileMovement()
                completion(result)
            }
        }
    }

    nonisolated static func quarantineFolders(_ fileIDs: [String], store: ArchiveStore) -> [String] {
        let wanted = Set(fileIDs)
        return Array(Set(((try? store.quarantineEntries()) ?? []).filter { wanted.contains($0.fileID) }
            .map { ($0.quarantinePath as NSString).deletingLastPathComponent }))
    }

    // MARK: 세부 모음

    func subgroupSuggestions(_ collectionID: String, completion: @escaping @MainActor ([ArchiveSubgroupSuggestion], [String: ArchiveFileRecord], [ArchiveCollection]) -> Void) {
        guard let store else { return }
        reviewQueue.async {
            let computed = try? ArchiveAutoReviewRunner.subgroupSuggestions(collectionID: collectionID, store: store)
            let suggestions = computed ?? []
            // 버튼의 숫자(저장된 추천 방법 수)를 지금 계산한 값으로 맞춘다 — 계산에 실패했으면 건드리지 않는다(v0.1.3 B8).
            if let computed { try? ArchiveAutoReviewRunner.refreshSubgroupMethodCount(collectionID: collectionID, count: computed.count, store: store) }
            let records = Dictionary(((try? store.members(of: collectionID)) ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let subs = (try? store.subgroups(of: collectionID)) ?? []
            Task { @MainActor in completion(suggestions, records, subs) }
        }
    }

    func subgroupAvailability(_ collectionID: String, completion: @escaping @MainActor (ArchiveSubgroupAvailability?) -> Void) {
        guard let store else { return }
        reviewQueue.async {
            let availability = try? ArchiveAutoReviewRunner.subgroupAvailability(collectionID: collectionID, store: store)
            Task { @MainActor in completion(availability) }
        }
    }

    func planSubgroups(_ parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], completion: @escaping @MainActor (ArchiveSubgroupPlan) -> Void) {
        guard let store else { return }
        let root = archiveRoot.path
        work.async {
            let ids = Set(drafts.flatMap(\.fileIDs))
            let records = Dictionary(ids.compactMap { try? store.file(id: $0) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let folders = Dictionary(((try? store.subgroups(of: parent.id)) ?? []).compactMap { c in c.archiveFolder.map { (c.id, $0) } }, uniquingKeysWith: { a, _ in a })
            let effective = (try? store.collection(id: parent.id)).flatMap { $0 } ?? parent
            let plan = ArchiveSubgroupPlanner.plan(parent: effective, drafts: drafts, records: records, primaryByFile: (try? store.primaryCollectionIDs()) ?? [:],
                                                   existingFolders: folders, root: root)
            Task { @MainActor in completion(plan) }
        }
    }

    func applySubgroups(_ plan: ArchiveSubgroupPlan, parent: ArchiveCollection, completion: @escaping @MainActor (ArchiveSubgroupResult) -> Void) {
        guard let store, let mover, plan.canExecute, !isWorking else { return }
        isWorking = true
        beginActivity(.archiving, detail: "\(parent.name) · 세부 모음")
        work.async {
            let result = ArchiveSubgroupExecutor.execute(plan, parent: parent, store: store, mover: mover)
            if result.moved > 0 { try? store.setReviewState(parent.id, .applied) }
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.archiving, failed: result.moved == 0 && !result.failures.isEmpty, detail: "\(parent.name) · 세부 모음 \(result.moved)개")
                self.lastBatch = SmartArchiveBatchResult(batchID: result.batchID, moved: result.moved, failures: result.failures,
                                                         destinations: [], collectionID: parent.id)
                self.afterFileMovement()
                completion(result)
            }
        }
    }
}

/// 유사 사진 검토 화면의 동작(Build 4).
enum SimilarReviewAction {
    case select(String, ArchiveReviewSelection)
    case confirm, skip, reopen, keepAll
}
