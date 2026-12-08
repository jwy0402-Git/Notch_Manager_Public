import AppKit
import ScreenCaptureKit

enum ScreenCaptureRenderError: LocalizedError {
    case noShareableWindow
    case noDisplay
    case noFrame
    case compositeFailed

    var errorDescription: String? {
        switch self {
        case .noShareableWindow: return "선택한 창을 ScreenCaptureKit에서 찾지 못했습니다."
        case .noDisplay:         return "캡처할 디스플레이를 찾지 못했습니다."
        case .noFrame:           return "ScreenCaptureKit 프레임을 받지 못했습니다."
        case .compositeFailed:   return "여러 디스플레이의 캡처 이미지를 합치지 못했습니다."
        }
    }
}

@available(macOS 12.3, *)
enum ScreenCaptureRenderer {
    static func capture(
        plan: WindowCapturePlan,
        content: SCShareableContent
    ) async throws -> NSImage {
        let ids = Set(plan.windowIDs)
        let windows = content.windows.filter { ids.contains($0.windowID) }
        guard !windows.isEmpty else { throw ScreenCaptureRenderError.noShareableWindow }

        let captureBounds = padded(plan.bounds, within: content.displays.map(\.frame))
        let pieces = try await capturePieces(
            windows: windows,
            bounds: captureBounds,
            displays: content.displays
        )
        return try composite(pieces: pieces, bounds: captureBounds)
    }

    static func captureDisplay(
        containing point: CGPoint,
        content: SCShareableContent
    ) async throws -> (image: NSImage, bounds: CGRect) {
        guard let frame = displayFrame(containing: point, frames: content.displays.map(\.frame)),
              let display = content.displays.first(where: { $0.frame == frame })
        else { throw ScreenCaptureRenderError.noDisplay }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await captureImage(
            filter: filter,
            sourceRect: .zero,
            pointSize: display.frame.size,
            scale: scale(for: display),
            opaque: true
        )
        return (NSImage(cgImage: image, size: display.frame.size), display.frame)
    }

    static func displayFrame(containing point: CGPoint, frames: [CGRect]) -> CGRect? {
        frames.first(where: { $0.contains(point) }) ?? frames.first
    }

    private struct Piece {
        let image: CGImage
        let frame: CGRect
    }

    private static func capturePieces(
        windows: [SCWindow],
        bounds: CGRect,
        displays: [SCDisplay]
    ) async throws -> [Piece] {
        var pieces: [Piece] = []
        for display in displays where display.frame.intersects(bounds) {
            let frame = display.frame.intersection(bounds)
            guard frame.width > 0, frame.height > 0 else { continue }
            let visible = windows.filter { $0.frame.intersects(display.frame) }
            guard !visible.isEmpty else { continue }

            let filter = SCContentFilter(display: display, including: visible)
            let local = frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let image = try await captureImage(
                filter: filter,
                sourceRect: local,
                pointSize: frame.size,
                scale: scale(for: display),
                opaque: false
            )
            pieces.append(Piece(image: image, frame: frame))
        }
        guard !pieces.isEmpty else { throw ScreenCaptureRenderError.noDisplay }
        return pieces
    }

    private static func captureImage(
        filter: SCContentFilter,
        sourceRect: CGRect,
        pointSize: CGSize,
        scale: CGFloat,
        opaque: Bool
    ) async throws -> CGImage {
        let config = SCStreamConfiguration()
        if sourceRect != .zero { config.sourceRect = sourceRect }
        config.width = max(1, Int(pointSize.width * scale))
        config.height = max(1, Int(pointSize.height * scale))
        config.showsCursor = false
        config.backgroundColor = opaque ? CGColor.black : CGColor.clear
        if #available(macOS 14.2, *) { config.includeChildWindows = true }
        if #available(macOS 14.0, *) {
            config.captureResolution = .best
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        }

        guard let image = await SCStreamSingleFrame(filter: filter, config: config).run(),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw ScreenCaptureRenderError.noFrame }
        return cg
    }

    private static func composite(pieces: [Piece], bounds: CGRect) throws -> NSImage {
        let outputScale = pieces.map { CGFloat($0.image.width) / $0.frame.width }.max() ?? 1
        let width = max(1, Int(bounds.width * outputScale))
        let height = max(1, Int(bounds.height * outputScale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ScreenCaptureRenderError.compositeFailed }

        context.interpolationQuality = .high
        for piece in pieces {
            let destination = CGRect(
                x: (piece.frame.minX - bounds.minX) * outputScale,
                y: (bounds.maxY - piece.frame.maxY) * outputScale,
                width: piece.frame.width * outputScale,
                height: piece.frame.height * outputScale
            )
            context.draw(piece.image, in: destination)
        }
        guard let image = context.makeImage() else { throw ScreenCaptureRenderError.compositeFailed }
        return NSImage(cgImage: image, size: bounds.size)
    }

    private static func scale(for display: SCDisplay) -> CGFloat {
        let logicalWidth = max(1, display.frame.width)
        return max(1, CGFloat(CGDisplayPixelsWide(display.displayID)) / logicalWidth)
    }

    private static func padded(_ bounds: CGRect, within displayFrames: [CGRect]) -> CGRect {
        let desktopBounds = displayFrames.reduce(CGRect.null) { $0.union($1) }
        guard !desktopBounds.isNull else { return bounds }
        return bounds.insetBy(dx: -24, dy: -24).intersection(desktopBounds)
    }
}
