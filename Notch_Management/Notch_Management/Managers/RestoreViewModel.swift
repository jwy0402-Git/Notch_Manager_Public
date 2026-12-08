import Foundation
import SwiftUI
import AppKit
import Combine
import ApplicationServices
import AVFoundation
import Speech

// Phase 4D UI — RestoreViewModel: state coordinator for workspace restore UI.
// Pure state machine: delegates capture/load to SnapshotManager, plan/execute to RestoreEngine.

enum RestorePhase {
    case idle
    case saving
    case previewing(WorkspaceSnapshot, RestorePlan)
    /// DisplayPreparationEngine.prepare() is running. Carries live progress for UI.
    case preparing(WorkspaceSnapshot, RestorePlan, DisplayPreparationProgress)
    case executing
    case completed(RestorePlan)
}

@MainActor
final class RestoreViewModel: ObservableObject {

    // MARK: - Published state

    @Published var snapshotURLs:           [URL]                    = []
    @Published var snapshotCache:          [URL: WorkspaceSnapshot] = [:]
    @Published var phase:                  RestorePhase             = .idle
    @Published var screenRecordingGranted: Bool                     = false

    // Phase 5D: topology validation result — published so UI can react to display changes.
    @Published var topologyResult: TopologyValidationResult? = nil

    // Feature 1: auto monitor wake
    @Published var isWakingDisplays: Bool = false

    // Feature 2: selective window restore
    @Published var deselectedIntentIndices: Set<Int> = []

    // Feature 3: display aliases (uuid → user label), loaded per selected snapshot
    @Published var displayAliases: [String: String] = [:]

    // DisplayPreparationEngine failure message — cleared when previewing a new snapshot
    @Published var preparationError: String? = nil
    @Published var lastError: String? = nil

    // Phase A1: 실행 중 창 단위 진행률 (executing phase에서만 non-nil)
    @Published var executionProgress: RestoreExecutionProgress? = nil

    // Phase A6: 최근 Diagnostic Mode 실행 결과 — 권한 차단 시 어느 단계가 실패했는지 UI에 노출
    @Published var diagnosticsReport: RestoreDiagnosticsReport? = nil

    private var displayObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var selectedSnapshotURL: URL?
    // Phase A2: 실행 중인 복원 Task — cancelRestore()로 취소 가능
    private var restoreTask: Task<Void, Never>?

    /// 바깥 세계에 닿는 지점 전부(`RestoreViewModelBoundaries.swift`).
    /// 기본값이 실제 구현이므로 호출부는 바뀌지 않는다.
    private let env: RestoreViewModelEnvironment

    /// 잠든 디스플레이가 깨어나 활성 목록에 나타나기를 기다리는 상한.
    static let displayWakeTimeoutSeconds: TimeInterval = 6.0

    // MARK: - Life cycle

    /// 기본 인자로 `.system`을 두면 그 표현식이 nonisolated 문맥에서 평가돼
    /// main actor에 격리된 협력자들을 참조할 수 없다. 기본값 해석을 본문으로 옮긴다.
    init(env: RestoreViewModelEnvironment? = nil) {
        let env = env ?? .system
        self.env = env
        displayObserver = env.topology.observeDisplayChanges { [weak self] in
            self?.handleDisplayChange()
        }
        // Phase A6 — item 7: 권한 상태는 캐시하지 않고 항상 라이브 호출하지만(isAccessibilityGranted),
        // SwiftUI는 computed property 변경을 스스로 감지하지 못한다. 시스템 설정에서 권한을 바꾸고
        // 앱으로 돌아오는 시점(didBecomeActive)에 재렌더를 강제해 재시작 없이 즉시 반영되게 한다.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    deinit {
        if let obs = displayObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = activationObserver { NotificationCenter.default.removeObserver(obs) }
    }

