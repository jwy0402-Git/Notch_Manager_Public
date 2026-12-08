import AppKit
import SwiftUI
import Combine

// MARK: - NotchWindowController

/// 명시적 @MainActor: SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor 환경에서
/// NSObject 서브클래스의 암묵적 격리 추론 불안정 문제를 방지
@MainActor
class NotchWindowController: NSObject, ObservableObject {

    // MARK: Properties

    private var panel: NotchPanel?
    private var hostingView: NSHostingView<NotchRootView>?
    /// 노치 위치 고정(Build 4) — 시트 부착 위치 지정·화면 변경 재배치. 패널 델리게이트로 강하게 보관한다.
    private lazy var panelAnchor: NotchPanelAnchor = {
        let anchor = NotchPanelAnchor(screenProvider: { [weak self] in self?.targetScreen })
        anchor.onReposition = { [weak self] frame in self?.hostingView?.frame = CGRect(origin: .zero, size: frame.size) }
        return anchor
    }()
    // Phase C4: 이벤트 기반 호버 감지 — 글로벌(타 앱 위 커서) + 로컬(자기 패널 위 커서)
    private var hoverGlobalMonitor: Any?
    private var hoverLocalMonitor: Any?
    private var collapseWorkItem: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    @Published var isExpanded:  Bool     = false
    @Published var isHovering:  Bool     = false
    @Published var selectedTab: NotchTab = .screenshot
    @Published private(set) var lastUserSelectedTab: NotchTab = .screenshot
    @Published private(set) var dustCompanionStatus = DustCompanionStatus(
        isEnabled: true,
        isRunning: false,
        pid: nil
    )

    /// 마지막 사용 탭 영속화 키. 숨김 탭 키는 TabVisibilityStore.key("hiddenTabs_v1")와 공유.
    private static let lastTabDefaultsKey    = "lastUserSelectedTab_v1"
    private static let hiddenTabsDefaultsKey = "hiddenTabs_v1"

    /// 탭 선택 영속 저장소. 앱 호스트 테스트는 격리 suite를 주입한다 — `.standard`는 사용자 실제 설정 도메인이라
    /// 테스트의 탭 선택이 사용자의 마지막 탭을 덮어썼다(2026-10-31).
    private let tabDefaults: UserDefaults

    init(tabDefaults: UserDefaults = .standard) {
        self.tabDefaults = tabDefaults
        super.init()
    }

    // 여러 View/Manager가 공유하는 스토어 — NotchRootView에 주입됨
    let weatherManager       = WeatherManager()
    /// Galaxy 전송(NotchBridge) — 기본 꺼짐, File Tray가 화면을 맡는다.
    let notchBridge          = NotchBridgeController()
    /// 파일 기록·분류·아카이브(Smart Transfer Shelf) — File Tray 화면이 없어도 송수신 이력을 쌓도록 컨트롤러가 소유한다.
    let smartArchive         = SmartArchiveController()
    /// Notch Activity Glow(Build 4) — 전송·보관·격리·복원·Auto-Review 상태를 모아 셸 테두리에 보일 작업 하나를 고른다.
    private(set) lazy var activityCenter = NotchActivityCenter(defaults: tabDefaults)
    /// Auto-Review 독립 창(Build 4) — 노치 패널의 시트가 아닌 별도 창, 크기·위치는 tabDefaults에 저장.
    private(set) lazy var autoReviewWindow = AutoReviewWindowController(archive: smartArchive, defaults: tabDefaults)
    let memoryMonitor        = MemoryMonitor()
    let audioTriggerService  = AudioTriggerService()
    let speechService        = SpeechRecognitionService()
    lazy var assistantStateStore = AssistantStateStore(
        audioTrigger: audioTriggerService,
        speechService: speechService
    )

    /// 메뉴바 빠른 실행 — 사용자가 고정한 항목과 순서. 도구 탭·설정 탭과 메뉴바가 같은 인스턴스를 쓴다.
    let menuBarPinStore = MenuBarPinStore()
    private var quickLaunchMenuBar: QuickLaunchMenuBarController?
    /// NotchRootView가 단축키 핸들러 등록 후 주입한다 (핸들러가 소유하는 스토어가 뷰에 있기 때문).
    private var appActionPerformer: ((AppAction) -> Bool)?
    private var appActionAvailability: ((AppAction) -> Bool)?

