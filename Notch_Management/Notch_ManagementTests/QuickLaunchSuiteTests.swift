import AppKit
import Foundation
import Testing
@testable import Notch_Management

// MARK: - 공용 헬퍼

private func makeQuickLaunchDefaults() -> UserDefaults {
    let suite = "quick-launch-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

private let calculator = QuickLaunchPin.application(path: "/System/Applications/Calculator.app", name: "계산기")
private let notes = QuickLaunchPin.application(path: "/System/Applications/Notes.app", name: "메모")
private let region = QuickLaunchPin.action(.captureScreenshot)
private let window = QuickLaunchPin.action(.captureActiveWindowScreenshot)
private let saveWorkspace = QuickLaunchPin.action(.saveWorkspace)

// MARK: - 모델

@Suite("QuickLaunch 모델 — 고정 가능한 기능과 분류")
struct QuickLaunchModelTests {

    @Test("고정 가능한 액션은 감사에서 채택한 캡처·워크스페이스 4종뿐이다")
    func pinnableActionsAreTheAuditedSet() {
        #expect(QuickLaunchCatalog.pinnableActions == [
            .captureScreenshot, .captureActiveWindowScreenshot, .saveWorkspace, .restoreLatestWorkspace,
        ])
        #expect(QuickLaunchCatalog.actions(in: .screenshot) == [.captureScreenshot, .captureActiveWindowScreenshot])
        #expect(QuickLaunchCatalog.actions(in: .workspace) == [.saveWorkspace, .restoreLatestWorkspace])
        #expect(QuickLaunchCatalog.actions(in: .tools).isEmpty)
    }

    @Test("파괴적이거나 경로 단축이 없는 액션은 분류가 없다")
    func excludedActionsHaveNoCategory() {
        for action in [AppAction.clearScreenshots, .killAllApps, .killAllAndShutdown, .quitApp, .openTools, .toggleCamera] {
            #expect(QuickLaunchCatalog.category(for: action) == nil)
            #expect(QuickLaunchPin.action(action).category == nil)
        }
    }

    @Test("고정 항목은 종류와 값으로 식별되고 제목을 가진다")
    func pinIdentityAndTitle() {
        #expect(region.id == "action:capture_screenshot")
        #expect(region.title == AppAction.captureScreenshot.label)
        #expect(region.category == .screenshot)
        #expect(calculator.id == "application:/System/Applications/Calculator.app")
        #expect(calculator.title == "계산기")
        #expect(calculator.category == .tools)
        let unnamed = QuickLaunchPin(kind: .application, value: "/Applications/Foo Bar.app", name: nil)
        #expect(unnamed.title == "Foo Bar")
        let removed = QuickLaunchPin(kind: .action, value: "no_such_action", name: nil)
        #expect(removed.action == nil && removed.category == nil)
    }

    @Test("기본 앱 카탈로그는 번들 경로를 안정적인 식별자로 쓴다")
    func builtinToolsHaveStableIDs() {
        let ids = BuiltinTool.catalog.map(\.id)
        #expect(ids == BuiltinTool.catalog.map(\.path))
        #expect(Set(ids).count == ids.count)
    }
}

// MARK: - 저장소

@Suite("MenuBarPinStore — 명시적 고정, 순서, 영속")
@MainActor
struct MenuBarPinStoreTests {

    @Test("고정·해제가 즉시 반영되고 재실행 후에도 유지된다")
    func pinUnpinPersists() {
        let defaults = makeQuickLaunchDefaults()
        let store = MenuBarPinStore(defaults: defaults)
        store.pin(region)
        store.pin(calculator)
        store.pin(region) // 중복 고정은 무시
        #expect(store.pins == [region, calculator])
        #expect(store.isPinned(region))

        let relaunched = MenuBarPinStore(defaults: defaults)
        #expect(relaunched.pins == [region, calculator])

        relaunched.unpin(id: region.id)
        #expect(!relaunched.isPinned(region))
        #expect(MenuBarPinStore(defaults: defaults).pins == [calculator])
    }

    @Test("분류가 없는 액션은 고정할 수 없다")
    func rejectsNonPinnableAction() {
        let store = MenuBarPinStore(defaults: makeQuickLaunchDefaults())
        store.pin(.action(.killAllApps))
        #expect(store.pins.isEmpty)
    }

