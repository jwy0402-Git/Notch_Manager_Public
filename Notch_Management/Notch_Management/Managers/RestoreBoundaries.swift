import AppKit
import ApplicationServices

// MARK: - 경계 프로토콜
//
// RestoreEngine.execute는 스냅샷 하나를 되살리기 위해 앱을 띄우고, 창이 뜨기를
// 기다리고, 창을 고르고, 사용자의 화면 위에서 그것들을 움직인다. 감사(2026-07-30)
// 기준 커버리지 29.11%였고, 검증되지 않은 쪽이 하필 실행 경로 전체였다.
//
// 여기서 검증하려는 것은 부작용이 아니라 **순서와 판정**이다.
//   - 권한이 없으면 아무것도 건드리지 않고 중단하는가
//   - 앱 하나가 타임아웃될 때 나머지 복원까지 끌고 들어가지 않는가
//   - 취소가 즉시 먹는가, 잔여 intent가 어떤 상태로 남는가
//   - 창 준비 대기를 앱 단위로 한 번만 하는가
//
// 그 판정이 틀리면 복원이 절반만 된 채 멈추고, 사용자의 작업 환경은 스냅샷도
// 원래 상태도 아닌 중간 상태로 남는다. 되돌릴 방법이 없다.
//
// 실제 대기(AppReadinessDetector 폴링, 이동 후 read-back)를 그대로 두면 테스트가
// 느려지고 흔들린다. 대기는 경계 밖으로 밀어낸다.

// MARK: 창 위치 제어

/// RestoreEngine이 창에 대해 실제로 쓰는 것만 추린 표면.
/// WindowPositioningService 전체를 노출하면 페이크가 쓰지도 않는 것을 채워야 한다.
protocol WindowPositioning {
    func isAccessibilityGranted() -> Bool
    func isWindowMinimized(_ element: AXUIElement) -> Bool
    @discardableResult
    func setMinimized(_ element: AXUIElement, minimized: Bool) -> Bool
    func moveWindowValidated(_ element: AXUIElement, to frame: CGRect) async
        -> WindowPositioningService.WindowMoveResult
}

extension WindowPositioningService: WindowPositioning {}

// MARK: 창 매칭 세션

/// 앱 하나에 대한 창 매칭 세션. 이미 옮긴 창을 다시 고르지 않는다.
///
/// `AppWindowMatchSession`은 struct라 딕셔너리에 담아 mutating 호출을 하려면
/// 꺼냈다 되넣는 왕복이 필요했다. 참조 타입으로 감싸 그 왕복을 없앤다.
protocol WindowMatching: AnyObject {
    func nextMatch(preferring title: String?, atIndex index: Int)
        -> (element: AXUIElement, chosenIndex: Int, reason: RestoreMatchReason)?
}

final class AXWindowMatcher: WindowMatching {

    private var session: AppWindowMatchSession

    /// 앱이 실행 중이 아니거나 창을 열거할 수 없으면 nil.
    init?(bundleID: String, ax: AXWindowAccessing = SystemAXWindowAccessor()) {
        guard let session = AppWindowMatchSession(bundleID: bundleID, ax: ax) else { return nil }
        self.session = session
    }

    func nextMatch(preferring title: String?, atIndex index: Int)
        -> (element: AXUIElement, chosenIndex: Int, reason: RestoreMatchReason)? {
        session.nextMatch(preferring: title, atIndex: index)
    }
}

// MARK: 앱 실행

protocol AppLaunching {
    /// 설치 여부. 계획 단계에서 `.appNotInstalled`를 가르는 근거다.
    func isInstalled(bundleID: String) -> Bool
    /// 이미 실행 중이면 그대로 두고, 아니면 띄운다.
    /// - Returns: 실행 중 상태가 됐으면 true.
    func launchIfNeeded(bundleID: String) async -> Bool
}

/// NSWorkspace를 직접 부르는 구현. 재시도나 조율은 하지 않는다.
struct WorkspaceAppLauncher: AppLaunching {

    private let mode: RuntimeMode

    init(mode: RuntimeMode = LaunchPolicy.current) { self.mode = mode }

