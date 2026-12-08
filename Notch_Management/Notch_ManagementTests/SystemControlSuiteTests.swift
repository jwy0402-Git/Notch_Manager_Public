import Foundation
import Testing
@testable import Notch_Management

// SystemControlManager는 실행 중인 모든 앱을 강제 종료하고 시스템을 끈다.
// 감사(2026-07-30) 기준 커버리지 0%였고, 위험 3순위로 지목됐다.
//
// 이 파일의 첫 스위트가 "테스트 모드에서는 아무것도 죽이지 않는다"인 것은
// 순서 문제가 아니다. 이 코드가 테스트에서 실행되기 시작했으므로, 게이트가
// 닫혀 있다는 사실 자체가 나머지 테스트의 전제조건이다.

// MARK: - 페이크

/// 종료 요청을 기록만 하는 앱. 실제로 죽지 않는다.
private final class SpyApplication: TerminableApplication, @unchecked Sendable {
    let bundleIdentifier: String?
    let isTerminated: Bool
    let isProhibited: Bool
    private(set) var terminateCallCount = 0

    init(bundleIdentifier: String?,
         isTerminated: Bool = false,
         isProhibited: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.isTerminated = isTerminated
        self.isProhibited = isProhibited
    }

    @discardableResult
    func forceTerminate() -> Bool {
        terminateCallCount += 1
        return true
    }
}

private struct StubApplicationsProvider: RunningApplicationsProviding {
    let applications: [TerminableApplication]
    func terminableApplications() -> [TerminableApplication] { applications }
}

private final class SpyScriptRunner: SystemScriptRunning, @unchecked Sendable {
    private(set) var executedSources: [String] = []
    var result = true

    @discardableResult
    func run(_ source: String) -> Bool {
        executedSources.append(source)
        return result
    }
}

private struct StubPermissionRequester: AutomationPermissionRequesting {
    let granted: Bool
    func request(completion: @escaping (Bool) -> Void) { completion(granted) }
}

/// 지연을 기다리지 않고 즉시 실행하되, 요청된 지연 값을 기록한다.
private final class ImmediateDelayExecutor: DelayedExecuting, @unchecked Sendable {
    private(set) var requestedDelays: [TimeInterval] = []

    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        requestedDelays.append(seconds)
        work()
    }
}

private func makeManager(
    applications: [TerminableApplication] = [],
    script: SpyScriptRunner = SpyScriptRunner(),
    permissionGranted: Bool = true,
    delay: ImmediateDelayExecutor = ImmediateDelayExecutor(),
    mode: RuntimeMode = .app,
    selfBundleID: String? = "NTS.Notch-Management"
) -> SystemControlManager {
    SystemControlManager(
        apps: StubApplicationsProvider(applications: applications),
        script: script,
        permission: StubPermissionRequester(granted: permissionGranted),
        delay: delay,
        mode: mode,
        selfBundleID: selfBundleID
    )
}

// MARK: - 런타임 모드 게이트

@Suite("SystemControl — 테스트 모드에서는 아무것도 죽이지 않는다")
struct SystemControlModeGateTests {

    /// 이 테스트가 지키는 것: 테스트 스위트를 돌리다가 개발자의 앱이 전멸하지 않는다.
    /// 커버리지 0%였던 이 코드가 테스트에서 실행되기 시작했으므로,
    /// 게이트가 실제로 닫혀 있는지를 가장 먼저 단정한다.
    @Test("unitTest 모드에서 killAllApps는 대상이 있어도 0건", arguments: [RuntimeMode.unitTest, .uiTest])
    func killIsBlockedInTestModes(mode: RuntimeMode) {
        let victims = [
            SpyApplication(bundleIdentifier: "com.apple.Safari"),
            SpyApplication(bundleIdentifier: "com.apple.mail")
        ]
        let manager = makeManager(applications: victims, mode: mode)

        #expect(manager.killAllApps() == 0)
        for victim in victims {
            #expect(victim.terminateCallCount == 0, "\(mode)에서 종료가 시도됐다")
        }
    }

