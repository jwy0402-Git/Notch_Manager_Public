import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2 Build 4 — 노치 패널 위치 고정. 실제 NotchPanel(테두리 없음·nonactivating·statusBar)을 화면 맨 위에 두고
// 시트·중첩 시트·교체·화면 변경 알림을 거쳐도 패널 상단이 화면 상단(노치)에 붙어 있는지 잰다. 창은 투명(알파 0.02)이다.

@MainActor
private func spin(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

@MainActor
private final class PanelHarness {
    let screen: NSScreen
    let panel: NotchPanel
    let anchor: NotchPanelAnchor

    init(attachAnchor: Bool = true) {
        screen = NSScreen.screens.first { $0.localizedName.contains("Built-in") } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = NotchGeometry.panelFrame(on: screen)
        panel = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.02
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.contentView = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let screen = self.screen
        anchor = NotchPanelAnchor(screenProvider: { screen })
        if attachAnchor { panel.delegate = anchor }
        panel.orderFrontRegardless()
    }

    func sheet(_ height: CGFloat) -> NSWindow {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        w.alphaValue = 0.02
        return w
    }

    var topGap: CGFloat { screen.frame.maxY - panel.frame.maxY }
    func close() { panel.orderOut(nil) }
}

@MainActor
@Suite("노치 패널 위치 고정 (v0.1.2 Build 4)", .serialized)
struct NotchPositionTests {
    @Test("시트·중첩 시트·교체 동안과 뒤에도 패널 상단이 화면 상단에 붙어 있다(델리게이트가 시트 위치를 노치 아래로 지정)")
    func sheetsDoNotMovePanel() async {
        let h = PanelHarness(); defer { h.close() }
        #expect(h.topGap < 0.5)
        let a = h.sheet(600), b = h.sheet(500), c = h.sheet(400)
        h.panel.beginSheet(a, completionHandler: nil)
        await spin(0.5)
        #expect(h.topGap < 0.5, "sheet open")
        #expect(abs(a.frame.maxY - (h.screen.frame.maxY - NotchGeometry.topInset(on: h.screen))) < 1.5, "sheet sits just below the notch strip")
        a.beginSheet(b, completionHandler: nil)                      // 중첩 시트(Auto-Review 흐름)
        await spin(0.5)
        #expect(h.topGap < 0.5, "nested sheet open")
        a.endSheet(b)
        await spin(0.4)
        h.panel.endSheet(a)
        await spin(0.5)
        #expect(h.topGap < 0.5, "after nested close")
        h.panel.beginSheet(a, completionHandler: nil)                // 교체
        await spin(0.4)
        h.panel.endSheet(a); h.panel.beginSheet(c, completionHandler: nil)
        await spin(0.5)
        h.panel.endSheet(c)
        await spin(0.5)
        #expect(h.topGap < 0.5, "after swap")
    }

    @Test("회귀 기준: 델리게이트가 없으면 중첩 시트 뒤 패널이 메뉴바 높이만큼 내려간 채 남는다(수리 전 결함 재현)")
    func unfixedPanelStaysDownAfterNestedSheets() async {
        let h = PanelHarness(attachAnchor: false); defer { h.close() }
        let a = h.sheet(600), b = h.sheet(500)
        h.panel.beginSheet(a, completionHandler: nil)
        await spin(0.5)
        a.beginSheet(b, completionHandler: nil)
        await spin(0.4)
        a.endSheet(b)
        await spin(0.4)
        h.panel.endSheet(a)
        await spin(0.5)
        #expect(h.topGap > 10, "AppKit leaves the panel displaced after nested sheets (root cause)")
    }

    @Test("화면 변경 알림 → 기준 위치로, 시트가 붙어 있으면 미뤘다가 시트가 닫힐 때")
    func screenChangeRepositionsAndDefersDuringSheet() async {
        let h = PanelHarness(); defer { h.close(); h.anchor.stopObserving() }
        h.anchor.startObserving(h.panel)
        var moved = h.panel.frame; moved.origin.y -= 40
        h.panel.setFrame(moved, display: false)
        #expect(h.topGap > 30)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await spin(0.3)
        #expect(h.topGap < 0.5)
        // 시트가 붙어 있는 동안에는 옮기지 않고 미룬다
        let a = h.sheet(500)
        h.panel.beginSheet(a, completionHandler: nil)
        await spin(0.4)
        h.panel.setFrame(moved, display: false)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        await spin(0.3)
        #expect(h.anchor.pendingReposition)
        #expect(h.topGap > 30)
        h.panel.endSheet(a)
        await spin(0.5)
        #expect(h.topGap < 0.5)
        #expect(!h.anchor.pendingReposition)
        // 이미 기준 위치면 다시 옮기지 않는다(떨림 없음)
        #expect(!h.anchor.reposition(h.panel))
    }

    @Test("메뉴바 자동 숨김(visibleFrame 기준 0) → 노치 안전 영역 높이, 시트 부착 높이, 프레임 비교")
    func geometryRules() {
        #expect(NotchGeometry.topInset(visibleDerived: 33, safeAreaTop: 32) == 33)
        #expect(NotchGeometry.topInset(visibleDerived: 0, safeAreaTop: 32) == 32)
        #expect(NotchGeometry.topInset(visibleDerived: 0, safeAreaTop: 0) == 0)
        #expect(NotchGeometry.sheetAttachmentY(contentHeight: 485, topInset: 33) == 452)
        #expect(NotchGeometry.framesMatch(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0.3, y: -0.2, width: 10, height: 10.4)))
        #expect(!NotchGeometry.framesMatch(CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0, y: 33, width: 10, height: 10)))
    }
}
