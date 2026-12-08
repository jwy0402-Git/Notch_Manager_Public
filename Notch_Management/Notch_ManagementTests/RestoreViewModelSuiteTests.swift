import ApplicationServices
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// RestoreViewModel은 복원 UI의 상태 기계다. 감사(2026-07-30) 기준 커버리지 0.00%였다.
// 어려워서가 아니라, 생성하는 순간 SnapshotManager·DisplayPreparation·DisplayWakeService·
// DisplayPreparationEngine·AXIsProcessTrusted·UserDefaults에 동시에 닿았기 때문이다.
//
// 여기서 검증하는 것은 화면도 파일도 아니고 상태 전이다. 그것이 틀리면 사용자가
// 선택 해제한 창이 복원되거나, 권한이 없는데 복원이 시작되거나, 실패가 조용히 삼켜진다.

// MARK: - 페이크

private struct StoreError: Error {}

private final class FakeSnapshotStore: SnapshotStoring, @unchecked Sendable {

    var urls: [URL] = []
    var snapshots: [URL: WorkspaceSnapshot] = [:]
    var aliases: [String: String] = [:]
    var profile: WorkspaceProfile?

    var loadFails = false
    var saveFails = false
    var deleteFails = false
    var metadataFails = false
    var aliasSaveFails = false

    private(set) var savedAliases: [String: String]?
    private(set) var deletedURLs: [URL] = []
    private(set) var deletedAliasURLs: [URL] = []
    private(set) var captureCount = 0

    func listSavedSnapshots() -> [URL] { urls }

    func load(from url: URL) throws -> WorkspaceSnapshot {
        if loadFails { throw StoreError() }
        guard let snapshot = snapshots[url] else { throw StoreError() }
        return snapshot
    }

    func save(_ snapshot: WorkspaceSnapshot) throws {
        if saveFails { throw StoreError() }
    }

    func captureCurrentWorkspace(title: String?, tags: [String]) -> WorkspaceSnapshot {
        captureCount += 1
        return makeSnapshot()
    }

    func updateMetadata(for url: URL, title: String?, tags: [String]) throws -> WorkspaceSnapshot {
        if metadataFails { throw StoreError() }
        return makeSnapshot(title: title)
    }

    func delete(_ url: URL) throws {
        if deleteFails { throw StoreError() }
        deletedURLs.append(url)
    }

    func loadAliases(forSnapshotURL url: URL) -> [String: String] { aliases }

    func saveAliases(_ aliases: [String: String], forSnapshotURL url: URL) throws {
        if aliasSaveFails { throw StoreError() }
        savedAliases = aliases
    }

    func deleteAliases(forSnapshotURL url: URL) { deletedAliasURLs.append(url) }

    func makeProfile(from snapshot: WorkspaceSnapshot, name: String) -> WorkspaceProfile {
        profile ?? WorkspaceProfile(
            name: name, snapshotID: snapshot.id, requiredDisplays: [], displayCount: 1
        )
    }
}

private final class FakeTopologyEvaluator: TopologyEvaluating, @unchecked Sendable {
    var result: TopologyValidationResult = .exactMatch(matched: [])
    private(set) var observerCount = 0
    private(set) var evaluateCount = 0
    /// 등록된 핸들러. 디스플레이 구성 변경을 테스트에서 그대로 재현한다.
    private(set) var changeHandler: (() -> Void)?

    func evaluate(profile: WorkspaceProfile) -> TopologyValidationResult {
        evaluateCount += 1
        return result
    }

    func observeDisplayChanges(handler: @escaping () -> Void) -> NSObjectProtocol {
        observerCount += 1
        changeHandler = handler
        return NSObject()
    }
}

private final class FakeDisplayWaker: DisplayWaking, @unchecked Sendable {
    var inactive: [CGDirectDisplayID] = []
    var online: [CGDirectDisplayID] = []
    var hasInactiveMatch = false
    var wakeResult: [CGDirectDisplayID] = []
    private(set) var wakeCount = 0

    func inactiveDisplayIDs() -> [CGDirectDisplayID] { inactive }
    func fetchOnlineIDs() -> [CGDirectDisplayID] { online }
    func hasInactiveMatchFor(required: [DisplaySignature]) -> Bool { hasInactiveMatch }

    func wakeMatchingDisplays(required: [DisplaySignature]) -> [CGDirectDisplayID] {
        wakeCount += 1
        return wakeResult
    }

    func waitForDisplayToActivate(rawID: CGDirectDisplayID, timeout: TimeInterval) async -> Bool {
        true
    }
}

