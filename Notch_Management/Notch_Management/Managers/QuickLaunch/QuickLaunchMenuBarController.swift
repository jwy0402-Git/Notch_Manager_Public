import AppKit
import Combine

// MARK: - QuickLaunchMenuBarController
//
// 사용자가 고정한 기능을 분류별 메뉴바 아이콘으로 노출한다.
//  - 분류마다 NSStatusItem 하나. 고정 항목이 없는 분류는 아이콘을 만들지 않는다.
//  - 메뉴 항목은 목적 기능을 바로 실행한다. 액션은 단축키와 같은 핸들러를 쓰므로
//    Notch 탭 이동을 거치지 않는다 (워크스페이스 복원처럼 원래 탭을 여는 액션은 그대로 연다).
//  - 기존 Coding Quota 아이콘과는 독립이다.

@MainActor
final class QuickLaunchMenuBarController: NSObject, NSMenuItemValidation {

    struct Handlers {
        /// 등록된 AppAction 핸들러 실행. 핸들러가 없으면 false.
        var perform: (AppAction) -> Bool
        /// 메뉴를 열 때 항목 활성화 여부 (예: 복원 진행 중에는 저장 불가).
        var isAvailable: (AppAction) -> Bool
        var launchApplication: (_ path: String, _ name: String) -> Void
        var openManagement: () -> Void
    }

    private let pinStore: MenuBarPinStore
    private let handlers: Handlers
    private let fileExists: (String) -> Bool
    private var statusItems: [QuickLaunchCategory: NSStatusItem] = [:]
    private var subscription: AnyCancellable?

    init(
        pinStore: MenuBarPinStore,
        handlers: Handlers,
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.pinStore = pinStore
        self.handlers = handlers
        self.fileExists = fileExists
        super.init()
    }

    var installedCategories: Set<QuickLaunchCategory> { Set(statusItems.keys) }

    func install() {
        // @Published는 구독 즉시 현재 값을 보내므로 초기 동기화도 이 경로로 처리된다.
        // willSet 시점의 새 값을 그대로 받아 쓰므로 pinStore.pins를 다시 읽지 않는다.
        subscription = pinStore.$pins.sink { [weak self] pins in
            self?.sync(pins)
        }
    }

    func uninstall() {
        subscription = nil
        for item in statusItems.values { NSStatusBar.system.removeStatusItem(item) }
        statusItems.removeAll()
    }

    // MARK: - 아이콘 동기화

    private func sync(_ pins: [QuickLaunchPin]) {
        // 새 아이콘은 기존 아이콘의 왼쪽에 붙는다. 역순으로 만들어야 기본 배치가 분류 순서와 같다.
        for category in QuickLaunchCategory.allCases.reversed() {
            let categoryPins = pins.filter { $0.category == category }
            guard !categoryPins.isEmpty else {
                removeStatusItem(for: category)
                continue
            }
            let item = statusItems[category] ?? makeStatusItem(for: category)
            item.menu = makeMenu(for: category, pins: categoryPins)
        }
    }

    private func makeStatusItem(for category: QuickLaunchCategory) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // 사용자가 ⌘-드래그로 옮긴 위치를 기억한다. 과거에 메뉴바 밖으로 끌어낸 기록이 있어도 다시 보이게 한다.
        item.autosaveName = "NotchManager.QuickLaunch.\(category.rawValue)"
        item.isVisible = true
        if let button = item.button {
            let image = NSImage(
                systemSymbolName: category.symbolName,
                accessibilityDescription: "Notch Manager \(category.title)"
            )
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Notch Manager · \(category.title)"
        }
        statusItems[category] = item
        NSLog("[QuickLaunch] status item installed category=%@", category.rawValue)
        return item
    }

    private func removeStatusItem(for category: QuickLaunchCategory) {
        guard let item = statusItems.removeValue(forKey: category) else { return }
        NSStatusBar.system.removeStatusItem(item)
        NSLog("[QuickLaunch] status item removed category=%@", category.rawValue)
    }

    // MARK: - 메뉴

    func makeMenu(for category: QuickLaunchCategory, pins: [QuickLaunchPin]) -> NSMenu {
        let menu = NSMenu(title: category.title)
        menu.autoenablesItems = true
        for pin in pins {
            let item = NSMenuItem(title: pin.title, action: #selector(performPin(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pin.id
            item.image = menuImage(for: pin)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let manage = NSMenuItem(title: "메뉴바 고정 관리…", action: #selector(openManagement(_:)), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        return menu
    }

    private func menuImage(for pin: QuickLaunchPin) -> NSImage? {
        switch pin.kind {
        case .application:
            guard fileExists(pin.value),
                  let icon = NSWorkspace.shared.icon(forFile: pin.value).copy() as? NSImage else { return nil }
            icon.size = NSSize(width: 16, height: 16)
            return icon
        case .action:
            guard let action = pin.action else { return nil }
            let image = NSImage(
                systemSymbolName: QuickLaunchCatalog.symbolName(for: action),
                accessibilityDescription: action.label
            )
            image?.isTemplate = true
            return image
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(performPin(_:)) else { return true }
        guard let id = menuItem.representedObject as? String,
              let pin = pinStore.pins.first(where: { $0.id == id }) else { return false }
        return isLaunchable(pin)
    }

    func isLaunchable(_ pin: QuickLaunchPin) -> Bool {
        switch pin.kind {
        case .action:      return pin.action.map(handlers.isAvailable) ?? false
        case .application: return fileExists(pin.value)
        }
    }

    // MARK: - 실행

    @objc private func performPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        perform(pinID: id)
    }

    @objc private func openManagement(_ sender: NSMenuItem) {
        handlers.openManagement()
    }

    /// 고정 항목 하나를 실행한다. 실행을 시작했으면 true.
    @discardableResult
    func perform(pinID: String) -> Bool {
        guard let pin = pinStore.pins.first(where: { $0.id == pinID }) else {
            NSLog("[QuickLaunch] perform skipped reason=unknownPin id=%@", pinID)
            return false
        }
        // 활성 창 캡처는 전면 앱을 대상으로 하므로, 메뉴 실행 시점의 전면 앱을 남긴다.
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        NSLog("[QuickLaunch] perform id=%@ frontmost=%@", pin.id, frontmost)
        switch pin.kind {
        case .action:
            guard let action = pin.action, handlers.perform(action) else {
                NSLog("[QuickLaunch] perform failed reason=noHandler id=%@", pin.id)
                return false
            }
            return true
        case .application:
            guard fileExists(pin.value) else {
                NSLog("[QuickLaunch] perform failed reason=appMissing path=%@", pin.value)
                return false
            }
            handlers.launchApplication(pin.value, pin.title)
            return true
        }
    }
}
