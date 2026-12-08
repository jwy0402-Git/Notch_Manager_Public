import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - 태블릿 입력 → Mac(v0.1.4 B1)
//
// macOS는 앱이 만든 디스플레이에 "진짜 터치"를 넣는 방법을 주지 않는다. 그래서 터치·펜은 마우스로 옮긴다:
//   한 손가락·펜 = 누르고 끌기(왼쪽 버튼) · 펜 옆 버튼 = 오른쪽 버튼 · 떠 있는 펜 = 포인터 이동 · scroll = 휠(픽셀 단위).
// 두 손가락 스크롤·길게 눌러 오른쪽 클릭 같은 몸짓 해석은 태블릿이 한다 — 여기는 받은 것을 그대로 옮긴다.
// 이벤트를 넣으려면 손쉬운 사용 권한이 필요하다(없으면 조용히 버리고 `permitted`가 false).

nonisolated final class WorkspaceInputInjector: @unchecked Sendable {
    private let displayID: CGDirectDisplayID
    private let source = CGEventSource(stateID: .hidSystemState)
    /// 지금 누르고 있는 버튼(끊길 때 떼어 준다).
    private var held: CGMouseButton?
    private var lastPoint = CGPoint.zero
    private var lastClick = (time: Date.distantPast, point: CGPoint.zero, count: 0)

    init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    static var permitted: Bool { AXIsProcessTrusted() }

    func handle(_ input: BridgeDisplayInput) {
        guard Self.permitted else { return }
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = BridgeDisplayPlanner.point(x: input.x, y: input.y, in: bounds)
        // 첫 번째 손가락만 포인터다(나머지 손가락의 몸짓은 태블릿이 scroll로 바꿔 보낸다).
        guard input.pointer == 0 || input.action == .scroll else { return }
        let secondary = input.buttons & 2 != 0
        switch input.action {
        case .down:
            release(at: point)
            let button: CGMouseButton = secondary ? .right : .left
            // 같은 자리를 빠르게 다시 누르면 두 번·세 번 누르기다.
            let now = Date()
            let near = abs(point.x - lastClick.point.x) < 6 && abs(point.y - lastClick.point.y) < 6
            let count = now.timeIntervalSince(lastClick.time) < 0.4 && near ? min(lastClick.count + 1, 3) : 1
            lastClick = (now, point, count)
            post(button == .left ? .leftMouseDown : .rightMouseDown, point, button, pressure: input.pressure, clicks: count)
            held = button
        case .move:
            if let held {
                post(held == .left ? .leftMouseDragged : .rightMouseDragged, point, held, pressure: input.pressure, clicks: lastClick.count)
            } else {
                post(.mouseMoved, point, .left, pressure: 0, clicks: 0)
            }
        case .hover:
            if held == nil { post(.mouseMoved, point, .left, pressure: 0, clicks: 0) }
        case .up, .cancel:
            release(at: point)
        case .scroll:
            guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(input.deltaY), wheel2: Int32(input.deltaX), wheel3: 0) else { return }
            event.location = point
            event.post(tap: .cghidEventTap)
        }
        lastPoint = point
    }

    /// 흐름이 끊겼다 — 누른 채로 남지 않게 뗀다.
    func reset() { release(at: lastPoint) }

    private func release(at point: CGPoint) {
        guard let button = held else { return }
        held = nil
        post(button == .left ? .leftMouseUp : .rightMouseUp, point, button, pressure: 0, clicks: lastClick.count)
    }

    private func post(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton, pressure: UInt16, clicks: Int) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        if clicks > 0 { event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        if pressure > 0 { event.setDoubleValueField(.mouseEventPressure, value: Double(pressure) / 65535) }
        event.post(tap: .cghidEventTap)
    }
}
