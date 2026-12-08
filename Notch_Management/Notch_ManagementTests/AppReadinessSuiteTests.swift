import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// AppReadinessDetector는 앱이 창을 띄울 때까지 기다린다. 감사(2026-07-30) 기준
// 커버리지 3.92%였고, 검증되지 않은 것은 대기가 아니라 **언제 포기하는가**였다.
//
// 이 판정이 틀리면 다중 창 앱이 영구 타임아웃되고(324e857에서 실제로 겪었다),
// 반대로 창이 준비되기 전에 복원이 시작되면 엉뚱한 창을 옮긴다.
//
// 실제 폴링은 가짜 시계로 대체한다. 대기가 곧 시간 경과여야 마감 판정을
// 결정론적으로 재현할 수 있다.

// MARK: - 페이크

/// 대기할 때마다 시간을 그만큼 앞으로 돌린다. 실제로는 기다리지 않는다.
private final class FakeClock: ReadinessClock, @unchecked Sendable {
    private var current = Date(timeIntervalSince1970: 1_000_000)
    private(set) var sleepCount = 0
    /// 대기가 일어날 때마다 호출된다 — 창이 늘어나는 상황을 재현할 때 쓴다.
    var onSleep: (() -> Void)?

    func now() -> Date { current }

    func sleep(seconds: TimeInterval) async {
        sleepCount += 1
        current = current.addingTimeInterval(seconds)
        onSleep?()
    }
}

private final class ScriptedAXAccessor: AXWindowAccessing, @unchecked Sendable {
    var trusted = true
    /// 창 개수 시나리오. 호출할 때마다 앞에서 하나씩 꺼내고, 소진되면 마지막 값을 유지한다.
    var counts: [Int?] = []
    private var last: Int? = 0
    private(set) var queryCount = 0

    init(counts: [Int?]) { self.counts = counts }

    func isTrusted() -> Bool { trusted }
    @discardableResult func requestTrustWithPrompt() -> Bool { false }

    func windows(forBundleID bundleID: String) -> [AXUIElement]? {
        queryCount += 1
        if !counts.isEmpty { last = counts.removeFirst() }
        guard let count = last else { return nil }   // nil = 앱 미실행
        return (0..<count).map { AXUIElementCreateApplication(pid_t(9000 + $0)) }
    }

    /// 모든 창은 옮길 수 있는 평범한 크기로 본다.
    func frame(of element: AXUIElement) -> CGRect? { CGRect(x: 0, y: 0, width: 800, height: 600) }

    func title(of element: AXUIElement) -> String? { nil }

    /// 데스크탑 캔버스로 취급할 창의 인덱스. Finder는 창을 다 닫아도 캔버스가 남는다.
    var desktopCanvasOffsets: Set<Int> = []

    func subrole(of element: AXUIElement) -> String? {
        for offset in desktopCanvasOffsets
        where CFEqual(AXUIElementCreateApplication(pid_t(9000 + offset)), element) {
            return "AXDesktopWindow"
        }
        return "AXStandardWindow"
    }
    func isMinimized(_ element: AXUIElement) -> Bool { false }
    @discardableResult func setPosition(_ element: AXUIElement, to point: CGPoint) -> Bool { true }
    @discardableResult func setSize(_ element: AXUIElement, to size: CGSize) -> Bool { true }
    @discardableResult func setMinimized(_ element: AXUIElement, _ minimized: Bool) -> Bool { true }
}

private func config(
    launchTimeout: TimeInterval = 8.0,
    interval: TimeInterval = 0.5,
    maxAttempts: Int = 10,
    minWindows: Int = 1,
    targetWindows: Int = 1
) -> AppReadinessConfig {
    AppReadinessConfig(
        launchTimeoutSeconds: launchTimeout,
        windowPollIntervalSeconds: interval,
        maxWindowPollingAttempts: maxAttempts,
        minWindowCount: minWindows,
        targetWindowCount: targetWindows
    )
}

private func wait(
    counts: [Int?],
    config settings: AppReadinessConfig = config(),
    clock: FakeClock = FakeClock()
) async -> (AppReadinessResult, ScriptedAXAccessor, FakeClock) {
    let ax = ScriptedAXAccessor(counts: counts)
    let result = await AppReadinessDetector.waitForWindow(
        bundleID: "com.test.app", config: settings,
        env: AppReadinessEnvironment(ax: ax, clock: clock)
    )
    return (result, ax, clock)
}

// MARK: - 권한

