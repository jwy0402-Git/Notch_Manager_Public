import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// WindowPositioningService는 다른 앱의 창을 실제로 움직인다. 감사(2026-07-30) 기준
// 커버리지 8.50%였고, 검증되지 않은 부분은 부작용 자체가 아니라 그 앞의 판단이었다 —
// 권한이 없을 때 쓰기를 시도하는가, 앱이 안 떴을 때와 창이 없을 때를 구분하는가,
// 어느 창을 고르는가, 이동이 실제로 반영됐는지 확인하는가.
//
// 그 판단이 틀리면 사용자의 **엉뚱한 창**이 움직인다. 복원은 되돌리기 어려우므로
// 순서와 선택 규칙을 결정론적으로 고정한다.
//
// AXUIElement는 추상화하지 않았다. AXUIElementCreateApplication(pid)가 pid마다
// 구별되는 안정적인 객체를 주므로, 가짜 pid로 만든 element를 페이크의 키로 쓴다.

// MARK: - 페이크

private func element(_ id: pid_t) -> AXUIElement {
    AXUIElementCreateApplication(id)
}

private final class FakeAXAccessor: AXWindowAccessing, @unchecked Sendable {

    struct WindowState {
        var title: String?
        var isMinimized: Bool
        var frame: CGRect
        /// 데스크탑 캔버스를 재현할 때 "AXDesktopWindow"를 넣는다.
        var subrole: String? = "AXStandardWindow"
    }

    enum Write: Equatable {
        case position(pid: pid_t, point: CGPoint)
        case size(pid: pid_t, size: CGSize)
        case minimized(pid: pid_t, value: Bool)
    }

    var trusted = true
    var promptResult = false
    private(set) var promptCount = 0
    private(set) var writes: [Write] = []

    /// 실행 중인 앱만 창 목록을 돌려준다. 등록되지 않은 bundleID는 nil(=미실행).
    private var running: [String: [pid_t]] = [:]
    private var states: [pid_t: WindowState] = [:]

    /// 쓰기 실패를 주입한다. nil이면 성공.
    var positionFailure: Bool = false
    var sizeFailure: Bool = false
    var minimizeFailure: Bool = false
    /// frame read-back을 막는다 — read 불가 상황 재현.
    var frameReadable: Bool = true
    /// 쓰기를 상태에 반영할지. false면 "썼는데 창이 안 움직인 앱"을 재현한다.
    var appliesWrites: Bool = true
    /// 쓰기 반영 시 크기를 이 값만큼 스냅한다(Terminal의 글자 격자 흉내).
    var sizeSnap: CGFloat = 0

