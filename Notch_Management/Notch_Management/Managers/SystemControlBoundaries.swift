import AppKit

// MARK: - 경계 프로토콜
//
// SystemControlManager는 실행 중인 모든 앱을 강제 종료하고 osascript로 시스템을
// 종료한다. 코드베이스에서 부작용의 파괴력이 가장 큰 지점인데 커버리지가 0%였다.
// 검증할 수 없었던 이유는 능력 부족이 아니라 경계가 없었기 때문이다 —
// NSWorkspace와 Process를 직접 부르는 코드는 테스트에서 대체할 방법이 없다.
//
// 여기서 세 가지를 프로토콜로 분리한다.
//   1. 종료 대상 열거      RunningApplicationsProviding
//   2. AppleScript 실행    SystemScriptRunning
//   3. 지연 실행           DelayedExecuting
//
// 페이크로 대체하면 "무엇을 종료 대상으로 골랐는가"와 "언제 종료를 건너뛰는가"를
// 실제로 앱을 죽이지 않고 단정할 수 있다.

// MARK: 종료 대상

/// 강제 종료 대상이 될 수 있는 실행 중인 앱.
///
/// `NSRunningApplication`을 직접 프로토콜에 채택시키지 않는다. Apple 클래스에
/// 채택을 붙이면 main actor 격리 경고가 붙고, 테스트에서 인스턴스를 만들 수도 없다.
/// 값 스냅샷 + 종료 클로저로 감싼다.
protocol TerminableApplication {
    var bundleIdentifier: String? { get }
    var isTerminated: Bool { get }
    /// `activationPolicy == .prohibited` — Dock/메뉴바에 없는 백그라운드 전용 프로세스.
    /// 사용자가 "앱"으로 인식하지 않는 것을 종료 대상에서 뺀다.
    var isProhibited: Bool { get }
    @discardableResult
    func forceTerminate() -> Bool
}

/// 열거 시점의 상태를 값으로 굳히고, 종료만 원본에 위임한다.
struct ApplicationHandle: TerminableApplication {
    let bundleIdentifier: String?
    let isTerminated: Bool
    let isProhibited: Bool
    private let terminate: () -> Bool

    init(bundleIdentifier: String?,
         isTerminated: Bool,
         isProhibited: Bool,
         terminate: @escaping () -> Bool) {
        self.bundleIdentifier = bundleIdentifier
        self.isTerminated = isTerminated
        self.isProhibited = isProhibited
        self.terminate = terminate
    }

    @discardableResult
    func forceTerminate() -> Bool { terminate() }
}

protocol RunningApplicationsProviding {
    func terminableApplications() -> [TerminableApplication]
}

struct WorkspaceApplicationsProvider: RunningApplicationsProviding {
    func terminableApplications() -> [TerminableApplication] {
        NSWorkspace.shared.runningApplications.map { app in
            ApplicationHandle(
                bundleIdentifier: app.bundleIdentifier,
                isTerminated: app.isTerminated,
                isProhibited: app.activationPolicy == .prohibited,
                terminate: { app.forceTerminate() }
            )
        }
    }
}

// MARK: AppleScript 실행

protocol SystemScriptRunning {
    /// - Returns: 종료 코드 0이면 true.
    @discardableResult
    func run(_ source: String) -> Bool
}

struct OsascriptRunner: SystemScriptRunning {
    @discardableResult
    func run(_ source: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        // 파이프를 붙이지 않으면 osascript 출력이 앱 stdout으로 섞인다.
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

// MARK: 지연 실행

/// 종료 신호와 시스템 셧다운 사이의 대기를 주입 가능하게 만든다.
///
/// 2초 대기는 임의의 숫자가 아니라 "forceTerminate가 전파될 시간"이라는 의도가
/// 있는 값이다. 페이크로 대체하면 테스트가 2초를 기다리지 않으면서도 그 의도를
/// (지연 값 자체를) 단정할 수 있다.
protocol DelayedExecuting {
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void)
}

struct MainQueueDelayedExecutor: DelayedExecuting {
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

// MARK: 자동화 권한

protocol AutomationPermissionRequesting {
    func request(completion: @escaping (Bool) -> Void)
}

/// Process + osascript 방식.
///
/// macOS "responsible process" 메커니즘 때문에 TCC 권한 팝업이 이 앱 명의로
/// 등록되려면 앱이 일시적으로 regular 정책이어야 한다. accessory 상태에서 팝업을
/// 띄우면 사용자가 어느 앱의 요청인지 알 수 없다.
struct SystemEventsPermissionRequester: AutomationPermissionRequesting {

    private let script: SystemScriptRunning
    private let mode: RuntimeMode

    init(script: SystemScriptRunning = OsascriptRunner(),
         mode: RuntimeMode = LaunchPolicy.current) {
        self.script = script
        self.mode = mode
    }

    func request(completion: @escaping (Bool) -> Void) {
        guard LaunchPolicy.allowsSystemControl(mode) else {
            completion(false)
            return
        }
        let wasAccessory = NSApp.activationPolicy() == .accessory
        if wasAccessory {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        let script = self.script
        DispatchQueue.global(qos: .userInitiated).async {
            let granted = script.run("tell application \"System Events\" to count application processes")
            DispatchQueue.main.async {
                completion(granted)
                if wasAccessory { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}
