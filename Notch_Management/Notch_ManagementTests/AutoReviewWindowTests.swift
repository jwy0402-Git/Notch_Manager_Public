import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2 Build 4 — Auto-Review 독립 창: 노치 패널과 분리, 크기·위치 저장/복원(격리 UserDefaults), 끊긴 화면 보정,
// 같은 창 재사용, 닫으면 내용 정리, 이 창이 키 창이어도 노치 패널은 접힐 수 있음. 앱 활성화는 주입(테스트가 포커스를 뺏지 않게).

@MainActor
@Suite("Auto-Review 독립 창 (v0.1.2 Build 4)", .serialized)
struct AutoReviewWindowTests {
    private let screen = CGRect(x: 0, y: 0, width: 1728, height: 1084)

    @Test("위치 계산: 저장 없음 → 화면 가운데 기본 크기, 화면 안 → 그대로, 너무 크면 화면 크기, 일부 벗어나면 안으로, 끊긴 화면 → 첫 화면 가운데")
    func restoredFrame() {
        let d = AutoReviewWindowController.defaultSize
        let first = AutoReviewWindowController.restoredFrame(saved: nil, screens: [screen], defaultSize: d)
        #expect(first.size == d && abs(first.midX - screen.midX) <= 1 && abs(first.midY - screen.midY) <= 1)
        let inside = CGRect(x: 100, y: 120, width: 1000, height: 800)
        #expect(AutoReviewWindowController.restoredFrame(saved: inside, screens: [screen], defaultSize: d) == inside)
        let huge = AutoReviewWindowController.restoredFrame(saved: CGRect(x: 0, y: 0, width: 4000, height: 3000), screens: [screen], defaultSize: d)
        #expect(huge.size == screen.size && screen.contains(huge))
        let tiny = AutoReviewWindowController.restoredFrame(saved: CGRect(x: 10, y: 10, width: 100, height: 100), screens: [screen], defaultSize: d)
        #expect(tiny.size == AutoReviewWindowController.minimumSize)
        let spill = AutoReviewWindowController.restoredFrame(saved: CGRect(x: 1400, y: 600, width: 900, height: 700), screens: [screen], defaultSize: d)
        #expect(screen.contains(spill) && spill.size == CGSize(width: 900, height: 700))
        let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
        let onExternal = CGRect(x: 2000, y: 100, width: 900, height: 700)
        #expect(AutoReviewWindowController.restoredFrame(saved: onExternal, screens: [screen, external], defaultSize: d) == onExternal)
        let gone = AutoReviewWindowController.restoredFrame(saved: onExternal, screens: [screen], defaultSize: d)
        #expect(screen.contains(gone) && gone.size == onExternal.size && abs(gone.midX - screen.midX) <= 1)
    }

    @Test("열기·이동·닫기·다시 열기: 독립 창(제목·닫기·크기 조절), 위치 저장·복원, 같은 창 재사용, 닫으면 내용 정리")
    func showMoveCloseReopen() throws {
        let suite = "auto-review-window-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = SmartArchiveController(databaseURL: nil)
        guard case .success(let a) = archive.createCollection(name: "주말 여행", fileIDs: []),
              case .success(let b) = archive.createCollection(name: "가족", fileIDs: []) else { throw CancellationError() }
        var activations = 0
        let screen = self.screen
        let controller = AutoReviewWindowController(archive: archive, defaults: defaults, screens: { [screen] }, activate: { activations += 1 })
        defer { controller.close() }
        controller.show(collectionID: a.id, tab: .similar)
        let window = try #require(controller.window)
        window.alphaValue = 0.02
        #expect(window.identifier == AutoReviewWindowController.identifier)
        #expect(window.styleMask.contains(.titled) && window.styleMask.contains(.resizable) && window.styleMask.contains(.closable))
        #expect(window.title == "Auto-Review — 주말 여행")
        #expect(window.isVisible && activations == 1)
        #expect(window.contentMinSize == AutoReviewWindowController.minimumSize)
        #expect(window.frame.size == AutoReviewWindowController.defaultSize)
        #expect(!(window.parent != nil) && window.level == .normal)   // 노치 패널의 시트·자식이 아님
        // 사용자가 옮기고 크기를 바꿈 → 다른 모음을 열어도 같은 창·같은 자리
        let moved = CGRect(x: 200, y: 150, width: 1000, height: 760)
        window.setFrame(moved, display: false)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
        controller.show(collectionID: b.id, tab: .exact)
        #expect(controller.window === window && window.frame == moved && window.title == "Auto-Review — 가족")
        #expect(controller.collectionID == b.id)
        // 닫기 → 내용 정리, 위치 저장
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        #expect(window.frame == moved, "before close \(window.frame)")
        controller.close()
        #expect(!window.isVisible && window.contentViewController == nil && controller.collectionID == nil)
        #expect(defaults.string(forKey: AutoReviewWindowController.frameKey).map(NSRectFromString) == moved)
        // 새 컨트롤러(앱 재실행) → 저장된 자리
        let again = AutoReviewWindowController(archive: archive, defaults: defaults, screens: { [screen] }, activate: {})
        defer { again.close() }
        again.show(collectionID: a.id, tab: .similar)
        again.window?.alphaValue = 0.02
        #expect(again.window?.frame == moved)
    }

    @Test("노치 패널 접힘: 보조 창(색상 패널 등)이 키 창이면 펼친 채, Auto-Review 창이면 접힐 수 있음")
    func keyWindowPolicy() {
        let panel = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let helper = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let review = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        review.identifier = AutoReviewWindowController.identifier
        #expect(!NotchWindowController.keyWindowKeepsPanelOpen(nil, panel: panel))
        #expect(!NotchWindowController.keyWindowKeepsPanelOpen(panel, panel: panel))
        #expect(NotchWindowController.keyWindowKeepsPanelOpen(helper, panel: panel))
        #expect(!NotchWindowController.keyWindowKeepsPanelOpen(review, panel: panel))
    }
}