    func register(bundleID: String, windows: [(pid: pid_t, title: String?, minimized: Bool)]) {
        running[bundleID] = windows.map(\.pid)
        for w in windows {
            states[w.pid] = WindowState(title: w.title, isMinimized: w.minimized,
                                        frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        }
    }

    /// 앱은 실행 중이지만 창을 못 읽는 상태.
    func registerRunningWithoutWindows(bundleID: String) {
        running[bundleID] = []
    }

    /// 이미 등록된 앱에 창을 덧붙인다 — 재열거 시 새 창이 나타나는 상황.
    func appendWindow(bundleID: String, pid: pid_t, title: String?, minimized: Bool = false) {
        running[bundleID, default: []].append(pid)
        states[pid] = WindowState(title: title, isMinimized: minimized,
                                  frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    func state(of pid: pid_t) -> WindowState? { states[pid] }

    /// 특정 창을 데스크탑 캔버스로 만든다.
    func setSubrole(pid: pid_t, _ value: String?) { states[pid]?.subrole = value }

    /// 창의 실제 frame을 지정한다. 캔버스는 화면 전체를 덮는다.
    func setFrame(pid: pid_t, _ value: CGRect) { states[pid]?.frame = value }

    // MARK: AXWindowAccessing

    func isTrusted() -> Bool { trusted }

    @discardableResult
    func requestTrustWithPrompt() -> Bool {
        promptCount += 1
        return promptResult
    }

    func windows(forBundleID bundleID: String) -> [AXUIElement]? {
        guard let pids = running[bundleID] else { return nil }
        return pids.map(element)
    }

    func title(of element: AXUIElement) -> String? { states[pid(of: element)]?.title }

    func subrole(of element: AXUIElement) -> String? { states[pid(of: element)]?.subrole }

    func isMinimized(_ element: AXUIElement) -> Bool {
        states[pid(of: element)]?.isMinimized ?? false
    }

    func frame(of element: AXUIElement) -> CGRect? {
        guard frameReadable else { return nil }
        return states[pid(of: element)]?.frame
    }

    @discardableResult
    func setPosition(_ element: AXUIElement, to point: CGPoint) -> Bool {
        let id = pid(of: element)
        writes.append(.position(pid: id, point: point))
        guard !positionFailure else { return false }
        if appliesWrites { states[id]?.frame.origin = point }
        return true
    }

    @discardableResult
    func setSize(_ element: AXUIElement, to size: CGSize) -> Bool {
        let id = pid(of: element)
        writes.append(.size(pid: id, size: size))
        guard !sizeFailure else { return false }
        if appliesWrites {
            states[id]?.frame.size = CGSize(width: size.width + sizeSnap,
                                            height: size.height + sizeSnap)
        }
        return true
    }

    @discardableResult
    func setMinimized(_ element: AXUIElement, _ minimized: Bool) -> Bool {
        let id = pid(of: element)
        writes.append(.minimized(pid: id, value: minimized))
        guard !minimizeFailure else { return false }
        if appliesWrites { states[id]?.isMinimized = minimized }
        return true
    }

    /// 등록된 pid 중 이 element와 같은 것을 찾는다. CFEqual이 동일성 판정의 근거다.
    private func pid(of target: AXUIElement) -> pid_t {
        states.keys.first { CFEqual(element($0), target) } ?? -1
    }
}

/// 대기하지 않는 sleeper. 요청된 시간만 기록한다.
private final class RecordingSleeper: AsyncSleeping, @unchecked Sendable {
    private(set) var requested: [TimeInterval] = []
    func sleep(seconds: TimeInterval) async { requested.append(seconds) }
}

private func makeService(
    _ ax: FakeAXAccessor,
    sleeper: AsyncSleeping = RecordingSleeper(),
    mode: RuntimeMode = .app
) -> WindowPositioningService {
    WindowPositioningService(ax: ax, sleeper: sleeper, mode: mode)
}

private let frame = CGRect(x: 100, y: 200, width: 800, height: 600)

// MARK: - 가드 순서

@Suite("WindowPositioning — 쓰기 전에 무엇을 확인하는가")
struct WindowPositioningGuardTests {

    @Test("권한이 없으면 창 목록을 읽지도, 쓰지도 않는다")
    func deniedAccessibilityWritesNothing() {
        let ax = FakeAXAccessor()
        ax.trusted = false
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])

        #expect(makeService(ax).moveWindow(bundleID: "com.test.app", to: frame) == false)
        #expect(ax.writes.isEmpty)
    }

    @Test("앱이 실행 중이 아니면 실패한다")
    func notRunningFails() {
        let ax = FakeAXAccessor()
        #expect(makeService(ax).moveWindow(bundleID: "com.test.absent", to: frame) == false)
        #expect(ax.writes.isEmpty)
    }

    @Test("앱은 떴지만 창이 없으면 실패한다 — 미실행과 구분되는 상태다")
    func runningWithoutWindowsFails() {
        let ax = FakeAXAccessor()
        ax.registerRunningWithoutWindows(bundleID: "com.test.app")
        #expect(makeService(ax).moveWindow(bundleID: "com.test.app", to: frame) == false)
        #expect(ax.writes.isEmpty)
    }

    @Test("정상 경로에서는 위치와 크기를 모두 쓴다")
    func happyPathWritesBoth() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])

        #expect(makeService(ax).moveWindow(bundleID: "com.test.app", to: frame))
        #expect(ax.writes == [
            .position(pid: 101, point: frame.origin),
            .size(pid: 101, size: frame.size)
        ])
    }

    @Test("위치나 크기 중 하나만 실패해도 전체가 실패다", arguments: [true, false])
    func partialWriteFailureIsFailure(positionFails: Bool) {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])
        if positionFails { ax.positionFailure = true } else { ax.sizeFailure = true }

        #expect(makeService(ax).moveWindow(bundleID: "com.test.app", to: frame) == false)
    }

    @Test("테스트 모드에서는 창을 움직이지 않는다", arguments: [RuntimeMode.unitTest, .uiTest])
    func testModeNeverMutates(mode: RuntimeMode) {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])

        let service = makeService(ax, mode: mode)
        #expect(service.moveWindow(bundleID: "com.test.app", to: frame) == false)
        #expect(service.setMinimized(element(101), minimized: true) == false)
        #expect(ax.writes.isEmpty)
    }

    @Test("권한 프롬프트는 시스템에 위임하고 즉시 결과를 그대로 돌려준다")
    func permissionPromptDelegates() {
        let ax = FakeAXAccessor()
        ax.promptResult = true
        #expect(makeService(ax).requestAccessibilityPermission())
        #expect(ax.promptCount == 1)
    }
}

