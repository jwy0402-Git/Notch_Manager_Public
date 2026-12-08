// QA 도구 — 실제 마우스 이벤트(CGEvent hidSystemState)와 AX 프레임 조회.
//   qatool move x y
//   qatool path x1 y1 x2 y2 ms [hz]      직선 이동(이벤트를 hz로 게시)
//   qatool click x y
//   qatool pos
//   qatool axnav <pid> [minY maxY]       버튼 AX 프레임(CG 좌표) — 탭 바 칩 위치·고정 여부 확인
import AppKit
import ApplicationServices
import Foundation

let source = CGEventSource(stateID: .hidSystemState)

func post(_ type: CGEventType, _ p: CGPoint) {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func move(_ p: CGPoint) { post(.mouseMoved, p) }

func path(from a: CGPoint, to b: CGPoint, ms: Double, hz: Double) {
    let steps = max(Int(ms / 1000 * hz), 1)
    let interval = 1.0 / hz
    let start = Date()
    for i in 0...steps {
        let t = Double(i) / Double(steps)
        move(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        let target = start.addingTimeInterval(Double(i + 1) * interval)
        let wait = target.timeIntervalSinceNow
        if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
    }
}

func click(_ p: CGPoint) {
    move(p); usleep(60_000)
    let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
    down?.setIntegerValueField(.mouseEventClickState, value: 1)
    down?.post(tap: .cghidEventTap)
    usleep(70_000)
    let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    up?.setIntegerValueField(.mouseEventClickState, value: 1)
    up?.post(tap: .cghidEventTap)
}

func axValue<T>(_ element: AXUIElement, _ attribute: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? T
}

func frame(of element: AXUIElement) -> CGRect? {
    guard let posValue: AXValue = axValue(element, kAXPositionAttribute),
          let sizeValue: AXValue = axValue(element, kAXSizeAttribute) else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(posValue, .cgPoint, &origin)
    AXValueGetValue(sizeValue, .cgSize, &size)
    return CGRect(origin: origin, size: size)
}

func walk(_ element: AXUIElement, depth: Int, visit: (AXUIElement) -> Void) {
    guard depth < 40 else { return }
    visit(element)
    let children: [AXUIElement] = axValue(element, kAXChildrenAttribute) ?? []
    for child in children { walk(child, depth: depth + 1, visit: visit) }
}

func axnav(pid: pid_t, minY: CGFloat, maxY: CGFloat) {
    let app = AXUIElementCreateApplication(pid)
    var rows: [(CGRect, String, String)] = []
    walk(app, depth: 0) { element in
        let role: String = axValue(element, kAXRoleAttribute) ?? ""
        guard role == kAXButtonRole as String, let f = frame(of: element), f.minY >= minY, f.maxY <= maxY else { return }
        let label: String = axValue(element, kAXDescriptionAttribute) ?? axValue(element, kAXTitleAttribute) ?? ""
        let selected: Bool = axValue(element, kAXSelectedAttribute) ?? false
        rows.append((f, label, selected ? "selected" : ""))
    }
    for (f, label, sel) in rows.sorted(by: { $0.0.minX < $1.0.minX }) {
        print(String(format: "%.1f %.1f %.1f %.1f", f.minX, f.minY, f.width, f.height), label, sel)
    }
}

/// 제목·값·설명에 글자가 들어간 요소의 프레임(첫 번째) — "x y w h role text"
func axfind(pid: pid_t, needle: String) {
    let app = AXUIElementCreateApplication(pid)
    var found: [(CGRect, String, String)] = []
    walk(app, depth: 0) { element in
        let texts = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { (attr: String) -> String? in
            let value: String? = axValue(element, attr); return value }
        guard let text = texts.first(where: { $0.contains(needle) }), let f = frame(of: element), f.width > 0 else { return }
        found.append((f, axValue(element, kAXRoleAttribute) ?? "", text))
    }
    for (f, role, text) in found.prefix(8) {
        print(String(format: "%.1f %.1f %.1f %.1f", f.minX, f.minY, f.width, f.height), role, text.replacingOccurrences(of: "\n", with: " "))
    }
}

func rclick(_ p: CGPoint) {
    move(p); usleep(60_000)
    CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: p, mouseButton: .right)?.post(tap: .cghidEventTap)
    usleep(70_000)
    CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: p, mouseButton: .right)?.post(tap: .cghidEventTap)
}

let args = CommandLine.arguments.dropFirst().map { $0 }
func num(_ i: Int) -> CGFloat { CGFloat(Double(args[i]) ?? 0) }
switch args.first {
case "move": move(CGPoint(x: num(1), y: num(2)))
case "path": path(from: CGPoint(x: num(1), y: num(2)), to: CGPoint(x: num(3), y: num(4)),
                  ms: Double(args[5]) ?? 500, hz: args.count > 6 ? Double(args[6]) ?? 120 : 120)
case "click": click(CGPoint(x: num(1), y: num(2)))
case "pos":
    let p = CGEvent(source: nil)?.location ?? .zero
    print(String(format: "%.1f %.1f", p.x, p.y))
case "axfind": axfind(pid: pid_t(args[1]) ?? 0, needle: args[2])
case "rclick": rclick(CGPoint(x: num(1), y: num(2)))
case "axnav": axnav(pid: pid_t(args[1]) ?? 0, minY: args.count > 2 ? num(2) : 30, maxY: args.count > 3 ? num(3) : 90)
default: print("usage"); exit(64)
}
usleep(80_000)