    private var codingQuotaStatusManager: CodingQuotaStatusManager?
    private let dustCompanionController = DustCompanionController()
    private var isDustCompanionWired = false

    // 파일 드래그 감지: AppKit draggingEntered/Exited 콜백으로만 갱신
    // NSPasteboard 폴링 방식은 드래그 종료 후에도 파일 타입을 보유해 false-positive를 유발
    private var fileDragOpenedPanel  = false
    private var fileDragSwitchedTab  = false
    private var transientTabBeforeFileDrag: NotchTab?
    private var internalFileDragLocalMonitor: Any?
    private var internalFileDragGlobalMonitor: Any?
    private var internalFileDragCleanupWorkItem: DispatchWorkItem?
    // 실제 드래그 활성 상태 — 콜백 기반이므로 stale 없음
    var isDraggingFilesActive = false
    @Published private(set) var isInternalFileDragActive = false

    /// AppKit 드롭 컨테이너가 받은 외부 파일 — NotchRootView의 onChange가 처리 후 비움
    @Published var droppedFileURLs: [URL] = []

    /// 커서가 패널 영역을 벗어난 뒤 닫히기까지 대기 시간 (초). 설정 탭에서 변경 가능.
    @Published var collapseDelay: Double = {
        let v = UserDefaults.standard.double(forKey: "collapseDelay")
        return v > 0 ? v : 1.2
    }()

    var menuBarHeight: CGFloat {
        NotchGeometry.menuBarHeight(on: targetScreen)
    }

    private var reducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var targetScreen: NSScreen {
        NSScreen.screens.first { $0.localizedName.contains("Built-in") }
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    // MARK: Setup

    func showPanel() {
        loadPersistedTab()
        setupPanel()
        startHoverMonitoring()
        // 날씨는 사용자가 켰을 때만 위치를 쓴다 — 시작 시에는 이미 허용된 경우의 갱신만 하고 요청하지 않는다.
        weatherManager.refreshIfAuthorized()
        // NotchBridge는 사용자가 켜 둔 경우에만 LAN 포트를 연다. 수신 요청이 오면 File Tray를 연다.
        notchBridge.onIncomingRequest = { [weak self] in self?.openTab(.fileTray) }
        smartArchive.activity = activityCenter
        smartArchive.presentAutoReview = { [weak self] id, tab in self?.autoReviewWindow.show(collectionID: id, tab: tab) }
        activityCenter.follow(notchBridge)
        notchBridge.startIfEnabled()
        codingQuotaStatusManager = CodingQuotaStatusManager()
        codingQuotaStatusManager?.install()
        installQuickLaunchMenuBar()
        wireDustCompanionActions()
        dustCompanionController.startIfAvailable()
        refreshDustStatus()
        wireDustCompanion()
        // Mic 팝업 응답 완료 후 Speech 권한 순차 요청 (팝업 동시 발생 방지)
        audioTriggerService.onMicPermissionResolved = { [weak self] in
            self?.speechService.requestAuthorization()
        }
        speechService.wire(to: audioTriggerService)   // Phase 2: 버퍼 relay + state 구독
        // 패널 표시와 마이크 기동은 분리한다.
        // start()는 VoiceTriggerSettings opt-in이 켜져 있을 때만 실제로 마이크를 연다.
        // 기본값은 비활성이므로, 사용자가 켜지 않으면 여기서 마이크가 열리지 않는다.
        startVoiceTriggerIfEnabled()
        NotificationCenter.default.publisher(for: .dustOpenNotch)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.openTab(.systemInfo) }
            .store(in: &cancellables)
    }

    // MARK: - 메뉴바 빠른 실행