// MARK: - 창 선택

@Suite("WindowPositioning — 어느 창을 움직이는가")
struct WindowSelectionTests {

    private func service(_ windows: [(pid: pid_t, title: String?, minimized: Bool)])
    -> (WindowPositioningService, FakeAXAccessor) {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: windows)
        return (makeService(ax), ax)
    }

    @Test("제목이 일치하고 최소화되지 않은 창을 최우선으로 고른다")
    func prefersExactTitleNonMinimized() {
        let (svc, ax) = service([
            (pid: 101, title: "Doc", minimized: true),
            (pid: 102, title: "Doc", minimized: false)
        ])
        let (ok, reason) = svc.moveWindow(bundleID: "com.test.app", to: frame,
                                          preferringTitle: "Doc", atIndex: 0)
        #expect(ok)
        #expect(reason == .exactTitleNonMinimized)
        #expect(ax.writes.contains(.position(pid: 102, point: frame.origin)))
    }

    @Test("최소화된 창밖에 없으면 제목 일치만으로 고른다")
    func fallsBackToExactTitle() {
        let (svc, ax) = service([
            (pid: 101, title: "Other", minimized: false),
            (pid: 102, title: "Doc", minimized: true)
        ])
        let (_, reason) = svc.moveWindow(bundleID: "com.test.app", to: frame,
                                         preferringTitle: "Doc", atIndex: 0)
        #expect(reason == .exactTitle)
        #expect(ax.writes.contains(.position(pid: 102, point: frame.origin)))
    }

    @Test("제목이 없으면 windowIndex로 떨어진다")
    func fallsBackToIndex() {
        let (svc, ax) = service([
            (pid: 101, title: "A", minimized: false),
            (pid: 102, title: "B", minimized: false)
        ])
        let (_, reason) = svc.moveWindow(bundleID: "com.test.app", to: frame,
                                         preferringTitle: nil, atIndex: 1)
        #expect(reason == .frameFallback)
        #expect(ax.writes.contains(.position(pid: 102, point: frame.origin)))
    }

    @Test("인덱스가 범위를 벗어나면 첫 창으로 떨어진다")
    func fallsBackToFirstWindow() {
        let (svc, ax) = service([(pid: 101, title: "A", minimized: false)])
        let (_, reason) = svc.moveWindow(bundleID: "com.test.app", to: frame,
                                         preferringTitle: nil, atIndex: 7)
        #expect(reason == .firstWindow)
        #expect(ax.writes.contains(.position(pid: 101, point: frame.origin)))
    }

    @Test("빈 제목은 제목 없음과 같게 다룬다")
    func emptyTitleTreatedAsAbsent() {
        let (svc, _) = service([
            (pid: 101, title: "A", minimized: false),
            (pid: 102, title: "B", minimized: false)
        ])
        let (_, reason) = svc.moveWindow(bundleID: "com.test.app", to: frame,
                                         preferringTitle: "", atIndex: 1)
        #expect(reason == .frameFallback)
    }

    @Test("앱이 없으면 실패하고 이유는 firstWindow로 남는다")
    func missingAppReportsFirstWindow() {
        let ax = FakeAXAccessor()
        let (ok, reason) = makeService(ax).moveWindow(bundleID: "com.test.absent", to: frame,
                                                      preferringTitle: "Doc", atIndex: 0)
        #expect(ok == false)
        #expect(reason == .firstWindow)
    }
}

