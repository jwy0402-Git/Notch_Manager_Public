// Phase 4D — AppReadinessDetector: AX window readiness detection.
// Phase A2 — async/await 기반 폴링: Task.sleep이 취소를 관찰하므로 복원 취소에 즉시 반응한다.
import AppKit
import ApplicationServices

enum AppReadinessResult: Equatable {
    case ready(windowCount: Int)  // AX window 확보 (windowCount ≥ minWindowCount)
    case timedOut                 // 하드 게이트조차 충족하지 못함 (창이 하나도 없음)
    case accessibilityDenied      // AX permission not granted
}

struct AppReadinessConfig {
    /// 앱이 첫 AX 창을 만들 때까지 허용하는 상한. 콜드 런치가 느린 앱(Safari, Mail 등) 기준.
    let launchTimeoutSeconds: TimeInterval
    let windowPollIntervalSeconds: TimeInterval // interval between AX window presence checks
    /// targetWindowCount를 향한 best-effort 추가 폴링 횟수 상한. 실패 조건이 아니다.
    let maxWindowPollingAttempts: Int
    /// 하드 게이트 — 이 개수를 못 채우면 .timedOut. 앱은 저장 당시 창 개수를 스스로
    /// 복구하지 않으므로 1보다 크게 잡으면 다중 창 앱이 영구 타임아웃된다.
    let minWindowCount: Int
    /// 스냅샷에 기록된 창 개수. 도달하면 좋지만 미달이어도 .ready — 실패 조건이 아니다.
    var targetWindowCount: Int = 1
    var maxTotalTimeouts: Int = 5               // Phase A5: 허용되는 누적 타임아웃 상한 (앱 단위)

    nonisolated static let `default` = AppReadinessConfig(
        launchTimeoutSeconds: 8.0,
        windowPollIntervalSeconds: 0.5,
        maxWindowPollingAttempts: 10,
        minWindowCount: 1
    )
}

struct AppReadinessDetector {

    /// 2단계 대기.
    /// 1) 하드 게이트 — AX 창이 minWindowCount개 이상 나타날 때까지 launchTimeoutSeconds 안에서 대기.
    ///    미달이면 .timedOut.
    /// 2) best-effort — targetWindowCount를 향해 추가 대기하되, 창 수가 더 늘지 않으면 즉시 중단.
    ///    목표 미달은 실패가 아니며 확보된 개수와 함께 .ready를 반환한다.
    /// Task 취소 시 즉시 반환 — 호출자(RestoreEngine)가 Task.isCancelled로 구분한다.
    /// 정체(창 수가 늘지 않음)를 몇 번까지 참을지. 창을 띄엄띄엄 여는 앱을 놓치지
    /// 않으면서도, 더 열릴 기미가 없을 때 무한정 기다리지 않게 하는 값이다.
    static let stagnantPollTolerance = 2

    static func waitForWindow(
        bundleID: String,
        config: AppReadinessConfig = .default,
        env: AppReadinessEnvironment
    ) async -> AppReadinessResult {
        guard env.ax.isTrusted() else { return .accessibilityDenied }

        let gate   = max(1, config.minWindowCount)
        let target = max(gate, config.targetWindowCount)
        let deadline = env.clock.now().addingTimeInterval(config.launchTimeoutSeconds)

        // 1단계: 이미 준비된 앱은 대기 없이 즉시 통과한다.
        var count = windowCount(bundleID: bundleID, env: env)
        while count < gate {
            guard env.clock.now() < deadline else {
                print("[Restore] Launch gate timed out [\(bundleID)] windows=\(count) need=\(gate)")
                return .timedOut
            }
            await env.clock.sleep(seconds: config.windowPollIntervalSeconds)
            // 대기는 취소를 관찰한다. 취소된 뒤 창을 다시 세는 것은 의미가 없다.
            if Task.isCancelled { return .timedOut }
            count = windowCount(bundleID: bundleID, env: env)
        }

        // 2단계: 목표 창 수를 향한 best-effort. 목표 미달은 실패가 아니다.
        var attempts = 0
        var stagnant = 0
        while count < target && attempts < config.maxWindowPollingAttempts
                && stagnant < Self.stagnantPollTolerance {
            await env.clock.sleep(seconds: config.windowPollIntervalSeconds)
            if Task.isCancelled { break }
            attempts += 1
            let updated = windowCount(bundleID: bundleID, env: env)
            if updated <= count { stagnant += 1 } else { stagnant = 0; count = updated }
        }

        print("[Restore] Window ready [\(bundleID)] windows=\(count) target=\(target)")
        return .ready(windowCount: count)
    }

    // MARK: - Private

    /// 실행 중이 아니거나 AX 열거 실패 시 0.
    /// `windows(forBundleID:)`의 nil(미실행)과 빈 배열(창 없음)은 여기서는 같은
    /// 결론으로 모인다 — 어느 쪽이든 아직 옮길 창이 없다.
    /// 데스크탑 캔버스는 세지 않는다. Finder는 창을 다 닫아도 캔버스가 남아 있어,
    /// 세어 버리면 창이 하나도 없는데도 준비 완료로 오판한다.
    private static func windowCount(bundleID: String, env: AppReadinessEnvironment) -> Int {
        AppWindowMatchSession.restorableWindows(
            bundleID: bundleID, ax: env.ax, screens: env.screens
        ).count
    }
}