    @Test("toggle은 고정 상태를 뒤집는다")
    func toggleFlips() {
        let store = MenuBarPinStore(defaults: makeQuickLaunchDefaults())
        store.toggle(notes)
        #expect(store.isPinned(notes))
        store.toggle(notes)
        #expect(!store.isPinned(notes))
    }

    @Test("순서 변경은 같은 분류 안에서만 일어나고 재실행 후에도 유지된다")
    func moveWithinCategoryPersists() {
        let defaults = makeQuickLaunchDefaults()
        let store = MenuBarPinStore(defaults: defaults)
        for pin in [calculator, region, notes, window] { store.pin(pin) }

        #expect(store.pins(in: .tools) == [calculator, notes])
        #expect(!store.canMove(id: calculator.id, by: -1))
        #expect(store.canMove(id: calculator.id, by: 1))
        #expect(!store.canMove(id: notes.id, by: 1))

        store.move(id: notes.id, by: -1)
        #expect(store.pins(in: .tools) == [notes, calculator])
        // 다른 분류의 상대 순서는 그대로
        #expect(store.pins(in: .screenshot) == [region, window])

        store.move(id: notes.id, by: -1) // 이미 맨 위 → 변화 없음
        #expect(store.pins(in: .tools) == [notes, calculator])

        let relaunched = MenuBarPinStore(defaults: defaults)
        #expect(relaunched.pins(in: .tools) == [notes, calculator])
        #expect(relaunched.pins(in: .screenshot) == [region, window])
    }

    @Test("손상되거나 알 수 없는 항목은 버리고 나머지는 살린다")
    func tolerantLoad() throws {
        let defaults = makeQuickLaunchDefaults()
        let json = """
        [
          {"kind":"action","value":"capture_screenshot"},
          {"kind":"future_kind","value":"x"},
          {"kind":"action","value":"no_such_action"},
          {"garbage":true},
          {"kind":"application","value":"/System/Applications/Notes.app","name":"메모"},
          {"kind":"action","value":"capture_screenshot"}
        ]
        """
        defaults.set(Data(json.utf8), forKey: MenuBarPinStore.defaultsKey)
        let store = MenuBarPinStore(defaults: defaults)
        #expect(store.pins == [region, notes])
    }

    @Test("저장 데이터가 JSON 배열이 아니면 빈 목록으로 시작한다")
    func corruptDataStartsEmpty() {
        let defaults = makeQuickLaunchDefaults()
        defaults.set(Data("not json".utf8), forKey: MenuBarPinStore.defaultsKey)
        #expect(MenuBarPinStore(defaults: defaults).pins.isEmpty)
    }
}

// MARK: - 메뉴바 컨트롤러

@MainActor
private final class HandlerProbe {
    var performed: [AppAction] = []
    var launched: [String] = []
    var managementOpened = 0
    var available: Set<AppAction> = Set(QuickLaunchCatalog.pinnableActions)
    var handlerRegistered = true

    var handlers: QuickLaunchMenuBarController.Handlers {
        .init(
            perform: { [unowned self] action in
                guard handlerRegistered else { return false }
                performed.append(action)
                return true
            },
            isAvailable: { [unowned self] in available.contains($0) },
            launchApplication: { [unowned self] path, _ in launched.append(path) },
            openManagement: { [unowned self] in managementOpened += 1 }
        )
    }
}

@Suite("QuickLaunchMenuBarController — 메뉴 구성과 직접 실행")
@MainActor
struct QuickLaunchMenuBarControllerTests {

    private func makeController(
        pins: [QuickLaunchPin],
        probe: HandlerProbe,
        existing: Set<String> = [calculator.value, notes.value]
    ) -> (QuickLaunchMenuBarController, MenuBarPinStore) {
        let store = MenuBarPinStore(defaults: makeQuickLaunchDefaults())
        for pin in pins { store.pin(pin) }
        let controller = QuickLaunchMenuBarController(
            pinStore: store,
            handlers: probe.handlers,
            fileExists: { existing.contains($0) }
        )
        return (controller, store)
    }

