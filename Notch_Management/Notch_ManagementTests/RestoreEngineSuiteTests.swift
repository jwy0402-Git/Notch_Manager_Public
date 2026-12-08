import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// RestoreEngine.execute는 스냅샷 하나를 되살리려고 앱을 띄우고, 창을 기다리고,
// 창을 고르고, 사용자의 화면 위에서 그것들을 움직인다. 감사(2026-07-30) 기준
// 커버리지 29.11%였고, 검증되지 않은 쪽이 하필 실행 경로 전체였다.
//
// 여기서 검증하는 것은 부작용이 아니라 순서와 판정이다. 그것이 틀리면 복원이
// 절반만 된 채 멈추고, 사용자의 작업 환경은 스냅샷도 원래 상태도 아닌 중간 상태로
// 남는다 — 되돌릴 방법이 없다.

// MARK: - 페이크

private func element(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }

private final class FakeWindowPositioning: WindowPositioning, @unchecked Sendable {

    var granted = true
    var moveResult = WindowPositioningService.WindowMoveResult(
        ok: true, validated: true, actualFrame: nil
    )
    var minimizeSucceeds = true
    var minimizedElements: Set<pid_t> = []

    private(set) var movedFrames: [CGRect] = []
    private(set) var minimizeWrites: [Bool] = []

    func isAccessibilityGranted() -> Bool { granted }

    func isWindowMinimized(_ element: AXUIElement) -> Bool {
        minimizedElements.contains { CFEqual(AXUIElementCreateApplication($0), element) }
    }

    @discardableResult
    func setMinimized(_ element: AXUIElement, minimized: Bool) -> Bool {
        minimizeWrites.append(minimized)
        return minimizeSucceeds
    }

    func moveWindowValidated(_ element: AXUIElement, to frame: CGRect) async
        -> WindowPositioningService.WindowMoveResult {
        movedFrames.append(frame)
        return moveResult
    }
}

private final class FakeLauncher: AppLaunching, @unchecked Sendable {
    var installed = true
    /// 실행에 실패시킬 bundleID.
    var failing: Set<String> = []
    private(set) var launched: [String] = []

    func isInstalled(bundleID: String) -> Bool { installed }

    func launchIfNeeded(bundleID: String) async -> Bool {
        launched.append(bundleID)
        return !failing.contains(bundleID)
    }
}

private final class FakeReadinessProbe: AppReadinessProbing, @unchecked Sendable {
    /// bundleID별 결과. 없으면 기본값.
    var results: [String: AppReadinessResult] = [:]
    var fallback: AppReadinessResult = .ready(windowCount: 1)
    private(set) var probedBundleIDs: [String] = []
    /// 마지막으로 넘겨받은 config — 앱 단위 목표 창 개수 계산을 확인한다.
    private(set) var lastConfigs: [String: AppReadinessConfig] = [:]

    func waitForWindow(bundleID: String, config: AppReadinessConfig) async -> AppReadinessResult {
        probedBundleIDs.append(bundleID)
        lastConfigs[bundleID] = config
        return results[bundleID] ?? fallback
    }
}

private final class FakeMatcher: WindowMatching, @unchecked Sendable {
    private var remaining: [(element: AXUIElement, chosenIndex: Int, reason: RestoreMatchReason)]
    private(set) var requests: [(title: String?, index: Int)] = []

    init(elements: [pid_t], reason: RestoreMatchReason = .exactTitleNonMinimized) {
        remaining = elements.enumerated().map {
            (element: element($0.element), chosenIndex: $0.offset, reason: reason)
        }
    }

    func nextMatch(preferring title: String?, atIndex index: Int)
        -> (element: AXUIElement, chosenIndex: Int, reason: RestoreMatchReason)? {
        requests.append((title, index))
        return remaining.isEmpty ? nil : remaining.removeFirst()
    }
}

private final class FakeAlert: AccessibilityAlerting, @unchecked Sendable {
    private(set) var presentedCount = 0
    func presentAccessibilityRequired() async { presentedCount += 1 }
}

