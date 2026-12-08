import AppKit

// MARK: - 백업 흐름(지시서 §7·§8·§15)
//
// 원본 고르기(선반 선택·모음·프로필) → [작업 큐] 스냅샷 → 겹침 검사 → 계획 → 백업 전 중복 분석 → 미리보기
// → 사용자 승인("백업 시작") → [작업 큐] 원본을 다시 읽어 비교(바뀌었으면 다시 계획하고 다시 보여 줌, 실행하지 않음)
// → 끝나지 않은 저널 복구 → 계획 다시 만들기(대상 쪽 변화도 비교) → 작업 기록(COPYING) → 실행(진행·취소) → 결과·작업 기록.

/// 작업 큐가 돌려주는 준비 결과.
nonisolated enum SmartBackupPrepareOutcome: Sendable {
    case ready(BackupPreparation)
    case cancelled
    case failed(String)
}

/// 실행 결과(다시 계획한 경우 포함).
nonisolated enum SmartBackupRunOutcome: Sendable {
    case finished(SmartBackupRunSummary)
    case replanned(BackupPreparation)
    case failed(String, BackupSessionRecord?)
}

extension SmartBackupController {
    // MARK: 원본

    /// 선반에서 고른 파일 → 기록 id(아직 등록되지 않은 항목은 센다). 폴더 레코드는 folderIDs.
    func setTraySource(_ urls: [URL]) {
        let records = urls.compactMap { archive?.recordsByPath[ArchivePaths.canonical($0)] }
        source = .traySelection(fileIDs: records.filter { !$0.isDirectory }.map(\.id), folderIDs: records.filter(\.isDirectory).map(\.id),
                                unregistered: urls.count - records.count)
    }

    /// 선반의 "선택 항목 백업" — 원본을 정하고 Smart Backup 창의 백업 탭을 연다.
    func backUpTraySelection(_ urls: [URL]) {
        setTraySource(urls)
        openWindow(.backup)
    }

    /// 모음 화면의 "모음 백업".
    func backUpCollections(_ ids: [String]) {
        source = .collections(ids)
        openWindow(.backup)
    }

    func sourceLabel(_ source: SmartBackupSource) -> String {
        switch source {
        case .traySelection(let files, let folders, _):
            return "선반 선택 \(files.count + folders.count)개" + (folders.isEmpty ? "" : "(폴더 \(folders.count))")
        case .collections(let ids):
            let names = ids.compactMap { id in archive?.collections.first { $0.id == id }?.collection.name }
            return names.isEmpty ? "모음 \(ids.count)개" : "모음: " + names.joined(separator: ", ")
        case .profile(let p): return "프로필: \(p.name)"
        }
    }

    // MARK: 분석·미리보기

    /// 선택한 원본과 대상으로 미리보기를 만든다(아무것도 쓰지 않는다 — 끝나지 않은 저널 복구만 예외).
    func prepareBackup() {
        guard let archiveStore else { lastError = "선반 기록 저장소가 열리지 않아 백업할 수 없습니다."; return }
        guard let source, !source.selection.isEmpty else { lastError = "백업할 원본(선반 선택·모음·프로필)을 먼저 고르세요."; return }
        guard let status = selectedDestination else { lastError = "백업 위치를 먼저 고르세요."; return }
        guard status.isOnline, let root = status.root else { lastError = status.check.message ?? "백업 매체가 연결되지 않았습니다."; return }
        guard let started = beginJob(.prepare, state: .scanning, root: root, message: "원본 확인 중") else { return }
        preparation = nil
        let input = PrepareInput(source: source, label: sourceLabel(source), destination: status.destination, root: root, archiveStore: archiveStore,
                                 hashCache: hashCache, env: env, shelf: shelfLocations, store: store, notify: recoveryNotifier())
        let report = progressReporter(started.id)
        let token = started.token
        queue.async {
            let outcome = Self.prepareWork(input, token: token, progress: report)
            Self.onMain { self.applyPrepare(outcome, jobID: started.id) }
        }
    }

