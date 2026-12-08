import AppKit

@MainActor
final class CaptureDebugOverlayController {
    private var panel: NSPanel?

    func preview(
        quartzBounds: CGRect,
        label: String,
        primaryDisplayHeight: CGFloat
    ) async {
        close()
        let cocoaBounds = CGRect(
            x: quartzBounds.minX,
            y: primaryDisplayHeight - quartzBounds.maxY,
            width: quartzBounds.width,
            height: quartzBounds.height
        )
        let panel = NSPanel(
            contentRect: cocoaBounds,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        panel.contentView = CaptureDebugOverlayView(frame: cocoaBounds, label: label)
        panel.orderFrontRegardless()
        self.panel = panel

        try? await Task.sleep(nanoseconds: 650_000_000)
        close()
        try? await Task.sleep(nanoseconds: 80_000_000)
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class CaptureDebugOverlayView: NSView {
    private let label: String

    init(frame: NSRect, label: String) {
        self.label = label
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemYellow.withAlphaComponent(0.08).setFill()
        bounds.fill()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
        path.lineWidth = 4
        NSColor.systemYellow.setStroke()
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.black,
            .backgroundColor: NSColor.systemYellow,
        ]
        label.draw(at: NSPoint(x: 8, y: max(8, bounds.height - 28)), withAttributes: attributes)
    }
}
