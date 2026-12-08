import AppKit
import ApplicationServices

// Phase 4B: AXUIElement 기반 단일 창 이동/크기 조정 서비스
// Accessibility 권한 없으면 false 반환, 절대 crash 없음
//
// AX 접근은 AXWindowAccessing 뒤로 분리했다(`WindowBoundaries.swift`).
// 이 타입에 남은 것은 판단이다 — 가드 순서, 어느 창을 고를지, 이동이 실제로
// 반영됐는지. 기본값이 실제 구현이므로 호출부는 바뀌지 않는다.
final class WindowPositioningService {

    static let shared = WindowPositioningService()

    private let ax: AXWindowAccessing
    private let sleeper: AsyncSleeping
    private let mode: RuntimeMode

    /// 이동 후 read-back까지의 대기. AX 쓰기가 반영될 시간을 준다.
    static let readBackDelaySeconds: TimeInterval = 0.1

    init(ax: AXWindowAccessing = SystemAXWindowAccessor(),
         sleeper: AsyncSleeping = TaskSleeper(),
         mode: RuntimeMode = LaunchPolicy.current) {
        self.ax = ax
        self.sleeper = sleeper
        self.mode = mode
    }

    // MARK: - Public API

    func isAccessibilityGranted() -> Bool {
        let granted = ax.isTrusted()
        NSLog("[Window] Accessibility granted: %@", granted ? "true" : "false")
        return granted
    }