    private func installQuickLaunchMenuBar() {
        // 메뉴바 아이콘은 패널과 같은 UI 표면이다 — 단위 테스트 런타임에서는 만들지 않는다.
        guard LaunchPolicy.allowsPanel(), quickLaunchMenuBar == nil else { return }
        let menuBar = QuickLaunchMenuBarController(
            pinStore: menuBarPinStore,
            handlers: .init(
                perform: { [weak self] action in self?.performAppAction(action) ?? false },
                isAvailable: { [weak self] action in self?.isAppActionAvailable(action) ?? false },
                launchApplication: { path, name in UserApp(name: name, bundlePath: path).launch() },
                openManagement: { [weak self] in self?.openTab(.settings) }
            )
        )
        menuBar.install()
        quickLaunchMenuBar = menuBar
    }

    /// 단축키와 같은 AppAction 핸들러를 메뉴바에서도 쓰도록 연결한다.
    func bindAppActions(
        perform: @escaping (AppAction) -> Bool,
        isAvailable: @escaping (AppAction) -> Bool
    ) {
        appActionPerformer = perform
        appActionAvailability = isAvailable
    }

    /// 핸들러가 아직 연결되지 않았으면 false (실행하지 않음).
    @discardableResult
    func performAppAction(_ action: AppAction) -> Bool {
        appActionPerformer?(action) ?? false
    }

    func isAppActionAvailable(_ action: AppAction) -> Bool {
        appActionAvailability?(action) ?? false
    }

    /// 사용자가 음성 트리거를 켠 경우에만 마이크를 연다.
    /// 설정 변경 시 이 메서드를 다시 호출하면 즉시 반영된다.
    func startVoiceTriggerIfEnabled() {
        guard VoiceTriggerSettings.shouldStartCapture() else { return }
        audioTriggerService.start()
    }

    /// 음성 트리거 opt-in을 켜거나 끈다. 끄면 즉시 마이크를 닫는다.
    func setVoiceTriggerEnabled(_ enabled: Bool) {
        VoiceTriggerSettings.setEnabled(enabled)
        if enabled {
            startVoiceTriggerIfEnabled()
        } else {
            audioTriggerService.stop()
            speechService.stopRecognition()
        }
    }

    private func wireDustCompanion() {
        guard !isDustCompanionWired else { return }
        isDustCompanionWired = true

        DustEventBus.shared.$currentEvent
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.dustCompanionController.bridge.post(event: event)
            }
            .store(in: &cancellables)

        memoryMonitor.$usedFrac
            .map { DustState.from(frac: $0) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.dustCompanionController.bridge.postMemoryState(state)
            }
            .store(in: &cancellables)

