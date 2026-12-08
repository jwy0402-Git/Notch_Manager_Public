import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 어노테이션 에디터 (변경 없음)

struct AnnotationEditorView: View {

    let item     : ScreenshotStore.ScreenshotItem
    let store    : ScreenshotStore
    let onDismiss: () -> Void

    enum Tool: String, CaseIterable {
        case pen = "pencil"; case highlight = "highlighter"
        case rectangle = "rectangle"; case text = "textformat"; case crop = "crop"
    }

    struct Stroke: Identifiable {
        let id = UUID()
        enum Kind { case pen(CGFloat); case highlight(CGFloat); case rect }
        var kind: Kind; var color: Color; var points: [CGPoint]
    }

    struct TextLabel: Identifiable {
        let id = UUID(); var text: String; var position: CGPoint; var color: Color
    }

    @State private var strokes      : [Stroke]    = []
    @State private var textLabels   : [TextLabel] = []
    @State private var currentStroke: Stroke?     = nil
    @State private var tool : Tool  = .pen
    @State private var color: Color = .red
    @State private var cropStart    : CGPoint = .zero
    @State private var cropEnd      : CGPoint = .zero
    @State private var isCropping   : Bool    = false
    @State private var cropDragging : Bool    = false
    @State private var pendingTextPos: CGPoint? = nil
    @State private var pendingTextStr: String   = ""
    @State private var showTextInput : Bool     = false
    @State private var canvasSize: CGSize = .zero
    @State private var workingImage: NSImage

