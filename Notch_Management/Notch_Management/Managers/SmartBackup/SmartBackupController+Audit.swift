import AppKit
import Quartz

// MARK: - 분석(기존 저장소 검사, §9) · 관리(안전한 정리, §11) · 백업 검증(§12.4)
//
// 검사는 읽기 전용(BackupAuditor) — 범위는 외장 매체에서 사용자가 고른 폴더뿐(내장 디스크·홈 폴더 거부).
// "중복 발견"(그룹)과 "안전하게 정리 가능"(SAFE_CANDIDATE)은 다른 상태다. 정리는 미리보기(BackupCleanupPlanner) → 명시적 승인 →
// 실행(BackupCleanupExecutor: 휴지통만, 실행 직전 캐시 없이 다시 해시) 순서. 휴지통으로 옮긴 용량은 비우기 전까지 확보 공간이 아니다.

extension SmartBackupController {
    // MARK: 검사 폴더

    /// 검사할 수 있는 폴더인지(외장 매체 위·있는 폴더). 문제가 없으면 nil.
    func scanFolderProblem(_ url: URL) -> String? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return "폴더가 없습니다: \(url.path)" }
        let eligibility = env.rootEligibility(url)
        if !eligibility.eligible { return "검사는 외장 저장매체의 폴더만 할 수 있습니다 — \(eligibility.reason ?? "대상 아님")" }
        return nil
    }

    // MARK: 검사

    func startAudit(root: URL) {
        guard let store else { lastError = "백업 기록 저장소가 열리지 않았습니다."; return }
        if let problem = scanFolderProblem(root) { lastError = problem; return }
        let resolved = URL(fileURLWithPath: BackupRealPath.resolve(root), isDirectory: true)
        guard let started = beginJob(.audit, state: .scanning, root: resolved, message: "검사 중 — 읽기만 합니다") else { return }
        audit = nil
        auditStale = false
        cleanupPreview = nil
        cleanupOutcome = nil
        verification = nil
        let destinationID = destinations.first { s in s.root.map { BackupRealPath.resolve($0) == resolved.path } ?? false }?.id
        let report = progressReporter(started.id)
        let token = started.token
        let cache = hashCache
        let now = env.now
        let notify = recoveryNotifier()
        queue.async {
            let sessionID = UUID().uuidString
            var session = BackupSessionRecord(id: sessionID, kind: .audit, profileID: nil, profileRevision: nil, profileSnapshot: nil,
                                              destinationID: destinationID, backupRootID: nil, generationSequence: nil, state: .scanning,
                                              startedAt: now(), completedAt: nil)
            session.summary["root"] = resolved.path
            try? store.save(session)
            // 끝나지 않은 백업 저널(관리형)·정리 기록을 먼저 맞춘다(반쯤 끝난 세대·정리를 보고 판단하지 않게).
            notify(Self.recoverRoot(resolved, backupRootID: nil, store: store, now: now), destinationID, resolved.lastPathComponent)
            let auditor = BackupAuditor(store: store, hasher: BackupHasher(cache: cache), maxConcurrentReads: 1)
            let result = auditor.audit(root: resolved, destinationID: destinationID, scanID: sessionID,
                                       progress: { report(SmartBackupProgress($0)) }, cancelled: { token.isCancelled })
            let interrupted = token.interruptionReason
            session.state = interrupted != nil ? .interrupted : (result.report.cancelled ? .cancelled : .completed)
            session.completedAt = now()
            session.backupRootID = result.summary.backupRootID
            session.itemsTotal = result.summary.fileCount
            session.bytesExpected = result.summary.totalLogicalBytes
            session.summary["managed"] = result.summary.managed ? "1" : "0"
            session.summary["duplicateGroups"] = "\(result.summary.duplicateGroupCount)"
            session.summary["safeCandidates"] = "\(result.summary.safelyActionableCount)"
            session.error = interrupted ?? result.persistenceError
            try? store.save(session)
            let finalState = session.state
            Self.onMain {
                self.audit = result
                let message = interrupted ?? "검사 \(SmartBackupFormat.state(finalState)) — 파일 \(result.summary.fileCount)개 · 중복 그룹 \(result.summary.duplicateGroupCount)개"
                self.finishJob(started.id, state: finalState, message: message)
                if let interrupted { self.lastError = interrupted }
                self.reloadRecords()
            }
        }
    }

    // MARK: 정리 후보 목록

    /// 검사 결과의 그룹 구성원 → 상태별 목록. "중복 발견"과 "안전 후보"를 섞지 않는다.
    var cleanupCandidates: [SmartBackupCleanupCandidate] { candidates { $0 == .safeCandidate } }
    var protectedDuplicates: [SmartBackupCleanupCandidate] {
        candidates { $0 == .preserveCollectionStructure || $0 == .preserveBackupGeneration }
    }
    var reviewItems: [SmartBackupCleanupCandidate] { candidates { $0 == .requiresReview || $0 == .unverified } }

    private func candidates(_ include: (CleanupSafety) -> Bool) -> [SmartBackupCleanupCandidate] {
        guard let report = audit?.report else { return [] }
        var out: [SmartBackupCleanupCandidate] = []
        for group in report.groups where group.members.count >= 2 {
            for member in group.members where include(member.safety) {
                out.append(SmartBackupCleanupCandidate(item: member.item, groupID: group.id, sha256: group.sha256, safety: member.safety,
                                                       reason: member.reason, keepRecommended: member.keepRecommended))
            }
        }
        return out
    }

    /// 의존 관계(지시서 §11.1 View Dependencies) — 지금 상태도 lstat로 본다(읽기만).
    func dependencies(of item: DuplicateScanItem) -> BackupDependencyInfo? {
        audit?.dependencies(of: item, activeBackupJob: job?.kind == .backup)
    }

    // MARK: 정리 미리보기 · 실행

    func previewCleanup(paths: [String]) {
        guard let audit else { lastError = "먼저 검사하세요."; return }
        guard !paths.isEmpty else { lastError = "정리할 항목을 고르세요."; return }
        let root = URL(fileURLWithPath: audit.report.rootPath, isDirectory: true)
        guard let started = beginJob(.cleanup, state: .analyzing, root: root, cancellable: false, message: "정리 미리보기 만드는 중") else { return }
        cleanupPreview = nil
        cleanupOutcome = nil
        let report = audit.report
        let graph = audit.graph
        let now = env.now
        queue.async {
            let preview = BackupCleanupPlanner.preview(selectedPaths: paths, report: report, root: root, activeBackupJob: false, graph: graph, now: now())
            Self.onMain {
                self.cleanupPreview = preview
                self.finishJob(started.id, state: .ready, message: preview.blockingProblem ?? "정리 미리보기 — 실행 \(preview.executableCount)개 / 선택 \(preview.selectedCount)개")
            }
        }
    }

    func discardCleanupPreview() { cleanupPreview = nil }

    /// 승인한 미리보기만 실행한다(휴지통으로만 — 지원하지 않으면 원본 유지).
    func executeCleanup(approved: Bool) {
        guard approved else { lastError = "정리 내용을 확인하고 승인해야 실행합니다."; return }
        guard let store, let audit, let preview = cleanupPreview else { lastError = "먼저 정리 미리보기를 만드세요."; return }
        if let blocking = preview.blockingProblem { lastError = blocking; return }
        let root = URL(fileURLWithPath: audit.report.rootPath, isDirectory: true)
        guard let started = beginJob(.cleanup, state: .copying, root: root, message: "휴지통으로 옮기는 중") else { return }
        let report = audit.report
        let destinationID = destinations.first { s in s.root.map { BackupRealPath.resolve($0) == root.path } ?? false }?.id
        let executor = BackupCleanupExecutor(store: store, trash: env.trash, destinationID: destinationID, activeBackupJob: { false }, now: env.now)
        let token = started.token
        let now = env.now
        let notify = recoveryNotifier()
        queue.async {
            var session = BackupSessionRecord(id: UUID().uuidString, kind: .cleanup, profileID: nil, profileRevision: nil, profileSnapshot: nil,
                                              destinationID: destinationID, backupRootID: preview.backupRootID, generationSequence: nil,
                                              state: .copying, startedAt: now(), completedAt: nil, itemsTotal: preview.executableCount,
                                              bytesExpected: preview.executableLogicalBytes)
            session.summary["root"] = root.path
            try? store.save(session)
            notify(Self.recoverRoot(root, backupRootID: preview.backupRootID, store: store, now: now), destinationID, root.lastPathComponent)
            let outcome: Result<BackupCleanupOutcome, SmartBackupFailure>
            do {
                outcome = .success(try executor.execute(preview, report: report, root: root, approved: true, approvedAt: now(),
                                                        operationID: session.id, cancelled: { token.isCancelled }))
            } catch {
                outcome = .failure(SmartBackupFailure(Self.describe(error)))
            }
            switch outcome {
            case .success(let o):
                session.state = token.interruptionReason != nil ? .interrupted : o.state
                session.itemsCopied = o.entries.filter { $0.state == .trashed }.count
                session.itemsFailed = o.entries.filter { $0.state == .failed || $0.state == .trashUnsupported }.count
                session.bytesWritten = o.space.logicalBytesTrashed
                session.summary["manifestUpdated"] = o.manifestUpdated ? "1" : "0"
                session.summary["keepersVerified"] = o.keepersVerified ? "1" : "0"
                if !o.problems.isEmpty { session.summary["problems"] = o.problems.joined(separator: "\n") }
            case .failure(let failure):
                session.state = token.interruptionReason != nil ? .interrupted : .failed
                session.error = token.interruptionReason ?? failure.message
            }
            session.completedAt = now()
            try? store.save(session)
            let final = session
            Self.onMain {
                switch outcome {
                case .success(let o):
                    self.cleanupOutcome = o
                    self.cleanupPreview = nil
                    self.auditStale = true
                    let trashed = o.entries.filter { $0.state == .trashed }.count
                    self.finishJob(started.id, state: final.state, message: "정리 \(SmartBackupFormat.state(final.state)) — 휴지통 \(trashed)개, 건너뜀 \(o.entries.count - trashed)개")
                case .failure(let failure):
                    self.finishJob(started.id, state: final.state, message: final.error ?? failure.message)
                    self.lastError = final.error ?? failure.message
                }
                self.reloadRecords()
            }
        }
    }

    // MARK: 백업 검증(전체 해시)

    /// 관리형 백업 루트의 모든 객체를 다시 읽어 SHA-256 비교 — 결과에 따라 매니페스트의 객체 상태를 고친다.
    func verifyBackup(root: URL) {
        let resolved = URL(fileURLWithPath: BackupRealPath.resolve(root), isDirectory: true)
        guard let started = beginJob(.verify, state: .verifying, root: resolved, message: "모든 백업 파일을 다시 읽어 확인합니다") else { return }
        verification = nil
        let token = started.token
        let destination = destinations.first { s in s.root.map { BackupRealPath.resolve($0) == resolved.path } ?? false }?.destination
        let now = env.now
        let store = self.store
        let notify = recoveryNotifier()
        queue.async {
            let result: Result<BackupVerificationReport, SmartBackupFailure>
            do {
                notify(Self.recoverRoot(resolved, backupRootID: destination?.backupRootID, store: store, now: now), destination?.id,
                       destination?.lastKnownVolumeName ?? resolved.lastPathComponent)
                result = .success(try BackupVerifier.verify(root: resolved, fullHash: true, write: true, cancelled: { token.isCancelled }))
            } catch {
                result = .failure(SmartBackupFailure(token.interruptionReason ?? Self.describe(error)))
            }
            Self.onMain {
                switch result {
                case .success(let report):
                    self.verification = report
                    let bad = report.missing.count + report.corrupted.count
                    self.finishJob(started.id, state: bad == 0 ? .completed : .partial,
                                   message: "검증 — 확인 \(report.checked)개 · 정상 \(report.ok)개 · 없음 \(report.missing.count)개 · 손상 \(report.corrupted.count)개")
                case .failure(let failure):
                    self.finishJob(started.id, state: token.interruptionReason != nil ? .interrupted : (token.isCancelled ? .cancelled : .failed),
                                   message: failure.message)
                    if !token.isCancelled || token.interruptionReason != nil { self.lastError = failure.message }
                }
            }
        }
    }

    // MARK: Finder · Quick Look · 경로 복사

    func revealInFinder(_ paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { lastError = "파일이 없습니다(옮겨졌거나 매체가 분리됨)."; return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func quickLook(_ path: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { lastError = "파일이 없습니다(옮겨졌거나 매체가 분리됨)."; return }
        SmartBackupQuickLook.shared.show(url)
    }

    func copyPaths(_ paths: [String]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }
}

/// Quick Look 패널(키 창이 없어도 열리게 데이터 소스를 직접 맡는다).
@MainActor
final class SmartBackupQuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = SmartBackupQuickLook()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else {
            // 패널을 못 얻으면 qlmanage로 연다(읽기만).
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            task.arguments = ["-p", url.path]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try? task.run()
            return
        }
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)   // 키 창(SmartBackupWindow)이 데이터 소스를 맡는다
        }
        if panel.dataSource == nil { panel.dataSource = self }
        panel.reloadData()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { url.map { $0 as NSURL } }
    }
}
