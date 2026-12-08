import AppKit
import CoreText

enum ScreenshotAnnotationStrokeKind: Equatable {
    case pen(CGFloat)
    case highlight(CGFloat)
    case rectangle(CGFloat)
}

struct ScreenshotAnnotationStroke: Equatable {
    var kind: ScreenshotAnnotationStrokeKind
    var color: NSColor
    var points: [CGPoint]
}

struct ScreenshotAnnotationTextLabel: Equatable {
    var text: String
    var position: CGPoint
    var color: NSColor
}

struct ScreenshotAnnotationCropSelection: Equatable {
    var start: CGPoint
    var end: CGPoint
}

enum ScreenshotAnnotationRenderer {
    static func render(
        baseImage: NSImage,
        strokes: [ScreenshotAnnotationStroke],
        labels: [ScreenshotAnnotationTextLabel],
        cropSelection: ScreenshotAnnotationCropSelection? = nil
    ) -> NSImage? {
        guard let composed = composite(baseImage: baseImage, strokes: strokes, labels: labels) else {
            return nil
        }
        guard let cropSelection else { return composed }
        return crop(image: composed, start: cropSelection.start, end: cropSelection.end)
    }

    static func composite(
        baseImage: NSImage,
        strokes: [ScreenshotAnnotationStroke],
        labels: [ScreenshotAnnotationTextLabel]
    ) -> NSImage? {
        guard let baseCG = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = bitmapContext(width: baseCG.width, height: baseCG.height)
        else { return nil }

        let pixelSize = CGSize(width: baseCG.width, height: baseCG.height)
        ctx.draw(baseCG, in: CGRect(origin: .zero, size: pixelSize))
        draw(strokes: strokes, in: ctx, pixelSize: pixelSize, pointSize: baseImage.size)
        draw(labels: labels, in: ctx, pixelSize: pixelSize, pointSize: baseImage.size)

        guard let output = ctx.makeImage() else { return nil }
        return NSImage(cgImage: output, size: baseImage.size)
    }

    static func crop(image: NSImage, start: CGPoint, end: CGPoint) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let pixelRect = pixelCropRect(start: start, end: end, pixelSize: CGSize(width: cg.width, height: cg.height))
#if DEBUG
        NSLog("[ScreenshotEdit] crop rect normalized %@", NSStringFromRect(normalizedRect(start: start, end: end)))
        NSLog("[ScreenshotEdit] crop rect pixel %@", NSStringFromRect(pixelRect))
#endif

        guard pixelRect.width > 4, pixelRect.height > 4,
              let cropped = cg.cropping(to: pixelRect)
        else { return nil }

        let scale = CGFloat(cg.width) / max(image.size.width, 1)
        let size = NSSize(width: pixelRect.width / scale, height: pixelRect.height / scale)
        return NSImage(cgImage: cropped, size: size)
    }

    static func normalizedRect(start: CGPoint, end: CGPoint) -> CGRect {
        let x1 = clamp01(start.x)
        let y1 = clamp01(start.y)
        let x2 = clamp01(end.x)
        let y2 = clamp01(end.y)
        return CGRect(x: min(x1, x2), y: min(y1, y2),
                      width: abs(x2 - x1), height: abs(y2 - y1))
    }

    static func pixelCropRect(start: CGPoint, end: CGPoint, pixelSize: CGSize) -> CGRect {
        let rect = normalizedRect(start: start, end: end)
        return CGRect(
            x: rect.minX * pixelSize.width,
            y: rect.minY * pixelSize.height,
            width: rect.width * pixelSize.width,
            height: rect.height * pixelSize.height
        ).integral
    }

    private static func bitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }

    private static func draw(
        strokes: [ScreenshotAnnotationStroke],
        in ctx: CGContext,
        pixelSize: CGSize,
        pointSize: CGSize
    ) {
        let widthScale = pixelSize.width / max(pointSize.width, 1)
        for stroke in strokes {
            guard stroke.points.count >= 2 else { continue }
            ctx.setStrokeColor(stroke.color.cgColor)
            ctx.setLineJoin(.round)
            configure(ctx: ctx, for: stroke.kind, scale: widthScale)

            if case .rectangle = stroke.kind {
                let rect = pixelRect(start: stroke.points[0], end: stroke.points[1], in: pixelSize)
                ctx.stroke(rect)
            } else {
                ctx.beginPath()
                ctx.move(to: pixelPoint(stroke.points[0], in: pixelSize))
                for point in stroke.points.dropFirst() {
                    ctx.addLine(to: pixelPoint(point, in: pixelSize))
                }
                ctx.strokePath()
            }
        }
    }

    private static func configure(
        ctx: CGContext,
        for kind: ScreenshotAnnotationStrokeKind,
        scale: CGFloat
    ) {
        switch kind {
        case .pen(let width):
            ctx.setLineCap(.round)
            ctx.setLineWidth(width * scale)
        case .highlight(let width):
            ctx.setLineCap(.square)
            ctx.setLineWidth(width * scale)
        case .rectangle(let width):
            ctx.setLineCap(.butt)
            ctx.setLineWidth(width * scale)
        }
    }

    private static func draw(
        labels: [ScreenshotAnnotationTextLabel],
        in ctx: CGContext,
        pixelSize: CGSize,
        pointSize: CGSize
    ) {
        let scale = pixelSize.width / max(pointSize.width, 1)
        for label in labels where !label.text.isEmpty {
            let font = NSFont.systemFont(ofSize: 14 * scale, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: label.color
            ]
            let text = NSAttributedString(string: label.text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            let point = pixelPoint(label.position, in: pixelSize)

            ctx.saveGState()
            ctx.textPosition = CGPoint(
                x: point.x - bounds.width / 2,
                y: point.y - bounds.height / 2
            )
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    private static func pixelPoint(_ point: CGPoint, in pixelSize: CGSize) -> CGPoint {
        CGPoint(x: clamp01(point.x) * pixelSize.width,
                y: (1 - clamp01(point.y)) * pixelSize.height)
    }

    private static func pixelRect(start: CGPoint, end: CGPoint, in pixelSize: CGSize) -> CGRect {
        let a = pixelPoint(start, in: pixelSize)
        let b = pixelPoint(end, in: pixelSize)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private static func clamp01(_ value: CGFloat) -> CGFloat {
        max(0, min(1, value))
    }
}