private struct Fakes {
    let windows = FakeWindowPositioning()
    let launcher = FakeLauncher()
    let readiness = FakeReadinessProbe()
    let alerts = FakeAlert()
    var matchers: [String: FakeMatcher] = [:]
    /// 세션 생성 자체를 실패시킬 bundleID — 창을 못 찾는 상황.
    var matcherlessBundleIDs: Set<String> = []

    func environment() -> RestoreEnvironment {
        RestoreEnvironment(
            windows: windows, launcher: launcher, readiness: readiness, alerts: alerts,
            makeMatcher: { bundleID in
                matcherlessBundleIDs.contains(bundleID) ? nil : matchers[bundleID]
            }
        )
    }
}

private func intent(
    _ bundleID: String,
    title: String? = nil,
    index: Int = 0,
    minimized: Bool = false,
    status: RestoreIntentStatus = .pending
) -> RestoreIntent {
    var value = RestoreIntent(
        bundleID: bundleID, appName: bundleID, targetFrame: .init(x: 0, y: 0, width: 10, height: 10),
        windowTitle: title, isMinimized: minimized, windowIndex: index
    )
    value.status = status
    return value
}

private func plan(_ intents: [RestoreIntent]) -> RestorePlan {
    var value = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: intents)
    value.recomputeWindowCounts()
    return value
}

/// 폴링 없이 즉시 끝나는 설정. 실제 대기 값은 이 테스트의 관심사가 아니다.
private let fastConfig = AppReadinessConfig(
    launchTimeoutSeconds: 0, windowPollIntervalSeconds: 0, maxWindowPollingAttempts: 0,
    minWindowCount: 1, targetWindowCount: 1, maxTotalTimeouts: 2
)

// MARK: - 권한 게이트

@Suite("RestoreEngine — 권한이 없으면 아무것도 건드리지 않는다")
struct RestoreAccessibilityGateTests {

    @Test("권한이 없으면 앱을 띄우지도, 창을 옮기지도 않는다")
    func deniedTouchesNothing() async {
        var fakes = Fakes()
        fakes.windows.granted = false
        fakes.matchers = ["a": FakeMatcher(elements: [101])]

        let result = await RestoreEngine.execute(
            plan([intent("a")]), config: fastConfig, env: fakes.environment()
        )

        #expect(fakes.launcher.launched.isEmpty)
        #expect(fakes.windows.movedFrames.isEmpty)
        #expect(result.abortReason == .accessibilityDenied)
    }

    @Test("권한이 없으면 모든 pending intent가 accessibilityDenied로 표시된다")
    func deniedMarksEveryPendingIntent() async {
        var fakes = Fakes()
        fakes.windows.granted = false

        let result = await RestoreEngine.execute(
            plan([intent("a"), intent("b"), intent("c", status: .skipped)]),
            config: fastConfig, env: fakes.environment()
        )

        #expect(result.intents[0].status == .accessibilityDenied)
        #expect(result.intents[1].status == .accessibilityDenied)
        #expect(result.intents[2].status == .skipped)   // 선택 해제는 그대로 둔다
    }

    @Test("권한 안내는 정확히 한 번 띄운다 — intent마다 반복하지 않는다")
    func deniedAlertsOnce() async {
        var fakes = Fakes()
        fakes.windows.granted = false

        _ = await RestoreEngine.execute(
            plan([intent("a"), intent("b")]), config: fastConfig, env: fakes.environment()
        )
        #expect(fakes.alerts.presentedCount == 1)
    }
}

// MARK: - 실행 순서

@Suite("RestoreEngine — 순서와 진행 보고")
struct RestoreSequencingTests {

