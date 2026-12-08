import AppKit

// MARK: - FileTrayDropContainerView
//
// NSHostingView 의 부모(contentView)로 배치되어 패널이 생성되는 순간부터
// 파일 드롭 타입을 AppKit 레벨에서 등록한다.
// SwiftUI 렌더 타이밍(lazy)과 무관하게 드롭을 항상 수신할 수 있다.
//
// 일반 마우스 이벤트는 hitTest 를 통해 자동으로 NSHostingView (자식) 로 전달된다.
// 드래그 목적지 탐색은 hitTest 를 사용하지 않으므로 이 뷰가 항상 후보가 된다.
// FileTrayView 가 표시 중이면 더 깊은 SwiftUI .onDrop 이 우선 처리한다.

final class FileTrayDropContainerView: NSView {

    var onFileDrop: (([URL]) -> Void)?
    var onDragEnter: (() -> Void)?
    var onDragExit:  (() -> Void)?
    // 오버레이가 드래그를 가로챌 때(web 탭)는 destination switch이므로 exit 신호 무시
    var overlayWillIntercept: () -> Bool = { false }
    var isInternalDragActive: () -> Bool = { false }
    private var acceptsCurrentDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([
            .fileURL,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType")
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsCurrentDrag = shouldAccept(sender)
        guard acceptsCurrentDrag else { return [] }
        onDragEnter?()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsCurrentDrag else { return [] }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard acceptsCurrentDrag else { return }
        acceptsCurrentDrag = false
        if !overlayWillIntercept() { onDragExit?() }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsCurrentDrag && shouldAccept(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsCurrentDrag, shouldAccept(sender) else { return false }
        let pb = sender.draggingPasteboard
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              !urls.isEmpty else { return false }
        DispatchQueue.main.async { self.onFileDrop?(urls) }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        super.concludeDragOperation(sender)
        guard acceptsCurrentDrag else { return }
        acceptsCurrentDrag = false
        onDragExit?()
    }

    private func shouldAccept(_ sender: NSDraggingInfo) -> Bool {
        guard !isInternalDragActive() else { return false }
        return NotchFileDragPolicy.shouldHandleAsExternalFileDrag(
            pasteboardTypes: sender.draggingPasteboard.types ?? [],
            draggingSourceIsLocal: sender.draggingSource != nil
        )
    }
}

// MARK: - FileDropOverlayView
//
// FileTrayDropContainerView 의 마지막 subview(z-order 최상위)로 배치된다.
// 파일 드래그 중에만 hitTest 에서 자신을 반환해 WKWebView 등이 드롭을 먼저
// 처리하지 못하도록 선점한다. 일반 클릭·스크롤 이벤트는 nil 반환으로 통과시킨다.
// FileTray 탭이 이미 활성 상태이면 shouldIntercept 가 false 를 반환해
// FileTrayView.onDrop 이 기존대로 동작하도록 위임한다.

final class FileDropOverlayView: NSView {

    var onFileDrop: (([URL]) -> Void)?
    var shouldIntercept: () -> Bool = { true }
    var getDragState:    () -> Bool = { false }
    var onDragEnter: (() -> Void)?
    var onDragExit:  (() -> Void)?
    var isInternalDragActive: () -> Bool = { false }
    private var acceptsCurrentDrag = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([
            .fileURL,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            NSPasteboard.PasteboardType("public.folder")
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shouldIntercept() && getDragState() else { return nil }
        return super.hitTest(point)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsCurrentDrag = shouldAccept(sender)
        guard acceptsCurrentDrag else { return [] }
        onDragEnter?()
        return .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsCurrentDrag else { return [] }
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        guard acceptsCurrentDrag else { return }
        acceptsCurrentDrag = false
        onDragExit?()
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsCurrentDrag && shouldAccept(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsCurrentDrag, shouldAccept(sender) else { return false }
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard
            .readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              !urls.isEmpty else { return false }
        DispatchQueue.main.async { self.onFileDrop?(urls) }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        super.concludeDragOperation(sender)
        guard acceptsCurrentDrag else { return }
        acceptsCurrentDrag = false
        onDragExit?()
    }

    private func shouldAccept(_ sender: NSDraggingInfo) -> Bool {
        guard !isInternalDragActive() else { return false }
        return NotchFileDragPolicy.shouldHandleAsExternalFileDrag(
            pasteboardTypes: sender.draggingPasteboard.types ?? [],
            draggingSourceIsLocal: sender.draggingSource != nil
        )
    }
}
