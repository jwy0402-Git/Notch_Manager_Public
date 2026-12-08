import AppKit
import SwiftUI

// MARK: - Auto-Review 독립 창 (v0.1.2 Build 4 — 사용자 지시)
//
// 노치 패널의 시트가 아니라 별도 창으로 연다: 제목 막대·닫기·크기 조절·이동, 크기와 위치는 다음에 열 때 그대로(주입한 UserDefaults).
// 노치 패널과 분리돼 있어 시트 부착으로 패널이 움직일 여지가 없고, 창 안의 보관함 화면은 이 창에 붙는다.
// 창은 하나만 쓴다 — 다른 모음을 열면 같은 창의 내용을 바꾸고 앞으로 가져온다. 닫으면 내용을 내려 관찰·모니터를 정리한다.
// 저장된 위치가 연결이 끊긴 화면에 있으면 지금 화면 안으로 옮긴다.

@MainActor
final class AutoReviewWindowController: NSObject, NSWindowDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("NotchManager.AutoReviewWindow")
    static let frameKey = "autoReviewWindowFrame_v1"
    nonisolated static let defaultSize = CGSize(width: 900, height: 740)
    nonisolated static let minimumSize = CGSize(width: 640, height: 480)

    private let archive: SmartArchiveController
    private let defaults: UserDefaults
    private let screens: @MainActor () -> [CGRect]
    private let activate: @MainActor () -> Void
    private(set) var window: NSWindow?
    private(set) var collectionID: String?

    init(archive: SmartArchiveController, defaults: UserDefaults,
         screens: @escaping @MainActor () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
         activate: @escaping @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }) {
        self.archive = archive
        self.defaults = defaults
        self.screens = screens
        self.activate = activate
    }

    /// 열기(이미 열려 있으면 내용을 바꾸고 앞으로).
    func show(collectionID: String, tab: AutoReviewSheet.Tab) {
        let window = self.window ?? makeWindow()
        self.window = window
        // 열려 있으면 사용자가 둔 자리 그대로, 닫혀 있었으면 저장된 자리(지금 화면에 맞춤)
        let frame = window.isVisible ? window.frame : Self.restoredFrame(saved: savedFrame, screens: screens(), defaultSize: Self.defaultSize)
        self.collectionID = collectionID
        let name = archive.collection(id: collectionID)?.name ?? ""
        window.title = name.isEmpty ? "Auto-Review" : "Auto-Review — \(name)"
        let root = AutoReviewSheet(archive: archive, collectionID: collectionID, tab: tab, onClose: { [weak self] in self?.close() })
            .id("\(collectionID)|\(tab.rawValue)|\(UUID().uuidString)")   // 다시 열면 새로 불러온다
        let hosting = NSHostingController(rootView: root)
        if #available(macOS 13.0, *) { hosting.sizingOptions = [] }   // 창 크기는 사용자가 정한다(내용의 기본 크기로 되돌리지 않음)
        window.contentViewController = hosting
        window.setFrame(frame, display: false)
        activate()
        window.makeKeyAndOrderFront(nil)
        // 화면에 올릴 때 AppKit이 자리를 바꾸면(겹침 회피 등) 사용자가 정한 자리로 되돌린다
        if window.frame != frame { window.setFrame(frame, display: true) }
    }

    func close() {
        window?.close()
    }

    // MARK: 창

    private func makeWindow() -> NSWindow {
        let frame = Self.restoredFrame(saved: savedFrame, screens: screens(), defaultSize: Self.defaultSize)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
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
        // 내용을 내려 화면 관찰·스크롤 모니터를 정리한다(창 객체는 다시 쓴다).
        window?.contentViewController = nil
        collectionID = nil
    }

    // MARK: 위치 계산(테스트 가능)

    /// 저장된 위치를 지금 화면에 맞춘다 — 크기는 최소 크기 이상·화면 이하, 위치는 화면과 충분히 겹치지 않으면 첫 화면 가운데로.
    nonisolated static func restoredFrame(saved: CGRect?, screens: [CGRect], defaultSize: CGSize) -> CGRect {
        guard let primary = screens.first else { return CGRect(origin: .zero, size: saved?.size ?? defaultSize) }
        func clampSize(_ size: CGSize, in screen: CGRect) -> CGSize {
            CGSize(width: min(max(size.width, minimumSize.width), screen.width),
                   height: min(max(size.height, minimumSize.height), screen.height))
        }
        func centered(_ size: CGSize, in screen: CGRect) -> CGRect {
            CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height).integral
        }
        guard let saved else { return centered(clampSize(defaultSize, in: primary), in: primary) }
        // 저장된 창과 가장 많이 겹치는 화면(겹치는 넓이가 창의 1/4 미만이면 끊긴 화면으로 본다)
        let best = screens.max { $0.intersection(saved).area < $1.intersection(saved).area }!
        guard best.intersection(saved).area >= saved.area / 4 else { return centered(clampSize(saved.size, in: primary), in: primary) }
        let size = clampSize(saved.size, in: best)
        let x = min(max(saved.minX, best.minX), best.maxX - size.width)
        let y = min(max(saved.minY, best.minY), best.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

nonisolated private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