// MARK: - 이동 후 검증

@Suite("WindowPositioning — 이동이 실제로 반영됐는가")
struct WindowValidationTests {

    private func fake(snap: CGFloat = 0) -> FakeAXAccessor {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])
        ax.sizeSnap = snap
        return ax
    }

    @Test("적용된 frame을 read-back해 검증한다")
    func validatesAppliedFrame() async {
        let ax = fake()
        let result = await makeService(ax).moveWindowValidated(element(101), to: frame)
        #expect(result.ok)
        #expect(result.validated)
        #expect(result.actualFrame == frame)
    }

    @Test("read-back 전에 대기한다 — 대기 없이 읽으면 이전 값을 본다")
    func waitsBeforeReadBack() async {
        let sleeper = RecordingSleeper()
        _ = await makeService(fake(), sleeper: sleeper).moveWindowValidated(element(101), to: frame)
        #expect(sleeper.requested == [WindowPositioningService.readBackDelaySeconds])
    }

    @Test("크기 스냅은 허용 오차 안이면 성공으로 본다")
    func toleratesSizeSnapping() async {
        let result = await makeService(fake(snap: 12)).moveWindowValidated(element(101), to: frame)
        #expect(result.ok)
        #expect(result.validated)
    }

    @Test("허용 오차를 넘는 어긋남은 실패다")
    func rejectsLargeMismatch() async {
        let result = await makeService(fake(snap: 40)).moveWindowValidated(element(101), to: frame)
        #expect(result.ok == false)
        #expect(result.validated)
    }

    @Test("쓰기 자체가 실패하면 검증하지 않는다")
    func skipsValidationWhenWriteFails() async {
        let ax = fake()
        ax.positionFailure = true
        let sleeper = RecordingSleeper()
        let result = await makeService(ax, sleeper: sleeper).moveWindowValidated(element(101), to: frame)
        #expect(result.ok == false)
        #expect(result.validated == false)
        #expect(result.actualFrame == nil)
        #expect(sleeper.requested.isEmpty)
    }

    @Test("read-back이 불가능하면 낙관적으로 성공 처리하되 미검증으로 표시한다")
    func unreadableFrameIsOptimisticButUnvalidated() async {
        let ax = fake()
        ax.frameReadable = false
        let result = await makeService(ax).moveWindowValidated(element(101), to: frame)
        #expect(result.ok)
        #expect(result.validated == false)
        #expect(result.actualFrame == nil)
    }

    @Test("최소화 상태를 읽고 쓸 수 있다")
    func minimizeRoundTrip() {
        let ax = fake()
        let svc = makeService(ax)
        #expect(svc.isWindowMinimized(element(101)) == false)
        #expect(svc.setMinimized(element(101), minimized: true))
        #expect(svc.isWindowMinimized(element(101)))
    }

    @Test("앱이 최소화 쓰기를 거부하면 false — crash하지 않는다")
    func minimizeRejectionIsReported() {
        let ax = fake()
        ax.minimizeFailure = true
        #expect(makeService(ax).setMinimized(element(101), minimized: true) == false)
    }
}

// MARK: - 매칭 세션