    private func handleDisplayChange() {
        if case .previewing(let snap, _) = phase {
            let profile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
            withAnimation(DS.Animation.micro) {
                topologyResult = env.topology.evaluate(profile: profile)
            }
        } else {
            objectWillChange.send()   // 브라우저 행 topology 재평가 트리거
        }
    }

    /// 스냅샷 브라우저 행에서 현재 토폴로지 매칭 결과를 반환합니다.
    func topologyStatus(for url: URL) -> TopologyValidationResult? {
        guard let snap = snapshotCache[url] else { return nil }
        let profile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
        return env.topology.evaluate(profile: profile)
    }

    // MARK: - Permissions (synchronous read)

    var isAccessibilityGranted: Bool { env.accessibility.isTrusted() }
    var micGranted: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    var speechGranted: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    var isTopologyAbort: Bool {
        if case .abort = topologyResult { return true }
        return false
    }

    // MARK: - Physical display topology classification

    /// rawIDs of required displays identified as missing from the current topology result.
    ///
    /// Currently extracts from `.abort(.requiredDisplayMissing)` which carries a single
    /// DisplaySignature. The return type is Set so all downstream callers treat missing
    /// displays as a collection — when TopologyAbortReason evolves to report multiple
    /// missing required displays simultaneously, only this property needs updating.
    private var requiredMissingRawIDs: Set<CGDirectDisplayID> {
        guard case .abort(.requiredDisplayMissing(let sig)) = topologyResult else { return [] }
        return sig.rawID.map { [$0] } ?? []
    }

    /// rawIDs of required displays that are physically connected (present in
    /// CGGetOnlineDisplayList) but currently inactive (sleeping). A non-empty set
    /// means a wake attempt is meaningful for those displays.
    var sleepingPhysicalRawIDs: Set<CGDirectDisplayID> {
        let inactive = Set(env.displays.inactiveDisplayIDs())
        return requiredMissingRawIDs.filter { inactive.contains($0) }
    }

    /// rawIDs of required displays absent from CGGetOnlineDisplayList entirely.
    /// Indicates the physical cable is not connected; no software wake is possible.
    var absentPhysicalRawIDs: Set<CGDirectDisplayID> {
        let online = Set(env.displays.fetchOnlineIDs())
        return requiredMissingRawIDs.filter { !online.contains($0) }
    }

    var canSave: Bool {
        if case .idle = phase { return true }
        return false
    }

    var canRestoreLatest: Bool {
        switch phase {
        case .idle, .completed: return true
        default: return false
        }
    }

    // MARK: - Snapshot management

    func loadSnapshots() {
        snapshotURLs = env.snapshots.listSavedSnapshots()
        Task { await populateCache(snapshotURLs) }
    }

    private func populateCache(_ urls: [URL]) async {
        for url in urls where snapshotCache[url] == nil {
            do {
                let snap = try env.snapshots.load(from: url)
                snapshotCache[url] = snap
            } catch {
                lastError = "저장된 워크스페이스를 읽지 못했습니다."
            }
        }
    }

    func saveCurrentWorkspace(title: String? = nil, tags: [String] = []) {
        guard canSave else { return }
        phase = .saving
        Task {
            let snapshot = env.snapshots.captureCurrentWorkspace(title: title, tags: tags)
            do {
                try env.snapshots.save(snapshot)
            } catch {
                lastError = "현재 워크스페이스를 저장하지 못했습니다."
            }
            loadSnapshots()
            withAnimation(DS.Animation.contentFade) { phase = .idle }
        }
    }

    func updateSnapshotMetadata(_ url: URL, title: String?, tags: [String]) {
        do {
            snapshotCache[url] = try env.snapshots.updateMetadata(
                for: url, title: title, tags: tags
            )
        } catch {
            lastError = "워크스페이스 제목과 해시태그를 저장하지 못했습니다."
        }
    }