    @Test("창을 intent의 resolvedFrame으로 옮긴다")
    func movesToResolvedFrame() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]
        var value = intent("a")
        value.resolvedFrame = .init(x: 5, y: 6, width: 700, height: 800)

        let result = await RestoreEngine.execute(
            plan([value]), config: fastConfig, env: fakes.environment()
        )

        #expect(fakes.windows.movedFrames == [CGRect(x: 5, y: 6, width: 700, height: 800)])
        #expect(result.intents[0].status == .succeeded)
        #expect(result.intents[0].windowFound == true)
    }

    @Test("앱 실행에 실패하면 그 intent만 실패하고 나머지는 계속된다")
    func launchFailureIsPerIntent() async {
        var fakes = Fakes()
        fakes.launcher.failing = ["broken"]
        fakes.matchers = ["ok": FakeMatcher(elements: [102])]

        let result = await RestoreEngine.execute(
            plan([intent("broken"), intent("ok")]), config: fastConfig, env: fakes.environment()
        )

        #expect(result.intents[0].status == .failed(.appLaunchFailed))
        #expect(result.intents[1].status == .succeeded)
    }

    @Test("창 준비 대기는 앱 단위로 한 번만 한다 — 창마다 반복하면 예산이 말라버린다")
    func readinessIsProbedOncePerApp() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101, 102, 103])]

        _ = await RestoreEngine.execute(
            plan([intent("a", index: 0), intent("a", index: 1), intent("a", index: 2)]),
            config: fastConfig, env: fakes.environment()
        )

        #expect(fakes.readiness.probedBundleIDs == ["a"])
    }

    @Test("앱 단위 목표 창 개수는 그 앱의 intent 수로 잡는다")
    func targetWindowCountComesFromPlan() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101, 102])]

        _ = await RestoreEngine.execute(
            plan([intent("a", index: 0), intent("a", index: 1)]),
            config: fastConfig, env: fakes.environment()
        )

        #expect(fakes.readiness.lastConfigs["a"]?.targetWindowCount == 2)
        // 하드 게이트는 항상 1이다 — 앱은 저장 당시 창 개수를 스스로 복구하지 않는다.
        #expect(fakes.readiness.lastConfigs["a"]?.minWindowCount == 1)
    }

    @Test("진행률은 시작과 각 intent 완료마다 보고된다")
    func reportsProgress() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101, 102])]
        var seen: [RestoreExecutionProgress] = []

        _ = await RestoreEngine.execute(
            plan([intent("a", index: 0), intent("a", index: 1)]),
            config: fastConfig, env: fakes.environment()
        ) { seen.append($0) }

        #expect(seen.isEmpty == false)
        #expect(seen.last?.totalCount == 2)
        #expect(seen.last?.completedCount == 2)
    }

    @Test("선택 해제된 intent는 실행 대상이 아니다")
    func skippedIntentsAreNotExecuted() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]

        _ = await RestoreEngine.execute(
            plan([intent("a", status: .skipped), intent("a")]),
            config: fastConfig, env: fakes.environment()
        )

        #expect(fakes.launcher.launched == ["a"])   // pending 하나만
    }
}

// MARK: - 실패 처리

@Suite("RestoreEngine — 실패를 어떤 상태로 남기는가")
struct RestoreFailureTests {

    @Test("창을 못 찾으면 windowNotFound — 엉뚱한 창을 옮기지 않는다")
    func noMatchLeavesWindowNotFound() async {
        var fakes = Fakes()
        fakes.matcherlessBundleIDs = ["a"]

        let result = await RestoreEngine.execute(
            plan([intent("a")]), config: fastConfig, env: fakes.environment()
        )

        #expect(result.intents[0].status == .windowNotFound)
        #expect(fakes.windows.movedFrames.isEmpty)
    }