    @Test("메뉴는 고정 순서대로 항목을 두고 끝에 관리 항목을 둔다")
    func menuOrderAndFooter() {
        let probe = HandlerProbe()
        let (controller, store) = makeController(pins: [notes, calculator], probe: probe)
        let menu = controller.makeMenu(for: .tools, pins: store.pins(in: .tools))

        #expect(menu.items.map(\.title) == ["메모", "계산기", "", "메뉴바 고정 관리…"])
        #expect(menu.items[0].representedObject as? String == notes.id)
        #expect(menu.items[1].representedObject as? String == calculator.id)
        #expect(menu.items[2].isSeparatorItem)
        #expect(menu.items.allSatisfy { $0.isSeparatorItem || $0.target === controller })
    }

    @Test("액션 항목은 단축키와 같은 핸들러를 실행한다")
    func performsActionThroughHandler() {
        let probe = HandlerProbe()
        let (controller, _) = makeController(pins: [region, saveWorkspace], probe: probe)

        #expect(controller.perform(pinID: region.id))
        #expect(controller.perform(pinID: saveWorkspace.id))
        #expect(probe.performed == [.captureScreenshot, .saveWorkspace])
        #expect(probe.launched.isEmpty)
    }

    @Test("핸들러가 연결되지 않았거나 모르는 항목이면 실행하지 않는다")
    func refusesUnboundOrUnknown() {
        let probe = HandlerProbe()
        probe.handlerRegistered = false
        let (controller, _) = makeController(pins: [region], probe: probe)
        #expect(!controller.perform(pinID: region.id))
        #expect(!controller.perform(pinID: "action:not_pinned"))
    }

    @Test("앱 항목은 앱을 바로 실행하고, 앱이 없으면 실행하지 않는다")
    func launchesApplicationDirectly() {
        let probe = HandlerProbe()
        let missing = QuickLaunchPin.application(path: "/Applications/Gone.app", name: "Gone")
        let (controller, _) = makeController(pins: [calculator, missing], probe: probe)

        #expect(controller.perform(pinID: calculator.id))
        #expect(!controller.perform(pinID: missing.id))
        #expect(probe.launched == [calculator.value])
        #expect(probe.performed.isEmpty)
    }

    @Test("메뉴를 열 때 실행 불가능한 항목은 비활성화된다")
    func validatesAvailability() {
        let probe = HandlerProbe()
        probe.available = [.captureScreenshot]
        let missing = QuickLaunchPin.application(path: "/Applications/Gone.app", name: "Gone")
        let (controller, store) = makeController(pins: [region, saveWorkspace, calculator, missing], probe: probe)

        let workspaceMenu = controller.makeMenu(for: .workspace, pins: store.pins(in: .workspace))
        let screenshotMenu = controller.makeMenu(for: .screenshot, pins: store.pins(in: .screenshot))
        let toolsMenu = controller.makeMenu(for: .tools, pins: store.pins(in: .tools))

        #expect(controller.validateMenuItem(screenshotMenu.items[0]))       // 영역 캡처
        #expect(!controller.validateMenuItem(workspaceMenu.items[0]))       // 저장 불가 상태
        #expect(controller.validateMenuItem(toolsMenu.items[0]))            // 계산기
        #expect(!controller.validateMenuItem(toolsMenu.items[1]))           // 사라진 앱
        #expect(controller.validateMenuItem(toolsMenu.items.last!))         // 관리 항목은 항상 활성

        store.unpin(id: region.id) // 메뉴가 열린 채 고정 해제된 항목
        #expect(!controller.validateMenuItem(screenshotMenu.items[0]))
    }

    @Test("관리 항목은 설정 열기 핸들러를 부른다")
    func managementItemOpensSettings() throws {
        let probe = HandlerProbe()
        let (controller, store) = makeController(pins: [region], probe: probe)
        let menu = controller.makeMenu(for: .screenshot, pins: store.pins(in: .screenshot))
        let manage = try #require(menu.items.last)
        let action = try #require(manage.action)
        NSApp.sendAction(action, to: manage.target, from: manage)
        #expect(probe.managementOpened == 1)
    }

    @Test("메뉴 항목 선택은 해당 고정 항목을 실행한다")
    func menuItemSelectionPerforms() throws {
        let probe = HandlerProbe()
        let (controller, store) = makeController(pins: [window], probe: probe)
        let menu = controller.makeMenu(for: .screenshot, pins: store.pins(in: .screenshot))
        let item = menu.items[0]
        let action = try #require(item.action)
        NSApp.sendAction(action, to: item.target, from: item)
        #expect(probe.performed == [.captureActiveWindowScreenshot])
    }
}

