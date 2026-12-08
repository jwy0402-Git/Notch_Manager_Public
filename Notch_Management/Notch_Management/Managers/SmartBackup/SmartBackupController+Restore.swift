import AppKit

// MARK: - 복원(지시서 §13) — 매체의 매니페스트만으로(이 Mac의 DB가 없어도)
//
// 백업 루트 고르기(연결된 대상 또는 BackupMetadata가 있는 아무 폴더) → 세대 목록(완전/불완전) → 트리 → 선택(파일·폴더·모음·세대 전체)
// → 복원 위치 + 겹침 정책(기본: 새 별도 폴더) → 미리보기(§13.3) → 승인 → 실행(SHA-256 두 번 확인) → 결과.
// 선반 모음 구조 복원은 File Tray 저장 폴더 안으로 복원할 때만(밖이면 다음 동기화 때 수신함 밖 기록이 된다).

extension SmartBackupController {
    /// 기본 복원 세대 = 가장 최근의 완전한 세대(취소·중단으로 생긴 일부 세대는 그 실행이 처리한 파일만 담는다). 완전한 세대가 없으면 가장 최근 세대.
    nonisolated static func defaultRestoreGeneration(_ catalog: BackupRestoreCatalog) -> Int? {
        (catalog.generations.first { $0.fileAvailable && $0.complete } ?? catalog.generations.first { $0.fileAvailable })?.sequence
    }

    /// 복원 원본으로 쓸 수 있는 루트인지(매니페스트가 있어야 한다). 문제가 없으면 nil.
    nonisolated static func restoreRootProblem(_ url: URL) -> String? {
        let manifest = BackupManifestStore.manifestURL(url)
        let fm = FileManager.default
        let candidates = [manifest.path, manifest.path + ".bak", manifest.path + ".new"]
        return candidates.contains(where: fm.fileExists(atPath:)) ? nil : "이 폴더에는 Smart Backup 매니페스트(BackupMetadata)가 없습니다."
    }

    /// 루트를 열어 세대 목록을 읽는다(가장 최근 세대를 고르고 트리를 읽음).
    func openRestoreRoot(_ root: URL) {
        let resolved = URL(fileURLWithPath: BackupRealPath.resolve(root), isDirectory: true)
        if let problem = Self.restoreRootProblem(resolved) { lastError = problem; return }
        restorePlan = nil
        restoreResult = nil
        reconstruction = nil
        restoreTree = nil
        statusQueue.async {
            let result: Result<(BackupRestoreCatalog, BackupRestoreTreeNode?), SmartBackupFailure>
            do {
                let catalog = try BackupRestoreCatalog.load(root: resolved)
                let latest = Self.defaultRestoreGeneration(catalog)
                result = .success((catalog, try latest.map { try catalog.tree(sequence: $0) }))
            } catch {
                result = .failure(SmartBackupFailure(Self.describe(error)))
            }
            Self.onMain {
                switch result {
                case .success(let (catalog, tree)):
                    self.restoreCatalog = catalog
                    self.restoreTree = tree
                    self.restoreGeneration = tree == nil ? nil : Self.defaultRestoreGeneration(catalog)
                case .failure(let failure):
                    self.restoreCatalog = nil
                    self.lastError = failure.message
                }
            }
        }
    }

    func selectRestoreGeneration(_ sequence: Int) {
        guard let catalog = restoreCatalog else { return }
        restoreGeneration = sequence
        restoreTree = nil
        restorePlan = nil
        statusQueue.async {
            let result = Result { try catalog.tree(sequence: sequence) }
            Self.onMain {
                guard self.restoreGeneration == sequence else { return }
                switch result {
                case .success(let tree): self.restoreTree = tree
                case .failure(let error): self.lastError = Self.describe(error)
                }
            }
        }
    }

    /// File Tray 저장 폴더 안으로 복원하는가(모음 구조 복원 가능 조건).
    func restoreTargetsTray(_ destination: URL) -> Bool {
        guard let tray = tray?.saveFolderURL else { return false }
        return BackupRealPath.isSameOrInside(BackupRealPath.resolve(destination), BackupRealPath.resolve(tray))
    }

