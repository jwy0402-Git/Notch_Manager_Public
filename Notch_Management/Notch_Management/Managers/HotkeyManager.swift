import AppKit
import Combine
import Carbon.HIToolbox

// MARK: - AppAction: 단축키로 호출 가능한 모든 액션

enum AppAction: String, CaseIterable, Identifiable {
    // 탭 전환
    case openScreenshot = "open_screenshot"
    case openTextMemory = "open_text_memory"
    case openWeb        = "open_web"
    case openMirror     = "open_mirror"
    case openTools      = "open_tools"
    case openTimer      = "open_timer"
    case openFileTray   = "open_fileTray"
    // 워크스페이스
    case openWorkspace          = "open_workspace"
    case saveWorkspace          = "save_workspace"
    case restoreLatestWorkspace = "restore_latest_workspace"
    // 스크린샷 탭 액션
    case captureScreenshot = "capture_screenshot"
    case captureActiveWindowScreenshot = "capture_active_window_screenshot"
    case clearScreenshots  = "clear_screenshots"
    // 텍스트 메모리 탭 액션
    case captureSelectedTextMemory = "capture_selected_text_memory"
    // rawValue는 기존 UserDefaults 단축키 설정과의 호환을 위해 유지합니다.
    case pasteLatestScrapedTextMemory = "quick_copy_latest_text_memory"
    // 즐겨찾기 번호 핫키 — 지정 즐겨찾기를 언제든 바로 붙여넣기 (⌥⇧1~9,0 · 슬롯 1~10)
    case pasteFavoriteTextMemory1 = "paste_favorite_text_memory_1"
    case pasteFavoriteTextMemory2 = "paste_favorite_text_memory_2"
    case pasteFavoriteTextMemory3 = "paste_favorite_text_memory_3"
    case pasteFavoriteTextMemory4 = "paste_favorite_text_memory_4"
    case pasteFavoriteTextMemory5 = "paste_favorite_text_memory_5"
    case pasteFavoriteTextMemory6 = "paste_favorite_text_memory_6"
    case pasteFavoriteTextMemory7 = "paste_favorite_text_memory_7"
    case pasteFavoriteTextMemory8 = "paste_favorite_text_memory_8"
    case pasteFavoriteTextMemory9 = "paste_favorite_text_memory_9"
    case pasteFavoriteTextMemory10 = "paste_favorite_text_memory_10"
    // 미러 탭 액션
    case toggleCamera   = "toggle_camera"
    // Dust 아바타
    case restartDust    = "restart_dust"
    case quitDust       = "quit_dust"
    // Notch Manager
    case restartApp     = "restart_app"
    case quitApp        = "quit_app"
    // 시스템 제어
    case killAllApps       = "kill_all_apps"
    case killAllAndShutdown = "kill_all_and_shutdown"

    var id: String { rawValue }

    var sectionLabel: String {
        switch self {
        case .openScreenshot, .openTextMemory, .openWeb, .openMirror,
             .openTools, .openTimer, .openFileTray: return "탭 열기"
        case .openWorkspace, .saveWorkspace,
             .restoreLatestWorkspace:               return "워크스페이스"
        case .captureScreenshot, .captureActiveWindowScreenshot, .clearScreenshots: return "스크린샷"
        case .captureSelectedTextMemory, .pasteLatestScrapedTextMemory,
             .pasteFavoriteTextMemory1, .pasteFavoriteTextMemory2, .pasteFavoriteTextMemory3,
             .pasteFavoriteTextMemory4, .pasteFavoriteTextMemory5, .pasteFavoriteTextMemory6,
             .pasteFavoriteTextMemory7, .pasteFavoriteTextMemory8, .pasteFavoriteTextMemory9,
             .pasteFavoriteTextMemory10:
            return "텍스트 메모리"
        case .toggleCamera:                         return "미러"
        case .restartDust, .quitDust:               return "아바타"
        case .restartApp, .quitApp,
             .killAllApps, .killAllAndShutdown:     return "시스템 제어"
        }
    }

