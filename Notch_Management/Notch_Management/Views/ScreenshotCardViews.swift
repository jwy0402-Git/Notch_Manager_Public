import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 썸네일 카드

struct ScreenshotThumbnailCard: View {
    let item          : ScreenshotStore.ScreenshotItem
    let isSelected    : Bool
    let dragURLs      : [URL]            // 드래그-아웃 시 내보낼 URL 목록 (다중 선택 포함)
    let onDragOutStart: () -> Void
    let onDragOutEnd  : () -> Void
    let onToggleSelect: () -> Void
    let onCopy        : () -> Void
    let onEdit        : () -> Void
    let onDelete      : () -> Void

    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Image(nsImage: item.thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 155, height: 100)
                .clipped()
                .cornerRadius(DS.Radius.input)

            ScreenshotCardInteraction(
                itemID:         item.id,
                fileURLs:       dragURLs,
                onTap:          { withAnimation(DS.Animation.interactive) { onToggleSelect() } },
                onHoverChange:  { setHover($0) },
                onDragOutStart: onDragOutStart,
                onDragOutEnd:   onDragOutEnd
            )
            .frame(width: 155, height: 100)

            selectionEffects
                .allowsHitTesting(false)

            if isHovered && !isSelected {
                actionButtons
            }
        }
        .frame(width: 155, height: 100)
        .onHover { setHover($0) }
        .help(isSelected ? "선택됨 — 클릭하여 해제" : "클릭하여 선택 · 세로로 끌어 내보내기")
    }

    private var actionButtons: some View {
        HStack(spacing: DS.Spacing.xs) {
            iconBtn("doc.on.clipboard", action: onCopy)
            iconBtn("pencil.and.scribble") {
#if DEBUG
                NSLog("[ScreenshotUI] edit tapped item=%@", item.id.uuidString)
#endif
                onEdit()
            }
            iconBtn("trash", color: DS.Color.destructive, action: onDelete)
        }
        .padding(.vertical, DS.Spacing.xxs)
        .padding(.horizontal, DS.Spacing.s)
        .background {
            RoundedRectangle(cornerRadius: DS.Radius.icon)
                .fill(.ultraThinMaterial)
                .allowsHitTesting(false)
        }
        .cornerRadius(DS.Radius.icon)
        .padding(.bottom, DS.Spacing.xxs)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var selectionEffects: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .stroke(DS.Color.accent, lineWidth: isSelected ? 2.5 : 0)
                .animation(DS.Animation.micro, value: isSelected)
            RoundedRectangle(cornerRadius: 8)
                .fill(DS.Color.accent.opacity(isSelected ? 0.18 : 0))
                .animation(DS.Animation.micro, value: isSelected)
            timeLabelView
            if isSelected { selectionCheckmark }
        }
    }

    private var timeLabelView: some View {
        Text(timeLabel)
            .font(DS.Typography.labelMicro)
            .foregroundStyle(DS.Color.secondary)
            .padding(DS.Spacing.xxxs)
            .background(Color.black.opacity(0.42))
            .cornerRadius(DS.Radius.thumb)
            .padding(DS.Spacing.xxs)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private var selectionCheckmark: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(DS.Typography.labelLarge)
            .foregroundStyle(DS.Color.accent)
            .background(Circle().fill(.white).padding(DS.Spacing.xxxs))
            .padding(DS.Spacing.xxs)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.scale.combined(with: .opacity))
    }

    private func iconBtn(_ icon: String, color: Color = .white,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }

    private func setHover(_ hovered: Bool) {
        guard isHovered != hovered else { return }
#if DEBUG
        NSLog("[ScreenshotUI] hover %@ item=%@", hovered ? "enter" : "exit", item.id.uuidString)
#endif
        withAnimation(DS.Animation.contentFade) { isHovered = hovered }
    }

    private var timeLabel: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: item.capturedAt)
    }
}

// MARK: - 스크린샷 카드 인터랙션 (NSViewRepresentable)
//
// 클릭/드래그 분리 + 방향 인식:
//   임계값 이상 드래그 → PNG/TIFF/File URL을 함께 제공하는 실제 Drag Session 시작
//   가로 드래그(|dx| > |dy|)        → no-op. 가로 ScrollView 의 두 손가락 스크롤을 방해하지 않음
//   드래그 없이 mouseUp             → onTap() (선택 토글)
//
// FileTrayInteractionNSView 와 동일 원리지만, 스크린샷은 가로 스트립이라 방향을 반전한다.
// 실제 파일과 이미지 데이터를 같은 pasteboard item에 등록해 Finder와 이미지 중심
// drop target(ChatGPT/Claude/Slack 등)을 모두 지원한다.