    init(item: ScreenshotStore.ScreenshotItem,
         store: ScreenshotStore,
         onDismiss: @escaping () -> Void) {
        self.item = item
        self.store = store
        self.onDismiss = onDismiss
        _workingImage = State(initialValue: item.image)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 0) {
                toolbarView.padding(.vertical, DS.Spacing.s)
                drawingArea.padding(.horizontal, DS.Spacing.m)
                bottomBar.padding(.vertical, DS.Spacing.s)
            }
            .padding(.horizontal, DS.Spacing.s)
            if showTextInput { textInputPopup }
        }
    }

    private var toolbarView: some View {
        HStack(spacing: DS.Spacing.xs) {
            ForEach(Tool.allCases, id: \.rawValue) { t in
                Button {
                    tool = t; if t == .crop { isCropping = true }
                } label: {
                    Image(systemName: t.rawValue)
                        .font(DS.Typography.tabIcon)
                        .foregroundStyle(tool == t ? DS.Color.primary : DS.Color.tertiary)
                        .frame(width: 32, height: 32)
                        .background(tool == t ? DS.Color.surfaceSelected : Color.clear)
                        .cornerRadius(DS.Radius.icon)
                }
                .buttonStyle(.plain)
            }
            Divider()
                .frame(height: 20)
                .background(DS.Color.divider)
                .padding(.horizontal, DS.Spacing.xxxs)
            ForEach([Color.red, .orange, .yellow, .green, .blue, .white], id: \.self) { c in
                Circle().fill(c).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(.white, lineWidth: color == c ? 2 : 0))
                    .onTapGesture { color = c }
            }
            Spacer()
            Button {
                if !strokes.isEmpty { strokes.removeLast() }
                else if !textLabels.isEmpty { textLabels.removeLast() }
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle((strokes.isEmpty && textLabels.isEmpty)
                                     ? DS.Color.tertiary : DS.Color.secondary)
            }
            .buttonStyle(.plain).disabled(strokes.isEmpty && textLabels.isEmpty)
        }
        .padding(.horizontal, DS.Spacing.m)
    }

    private var drawingArea: some View {
        GeometryReader { geo in
            ZStack {
                Image(nsImage: workingImage).resizable().aspectRatio(contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .cornerRadius(DS.Radius.tag)
                Canvas { ctx, size in
                    let r = imageDisplayRect(containerSize: size)
                    for s in strokes { renderStroke(ctx: ctx, stroke: s, imageRect: r) }
                    for l in textLabels {
                        ctx.draw(Text(l.text).font(.system(size: 14, weight: .bold)).foregroundColor(l.color),
                                 at: denormalize(l.position, in: r))
                    }
                }
                if let cs = currentStroke {
                    Canvas { ctx, size in renderStroke(ctx: ctx, stroke: cs, imageRect: imageDisplayRect(containerSize: size)) }
                }
                if isCropping && cropEnd != .zero { cropOverlay(geo.size) }
                Color.clear.contentShape(Rectangle()).gesture(drawGesture(containerSize: geo.size))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _ in canvasSize = geo.size }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func drawGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { v in
            let r = imageDisplayRect(containerSize: containerSize)
            let n = normalize(v.location, in: r)
            switch tool {
            case .crop:
                if !cropDragging { cropStart = n; cropDragging = true }
                cropEnd = n
            case .text: break
            case .pen:
                if currentStroke == nil { currentStroke = Stroke(kind: .pen(2.0), color: color, points: [n]) }
                else { currentStroke?.points.append(n) }
            case .highlight:
                if currentStroke == nil { currentStroke = Stroke(kind: .highlight(10.0), color: color.opacity(0.4), points: [n]) }
                else { currentStroke?.points.append(n) }
            case .rectangle:
                if currentStroke == nil { currentStroke = Stroke(kind: .rect, color: color, points: [n, n]) }
                else { currentStroke?.points = [currentStroke!.points[0], n] }
            }
        }
        .onEnded { v in
            let r = imageDisplayRect(containerSize: containerSize)
            let n = normalize(v.location, in: r)
            switch tool {
            case .crop: cropEnd = n; cropDragging = false
            case .text: pendingTextPos = n; pendingTextStr = ""; showTextInput = true
            default:
                if var cs = currentStroke {
                    if case .rect = cs.kind { cs.points = [cs.points[0], n] }
                    strokes.append(cs)
                }
                currentStroke = nil
            }
        }
    }

    private func cropOverlay(_ containerSize: CGSize) -> some View {
        let r = denormalizeRect(start: cropStart, end: cropEnd, in: imageDisplayRect(containerSize: containerSize))
        return ZStack {
            Color.black.opacity(0.30).frame(width: r.width, height: r.height)
            Rectangle().stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5])).frame(width: r.width, height: r.height)
        }
        .position(x: r.midX, y: r.midY).allowsHitTesting(false)
    }

    private var bottomBar: some View {
        HStack {
            if isCropping {
                Button("크롭 적용") { applyCrop() }
                    .buttonStyle(.borderedProminent)
                    .font(DS.Typography.labelMicro)
                Button("취소") { isCropping = false; cropStart = .zero; cropEnd = .zero; cropDragging = false }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Color.secondary)
                    .font(DS.Typography.labelMicro)
            }
            Spacer()
            Button("취소") { onDismiss() }
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.secondary)
                .buttonStyle(.plain)
            Button("덮어씌우기") {
                logSaveIntent("overwrite")
                let image = renderedImageForSave(applyPendingCrop: true) ?? workingImage
#if DEBUG
                NSLog("[ScreenshotEdit] output image size %@", NSStringFromSize(image.size))
#endif
                store.overwrite(item: item, with: image)
#if DEBUG
                NSLog("[ScreenshotEdit] saved URL %@", item.url.path)
#endif
                onDismiss()
            }
                .font(DS.Typography.labelMicro)
                .buttonStyle(.bordered)
            Button("다른이름으로 저장") { saveAsNew() }
                .buttonStyle(.borderedProminent)
                .font(DS.Typography.labelSmall)
        }
        .padding(.horizontal, DS.Spacing.m)
    }

    private var textInputPopup: some View {
        VStack(spacing: DS.Spacing.s) {
            Text("텍스트 입력")
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.primary)
            TextField("내용 입력...", text: $pendingTextStr).textFieldStyle(.roundedBorder).frame(width: 200)
            HStack {
                Button("취소") { showTextInput = false }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Color.secondary)
                Button("추가") {
                    if let pos = pendingTextPos, !pendingTextStr.isEmpty {
                        textLabels.append(TextLabel(text: pendingTextStr, position: pos, color: color))
                    }
                    showTextInput = false
                }
                .buttonStyle(.borderedProminent)
                .font(DS.Typography.labelMicro)
            }
        }
        .padding(DS.Spacing.xl)
        .background(.ultraThickMaterial)
        .cornerRadius(DS.Radius.card)
        .shadow(radius: DS.Shadow.card.radius)
    }

    private func imageDisplayRect(containerSize: CGSize) -> CGRect {
        let iw = workingImage.size.width, ih = workingImage.size.height
        guard iw > 0, ih > 0 else { return CGRect(origin: .zero, size: containerSize) }
        let imgAr = iw / ih, conAr = containerSize.width / containerSize.height
        if imgAr > conAr {
            let h = containerSize.width / imgAr
            return CGRect(x: 0, y: (containerSize.height - h) / 2, width: containerSize.width, height: h)
        } else {
            let w = containerSize.height * imgAr
            return CGRect(x: (containerSize.width - w) / 2, y: 0, width: w, height: containerSize.height)
        }
    }

    private func normalize(_ pt: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: max(0, min(1, (pt.x - r.minX) / r.width)), y: max(0, min(1, (pt.y - r.minY) / r.height)))
    }
    private func denormalize(_ pt: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + pt.x * r.width, y: r.minY + pt.y * r.height)
    }
    private func denormalizeRect(start: CGPoint, end: CGPoint, in r: CGRect) -> CGRect {
        let s = denormalize(start, in: r), e = denormalize(end, in: r)
        return CGRect(x: min(s.x, e.x), y: min(s.y, e.y), width: abs(e.x - s.x), height: abs(e.y - s.y))
    }

    private func renderStroke(ctx: GraphicsContext, stroke: Stroke, imageRect: CGRect) {
        switch stroke.kind {
        case .pen(let lw):
            guard stroke.points.count >= 2 else { return }
            var path = Path()
            path.move(to: denormalize(stroke.points[0], in: imageRect))
            for pt in stroke.points.dropFirst() { path.addLine(to: denormalize(pt, in: imageRect)) }
            ctx.stroke(path, with: .color(stroke.color), style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
        case .highlight(let lw):
            guard stroke.points.count >= 2 else { return }
            var path = Path()
            path.move(to: denormalize(stroke.points[0], in: imageRect))
            for pt in stroke.points.dropFirst() { path.addLine(to: denormalize(pt, in: imageRect)) }
            ctx.stroke(path, with: .color(stroke.color), style: StrokeStyle(lineWidth: lw, lineCap: .square, lineJoin: .round))
        case .rect:
            guard stroke.points.count == 2 else { return }
            let r = denormalizeRect(start: stroke.points[0], end: stroke.points[1], in: imageRect)
            ctx.stroke(Path(r), with: .color(stroke.color), style: StrokeStyle(lineWidth: 2.0))
        }
    }

    private func applyCrop() {
        logSaveIntent("crop")
        guard let cropped = renderedImageForSave(applyPendingCrop: true) else { return }
        workingImage = cropped
        strokes.removeAll()
        textLabels.removeAll()
        isCropping = false; cropStart = .zero; cropEnd = .zero; cropDragging = false
    }

    private func saveAsNew() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = item.url.deletingPathExtension().lastPathComponent + "_edited.png"
        panel.directoryURL = item.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        logSaveIntent("save-as")
        let img = renderedImageForSave(applyPendingCrop: true) ?? workingImage
#if DEBUG
        NSLog("[ScreenshotEdit] output image size %@", NSStringFromSize(img.size))
#endif
        // 뷰가 직접 파일을 쓰지 않는다 — 인코딩과 원자적 저장을 Persistence 계층에 위임.
        // 저장 형식은 ScreenshotImageStore가 확장자에서 유도한다.
        do {
            try ScreenshotImageStore().save(img, to: url)
            store.scan()
        } catch ScreenshotImageStore.StoreError.cgImageUnavailable {
            store.lastError = "수정한 이미지를 저장 가능한 형식으로 변환하지 못했습니다."
            return
        } catch ScreenshotImageStore.StoreError.encodingFailed {
            store.lastError = "수정한 이미지를 파일 데이터로 변환하지 못했습니다."
            return
        } catch {
            store.lastError = "수정한 스크린샷을 저장하지 못했습니다."
            return
        }
#if DEBUG
        NSLog("[ScreenshotEdit] saved URL %@", url.path)
#endif
        onDismiss()
    }

    private func compositeImage() -> NSImage {
        renderedImageForSave(applyPendingCrop: false) ?? workingImage
    }

    private func renderedImageForSave(applyPendingCrop: Bool) -> NSImage? {
#if DEBUG
        NSLog("[ScreenshotEdit] renderer path used")
#endif
        return ScreenshotAnnotationRenderer.render(
            baseImage: workingImage,
            strokes: annotationStrokes,
            labels: annotationLabels,
            cropSelection: applyPendingCrop ? pendingCropSelection : nil
        )
    }

    private var annotationStrokes: [ScreenshotAnnotationStroke] {
        strokes.map { stroke in
            ScreenshotAnnotationStroke(
                kind: rendererKind(from: stroke.kind),
                color: NSColor(stroke.color),
                points: stroke.points
            )
        }
    }

    private var annotationLabels: [ScreenshotAnnotationTextLabel] {
        textLabels.map { label in
            ScreenshotAnnotationTextLabel(
                text: label.text,
                position: label.position,
                color: NSColor(label.color)
            )
        }
    }

    private func rendererKind(from kind: Stroke.Kind) -> ScreenshotAnnotationStrokeKind {
        switch kind {
        case .pen(let width): return .pen(width)
        case .highlight(let width): return .highlight(width)
        case .rect: return .rectangle(2.5)
        }
    }

    private var pendingCropSelection: ScreenshotAnnotationCropSelection? {
        guard isCropping || cropEnd != .zero else { return nil }
        let rect = ScreenshotAnnotationRenderer.normalizedRect(start: cropStart, end: cropEnd)
        guard rect.width > 0.01, rect.height > 0.01 else { return nil }
        return ScreenshotAnnotationCropSelection(start: cropStart, end: cropEnd)
    }

    private func logSaveIntent(_ action: String) {
#if DEBUG
        let displayedRect = canvasSize == .zero
            ? .zero
            : imageDisplayRect(containerSize: canvasSize)
        NSLog("[ScreenshotEdit] save invoked %@", action)
        NSLog("[ScreenshotEdit] source image size %@", NSStringFromSize(workingImage.size))
        NSLog("[ScreenshotEdit] displayed image rect %@", NSStringFromRect(displayedRect))
        NSLog("[ScreenshotEdit] crop rect normalized %@", NSStringFromRect(
            ScreenshotAnnotationRenderer.normalizedRect(start: cropStart, end: cropEnd)
        ))
        if let cg = workingImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let pixelRect = ScreenshotAnnotationRenderer.pixelCropRect(
                start: cropStart,
                end: cropEnd,
                pixelSize: CGSize(width: cg.width, height: cg.height)
            )
            NSLog("[ScreenshotEdit] crop rect pixel %@", NSStringFromRect(pixelRect))
        }
        NSLog("[ScreenshotEdit] annotation count strokes=%d text=%d", strokes.count, textLabels.count)
#endif
    }
}