    var label: String {
        switch self {
        case .openScreenshot:     return "스크린샷 탭 열기"
        case .openTextMemory:     return "텍스트 메모리 탭 열기"
        case .openWeb:            return "웹 탭 열기"
        case .openMirror:         return "미러 탭 열기"
        case .openTools:          return "도구 탭 열기"
        case .openTimer:          return "타이머 탭 열기"
        case .openFileTray:       return "파일 트레이 탭 열기"
        case .openWorkspace:          return "워크스페이스 탭 열기"
        case .saveWorkspace:          return "현재 워크스페이스 저장"
        case .restoreLatestWorkspace: return "가장 최근 워크스페이스 복원"
        case .captureScreenshot:  return "영역 캡처"
        case .captureActiveWindowScreenshot: return "활성 창 캡처"
        case .clearScreenshots:   return "스크린샷 전체 삭제"
        case .captureSelectedTextMemory: return "선택 텍스트 저장"
        case .pasteLatestScrapedTextMemory: return "최근 스크랩 붙여넣기"
        case .pasteFavoriteTextMemory1: return "즐겨찾기 1 붙여넣기"
        case .pasteFavoriteTextMemory2: return "즐겨찾기 2 붙여넣기"
        case .pasteFavoriteTextMemory3: return "즐겨찾기 3 붙여넣기"
        case .pasteFavoriteTextMemory4: return "즐겨찾기 4 붙여넣기"
        case .pasteFavoriteTextMemory5: return "즐겨찾기 5 붙여넣기"
        case .pasteFavoriteTextMemory6: return "즐겨찾기 6 붙여넣기"
        case .pasteFavoriteTextMemory7: return "즐겨찾기 7 붙여넣기"
        case .pasteFavoriteTextMemory8: return "즐겨찾기 8 붙여넣기"
        case .pasteFavoriteTextMemory9: return "즐겨찾기 9 붙여넣기"
        case .pasteFavoriteTextMemory10: return "즐겨찾기 10 붙여넣기"
        case .toggleCamera:       return "카메라 켜기/끄기"
        case .restartDust:        return "Dust 아바타 재실행"
        case .quitDust:           return "Dust 아바타 종료"
        case .restartApp:         return "Notch Manager 재시작"
        case .quitApp:            return "Notch Manager 종료"
        case .killAllApps:        return "실행 중인 앱 전체 종료"
        case .killAllAndShutdown: return "앱 종료 후 시스템 종료"
        }
    }

    var defaultsKeyCode:   String { rawValue + "_keyCode" }
    var defaultsModifiers: String { rawValue + "_modifiers" }
    var defaultsDisabled:  String { rawValue + "_disabled" }

    var defaultBinding: ShortcutBinding? {
        switch self {
        case .captureActiveWindowScreenshot:
            return ShortcutBinding(keyCode: 19, modifiers: [.command, .shift]) // ⌘⇧2
        case .captureSelectedTextMemory:
            return ShortcutBinding(keyCode: 8, modifiers: [.option, .shift])
        case .pasteLatestScrapedTextMemory:
            return ShortcutBinding(keyCode: 9, modifiers: [.option, .shift])
        case .pasteFavoriteTextMemory1:
            return ShortcutBinding(keyCode: 18, modifiers: [.option, .shift])  // ⌥⇧1
        case .pasteFavoriteTextMemory2:
            return ShortcutBinding(keyCode: 19, modifiers: [.option, .shift])  // ⌥⇧2
        case .pasteFavoriteTextMemory3:
            return ShortcutBinding(keyCode: 20, modifiers: [.option, .shift])  // ⌥⇧3
        case .pasteFavoriteTextMemory4:
            return ShortcutBinding(keyCode: 21, modifiers: [.option, .shift])  // ⌥⇧4
        case .pasteFavoriteTextMemory5:
            return ShortcutBinding(keyCode: 23, modifiers: [.option, .shift])  // ⌥⇧5
        case .pasteFavoriteTextMemory6:
            return ShortcutBinding(keyCode: 22, modifiers: [.option, .shift])  // ⌥⇧6
        case .pasteFavoriteTextMemory7:
            return ShortcutBinding(keyCode: 26, modifiers: [.option, .shift])  // ⌥⇧7
        case .pasteFavoriteTextMemory8:
            return ShortcutBinding(keyCode: 28, modifiers: [.option, .shift])  // ⌥⇧8
        case .pasteFavoriteTextMemory9:
            return ShortcutBinding(keyCode: 25, modifiers: [.option, .shift])  // ⌥⇧9
        case .pasteFavoriteTextMemory10:
            return ShortcutBinding(keyCode: 29, modifiers: [.option, .shift])  // ⌥⇧0
        default:
            return nil
        }
    }

    /// 즐겨찾기 슬롯 1~10 → 액션의 단일 소스. 슬롯 번호(1-based)와 핫키 액션을 여기서만 매핑하여
    /// 여러 파일에 슬롯↔액션 대응이 흩어지지 않도록 한다.
    static let favoriteTextMemorySlotActions: [AppAction] = [
        .pasteFavoriteTextMemory1, .pasteFavoriteTextMemory2, .pasteFavoriteTextMemory3,
        .pasteFavoriteTextMemory4, .pasteFavoriteTextMemory5, .pasteFavoriteTextMemory6,
        .pasteFavoriteTextMemory7, .pasteFavoriteTextMemory8, .pasteFavoriteTextMemory9,
        .pasteFavoriteTextMemory10
    ]

