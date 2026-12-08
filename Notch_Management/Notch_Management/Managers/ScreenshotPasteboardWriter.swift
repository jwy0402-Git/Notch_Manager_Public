import AppKit
import ImageIO

enum ScreenshotWorkflowMode: String, CaseIterable, Identifiable {
    case copyToClipboard
    case saveFile
    case startDragImmediately
    case clipboardAndDrag
    case saveClipboardDrag

    var id: String { rawValue }

    var title: String {
        switch self {
        case .copyToClipboard:     return "Copy to Clipboard"
        case .saveFile:            return "Save File"
        case .startDragImmediately:return "Start Drag Immediately"
        case .clipboardAndDrag:    return "Clipboard + Drag"
        case .saveClipboardDrag:   return "Save + Clipboard + Drag"
        }
    }

    var copiesToClipboard: Bool {
        [.copyToClipboard, .clipboardAndDrag, .saveClipboardDrag].contains(self)
    }

    var savesPermanently: Bool {
        [.saveFile, .saveClipboardDrag].contains(self)
    }

    var enablesDrag: Bool {
        [.startDragImmediately, .clipboardAndDrag, .saveClipboardDrag].contains(self)
    }

    static func stored(_ rawValue: String) -> ScreenshotWorkflowMode {
        ScreenshotWorkflowMode(rawValue: rawValue) ?? .saveClipboardDrag
    }
}

final class ScreenshotPasteboardWriter: NSObject, NSPasteboardWriting {
    let url: URL
    let image: NSImage
    private let pngData: Data
    private let tiffData: Data

    init?(url: URL, image: NSImage) {
        guard let png = Self.imageData(image, uti: "public.png" as CFString),
              let tiff = image.tiffRepresentation
                ?? Self.imageData(image, uti: "public.tiff" as CFString)
        else { return nil }
        self.url = url
        self.image = image
        self.pngData = png
        self.tiffData = tiff
        super.init()
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.fileURL, .png, .tiff]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .fileURL: return url.absoluteString
        case .png:     return pngData
        case .tiff:    return tiffData
        default:       return nil
        }
    }

    func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        []
    }

    private static func imageData(_ image: NSImage, uti: CFString) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, uti, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cg, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

enum ScreenshotPasteboard {
    @discardableResult
    static func write(
        url: URL,
        image: NSImage,
        to pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard let writer = ScreenshotPasteboardWriter(url: url, image: image) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([writer])
    }
}