    /// 시스템 자체의 프롬프트 경로(kAXTrustedCheckOptionPrompt)로 신뢰 상태를 재확인한다.
    /// 동기적으로 true가 되리라 가정하지 말고, 호출 후 `isAccessibilityGranted()`를 다시 봐야 한다.
    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        let granted = ax.requestTrustWithPrompt()
        NSLog("[Window] Accessibility prompt requested, immediate result: %@", granted ? "true" : "false")
        return granted
    }

    /// bundleID에 해당하는 앱의 첫 번째 창을 frame으로 이동/크기 조정.
    /// Accessibility 권한 없거나 창이 없으면 false 반환.
    @discardableResult
    func moveWindow(bundleID: String, to frame: CGRect) -> Bool {
        NSLog("[Window] Moving window for bundleID: %@", bundleID)

        guard let firstWindow = windowList(bundleID: bundleID)?.first else { return false }

        let moved = setPosition(firstWindow, point: CGPoint(x: frame.origin.x, y: frame.origin.y))
        let resized = setSize(firstWindow, size: CGSize(width: frame.width, height: frame.height))

        if moved && resized {
            NSLog("[Window] Window moved successfully")
        } else {
            NSLog("[Window] Window move failed: position=%@ size=%@",
                  moved ? "ok" : "fail", resized ? "ok" : "fail")
        }
        return moved && resized
    }

    /// title 일치 + windowIndex fallback 기반 결정론적 창 매칭.
    /// 매칭 우선순위: exactTitleNonMinimized → exactTitle → frameFallback(index) → firstWindow
    ///
    /// 선택 규칙 자체는 `AppWindowMatchSession.selectIndex`와 동일하다 —
    /// 소비 이력이 없는(consumed 빈) 1회성 선택이므로 그 순수 함수를 그대로 쓴다.
    @discardableResult
    func moveWindow(
        bundleID: String, to frame: CGRect,
        preferringTitle title: String?, atIndex windowIndex: Int
    ) -> (Bool, RestoreMatchReason) {
        NSLog("[Window] Moving window bundleID=%@ title='%@' index=%d",
              bundleID, title ?? "", windowIndex)

        guard let windows = windowList(bundleID: bundleID), !windows.isEmpty else {
            return (false, .firstWindow)
        }

        let candidates = windows.map { (title: ax.title(of: $0), isMinimized: ax.isMinimized($0)) }
        guard let (chosenIndex, reason) = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: title, atIndex: windowIndex, consumed: []
        ) else { return (false, .firstWindow) }

        let chosen  = windows[chosenIndex]
        let moved   = setPosition(chosen, point: frame.origin)
        let resized = setSize(chosen, size: frame.size)
        NSLog("[Window] bundleID=%@ reason=%@ position=%@ size=%@",
              bundleID, "\(reason)", moved ? "ok" : "fail", resized ? "ok" : "fail")
        return (moved && resized, reason)
    }

    /// title 일치 우선, 없으면 첫 번째 창. 기존 호환 유지.
    @discardableResult
    func moveWindow(bundleID: String, to frame: CGRect, preferringTitle title: String?) -> Bool {
        let (ok, _) = moveWindow(bundleID: bundleID, to: frame,
                                 preferringTitle: title, atIndex: 0)
        return ok
    }

    // MARK: - Private Helpers

    /// 권한 → 앱 실행 여부 → 창 목록 순으로 확인한다.
    /// 실패 사유를 하나로 뭉치지 않는 이유는, "권한이 없다"와 "앱이 안 떴다"와
    /// "창이 아직 없다"가 사용자에게 전혀 다른 조치를 요구하기 때문이다.
    private func windowList(bundleID: String) -> [AXUIElement]? {
        guard isAccessibilityGranted() else {
            NSLog("[Window] Window move failed: Accessibility permission not granted")
            return nil
        }
        guard let all = ax.windows(forBundleID: bundleID) else {
            NSLog("[Window] Window move failed: app not running — %@", bundleID)
            return nil
        }
        // 데스크탑 캔버스처럼 옮길 수 없는 요소는 후보에서 뺀다.
        let screens = NSScreen.screens.map(\.proxy)
        let windows = all.filter {
            AppWindowMatchSession.isRestorableRuntimeWindow(
                bundleID: bundleID, subrole: ax.subrole(of: $0),
                title: ax.title(of: $0), frame: ax.frame(of: $0), screens: screens
            )
        }
        guard !windows.isEmpty else {
            NSLog("[Window] Window move failed: could not get window list for %@", bundleID)
            return nil
        }
        return windows
    }

    private func setPosition(_ window: AXUIElement, point: CGPoint) -> Bool {
        // 다른 앱의 창을 실제로 움직이는 경로 — 앱 모드에서만 허용한다.
        guard LaunchPolicy.allowsWindowMutation(mode) else { return false }
        return ax.setPosition(window, to: point)
    }

    private func setSize(_ window: AXUIElement, size: CGSize) -> Bool {
        guard LaunchPolicy.allowsWindowMutation(mode) else { return false }
        return ax.setSize(window, to: size)
    }

    /// 이미 선택된 AXUIElement를 frame으로 이동. AppWindowMatchSession 기반 복원에서 사용.
    @discardableResult
    func moveWindow(_ element: AXUIElement, to frame: CGRect) -> Bool {
        let moved   = setPosition(element, point: frame.origin)
        let resized = setSize(element, size: frame.size)
        return moved && resized
    }

    // MARK: - Phase A3 — minimize 상태 제어

    /// 창의 현재 minimize 상태를 읽는다. 읽기 실패 시 false.
    func isWindowMinimized(_ element: AXUIElement) -> Bool {
        ax.isMinimized(element)
    }

    /// kAXMinimizedAttribute 쓰기. 앱별로 거부될 수 있으므로 실패 시 false 반환, crash 없음.
    @discardableResult
    func setMinimized(_ element: AXUIElement, minimized: Bool) -> Bool {
        guard LaunchPolicy.allowsWindowMutation(mode) else { return false }
        return ax.setMinimized(element, minimized)
    }

    // MARK: - Phase A4 — 위치 적용 후 검증

    struct WindowMoveResult {
        let ok: Bool             // 이동+검증 종합 성공 여부
        let validated: Bool      // read-back 검증을 수행했는지 (read 실패 시 false)
        let actualFrame: CGRect? // read-back된 실제 frame
    }

    /// 창의 현재 AX frame을 읽는다.
    func windowFrame(of element: AXUIElement) -> CGRect? {
        ax.frame(of: element)
    }

    /// 이동 후 잠시 뒤 frame을 read-back해 실제 적용 여부를 검증한다.
    /// 위치는 ±2pt, 크기는 ±16pt 허용 (Terminal 등은 글자 격자에 맞춰 크기를 스냅함).
    func moveWindowValidated(_ element: AXUIElement, to frame: CGRect) async -> WindowMoveResult {
        let moved = moveWindow(element, to: frame)
        guard moved else { return WindowMoveResult(ok: false, validated: false, actualFrame: nil) }

        await sleeper.sleep(seconds: Self.readBackDelaySeconds)
        guard let actual = windowFrame(of: element) else {
            // read-back 불가 — AX 쓰기는 성공했으므로 낙관적으로 성공 처리
            return WindowMoveResult(ok: true, validated: false, actualFrame: nil)
        }
        let matches = Self.frameMatches(intended: frame, actual: actual)
        if !matches {
            NSLog("[Window] Post-move validation failed: intended=%@ actual=%@",
                  NSStringFromRect(frame), NSStringFromRect(actual))
        }
        return WindowMoveResult(ok: matches, validated: true, actualFrame: actual)
    }

    /// 검증 비교 로직 — AX 없이 unit test 가능한 순수 함수.
    static func frameMatches(
        intended: CGRect, actual: CGRect,
        positionTolerance: CGFloat = 2, sizeTolerance: CGFloat = 16
    ) -> Bool {
        abs(actual.origin.x - intended.origin.x) <= positionTolerance &&
        abs(actual.origin.y - intended.origin.y) <= positionTolerance &&
        abs(actual.width    - intended.width)    <= sizeTolerance &&
        abs(actual.height   - intended.height)   <= sizeTolerance
    }
}