    @Test("unitTest 모드에서는 셧다운 스크립트도 실행되지 않는다")
    func shutdownScriptIsBlockedInTestMode() {
        let script = SpyScriptRunner()
        let manager = makeManager(
            applications: [SpyApplication(bundleIdentifier: "com.apple.Safari")],
            script: script,
            mode: .unitTest
        )

        var reportedError: String?
        manager.killAllAndShutdown { reportedError = $0 }

        #expect(script.executedSources.isEmpty, "테스트 모드에서 osascript가 실행됐다")
        #expect(reportedError == nil, "권한은 허용된 상태이므로 오류 경로는 아니다")
    }

    @Test("app 모드에서만 종료가 실제로 일어난다")
    func killRunsOnlyInAppMode() {
        let victim = SpyApplication(bundleIdentifier: "com.apple.Safari")
        let manager = makeManager(applications: [victim], mode: .app)

        #expect(manager.killAllApps() == 1)
        #expect(victim.terminateCallCount == 1)
    }
}

// MARK: - 종료 대상 선별

@Suite("SystemControl — 종료 대상 선별")
struct TerminationTargetTests {

    @Test("자기 자신은 제외한다 — 먼저 죽으면 남은 앱을 정리할 주체가 없다")
    func excludesSelf() {
        let selfApp = SpyApplication(bundleIdentifier: "NTS.Notch-Management")
        let other   = SpyApplication(bundleIdentifier: "com.apple.Safari")
        let manager = makeManager(applications: [selfApp, other],
                                  selfBundleID: "NTS.Notch-Management")

        #expect(manager.killAllApps() == 1)
        #expect(selfApp.terminateCallCount == 0)
        #expect(other.terminateCallCount == 1)
    }

    @Test("이미 종료된 프로세스에는 신호를 보내지 않는다")
    func excludesTerminated() {
        let dead = SpyApplication(bundleIdentifier: "com.apple.dead", isTerminated: true)
        let live = SpyApplication(bundleIdentifier: "com.apple.live")
        let manager = makeManager(applications: [dead, live])

        #expect(manager.killAllApps() == 1)
        #expect(dead.terminateCallCount == 0)
        #expect(live.terminateCallCount == 1)
    }

    @Test("prohibited 정책 프로세스는 제외한다 — 사용자가 앱으로 인식하지 않는다")
    func excludesProhibited() {
        let daemon = SpyApplication(bundleIdentifier: "com.apple.daemon", isProhibited: true)
        let app    = SpyApplication(bundleIdentifier: "com.apple.Safari")
        let manager = makeManager(applications: [daemon, app])

        #expect(manager.killAllApps() == 1)
        #expect(daemon.terminateCallCount == 0)
    }

    @Test("bundleIdentifier가 없는 프로세스는 종료 대상이다 — 자기 자신일 수 없다")
    func nilBundleIDIsTarget() {
        let anonymous = SpyApplication(bundleIdentifier: nil)
        let manager = makeManager(applications: [anonymous])

        #expect(manager.killAllApps() == 1)
        #expect(anonymous.terminateCallCount == 1)
    }

    @Test("selfBundleID가 nil이면 아무도 자기 자신으로 오인되지 않는다")
    func nilSelfBundleIDExcludesNobody() {
        let apps = [
            SpyApplication(bundleIdentifier: nil),
            SpyApplication(bundleIdentifier: "com.apple.Safari")
        ]
        let manager = makeManager(applications: apps, selfBundleID: nil)

        #expect(manager.killAllApps() == 2)
    }

    @Test("선별은 순수 함수로 직접 검증할 수 있다")
    func pureSelectionIsObservable() {
        let applications: [TerminableApplication] = [
            SpyApplication(bundleIdentifier: "self"),
            SpyApplication(bundleIdentifier: "dead", isTerminated: true),
            SpyApplication(bundleIdentifier: "daemon", isProhibited: true),
            SpyApplication(bundleIdentifier: "keep")
        ]
        let targets = SystemControlManager.terminationTargets(
            from: applications, excluding: "self"
        )

        #expect(targets.count == 1)
        #expect(targets.first?.bundleIdentifier == "keep")
    }