    @Test("매칭 세션이 소진되면 남은 intent는 windowNotFound")
    func exhaustedMatcherLeavesWindowNotFound() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]   // 창 1개, intent 2개

        let result = await RestoreEngine.execute(
            plan([intent("a", index: 0), intent("a", index: 1)]),
            config: fastConfig, env: fakes.environment()
        )

        #expect(result.intents[0].status == .succeeded)
        #expect(result.intents[1].status == .windowNotFound)
    }

    @Test("위치 적용이 검증에 실패하면 positioningFailed")
    func failedValidationIsPositioningFailed() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]
        fakes.windows.moveResult = .init(ok: false, validated: true, actualFrame: nil)

        let result = await RestoreEngine.execute(
            plan([intent("a")]), config: fastConfig, env: fakes.environment()
        )
        #expect(result.intents[0].status == .failed(.positioningFailed))
    }

    @Test("최소화된 창은 먼저 해제하고 옮긴다 — 최소화 상태에서는 위치 쓰기가 무시된다")
    func unminimizesBeforeMoving() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]
        fakes.windows.minimizedElements = [101]

        _ = await RestoreEngine.execute(
            plan([intent("a")]), config: fastConfig, env: fakes.environment()
        )
        #expect(fakes.windows.minimizeWrites.first == false)
    }

    @Test("스냅샷 당시 최소화였다면 옮긴 뒤 다시 최소화한다")
    func reminimizesWhenSnapshotWasMinimized() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]

        let result = await RestoreEngine.execute(
            plan([intent("a", minimized: true)]), config: fastConfig, env: fakes.environment()
        )
        #expect(fakes.windows.minimizeWrites.last == true)
        #expect(result.intents[0].status == .succeeded)
    }

    @Test("재최소화를 앱이 거부하면 minimizedUnresolvable — 위치는 맞췄으므로 실패가 아니다")
    func rejectedReminimizeIsItsOwnStatus() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101])]
        fakes.windows.minimizeSucceeds = false

        let result = await RestoreEngine.execute(
            plan([intent("a", minimized: true)]), config: fastConfig, env: fakes.environment()
        )
        #expect(result.intents[0].status == .minimizedUnresolvable)
    }

    @Test("실행 중 권한이 사라지면 즉시 중단하고 나머지를 skip한다")
    func midRunAccessibilityDenialAborts() async {
        var fakes = Fakes()
        fakes.readiness.results = ["a": .accessibilityDenied]
        fakes.matchers = ["b": FakeMatcher(elements: [102])]

        let result = await RestoreEngine.execute(
            plan([intent("a"), intent("b")]), config: fastConfig, env: fakes.environment()
        )

        #expect(result.intents[0].status == .accessibilityDenied)
        #expect(result.intents[1].status == .skipped)
        #expect(result.abortReason == .accessibilityDenied)
    }
}

// MARK: - 타임아웃 예산

@Suite("RestoreEngine — 타임아웃 예산은 앱 단위로 센다")
struct RestoreTimeoutBudgetTests {

    @Test("타임아웃된 앱의 intent는 windowNotCreated로 남는다")
    func timedOutAppIsWindowNotCreated() async {
        var fakes = Fakes()
        fakes.readiness.results = ["a": .timedOut]

        let result = await RestoreEngine.execute(
            plan([intent("a")]), config: fastConfig, env: fakes.environment()
        )
        #expect(result.intents[0].status == .windowNotCreated)
    }

    @Test("한 앱이 창 여러 개로 타임아웃해도 예산은 1만 쓴다 — 다중 창 앱 회귀 방지")
    func multiWindowAppConsumesOneBudget() async {
        var fakes = Fakes()
        fakes.readiness.results = ["slow": .timedOut]
        fakes.matchers = ["ok": FakeMatcher(elements: [102])]
        // maxTotalTimeouts=2. 창 단위로 셌다면 slow 3창이 예산을 태워 ok가 skip된다.
        let config = AppReadinessConfig(
            launchTimeoutSeconds: 0, windowPollIntervalSeconds: 0, maxWindowPollingAttempts: 0,
            minWindowCount: 1, targetWindowCount: 1, maxTotalTimeouts: 2
        )

        let result = await RestoreEngine.execute(
            plan([intent("slow", index: 0), intent("slow", index: 1),
                  intent("slow", index: 2), intent("ok")]),
            config: config, env: fakes.environment()
        )

        #expect(result.intents[3].status == .succeeded)
        #expect(result.abortReason == nil)
    }

