import AppKit
import CoreGraphics
import Testing
@testable import Notch_Management

struct ScreenshotWorkflowTests {
    private let pid: pid_t = 4242

    @Test func activeCaptureUnionsMainDialogAndVisibleOverlay() {
        let plan = ActiveWindowSelection.capturePlan(
            scope: .activeWindow,
            ownerPID: pid,
            windows: windows,
            focused: dialogAX,
            main: mainAX
        )

        #expect(plan?.windowIDs == [30, 20, 10])
        #expect(plan?.bounds == CGRect(x: 100, y: 100, width: 800, height: 600))
        #expect(plan?.focusedWindowID == 20)
    }

    @Test func focusedDialogExcludesMainWindowButKeepsPopover() {
        let plan = ActiveWindowSelection.capturePlan(
            scope: .focusedDialog,
            ownerPID: pid,
            windows: windows,
            focused: dialogAX,
            main: mainAX
        )

        #expect(plan?.windowIDs == [30, 20])
        #expect(plan?.bounds == CGRect(x: 300, y: 220, width: 420, height: 240))
    }

    @Test func activeCaptureUsesFocusedRegularWindowWithoutOtherAppWindows() {
        let regular = AXWindowSnapshot(
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            title: "Document",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            isModal: false
        )
        let plan = ActiveWindowSelection.capturePlan(
            scope: .activeWindow,
            ownerPID: pid,
            windows: windows,
            focused: regular,
            main: regular
        )

        #expect(plan?.windowIDs.contains(30) == true)
        #expect(plan?.windowIDs.contains(10) == true)
        #expect(plan?.windowIDs.contains(40) == false)
    }

    @Test func entireApplicationIncludesVisibleWindowsAcrossLayers() {
        let plan = ActiveWindowSelection.capturePlan(
            scope: .entireApplication,
            ownerPID: pid,
            windows: windows,
            focused: dialogAX,
            main: mainAX
        )

        #expect(plan?.windowIDs == [30, 20, 10, 40])
        #expect(plan?.bounds == CGRect(x: 100, y: 100, width: 1600, height: 600))
    }

    @Test func activeCaptureIncludesAXChildWindowEvenWhenLayerIsZero() {
        let child = AXWindowSnapshot(
            frame: CGRect(x: 650, y: 250, width: 160, height: 120),
            title: "Child",
            role: "AXWindow",
            subrole: "AXDialog",
            isModal: false
        )
        var candidates = windows
        candidates.insert(
            .init(id: 35, ownerPID: pid, bounds: child.frame, layer: 0, zOrder: 1,
                  alpha: 1, title: "Child", isOnScreen: true),
            at: 1
        )

        let plan = ActiveWindowSelection.capturePlan(
            scope: .activeWindow,
            ownerPID: pid,
            windows: candidates,
            focused: dialogAX,
            main: mainAX,
            relatedAXWindows: [mainAX, dialogAX, child]
        )

        #expect(plan?.windowIDs.contains(35) == true)
    }

    @Test func unrelatedAXFrameDoesNotMapToArbitraryWindow() {
        let unrelated = AXWindowSnapshot(
            frame: CGRect(x: 5000, y: 5000, width: 200, height: 100),
            title: "Missing",
            role: "AXWindow",
            subrole: "AXDialog",
            isModal: true
        )

        let plan = ActiveWindowSelection.capturePlan(
            scope: .focusedDialog,
            ownerPID: pid,
            windows: windows,
            focused: unrelated,
            main: mainAX
        )

        #expect(plan?.focusedWindowID == nil)
        #expect(plan?.windowIDs == [30])
    }

    @Test func captureScopeAndWorkflowSettingsUseSafeFallbacks() {
        #expect(WindowCaptureScope.stored("focusedDialog") == .focusedDialog)
        #expect(WindowCaptureScope.stored("invalid") == .activeWindow)
        #expect(ScreenshotWorkflowMode.stored("saveClipboardDrag") == .saveClipboardDrag)
        #expect(ScreenshotWorkflowMode.stored("invalid") == .saveClipboardDrag)
        #expect(ScreenshotWorkflowMode.clipboardAndDrag.copiesToClipboard)
        #expect(!ScreenshotWorkflowMode.clipboardAndDrag.savesPermanently)
        #expect(ScreenshotWorkflowMode.clipboardAndDrag.enablesDrag)
    }

    @MainActor
    @Test func screenshotPasteboardWriterAdvertisesFileAndImageRepresentations() throws {
        let url = URL(fileURLWithPath: "/tmp/notch-workflow.png")
        let image = testImage(width: 8, height: 8, color: .systemBlue)
        let writer = try #require(ScreenshotPasteboardWriter(url: url, image: image))

        #expect(writer.writableTypes(for: .general).contains(.fileURL))
        #expect(writer.writableTypes(for: .general).contains(.png))
        #expect(writer.writableTypes(for: .general).contains(.tiff))
        #expect(writer.pasteboardPropertyList(forType: .png) as? Data != nil)
        #expect(writer.pasteboardPropertyList(forType: .tiff) as? Data != nil)
        #expect(writer.writingOptions(forType: .png, pasteboard: .general).isEmpty)
    }

