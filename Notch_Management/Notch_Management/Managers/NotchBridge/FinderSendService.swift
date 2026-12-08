import AppKit

// MARK: - Finder에서 보내기(v0.1.3 B10) — macOS 서비스 제공자
//
// Info.plist의 NSServices("NotchBridge로 보내기")가 Finder 우클릭 메뉴(서비스)에 항목을 만든다. 누르면 시스템이 이 객체의
// `sendViaNotchBridge(_:userData:error:)`를 부른다(앱이 꺼져 있으면 먼저 실행한다). 서비스 호출은 바로 돌려주고,
// 기기 고르기·알림은 그 뒤 메인 큐에서 한다 — 호출을 붙잡고 있으면 Finder가 기다린다.
// 받는 기기는 항상 그 자리에서 묻는다(기기마다 단추 하나 — 한 번 누르면 보낸다). 앱에서 미리 골라 둘 필요가 없다.
// 전송 자체는 파일 트레이와 같은 경로(`NotchBridgeController.send`)다 — 기록·진행 표시·실패 처리가 같다.

@MainActor
final class FinderSendService: NSObject {
    private let bridge: () -> NotchBridgeController?
    /// 시험·미리보기에서 화면(알림 창)을 띄우지 않고 결정을 받는다.
    var presenter: FinderSendPresenting = FinderSendAlerts()

    /// 지난번에 고른 기기(지문) — 다음에 기본 단추(Enter)가 된다. 보내는 곳을 정해 두는 설정이 아니다(매번 묻는다).
    private let defaults: UserDefaults
    static let lastDeviceKey = "notchBridge.finderSend.lastDevice"

    init(bridge: @escaping () -> NotchBridgeController?, defaults: UserDefaults = .standard) {
        self.bridge = bridge
        self.defaults = defaults
        super.init()
    }

    /// 앱 시작 때 한 번 — 서비스 제공자로 등록하고 시스템의 서비스 목록을 새로 읽게 한다.
    /// 시험 실행 중에는 등록하지 않는다(시험용 빌드가 Finder 메뉴의 호출을 받지 않게).
    func register() {
        guard LaunchPolicy.current == .app else { return }
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    /// NSServices의 NSMessage("sendViaNotchBridge")가 부르는 메서드. 이름·서명을 바꾸면 메뉴 항목이 동작하지 않는다.
    @objc func sendViaNotchBridge(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        NSLog("[NotchBridge] finder send: %d item(s)", urls.count)
        DispatchQueue.main.async { [weak self] in self?.handle(urls) }
    }

    /// 받은 경로를 보낸다(또는 고르게 하거나, 보낼 수 없는 이유를 알린다).
    func handle(_ urls: [URL]) {
        let items = FinderSend.items(urls)
        guard let bridge = bridge() else {
            presenter.explain(.bridgeOff)
            return
        }
        let last = defaults.string(forKey: Self.lastDeviceKey)
        switch FinderSend.decide(items: items, enabled: bridge.isEnabled, candidates: Self.candidates(bridge), lastUsed: last) {
        case .choose(let candidates):
            presenter.choose(candidates, summary: FinderSend.summary(items)) { [defaults] picked in
                guard let picked else { return }
                defaults.set(picked.id, forKey: Self.lastDeviceKey)
                bridge.send(items, to: picked.device)
                NSLog("[NotchBridge] finder send: sent %d item(s) to the chosen device", items.count)
            }
        case .unavailable(let problem):
            presenter.explain(problem)
        }
    }

    static func candidates(_ bridge: NotchBridgeController) -> [FinderSendCandidate] {
        let remote = bridge.remote.onlineFingerprints
        return bridge.trustedDevices.map { device in
            FinderSendCandidate(device: device, displayName: bridge.displayName(for: device), isOnline: device.isOnline() || remote.contains(device.id))
        }
    }
}

@MainActor
protocol FinderSendPresenting {
    func choose(_ candidates: [FinderSendCandidate], summary: String, completion: @escaping (FinderSendCandidate?) -> Void)
    func explain(_ problem: FinderSendProblem)
}

/// 기본 화면 — 시스템 알림 창. 기기가 적으면(3대까지) 기기마다 단추 하나: 누르면 바로 그 기기로 보낸다(첫 단추 = Enter).
/// 더 많으면 단추가 넘치므로 목록(팝업 버튼)에서 고르고 "보내기"를 누른다.
@MainActor
struct FinderSendAlerts: FinderSendPresenting {
    static let buttonLimit = 3

    func choose(_ candidates: [FinderSendCandidate], summary: String, completion: @escaping (FinderSendCandidate?) -> Void) {
        let alert = NSAlert()
        alert.messageText = "어느 기기로 보낼까요?"
        alert.informativeText = summary + (candidates.contains(where: \.isOnline) ? "" : "\n지금 연결된 기기가 없습니다 — 기기의 NotchBridge가 켜져 있는지 확인하세요.")
        let asButtons = candidates.count <= Self.buttonLimit
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        if asButtons {
            for candidate in candidates { alert.addButton(withTitle: FinderSend.buttonTitle(candidate)) }
        } else {
            for candidate in candidates { popup.addItem(withTitle: FinderSend.buttonTitle(candidate)) }
            popup.setAccessibilityLabel("보낼 기기")
            alert.accessoryView = popup
            alert.addButton(withTitle: "보내기")
        }
        let cancel = alert.addButton(withTitle: "취소")
        cancel.keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        let pressed = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let index = asButtons ? pressed : (pressed == 0 ? popup.indexOfSelectedItem : -1)
        completion(candidates.indices.contains(index) ? candidates[index] : nil)
    }

    func explain(_ problem: FinderSendProblem) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = problem.title
        alert.informativeText = problem.detail
        alert.addButton(withTitle: "확인")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