    /// 슬롯 번호(1-based)에 대응하는 액션. 범위를 벗어나면 nil.
    static func favoriteTextMemorySlotAction(_ slot: Int) -> AppAction? {
        favoriteTextMemorySlotActions.indices.contains(slot - 1) ? favoriteTextMemorySlotActions[slot - 1] : nil
    }
}

enum HotkeyConflictPolicy: String, CaseIterable, Identifiable {
    case ask
    case preferNotch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: return "매번 확인"
        case .preferNotch: return "Notch Manager 우선"
        }
    }

    var description: String {
        switch self {
        case .ask:
            return "mac os 단축키와 겹치면 설정 전 확인합니다."
        case .preferNotch:
            return "겹침 가능성이 있어도 먼저 등록을 시도합니다."
        }
    }
}

// MARK: - ShortcutBinding: 키코드 + 수식키 쌍

struct ShortcutBinding: Equatable {
    var keyCode:   UInt16
    var modifiers: NSEvent.ModifierFlags

    var displayText: String {
        HotkeyManager.format(modifiers: modifiers, keyCode: keyCode)
    }
}

// MARK: - Carbon 콜백 (파일 스코프 C 호환 함수 — 클로저 캡처 불가)
//
// RegisterEventHotKey 는 Accessibility 권한 불필요, App Sandbox 환경에서도 동작.
// NSEvent.addGlobalMonitorForEvents 는 Accessibility 필수이므로 전역 단축키에서 제외.

private func _carbonHotkeyCallback(
    _ callRef:  EventHandlerCallRef?,
    _ event:    EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }

    var hkID = EventHotKeyID()
    guard GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hkID
    ) == noErr else { return OSStatus(eventNotHandledErr) }

    // userData 에는 HotkeyManager 의 unretained 포인터가 들어 있음
    Unmanaged<HotkeyManager>
        .fromOpaque(userData)
        .takeUnretainedValue()
        .handleCarbonHotKey(id: hkID.id)

    return noErr
}

// MARK: - HotkeyManager

/// 앱 내 모든 전역 단축키를 관리합니다.
/// 전역 단축키: Carbon RegisterEventHotKey (Accessibility 불필요)
/// 단축키 녹화: NSEvent 로컬 모니터 (Accessibility 불필요)
class HotkeyManager: ObservableObject {

    // MARK: Published state

    @Published var bindings:       [String: ShortcutBinding] = [:]
    @Published var recordingAction: AppAction? = nil

    // MARK: Carbon 인프라

    private var carbonHandler:  EventHandlerRef?
    private var hotKeyRefs:    [UInt32: EventHotKeyRef] = [:]   // carbonID → ref (해제용)
    private var hotKeyActions: [UInt32: AppAction]      = [:]   // carbonID → action
    private var nextCarbonID:   UInt32 = 1
    private var reportedRegistrationFailures = Set<String>()

    /// Carbon 이벤트 핸들러 시그니처 식별자 ('NHKY')
    private static let kSignature: OSType = 0x4E484B59
    static let conflictPolicyDefaultsKey = "hotkeyConflictPolicy_v1"

    // MARK: 녹화 모니터

    private var recordingGlobalMonitor: Any?
    private var recordingLocalMonitor:  Any?

    // MARK: 액션 핸들러

    private var handlers: [String: () -> Void] = [:]

    // MARK: Life cycle

    init() {
        loadBindings()
        installCarbonHandler()
    }

    deinit {
        unregisterAll()
        cancelRecording()
        if let h = carbonHandler { RemoveEventHandler(h) }
    }

    // MARK: - Carbon 이벤트 핸들러 설치 (앱 시작 시 1회)