    private func applyPrepare(_ outcome: SmartBackupPrepareOutcome, jobID: String) {
        switch outcome {
        case .ready(let prep):
            preparation = prep
            finishJob(jobID, state: .ready, message: "미리보기를 확인한 뒤 백업을 시작하세요.")
        case .cancelled:
            finishJob(jobID, state: .cancelled, message: "분석을 취소했습니다.")
        case .failed(let message):
            finishJob(jobID, state: .failed, message: message)
            lastError = message
        }
    }

    nonisolated struct PrepareInput: Sendable {
        var source: SmartBackupSource
        var label: String
        var destination: BackupDestination
        var root: URL
        var archiveStore: ArchiveStore
        var hashCache: BackupHashCache?
        var env: SmartBackupEnvironment
        var shelf: [URL]
        var store: BackupStore?
        var notify: @Sendable (SmartBackupRootRecovery, String?, String) -> Void
    }

    /// 작업 큐: (복구) → 스냅샷 → 겹침 → 계획 → 중복 분석 → 미리보기 수치.
    nonisolated static func prepareWork(_ input: PrepareInput, token: SmartBackupCancelToken,
                                        progress: @escaping @Sendable (SmartBackupProgress) -> Void,
                                        snapshot existing: BackupSourceSnapshot? = nil, replannedReason: String? = nil) -> SmartBackupPrepareOutcome {
        do {
            let recovery = recoverRoot(input.root, backupRootID: input.destination.backupRootID, store: input.store, now: input.env.now)
            input.notify(recovery, input.destination.id, input.destination.lastKnownVolumeName)
            if let problem = recovery.problems.first, recovery.backup == nil, !BackupJournal.pending(root: input.root).isEmpty { return .failed(problem) }
            progress(SmartBackupProgress(phase: .scanning, current: "원본 스냅샷"))
            let snapshot = try existing ?? BackupSourceResolver(store: input.archiveStore).resolve(input.source.selection)
            if token.isCancelled { return .cancelled }
            let overlap = BackupOverlap.problem(sources: BackupPreAnalysis.overlapSources(snapshot, extra: input.shelf), destinationRoot: input.root)
            let volume = input.env.volumeInfo(input.root)
            let engine = BackupEngine(root: input.root, backupRootID: input.destination.backupRootID, maxFileSize: volume?.maxFileSize, now: input.env.now)
            progress(SmartBackupProgress(phase: .analyzing, filesTotal: snapshot.items.count, current: "계획"))
            let plan = try engine.plan(snapshot: snapshot)
            let hasher = BackupHasher(cache: SmartBackupSeededHashCache(seeded: BackupPreAnalysis.seededHashes(plan: plan, root: input.root),
                                                                       base: input.hashCache))
            let context = DuplicateAnalysisContext(mode: .preBackup, rootPath: input.root.path,
                                                   existingDestination: BackupPreAnalysis.existingDestination(root: input.root))
            let report = DuplicateAnalyzer.analyze(items: BackupPreAnalysis.scanItems(snapshot), context: context, hasher: hasher, maxConcurrentReads: 2,
                                                   progress: { progress(SmartBackupProgress($0)) }, cancelled: { token.isCancelled })
            if token.isCancelled || report.cancelled { return .cancelled }
            let preview = BackupPreviewSummary.make(snapshot: snapshot, plan: plan, report: report)
            return .ready(BackupPreparation(id: UUID().uuidString, source: input.source, sourceLabel: input.label, destination: input.destination,
                                            root: input.root, volume: volume, snapshot: snapshot, plan: plan, report: report, preview: preview,
                                            overlapProblem: overlap, replannedReason: replannedReason, preparedAt: input.env.now()))
        } catch {
            return .failed(describe(error))
        }
    }

    // MARK: 실행