@Suite("AppReadiness — 권한")
struct AppReadinessPermissionTests {

    @Test("권한이 없으면 창을 세지도 않고 즉시 거부로 끝낸다")
    func deniedReturnsImmediately() async {
        let ax = ScriptedAXAccessor(counts: [3])
        ax.trusted = false
        let clock = FakeClock()

        let result = await AppReadinessDetector.waitForWindow(
            bundleID: "com.test.app", config: config(),
            env: AppReadinessEnvironment(ax: ax, clock: clock)
        )

        #expect(result == .accessibilityDenied)
        #expect(ax.queryCount == 0)
        #expect(clock.sleepCount == 0)
    }
}

// MARK: - 하드 게이트

@Suite("AppReadiness — 하드 게이트: 창 1개")
struct AppReadinessGateTests {

    @Test("이미 창이 있으면 기다리지 않는다")
    func readyAppSkipsWaiting() async {
        let (result, _, clock) = await wait(counts: [1])
        #expect(result == .ready(windowCount: 1))
        #expect(clock.sleepCount == 0)
    }

    @Test("창이 늦게 열리면 그때까지 폴링한다")
    func pollsUntilWindowAppears() async {
        let (result, _, clock) = await wait(counts: [0, 0, 1])
        #expect(result == .ready(windowCount: 1))
        #expect(clock.sleepCount == 2)
    }

    @Test("마감까지 창이 하나도 없으면 타임아웃")
    func timesOutWithoutWindows() async {
        let (result, _, clock) = await wait(
            counts: [0], config: config(launchTimeout: 2.0, interval: 0.5)
        )
        #expect(result == .timedOut)
        // 0.5초 간격으로 2초를 소진한 뒤 마감을 넘긴다.
        #expect(clock.sleepCount == 4)
    }

    @Test("앱이 실행 중이 아니어도 창 없음과 같은 결론으로 모인다")
    func notRunningIsTreatedAsNoWindows() async {
        let (result, _, _) = await wait(
            counts: [nil], config: config(launchTimeout: 1.0, interval: 0.5)
        )
        #expect(result == .timedOut)
    }

    @Test("미실행 상태에서 앱이 뜨면 이어서 성공한다")
    func recoversWhenAppLaunchesLate() async {
        let (result, _, _) = await wait(counts: [nil, nil, 2])
        #expect(result == .ready(windowCount: 2))
    }

    @Test("게이트는 1보다 작게 잡을 수 없다", arguments: [0, -5])
    func gateIsClampedToOne(minWindows: Int) async {
        let (result, _, clock) = await wait(counts: [1], config: config(minWindows: minWindows))
        #expect(result == .ready(windowCount: 1))
        #expect(clock.sleepCount == 0)
    }
}

// MARK: - 목표 창 수

@Suite("AppReadiness — 목표 창 수는 실패 조건이 아니다")
struct AppReadinessTargetTests {

    @Test("목표에 도달하면 더 기다리지 않는다")
    func stopsAtTarget() async {
        let (result, _, clock) = await wait(
            counts: [1, 2, 3], config: config(targetWindows: 3)
        )
        #expect(result == .ready(windowCount: 3))
        #expect(clock.sleepCount == 2)
    }

    @Test("창이 더 늘지 않으면 정체로 보고 멈춘다 — 목표 미달도 성공이다")
    func stagnationEndsWaitingWithSuccess() async {
        let (result, _, clock) = await wait(
            counts: [1], config: config(maxAttempts: 10, targetWindows: 5)
        )
        #expect(result == .ready(windowCount: 1))
        #expect(clock.sleepCount == AppReadinessDetector.stagnantPollTolerance)
    }

    @Test("띄엄띄엄 열리는 앱은 정체 한 번을 넘겨도 계속 기다린다")
    func toleratesOneStagnantPoll() async {
        // 1 → (정체) 1 → 2 → 3. 정체 허용치가 2이므로 중간에 멈추지 않는다.
        let (result, _, _) = await wait(
            counts: [1, 1, 2, 3], config: config(targetWindows: 3)
        )
        #expect(result == .ready(windowCount: 3))
    }

    @Test("폴링 횟수 상한에 걸리면 확보된 개수로 끝낸다")
    func attemptLimitEndsWaiting() async {
        // 매번 하나씩 늘지만 상한이 2회다.
        let (result, _, clock) = await wait(
            counts: [1, 2, 3, 4, 5], config: config(maxAttempts: 2, targetWindows: 5)
        )
        #expect(result == .ready(windowCount: 3))
        #expect(clock.sleepCount == 2)
    }

