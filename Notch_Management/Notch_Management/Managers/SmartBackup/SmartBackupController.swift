import AppKit
import Combine

// MARK: - SmartBackupController (v0.1.3 B7)
//
// Smart Backup(Core)과 화면 사이의 MainActor 어댑터. 원칙(설계 문서 §1):
// - 백업·검사·정리·복원·복구는 전용 직렬 큐 `queue` 하나에서만 한다(선반의 전역 `isWorking` 잠금을 쓰지 않음, 한 번에 작업 하나).
// - 볼륨 목록·대상 연결 확인은 별도 `statusQueue` — 30분짜리 백업 중에도 연결 상태가 갱신된다.
// - DB는 선반과 같은 연결(ArchiveDatabase)을 쓴다. 기준 기록은 외장 매체의 매니페스트.
// - 진행 알림은 작업 스레드에서 오므로 약 0.1초마다 한 번만 메인으로 넘긴다.
// - 매체가 분리되면(willUnmount/didUnmount) 그 매체의 작업을 바로 멈추고 INTERRUPTED로 남긴다(같은 이름의 다른 매체로 재개하지 않음).

/// 루트 하나를 연결·사용하기 전에 한 복구의 결과.
nonisolated struct SmartBackupRootRecovery: Sendable {
    var backup: BackupRecoveryReport?
    var cleanup: [BackupCleanupJournal] = []
    var problems: [String] = []
    var isEmpty: Bool { backup == nil && cleanup.isEmpty && problems.isEmpty }

    func note(name: String) -> String {
        var parts: [String] = []
        if let r = backup {
            parts.append("끝나지 않은 백업 \(r.recoveredSessions.count)건 복구(확정 파일 \(r.committedRecovered)개 반영 · 미확정 \(r.intentsDiscarded)개 폐기 · 임시 파일 \(r.tempFilesRemoved)개 정리)")
        }
        if !cleanup.isEmpty { parts.append("끝나지 않은 정리 기록 \(cleanup.count)건 마침") }
        parts += problems
        return "\(name): " + parts.joined(separator: " · ")
    }
}

/// 끝난 작업 한 줄(진행 막대 자리에 잠깐 남는 결과).
struct SmartBackupJobOutcome: Equatable {
    var kind: SmartBackupJobKind
    var state: BackupJobState
    var message: String?
    var finishedAt: Date
}

@MainActor
final class SmartBackupController: ObservableObject {
    // 매체·대상
    @Published private(set) var volumes: [SmartBackupVolume] = []
    @Published private(set) var destinations: [SmartBackupDestinationStatus] = []
    @Published var selectedDestinationID: String?
    // 기록
    @Published var profiles: [BackupProfile] = []
    @Published private(set) var sessions: [BackupSessionRecord] = []
    @Published private(set) var scans: [BackupScanRecord] = []
    /// 시작·연결 때 복구한 내용(대상 id → 보고) — 화면에 알린다.
    @Published private(set) var recoveryReports: [String: BackupRecoveryReport] = [:]
    // 작업
    @Published private(set) var job: SmartBackupJob?
    @Published private(set) var lastOutcome: SmartBackupJobOutcome?
    // 백업
    @Published var source: SmartBackupSource? {
        didSet { if source != oldValue { preparation = nil } }
    }
    @Published var preparation: BackupPreparation?
    @Published var lastRun: SmartBackupRunSummary?
    // 분석·관리
    /// 검사할 폴더(분석 탭·기록 탭의 "다시 선택"이 같이 쓴다).
    @Published var scanFolder: URL?
    @Published var audit: BackupAuditResult?
    /// 정리 실행 뒤처럼 검사 결과가 매체와 달라졌을 수 있다(다시 검사 권장).
    @Published var auditStale = false
    @Published var cleanupPreview: BackupCleanupPreview?
    @Published var cleanupOutcome: BackupCleanupOutcome?
    @Published var verification: BackupVerificationReport?
    // 복원
    @Published var restoreCatalog: BackupRestoreCatalog?
    @Published var restoreGeneration: Int?
    @Published var restoreTree: BackupRestoreTreeNode?
    @Published var restorePlan: BackupRestorePlan?
    @Published var restoreResult: BackupRestoreResult?
    @Published var reconstruction: BackupCollectionReconstructionReport?
    // 알림
    @Published var lastError: String?
    @Published var notice: String?
    /// 창이 열려 있을 때 바꿀 탭(선반의 "선택 항목 백업" 등).
    @Published var requestedTab: SmartBackupTab?