    /// 사용자가 미리보기를 보고 승인했을 때만. 원본이 그사이 바뀌었으면 실행하지 않고 새 미리보기를 보인다.
    func startBackup(approved: Bool) {
        guard approved else { lastError = "미리보기를 확인하고 '백업 시작'을 승인해야 실행합니다."; return }
        guard let store, let archiveStore, let prep = preparation else { lastError = "먼저 분석·미리보기를 만드세요."; return }
        guard prep.canStart else { lastError = prep.blockingProblems.first; return }
        guard let status = destinations.first(where: { $0.id == prep.destination.id }), status.isOnline, let root = status.root,
              BackupRealPath.resolve(root) == BackupRealPath.resolve(prep.root) else {
            lastError = "백업 매체 연결이 바뀌었습니다 — 다시 분석하세요."
            preparation = nil
            return
        }
        guard let started = beginJob(.backup, state: .scanning, root: root, message: "원본 다시 확인 중") else { return }
        let input = PrepareInput(source: prep.source, label: prep.sourceLabel, destination: prep.destination, root: root, archiveStore: archiveStore,
                                 hashCache: hashCache, env: env, shelf: shelfLocations, store: store, notify: recoveryNotifier())
        let report = progressReporter(started.id)
        let token = started.token
        queue.async {
            let outcome = Self.runWork(input, prepared: prep, store: store, token: token, progress: report)
            Self.onMain { self.applyRun(outcome, jobID: started.id) }
        }
    }

    private func applyRun(_ outcome: SmartBackupRunOutcome, jobID: String) {
        switch outcome {
        case .finished(let summary):
            lastRun = summary
            preparation = nil
            let state = summary.session.state
            let message = summary.interruptionMessage ?? Self.runMessage(summary.result, state: state)
            finishJob(jobID, state: state, message: message)
            if state == .interrupted || state == .failed { lastError = message }
        case .replanned(let prep):
            preparation = prep
            finishJob(jobID, state: .ready, message: prep.replannedReason)
            notice = prep.replannedReason
        case .failed(let message, let session):
            if let session { lastRun = SmartBackupRunSummary(result: Self.emptyResult(session.id, state: session.state), session: session, excluded: [], interruptionMessage: message) }
            finishJob(jobID, state: session?.state ?? .failed, message: message)
            lastError = message
        }
        reloadRecords()
        refreshStatus()
    }

    nonisolated static func runMessage(_ r: BackupRunResult, state: BackupJobState) -> String {
        "\(SmartBackupFormat.state(state)) — 복사 \(r.copied) · 재사용 \(r.reused) · 검증 \(r.verified) · 실패 \(r.failed.count)"
    }

    nonisolated static func emptyResult(_ sessionID: String, state: BackupJobState) -> BackupRunResult {
        BackupRunResult(sessionID: sessionID, state: state, generationSequence: nil, copied: 0, reused: 0, verified: 0, failed: [], bytesWritten: 0,
                        displaced: 0, renamedForCollision: 0, fsyncFallbacks: 0)
    }