    @Test("서로 다른 앱이 상한만큼 타임아웃하면 남은 복원을 중단한다")
    func distinctAppTimeoutsExhaustBudget() async {
        var fakes = Fakes()
        fakes.readiness.results = ["x": .timedOut, "y": .timedOut]
        let config = AppReadinessConfig(
            launchTimeoutSeconds: 0, windowPollIntervalSeconds: 0, maxWindowPollingAttempts: 0,
            minWindowCount: 1, targetWindowCount: 1, maxTotalTimeouts: 2
        )

        let result = await RestoreEngine.execute(
            plan([intent("x"), intent("y"), intent("z")]),
            config: config, env: fakes.environment()
        )

        #expect(result.intents[2].status == .skipped)
        #expect(result.abortReason == .consecutiveTimeouts(count: 2))
    }

    @Test("예산 소진량은 앱 단위 집합 크기다", arguments: [
        ([], 0), (["a"], 1), (["a", "a", "a"], 1), (["a", "b"], 2)
    ] as [([String], Int)])
    func budgetCountsDistinctApps(bundleIDs: [String], expected: Int) {
        #expect(RestoreEngine.timeoutBudgetConsumed(byTimedOutBundleIDs: bundleIDs) == expected)
    }
}

// MARK: - 취소

@Suite("RestoreEngine — 취소")
struct RestoreCancellationTests {

    @Test("취소하면 잔여 intent가 userInterrupted로 남는다")
    func cancellationMarksRemaining() async {
        var fakes = Fakes()
        fakes.matchers = ["a": FakeMatcher(elements: [101, 102])]

        let task = Task {
            await RestoreEngine.execute(
                plan([intent("a", index: 0), intent("a", index: 1)]),
                config: fastConfig, env: fakes.environment()
            )
        }
        task.cancel()
        let result = await task.value

        #expect(result.abortReason == .userCancelled)
        #expect(result.intents.allSatisfy { $0.status == .userInterrupted })
    }

    @Test("markRemainingInterrupted는 pending만 바꾼다 — 이미 끝난 것은 건드리지 않는다")
    func interruptOnlyTouchesPending() {
        let source = plan([
            intent("a", status: .succeeded),
            intent("b"),
            intent("c", status: .skipped)
        ])
        let marked = RestoreEngine.markRemainingInterrupted(source, from: 0)

        #expect(marked.intents[0].status == .succeeded)
        #expect(marked.intents[1].status == .userInterrupted)
        #expect(marked.intents[2].status == .skipped)
    }
}

// MARK: - 계획

@Suite("RestoreEngine — 계획 단계의 설치 여부 판정")
struct RestorePlanningTests {

    @Test("설치되지 않은 앱은 appNotInstalled로 표시된다")
    func uninstalledAppIsMarked() {
        var fakes = Fakes()
        fakes.launcher.installed = false
        let snapshot = WorkspaceSnapshot(
            id: UUID(), timestamp: Date(),
            apps: [AppWindowSnapshot(
                bundleID: "com.absent.app", appName: "Absent",
                windowFrame: .init(x: 0, y: 0, width: 800, height: 600),
                displayIdentifier: "1"
            )]
        )

        let result = RestoreEngine.makePlan(from: snapshot, screens: [], env: fakes.environment())
        #expect(result.intents.first?.status == .appNotInstalled)
    }

    @Test("설치된 앱은 pending으로 남는다")
    func installedAppStaysPending() {
        let fakes = Fakes()
        let snapshot = WorkspaceSnapshot(
            id: UUID(), timestamp: Date(),
            apps: [AppWindowSnapshot(
                bundleID: "com.present.app", appName: "Present",
                windowFrame: .init(x: 0, y: 0, width: 800, height: 600),
                displayIdentifier: "1"
            )]
        )

        let result = RestoreEngine.makePlan(from: snapshot, screens: [], env: fakes.environment())
        #expect(result.intents.first?.status == .pending)
    }
}