@Suite("AppWindowMatchSession — 같은 창을 두 번 옮기지 않는다")
struct AppWindowMatchSessionTests {

    @Test("창이 없으면 세션이 만들어지지 않는다")
    func noWindowsNoSession() {
        let ax = FakeAXAccessor()
        ax.registerRunningWithoutWindows(bundleID: "com.test.app")
        #expect(AppWindowMatchSession(bundleID: "com.test.app", ax: ax) == nil)
    }

    @Test("앱이 실행 중이 아니어도 세션이 만들어지지 않는다")
    func notRunningNoSession() {
        #expect(AppWindowMatchSession(bundleID: "com.test.absent", ax: FakeAXAccessor()) == nil)
    }

    @Test("한 번 매칭된 창은 다시 매칭되지 않는다")
    func consumedWindowIsNotReused() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [
            (pid: 101, title: "Doc", minimized: false),
            (pid: 102, title: "Doc", minimized: false)
        ])
        var session = AppWindowMatchSession(bundleID: "com.test.app", ax: ax)!

        let first  = session.nextMatch(preferring: "Doc", atIndex: 0)
        let second = session.nextMatch(preferring: "Doc", atIndex: 0)
        #expect(first?.chosenIndex == 0)
        #expect(second?.chosenIndex == 1)
    }

    @Test("미소비 창이 소진되면 nil — 없는 창을 지어내지 않는다")
    func exhaustedSessionReturnsNil() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "Doc", minimized: false)])
        var session = AppWindowMatchSession(bundleID: "com.test.app", ax: ax)!

        #expect(session.nextMatch(preferring: "Doc", atIndex: 0) != nil)
        #expect(session.nextMatch(preferring: "Doc", atIndex: 0) == nil)
    }

    @Test("제목이 일치하는 미소비 창이 없으면 재열거한다 — 아직 안 열린 창일 수 있다")
    func refreshesWhenTitleNotFound() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "First", minimized: false)])
        var session = AppWindowMatchSession(bundleID: "com.test.app", ax: ax)!
        #expect(session.totalCount == 1)

        // 그 사이 두 번째 창이 열렸다.
        ax.appendWindow(bundleID: "com.test.app", pid: 102, title: "Second")

        let match = session.nextMatch(preferring: "Second", atIndex: 0)
        #expect(session.totalCount == 2)
        #expect(match?.chosenIndex == 1)
        #expect(match?.reason == .exactTitleNonMinimized)
    }

    @Test("재열거해도 기존 인덱스는 보존된다 — windowIndex fallback이 계속 유효해야 한다")
    func refreshPreservesExistingIndices() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])
        var session = AppWindowMatchSession(bundleID: "com.test.app", ax: ax)!
        _ = session.nextMatch(preferring: nil, atIndex: 0)   // 인덱스 0 소비

        ax.appendWindow(bundleID: "com.test.app", pid: 102, title: "B")
        let match = session.nextMatch(preferring: nil, atIndex: 1)

        #expect(match?.chosenIndex == 1)
        #expect(session.totalCount == 2)
    }

    @Test("재열거해도 새 창이 없으면 nil로 끝난다")
    func refreshWithoutNewWindowsEndsSession() {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.test.app", windows: [(pid: 101, title: "A", minimized: false)])
        var session = AppWindowMatchSession(bundleID: "com.test.app", ax: ax)!
        _ = session.nextMatch(preferring: nil, atIndex: 0)

        #expect(session.nextMatch(preferring: nil, atIndex: 0) == nil)
        #expect(session.totalCount == 1)
    }
}

// MARK: - 데스크탑 캔버스 (런타임 회귀)

@Suite("AppWindowMatchSession — 데스크탑 캔버스를 창으로 매칭하지 않는다")
struct AppWindowMatchSessionDesktopCanvasTests {