    @MainActor
    @Test func screenshotPasteboardWritesConcreteRepresentationsImmediately() throws {
        let pasteboard = NSPasteboard(name: .init("notch-image-\(UUID().uuidString)"))
        let url = URL(fileURLWithPath: "/tmp/notch concrete image.png")
        let image = testImage(width: 8, height: 8, color: .systemGreen)
        let writer = try #require(ScreenshotPasteboardWriter(url: url, image: image))

        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([writer]))
        #expect(pasteboard.data(forType: .png)?.isEmpty == false)
        #expect(pasteboard.data(forType: .tiff)?.isEmpty == false)
        #expect(pasteboard.string(forType: .fileURL) == url.absoluteString)
        #expect(pasteboard.readObjects(forClasses: [NSImage.self])?.first is NSImage)
    }

    @Test func entireDisplaySelectionReturnsActualDisplayBounds() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1512, height: 982),
            CGRect(x: 1512, y: 0, width: 1920, height: 1080),
        ]

        #expect(ScreenCaptureRenderer.displayFrame(
            containing: CGPoint(x: 1800, y: 500), frames: displays
        ) == displays[1])
        #expect(ScreenCaptureRenderer.displayFrame(
            containing: CGPoint(x: 9000, y: 9000), frames: displays
        ) == displays[0])
    }

    @Test func focusedDialogAncestorTakesPriorityOverApplicationFocusedWindow() {
        let sheet = AXWindowSnapshot(
            frame: CGRect(x: 240, y: 180, width: 520, height: 280),
            title: "Save", role: "AXSheet", subrole: nil, isModal: true
        )

        #expect(AccessibilityWindowResolver.preferredFocusedWindow(
            applicationFocused: mainAX, focusedDialogAncestor: sheet
        ) == sheet)
        #expect(AccessibilityWindowResolver.preferredFocusedWindow(
            applicationFocused: mainAX, focusedDialogAncestor: nil
        ) == mainAX)
    }

    @Test func activeWindowCaptureHasDocumentedDefaultShortcut() {
        let binding = AppAction.captureActiveWindowScreenshot.defaultBinding

        #expect(binding?.keyCode == 19)
        #expect(binding?.modifiers == [.command, .shift])
    }

    @Test func focusedCompositedSheetUsesAXBoundsWhenNoSeparateCGWindowExists() {
        let sheet = AXWindowSnapshot(
            frame: CGRect(x: 260, y: 180, width: 480, height: 260),
            title: "Save", role: "AXSheet", subrole: nil, isModal: true
        )
        let plan = ActiveWindowSelection.capturePlan(
            scope: .focusedDialog,
            ownerPID: pid,
            windows: [windows[2]],
            focused: sheet,
            main: mainAX
        )

        #expect(plan?.windowIDs == [10])
        #expect(plan?.focusedWindowID == nil)
        #expect(plan?.bounds == sheet.frame)
    }

    private var mainAX: AXWindowSnapshot {
        AXWindowSnapshot(
            frame: CGRect(x: 100, y: 100, width: 800, height: 600),
            title: "Document",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            isModal: false
        )
    }

    private var dialogAX: AXWindowSnapshot {
        AXWindowSnapshot(
            frame: CGRect(x: 300, y: 220, width: 400, height: 240),
            title: "Preferences",
            role: "AXWindow",
            subrole: "AXDialog",
            isModal: true
        )
    }

    private var windows: [CGWindowSnapshot] {
        [
            .init(id: 30, ownerPID: pid, bounds: CGRect(x: 620, y: 240, width: 100, height: 100),
                  layer: 8, zOrder: 0, alpha: 1, title: "Popover", isOnScreen: true),
            .init(id: 20, ownerPID: pid, bounds: CGRect(x: 300, y: 220, width: 400, height: 240),
                  layer: 3, zOrder: 1, alpha: 1, title: "Preferences", isOnScreen: true),
            .init(id: 10, ownerPID: pid, bounds: CGRect(x: 100, y: 100, width: 800, height: 600),
                  layer: 0, zOrder: 2, alpha: 1, title: "Document", isOnScreen: true),
            .init(id: 40, ownerPID: pid, bounds: CGRect(x: 1200, y: 100, width: 500, height: 400),
                  layer: 0, zOrder: 3, alpha: 1, title: "Other", isOnScreen: true),
            .init(id: 99, ownerPID: 9000, bounds: CGRect(x: 0, y: 0, width: 200, height: 200),
                  layer: 0, zOrder: 4, alpha: 1, title: "Foreign", isOnScreen: true),
        ]
    }

    @MainActor
    private func testImage(width: Int, height: Int, color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        image.unlockFocus()
        return image
    }
}