        // Dust 아바타의 메모리 압력 반응을 유지하되, 화면에 보이지 않는 소비자이므로
        // 훨씬 느린 주기를 요구한다. 컴패니언이 꺼지면 수요가 사라져 폴링도 멈춘다.
        syncCompanionMemoryDemand()
    }

    /// 아바타가 떠 있을 때만 메모리 폴링 수요를 건다.
    /// 아바타 Off인 컴패니언은 쿼터 수집기로만 돌므로 메모리 상태를 소비하지 않는다.
    private func syncCompanionMemoryDemand() {
        memoryMonitor.setDemand(
            .dustCompanion,
            active: dustCompanionController.isAvatarActive,
            interval: 15.0
        )
    }

    private func wireDustCompanionActions() {
        dustCompanionController.onStatusChanged = { [weak self] in
            self?.refreshDustStatus()
            // 컴패니언이 켜지거나 꺼지면 메모리 폴링 수요도 함께 조정한다.
            self?.syncCompanionMemoryDemand()
        }
        dustCompanionController.onOpenPanel = { [weak self] panel in
            self?.openTab(Self.tabForDustPanel(panel))
        }
        dustCompanionController.onRetryOperation = { [weak self] operation in
            guard let self else { return }
            switch operation {
            case "workspaceRestore":
                self.openTab(.workspaceRestore)
                NotificationCenter.default.post(name: .dustRetryWorkspaceRestore, object: nil)
            case "displayPreparation":
                self.openTab(.settings)
                NotificationCenter.default.post(name: .dustRetryDisplayPreparation, object: nil)
            default:
                self.openTab(.systemInfo)
            }
        }
    }

    /// Dust 아바타 On/Off (영속). Off는 아바타 창·애니메이션·관측 폴링과 Swift 쪽 아바타 전용
    /// 이벤트 전달을 멈추고, 메뉴바 Coding Quota 수집은 유지한다.
    func setDustAvatarEnabled(_ enabled: Bool) {
        if enabled {
            dustCompanionController.enable()
        } else {
            dustCompanionController.disable()
        }
        refreshDustStatus()
        syncCompanionMemoryDemand()
    }

    func restartDustAvatar() {
        dustCompanionController.restart()
        refreshDustStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            Task { @MainActor in self?.refreshDustStatus() }
        }
    }

    /// "아바타 종료"는 아바타 Off와 같다. 프로세스를 죽이면 쿼터 수집까지 멈추기 때문이다.
    func stopDustAvatar() {
        setDustAvatarEnabled(false)
    }

    func beginDustScreenshotCapture(mode: ScreenshotCaptureMode) {
        dustCompanionController.beginScreenshotCapture(mode: mode)
    }

    func endDustScreenshotCapture(mode: ScreenshotCaptureMode) {
        dustCompanionController.endScreenshotCapture(mode: mode)
    }

    func refreshDustStatus() {
        dustCompanionStatus = dustCompanionController.status()
    }

    /// Workspace Restore 옵저버용 실이벤트 (source="workspace"). 실패 항목명을 workspaceContext로 전달.
    func postWorkspaceEvent(state: String, name: String?, failedAppNames: [String], message: String) {
        var ctx: [String: Any] = [:]
        if let name { ctx["name"] = name }
        if !failedAppNames.isEmpty {
            ctx["failedItems"] = failedAppNames.prefix(12).map { ["id": $0, "name": $0] }
        }
        let severity = state == "Error" ? "error" : (state == "Success" ? "success" : "info")
        let ttl: Int? = state == "Restoring" ? nil : (state == "Success" ? 3000 : 6000)
        dustCompanionController.bridge.post(
            source: "workspace",
            state: state,
            message: message,
            severity: severity,
            ttlMs: ttl,
            workspaceId: name,
            taskId: "workspace:restore",
            blocking: state == "Error",
            completed: state == "Success",
            workspaceContext: ctx.isEmpty ? nil : ctx
        )
    }

    /// Display Preparation 옵저버용 실이벤트 (source="display").
    func postDisplayEvent(state: String, displayCount: Int, message: String) {
        let severity = state == "Error" ? "error"
            : (state == "Success" ? "success" : (state == "Warning" ? "warning" : "info"))
        let ttl: Int? = (state == "Planning" || state == "Restoring") ? nil : (state == "Success" ? 3000 : 6000)
        dustCompanionController.bridge.post(
            source: "display",
            state: state,
            message: message,
            severity: severity,
            ttlMs: ttl,
            displayId: "display:preparation",
            taskId: "display:preparation",
            blocking: state == "Error"
        )
    }

    private static func tabForDustPanel(_ panel: String?) -> NotchTab {
        switch panel {
        case "screenshot": return .screenshot
        case "textMemory": return .textMemory
        case "web": return .web
        case "mirror": return .mirror
        case "tools": return .tools
        case "timer": return .timer
        case "fileTray": return .fileTray
        case "aiAssistant", "assistant": return .assistant
        case "workspaceRestore": return .workspaceRestore
        case "settings": return .settings
        case "systemInfo": return .systemInfo
        default: return .systemInfo
        }
    }

    func hidePanel() {
        stopHoverMonitoring()
        panel?.orderOut(nil)
    }

    /// 앱 종료 시 호출 — Dust 동반 프로세스를 종료해 잔존/중복 프로세스를 방지한다.
    func teardown() {
        notchBridge.stop()
        dustCompanionController.stop()
        codingQuotaStatusManager?.uninstall()
        quickLaunchMenuBar?.uninstall()
        hidePanel()
    }

    private func setupPanel() {
        // 부작용 기동 판단은 LaunchPolicy가 단일 소유자다.
        // 단위 테스트 런타임에서는 NSPanel을 만들지 않는다.
        guard LaunchPolicy.allowsPanel() else { return }
        let screen = targetScreen
        let frame = NotchGeometry.panelFrame(on: screen)

        let newPanel = NotchPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.level = .statusBar
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        newPanel.ignoresMouseEvents = true   // 닫혀 있을 때는 클릭/커서 투과
        newPanel.isMovable = false

        let rootView = NotchRootView(
            controller:     self,
            memoryMonitor:  memoryMonitor
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = CGRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]

        // AppKit 수준 드롭 컨테이너 — SwiftUI 렌더 타이밍과 무관하게 항상 파일 드롭을 수신
        let dropContainer = FileTrayDropContainerView(frame: CGRect(origin: .zero, size: frame.size))
        dropContainer.autoresizingMask = [.width, .height]
        dropContainer.onFileDrop = { [weak self] urls in
            guard let self else { return }
            self.droppedFileURLs = urls
            self.showFileTrayForFileDrag()
            self.finishFileDrag(restorePreviousTab: false)
        }
        dropContainer.onDragEnter = { [weak self] in
            self?.beginFileDrag()
        }
        dropContainer.onDragExit = { [weak self] in
            self?.finishFileDrag(restorePreviousTab: true)
        }
        dropContainer.overlayWillIntercept = { [weak self] in
            self?.selectedTab == .web
        }
        dropContainer.isInternalDragActive = { [weak self] in
            self?.isInternalFileDragActive ?? false
        }
        dropContainer.addSubview(hosting)

        // 파일 드롭 오버레이 — hosting 다음에 추가해 z-order 최상위 확보
        // WKWebView 탭에서만 드롭을 선점 (shouldIntercept = web 탭일 때만)
        let fileOverlay = FileDropOverlayView(frame: CGRect(origin: .zero, size: frame.size))
        fileOverlay.autoresizingMask = [.width, .height]
        fileOverlay.onFileDrop = { [weak self] urls in
            guard let self else { return }
            self.droppedFileURLs = urls
            self.showFileTrayForFileDrag()
            self.finishFileDrag(restorePreviousTab: false)
        }
        fileOverlay.shouldIntercept = { [weak self] in
            self?.selectedTab == .web
        }
        fileOverlay.getDragState = { [weak self] in
            self?.isDraggingFilesActive ?? false
        }
        fileOverlay.onDragEnter = { [weak self] in
            self?.beginFileDrag()
        }
        fileOverlay.onDragExit = { [weak self] in
            self?.finishFileDrag(restorePreviousTab: true)
        }
        fileOverlay.isInternalDragActive = { [weak self] in
            self?.isInternalFileDragActive ?? false
        }
        dropContainer.addSubview(fileOverlay)

        newPanel.contentView = dropContainer
        newPanel.delegate = panelAnchor
        panelAnchor.startObserving(newPanel)

        self.panel = newPanel
        self.hostingView = hosting
        newPanel.orderFrontRegardless()
    }

    // MARK: - 마우스 Hover 감지 (이벤트 기반)
    //
    // Phase C4: 0.016s(60fps) 상시 타이머 → NSEvent 모니터로 전환.
    // 마우스가 정지해 있으면 이벤트가 없어 CPU 사용이 0에 수렴하고,
    // 이동 중에는 디바이스 이벤트 레이트(≥60Hz)로 호출돼 응답성은 동일하다.
    //
    // 모니터 구성:
    //  - global: 다른 앱 위에 커서가 있을 때 (자기 앱 이벤트는 수신 불가)
    //  - local:  자기 패널 위에 커서가 있을 때
    //  - .leftMouseDragged: 파일 드래그 중에는 mouseMoved가 발생하지 않으므로 필수
    //  - .leftMouseUp: 드래그 종료 시 fileDragOpenedPanel 리셋 보장

    private static let hoverEventMask: NSEvent.EventTypeMask =
        [.mouseMoved, .leftMouseDragged, .leftMouseUp]

    private func startHoverMonitoring() {
        stopHoverMonitoring()
        // 전역 NSEvent 모니터는 앱 모드에서만 설치한다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsGlobalEventMonitors() else { return }
        hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.hoverEventMask) { [weak self] _ in
            self?.checkMouseProximity()
        }
        hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.hoverEventMask) { [weak self] event in
            self?.checkMouseProximity()
            return event
        }
    }

    private func stopHoverMonitoring() {
        if let m = hoverGlobalMonitor { NSEvent.removeMonitor(m); hoverGlobalMonitor = nil }
        if let m = hoverLocalMonitor  { NSEvent.removeMonitor(m); hoverLocalMonitor  = nil }
    }

    private func checkMouseProximity() {
        guard let panel else { return }

        // ── 서브 윈도우가 열려 있는 동안 collapse 완전 억제 ─────────────
        //
        // 두 가지 케이스:
        //   ① SwiftUI .popover() — 패널의 child window 로 부착됨
        //      panel.childWindows 에 window 가 존재하면 팝오버가 열린 상태
        //   ② NSOpenPanel(chooseSaveFolder) — runModal() 로 key window 를 획득
        //      NSApp.keyWindow 가 panel 이 아닌 다른 윈도우를 가리킴
        //
        // 두 경우 모두 collapse 타이머를 취소하고 즉시 반환한다.
        let hasChildWindow      = panel.childWindows?.isEmpty == false
        // Auto-Review 독립 창은 예외 — 그 창을 쓰는 동안에도 노치 패널은 평소처럼 접힌다(Build 4).
        let externalWindowIsKey = Self.keyWindowKeepsPanelOpen(NSApp.keyWindow, panel: panel)
        if hasChildWindow || externalWindowIsKey {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            return
        }

        let screen       = targetScreen
        let mouse        = NSEvent.mouseLocation
        let triggerRect  = NotchGeometry.triggerRect(on: screen)
        let shellRect    = NotchGeometry.shellFrame(on: screen)
        // 유지 영역은 창이 아니라 Shell 기준 — 창에는 그림자 여백(shadowMargin)이 더해져 있다.
        let keepOpenRect = shellRect.insetBy(dx: -30, dy: -10)
        let inTrigger    = triggerRect.contains(mouse)
        let inKeepOpen   = keepOpenRect.contains(mouse)

        // 펼친 상태에서 Shell 밖(그림자·좌우 여백) 클릭은 아래 앱으로 통과시킨다.
        // 그림자 픽셀은 반투명이라 창 서버가 창의 일부로 보고 클릭을 가로챈다.
        // 버튼을 누른 채 끄는 중에는 바꾸지 않는다(슬라이더·드래그 추적이 끊기지 않게).
        if isExpanded && NSEvent.pressedMouseButtons == 0 {
            panel.ignoresMouseEvents = !shellRect.contains(mouse)
        }

        // 닫힌 상태에서 트리거 영역 위에 파일 드래그 → FileTray 탭으로 자동 오픈
        if !isExpanded && inTrigger && isDraggingFilesActive && !isInternalFileDragActive && !fileDragOpenedPanel {
            fileDragOpenedPanel = true
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            withAnimation(DS.Animation.expand(reducedMotion: reducedMotion)) {
                isExpanded = true
            }
            panel.ignoresMouseEvents = false
            showFileTrayForFileDrag()
            return
        }
        // 드래그가 끝나면 플래그 리셋
        if fileDragOpenedPanel && !isDraggingFilesActive {
            finishFileDrag(restorePreviousTab: true)
        }

        if inTrigger && !isExpanded {
            // ① 열기
            isHovering = true
            DustEventBus.shared.post(.hover)
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            restoreLastUserSelectedTab()
            withAnimation(DS.Animation.expand(reducedMotion: reducedMotion)) {
                isExpanded = true
            }
            panel.ignoresMouseEvents = false

        } else if !inTrigger && !isExpanded {
            // 트리거 밖 + 닫힘 → hover 해제
            if isHovering { isHovering = false }
        } else if inTrigger && !isExpanded {
            if !isHovering { isHovering = true }
        } else if isExpanded && inKeepOpen {
            // ② 패널 안 — 닫기 예약 취소
            collapseWorkItem?.cancel()
            collapseWorkItem = nil

        } else if isExpanded && !inKeepOpen && collapseWorkItem == nil {
            // ③ 패널 밖 — delay 후 닫기 예약
            let keepRect = keepOpenRect
            let delay    = collapseDelay
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                // Phase C4: 이벤트 기반 전환 후에는 실행 시점에 팝오버/모달 상태를 재확인해야 한다.
                // (폴링 시절에는 매 틱 검사로 collapse 예약 자체가 취소됐음)
                let hasChild  = self.panel?.childWindows?.isEmpty == false
                let externalKey = Self.keyWindowKeepsPanelOpen(NSApp.keyWindow, panel: self.panel)
                if !hasChild && !externalKey && !keepRect.contains(NSEvent.mouseLocation) {
                    withAnimation(DS.Animation.collapse(reducedMotion: self.reducedMotion)) {
                        self.isExpanded = false
                        self.isHovering = false
                    }
                    self.panel?.ignoresMouseEvents = true
                }
                self.collapseWorkItem = nil
            }
            collapseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    // MARK: - 공개 메서드

    /// 단축키 등으로 직접 토글 (이미 @MainActor 컨텍스트에서 호출)
    func togglePanel() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        let opening = !isExpanded
        if opening { restoreLastUserSelectedTab() }
        let anim = opening
            ? DS.Animation.expand(reducedMotion: reducedMotion)
            : DS.Animation.collapse(reducedMotion: reducedMotion)
        withAnimation(anim) { isExpanded = opening }
        panel?.ignoresMouseEvents = !opening
    }

    /// 특정 탭을 열고, 패널이 닫혀 있으면 함께 엶
    func openTab(_ tab: NotchTab) {
        selectUserTab(tab)
        if !isExpanded {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            withAnimation(DS.Animation.expand(reducedMotion: reducedMotion)) {
                isExpanded = true
            }
            panel?.ignoresMouseEvents = false
        }
        // 웹 탭이면 키 윈도우 포커스 확보
        if tab == .web {
            focusWebPanel()
        }
    }

    func selectUserTab(_ tab: NotchTab) {
        transientTabBeforeFileDrag = nil
        fileDragOpenedPanel = false
        fileDragSwitchedTab = false
        lastUserSelectedTab = tab
        // 앱 재시작 후 복원을 위해 명시적 사용자 선택만 영속화.
        // 트랜지언트 파일-드래그 탭 전환은 selectUserTab 을 거치지 않으므로 저장되지 않는다.
        tabDefaults.set(tab.rawValue, forKey: Self.lastTabDefaultsKey)
        withAnimation(DS.Animation.contentFade) {
            selectedTab = tab
        }
    }

    private func restoreLastUserSelectedTab() {
        guard selectedTab != lastUserSelectedTab else { return }
        selectedTab = lastUserSelectedTab
    }

    /// 콜드 스타트 시 영속화된 마지막 사용 탭을 복원한다 (setupPanel 이전 호출 필수).
    /// 매핑 실패·숨김 탭은 .screenshot 으로 폴백해 숨긴 탭이 한 프레임도 노출되지 않게 한다.
    private func loadPersistedTab() {
        guard let raw  = tabDefaults.string(forKey: Self.lastTabDefaultsKey),
              let tab  = NotchTab(rawValue: raw) else { return }   // 없거나 손상 → 기본값 .screenshot 유지
        // 숨김 탭 가드: TabVisibilityStore 와 공유 키. .settings 는 항상 표시되므로 예외.
        let hidden = Set(tabDefaults.stringArray(forKey: Self.hiddenTabsDefaultsKey) ?? [])
        guard tab == .settings || !hidden.contains(tab.rawValue) else { return }
        selectedTab         = tab
        lastUserSelectedTab = tab
    }

    func beginFileDrag() {
        guard !isInternalFileDragActive else {
            isDraggingFilesActive = false
            return
        }
        isDraggingFilesActive = true
    }

    func showFileTrayForFileDrag() {
        guard !isInternalFileDragActive else { return }
        if transientTabBeforeFileDrag == nil {
            transientTabBeforeFileDrag = selectedTab
        }
        selectedTab = .fileTray
    }

    func beginInternalFileDrag() {
        isInternalFileDragActive = true
        isDraggingFilesActive = false
        fileDragSwitchedTab = false
        fileDragOpenedPanel = false
        installInternalFileDragEndObservers()
    }

    func finishInternalFileDrag() {
        isInternalFileDragActive = false
        isDraggingFilesActive = false
        fileDragSwitchedTab = false
        fileDragOpenedPanel = false
        transientTabBeforeFileDrag = nil
        removeInternalFileDragEndObservers()
    }

    func finishFileDrag(restorePreviousTab: Bool) {
        isDraggingFilesActive = false
        fileDragSwitchedTab = false
        fileDragOpenedPanel = false

        guard restorePreviousTab,
              let previous = transientTabBeforeFileDrag else {
            transientTabBeforeFileDrag = nil
            return
        }

        transientTabBeforeFileDrag = nil
        if selectedTab == .fileTray {
            selectedTab = previous
        }
    }

    private func installInternalFileDragEndObservers() {
        removeInternalFileDragEndObservers()
        // 전역 NSEvent 모니터는 앱 모드에서만 설치한다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsGlobalEventMonitors() else { return }

        internalFileDragLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            Task { @MainActor in self?.finishInternalFileDrag() }
            return event
        }
        internalFileDragGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            Task { @MainActor in self?.finishInternalFileDrag() }
        }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.finishInternalFileDrag() }
        }
        internalFileDragCleanupWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func removeInternalFileDragEndObservers() {
        if let monitor = internalFileDragLocalMonitor {
            NSEvent.removeMonitor(monitor)
            internalFileDragLocalMonitor = nil
        }
        if let monitor = internalFileDragGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            internalFileDragGlobalMonitor = nil
        }
        internalFileDragCleanupWorkItem?.cancel()
        internalFileDragCleanupWorkItem = nil
    }

    /// 웹뷰 키보드 입력을 위해 패널을 Key Window 로 승격
    func focusWebPanel() {
        panel?.makeKeyAndOrderFront(nil)
    }

    func setCollapseDelay(_ seconds: Double) {
        collapseDelay = max(0.3, min(5.0, seconds))
        UserDefaults.standard.set(collapseDelay, forKey: "collapseDelay")
    }

    /// 기준 위치로 되돌린다(같으면 그대로, 시트가 붙어 있으면 시트가 닫힐 때) — 위치 계산은 NotchPanelAnchor 한 곳.
    func repositionPanel() {
        guard let panel else { return }
        panelAnchor.reposition(panel)
    }

    // MARK: - 캡처 전후 패널 상태 관리

    /// 화면 캡처 오버레이를 띄우기 전에 패널을 접습니다.
    /// 패널이 캡처 화면에 포함되지 않도록 하기 위함입니다.
    /// 다른 키 창이 노치 패널을 펼친 채 붙잡아 두는가 — 색상 패널·팝오버 같은 보조 창은 그렇다.
    /// Auto-Review·Smart Backup 독립 창은 아니다(창을 쓰는 동안 노치 패널이 접혀 창을 가리지 않게, Build 4·v0.1.3 B7).
    static func keyWindowKeepsPanelOpen(_ key: NSWindow?, panel: NSWindow?) -> Bool {
        guard let key, key !== panel else { return false }
        return key.identifier != AutoReviewWindowController.identifier && key.identifier != SmartBackupWindowController.identifier
    }

    func collapseForCapture() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        withAnimation(.easeOut(duration: 0.15)) {
            isExpanded = false
        }
        panel?.ignoresMouseEvents = true
    }

    /// 캡처가 취소되거나 실패한 경우 패널을 복원합니다. (Bug A)
    func restoreAfterCapture() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        withAnimation(DS.Animation.expand(reducedMotion: reducedMotion)) {
            isExpanded = true
        }
        panel?.ignoresMouseEvents = false
    }

}