    @Test("목표가 게이트보다 작으면 게이트를 목표로 쓴다")
    func targetIsAtLeastGate() async {
        let (result, _, clock) = await wait(
            counts: [2], config: config(minWindows: 2, targetWindows: 1)
        )
        #expect(result == .ready(windowCount: 2))
        #expect(clock.sleepCount == 0)
    }

    @Test("창이 줄어드는 것도 정체로 센다 — 닫히는 중인 앱을 계속 기다리지 않는다")
    func shrinkingCountsAsStagnant() async {
        let (result, _, clock) = await wait(
            counts: [3, 2, 1], config: config(minWindows: 1, targetWindows: 9)
        )
        #expect(result == .ready(windowCount: 3))
        #expect(clock.sleepCount == AppReadinessDetector.stagnantPollTolerance)
    }
}

// MARK: - 취소

@Suite("AppReadiness — 취소")
struct AppReadinessCancellationTests {

    @Test("게이트 대기 중 취소되면 타임아웃으로 끝낸다")
    func cancellationDuringGateEndsWait() async {
        let ax = ScriptedAXAccessor(counts: [0])
        let clock = FakeClock()

        let task = Task {
            await AppReadinessDetector.waitForWindow(
                bundleID: "com.test.app",
                config: config(launchTimeout: 600, interval: 0.1),
                env: AppReadinessEnvironment(ax: ax, clock: clock)
            )
        }
        task.cancel()

        #expect(await task.value == .timedOut)
    }

    @Test("목표 대기 중 취소되면 확보된 개수로 성공 처리한다")
    func cancellationDuringTargetKeepsWhatWeHave() async {
        let ax = ScriptedAXAccessor(counts: [2])
        let clock = FakeClock()

        let task = Task {
            await AppReadinessDetector.waitForWindow(
                bundleID: "com.test.app",
                config: config(maxAttempts: 100, targetWindows: 50),
                env: AppReadinessEnvironment(ax: ax, clock: clock)
            )
        }
        task.cancel()

        #expect(await task.value == .ready(windowCount: 2))
    }
}

// MARK: - 설정 기본값

@Suite("AppReadiness — 기본 설정")
struct AppReadinessConfigTests {

    @Test("기본 설정의 하드 게이트는 1이다 — 이보다 크면 다중 창 앱이 영구 타임아웃한다")
    func defaultGateIsOne() {
        #expect(AppReadinessConfig.default.minWindowCount == 1)
        #expect(AppReadinessConfig.default.targetWindowCount == 1)
    }

    @Test("기본 설정은 콜드 런치가 느린 앱을 감당할 만큼 기다린다")
    func defaultTimeoutIsGenerous() {
        #expect(AppReadinessConfig.default.launchTimeoutSeconds >= 5)
        #expect(AppReadinessConfig.default.windowPollIntervalSeconds > 0)
    }
}

// MARK: - 데스크탑 캔버스

@Suite("AppReadiness — 데스크탑 캔버스는 창으로 세지 않는다")
struct AppReadinessDesktopCanvasTests {

    // 회귀(2026-08-04, 런타임 검증): Finder는 창을 모두 닫아도 데스크탑 캔버스가
    // AX 창 목록에 남는다. 그것을 세면 창이 하나도 없는데 준비 완료로 오판하고,
    // 이어지는 매칭이 캔버스를 옮기려 든다.

    @Test("캔버스만 남았으면 창이 없는 것으로 본다")
    func canvasOnlyIsNotReady() async {
        let ax = ScriptedAXAccessor(counts: [1])
        ax.desktopCanvasOffsets = [0]

        let result = await AppReadinessDetector.waitForWindow(
            bundleID: "com.apple.finder",
            config: config(launchTimeout: 1.0, interval: 0.5),
            env: AppReadinessEnvironment(ax: ax, clock: FakeClock())
        )

        #expect(result == .timedOut)
    }

    @Test("진짜 창과 캔버스가 섞여 있으면 진짜 창만 센다")
    func canvasIsExcludedFromCount() async {
        let ax = ScriptedAXAccessor(counts: [4])   // 창 3 + 캔버스 1
        ax.desktopCanvasOffsets = [3]

        let result = await AppReadinessDetector.waitForWindow(
            bundleID: "com.apple.finder",
            config: config(targetWindows: 3),
            env: AppReadinessEnvironment(ax: ax, clock: FakeClock())
        )

        #expect(result == .ready(windowCount: 3))
    }
}
