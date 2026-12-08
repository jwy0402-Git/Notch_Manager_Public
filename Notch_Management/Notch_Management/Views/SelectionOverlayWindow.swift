import AppKit

// MARK: - SelectionOverlayPanel
// canBecomeKey = true 를 반환해야 .borderless 윈도우에서도 키보드 이벤트(ESC 등)를 받을 수 있음

private final class SelectionOverlayPanel: NSPanel {
    override var canBecomeKey:  Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - SelectionOverlayController
// 전체화면 반투명 오버레이를 띄우고 마우스 드래그로 캡처 영역을 선택합니다.
// 선택 완료(마우스 업) → onSelect(CGRect) 콜백 (글로벌 스크린 좌표, y-up)
// ESC 또는 취소    → onSelect(nil)

final class SelectionOverlayController: NSObject {

    private var panels:   [NSPanel] = []
    private var onSelect: (CGRect?) -> Void
    /// 오버레이를 띄우기 전의 전면 앱. 닫을 때 돌려준다.
    private var previousFrontmostApp: NSRunningApplication?

    init(onSelect: @escaping (CGRect?) -> Void) {
        self.onSelect = onSelect
    }

    func show() {
        // ESC를 받으려면 앱을 활성화해야 한다. 닫을 때 원래 전면 앱으로 돌려주지 않으면
        // 직후의 '활성 창 캡처'(메뉴바·단축키)가 Notch Manager 자신을 대상으로 잡는다.
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousFrontmostApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? nil : frontmost
        NSApp.activate(ignoringOtherApps: true)
        // 모든 스크린에 오버레이 패널 생성 (다중 모니터 대응)
        for screen in NSScreen.screens {
            let panel = makePanel(for: screen)
            panels.append(panel)
        }
        // 첫 번째 패널을 Key Window 로 승격 → 키보드 이벤트(ESC) 수신
        panels.first?.makeKeyAndOrderFront(nil)
        // 나머지 패널은 그냥 표시
        panels.dropFirst().forEach { $0.orderFront(nil) }
    }

    private func makePanel(for screen: NSScreen) -> NSPanel {
        // contentRect 는 글로벌 스크린 좌표
        let panel = SelectionOverlayPanel(
            contentRect: screen.frame,
            styleMask:   [.borderless, .nonactivatingPanel],
            backing:     .buffered,
            defer:       false
        )
        panel.level              = .screenSaver + 1
        panel.isOpaque           = false
        panel.backgroundColor    = .clear
        panel.hasShadow          = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // 뷰 frame 은 윈도우-로컬 좌표 → 항상 origin = .zero
        let viewFrame = CGRect(origin: .zero, size: screen.frame.size)
        let view      = SelectionView(frame: viewFrame)
        view.screenFrame   = screen.frame   // 글로벌 좌표 (좌표 변환용)
        view.isInteractive = true           // 모든 화면에서 선택 가능
        view.onCommit = { [weak self] rect in
            self?.dismiss(result: rect)
        }
        panel.contentView = view
        return panel
    }

    func dismiss(result: CGRect?) {
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        NSCursor.arrow.set()
        if let previous = previousFrontmostApp, !previous.isTerminated {
            previous.activate()
        }
        previousFrontmostApp = nil
        // orderOut 은 비동기적으로 처리되므로, ScreenCaptureKit 이 캡처를 시작하기 전에
        // 오버레이 창이 화면에서 완전히 사라질 시간을 확보 (~2 렌더 프레임)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            onSelect(result)
        }
    }
}

// MARK: - SelectionView

final class SelectionView: NSView {

    // 이 뷰가 속한 스크린의 글로벌 프레임 (좌표 변환에 사용)
    var screenFrame: CGRect = .zero
    var isInteractive: Bool = true
    var onCommit: ((CGRect?) -> Void)?

    private var startPoint:   CGPoint = .zero
    private var currentPoint: CGPoint = .zero
    private var isDragging:   Bool    = false

    private let overlayColor        = NSColor.black.withAlphaComponent(0.45)
    private let selectionBorderColor = NSColor.white.withAlphaComponent(0.9)

    // 뷰-로컬 좌표 기준 선택 영역
    private var selectionRect: CGRect {
        guard isDragging else { return .zero }
        return CGRect(
            x:      min(startPoint.x, currentPoint.x),
            y:      min(startPoint.y, currentPoint.y),
            width:  abs(currentPoint.x - startPoint.x),
            height: abs(currentPoint.y - startPoint.y)
        )
    }

    // MARK: - First Responder / 커서

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard isInteractive, let win = window else { return }
        NSCursor.crosshair.set()
        // 키보드 이벤트(ESC)를 받으려면 이 뷰가 First Responder 이어야 함
        win.makeFirstResponder(self)
    }

    // MARK: - 마우스 이벤트

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        startPoint   = convert(event.locationInWindow, from: nil)
        currentPoint = startPoint
        isDragging   = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive, isDragging else { return }
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isInteractive, isDragging else { return }
        currentPoint = convert(event.locationInWindow, from: nil)

        // ⚠️ selectionRect 는 isDragging=true 일 때만 유효한 값을 반환한다.
        // isDragging=false 로 바꾸기 전에 반드시 rect를 먼저 읽어야 한다.
        let r = selectionRect
        isDragging   = false
        needsDisplay = true

        guard r.width > 4, r.height > 4 else {
            onCommit?(nil)
            return
        }
        onCommit?(convertToScreenCoordinates(r))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // ESC
            isDragging = false
            needsDisplay = true
            onCommit?(nil)
        }
    }

    // MARK: - 드로잉

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 전체 반투명 오버레이
        overlayColor.setFill()
        NSBezierPath.fill(bounds)

        let r = selectionRect
        if r.width > 1, r.height > 1 {
            // 선택 영역: 투명하게 뚫어서 실제 화면처럼 보이게
            ctx.setBlendMode(.clear)
            ctx.fill(r)
            ctx.setBlendMode(.normal)

            // 점선 테두리
            let border = NSBezierPath(rect: r)
            border.lineWidth = 1.5
            selectionBorderColor.setStroke()
            border.stroke()

            drawSizeLabel(for: r)
        } else if !isDragging {
            drawHintText()
        }
    }

    private func drawSizeLabel(for rect: CGRect) {
        let label = String(format: "%.0f × %.0f", rect.width, rect.height)
        let attrs: [NSAttributedString.Key: Any] = [
            .font:            NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let sz     = label.size(withAttributes: attrs)
        var origin = CGPoint(x: rect.minX + 4, y: rect.maxY + 4)
        if origin.y + sz.height > bounds.maxY - 4 {
            origin.y = max(2, rect.minY - sz.height - 4)
        }
        label.draw(at: origin, withAttributes: attrs)
    }

    private func drawHintText() {
        let text = "드래그하여 캡처 영역을 선택  •  ESC: 취소"
        let attrs: [NSAttributedString.Key: Any] = [
            .font:            NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75),
        ]
        let sz     = text.size(withAttributes: attrs)
        let origin = CGPoint(x: (bounds.width  - sz.width)  / 2,
                             y: (bounds.height - sz.height) / 2)
        text.draw(at: origin, withAttributes: attrs)
    }

    // MARK: - 좌표 변환
    // NSView 로컬 좌표(y-up, 윈도우 원점) → 글로벌 스크린 좌표(y-up)

    private func convertToScreenCoordinates(_ rect: CGRect) -> CGRect {
        guard let win = window else { return rect }
        let winRect = convert(rect, to: nil)        // 뷰 → 윈도우 좌표
        return win.convertToScreen(winRect)          // 윈도우 → 스크린 좌표
    }
}
