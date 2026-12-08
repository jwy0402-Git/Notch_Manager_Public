// QA 도구 — 실제 마우스 이벤트(CGEvent hidSystemState)와 AX 프레임 조회.
//   qatool move x y
//   qatool path x1 y1 x2 y2 ms [hz]      직선 이동(이벤트를 hz로 게시)
//   qatool click x y
//   qatool pos
//   qatool axnav <pid> [minY maxY]       버튼 AX 프레임(CG 좌표) — 탭 바 칩 위치·고정 여부 확인
//   qatool click x y [cmd|shift]         (B2) 수정 키 클릭
//   qatool axfind <pid> <글자> · axset <pid> <글자> <값> · key <키코드…> · axping <pid> <초>   (B2)
//   qatool axpress <pid> <글자> [n]      (B3 수리) 제목·설명에 글자가 든 n번째(기본 0) 버튼·메뉴 항목·체크박스를 AXPress — 찾았을 때만
//   qatool axtexts <pid> [글자]          (B3 수리) 정적 텍스트·버튼 문구 목록(창 내용 확인용)
//   qatool axsetv <pid> <현재 값 글자> <새 값>   (B3 수리 2차) 현재 값에 글자가 든 첫 텍스트 필드의 값을 바꾼다(같은 설명의 필드가 여럿일 때)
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

func click(_ p: CGPoint, flags: CGEventFlags = []) {
    move(p); usleep(60_000)
    let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
    down?.setIntegerValueField(.mouseEventClickState, value: 1)
    down?.flags = flags
    down?.post(tap: .cghidEventTap)
    usleep(70_000)
    let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    up?.setIntegerValueField(.mouseEventClickState, value: 1)
    up?.flags = flags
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

/// 제목·설명·플레이스홀더에 글자가 들어간 첫 텍스트 필드의 값을 바꾼다(입력기와 무관). 이후 key 49 51로 변경을 알린다.
func axset(pid: pid_t, needle: String, value: String) {
    let app = AXUIElementCreateApplication(pid)
    var target: AXUIElement?
    walk(app, depth: 0) { element in
        guard target == nil else { return }
        let role: String = axValue(element, kAXRoleAttribute) ?? ""
        guard role == kAXTextFieldRole as String else { return }
        let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].compactMap { (a: String) -> String? in axValue(element, a) }
        if texts.contains(where: { $0.contains(needle) }) { target = element }
    }
    guard let target else { print("not found"); return }
    AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    print("set:", AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, value as CFString).rawValue)
}

func axsetv(pid: pid_t, needle: String, value: String) {
    let app = AXUIElementCreateApplication(pid)
    var target: AXUIElement?
    walk(app, depth: 0) { element in
        guard target == nil else { return }
        let role: String = axValue(element, kAXRoleAttribute) ?? ""
        guard role == kAXTextFieldRole as String, let current: String = axValue(element, kAXValueAttribute), current.contains(needle) else { return }
        target = element
    }
    guard let target else { print("not found"); return }
    AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    print("set:", AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, value as CFString).rawValue)
}

/// 가상 키(입력기와 무관한 키 코드) — 49 space, 51 delete, 36 return, 53 escape.
func key(_ code: CGKeyCode) {
    CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
    usleep(30_000)
    CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
    usleep(50_000)
}

/// 메인 스레드 응답 — 앱 요소의 창 목록 AX 질의(앱 메인 런루프가 답한다) 지연을 100ms마다 잰다.
func axping(pid: pid_t, seconds: Double) {
    let app = AXUIElementCreateApplication(pid)
    var samples: [Double] = []
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        let t = Date()
        var value: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        samples.append(Date().timeIntervalSince(t) * 1000)
        usleep(100_000)
    }
    let sorted = samples.sorted()
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    print(String(format: "axping n=%d avg=%.1fms p95=%.1fms max=%.1fms >100ms=%d >250ms=%d", samples.count,
                 samples.reduce(0, +) / Double(max(samples.count, 1)), p95, sorted.last ?? 0,
                 samples.filter { $0 > 100 }.count, samples.filter { $0 > 250 }.count))
}

