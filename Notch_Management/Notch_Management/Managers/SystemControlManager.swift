import AppKit

// MARK: - SystemControlManager

/// 실행 중인 모든 앱을 강제 종료하고, 필요하면 시스템을 종료한다.
///
/// 부작용이 되돌릴 수 없으므로 두 겹으로 막는다.
///   1. `LaunchPolicy.allowsSystemControl` — 앱 모드가 아니면 아무것도 하지 않는다.
///   2. 종료 대상 선별을 순수 함수로 분리 — 무엇이 제외되는지 검증 가능하게.
///
/// 협력자는 전부 주입받는다(`SystemControlBoundaries.swift`). 기본값은 실제
/// 시스템 구현이므로 호출부는 바뀌지 않는다.
final class SystemControlManager {

    static let shared = SystemControlManager()

    private let apps: RunningApplicationsProviding
    private let script: SystemScriptRunning
    private let permission: AutomationPermissionRequesting
    private let delay: DelayedExecuting
    private let mode: RuntimeMode
    private let selfBundleID: String?

    /// 강제 종료 신호가 전파될 시간을 준 뒤 셧다운을 요청한다.
    /// 0으로 두면 종료 중인 앱들이 셧다운 시퀀스와 겹쳐 저장 프롬프트가 뜬다.
    static let shutdownGraceSeconds: TimeInterval = 2.0

    init(apps: RunningApplicationsProviding = WorkspaceApplicationsProvider(),
         script: SystemScriptRunning = OsascriptRunner(),
         permission: AutomationPermissionRequesting? = nil,
         delay: DelayedExecuting = MainQueueDelayedExecutor(),
         mode: RuntimeMode = LaunchPolicy.current,
         selfBundleID: String? = Bundle.main.bundleIdentifier) {
        self.apps = apps
        self.script = script
        self.permission = permission ?? SystemEventsPermissionRequester(script: script, mode: mode)
        self.delay = delay
        self.mode = mode
        self.selfBundleID = selfBundleID
    }

    // MARK: - 종료 대상 선별 (순수)

    /// 강제 종료 대상을 고른다.
    ///
    /// 제외 조건 세 가지. 각각 제외하지 않으면 벌어지는 일이 다르다.
    ///   - 자기 자신: 종료 도중 자살하면 남은 앱이 정리되지 않는다.
    ///   - 이미 종료됨: 죽은 프로세스에 신호를 보내는 낭비.
    ///   - `.prohibited`: 사용자가 앱으로 인식하지 않는 백그라운드 프로세스까지
    ///     죽이면 시스템 서비스가 함께 끊긴다.
    static func terminationTargets(
        from applications: [TerminableApplication],
        excluding selfBundleID: String?
    ) -> [TerminableApplication] {
        applications.filter { app in
            if app.isTerminated { return false }
            if app.isProhibited { return false }
            if let selfBundleID, app.bundleIdentifier == selfBundleID { return false }
            return true
        }
    }

    // MARK: - 공개 API

    /// 실행 중인 앱을 강제 종료한다.
    /// - Returns: 종료를 시도한 앱 수. 모드가 허용하지 않으면 0.
    @discardableResult
    func killAllApps() -> Int {
        // 파괴적 부작용 — 앱 모드에서만 허용한다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsSystemControl(mode) else { return 0 }
        let targets = Self.terminationTargets(
            from: apps.terminableApplications(),
            excluding: selfBundleID
        )
        for target in targets { target.forceTerminate() }
        return targets.count
    }

    func requestAutomationPermission(completion: @escaping (Bool) -> Void) {
        permission.request(completion: completion)
    }

    func killAllAndShutdown(onError: @escaping (String) -> Void) {
        permission.request { [weak self] granted in
            guard let self else { return }
            guard granted else {
                onError(Self.permissionDeniedMessage)
                return
            }
            self.killAllApps()
            self.delay.after(Self.shutdownGraceSeconds) { [weak self] in
                self?.shutdown()
            }
        }
    }

    static let permissionDeniedMessage =
        "시스템 환경설정 > 개인 정보 보호 및 보안 > 자동화에서 NotchIsland의 System Events 권한을 허용한 뒤 다시 시도해 주세요."

    // MARK: - Private

    @discardableResult
    private func shutdown() -> Bool {
        // osascript는 시스템 종료·자동화 권한 팝업까지 유발한다.
        // 앱 모드가 아니면 실행하지 않는다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsSystemControl(mode) else { return false }
        return script.run("tell application \"System Events\" to shut down")
    }
}