    var traySaveFolder: URL? { tray?.saveFolderURL }

    /// 미리보기(매체만 읽는다 — 별도 폴더도 실행 때 만든다).
    func planRestore(selection: BackupRestoreSelection, destination: URL, collision: BackupRestoreCollisionPolicy) {
        guard let catalog = restoreCatalog, let sequence = restoreGeneration else { lastError = "복원할 백업과 세대를 고르세요."; return }
        guard let started = beginJob(.restore, state: .analyzing, root: catalog.root, cancellable: false, message: "복원 미리보기 만드는 중") else { return }
        restorePlan = nil
        restoreResult = nil
        reconstruction = nil
        let now = env.now
        queue.async {
            let result = Result { try BackupRestorePlanner.plan(root: catalog.root, generation: sequence, selection: selection, destination: destination,
                                                               collision: collision, now: now()) }
            Self.onMain {
                switch result {
                case .success(let plan):
                    self.restorePlan = plan
                    self.finishJob(started.id, state: .ready, message: plan.blockingProblems.first ?? "복원 미리보기 — 파일 \(plan.fileCount)개")
                case .failure(let error):
                    self.finishJob(started.id, state: .failed, message: Self.describe(error))
                    self.lastError = Self.describe(error)
                }
            }
        }
    }

    func discardRestorePlan() { restorePlan = nil }

    /// 승인한 미리보기만 실행. reconstruct면 끝난 뒤 선반에 모음 구조를 다시 만든다(File Tray 저장 폴더 안일 때만).
    func runRestore(approved: Bool, reconstruct: Bool) {
        guard approved else { lastError = "복원 내용을 확인하고 승인해야 실행합니다."; return }
        guard let plan = restorePlan else { lastError = "먼저 복원 미리보기를 만드세요."; return }
        guard plan.blockingProblems.isEmpty else { lastError = plan.blockingProblems.first; return }
        let rebuild = reconstruct && restoreTargetsTray(plan.restoreRoot) && archiveStore != nil
        if reconstruct && !rebuild { lastError = "선반 모음 구조 복원은 File Tray 저장 폴더 안으로 복원할 때만 할 수 있습니다." ; return }
        guard let started = beginJob(.restore, state: .copying, root: plan.sourceRoot, message: "복원 중") else { return }
        let store = self.store
        let env = self.env
        let report = progressReporter(started.id)
        let token = started.token
        let destinationID = destinations.first { $0.destination.backupRootID == plan.backupRootID }?.id
        let notify = recoveryNotifier()
        queue.async {
            var session = BackupSessionRecord(id: UUID().uuidString, kind: .restore, profileID: nil, profileRevision: nil, profileSnapshot: nil,
                                              destinationID: destinationID, backupRootID: plan.backupRootID, generationSequence: plan.generationSequence,
                                              state: .copying, startedAt: env.now(), completedAt: nil, itemsTotal: plan.items.count,
                                              bytesExpected: plan.totalBytes)
            session.summary["restoreRoot"] = plan.restoreRoot.path
            try? store?.save(session)
            // 끝나지 않은 백업 저널이 있으면 먼저 맞춘다(마지막 세대의 빠진 파일) — 읽기 전용 매체면 실패해도 복원은 그대로.
            let recovery = Self.recoverRoot(plan.sourceRoot, backupRootID: plan.backupRootID, store: store, now: env.now)
            notify(recovery, destinationID, plan.sourceRoot.lastPathComponent)
            if !recovery.problems.isEmpty { session.summary["recovery"] = recovery.problems.joined(separator: "\n") }
            let result: Result<BackupRestoreResult, SmartBackupFailure>
            do {
                result = .success(try BackupRestorer(trash: env.trash).run(plan, progress: { report(SmartBackupProgress($0)) },
                                                                           cancelled: { token.isCancelled }))
            } catch {
                result = .failure(SmartBackupFailure(token.interruptionReason ?? Self.describe(error)))
            }
            switch result {
            case .success(let r):
                session.state = token.interruptionReason != nil ? .interrupted : (r.sourceOffline ? .interrupted : r.state)
                session.itemsCopied = r.restored.count
                session.itemsVerified = r.restored.count
                session.itemsFailed = r.failed.count
                session.bytesWritten = r.bytes
                session.summary["restoreRoot"] = r.restoreRoot.path
                session.summary["skipped"] = "\(r.skipped.count)"
                session.summary["notAttempted"] = "\(r.notAttempted)"
                if r.state != .completed {
                    // 끊긴 복원이 남긴 숨김 임시 파일(.nmbk-*.part)만 정리(백업 루트 안은 건드리지 않음).
                    let removed = BackupRestorer.removeTempFiles(under: r.restoreRoot, sourceRoot: plan.sourceRoot)
                    if removed > 0 { session.summary["tempRemoved"] = "\(removed)" }
                }
            case .failure(let failure):
                session.state = token.interruptionReason != nil || !FileManager.default.fileExists(atPath: plan.sourceRoot.path) ? .interrupted : .failed
                session.error = failure.message
                BackupRestorer.removeTempFiles(under: plan.restoreRoot, sourceRoot: plan.sourceRoot)
            }
            session.completedAt = env.now()
            if session.error == nil { session.error = token.interruptionReason }
            try? store?.save(session)
            let final = session
            Self.onMain { self.applyRestore(result, session: final, plan: plan, rebuild: rebuild, jobID: started.id) }
        }
    }