// MARK: - AppWindowMatchSession

/// Per-app window matching session.
/// runtime AX window pool을 열거하고, matched window를 consumed로 표시해 재사용을 막는다.
/// 동일 앱의 여러 snapshot window가 동일 runtime window에 매칭되는 것을 방지한다.
///
/// window 목록은 append-only로 관리한다. 미소비 창이 소진되면 AX 목록을 다시 열거해
/// 그 사이 새로 열린 창을 뒤에 덧붙인다 — 기존 인덱스가 보존되므로 windowIndex fallback이
/// 계속 유효하고, 이미 소비한 창이 재사용되지도 않는다.
struct AppWindowMatchSession {
    private let bundleID: String
    private let ax: AXWindowAccessing
    private let screens: [ScreenProxy]
    private var windows: [AXUIElement]
    private var consumed: Set<Int> = []

    /// bundleID에 해당하는 running app의 AX window 목록으로 session 초기화.
    /// app이 실행 중이 아니거나 복원 가능한 창이 하나도 없으면 nil.
    init?(bundleID: String,
          ax: AXWindowAccessing = SystemAXWindowAccessor(),
          screens: [ScreenProxy] = NSScreen.screens.map(\.proxy)) {
        let list = AppWindowMatchSession.restorableWindows(
            bundleID: bundleID, ax: ax, screens: screens
        )
        guard !list.isEmpty else { return nil }
        self.bundleID = bundleID
        self.ax = ax
        self.screens = screens
        self.windows = list
    }

    /// 복원 대상이 될 수 있는 창만 남긴다.
    ///
    /// 회귀(2026-08-04, 런타임 검증): Finder 창을 모두 닫은 상태에서 복원하면
    /// 데스크탑 캔버스가 창으로 열거돼 매칭됐고, 화면 전체를 덮는 그 요소에
    /// 위치 쓰기가 시도됐다(read-back 검증이 막아 실제 피해는 없었다).
    /// 캔버스를 소비하면 뒤늦게 열린 진짜 창이 매칭 순서에서 밀리기까지 한다.
    ///
    /// 캡처 단계는 이미 같은 상황을 걸러내고 있었다. 규칙을 새로 만들지 않고
    /// **그 함수를 그대로 재사용한다** — 두 벌로 나뉘면 다시 어긋난다.
    static func restorableWindows(
        bundleID: String, ax: AXWindowAccessing, screens: [ScreenProxy]
    ) -> [AXUIElement] {
        (ax.windows(forBundleID: bundleID) ?? []).filter {
            isRestorableRuntimeWindow(
                bundleID: bundleID, subrole: ax.subrole(of: $0),
                title: ax.title(of: $0), frame: ax.frame(of: $0), screens: screens
            )
        }
    }