    /// 작업 큐: 오래된 계획 막기 → 복구 → 다시 계획 → 기록 → 실행 → 기록.
    nonisolated static func runWork(_ input: PrepareInput, prepared: BackupPreparation, store: BackupStore, token: SmartBackupCancelToken,
                                    progress: @escaping @Sendable (SmartBackupProgress) -> Void) -> SmartBackupRunOutcome {
        let env = input.env
        let root = input.root
        // 1) 원본을 다시 읽어 미리보기 때와 비교(§7.2 — 오래된 계획을 그대로 실행하지 않는다).
        let fresh: BackupSourceSnapshot
        do { fresh = try BackupSourceResolver(store: input.archiveStore).resolve(input.source.selection) } catch {
            return .failed("원본을 다시 읽지 못했습니다: \(describe(error))", nil)
        }
        if !BackupPreAnalysis.sameSources(prepared.snapshot, fresh) {
            return replan(input, snapshot: fresh, token: token, progress: progress,
                          reason: "미리보기 뒤 원본이 바뀌어 계획을 다시 만들었습니다 — 새 미리보기를 확인한 뒤 다시 시작하세요.")
        }
        // 2) 끝나지 않은 저널 → 복구(엔진은 남은 저널이 있으면 실행을 거부한다).
        let recovery = recoverRoot(root, backupRootID: input.destination.backupRootID, store: input.store, now: env.now)
        input.notify(recovery, input.destination.id, input.destination.lastKnownVolumeName)
        if !BackupJournal.pending(root: root).isEmpty {
            return .failed("이전 작업을 복구하지 못했습니다: \(recovery.problems.joined(separator: " · "))", nil)
        }
        // 3) 계획 다시(대상 쪽 변화 — 사본 사라짐·다른 세대).
        let volume = env.volumeInfo(root)
        let engine = BackupEngine(root: root, backupRootID: input.destination.backupRootID, maxFileSize: volume?.maxFileSize, now: env.now)
        let plan: BackupPlan
        do { plan = try engine.plan(snapshot: fresh) } catch { return .failed(describe(error), nil) }
        if !BackupPreAnalysis.samePlanShape(prepared.plan, plan) {
            return replan(input, snapshot: fresh, token: token, progress: progress,
                          reason: "미리보기 뒤 백업 위치의 상태가 바뀌어 계획을 다시 만들었습니다 — 새 미리보기를 확인한 뒤 다시 시작하세요.")
        }
        guard plan.blockingProblems.isEmpty else { return .failed(plan.blockingProblems.joined(separator: " · "), nil) }
        if let overlap = BackupOverlap.problem(sources: BackupPreAnalysis.overlapSources(fresh, extra: input.shelf), destinationRoot: root) {
            return .failed(overlap, nil)
        }
        // 4) 작업 기록(COPYING) — 앱이 도중에 끝나면 다음 시작 때 INTERRUPTED로 바뀐다.
        let sessionID = UUID().uuidString
        let profile = input.source.profile
        let snapshotProfile = profile ?? adHocProfile(input, sessionID: sessionID, now: env.now())
        var session = BackupSessionRecord(id: sessionID, kind: .backup, profileID: profile?.id, profileRevision: profile?.revision,
                                          profileSnapshot: snapshotProfile, destinationID: input.destination.id,
                                          backupRootID: input.destination.backupRootID, generationSequence: nil, state: .copying,
                                          startedAt: env.now(), completedAt: nil, itemsTotal: plan.items.count,
                                          bytesExpected: prepared.preview.estimatedBytesToWrite)
        session.summary["source"] = input.label
        try? store.save(session)
        // 5) 실행.
        var result: BackupRunResult
        var interruption: String?
        do {
            result = try engine.run(plan, sessionID: sessionID, profile: profile, progress: { progress(SmartBackupProgress($0)) },
                                    cancelled: { token.isCancelled })
        } catch {
            interruption = token.interruptionReason
            let gone = !FileManager.default.fileExists(atPath: root.path)
            session.state = (interruption != nil || gone) ? .interrupted : .failed
            session.completedAt = env.now()
            session.error = interruption ?? (gone ? "백업 매체 연결이 끊겨 작업을 중단했습니다 — 다시 연결하면 기록을 맞춥니다." : describe(error))
            try? store.save(session)
            return .failed(session.error ?? "백업에 실패했습니다.", session)
        }
        interruption = token.interruptionReason
        if interruption != nil && (result.state == .cancelled || result.state == .interrupted) { result.state = .interrupted }
        if result.state == .interrupted && interruption == nil { interruption = "백업 매체 연결이 끊겨 작업을 중단했습니다 — 다시 연결하면 기록을 맞춥니다." }
        session.state = result.state
        session.completedAt = env.now()
        session.generationSequence = result.generationSequence
        session.itemsCopied = result.copied
        session.itemsReused = result.reused
        session.itemsVerified = result.verified
        session.itemsFailed = result.failed.count
        session.bytesWritten = result.bytesWritten
        session.summary["displaced"] = "\(result.displaced)"
        session.summary["renamedForCollision"] = "\(result.renamedForCollision)"
        session.summary["fsyncFallbacks"] = "\(result.fsyncFallbacks)"
        session.summary["excluded"] = "\(fresh.excluded.count)"
        if !result.failed.isEmpty {
            session.summary["failures"] = result.failed.prefix(20).map { "\($0.logicalPath): \(SmartBackupFormat.excludedReason($0.reason))" }.joined(separator: "\n")
        }
        session.error = interruption
        try? store.save(session)
        return .finished(SmartBackupRunSummary(result: result, session: session, excluded: fresh.excluded, interruptionMessage: interruption))
    }

