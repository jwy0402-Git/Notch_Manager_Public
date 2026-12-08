import AppKit
import Quartz
import SwiftUI

// MARK: - Smart Backup 독립 창 (v0.1.3 B7)
//
// Auto-Review 창과 같은 방식: 노치 패널의 시트가 아니라 별도 창(제목 막대·닫기·크기 조절·이동), 크기와 위치를 다음에 그대로.
// 창은 하나 — 다시 열면 앞으로 가져오고 요청한 탭으로 바꾼다. 작업은 컨트롤러가 가지므로 창을 닫아도 백업은 계속된다.
// 새 최상위 NotchManager 탭을 만들지 않는다(선반의 백업 영역에서 연다).

@MainActor
final class SmartBackupWindowController: NSObject, NSWindowDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("NotchManager.SmartBackupWindow")
    static let frameKey = "smartBackupWindowFrame_v1"
    nonisolated static let defaultSize = CGSize(width: 940, height: 760)
    nonisolated static let minimumSize = CGSize(width: 720, height: 520)

    private let backup: SmartBackupController
    private weak var archive: SmartArchiveController?
    private let defaults: UserDefaults
    private(set) var window: NSWindow?

    init(backup: SmartBackupController, archive: SmartArchiveController?, defaults: UserDefaults) {
        self.backup = backup
        self.archive = archive
        self.defaults = defaults
    }

    func show(tab: SmartBackupTab) {
        backup.requestedTab = tab
        guard let archive else { return }
        if let window, window.isVisible, window.contentViewController != nil {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = self.window ?? makeWindow()
        self.window = window
        let frame = AutoReviewWindowController.restoredFrame(saved: savedFrame, screens: NSScreen.screens.map(\.visibleFrame), defaultSize: Self.defaultSize)
        window.title = "Smart Backup"
        let root = SmartBackupWindowView(backup: backup, archive: archive, initialTab: tab, onClose: { [weak self] in self?.window?.close() })
            .id(UUID())   // 다시 열면 화면 상태를 새로 만든다(작업·결과는 컨트롤러에 남는다)
        let hosting = NSHostingController(rootView: root)
        if #available(macOS 13.0, *) { hosting.sizingOptions = [] }
        window.contentViewController = hosting
        window.setFrame(frame, display: false)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if window.frame != frame { window.setFrame(frame, display: true) }
        backup.refreshStatus()
        backup.reloadRecords()
    }

    private func makeWindow() -> NSWindow {
        let window = SmartBackupWindow(contentRect: CGRect(origin: .zero, size: Self.defaultSize), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                       backing: .buffered, defer: false)
        window.identifier = Self.identifier
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumSize
        window.collectionBehavior = [.fullScreenNone, .moveToActiveSpace]
        window.tabbingMode = .disallowed
        window.delegate = self
        return window
    }

    private var savedFrame: CGRect? {
        guard let text = defaults.string(forKey: Self.frameKey) else { return nil }
        let rect = NSRectFromString(text)
        return rect.width > 0 && rect.height > 0 ? rect : nil
    }

    private func saveFrame() {
        guard let frame = window?.frame, frame.width > 0, frame.height > 0 else { return }
        defaults.set(NSStringFromRect(frame), forKey: Self.frameKey)
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }

    func windowWillClose(_ notification: Notification) {
        saveFrame()
        window?.contentViewController = nil
    }
}

/// Quick Look 패널을 이 창이 맡는다(응답 체인 — 패널이 데이터 소스를 찾을 수 있게).
final class SmartBackupWindow: NSWindow {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = SmartBackupQuickLook.shared }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil }
}