    let store: BackupStore?
    let archiveStore: ArchiveStore?
    let hashCache: BackupHashCache?
    let env: SmartBackupEnvironment
    let defaults: UserDefaults
    /// 백업·검사·정리·복원·복구 전용(직렬).
    let queue = DispatchQueue(label: "app.notch.smartbackup.jobs", qos: .utility)
    /// 볼륨·연결 상태·기록 읽기(가벼운 읽기).
    let statusQueue = DispatchQueue(label: "app.notch.smartbackup.status", qos: .utility)
    private(set) var cancelToken: SmartBackupCancelToken?
    weak var archive: SmartArchiveController?
    private(set) weak var tray: FileTrayStore?
    /// 독립 창 열기(창 소유자가 연결) — nil이면 열지 않는다(시험).
    var presentWindow: ((SmartBackupTab) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private(set) var attached = false
    private var statusGeneration = 0

    static let selectedDestinationKey = "smartBackup.selectedDestination"

    init(archiveStore: ArchiveStore?, env: SmartBackupEnvironment, defaults: UserDefaults = .standard) {
        self.archiveStore = archiveStore
        self.env = env
        self.defaults = defaults
        var opened: BackupStore?
        if let db = archiveStore?.db {
            do { opened = try BackupStore(database: db) } catch {
                NSLog("[SmartBackup] store open failed: %@", String(describing: error))
            }
        }
        store = opened
        hashCache = opened.map { DatabaseBackupHashCache(db: $0.db) }
        selectedDestinationID = defaults.string(forKey: Self.selectedDestinationKey)
        if archiveStore != nil && opened == nil { lastError = "백업 기록 저장소를 열지 못했습니다 — Smart Backup을 쓸 수 없습니다." }
    }

    /// 선반 컨트롤러와 같은 DB를 쓴다.
    convenience init(archive: SmartArchiveController) {
        self.init(archiveStore: archive.store, env: .live)
        self.archive = archive
    }

    /// 백업 기능을 쓸 수 있는지(선반 기록 저장소가 열려 있어야 한다).
    var isAvailable: Bool { store != nil && archiveStore != nil }

    // MARK: 연결

    /// 시작할 때 한 번: 진행 중으로 남은 작업을 INTERRUPTED로 → 기록 읽기 → 볼륨·대상 확인 → 연결된 대상의 끝나지 않은 저널 복구.
    func attach(tray: FileTrayStore?) {
        guard !attached else { return }
        attached = true
        self.tray = tray
        installObservers()
        guard let store else { return }
        let now = env.now
        queue.async {
            let stale = (try? store.markStaleSessionsInterrupted(now: now())) ?? 0
            if stale > 0 { NSLog("[SmartBackup] marked %d stale sessions interrupted", stale) }
            Self.onMain {
                if stale > 0 { self.notice = "앱이 끝나 멈춘 작업 \(stale)건을 '중단됨'으로 표시했습니다." }
                self.reloadRecords()
                self.refreshStatus(recover: true)
            }
        }
    }

    /// 알림 구독 해제(시험·종료).
    func detach() {
        observers.forEach { env.workspaceCenter.removeObserver($0) }
        observers.removeAll()
    }

    private func installObservers() {
        let names = [NSWorkspace.didMountNotification, NSWorkspace.willUnmountNotification, NSWorkspace.didUnmountNotification]
        for name in names {
            observers.append(env.workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.volumeNotification(note) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.volumeNotification(note) } }
                }
            })
        }
    }

    func volumeNotification(_ note: Notification) {
        let mounted = note.name == NSWorkspace.didMountNotification
        if !mounted { interruptJob(onVolume: Self.volumePath(note)) }
        refreshStatus(recover: mounted)
    }

    nonisolated static func volumePath(_ note: Notification) -> String? {
        if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { return url.path }
        return note.userInfo?["NSDevicePath"] as? String
    }

    /// 분리되는 볼륨 위에서 도는 작업을 즉시 멈춘다(메인에서 바로 취소 상자를 켠다 — 큐에 넣지 않는다).
    func interruptJob(onVolume volume: String?) {
        guard let volume, let current = job, !current.state.isTerminal, let root = current.rootPath else { return }
        let resolved = BackupRealPath.resolve(URL(fileURLWithPath: volume))
        guard BackupRealPath.isSameOrInside(root, volume) || BackupRealPath.isSameOrInside(root, resolved) else { return }
        let name = URL(fileURLWithPath: volume).lastPathComponent
        let reason = "저장매체(\(name))가 분리되어 \(current.kind.label) 작업을 중단했습니다 — 원본은 그대로이며, 같은 매체를 다시 연결하면 기록을 맞춥니다."
        cancelToken?.interrupt(reason)
        job?.message = reason
        NSLog("[SmartBackup] volume %@ unmounting — job %@ interrupted", volume, current.kind.rawValue)
    }

    // MARK: 상태 갱신

    /// 볼륨·대상 연결 상태를 다시 읽는다(statusQueue). recover면 연결된 대상의 끝나지 않은 작업을 복구한다.
    func refreshStatus(recover: Bool = false) {
        let env = self.env
        let store = self.store
        statusGeneration += 1
        let generation = statusGeneration
        statusQueue.async {
            let infos = env.volumes()
            let volumes = infos.map { info -> SmartBackupVolume in
                let e = env.eligibility(info)
                return SmartBackupVolume(info: info, eligible: e.eligible, reason: e.reason)
            }
            let saved = (try? store?.destinations()) ?? []
            let statuses = saved.map { SmartBackupDestinationStatus(destination: $0, check: env.check($0, infos)) }
            Self.onMain {
                guard generation == self.statusGeneration else { return }
                self.volumes = volumes.sorted { ($0.eligible ? 0 : 1, $0.info.name) < ($1.eligible ? 0 : 1, $1.info.name) }
                self.destinations = statuses
                if self.selectedDestinationID == nil || !statuses.contains(where: { $0.id == self.selectedDestinationID }) {
                    self.selectedDestinationID = statuses.first(where: \.isOnline)?.id ?? statuses.first?.id
                }
                if recover { self.recoverPending() }
            }
        }
    }

    /// DB 기록(작업·검사·프로필)을 다시 읽는다.
    func reloadRecords() {
        guard let store else { return }
        statusQueue.async {
            let sessions = (try? store.sessions(limit: 200)) ?? []
            let scans = (try? store.scans(limit: 50)) ?? []
            let profiles = (try? store.profiles()) ?? []
            Self.onMain {
                self.sessions = sessions
                self.scans = scans
                self.profiles = profiles
            }
        }
    }

    var selectedDestination: SmartBackupDestinationStatus? { destinations.first { $0.id == selectedDestinationID } }

    func selectDestination(_ id: String?) {
        selectedDestinationID = id
        defaults.set(id, forKey: Self.selectedDestinationKey)
        preparation = nil
    }

    /// 연결된 대상마다: 끝나지 않은 백업 저널 → BackupRecovery, 끝나지 않은 정리 기록 → BackupCleanupRecovery.
    /// 작업 중이면 건너뛴다(백업·검사·정리·복원·검증도 시작 전에 같은 복구를 거친다).
    func recoverPending() {
        guard job == nil else { return }
        let targets = destinations.compactMap { s in s.root.map { (s.destination, $0) } }
        guard !targets.isEmpty, let store else { return }
        let now = env.now
        let notify = recoveryNotifier()
        queue.async {
            for (destination, root) in targets {
                let recovery = Self.recoverRoot(root, backupRootID: destination.backupRootID, store: store, now: now)
                notify(recovery, destination.id, destination.lastKnownVolumeName)
            }
        }
    }

    /// 끝나지 않은 저널이 있을 때만 복구(없으면 nil). 작업 큐에서 부른다.
    nonisolated static func recoverIfNeeded(root: URL, backupRootID: String, now: @escaping @Sendable () -> Date) throws -> BackupRecoveryReport? {
        guard !BackupJournal.pending(root: root).isEmpty else { return nil }
        return try BackupRecovery.recover(root: root, backupRootID: backupRootID, now: now)
    }

    /// 루트 하나의 복구: 백업 저널(루트 id를 알 때) + 정리 기록. 실패는 문구로 남기고 계속한다(작업 큐에서).
    nonisolated static func recoverRoot(_ root: URL, backupRootID: String?, store: BackupStore?,
                                        now: @escaping @Sendable () -> Date) -> SmartBackupRootRecovery {
        var result = SmartBackupRootRecovery()
        if let id = backupRootID ?? BackupRootIdentityStore.read(at: root)?.backupRootID {
            do { result.backup = try recoverIfNeeded(root: root, backupRootID: id, now: now) } catch { result.problems.append("백업 저널 복구 실패 — \(describe(error))") }
        }
        do { result.cleanup = try BackupCleanupRecovery.recover(root: root, store: store, now: now) } catch {
            result.problems.append("정리 기록 복구 실패 — \(describe(error))")
        }
        return result
    }

    /// 복구 결과를 화면에 알린다(작업 큐 → 메인).
    func recoveryNotifier() -> @Sendable (SmartBackupRootRecovery, String?, String) -> Void {
        { [weak self] recovery, destinationID, name in
            guard !recovery.isEmpty else { return }
            let target = self
            Self.onMain {
                guard let self = target else { return }
                if let destinationID, let report = recovery.backup { self.recoveryReports[destinationID] = report }
                let note = recovery.note(name: name)
                self.notice = [self.notice, note].compactMap { $0 }.joined(separator: "\n")
                if !recovery.problems.isEmpty { self.lastError = note }
                self.reloadRecords()
            }
        }
    }

    // MARK: 작업 관리(한 번에 하나)

    var isBusy: Bool { job != nil }

    /// 작업을 시작한다. 다른 작업이 진행 중이면 nil(오류 표시).
    func beginJob(_ kind: SmartBackupJobKind, state: BackupJobState, root: URL?, cancellable: Bool = true,
                  message: String? = nil) -> (id: String, token: SmartBackupCancelToken)? {
        if let current = job {
            lastError = "다른 작업(\(current.kind.label))이 진행 중입니다 — 끝난 뒤 다시 시도하세요."
            return nil
        }
        let token = SmartBackupCancelToken()
        let id = UUID().uuidString
        cancelToken = token
        job = SmartBackupJob(id: id, kind: kind, state: state, progress: nil, message: message, startedAt: env.now(),
                             rootPath: root.map { BackupRealPath.resolve($0) }, cancellable: cancellable)
        activityBegin(kind, detail: message ?? kind.label)
        return (id, token)
    }

    func updateJob(_ id: String, state: BackupJobState? = nil, progress: SmartBackupProgress? = nil, message: String? = nil) {
        guard var current = job, current.id == id else { return }
        if let state { current.state = state }
        if let progress {
            current.progress = progress
            if !progress.phase.isTerminal { current.state = progress.phase }
        }
        if let message { current.message = message }
        job = current
        if let fraction = current.progress?.fraction { archive?.activity?.begin(activityKind(current.kind), id: Self.activityID, detail: current.kind.label, progress: fraction) }
    }

    func finishJob(_ id: String, state: BackupJobState, message: String?) {
        guard let current = job, current.id == id else { return }
        lastOutcome = SmartBackupJobOutcome(kind: current.kind, state: state, message: message, finishedAt: env.now())
        job = nil
        cancelToken = nil
        let failed = state == .failed || state == .interrupted
        archive?.activity?.end(id: Self.activityID, outcome: failed ? .failed : .completed, detail: message ?? current.kind.label)
    }

    /// 사용자 취소 — 진행 중인 파일은 마무리하지 않고 임시 파일만 지운다(엔진).
    func cancelJob() {
        guard job?.cancellable == true else { return }
        cancelToken?.cancel()
        job?.message = "취소하는 중…"
    }

    /// 작업 스레드용 진행 보고(조절기를 거쳐 메인으로).
    func progressReporter(_ jobID: String) -> @Sendable (SmartBackupProgress) -> Void {
        let gate = SmartBackupProgressGate()
        return { [weak self] progress in
            guard gate.shouldEmit(progress) else { return }
            let target = self
            Self.onMain { target?.updateJob(jobID, progress: progress) }
        }
    }

    // MARK: Activity Glow

    static let activityID = "smart-backup"

    private func activityKind(_ kind: SmartBackupJobKind) -> NotchActivityKind {
        switch kind {
        case .backup, .prepare, .recovery, .destination: return .backingUp
        case .audit, .verify: return .backupAnalyzing
        case .cleanup: return .duplicateQuarantining
        case .restore: return .restoring
        }
    }

    private func activityBegin(_ kind: SmartBackupJobKind, detail: String) {
        archive?.activity?.begin(activityKind(kind), id: Self.activityID, detail: detail)
    }

    // MARK: 창

    func openWindow(_ tab: SmartBackupTab) {
        requestedTab = tab
        presentWindow?(tab)
    }

    // MARK: 도우미

    /// 작업 큐 → 메인(같은 큐의 순서를 지킨다 — 진행 알림이 완료 뒤에 도착해 덮어쓰지 않게).
    nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    nonisolated static func describe(_ error: Error) -> String {
        if let e = error as? BackupError {
            switch e {
            case .destinationOffline: return "백업 매체가 연결되지 않았습니다"
            case .identityMismatch: return "다른 백업 매체입니다(루트 id 불일치) — 진행하지 않습니다"
            case .readOnly: return "읽기 전용 매체입니다"
            case .insufficientSpace(let needed, let available):
                return "저장 공간이 부족합니다(필요 \(SmartBackupFormat.bytes(needed)), 남음 \(SmartBackupFormat.bytes(available)))"
            case .fileTooLarge(let path, let limit): return "파일이 대상 한도(\(SmartBackupFormat.bytes(limit)))보다 큽니다: \(path)"
            case .overlap(let message): return message
            case .checksumMismatch(let path): return "검증 실패(SHA-256 불일치): \(path)"
            case .sourceChanged(let path): return "복사 중 원본이 바뀌었습니다: \(path)"
            case .manifestInvalid(let message): return message
            case .cancelled: return "취소했습니다"
            case .io(let message): return message
            }
        }
        if let e = error as? BackupCleanupError {
            switch e {
            case .scanMismatch(let m): return m
            case .destinationOffline: return "검사한 저장매체가 연결되지 않았습니다"
            case .identityMismatch(let m): return m
            case .activeBackupJob: return "진행 중인 백업 작업이 있어 정리하지 않습니다"
            case .nothingExecutable: return "정리할 수 있는 항목이 없습니다"
            case .notApproved: return "승인하지 않아 실행하지 않았습니다"
            case .journalUnavailable: return "정리 작업 기록을 남길 수 없어 실행하지 않았습니다(매체 쓰기 실패) — 아무것도 옮기지 않았습니다"
            case .recoveryRequired: return "끝나지 않은 이전 정리 작업이 있습니다 — 먼저 복구가 필요합니다(매체를 다시 연결하거나 다시 검사하세요)"
            }
        }
        if let e = error as? LocalizedError, let text = e.errorDescription { return text }
        return error.localizedDescription
    }

    /// 선반의 원본 위치(겹침 검사) — File Tray 저장 폴더와 보관 위치.
    var shelfLocations: [URL] {
        [tray?.saveFolderURL, archive?.archiveRoot].compactMap { $0 }
    }
}