    func deleteSnapshot(_ url: URL) {
        do {
            try env.snapshots.delete(url)
        } catch {
            lastError = "워크스페이스 스냅샷을 삭제하지 못했습니다."
            return
        }
        env.snapshots.deleteAliases(forSnapshotURL: url)
        snapshotURLs.removeAll { $0 == url }
        snapshotCache.removeValue(forKey: url)
    }

    func selectSnapshot(_ url: URL) {
        let snap: WorkspaceSnapshot?
        if let cached = snapshotCache[url] {
            snap = cached
        } else {
            do {
                snap = try env.snapshots.load(from: url)
            } catch {
                lastError = "선택한 워크스페이스를 불러오지 못했습니다."
                snap = nil
            }
        }
        guard let snap else {
            print("[Restore UI] Failed to load snapshot: \(url.lastPathComponent)")
            return
        }
        selectedSnapshotURL = url
        deselectedIntentIndices = []
        preparationError = nil
        displayAliases = env.snapshots.loadAliases(forSnapshotURL: url)

        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens, env: env.restore)
        let profile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
        topologyResult = env.topology.evaluate(profile: profile)
        withAnimation(DS.Animation.contentFade) { phase = .previewing(snap, plan) }

        // Feature 1: auto-wake inactive displays when topology aborts
        if case .abort = topologyResult {
            Task { await tryAutoWakeDisplays(for: profile) }
        }
    }

    // Phase 5D: grade the accuracy of a completed restore.
    func gradeAccuracy(for plan: RestorePlan) -> RestoreAccuracy {
        RestoreAccuracy.grade(plan: plan, topologyResult: topologyResult)
    }

    // MARK: - Feature 1: Auto monitor wake

    private func tryAutoWakeDisplays(for profile: WorkspaceProfile) async {
        guard env.displays.hasInactiveMatchFor(required: profile.requiredDisplays) else { return }
        withAnimation(DS.Animation.micro) { isWakingDisplays = true }

        let woken = env.displays.wakeMatchingDisplays(required: profile.requiredDisplays)
        // Poll CGGetActiveDisplayList per display — more reliable than waiting for notification.
        for id in woken {
            let appeared = await env.displays.waitForDisplayToActivate(rawID: id, timeout: Self.displayWakeTimeoutSeconds)
            print("[Restore] rawID=\(id) appeared=\(appeared)")
        }

        withAnimation(DS.Animation.micro) { isWakingDisplays = false }

        // Re-evaluate topology with now-active displays
        if case .previewing(let snap, _) = phase {
            let updatedProfile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
            withAnimation(DS.Animation.micro) {
                topologyResult = env.topology.evaluate(profile: updatedProfile)
            }
        }
    }

    // MARK: - Feature 2: Selective window restore

    var selectedIntentCount: Int {
        if case .previewing(_, let plan) = phase {
            return max(0, plan.intents.count - deselectedIntentIndices.count)
        }
        return 0
    }

    func isIntentSelected(at index: Int) -> Bool {
        !deselectedIntentIndices.contains(index)
    }

    func toggleIntent(at index: Int) {
        if deselectedIntentIndices.contains(index) {
            deselectedIntentIndices.remove(index)
        } else {
            deselectedIntentIndices.insert(index)
        }
    }

    func selectAllIntents() {
        deselectedIntentIndices = []
    }

    func deselectAllIntents(count: Int) {
        deselectedIntentIndices = Set(0..<count)
    }

    // MARK: - Feature 3: Display aliases

    func updateAlias(for uuid: String, to label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            displayAliases.removeValue(forKey: uuid)
        } else {
            displayAliases[uuid] = trimmed
        }
        if let url = selectedSnapshotURL {
            do {
                try env.snapshots.saveAliases(displayAliases, forSnapshotURL: url)
            } catch {
                lastError = "디스플레이 별칭을 저장하지 못했습니다."
            }
        }
    }

    // MARK: - Restore execution

    /// Phase A6 — item 5: 복원 시작 전 게이트. AXIsProcessTrusted()는 캐시하지 않고 항상 라이브로
    /// 재확인한다. 실패 시 Diagnostic Mode 리포트를 채우고, "권한이 필요합니다"라는 뭉뚱그린 문구 대신
    /// 시스템 등록 상태와 실제 서명 불일치 가능성을 구분해 알려준다.
    func gateAccessibilityForRestore() -> Bool {
        guard !isAccessibilityGranted else {
            diagnosticsReport = nil
            return true
        }
        let report = RestoreDiagnostics.run(plan: nil, snapshotLoaded: !snapshotCache.isEmpty)
        RestoreDiagnostics.log(report)
        diagnosticsReport = report
        env.accessibility.requestPermission()
        lastError = "손쉬운 사용 목록에 앱이 등록되어 있어도, 실행 중인 앱 파일의 코드 서명이 권한을 " +
            "부여받았을 때와 다르면 macOS가 이 권한을 인정하지 않습니다. 먼저 \"앱 재시작\" 버튼을 " +
            "눌러보세요. 그래도 안 되면 손쉬운 사용에서 이 앱을 제거한 뒤 다시 추가하거나, " +
            "올바르게 서명된 빌드를 다시 실행해 주세요."
        return false
    }

    /// preview 단계 없이 가장 최근 스냅샷을 즉시 복원합니다.
    func restoreLatestWorkspace() {
        guard canRestoreLatest else {
            print("[Restore UI] restoreLatestWorkspace blocked — canRestore=\(canRestoreLatest)")
            lastError = "지금은 워크스페이스를 복원할 수 없습니다."
            return
        }
        guard gateAccessibilityForRestore() else {
            print("[Restore UI] restoreLatestWorkspace blocked — accessibility not trusted")
            return
        }
        let urls = env.snapshots.listSavedSnapshots()
        guard let url = urls.first else {
            print("[Restore UI] No saved snapshots for latest restore")
            lastError = "저장된 워크스페이스가 없습니다."
            return
        }
        let snap: WorkspaceSnapshot
        if let cached = snapshotCache[url] {
            snap = cached
        } else {
            do {
                snap = try env.snapshots.load(from: url)
            } catch {
                print("[Restore UI] Failed to load latest snapshot: \(url.lastPathComponent)")
                lastError = "최근 워크스페이스를 불러오지 못했습니다."
                return
            }
        }
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens, env: env.restore)
        let profile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
        topologyResult = env.topology.evaluate(profile: profile)
        print("[Restore UI] restoreLatestWorkspace: \(url.lastPathComponent), \(plan.intents.count) intents")
        preparationError = nil
        let policy = displayPreparationPolicy(for: profile)
        withAnimation(DS.Animation.contentFade) {
            phase = .preparing(snap, plan, .classifyingDisplays)
        }
        Task { [weak self] in
            await self?.prepareThenExecute(
                snap: snap,
                plan: plan,
                profile: profile,
                policy: policy
            )
        }
    }

    func startRestore() {
        guard case .previewing(let snap, var plan) = phase else { return }
        guard gateAccessibilityForRestore() else {
            print("[Restore UI] startRestore blocked — accessibility not trusted")
            return
        }
        // Feature 2: mark deselected intents as skipped before execution
        for i in deselectedIntentIndices where i < plan.intents.count {
            plan.intents[i].status = .skipped
        }
        preparationError = nil

        let profile = env.snapshots.makeProfile(from: snap, name: snap.id.uuidString)
        let policy = displayPreparationPolicy(for: profile)

        withAnimation(DS.Animation.contentFade) {
            phase = .preparing(snap, plan, .classifyingDisplays)
        }

        Task { [weak self] in
            await self?.prepareThenExecute(
                snap: snap,
                plan: plan,
                profile: profile,
                policy: policy
            )
        }
    }

    func displayPreparationPolicy(for profile: WorkspaceProfile) -> DisplayPreparationPolicy {
        let globalLevel = AutomationLevel(
            rawValue: env.defaults.string(forKey: "displayAutomationLevel") ?? ""
        ) ?? .publicSafe
        let rawShortcutName = env.defaults.string(forKey: "sidecarShortcutName")
        let shortcutName = rawShortcutName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return profile.preparationPolicy ?? DisplayPreparationPolicy(
            automationLevel: globalLevel,
            sidecarShortcutName: shortcutName?.isEmpty == false ? shortcutName : nil
        )
    }

    private func prepareThenExecute(
        snap: WorkspaceSnapshot,
        plan: RestorePlan,
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy
    ) async {
        let result = await env.preparation.prepare(
            profile: profile,
            policy: policy,
            progressHandler: updatePreparationProgress
        )
        handlePreparationResult(result, snap: snap, plan: plan)
    }

    private func updatePreparationProgress(_ progress: DisplayPreparationProgress) {
        guard case .preparing(let snap, let plan, _) = phase else { return }
        withAnimation(DS.Animation.micro) {
            phase = .preparing(snap, plan, progress)
        }
    }

    func handlePreparationResult(
        _ result: DisplayReadinessResult,
        snap: WorkspaceSnapshot,
        plan: RestorePlan
    ) {
        switch result {
        case .ready, .degradedButProceed:
            // Phase A5: 준비 단계(모니터 wake 등) 동안 토폴로지가 바뀔 수 있으므로
            // 실행 직전 최신 NSScreen.screens로 plan을 재생성하고 skip 마킹을 보존한다.
            let freshPlan = remakePlanWithCurrentScreens(snap: snap, previousPlan: plan)
            executionProgress = nil
            withAnimation(DS.Animation.contentFade) { phase = .executing }
            // env는 여기서 만든다. RestoreEngine.execute는 nonisolated async라
            // 기본 인자로 받을 수 없다(협력자들이 main actor에 격리돼 있다).
            let environment = env.restore
            restoreTask = Task { [weak self] in
                let restoreResult = await RestoreEngine.execute(freshPlan, env: environment) { progress in
                    Task { @MainActor [weak self] in
                        self?.executionProgress = progress
                    }
                }
                await MainActor.run { [weak self] in
                    self?.restoreTask = nil
                    withAnimation(DS.Animation.contentFade) { self?.phase = .completed(restoreResult) }
                }
            }
        case .needsUserAction(let message, _), .abort(let message):
            preparationError = message
            withAnimation(DS.Animation.contentFade) { phase = .previewing(snap, plan) }
        }
    }

    /// Phase A5 — 최신 화면 목록으로 plan을 재생성. intent 순서는 snapshot.apps 순서로
    /// 결정론적이므로 index 기반으로 기존 skip(선택 해제) 상태를 그대로 옮긴다.
    func remakePlanWithCurrentScreens(
        snap: WorkspaceSnapshot, previousPlan: RestorePlan
    ) -> RestorePlan {
        var fresh = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens, env: env.restore)
        for i in fresh.intents.indices
        where i < previousPlan.intents.count && previousPlan.intents[i].status == .skipped {
            fresh.intents[i].status = .skipped
        }
        // skip 마킹 이후에 다시 세야 선택 해제한 창이 준비 게이트 목표치를 부풀리지 않는다.
        fresh.recomputeWindowCounts()
        return fresh
    }

    /// Phase A2 — 실행 중인 복원을 취소합니다. 잔여 intent는 userInterrupted로 마킹됩니다.
    func cancelRestore() {
        guard restoreTask != nil else { return }
        print("[Restore UI] User cancelled restore")
        restoreTask?.cancel()
    }

    func reset() {
        withAnimation(DS.Animation.contentFade) { phase = .idle }
    }

    // MARK: - Screen recording async check

    func checkScreenRecording() async {
        guard #available(macOS 12.3, *) else { return }
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
    }
}
