import AppKit
import Combine

@MainActor
final class ScreenshotWorkflowController: ObservableObject {
    private let thumbnail = FloatingScreenshotThumbnailController()

    func process(
        image: NSImage,
        store: ScreenshotStore,
        mode: ScreenshotWorkflowMode
    ) {
        let item = mode.savesPermanently
            ? store.addImage(image)
            : store.makeTransientItem(image)

        guard let item else {
            if mode.copiesToClipboard { store.copyImageToClipboard(image) }
            return
        }
        if mode.copiesToClipboard { store.copyToClipboard(item) }
        thumbnail.show(item: item, isDraggable: mode.enablesDrag)
    }
}

@MainActor
final class FloatingScreenshotThumbnailController: NSObject {
    private var panel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?

    func show(
        item: ScreenshotStore.ScreenshotItem,
        isDraggable: Bool,
        duration: TimeInterval = 6
    ) {
        close()
        guard let writer = ScreenshotPasteboardWriter(url: item.url, image: item.image) else { return }

        let view = FloatingScreenshotThumbnailView(
            image: item.image,
            writer: writer,
            isDraggable: isDraggable
        )
        view.onSuccessfulDrop = { [weak self] in self?.close() }

        let size = thumbnailSize(for: item.image)
        let panel = makePanel(size: size)
        panel.contentView = view
        position(panel)
        panel.orderFrontRegardless()
        self.panel = panel

        let work = DispatchWorkItem { [weak self] in self?.close() }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func close() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func makePanel(size: NSSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        return panel
    }

    private func thumbnailSize(for image: NSImage) -> NSSize {
        let ratio = max(0.5, min(2.2, image.size.width / max(1, image.size.height)))
        return NSSize(width: 96 * ratio, height: 96)
    }

    private func position(_ panel: NSPanel) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 24, y: visible.minY + 24))
    }
}

final class FloatingScreenshotThumbnailView: NSView, NSDraggingSource {
    var onSuccessfulDrop: (() -> Void)?
    private let image: NSImage
    private let writer: ScreenshotPasteboardWriter
    private let isDraggable: Bool
    private var mouseDownEvent: NSEvent?
    private var isDragging = false

    init(image: NSImage, writer: ScreenshotPasteboardWriter, isDraggable: Bool) {
        self.image = image
        self.writer = writer
        self.isDraggable = isDraggable
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggable, !isDragging, let down = mouseDownEvent else { return }
        let delta = hypot(
            event.locationInWindow.x - down.locationInWindow.x,
            event.locationInWindow.y - down.locationInWindow.y
        )
        guard delta >= 3 else { return }
        isDragging = true
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { .copy }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        isDragging = false
        mouseDownEvent = nil
        if operation != [] { onSuccessfulDrop?() }
    }
}