/// 글자가 든 n번째 누를 수 있는 요소에 AXPress. 못 찾으면 아무것도 누르지 않는다(다른 앱에 입력되는 일 방지).
func axpress(pid: pid_t, needle: String, index: Int) {
    let app = AXUIElementCreateApplication(pid)
    var matches: [AXUIElement] = []
    walk(app, depth: 0) { element in
        let role: String = axValue(element, kAXRoleAttribute) ?? ""
        guard [kAXButtonRole, kAXMenuItemRole, kAXCheckBoxRole, kAXMenuButtonRole, kAXPopUpButtonRole, kAXRadioButtonRole].map({ $0 as String }).contains(role) else { return }
        let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { (a: String) -> String? in axValue(element, a) }
        if texts.contains(where: { $0.contains(needle) }) { matches.append(element) }
    }
    guard index < matches.count else { print("not found (\(matches.count))"); exit(2) }
    let result = AXUIElementPerformAction(matches[index], kAXPressAction as CFString)
    print("press:", result.rawValue, "of", matches.count)
}

func axtexts(pid: pid_t, needle: String?) {
    let app = AXUIElementCreateApplication(pid)
    var lines: [String] = []
    walk(app, depth: 0) { element in
        let role: String = axValue(element, kAXRoleAttribute) ?? ""
        let texts = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].compactMap { (a: String) -> String? in axValue(element, a) }.filter { !$0.isEmpty }
        guard !texts.isEmpty else { return }
        let line = "\(role): \(texts.joined(separator: " | "))".replacingOccurrences(of: "\n", with: " ")
        if needle == nil || line.contains(needle!) { lines.append(line) }
    }
    for line in lines { print(line) }
}

let args = CommandLine.arguments.dropFirst().map { $0 }
func num(_ i: Int) -> CGFloat { CGFloat(Double(args[i]) ?? 0) }
switch args.first {
case "move": move(CGPoint(x: num(1), y: num(2)))
case "path": path(from: CGPoint(x: num(1), y: num(2)), to: CGPoint(x: num(3), y: num(4)),
                  ms: Double(args[5]) ?? 500, hz: args.count > 6 ? Double(args[6]) ?? 120 : 120)
case "click": click(CGPoint(x: num(1), y: num(2)), flags: args.count > 3 ? (args[3] == "cmd" ? .maskCommand : .maskShift) : [])
case "pos":
    let p = CGEvent(source: nil)?.location ?? .zero
    print(String(format: "%.1f %.1f", p.x, p.y))
case "axfind": axfind(pid: pid_t(args[1]) ?? 0, needle: args[2])
case "rclick": rclick(CGPoint(x: num(1), y: num(2)))
case "axset": axset(pid: pid_t(args[1]) ?? 0, needle: args[2], value: args[3])
case "axsetv": axsetv(pid: pid_t(args[1]) ?? 0, needle: args[2], value: args[3])
case "key": for code in args.dropFirst() { key(CGKeyCode(code) ?? 0) }
case "axping": axping(pid: pid_t(args[1]) ?? 0, seconds: Double(args[2]) ?? 30)
case "axpress": axpress(pid: pid_t(args[1]) ?? 0, needle: args[2], index: args.count > 3 ? Int(args[3]) ?? 0 : 0)
case "axtexts": axtexts(pid: pid_t(args[1]) ?? 0, needle: args.count > 2 ? args[2] : nil)
case "axnav": axnav(pid: pid_t(args[1]) ?? 0, minY: args.count > 2 ? num(2) : 30, maxY: args.count > 3 ? num(3) : 90)
default: print("usage"); exit(64)
}
usleep(80_000)