    func isInstalled(bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    func launchIfNeeded(bundleID: String) async -> Bool {
        // 외부 앱 실행은 앱 모드에서만 허용한다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsApplicationLaunching(mode) else {
            print("[Restore] Launch blocked by LaunchPolicy [\(bundleID)]")
            return false
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID }) {
            print("[Restore] Already running [\(bundleID)]")
            return true
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            print("[Restore] Cannot find app URL [\(bundleID)]")
            return false
        }
        print("[Restore] Launching [\(bundleID)]")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}

// MARK: 창 준비 대기

protocol AppReadinessProbing {
    func waitForWindow(bundleID: String, config: AppReadinessConfig) async -> AppReadinessResult
}

struct SystemAppReadinessProbe: AppReadinessProbing {

    /// 협력자는 생성 시점(main actor)에 만들어 둔다. `waitForWindow`는 nonisolated
    /// async이므로 그 안에서 만들면 격리 경고가 난다.
    private let env: AppReadinessEnvironment

    init(env: AppReadinessEnvironment = AppReadinessEnvironment()) { self.env = env }

    func waitForWindow(bundleID: String, config: AppReadinessConfig) async -> AppReadinessResult {
        await AppReadinessDetector.waitForWindow(bundleID: bundleID, config: config, env: env)
    }
}

// MARK: 권한 안내

/// 손쉬운 사용 권한이 없을 때의 사용자 안내.
///
/// 실제 구현은 `NSAlert.runModal()`이다 — 모달은 클릭이 있을 때까지 돌아오지 않으므로,
/// 이 경계가 없으면 권한 거부 분기를 테스트하는 순간 실행이 멈춘다.
protocol AccessibilityAlerting {
    func presentAccessibilityRequired() async
}

struct SystemAccessibilityAlert: AccessibilityAlerting {

    func presentAccessibilityRequired() async {
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText     = "손쉬운 사용 권한이 필요합니다"
            alert.informativeText = "시스템 설정 > 개인 정보 보호 및 보안 > 손쉬운 사용에서 이 앱을 허용한 뒤 앱을 재시작해 주세요."
            alert.addButton(withTitle: "시스템 설정 열기")
            alert.addButton(withTitle: "취소")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                )
            }
        }
    }
}

// MARK: - 실행 환경

/// RestoreEngine이 바깥 세계에 닿는 지점 전부.
///
/// RestoreEngine은 static 함수의 모음이다. 인스턴스 타입으로 바꾸면 호출부가 전부
/// 흔들리므로, 기본값이 있는 파라미터 하나로 주입한다.
struct RestoreEnvironment {

    let windows: WindowPositioning
    let launcher: AppLaunching
    let readiness: AppReadinessProbing
    let alerts: AccessibilityAlerting
    /// bundleID → 매칭 세션. 창이 없으면 nil.
    let makeMatcher: (String) -> WindowMatching?

    init(windows: WindowPositioning = WindowPositioningService.shared,
         launcher: AppLaunching = WorkspaceAppLauncher(),
         readiness: AppReadinessProbing = SystemAppReadinessProbe(),
         alerts: AccessibilityAlerting = SystemAccessibilityAlert(),
         makeMatcher: @escaping (String) -> WindowMatching? = { AXWindowMatcher(bundleID: $0) }) {
        self.windows = windows
        self.launcher = launcher
        self.readiness = readiness
        self.alerts = alerts
        self.makeMatcher = makeMatcher
    }

    /// 실제 시스템에 작용하는 기본 환경.
    ///
    /// 이 프로젝트는 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`라 표기가 없으면
    /// main actor로 격리된다. 여기 담기는 협력자들도 마찬가지이므로 이 값 역시
    /// main actor에서만 만든다. `RestoreEngine.execute`는 `SWIFT_APPROACHABLE_CONCURRENCY`
    /// 아래에서 nonisolated async이므로 **기본 인자로 쓸 수 없고**, 호출부(전부 UI
    /// 계층이다)가 명시적으로 넘긴다.
    static var system: RestoreEnvironment { RestoreEnvironment() }
}