private final class FakeDisplayPreparer: DisplayPreparing, @unchecked Sendable {
    var result: DisplayReadinessResult = .ready
    private(set) var prepareCount = 0

    func prepare(
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> DisplayReadinessResult {
        prepareCount += 1
        return result
    }
}

private final class FakeAccessibility: AccessibilityChecking, @unchecked Sendable {
    var trusted = true
    private(set) var requestCount = 0

    func isTrusted() -> Bool { trusted }
    func requestPermission() { requestCount += 1 }
}

// 복원 실행 자체는 RestoreEngineSuiteTests의 몫이다. 여기서는 실행이 절대
// 진짜로 일어나지 않게만 만든다 — 실제 환경을 그대로 두면 AppReadinessDetector가
// 실시간 폴링을 시작해 다른 스위트까지 굶긴다.
private struct StubWindowPositioning: WindowPositioning {
    func isAccessibilityGranted() -> Bool { true }
    func isWindowMinimized(_ element: AXUIElement) -> Bool { false }
    @discardableResult
    func setMinimized(_ element: AXUIElement, minimized: Bool) -> Bool { true }
    func moveWindowValidated(_ element: AXUIElement, to frame: CGRect) async
        -> WindowPositioningService.WindowMoveResult {
        .init(ok: true, validated: true, actualFrame: frame)
    }
}

private struct StubLauncher: AppLaunching {
    /// 계획 단계의 설치 여부 판정. 테스트용 bundleID는 실제로 설치돼 있지 않으므로
    /// true로 고정하지 않으면 모든 intent가 appNotInstalled로 떨어진다.
    func isInstalled(bundleID: String) -> Bool { true }
    func launchIfNeeded(bundleID: String) async -> Bool { true }
}

private struct InstantReadinessProbe: AppReadinessProbing {
    func waitForWindow(bundleID: String, config: AppReadinessConfig) async -> AppReadinessResult {
        .ready(windowCount: 1)
    }
}

private struct SilentAlert: AccessibilityAlerting {
    func presentAccessibilityRequired() async {}
}

private func stubRestoreEnvironment() -> RestoreEnvironment {
    RestoreEnvironment(
        windows: StubWindowPositioning(), launcher: StubLauncher(),
        readiness: InstantReadinessProbe(), alerts: SilentAlert(),
        makeMatcher: { _ in nil }
    )
}

private func makeSnapshot(title: String? = nil, apps: [AppWindowSnapshot] = []) -> WorkspaceSnapshot {
    WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps, title: title)
}