    private nonisolated static func replan(_ input: PrepareInput, snapshot: BackupSourceSnapshot, token: SmartBackupCancelToken,
                                           progress: @escaping @Sendable (SmartBackupProgress) -> Void, reason: String) -> SmartBackupRunOutcome {
        switch prepareWork(input, token: token, progress: progress, snapshot: snapshot, replannedReason: reason) {
        case .ready(let prep): return .replanned(prep)
        case .cancelled: return .failed("다시 분석하는 중 취소했습니다.", nil)
        case .failed(let message): return .failed(message, nil)
        }
    }

    /// 프로필 없이 고른 원본도 작업 기록에 "무엇을 백업했는지" 남긴다(DB에 프로필로 저장하지는 않는다).
    nonisolated static func adHocProfile(_ input: PrepareInput, sessionID: String, now: Date) -> BackupProfile {
        BackupProfile(id: "adhoc-\(sessionID)", name: input.label, selection: input.source.selection, destinationID: input.destination.id,
                      destinationSubdirectory: "", incremental: true, verification: .rereadHash, collision: .renameNew, enabled: false,
                      revision: 0, createdAt: now, updatedAt: now)
    }

    // MARK: 프로필

    /// 지금 원본 + 대상으로 프로필을 저장한다(같은 이름이 있으면 그 프로필을 고친다 — revision +1).
    func saveProfile(name rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { lastError = "프로필 이름을 입력하세요."; return }
        guard let store, let source, !source.selection.isEmpty else { lastError = "저장할 원본이 없습니다."; return }
        guard let destinationID = selectedDestinationID else { lastError = "백업 위치를 먼저 고르세요."; return }
        let now = env.now()
        var profile: BackupProfile
        if var existing = profiles.first(where: { $0.name == name }) {
            existing.selection = source.selection
            existing.destinationID = destinationID
            existing.revision += 1
            existing.updatedAt = now
            profile = existing
        } else {
            profile = BackupProfile(id: UUID().uuidString, name: name, selection: source.selection, destinationID: destinationID,
                                    destinationSubdirectory: "", incremental: true, verification: .rereadHash, collision: .renameNew,
                                    enabled: true, revision: 1, createdAt: now, updatedAt: now)
        }
        do { try store.save(profile) } catch { lastError = "프로필을 저장하지 못했습니다: \(Self.describe(error))"; return }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile } else { profiles.insert(profile, at: 0) }
        notice = "프로필 '\(name)'을(를) 저장했습니다."
    }

    func useProfile(_ profile: BackupProfile) {
        source = .profile(profile)
        if destinations.contains(where: { $0.id == profile.destinationID }) { selectDestination(profile.destinationID) }
    }

    func deleteProfile(_ profile: BackupProfile) {
        guard let store else { return }
        do { try store.deleteProfile(id: profile.id) } catch { lastError = Self.describe(error); return }
        profiles.removeAll { $0.id == profile.id }
        if source?.profile?.id == profile.id { source = nil }
    }
}
