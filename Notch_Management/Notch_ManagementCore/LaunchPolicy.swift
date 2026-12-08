import Foundation

// MARK: - RuntimeMode

/// 앱이 어떤 런타임 맥락에서 실행 중인지.
///
/// 부작용(패널 표시, 전역 이벤트 모니터, 마이크, 자식 프로세스, 앱 실행, 창 이동,
/// 시스템 제어)을 기동할지 판단하는 **단일 근거**다. 개별 매니저가 각자 환경 변수를
/// 들여다보지 않도록 여기로 모은다.
enum RuntimeMode: String, Equatable, CaseIterable {
    /// 일반 사용자 실행.
    case app
    /// 단위 테스트 — 호스팅/비호스팅 모두. 모든 시스템 부작용을 차단한다.
    case unitTest
    /// XCUITest — 앱 UI는 살아 있어야 하지만 파괴적 부작용은 차단한다.
    case uiTest
}

// MARK: - LaunchPolicy

/// `RuntimeMode`를 판정하고, 모드별로 허용되는 부작용을 정의한다.
enum LaunchPolicy {

    /// XCTest / swift-testing 러너가 설정하는 환경 키.
    private static let unitTestEnvironmentKeys = [
        "XCTestConfigurationFilePath",
        "XCTestBundlePath",
        "XCTestSessionIdentifier",
        "XCInjectBundleInto"
    ]

    /// UI 테스트가 앱에 주입하는 키.
    private static let uiTestEnvironmentKey = "NOTCH_UI_TESTING"

    /// 컴패니언 프로세스를 강제로 끄는 키. 디버깅·CI에서 사용한다.
    ///
    /// 이 키는 예전에 `DustCompanionController`가 직접 읽었다. 환경 변수 해석이
    /// 두 곳에 나뉘어 있으면 "왜 안 뜨는가"를 추적할 지점이 늘어나므로 여기로 모은다.
    static let disableCompanionEnvironmentKey = "DUST_COMPANION_DISABLED"

    /// 현재 실행 모드를 판정한다.
    ///
    /// - Parameters:
    ///   - environment: 프로세스 환경 변수.
    ///   - isXCTestRuntimeLoaded: XCTest 런타임이 프로세스에 로드됐는지.
    ///     테스트 번들이 앱을 호스팅하면 환경 변수가 없어도 이 값이 `true`가 된다.
    static func mode(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isXCTestRuntimeLoaded: Bool = NSClassFromString("XCTestCase") != nil
    ) -> RuntimeMode {
        if environment[uiTestEnvironmentKey] != nil { return .uiTest }
        if isXCTestRuntimeLoaded { return .unitTest }
        if unitTestEnvironmentKeys.contains(where: { environment[$0] != nil }) { return .unitTest }
        return .app
    }

    /// 현재 프로세스의 모드. 판정 결과는 프로세스 수명 동안 바뀌지 않는다.
    static let current: RuntimeMode = mode()

    // MARK: 허용 규칙
    //
    // 각 규칙은 "이 모드에서 이 부작용을 시작해도 되는가"를 답한다.
    // 기본 입장은 거부다 — 새 모드를 추가할 때 명시적으로 허용해야 한다.

    /// 노치 패널(NSPanel) 생성·표시.
    static func allowsPanel(_ mode: RuntimeMode = current) -> Bool {
        mode != .unitTest
    }

    /// NotchBridge의 LAN 포트·멀티캐스트 — 실제 앱에서 사용자가 켰을 때만. 테스트 런타임은 포트를 열지 않는다.
    static func allowsLocalNetwork(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 전역 NSEvent 모니터 설치 (hover, 드래그 감지).
    static func allowsGlobalEventMonitors(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// Carbon 전역 핫키 등록.
    static func allowsGlobalHotkeys(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 마이크 캡처(AVAudioEngine tap) 및 음성 인식.
    /// 모드 허용과 별도로 **사용자 opt-in**이 반드시 필요하다 (`VoiceTriggerSettings`).
    static func allowsMicrophone(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// Electron 컴패니언 자식 프로세스 spawn.
    ///
    /// 모드가 허용해도 `DUST_COMPANION_DISABLED=1`이면 거부한다.
    /// 판정 근거(모드 + 환경 변수)를 이 함수 하나로 모아 호출부에서 환경 변수를
    /// 다시 읽지 않게 한다.
    static func allowsCompanionProcess(
        _ mode: RuntimeMode = current,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard mode == .app else { return false }
        return environment[disableCompanionEnvironmentKey] != "1"
    }

    /// 외부 애플리케이션 실행 (AutomationEngine, RestoreEngine).
    static func allowsApplicationLaunching(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 시스템 제어 (osascript 종료/절전 등).
    static func allowsSystemControl(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 다른 앱의 창 위치·크기 변경 (Accessibility).
    static func allowsWindowMutation(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 주기적 백그라운드 폴링(메모리 모니터 등).
    static func allowsBackgroundPolling(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }

    /// 단일 인스턴스 락 강제. 테스트에서는 호스트 앱이 중복 실행될 수 있어 해제한다.
    static func enforcesSingleInstance(_ mode: RuntimeMode = current) -> Bool {
        mode == .app
    }
}

// MARK: - VoiceTriggerSettings

/// 음성 트리거(박수 감지 + 웨이크 워드) 사용자 설정.
///
/// **기본값은 비활성**이다. 마이크는 사용자가 명시적으로 켠 뒤에만 열린다.
/// 패널 표시와 무관하게 이 설정만이 마이크 기동 여부를 결정한다.
enum VoiceTriggerSettings {

    static let defaultsKey = "voiceTriggerEnabled_v1"

    /// 사용자가 음성 트리거를 켰는지. 키가 없으면 `false`.
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    /// 마이크를 실제로 열어야 하는가. 모드 허용과 사용자 opt-in을 모두 요구한다.
    static func shouldStartCapture(
        mode: RuntimeMode = LaunchPolicy.current,
        defaults: UserDefaults = .standard
    ) -> Bool {
        LaunchPolicy.allowsMicrophone(mode) && isEnabled(defaults: defaults)
    }
}