private func makeDefaults() -> UserDefaults {
    let suite = "restore-vm-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@MainActor
private struct Harness {
    let store = FakeSnapshotStore()
    let topology = FakeTopologyEvaluator()
    let displays = FakeDisplayWaker()
    let preparer = FakeDisplayPreparer()
    let accessibility = FakeAccessibility()
    let defaults = makeDefaults()
    let model: RestoreViewModel

    init() {
        model = RestoreViewModel(env: RestoreViewModelEnvironment(
            snapshots: store, topology: topology, displays: displays,
            preparation: preparer, accessibility: accessibility, defaults: defaults,
            restore: stubRestoreEnvironment()
        ))
    }

    /// previewing 단계로 진입시킨다. 대부분의 상태 전이가 여기서 시작한다.
    @discardableResult
    func preview(apps: [AppWindowSnapshot] = []) -> URL {
        let url = URL(fileURLWithPath: "/tmp/restore-vm-\(UUID().uuidString).json")
        let snapshot = makeSnapshot(apps: apps)
        store.urls = [url]
        store.snapshots[url] = snapshot
        model.selectSnapshot(url)
        return url
    }
}

private func window(_ bundleID: String) -> AppWindowSnapshot {
    AppWindowSnapshot(
        bundleID: bundleID, appName: bundleID,
        windowFrame: .init(x: 0, y: 0, width: 800, height: 600),
        displayIdentifier: "1"
    )
}

// MARK: - 생성

@MainActor
@Suite("RestoreViewModel — 생성")
struct RestoreViewModelLifecycleTests {

    @Test("생성만으로는 아무 부작용도 일으키지 않는다")
    func initIsInert() {
        let harness = Harness()
        #expect(harness.model.snapshotURLs.isEmpty)
        #expect(harness.model.canSave)
        #expect(harness.model.canRestoreLatest)
        #expect(harness.topology.observerCount == 1)
        #expect(harness.store.captureCount == 0)
    }

    @Test("저장된 스냅샷 목록을 저장소에서 읽는다")
    func loadsSnapshotList() {
        let harness = Harness()
        harness.store.urls = [URL(fileURLWithPath: "/tmp/a.json"), URL(fileURLWithPath: "/tmp/b.json")]
        harness.model.loadSnapshots()
        #expect(harness.model.snapshotURLs.count == 2)
    }
}

// MARK: - 스냅샷 선택

@MainActor
@Suite("RestoreViewModel — 스냅샷 선택")
struct RestoreViewModelSelectionTests {

    @Test("선택하면 미리보기로 넘어가고 토폴로지를 평가한다")
    func selectMovesToPreview() {
        let harness = Harness()
        harness.preview(apps: [window("com.test.app")])

        guard case .previewing = harness.model.phase else {
            Issue.record("previewing이어야 합니다")
            return
        }
        #expect(harness.model.topologyResult != nil)
    }

    @Test("선택하면 이전 선택 해제와 준비 오류가 초기화된다")
    func selectResetsTransientState() {
        let harness = Harness()
        harness.preview(apps: [window("a"), window("b")])
        harness.model.toggleIntent(at: 0)
        #expect(harness.model.deselectedIntentIndices.isEmpty == false)

        harness.preview(apps: [window("a")])
        #expect(harness.model.deselectedIntentIndices.isEmpty)
        #expect(harness.model.preparationError == nil)
    }

    @Test("스냅샷을 읽지 못하면 오류만 남기고 단계를 바꾸지 않는다")
    func loadFailureKeepsPhase() {
        let harness = Harness()
        harness.store.loadFails = true

        harness.model.selectSnapshot(URL(fileURLWithPath: "/tmp/missing.json"))

        #expect(harness.model.lastError != nil)
        guard case .idle = harness.model.phase else {
            Issue.record("idle로 남아야 합니다")
            return
        }
    }

    @Test("선택한 스냅샷의 디스플레이 별칭을 불러온다")
    func selectLoadsAliases() {
        let harness = Harness()
        harness.store.aliases = ["uuid-1": "왼쪽 모니터"]
        harness.preview()
        #expect(harness.model.displayAliases["uuid-1"] == "왼쪽 모니터")
    }
}

// MARK: - 선택적 복원

@MainActor
@Suite("RestoreViewModel — 창 선택 해제")
struct RestoreViewModelIntentSelectionTests {

    @Test("선택 해제한 만큼 복원 대상이 줄어든다")
    func deselectionReducesCount() {
        let harness = Harness()
        harness.preview(apps: [window("a"), window("b"), window("c")])
        #expect(harness.model.selectedIntentCount == 3)

        harness.model.toggleIntent(at: 1)
        #expect(harness.model.selectedIntentCount == 2)
        #expect(harness.model.isIntentSelected(at: 1) == false)
        #expect(harness.model.isIntentSelected(at: 0))
    }

    @Test("토글은 두 번 누르면 되돌아온다")
    func toggleIsReversible() {
        let harness = Harness()
        harness.preview(apps: [window("a")])
        harness.model.toggleIntent(at: 0)
        harness.model.toggleIntent(at: 0)
        #expect(harness.model.isIntentSelected(at: 0))
    }

    @Test("전체 선택과 전체 해제")
    func selectAndDeselectAll() {
        let harness = Harness()
        harness.preview(apps: [window("a"), window("b")])

        harness.model.deselectAllIntents(count: 2)
        #expect(harness.model.selectedIntentCount == 0)

        harness.model.selectAllIntents()
        #expect(harness.model.selectedIntentCount == 2)
    }

    @Test("미리보기가 아니면 선택 개수는 0이다")
    func countIsZeroOutsidePreview() {
        #expect(Harness().model.selectedIntentCount == 0)
    }
}

// MARK: - 권한 게이트

@MainActor
@Suite("RestoreViewModel — 권한이 없으면 복원을 시작하지 않는다")
struct RestoreViewModelAccessibilityGateTests {

    @Test("권한이 없으면 게이트가 막고 진단 리포트를 채운다")
    func deniedFillsDiagnostics() {
        let harness = Harness()
        harness.accessibility.trusted = false

        #expect(harness.model.gateAccessibilityForRestore() == false)
        #expect(harness.model.diagnosticsReport != nil)
        #expect(harness.model.lastError != nil)
        #expect(harness.accessibility.requestCount == 1)
    }

    @Test("권한이 있으면 통과하고 이전 진단 리포트를 지운다")
    func grantedClearsDiagnostics() {
        let harness = Harness()
        harness.accessibility.trusted = false
        _ = harness.model.gateAccessibilityForRestore()

        harness.accessibility.trusted = true
        #expect(harness.model.gateAccessibilityForRestore())
        #expect(harness.model.diagnosticsReport == nil)
    }

    @Test("권한이 없으면 최근 워크스페이스 복원도 시작되지 않는다")
    func deniedBlocksRestoreLatest() {
        let harness = Harness()
        harness.accessibility.trusted = false
        harness.store.urls = [URL(fileURLWithPath: "/tmp/a.json")]

        harness.model.restoreLatestWorkspace()

        guard case .idle = harness.model.phase else {
            Issue.record("idle로 남아야 합니다")
            return
        }
    }

    @Test("저장된 스냅샷이 없으면 안내만 남긴다")
    func noSnapshotsReportsError() {
        let harness = Harness()
        harness.model.restoreLatestWorkspace()
        #expect(harness.model.lastError != nil)
    }
}

// MARK: - 준비 단계 결과

@MainActor
@Suite("RestoreViewModel — 준비 결과에 따른 분기")
struct RestoreViewModelPreparationTests {

    @Test("준비가 실패하면 미리보기로 돌아가고 사유를 남긴다", arguments: [
        DisplayReadinessResult.abort(message: "케이블이 연결되지 않았습니다"),
        .needsUserAction(message: "디스플레이를 켜주세요", actionHint: .enableSidecar)
    ])
    func failedPreparationReturnsToPreview(result: DisplayReadinessResult) {
        let harness = Harness()
        let snapshot = makeSnapshot(apps: [window("a")])
        let source = RestoreEngine.makePlan(from: snapshot, screens: [], env: stubRestoreEnvironment())

        harness.model.handlePreparationResult(result, snap: snapshot, plan: source)

        #expect(harness.model.preparationError != nil)
        guard case .previewing = harness.model.phase else {
            Issue.record("previewing으로 돌아와야 합니다")
            return
        }
    }

    @Test("준비가 끝나면 실행 단계로 넘어간다", arguments: [
        DisplayReadinessResult.ready, .degradedButProceed(summary: "보조 디스플레이 1대 없음")
    ])
    func readyPreparationStartsExecution(result: DisplayReadinessResult) {
        let harness = Harness()
        let snapshot = makeSnapshot(apps: [window("a")])
        let source = RestoreEngine.makePlan(from: snapshot, screens: [], env: stubRestoreEnvironment())

        harness.model.handlePreparationResult(result, snap: snapshot, plan: source)

        guard case .executing = harness.model.phase else {
            Issue.record("executing이어야 합니다")
            return
        }
        #expect(harness.model.executionProgress == nil)
    }
}

// MARK: - 계획 재생성

@MainActor
@Suite("RestoreViewModel — 화면이 바뀌어도 사용자의 선택은 지킨다")
struct RestoreViewModelReplanTests {

    @Test("계획을 다시 만들어도 선택 해제한 창은 skipped로 남는다")
    func replanPreservesDeselection() {
        let harness = Harness()
        let snapshot = makeSnapshot(apps: [window("a"), window("b"), window("c")])
        var previous = RestoreEngine.makePlan(from: snapshot, screens: [], env: stubRestoreEnvironment())
        previous.intents[1].status = .skipped

        let fresh = harness.model.remakePlanWithCurrentScreens(snap: snapshot, previousPlan: previous)

        #expect(fresh.intents.count == 3)
        #expect(fresh.intents[1].status == .skipped)
        #expect(fresh.intents[0].status != .skipped)
    }

    @Test("선택 해제한 창은 준비 게이트의 목표 창 개수에서도 빠진다")
    func replanRecomputesWindowCounts() {
        let harness = Harness()
        let snapshot = makeSnapshot(apps: [window("dup"), window("dup")])
        var previous = RestoreEngine.makePlan(from: snapshot, screens: [], env: stubRestoreEnvironment())
        previous.intents[0].status = .skipped

        let fresh = harness.model.remakePlanWithCurrentScreens(snap: snapshot, previousPlan: previous)
        #expect(fresh.windowCountByBundleID["dup"] == 1)
    }
}

// MARK: - 준비 정책

@MainActor
@Suite("RestoreViewModel — 디스플레이 준비 정책")
struct RestoreViewModelPolicyTests {

    private func profile(policy: DisplayPreparationPolicy? = nil) -> WorkspaceProfile {
        WorkspaceProfile(name: "p", snapshotID: UUID(), requiredDisplays: [],
                         displayCount: 1, preparationPolicy: policy)
    }

    @Test("프로필에 정책이 있으면 전역 설정보다 우선한다")
    func profilePolicyWins() {
        let harness = Harness()
        harness.defaults.set("personalBestEffort", forKey: "displayAutomationLevel")
        let stored = DisplayPreparationPolicy(automationLevel: .publicSafe, sidecarShortcutName: "고정")

        let resolved = harness.model.displayPreparationPolicy(for: profile(policy: stored))
        #expect(resolved.sidecarShortcutName == "고정")
    }

    @Test("프로필에 정책이 없으면 전역 설정에서 만든다")
    func fallsBackToDefaults() {
        let harness = Harness()
        harness.defaults.set("Sidecar 연결", forKey: "sidecarShortcutName")

        let resolved = harness.model.displayPreparationPolicy(for: profile())
        #expect(resolved.sidecarShortcutName == "Sidecar 연결")
    }

    @Test("공백뿐인 단축어 이름은 없는 것으로 다룬다")
    func blankShortcutNameIsNil() {
        let harness = Harness()
        harness.defaults.set("   ", forKey: "sidecarShortcutName")

        let resolved = harness.model.displayPreparationPolicy(for: profile())
        #expect(resolved.sidecarShortcutName == nil)
    }

    @Test("설정이 비어 있으면 공개판 안전 수준을 쓴다")
    func defaultsToPublicSafe() {
        let harness = Harness()
        let resolved = harness.model.displayPreparationPolicy(for: profile())
        #expect(resolved.automationLevel == .publicSafe)
    }
}

// MARK: - 별칭

@MainActor
@Suite("RestoreViewModel — 디스플레이 별칭")
struct RestoreViewModelAliasTests {

    @Test("별칭은 앞뒤 공백을 떼고 저장한다")
    func aliasIsTrimmed() {
        let harness = Harness()
        harness.preview()
        harness.model.updateAlias(for: "uuid-1", to: "  왼쪽  ")

        #expect(harness.model.displayAliases["uuid-1"] == "왼쪽")
        #expect(harness.store.savedAliases?["uuid-1"] == "왼쪽")
    }

    @Test("빈 별칭은 삭제로 다룬다")
    func blankAliasRemoves() {
        let harness = Harness()
        harness.preview()
        harness.model.updateAlias(for: "uuid-1", to: "왼쪽")
        harness.model.updateAlias(for: "uuid-1", to: "   ")

        #expect(harness.model.displayAliases["uuid-1"] == nil)
    }

    @Test("별칭 저장에 실패하면 오류로 남긴다")
    func aliasSaveFailureIsReported() {
        let harness = Harness()
        harness.preview()
        harness.store.aliasSaveFails = true

        harness.model.updateAlias(for: "uuid-1", to: "왼쪽")
        #expect(harness.model.lastError != nil)
    }
}

// MARK: - 삭제와 메타데이터

@MainActor
@Suite("RestoreViewModel — 삭제와 메타데이터")
struct RestoreViewModelMutationTests {

    @Test("삭제하면 목록과 캐시에서 모두 빠지고 별칭도 정리된다")
    func deleteRemovesEverything() {
        let harness = Harness()
        let url = harness.preview()
        harness.model.loadSnapshots()

        harness.model.deleteSnapshot(url)

        #expect(harness.model.snapshotURLs.contains(url) == false)
        #expect(harness.model.snapshotCache[url] == nil)
        #expect(harness.store.deletedAliasURLs == [url])
    }

    @Test("삭제에 실패하면 목록을 건드리지 않는다 — 사라진 것처럼 보이면 안 된다")
    func deleteFailureKeepsList() {
        let harness = Harness()
        let url = harness.preview()
        harness.model.loadSnapshots()
        harness.store.deleteFails = true

        harness.model.deleteSnapshot(url)

        #expect(harness.model.snapshotURLs.contains(url))
        #expect(harness.model.lastError != nil)
        #expect(harness.store.deletedAliasURLs.isEmpty)
    }

    @Test("제목·태그 수정에 실패하면 오류로 남긴다")
    func metadataFailureIsReported() {
        let harness = Harness()
        let url = harness.preview()
        harness.store.metadataFails = true

        harness.model.updateSnapshotMetadata(url, title: "새 제목", tags: ["work"])
        #expect(harness.model.lastError != nil)
    }

    @Test("제목·태그 수정에 성공하면 캐시가 갱신된다")
    func metadataSuccessUpdatesCache() {
        let harness = Harness()
        let url = harness.preview()

        harness.model.updateSnapshotMetadata(url, title: "새 제목", tags: ["work"])
        #expect(harness.model.snapshotCache[url]?.title == "새 제목")
    }

    @Test("reset은 idle로 되돌린다")
    func resetReturnsToIdle() {
        let harness = Harness()
        harness.preview()
        harness.model.reset()

        #expect(harness.model.canSave)
    }
}

// MARK: - 물리 디스플레이 분류

@MainActor
@Suite("RestoreViewModel — 없는 디스플레이가 잠든 것인지 빠진 것인지")
struct RestoreViewModelDisplayClassificationTests {

    private func harnessMissing(rawID: UInt32) -> Harness {
        let harness = Harness()
        harness.topology.result = .abort(reason: .requiredDisplayMissing(
            DisplaySignature(rawID: rawID)
        ))
        harness.preview()
        return harness
    }

    @Test("온라인이지만 비활성이면 잠든 것 — 깨우기가 의미 있다")
    func inactiveMeansSleeping() {
        let harness = harnessMissing(rawID: 7)
        harness.displays.inactive = [7]
        harness.displays.online = [7]

        #expect(harness.model.sleepingPhysicalRawIDs == [7])
        #expect(harness.model.absentPhysicalRawIDs.isEmpty)
    }

    @Test("온라인 목록에 아예 없으면 케이블이 빠진 것 — 깨울 방법이 없다")
    func offlineMeansAbsent() {
        let harness = harnessMissing(rawID: 7)
        harness.displays.inactive = []
        harness.displays.online = []

        #expect(harness.model.absentPhysicalRawIDs == [7])
        #expect(harness.model.sleepingPhysicalRawIDs.isEmpty)
    }

    @Test("토폴로지가 abort가 아니면 분류할 대상이 없다")
    func nonAbortHasNoMissingDisplays() {
        let harness = Harness()
        harness.displays.inactive = [7]
        harness.preview()

        #expect(harness.model.isTopologyAbort == false)
        #expect(harness.model.sleepingPhysicalRawIDs.isEmpty)
        #expect(harness.model.absentPhysicalRawIDs.isEmpty)
    }

    @Test("abort면 isTopologyAbort가 참이다")
    func abortIsReported() {
        #expect(harnessMissing(rawID: 7).model.isTopologyAbort)
    }
}

// MARK: - 비동기 경로
//
// 아래 스위트들은 Task로 갈라지는 흐름을 다룬다. 실제 대기는 전부 페이크로
// 대체돼 있으므로, 조건이 성립할 때까지 짧게 양보하며 관찰한다.

/// 조건이 성립할 때까지 main actor를 양보한다. 고정 sleep을 쓰면 느리거나 흔들린다.
@MainActor
private func waitUntil(
    _ condition: @MainActor () -> Bool,
    yields: Int = 200
) async -> Bool {
    for _ in 0..<yields {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

@MainActor
@Suite("RestoreViewModel — 목록 캐시 채우기")
struct RestoreViewModelCacheTests {

    @Test("목록을 읽으면 각 스냅샷이 캐시에 채워진다")
    func populatesCache() async {
        let harness = Harness()
        let first = URL(fileURLWithPath: "/tmp/vm-cache-1.json")
        let second = URL(fileURLWithPath: "/tmp/vm-cache-2.json")
        harness.store.urls = [first, second]
        harness.store.snapshots = [first: makeSnapshot(title: "A"), second: makeSnapshot(title: "B")]

        harness.model.loadSnapshots()

        #expect(await waitUntil { harness.model.snapshotCache.count == 2 })
        #expect(harness.model.snapshotCache[first]?.title == "A")
    }

    @Test("읽지 못한 스냅샷이 있으면 오류로 남긴다 — 조용히 비우지 않는다")
    func cacheFailureIsReported() async {
        let harness = Harness()
        harness.store.urls = [URL(fileURLWithPath: "/tmp/vm-cache-missing.json")]
        harness.store.loadFails = true

        harness.model.loadSnapshots()

        #expect(await waitUntil { harness.model.lastError != nil })
        #expect(harness.model.snapshotCache.isEmpty)
    }

    @Test("이미 캐시된 스냅샷은 다시 읽지 않는다")
    func cachedEntriesAreNotReloaded() async {
        let harness = Harness()
        let url = harness.preview()          // selectSnapshot이 캐시에 넣지는 않는다
        harness.model.loadSnapshots()
        #expect(await waitUntil { harness.model.snapshotCache[url] != nil })

        harness.store.loadFails = true       // 다시 읽으면 실패할 상태로 바꾼다
        harness.model.lastError = nil
        harness.model.loadSnapshots()
        _ = await waitUntil({ false }, yields: 20)

        #expect(harness.model.lastError == nil)
    }
}

@MainActor
@Suite("RestoreViewModel — 현재 워크스페이스 저장")
struct RestoreViewModelSaveTests {

    @Test("저장하면 캡처 후 목록을 다시 읽고 idle로 돌아온다")
    func saveCompletesAndReturnsToIdle() async {
        let harness = Harness()
        harness.store.urls = [URL(fileURLWithPath: "/tmp/vm-save.json")]

        harness.model.saveCurrentWorkspace(title: "작업 세트", tags: ["work"])

        #expect(await waitUntil { harness.model.canSave })
        #expect(harness.store.captureCount == 1)
        #expect(harness.model.snapshotURLs.count == 1)
    }

    @Test("저장에 실패해도 단계는 idle로 되돌리고 오류를 남긴다")
    func saveFailureStillReturnsToIdle() async {
        let harness = Harness()
        harness.store.saveFails = true

        harness.model.saveCurrentWorkspace()

        #expect(await waitUntil { harness.model.lastError != nil })
        #expect(await waitUntil { harness.model.canSave })
    }

    @Test("idle이 아니면 저장하지 않는다 — 미리보기 중 캡처는 엉뚱한 상태를 남긴다")
    func saveIsBlockedOutsideIdle() async {
        let harness = Harness()
        harness.preview()

        harness.model.saveCurrentWorkspace()
        _ = await waitUntil({ false }, yields: 20)

        #expect(harness.store.captureCount == 0)
    }
}

@MainActor
@Suite("RestoreViewModel — 잠든 디스플레이 자동 깨우기")
struct RestoreViewModelAutoWakeTests {

    private func abortHarness(hasInactive: Bool) -> Harness {
        let harness = Harness()
        harness.topology.result = .abort(reason: .requiredDisplayMissing(DisplaySignature(rawID: 7)))
        harness.displays.hasInactiveMatch = hasInactive
        harness.displays.wakeResult = [7]
        return harness
    }

    @Test("토폴로지가 abort이고 깨울 대상이 있으면 깨우기를 시도한다")
    func wakesWhenInactiveMatchExists() async {
        let harness = abortHarness(hasInactive: true)
        harness.preview()

        #expect(await waitUntil { harness.displays.wakeCount == 1 })
        // 깨우기가 끝나면 진행 표시는 다시 내려간다.
        #expect(await waitUntil { harness.model.isWakingDisplays == false })
    }

    @Test("깨울 대상이 없으면 시도하지 않는다")
    func doesNotWakeWithoutInactiveMatch() async {
        let harness = abortHarness(hasInactive: false)
        harness.preview()

        _ = await waitUntil({ false }, yields: 30)
        #expect(harness.displays.wakeCount == 0)
        #expect(harness.model.isWakingDisplays == false)
    }

    @Test("깨운 뒤 토폴로지를 다시 평가한다 — 켜진 화면으로 판단이 바뀔 수 있다")
    func reevaluatesAfterWake() async {
        let harness = abortHarness(hasInactive: true)
        harness.preview()
        let afterSelect = harness.topology.evaluateCount

        #expect(await waitUntil { harness.topology.evaluateCount > afterSelect })
    }

    @Test("토폴로지가 정상이면 깨우기 경로에 들어가지 않는다")
    func healthyTopologySkipsWake() async {
        let harness = Harness()
        harness.displays.hasInactiveMatch = true
        harness.preview()

        _ = await waitUntil({ false }, yields: 30)
        #expect(harness.displays.wakeCount == 0)
    }
}

@MainActor
@Suite("RestoreViewModel — 준비 → 실행 흐름")
struct RestoreViewModelRestoreFlowTests {

    @Test("복원을 시작하면 준비 단계를 거쳐 실행으로 간다")
    func startRestoreRunsPreparation() async {
        let harness = Harness()
        harness.preview(apps: [window("a")])

        harness.model.startRestore()

        #expect(await waitUntil { harness.preparer.prepareCount == 1 })
        #expect(await waitUntil {
            if case .executing = harness.model.phase { return true }
            if case .completed = harness.model.phase { return true }
            return false
        })
    }

    @Test("준비가 막히면 실행하지 않고 미리보기로 되돌린다")
    func blockedPreparationDoesNotExecute() async {
        let harness = Harness()
        harness.preparer.result = .abort(message: "필수 디스플레이가 없습니다")
        harness.preview(apps: [window("a")])

        harness.model.startRestore()

        #expect(await waitUntil { harness.model.preparationError != nil })
        guard case .previewing = harness.model.phase else {
            Issue.record("previewing으로 돌아와야 합니다")
            return
        }
    }

    @Test("선택 해제한 창은 실행 전에 skipped로 표시된다")
    func deselectedIntentsAreSkippedBeforeExecution() async {
        let harness = Harness()
        harness.preview(apps: [window("a"), window("b")])
        harness.model.toggleIntent(at: 0)

        harness.model.startRestore()

        #expect(await waitUntil {
            if case .completed(let plan) = harness.model.phase {
                return plan.intents[0].status == .skipped
            }
            return false
        })
    }

    @Test("미리보기가 아니면 복원을 시작하지 않는다")
    func startRestoreRequiresPreview() async {
        let harness = Harness()
        harness.model.startRestore()

        _ = await waitUntil({ false }, yields: 20)
        #expect(harness.preparer.prepareCount == 0)
    }

    @Test("최근 워크스페이스 복원도 같은 준비 단계를 거친다")
    func restoreLatestRunsPreparation() async {
        let harness = Harness()
        let url = URL(fileURLWithPath: "/tmp/vm-latest.json")
        harness.store.urls = [url]
        harness.store.snapshots[url] = makeSnapshot(apps: [window("a")])

        harness.model.restoreLatestWorkspace()

        #expect(await waitUntil { harness.preparer.prepareCount == 1 })
    }

    @Test("최근 스냅샷을 읽지 못하면 준비 단계로 넘어가지 않는다")
    func restoreLatestStopsOnLoadFailure() async {
        let harness = Harness()
        harness.store.urls = [URL(fileURLWithPath: "/tmp/vm-latest-broken.json")]
        harness.store.loadFails = true

        harness.model.restoreLatestWorkspace()

        _ = await waitUntil({ false }, yields: 20)
        #expect(harness.preparer.prepareCount == 0)
        #expect(harness.model.lastError != nil)
    }

    @Test("실행이 끝나기 전 취소하면 복원 Task가 정리된다")
    func cancelDuringRestore() async {
        let harness = Harness()
        harness.preview(apps: [window("a")])
        harness.model.startRestore()
        _ = await waitUntil {
            if case .executing = harness.model.phase { return true }
            if case .completed = harness.model.phase { return true }
            return false
        }

        harness.model.cancelRestore()

        #expect(await waitUntil {
            if case .completed = harness.model.phase { return true }
            return false
        })
    }

    @Test("복원 중이 아니면 취소는 아무 일도 하지 않는다")
    func cancelWithoutRestoreIsNoop() {
        let harness = Harness()
        harness.model.cancelRestore()
        #expect(harness.model.canSave)
    }
}