    private func installCarbonHandler() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind:  UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            _carbonHotkeyCallback,
            1, &spec,
            selfPtr,
            &carbonHandler
        )
        if status != noErr {
            NSLog("[Notch] Carbon InstallEventHandler 실패: \(status)")
        }
    }

    // MARK: - Carbon 콜백 진입점 (파일 스코프 함수에서 호출)

    /// 파일 스코프 콜백에서 호출 — internal 접근이 필요하여 internal로 유지
    func handleCarbonHotKey(id: UInt32) {
        guard let action = hotKeyActions[id] else { return }
        NSLog("[Hotkey] invoked action=%@", action.rawValue)
        // Carbon 콜백은 메인 스레드에서 오지만, 명시적으로 보장
        DispatchQueue.main.async { [weak self] in
            self?.handlers[action.id]?()
        }
    }

    // MARK: - 핸들러 등록

    func setHandler(for action: AppAction, handler: @escaping () -> Void) {
        handlers[action.id] = handler
    }

    /// 단축키 이외의 진입점(메뉴바 빠른 실행)이 같은 핸들러를 실행한다.
    /// 등록된 핸들러가 없으면 false. 메인 스레드에서 호출한다.
    @discardableResult
    func perform(_ action: AppAction) -> Bool {
        guard let handler = handlers[action.id] else {
            NSLog("[Hotkey] perform skipped action=%@ reason=noHandler", action.rawValue)
            return false
        }
        NSLog("[Hotkey] perform action=%@ via=direct", action.rawValue)
        handler()
        return true
    }

    // MARK: - 전역 단축키 등록/해제

    func registerAll() {
        unregisterAll()
        // Carbon 전역 핫키는 앱 모드에서만 등록한다 (LaunchPolicy 단일 소유자).
        // 테스트 런타임에서 등록하면 러너가 사용자 키 입력을 가로챈다.
        guard LaunchPolicy.allowsGlobalHotkeys() else { return }
        guard !bindings.isEmpty else { return }

        for (actionID, binding) in bindings {
            guard let action = AppAction(rawValue: actionID) else { continue }

            let cid = nextCarbonID
            nextCarbonID += 1

            let hkEventID = EventHotKeyID(signature: Self.kSignature, id: cid)
            var ref: EventHotKeyRef?

            let status = RegisterEventHotKey(
                UInt32(binding.keyCode),
                carbonMods(from: binding.modifiers),
                hkEventID,
                GetApplicationEventTarget(),
                0,
                &ref
            )

            if status == noErr, let r = ref {
                hotKeyRefs[cid]    = r
                hotKeyActions[cid] = action
                NSLog("[Notch] 단축키 등록 ✓  \(binding.displayText) → \(action.label)")
            } else {
                NSLog("[Notch] RegisterEventHotKey 실패 [\(action.label)]: \(status)")
                notifyRegistrationFailure(action: action, binding: binding)
            }
        }
        NSLog("[Notch] 총 \(hotKeyActions.count)개 단축키 등록 완료 (Carbon / Accessibility 불필요)")
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs { UnregisterEventHotKey(ref) }
        hotKeyRefs.removeAll()
        hotKeyActions.removeAll()
    }

    // MARK: - Carbon 수식키 변환 (NSEvent → Carbon)

    private func carbonMods(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift)   { m |= UInt32(shiftKey) }
        if flags.contains(.option)  { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    // MARK: - 저장/불러오기

    private func loadBindings() {
        for action in AppAction.allCases {
            guard !UserDefaults.standard.bool(forKey: action.defaultsDisabled) else { continue }
            let code = UserDefaults.standard.integer(forKey: action.defaultsKeyCode)
            let mods = UserDefaults.standard.integer(forKey: action.defaultsModifiers)
            if UserDefaults.standard.object(forKey: action.defaultsKeyCode) != nil {
                bindings[action.id] = ShortcutBinding(
                    keyCode:   UInt16(code),
                    modifiers: NSEvent.ModifierFlags(rawValue: UInt(mods))
                )
            } else if let binding = action.defaultBinding {
                bindings[action.id] = binding
                saveBinding(binding, for: action)
            }
        }
    }

    private func saveBinding(_ binding: ShortcutBinding, for action: AppAction) {
        UserDefaults.standard.set(Int(binding.keyCode),            forKey: action.defaultsKeyCode)
        UserDefaults.standard.set(Int(binding.modifiers.rawValue), forKey: action.defaultsModifiers)
        UserDefaults.standard.set(false, forKey: action.defaultsDisabled)
    }

    // MARK: - 단축키 녹화

    func startRecording(action: AppAction) {
        cancelRecording()
        recordingAction = action

        // ① 로컬 모니터: 이 앱의 창이 Key window일 때 이벤트 캡처 (Accessibility 불필요)
        recordingLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordKey(event, for: action)
            return nil   // 이벤트 소비
        }

        // ② 글로벌 모니터: 다른 앱이 포커스를 가질 때 캡처 (Accessibility 있을 때만 동작)
        //    없어도 로컬 모니터로 대부분의 녹화 케이스 처리 가능
        if AXIsProcessTrusted() {
            recordingGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.recordKey(event, for: action)
            }
        }
    }

    func cancelRecording() {
        recordingAction = nil
        if let m = recordingGlobalMonitor { NSEvent.removeMonitor(m); recordingGlobalMonitor = nil }
        if let m = recordingLocalMonitor  { NSEvent.removeMonitor(m); recordingLocalMonitor  = nil }
    }

    private func recordKey(_ event: NSEvent, for action: AppAction) {
        // ESC → 녹화 취소
        if event.keyCode == 53 {
            DispatchQueue.main.async { [weak self] in self?.cancelRecording() }
            return
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !mods.isEmpty else { return }   // 수식키 없는 단일 키는 무시

        let binding = ShortcutBinding(keyCode: event.keyCode, modifiers: mods)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.confirmIfSystemOwned(binding) else { return }
            self.bindings[action.id] = binding
            self.saveBinding(binding, for: action)
            self.cancelRecording()
            self.registerAll()   // 새 단축키로 즉시 재등록
        }
    }

    func clearBinding(for action: AppAction) {
        bindings.removeValue(forKey: action.id)
        UserDefaults.standard.removeObject(forKey: action.defaultsKeyCode)
        UserDefaults.standard.removeObject(forKey: action.defaultsModifiers)
        UserDefaults.standard.set(true, forKey: action.defaultsDisabled)
        registerAll()
    }

    // MARK: - 표시 헬퍼

    static func format(modifiers: NSEvent.ModifierFlags, keyCode: UInt16) -> String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option)  { s += "⌥" }
        if modifiers.contains(.shift)   { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        s += keyName(keyCode)
        return s
    }

    static func keyName(_ code: UInt16) -> String {
        let map: [UInt16: String] = [
            0:"A",  1:"S",  2:"D",  3:"F",  4:"H",  5:"G",  6:"Z",  7:"X",  8:"C",  9:"V",
            11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T",
            31:"O", 32:"U", 34:"I", 35:"P", 37:"L", 38:"J", 40:"K", 45:"N", 46:"M",
            18:"1", 19:"2", 20:"3", 21:"4", 23:"5", 22:"6", 26:"7", 28:"8", 25:"9", 29:"0",
            123:"←", 124:"→", 125:"↓", 126:"↑",
            36:"↩", 48:"⇥", 49:"Space", 51:"⌫", 53:"⎋",
            96:"F5",  97:"F6",  98:"F7",  99:"F3",  100:"F8", 101:"F9",
            103:"F11", 109:"F10", 111:"F12", 118:"F4", 120:"F2", 122:"F1",
        ]
        return map[code] ?? "(\(code))"
    }

    static func likelySystemOwned(_ binding: ShortcutBinding) -> Bool {
        let mods = binding.modifiers.intersection([.command, .shift, .option, .control])
        let key = binding.keyCode
        let reserved: [(UInt16, NSEvent.ModifierFlags)] = [
            (49, [.command]),                 // Spotlight
            (48, [.command]),                 // 앱 전환
            (48, [.command, .shift]),         // 역방향 앱 전환
            (20, [.command, .shift]),         // 스크린샷
            (21, [.command, .shift]),
            (23, [.command, .shift]),
            (53, [.command, .option]),        // 강제 종료
            (123, [.control]), (124, [.control]),
            (125, [.control]), (126, [.control]),
            (126, [.control, .command]),
            (125, [.control, .command])
        ]
        return reserved.contains { $0.0 == key && $0.1 == mods }
    }

    private func currentConflictPolicy() -> HotkeyConflictPolicy {
        let raw = UserDefaults.standard.string(forKey: Self.conflictPolicyDefaultsKey)
        return raw.flatMap(HotkeyConflictPolicy.init(rawValue:)) ?? .ask
    }

    private func confirmIfSystemOwned(_ binding: ShortcutBinding) -> Bool {
        guard Self.likelySystemOwned(binding) else { return true }
        guard currentConflictPolicy() == .ask else { return true }

        let alert = NSAlert()
        alert.messageText = "단축키 중복 가능성"
        alert.informativeText = "설정하신 단축키가 mac os 할당과 중복되는데, 노치 매니져의 단축키 설정을 우선하실 건가요?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Notch Manager 우선")
        alert.addButton(withTitle: "다른 키 설정")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func notifyRegistrationFailure(action: AppAction, binding: ShortcutBinding) {
        let key = "\(action.id):\(binding.displayText)"
        guard !reportedRegistrationFailures.contains(key) else { return }
        reportedRegistrationFailures.insert(key)
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "단축키 등록 실패"
            alert.informativeText = "mac os에서 선점하고 있는 단축키가 중복 할당되어 다른 키를 설정해 주십시오.\n\n\(action.label): \(binding.displayText)"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "확인")
            alert.runModal()
        }
    }
}
