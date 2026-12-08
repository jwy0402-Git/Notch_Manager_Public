import Foundation
import Testing

// 이 파일은 **비호스팅 타깃**(Notch_ManagementCoreTests)에 속한다.
// 호스트 앱이 실행되지 않으므로, 판정 로직 자체를 부작용 없이 검증한다.

// MARK: - Phase 1-B · 부작용 기동 단일 소유자

@Suite("LaunchPolicy — RuntimeMode 판정")
struct LaunchPolicyModeTests {

    @Test("환경 변수도 XCTest 런타임도 없으면 일반 앱")
    func plainAppMode() {
        #expect(LaunchPolicy.mode(environment: [:], isXCTestRuntimeLoaded: false) == .app)
    }

    @Test("XCTest 런타임이 로드되면 unitTest — 호스팅 테스트에서도 감지된다")
    func hostedTestDetectedByRuntime() {
        #expect(LaunchPolicy.mode(environment: [:], isXCTestRuntimeLoaded: true) == .unitTest)
    }

    @Test("XCTest 환경 키가 있으면 unitTest", arguments: [
        "XCTestConfigurationFilePath",
        "XCTestBundlePath",
        "XCTestSessionIdentifier",
        "XCInjectBundleInto"
    ])
    func testEnvironmentKeysDetected(key: String) {
        #expect(LaunchPolicy.mode(environment: [key: "x"], isXCTestRuntimeLoaded: false) == .unitTest)
    }

    @Test("NOTCH_UI_TESTING은 uiTest — XCTest 런타임보다 우선한다")
    func uiTestTakesPrecedence() {
        let mode = LaunchPolicy.mode(
            environment: ["NOTCH_UI_TESTING": "1"],
            isXCTestRuntimeLoaded: true
        )
        #expect(mode == .uiTest)
    }

    @Test("현재 테스트 프로세스는 unitTest 또는 uiTest로 판정된다")
    func currentProcessIsTestMode() {
        #expect(LaunchPolicy.current != .app, "테스트 실행 중에는 절대 .app이 아니어야 한다")
    }
}

@Suite("LaunchPolicy — 모드별 부작용 허용 규칙")
struct LaunchPolicyPermissionTests {

    @Test("unitTest는 모든 시스템 부작용을 차단한다")
    func unitTestBlocksEverything() {
        let m = RuntimeMode.unitTest
        #expect(!LaunchPolicy.allowsPanel(m))
        #expect(!LaunchPolicy.allowsGlobalEventMonitors(m))
        #expect(!LaunchPolicy.allowsGlobalHotkeys(m))
        #expect(!LaunchPolicy.allowsMicrophone(m))
        #expect(!LaunchPolicy.allowsCompanionProcess(m))
        #expect(!LaunchPolicy.allowsApplicationLaunching(m))
        #expect(!LaunchPolicy.allowsSystemControl(m))
        #expect(!LaunchPolicy.allowsWindowMutation(m))
        #expect(!LaunchPolicy.allowsBackgroundPolling(m))
        #expect(!LaunchPolicy.enforcesSingleInstance(m))
        #expect(!LaunchPolicy.allowsLocalNetwork(m), "테스트 호스트는 LAN 포트를 열지 않는다")
    }

    @Test("uiTest는 패널은 허용하되 파괴적 부작용은 차단한다")
    func uiTestAllowsPanelOnly() {
        let m = RuntimeMode.uiTest
        #expect(LaunchPolicy.allowsPanel(m), "UI 테스트는 화면이 있어야 한다")
        #expect(!LaunchPolicy.allowsMicrophone(m))
        #expect(!LaunchPolicy.allowsApplicationLaunching(m))
        #expect(!LaunchPolicy.allowsSystemControl(m))
        #expect(!LaunchPolicy.allowsWindowMutation(m))
        #expect(!LaunchPolicy.allowsCompanionProcess(m))
        #expect(!LaunchPolicy.enforcesSingleInstance(m), "테스트 중 호스트 앱 중복 실행 허용")
        #expect(!LaunchPolicy.allowsLocalNetwork(m))
    }

    @Test("app 모드에서는 모든 부작용이 허용된다")
    func appAllowsEverything() {
        let m = RuntimeMode.app
        #expect(LaunchPolicy.allowsPanel(m))
        #expect(LaunchPolicy.allowsGlobalEventMonitors(m))
        #expect(LaunchPolicy.allowsGlobalHotkeys(m))
        #expect(LaunchPolicy.allowsMicrophone(m))
        #expect(LaunchPolicy.allowsCompanionProcess(m))
        #expect(LaunchPolicy.allowsApplicationLaunching(m))
        #expect(LaunchPolicy.allowsSystemControl(m))
        #expect(LaunchPolicy.allowsWindowMutation(m))
        #expect(LaunchPolicy.allowsBackgroundPolling(m))
        #expect(LaunchPolicy.enforcesSingleInstance(m))
        #expect(LaunchPolicy.allowsLocalNetwork(m))
    }

    @Test("SingleInstancePolicy는 LaunchPolicy와 동일하게 판정한다 — 규칙 이중화 방지")
    func singleInstanceDelegatesToLaunchPolicy() {
        for (env, loaded) in [([String: String](), false),
                              ([:], true),
                              (["NOTCH_UI_TESTING": "1"], false),
                              (["XCTestBundlePath": "x"], false)] {
            let expected = LaunchPolicy.enforcesSingleInstance(
                LaunchPolicy.mode(environment: env, isXCTestRuntimeLoaded: loaded))
            let actual = SingleInstancePolicy.shouldEnforce(
                environment: env, isXCTestRuntimeLoaded: loaded)
            #expect(actual == expected)
        }
    }
}

// MARK: - Phase 1-B · 마이크 opt-in

@Suite("VoiceTriggerSettings — 마이크는 기본 비활성")
struct VoiceTriggerSettingsTests {

    private func isolatedDefaults() -> UserDefaults {
        let suite = "voice-trigger-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("설정 키가 없으면 비활성 — 기본값이 opt-out이 아니라 opt-in이다")
    func defaultsToDisabled() {
        #expect(VoiceTriggerSettings.isEnabled(defaults: isolatedDefaults()) == false)
    }

    @Test("명시적으로 켜야 활성화된다")
    func explicitOptInEnables() {
        let defaults = isolatedDefaults()
        VoiceTriggerSettings.setEnabled(true, defaults: defaults)
        #expect(VoiceTriggerSettings.isEnabled(defaults: defaults))
        VoiceTriggerSettings.setEnabled(false, defaults: defaults)
        #expect(!VoiceTriggerSettings.isEnabled(defaults: defaults))
    }

    @Test("opt-in만으로는 부족하다 — 테스트 모드에서는 캡처하지 않는다")
    func optInAloneDoesNotStartInTestMode() {
        let defaults = isolatedDefaults()
        VoiceTriggerSettings.setEnabled(true, defaults: defaults)
        #expect(!VoiceTriggerSettings.shouldStartCapture(mode: .unitTest, defaults: defaults))
        #expect(!VoiceTriggerSettings.shouldStartCapture(mode: .uiTest, defaults: defaults))
        #expect(VoiceTriggerSettings.shouldStartCapture(mode: .app, defaults: defaults))
    }

    @Test("app 모드라도 opt-in이 없으면 캡처하지 않는다")
    func appModeWithoutOptInDoesNotCapture() {
        #expect(!VoiceTriggerSettings.shouldStartCapture(mode: .app, defaults: isolatedDefaults()))
    }
}