struct ScreenshotCardInteraction: NSViewRepresentable {

    let itemID            : UUID
    let fileURLs          : [URL]         // 다중 선택 시 함께 내보낼 URL 목록
    let onTap             : () -> Void
    let onHoverChange     : (Bool) -> Void
    let onDragOutStart    : () -> Void
    let onDragOutEnd      : () -> Void

    func makeNSView(context: Context) -> ScreenshotCardInteractionNSView {
        let v = ScreenshotCardInteractionNSView()
        configure(v)
        return v
    }

    func updateNSView(_ v: ScreenshotCardInteractionNSView, context: Context) {
        configure(v)
    }

    private func configure(_ v: ScreenshotCardInteractionNSView) {
        v.itemID             = itemID
        v.fileURLs           = fileURLs
        v.onTap              = onTap
        v.onHoverChange      = onHoverChange
        v.onDragOutStart     = onDragOutStart
        v.onDragOutEnd       = onDragOutEnd
    }
}

final class ScreenshotCardInteractionNSView: NSView, NSDraggingSource {

    // MARK: - 외부 설정값
    var itemID            : UUID?
    var fileURLs          : [URL] = []
    var onTap             : (() -> Void)?
    var onHoverChange     : ((Bool) -> Void)?
    var onDragOutStart    : (() -> Void)?
    var onDragOutEnd      : (() -> Void)?

    // MARK: - 내부 상태
    private var mouseDownEvent  : NSEvent? = nil
    private let dragThreshold   : CGFloat  = 6.0     // 탭과 드래그 구분 임계값
    private var dragMode        : DragMode = .none
    private var activeWriters   : [ScreenshotPasteboardWriter] = []
    private var trackingArea    : NSTrackingArea?
    private var didLogHit       = false

    private enum DragMode { case none, file }

    // MARK: - NSView 기본
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(point) else { return nil }
#if DEBUG
        if !didLogHit {
            NSLog("[ScreenshotUI] drag layer hit item=%@", itemID?.uuidString ?? "unknown")
            didLogHit = true
        }
#endif
        return self
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        didLogHit = false
        onHoverChange?(false)
    }

    // MARK: - 마우스 이벤트
    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        dragMode       = .none
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent, dragMode == .none else { return }
        let p0 = down.locationInWindow
        let p1 = event.locationInWindow
        let dist = hypot(p1.x - p0.x, p1.y - p0.y)
        // 방향 무관 — 임계값을 넘는 클릭-드래그는 어느 방향이든 내보내기.
        // 가로 스트립 스크롤은 scrollWheel(두 손가락)이라 mouseDragged 로 오지 않으므로 충돌 없음.
        guard dist >= dragThreshold else { return }
        dragMode = .file
        startDragSession(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if dragMode == .none { onTap?() }
        dragMode       = .none
        mouseDownEvent = nil
    }

    // MARK: - 드래그 세션 빌드 (File URL + PNG + TIFF, 다중 파일)
    private func startDragSession(with event: NSEvent) {
        guard !fileURLs.isEmpty else { return }
#if DEBUG
        NSLog("[ScreenshotUI] export drag started item=%@", itemID?.uuidString ?? "unknown")
#endif
        onDragOutStart?()
        activeWriters.removeAll()

        var items: [NSDraggingItem] = []
        for (i, url) in fileURLs.enumerated() {
            guard let image = NSImage(contentsOf: url),
                  let writer = ScreenshotPasteboardWriter(url: url, image: image)
            else { continue }
            activeWriters.append(writer)

            let preview = image.copy() as? NSImage ?? image
            preview.size = NSSize(width: 64, height: 44)
            let di = NSDraggingItem(pasteboardWriter: writer)
            // 다중 항목은 약간씩 어긋나게 쌓아 스택처럼 보이게 한다.
            di.setDraggingFrame(NSRect(x: CGFloat(i) * 2, y: CGFloat(i) * 2,
                                       width: 64, height: 44), contents: preview)
            items.append(di)
        }

        guard !items.isEmpty else { activeWriters.removeAll(); return }
        beginDraggingSession(with: items, event: event, source: self)
    }

    // MARK: - NSDraggingSource
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy   // 내보내기는 복사만 — 원본 스크린샷 보존
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        dragMode         = .none
        mouseDownEvent   = nil
        activeWriters.removeAll()
        onDragOutEnd?()   // isInternalFileDragActive 플래그 해제 — 외부 드롭 억제 방지
    }
}
