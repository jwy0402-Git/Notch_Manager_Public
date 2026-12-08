import Foundation
import Testing

// MARK: - Phase 2-A · 호스트 프리 보장

/// 이 타깃이 **호스트 앱 없이** 실행된다는 사실 자체를 회귀 테스트로 고정한다.
///
/// # 왜 필요한가
/// 호스팅 테스트 타깃은 `TEST_HOST`로 `Notch_Management.app` 실행 파일을 로드하고
/// `NSApplicationMain`을 돌린다. 즉 `AppDelegate.applicationDidFinishLaunching`이
/// 실행되고, 패널·전역 모니터·컴패니언 프로세스 기동 경로가 전부 깨어난다.
/// `LaunchPolicy` 게이트로 부작용을 막고는 있지만, 게이트가 하나라도 빠지면
/// 테스트가 실제 시스템을 건드린다.
///
/// 이 타깃은 `TEST_HOST`/`BUNDLE_LOADER`를 설정하지 않는다. 검증 대상은
/// `Notch_ManagementCore/`의 소스가 테스트 번들에 직접 컴파일된 것이므로
/// 앱 코드가 애초에 프로세스에 존재하지 않는다. 아래 테스트는 그 조건이
/// 실수로 되돌아가는 것을 막는다.
@Suite("비호스팅 타깃 — 앱 호스트가 로드되지 않는다")
struct HostFreeRuntimeTests {

    private static let appBundleIdentifier = "NTS.Notch-Management"
    private static let appExecutableName = "Notch_Management"

    @Test("메인 번들이 호스트 앱이 아니다")
    func mainBundleIsNotTheApp() {
        #expect(Bundle.main.bundleIdentifier != Self.appBundleIdentifier,
                "TEST_HOST가 다시 설정되면 이 테스트가 깨진다")
    }

    @Test("프로세스 실행 파일이 앱 바이너리가 아니다")
    func processIsNotTheApp() {
        let executable = Bundle.main.executableURL?.lastPathComponent
        #expect(executable != Self.appExecutableName)
        #expect(ProcessInfo.processInfo.processName != Self.appExecutableName)
    }

    @Test("앱 모듈 클래스가 프로세스에 존재하지 않는다 — AppDelegate가 실행될 수 없다")
    func appModuleIsNotLinked() {
        #expect(NSClassFromString("Notch_Management.AppDelegate") == nil,
                "앱 모듈이 로드됐다면 NSApplicationMain 경로가 살아 있다는 뜻이다")
        #expect(NSClassFromString("Notch_Management.NotchWindowController") == nil)
    }

    @Test("그럼에도 unitTest 모드로 판정된다 — 부작용 기본 차단")
    func stillDetectedAsUnitTest() {
        #expect(NSClassFromString("XCTestCase") != nil, "테스트 런타임은 로드돼 있어야 한다")
        #expect(LaunchPolicy.current == .unitTest)
    }

    @Test("unitTest 모드에서는 어떤 시스템 부작용도 허용되지 않는다")
    func noSideEffectsAllowed() {
        let allowed = [
            LaunchPolicy.allowsPanel(),
            LaunchPolicy.allowsGlobalEventMonitors(),
            LaunchPolicy.allowsGlobalHotkeys(),
            LaunchPolicy.allowsMicrophone(),
            LaunchPolicy.allowsCompanionProcess(),
            LaunchPolicy.allowsApplicationLaunching(),
            LaunchPolicy.allowsSystemControl(),
            LaunchPolicy.allowsWindowMutation(),
            LaunchPolicy.allowsBackgroundPolling(),
            LaunchPolicy.enforcesSingleInstance()
        ]
        #expect(allowed.allSatisfy { $0 == false })
    }
}