    @Test("빈 목록은 0건으로 끝난다")
    func emptyListTerminatesNothing() {
        #expect(makeManager(applications: []).killAllApps() == 0)
    }
}

// MARK: - 셧다운 시퀀스

@Suite("SystemControl — 셧다운 시퀀스")
struct ShutdownSequenceTests {

    @Test("권한이 거부되면 종료도 셧다운도 하지 않고 안내만 남긴다")
    func deniedPermissionAbortsEverything() {
        let victim = SpyApplication(bundleIdentifier: "com.apple.Safari")
        let script = SpyScriptRunner()
        let delay  = ImmediateDelayExecutor()
        let manager = makeManager(applications: [victim], script: script,
                                  permissionGranted: false, delay: delay)

        var reportedError: String?
        manager.killAllAndShutdown { reportedError = $0 }

        #expect(victim.terminateCallCount == 0, "권한 없이 앱을 죽였다")
        #expect(script.executedSources.isEmpty, "권한 없이 셧다운을 시도했다")
        #expect(delay.requestedDelays.isEmpty, "실패 경로에서 지연이 예약됐다")
        #expect(reportedError == SystemControlManager.permissionDeniedMessage)
    }

    @Test("권한이 있으면 종료 → 유예 → 셧다운 순서로 진행한다")
    func grantedPermissionRunsFullSequence() {
        let victim = SpyApplication(bundleIdentifier: "com.apple.Safari")
        let script = SpyScriptRunner()
        let delay  = ImmediateDelayExecutor()
        let manager = makeManager(applications: [victim], script: script,
                                  permissionGranted: true, delay: delay)

        var reportedError: String?
        manager.killAllAndShutdown { reportedError = $0 }

        #expect(reportedError == nil)
        #expect(victim.terminateCallCount == 1)
        #expect(script.executedSources.count == 1)
        #expect(script.executedSources.first?.contains("shut down") == true)
    }

    /// 2초는 임의의 값이 아니라 forceTerminate가 전파될 유예다.
    /// 0으로 줄이면 종료 중인 앱의 저장 프롬프트가 셧다운 시퀀스와 겹친다.
    @Test("셧다운 전 유예가 예약된다")
    func gracePeriodIsScheduled() {
        let delay = ImmediateDelayExecutor()
        let manager = makeManager(applications: [], delay: delay)

        manager.killAllAndShutdown { _ in }

        #expect(delay.requestedDelays == [SystemControlManager.shutdownGraceSeconds])
        #expect(SystemControlManager.shutdownGraceSeconds > 0)
    }

    @Test("종료할 앱이 없어도 셧다운은 진행한다")
    func shutdownProceedsWithNoApps() {
        let script = SpyScriptRunner()
        let manager = makeManager(applications: [], script: script)

        manager.killAllAndShutdown { _ in }

        #expect(script.executedSources.count == 1)
    }

    @Test("셧다운 스크립트가 실패해도 크래시하지 않는다")
    func failingShutdownScriptIsTolerated() {
        let script = SpyScriptRunner()
        script.result = false
        let manager = makeManager(applications: [], script: script)

        manager.killAllAndShutdown { _ in }

        #expect(script.executedSources.count == 1)
    }
}

// MARK: - 권한 요청 경로

@Suite("SystemControl — 자동화 권한 요청")
struct AutomationPermissionTests {

    @Test("테스트 모드에서는 권한 요청이 osascript를 실행하지 않고 거부로 끝난다")
    func permissionRequestBlockedInTestMode() async {
        let script = SpyScriptRunner()
        let requester = SystemEventsPermissionRequester(script: script, mode: .unitTest)

        let granted: Bool = await withCheckedContinuation { continuation in
            requester.request { continuation.resume(returning: $0) }
        }

        #expect(granted == false)
        #expect(script.executedSources.isEmpty, "테스트 모드에서 osascript가 실행됐다")
    }

    @Test("주입된 권한 응답이 그대로 전달된다", arguments: [true, false])
    func injectedPermissionIsForwarded(granted: Bool) {
        let manager = makeManager(permissionGranted: granted)

        var received: Bool?
        manager.requestAutomationPermission { received = $0 }

        #expect(received == granted)
    }
}