    // 회귀(2026-08-04, 런타임 검증에서 발견):
    // Finder 창을 모두 닫은 상태로 복원하자 데스크탑 캔버스가 창으로 열거돼 매칭됐고,
    // 화면 전체를 덮는 그 요소에 위치 쓰기가 시도됐다. read-back 검증이 실패를 잡아
    // 실제 피해는 없었지만, 캡처 단계에는 있는 필터가 런타임 매칭에는 없었다.
    // 캔버스를 소비하면 뒤늦게 열린 진짜 창이 매칭 순서에서 밀리기까지 한다.
    //
    // 규칙은 새로 만들지 않고 캡처 단계의 함수를 재사용한다. 두 벌로 나뉘면 다시 어긋난다.

    private static let screens = [ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))]

    /// 화면 전체를 덮는 무제목 Finder 창 — 데스크탑 캔버스의 실제 모습이다.
    private func canvasAccessor() -> FakeAXAccessor {
        let ax = FakeAXAccessor()
        ax.register(bundleID: "com.apple.finder", windows: [(pid: 900, title: "", minimized: false)])
        ax.setFrame(pid: 900, CGRect(x: 0, y: 0, width: 1920, height: 1080))
        return ax
    }

    @Test("캔버스만 있으면 세션이 만들어지지 않는다")
    func canvasOnlyMakesNoSession() {
        #expect(AppWindowMatchSession(
            bundleID: "com.apple.finder", ax: canvasAccessor(), screens: Self.screens
        ) == nil)
    }

    @Test("진짜 창과 섞여 있으면 캔버스만 빠진다")
    func canvasIsExcludedFromMatching() {
        let ax = canvasAccessor()
        ax.appendWindow(bundleID: "com.apple.finder", pid: 901, title: "문서")
        var session = AppWindowMatchSession(
            bundleID: "com.apple.finder", ax: ax, screens: Self.screens
        )!

        #expect(session.totalCount == 1)
        #expect(session.nextMatch(preferring: "문서", atIndex: 0) != nil)
        #expect(session.nextMatch(preferring: nil, atIndex: 0) == nil)
    }

    @Test("subrole이 AXDesktopWindow면 제목·크기와 무관하게 제외한다")
    func desktopSubroleIsExcluded() {
        #expect(AppWindowMatchSession.isRestorableRuntimeWindow(
            bundleID: "com.apple.finder", subrole: "AXDesktopWindow", title: "문서",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            screens: Self.screens, selfBundleID: nil
        ) == false)
    }

    @Test("화면을 거의 덮는 무제목 Finder 창은 캔버스로 본다")
    func fullWidthUntitledFinderWindowIsCanvas() {
        #expect(AppWindowMatchSession.isRestorableRuntimeWindow(
            bundleID: "com.apple.finder", subrole: "AXStandardWindow", title: "",
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            screens: Self.screens, selfBundleID: nil
        ) == false)
    }

    @Test("제목이 있는 Finder 창은 화면을 덮어도 복원 대상이다")
    func titledFinderWindowIsRestorable() {
        #expect(AppWindowMatchSession.isRestorableRuntimeWindow(
            bundleID: "com.apple.finder", subrole: "AXStandardWindow", title: "문서",
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            screens: Self.screens, selfBundleID: nil
        ))
    }

    @Test("위치를 읽을 수 없는 요소는 옮길 수도 없으므로 제외한다")
    func unreadableFrameIsExcluded() {
        #expect(AppWindowMatchSession.isRestorableRuntimeWindow(
            bundleID: "com.test.app", subrole: nil, title: "창", frame: nil,
            screens: Self.screens, selfBundleID: nil
        ) == false)
    }

    @Test("자기 자신의 창은 복원 대상이 아니다 — 복원 중 자기 UI를 옮기면 안 된다")
    func selfWindowIsExcluded() {
        #expect(AppWindowMatchSession.isRestorableRuntimeWindow(
            bundleID: "NTS.Notch-Management", subrole: nil, title: "노치",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            screens: Self.screens, selfBundleID: "NTS.Notch-Management"
        ) == false)
    }
}