@MainActor
@Suite("RestoreViewModel — 디스플레이 구성 변경 반응")
struct RestoreViewModelDisplayChangeTests {

    @Test("미리보기 중 화면 구성이 바뀌면 토폴로지를 다시 평가한다")
    func previewReevaluatesOnDisplayChange() {
        let harness = Harness()
        harness.preview()
        let before = harness.topology.evaluateCount

        harness.topology.changeHandler?()

        #expect(harness.topology.evaluateCount > before)
    }

    @Test("미리보기가 아닐 때의 화면 변경은 평가를 강제하지 않는다")
    func idleDisplayChangeDoesNotEvaluate() {
        let harness = Harness()
        let before = harness.topology.evaluateCount

        harness.topology.changeHandler?()

        #expect(harness.topology.evaluateCount == before)
    }

    @Test("브라우저 행의 토폴로지 상태는 캐시된 스냅샷에서만 계산한다")
    func topologyStatusRequiresCachedSnapshot() async {
        let harness = Harness()
        let url = URL(fileURLWithPath: "/tmp/vm-topology.json")
        #expect(harness.model.topologyStatus(for: url) == nil)

        harness.store.urls = [url]
        harness.store.snapshots[url] = makeSnapshot()
        harness.model.loadSnapshots()
        #expect(await waitUntil { harness.model.snapshotCache[url] != nil })

        #expect(harness.model.topologyStatus(for: url) != nil)
    }

    @Test("복원 정확도는 완료된 계획과 토폴로지 결과로 매긴다")
    func gradesAccuracy() {
        let harness = Harness()
        harness.preview(apps: [window("a")])
        let plan = RestoreEngine.makePlan(
            from: makeSnapshot(apps: [window("a")]), screens: [], env: stubRestoreEnvironment()
        )
        _ = harness.model.gradeAccuracy(for: plan)   // 등급 값 자체는 RestoreAccuracy의 책임이다
    }

    @Test("화면 기록 권한 확인은 상태만 갱신한다")
    func checksScreenRecording() async {
        let harness = Harness()
        await harness.model.checkScreenRecording()
        // 러너 환경에 따라 값이 달라지므로 크래시 없이 끝나는 것만 확인한다.
        #expect(harness.model.canSave)
    }
}