// MARK: - 컨트롤러 연결

@Suite("NotchWindowController — 메뉴바 액션 연결")
@MainActor
struct NotchWindowControllerQuickLaunchTests {

    @Test("핸들러가 연결되기 전에는 실행하지 않고 불가능으로 본다")
    func unboundDoesNothing() {
        let controller = NotchWindowController()
        #expect(!controller.performAppAction(.captureScreenshot))
        #expect(!controller.isAppActionAvailable(.saveWorkspace))
    }

    @Test("연결 후에는 주입된 핸들러로 실행·가용성을 판단한다")
    func boundRoutesToHandlers() {
        let controller = NotchWindowController()
        var performed: [AppAction] = []
        controller.bindAppActions(
            perform: { performed.append($0); return true },
            isAvailable: { $0 != .saveWorkspace }
        )
        #expect(controller.performAppAction(.restoreLatestWorkspace))
        #expect(performed == [.restoreLatestWorkspace])
        #expect(controller.isAppActionAvailable(.captureScreenshot))
        #expect(!controller.isAppActionAvailable(.saveWorkspace))
    }
}

// MARK: - Dust 아바타 On/Off

@Suite("Dust 아바타 On/Off — 쿼터 수집기는 유지")
@MainActor
struct DustAvatarToggleTests {

    /// 앱 호스트 테스트의 `.standard`는 사용자 실제 설정 도메인이다 — 반드시 격리된 저장소를 쓴다.
    private let defaults = makeQuickLaunchDefaults()

    private func makeController() -> DustCompanionController {
        let identityURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dust-identity-\(UUID().uuidString).json")
        return DustCompanionController(
            identityStore: CompanionIdentityStore(fileURL: identityURL),
            defaults: defaults
        )
    }

    @Test("기본값은 아바타 On이다")
    func defaultsToOn() {
        let controller = makeController()
        #expect(!controller.isUserDisabled) // 사용자가 비활성화하지 않음
        #expect(controller.status().isEnabled)
        #expect(!controller.isRunning) // 테스트 런타임에서는 프로세스를 띄우지 않는다
    }

    @Test("Off는 설정을 영속하고 재실행 후에도 유지된다")
    func offPersists() {
        let controller = makeController()
        controller.disable()
        #expect(controller.isUserDisabled)
        #expect(!controller.status().isEnabled)
        #expect(!controller.isRunning)

        let relaunched = makeController()
        #expect(relaunched.isUserDisabled)

        relaunched.enable()
        #expect(!makeController().isUserDisabled)
    }

    @Test("상태 요약은 Off와 쿼터 수집 실행 여부를 구분한다")
    func statusSummary() {
        #expect(DustCompanionStatus(isEnabled: false, isRunning: true, pid: 1).summary == "Avatar Off · Quota Collector")
        #expect(DustCompanionStatus(isEnabled: false, isRunning: false, pid: nil).summary == "Disabled")
        #expect(DustCompanionStatus(isEnabled: true, isRunning: true, pid: 7).summary == "Running · PID 7")
    }

    @Test("아바타 Off면 이벤트는 보내지 않고 control 명령은 보낸다")
    func bridgeGatesEventsButNotControl() throws {
        let io = DustCompanionProcessIO()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        io.configure(process)
        try process.run()

        var avatarEnabled = false
        let bridge = DustBridgeClient(processProvider: { process }, eventsEnabled: { avatarEnabled })
        bridge.post(source: "notch", state: "Idle", message: "hidden")
        bridge.post(event: .hover)
        bridge.control("avatarOff")
        avatarEnabled = true
        bridge.post(source: "notch", state: "Success", message: "shown")

        try io.inputPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        let output = String(decoding: io.outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let lines = output.split(separator: "\n").map(String.init)

        #expect(lines.count == 2)
        #expect(lines.first?.contains("\"command\":\"avatarOff\"") == true)
        #expect(lines.last?.contains("\"state\":\"Success\"") == true)
        #expect(!output.contains("hidden"))
    }
}