    /// 런타임 창이 복원 대상이 될 수 있는지. AX 없이 검증 가능한 순수 함수.
    static func isRestorableRuntimeWindow(
        bundleID: String,
        subrole: String?,
        title: String?,
        frame: CGRect?,
        screens: [ScreenProxy],
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        // 위치를 읽을 수 없는 요소는 옮길 수도 없다.
        guard let frame else { return false }
        let snapshotFrame = SnapshotFrame(
            x: frame.origin.x, y: frame.origin.y,
            width: frame.width, height: frame.height
        )
        return SnapshotManager.isCapturableWindow(
            bundleID: bundleID,
            frame: snapshotFrame,
            subrole: subrole,
            title: title,
            selfBundleID: selfBundleID,
            containingDisplayWidth: SnapshotManager.containingDisplayWidth(
                for: snapshotFrame, screens: screens
            )
        )
    }

    /// snapshot 우선순위로 unconsumed window 하나를 선택하고 consumed로 표시.
    /// 우선순위: exactTitleNonMinimized → exactTitle → windowIndex fallback → first unconsumed → nil
    mutating func nextMatch(
        preferring title: String?, atIndex index: Int
    ) -> (element: AXUIElement, chosenIndex: Int, reason: RestoreMatchReason)? {
        if needsRefresh(preferring: title) { refresh() }
        guard windows.indices.contains(where: { !consumed.contains($0) }) else { return nil }

        let candidates = windows.map { w in
            (title: ax.title(of: w), isMinimized: ax.isMinimized(w))
        }
        guard let (chosen, reason) = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: title, atIndex: index, consumed: consumed
        ) else { return nil }

        consumed.insert(chosen)
        return (windows[chosen], chosen, reason)
    }

    /// 재열거가 필요한 시점:
    ///  1) 미소비 창이 모두 소진됨 — 새로 열린 창이 없으면 매칭 자체가 불가능하다.
    ///  2) 제목이 지정됐는데 일치하는 미소비 창이 없음 — 아직 안 열린 창일 수 있다.
    ///     이때 재열거 없이 진행하면 frameFallback/firstWindow로 **엉뚱한 창**을 옮기게 된다.
    private func needsRefresh(preferring title: String?) -> Bool {
        let unconsumed = windows.indices.filter { !consumed.contains($0) }
        if unconsumed.isEmpty { return true }
        guard let title, !title.isEmpty else { return false }
        return !unconsumed.contains { ax.title(of: windows[$0]) == title }
    }

    /// AX 창 목록을 다시 열거해 새로 나타난 창만 뒤에 덧붙인다. 기존 인덱스는 보존된다.
    private mutating func refresh() {
        let latest = AppWindowMatchSession.restorableWindows(
            bundleID: bundleID, ax: ax, screens: screens
        )
        var added = 0
        for w in latest where !windows.contains(where: { CFEqual($0, w) }) {
            windows.append(w)
            added += 1
        }
        if added > 0 {
            print("[Restore] Re-enumerated [\(bundleID)] +\(added) new window(s), total=\(windows.count)")
        }
    }

    var totalCount: Int { windows.count }

    // MARK: - Testable pure matching logic (AX 없이 unit test 가능)

    /// snapshot 우선순위 매칭 로직. AX 없이 테스트 가능한 순수 함수.
    static func selectIndex(
        from candidates: [(title: String?, isMinimized: Bool)],
        preferring preferredTitle: String?,
        atIndex index: Int,
        consumed: Set<Int>
    ) -> (chosenIndex: Int, reason: RestoreMatchReason)? {
        let available = candidates.indices.filter { !consumed.contains($0) }
        guard !available.isEmpty else { return nil }
        let titleUsable = preferredTitle != nil && !preferredTitle!.isEmpty
        if titleUsable, let t = preferredTitle {
            if let i = available.first(where: { candidates[$0].title == t && !candidates[$0].isMinimized }) {
                return (i, .exactTitleNonMinimized)
            }
            if let i = available.first(where: { candidates[$0].title == t }) {
                return (i, .exactTitle)
            }
        }
        if available.contains(index) { return (index, .frameFallback) }
        return (available[0], .firstWindow)
    }
}
