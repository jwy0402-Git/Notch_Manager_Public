import AppKit

// MARK: - 노치 패널 위치 고정 (v0.1.2 Build 4)
//
// 근본 원인(프로브로 재현, qa/v0.1.2_B4/notch-position-rca.txt):
//   테두리 없는 패널이 메뉴바 영역까지 덮고 있을 때 시트를 붙이면 AppKit이 시트를 메뉴바 아래에 두려고 패널 전체를
//   메뉴바 높이(33pt)만큼 내린다. 시트를 닫으면 대개 되돌리지만, **시트 위에 시트를 연 경우(중첩)** 마지막 시트를 닫아도
//   패널이 내려간 채 남는다 — 모음 상세(시트) 안에서 유사 사진·세부 분류·보관함(중첩 시트)을 연 Auto-Review 흐름이 정확히 이 경우다.
// 수리: 패널 델리게이트가 시트 부착 위치를 패널 안 노치 아래로 지정한다(`window(_:willPositionSheet:using:)`).
//   그러면 AppKit이 패널을 옮기지 않고, 시트는 이전과 같은 화면 위치(메뉴바 바로 아래)에 열린다.
//   보조 장치: 화면 구성 변경·잠자기 복귀 때 기준 위치로 되돌린다(시트가 붙어 있는 동안은 미뤘다가 시트가 닫힐 때),
//   시트가 닫힐 때 기준 위치에서 벗어나 있으면 되돌린다. 프레임이 이미 같으면 아무것도 하지 않는다(떨림 없음).
// 위치 계산은 `NotchGeometry.panelFrame`(기준 프레임)과 `NotchGeometry.topInset`(노치 띠 높이) 한 곳에서만 한다.

final class NotchPanelAnchor: NSObject, NSWindowDelegate {
    /// 패널을 놓을 화면(내장 디스플레이 우선) — 컨트롤러가 정한다.
    var screenProvider: () -> NSScreen?
    /// 위치를 되돌린 뒤(호스팅 뷰 크기 맞추기 등).
    var onReposition: (CGRect) -> Void = { _ in }
    private(set) var pendingReposition = false
    private var observers: [NSObjectProtocol] = []

    init(screenProvider: @escaping () -> NSScreen?) {
        self.screenProvider = screenProvider
        super.init()
    }

    deinit { stopObserving() }

    // MARK: 시트 부착 위치

    func window(_ window: NSWindow, willPositionSheet sheet: NSWindow, using rect: NSRect) -> NSRect {
        guard let content = window.contentView, let screen = screenProvider() ?? window.screen else { return rect }
        var r = rect
        r.origin.y = NotchGeometry.sheetAttachmentY(contentHeight: content.bounds.height, topInset: NotchGeometry.topInset(on: screen))
        return r
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel.attachedSheet == nil else { return }
        // 시트가 닫혔다 — 미뤄 둔 재배치를 하거나, AppKit이 되돌리지 않은 경우 기준 위치로.
        pendingReposition = false
        reposition(panel)
    }

    // MARK: 기준 위치

    /// 기준 프레임과 다를 때만 옮긴다. 시트가 붙어 있으면 미룬다(시트가 닫힐 때 처리). 옮겼으면 true.
    @discardableResult
    func reposition(_ panel: NSWindow) -> Bool {
        guard let screen = screenProvider() else { return false }
        if panel.attachedSheet != nil { pendingReposition = true; return false }
        let target = NotchGeometry.panelFrame(on: screen)
        guard !NotchGeometry.framesMatch(panel.frame, target) else { return false }
        panel.setFrame(target, display: true, animate: false)
        onReposition(target)
        return true
    }

    /// 화면 구성 변경(디스플레이 연결·해제·해상도·메뉴바 자동 숨김)과 잠자기 복귀 때 기준 위치로 되돌린다.
    func startObserving(_ panel: NSWindow) {
        stopObserving()
        let handler: (Notification) -> Void = { [weak self, weak panel] _ in
            guard let self, let panel else { return }
            self.reposition(panel)
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: handler))
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: handler))
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: handler))
    }

    func stopObserving() {
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
    }
}