    private func applyRestore(_ result: Result<BackupRestoreResult, SmartBackupFailure>, session: BackupSessionRecord, plan: BackupRestorePlan,
                              rebuild: Bool, jobID: String) {
        switch result {
        case .success(let r):
            restoreResult = r
            restorePlan = nil
            var message = "복원 \(SmartBackupFormat.state(session.state)) — 복원 \(r.restored.count)개 · 실패 \(r.failed.count)개 · 건너뜀 \(r.skipped.count)개"
            if r.notAttempted > 0 { message += " · 시도 안 함 \(r.notAttempted)개" }
            finishJob(jobID, state: session.state, message: session.error ?? message)
            if session.state == .interrupted { lastError = session.error ?? "복원 중 백업 매체 연결이 끊겼습니다." }
            if rebuild && !r.restored.isEmpty { reconstructCollections(files: r.restored, collections: plan.collections) }
        case .failure(let failure):
            finishJob(jobID, state: session.state, message: failure.message)
            lastError = failure.message
        }
        reloadRecords()
    }

    /// 선반 DB에 모음 구조를 다시 만든다 — 선반의 작업 큐(수신함 동기화와 직렬)에서.
    private func reconstructCollections(files: [BackupRestoredFile], collections: [BackupCollectionNode]) {
        guard let archiveStore, let archive else { return }
        let reconstructor = BackupCollectionReconstructor(store: archiveStore)
        archive.work.async {
            let result = Result { try reconstructor.reconstruct(files: files, collections: collections) }
            Self.onMain {
                switch result {
                case .success(let report):
                    self.reconstruction = report
                    self.notice = "선반에 모음 \(report.collections.count)개를 복원했습니다(파일 기록 새로 \(report.recordsCreated)개 · 기존 \(report.recordsReused)개 · 소속 \(report.membershipsAdded)개)."
                case .failure(let error):
                    self.lastError = "모음 구조 복원 실패: \(Self.describe(error))"
                }
                self.tray?.scan()
                self.archive?.scheduleRefresh()
            }
        }
    }

    /// 복원 위치 고르기(아무 폴더 — 백업 루트 안이면 계획이 거부한다).
    func chooseRestoreDestination() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "여기에 복원"
        panel.message = "복원할 위치를 고르세요. 기본으로 이 안에 새 별도 폴더를 만들어 복원합니다."
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
