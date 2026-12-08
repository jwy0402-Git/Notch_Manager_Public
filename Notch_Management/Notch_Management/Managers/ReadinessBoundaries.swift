import AppKit
import Foundation

// MARK: - 경계 프로토콜
//
// AppReadinessDetector는 앱이 창을 띄울 때까지 기다린다. 감사(2026-07-30) 기준
// 커버리지 3.92%였고, 검증되지 않은 것은 대기 그 자체가 아니라 **언제 포기하는가**다.
//   - 하드 게이트(창 1개)를 못 채우면 타임아웃
//   - 목표 창 수는 도달하면 좋을 뿐, 미달이어도 성공
//   - 창이 더 늘지 않으면(정체) 기다림을 멈춘다
//   - 취소는 즉시 관찰된다
//
// 이 판정이 틀리면 다중 창 앱이 영구 타임아웃되거나(324e857에서 실제로 겪었다),
// 반대로 창이 준비되기 전에 복원이 시작돼 엉뚱한 창을 옮긴다.
//
// 실제 폴링을 그대로 두면 테스트가 초 단위로 늘어지고 타이밍에 흔들린다.
// 시간 읽기와 대기를 함께 주입해 가짜 시계로 대체한다 — 대기가 곧 시간 경과여야
// 마감 시각 판정을 결정론적으로 재현할 수 있다.

/// 마감 판정에 쓰는 시간 읽기와, 폴링 간격 대기.
///
/// 둘을 한 프로토콜로 묶는 이유는 가짜 구현에서 반드시 함께 움직여야 하기 때문이다.
/// 시계는 멈춰 있는데 대기만 즉시 끝나면 마감이 영원히 오지 않는다.
protocol ReadinessClock {
    func now() -> Date
    func sleep(seconds: TimeInterval) async
}

struct SystemReadinessClock: ReadinessClock {
    func now() -> Date { Date() }

    func sleep(seconds: TimeInterval) async {
        // Task.sleep은 취소를 관찰한다. 취소되면 즉시 반환하고, 호출부가
        // Task.isCancelled로 그 사실을 확인한다.
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// AppReadinessDetector가 바깥 세계에 닿는 지점.
struct AppReadinessEnvironment {
    let ax: AXWindowAccessing
    let clock: ReadinessClock
    /// 창이 어느 화면에 속하는지 판단하는 데 쓴다 — 데스크탑 캔버스를 가려내는 규칙이
    /// 화면 너비를 본다(`AppWindowMatchSession.isRestorableRuntimeWindow`).
    let screens: [ScreenProxy]

    init(ax: AXWindowAccessing = SystemAXWindowAccessor(),
         clock: ReadinessClock = SystemReadinessClock(),
         screens: [ScreenProxy] = NSScreen.screens.map(\.proxy)) {
        self.ax = ax
        self.clock = clock
        self.screens = screens
    }
}
