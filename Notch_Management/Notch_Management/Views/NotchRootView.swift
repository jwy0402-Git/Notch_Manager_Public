import SwiftUI
import AppKit

// MARK: - NotchRootView

struct NotchRootView: View {

    @ObservedObject var controller:     NotchWindowController
    @ObservedObject var memoryMonitor:  MemoryMonitor

    @StateObject private var screenshotStore = ScreenshotStore()
    @StateObject private var textMemoryStore = TextMemoryStore()
    @StateObject private var cameraManager  = CameraManager()
    @StateObject private var userTabStore   = UserTabStore()
    @StateObject private var timerStore     = TimerStore()
    @StateObject private var fileTrayStore  = FileTrayStore()
    @StateObject private var hotkeyManager  = HotkeyManager()
    @StateObject private var screenCapture  = ScreenCaptureManager()
    @StateObject private var screenshotWorkflow = ScreenshotWorkflowController()
    @StateObject private var tabVisibility  = TabVisibilityStore()
    @StateObject private var restoreVM      = RestoreViewModel()
    private let textCaptureService = TextSelectionCaptureService()
    private let textPasteService = TextMemoryPasteService()

    // Glass Appearance Settings
    @StateObject private var glassSettings = GlassAppearanceSettings.shared

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("screenshotCaptureMode") private var screenshotCaptureModeRaw: String = ScreenshotCaptureMode.clean.rawValue
    @AppStorage("windowCaptureScope") private var windowCaptureScopeRaw: String = WindowCaptureScope.activeWindow.rawValue
    @AppStorage("screenshotWorkflowMode") private var screenshotWorkflowModeRaw: String = ScreenshotWorkflowMode.saveClipboardDrag.rawValue
    @AppStorage("screenshotDebugOverlay") private var screenshotDebugOverlay = false

    // 이전 탭 추적 (슬라이드 방향 결정)
    @State private var previousTab: NotchTab = .screenshot
    @State private var lastObservedTab: NotchTab = .screenshot
    @State private var textCaptureFeedback: TextCaptureFeedback?
    @State private var isTextCaptureInFlight = false

    private let pillW:   CGFloat = NotchGeometry.pillWidth
    private var pillH:   CGFloat { controller.menuBarHeight }
    private let expandW: CGFloat = NotchGeometry.shellWidth
    private var expandH: CGFloat { controller.menuBarHeight + NotchGeometry.panelContentHeight }
    private var curW:    CGFloat { controller.isExpanded ? expandW : pillW }
    private var curH:    CGFloat { controller.isExpanded ? expandH : pillH }
    private var curR:    CGFloat { controller.isExpanded ? GlassSurfaceLevel.shell.cornerRadius : pillH / 2 }

    // Floating Navigation 블록 — 탭 콘텐츠와 웹 레이어 오프셋이 같은 값을 써야 겹치거나 틈이 생기지 않는다.
    private static let navHeight:      CGFloat = 38
    private static let navTopInset:    CGFloat = 6
    private static let navBottomInset: CGFloat = 8
    private static let navSideInset:   CGFloat = 12
    private var navBlockHeight: CGFloat { Self.navTopInset + Self.navHeight + Self.navBottomInset }

    private var isWebTab: Bool { controller.selectedTab == .web }

    // 복원 단계 변화 감지용 토큰 (RestorePhase는 Equatable이 아니므로 String으로 환원)
    private var restorePhaseToken: String {
        switch restoreVM.phase {
        case .idle:       return "idle"
        case .saving:     return "saving"
        case .previewing: return "previewing"
        case .preparing:  return "preparing"
        case .executing:  return "executing"
        case .completed:  return "completed"
        }
    }

    // Display Preparation 상태 변화 감지용 토큰
    private var displayToken: String {
        let topo: String
        switch restoreVM.topologyResult {
        case .some(.exactMatch):                      topo = "exact"
        case .some(.degradedMatch(_, let missing)):   topo = "degraded:\(missing.count)"
        case .some(.abort):                           topo = "abort"
        case .none:                                   topo = "none"
        }
        let preparing: Bool = { if case .preparing = restoreVM.phase { return true } else { return false } }()
        return "\(topo)|wake:\(restoreVM.isWakingDisplays)|prep:\(preparing)|err:\(restoreVM.preparationError != nil)"
    }

    // 현재 복원 단계 → Workspace Restore 옵저버 실이벤트 (source="workspace")
    private func emitWorkspaceEvent() {
        switch restoreVM.phase {
        case .preparing(let snap, _, _):
            controller.postWorkspaceEvent(state: "Restoring", name: workspaceName(snap), failedAppNames: [], message: "작업 공간 복원 준비 중")
        case .executing:
            controller.postWorkspaceEvent(state: "Restoring", name: nil, failedAppNames: [], message: "작업 공간 복원 실행 중")
        case .completed(let plan):
            let failed = failedAppNames(plan)
            if plan.hasAborted || plan.isMajorityFailed {
                controller.postWorkspaceEvent(state: "Error", name: nil, failedAppNames: failed, message: "복원 실패 · \(plan.failedCount)개 항목")
            } else {
                controller.postWorkspaceEvent(state: "Success", name: nil, failedAppNames: failed,
                    message: failed.isEmpty ? "작업 공간 복원 완료" : "복원 완료 · 일부 \(plan.failedCount)개 실패")
            }
        case .idle, .saving, .previewing:
            break
        }
    }

    // 현재 디스플레이 상태 → Display Preparation 옵저버 실이벤트 (source="display")
    private func emitDisplayEvent() {
        let count = NSScreen.screens.count
        if let err = restoreVM.preparationError {
            controller.postDisplayEvent(state: "Error", displayCount: count, message: "디스플레이 준비 실패 · \(err)")
            return
        }
        if case .preparing = restoreVM.phase {
            controller.postDisplayEvent(state: "Planning", displayCount: count, message: "디스플레이 준비 중 · 모니터 \(count)개")
            return
        }
        if restoreVM.isWakingDisplays {
            controller.postDisplayEvent(state: "Planning", displayCount: count, message: "디스플레이 깨우는 중")
            return
        }
        switch restoreVM.topologyResult {
        case .some(.exactMatch):
            controller.postDisplayEvent(state: "Success", displayCount: count, message: "디스플레이 준비 완료 · 모니터 \(count)개")
        case .some(.degradedMatch(_, let missing)):
            controller.postDisplayEvent(state: "Warning", displayCount: count, message: "디스플레이 대기 · \(missing.count)개 누락")
        case .some(.abort):
            controller.postDisplayEvent(state: "Error", displayCount: count, message: "디스플레이 토폴로지 불일치")
        case .none:
            break
        }
    }

    private func workspaceName(_ snap: WorkspaceSnapshot) -> String {
        if let title = snap.title, !title.isEmpty { return title }
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm"
        return df.string(from: snap.timestamp)
    }

    private func failedAppNames(_ plan: RestorePlan) -> [String] {
        plan.intents
            .filter { if case .failed = $0.status { return true } else { return false } }
            .map { $0.appName }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear

            ZStack(alignment: .top) {
                panelBackground
                webLayer
                // 접힌 메인 패널은 클릭을 투과하므로 여기에 버튼을 두지 않는다.
                if controller.isExpanded { expandedContent }
            }
            .frame(width: curW, height: curH)
            .clipShape(RoundedRectangle(cornerRadius: curR, style: .continuous))
            // Activity Glow — 셸과 같은 둥근 경로 위에만, 클릭 영역 없음(Build 4)
            .overlay(alignment: .top) {
                NotchActivityGlow(center: controller.activityCenter, width: curW, height: curH, cornerRadius: curR)
            }
            // 기기 연결·해제 섬광 — 작업 Glow 위에 한 번 번쩍이고 사라진다(v0.1.3 B13)
            .overlay(alignment: .top) {
                NotchConnectionFlash(center: controller.activityCenter, width: curW, height: curH, cornerRadius: curR)
            }
            .overlay(alignment: .topLeading) {
                // 펼친 상태: 노치 왼쪽 상단 띠에 진행 상황(작업 상세 포함)
                if controller.isExpanded {
                    NotchActivityCaption(center: controller.activityCenter, compact: false)
                        .frame(maxWidth: (expandW - NotchGeometry.pillWidth) / 2 - 24, alignment: .leading)
                        .frame(height: pillH)
                        .padding(.leading, 20)
                }
            }
            // L1 Dual-layer Shadow — 접촉 + 확산. 창 아래 여백(NotchGeometry.shadowMargin) 안에서 퍼진다
            .glassShadow(controller.isExpanded
                         ? .shellContact(isDark: colorScheme == .dark)
                         : GlassAmbientShadow(color: .clear, radius: 0, y: 0))
            .glassShadow(controller.isExpanded
                         ? .shell(isDark: colorScheme == .dark, texture: glassSettings.texture)
                         : GlassAmbientShadow(color: .clear, radius: 0, y: 0))

            // 접힌 상태: 알약 바로 아래에 실제 진행률(진행률이 있거나 실패일 때만)
            if !controller.isExpanded {
                NotchCollapsedCaption(center: controller.activityCenter)
                    .offset(y: pillH + 4)
            }

            TextCaptureToast(feedback: $textCaptureFeedback)
                .frame(maxWidth: 440)
                .offset(y: pillH + DS.Spacing.xs)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .onChange(of: controller.droppedFileURLs) { urls in
            guard !urls.isEmpty else { return }
            fileTrayStore.addFiles(urls)
            controller.droppedFileURLs = []
        }
        .onChange(of: restorePhaseToken) { _ in
            emitWorkspaceEvent()
            emitDisplayEvent()
        }
        .onChange(of: displayToken) { _ in
            emitDisplayEvent()
        }
        .onAppear {
            screenCapture.debugOverlayEnabled = screenshotDebugOverlay
            // 수신 파일 재스캔·수신함 동기화·송수신 이력은 탭과 무관하게 항상 동작한다.
            controller.smartArchive.attach(tray: fileTrayStore, bridge: controller.notchBridge)
            setupHotkeys()
            Task { await screenCapture.checkPermissionSilently() }
        }
        .onChange(of: screenshotDebugOverlay) { enabled in
            screenCapture.debugOverlayEnabled = enabled
        }
    }

    // MARK: - 배경 레이어 — 단일 GlassSurface로 통합, 상태별 애니메이션

    @ViewBuilder
    private var panelBackground: some View {
        let texture = glassSettings.texture
        let opacity = glassSettings.opacity
        let reduceTransparency = glassSettings.reduceTransparency

        // 단일 GlassSurface — 크기/모서리만 애니메이션, 재질은 동일
        RoundedRectangle(cornerRadius: curR, style: .continuous)
            .fill(Color.clear)
            .modifier(GlassSurface(
                texture: texture,
                opacity: opacity,
                tintColor: nil,
                cornerRadius: curR,
                isInteractive: false,
                reduceTransparency: reduceTransparency
            ))
            .animation(DS.Animation.micro, value: controller.isExpanded)
            .animation(DS.Animation.micro, value: controller.isHovering)
            // hover 시 미세 확대 (접힌 상태만)
            .scaleEffect(controller.isHovering && !controller.isExpanded ? 1.015 : 1.0)
            .animation(DS.Animation.micro, value: controller.isHovering)
    }

    // MARK: - WebBoard 퍼시스턴트 레이어

    private var webLayer: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: pillH + navBlockHeight)
            WebBoardView(controller: controller)
        }
        .frame(width: expandW, height: expandH)
        .opacity(controller.isExpanded && isWebTab ? 1 : 0)
        .allowsHitTesting(controller.isExpanded && isWebTab)
    }

    // MARK: - 펼친 상태 콘텐츠

    private var expandedContent: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: pillH)

            tabBar
            tabContent
                .id(controller.selectedTab)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(x: tabSlideOffset, y: 0)),
                    removal:   .opacity.combined(with: .offset(x: -tabSlideOffset / 2, y: 0))
                ))
        }
        .transition(.asymmetric(
            insertion: .opacity.animation(DS.Animation.micro.delay(0.15)),
            removal:   .opacity.animation(.easeIn(duration: 0.08))
        ))
        .onChange(of: controller.selectedTab) { newTab in
            previousTab = lastObservedTab
            lastObservedTab = newTab
        }
    }

    // 탭 전환 방향: 인덱스 기반으로 좌/우 슬라이드
    private var tabSlideOffset: CGFloat {
        guard let prev = visibleTabs.firstIndex(of: previousTab),
              let curr = visibleTabs.firstIndex(of: controller.selectedTab)
        else { return 0 }
        return curr > prev ? 20 : -20
    }

    // MARK: - 가시 탭 목록

    private var visibleTabs: [NotchTab] {
        NotchTab.allCases.filter { $0 == .settings || tabVisibility.isVisible($0) }
    }

    // MARK: - 탭 바 — Proximity-Reactive Floating Navigation

    /// Floating Navigation — Shell 위에 떠 있는 캡슐. 모든 탭이 한 번에 보이도록 비선택 탭은 아이콘만,
    /// 선택 탭은 아이콘+이름을 보인다. 커서가 다가오면 가까운 메뉴의 이름이 유리 캡슐 안에 드러난다(클릭 전 선택 불변).
    /// 포인터 상태는 `FloatingNavigationBar` 안에만 있다 — 여기(@State)에 두면 커서 이동마다 탭 콘텐츠가 다시 그려진다.
    private var tabBar: some View {
        FloatingNavigationBar(
            tabs: visibleTabs,
            selectedTab: controller.selectedTab,
            maxWidth: expandW - Self.navSideInset * 2,
            barHeight: Self.navHeight,
            topInset: Self.navTopInset,
            bottomInset: Self.navBottomInset,
            topReach: pillH
        ) { tab in
            withAnimation(DS.Animation.contentFade) {
                previousTab = controller.selectedTab
                controller.selectUserTab(tab)
            }
            if tab == .web { controller.focusWebPanel() }
        }
    }

    // MARK: - 탭 콘텐츠

    @ViewBuilder
    private var tabContent: some View {
        switch controller.selectedTab {
        case .screenshot:
            ScreenshotBoardView(store: screenshotStore, controller: controller)
        case .textMemory:
            TextMemoryView(store: textMemoryStore, hotkeyManager: hotkeyManager)
        case .web:
            Color.clear
        case .mirror:
            MirrorView(cameraManager: cameraManager)
        case .tools:
            ToolsView(store: userTabStore, pins: controller.menuBarPinStore)
        case .systemInfo:
            SystemInfoView(
                controller: controller,
                hotkeyManager: hotkeyManager,
                mem: memoryMonitor
            )
        case .timer:
            TimerView(store: timerStore)
        case .fileTray:
            FileTrayView(store: fileTrayStore, bridge: controller.notchBridge, archive: controller.smartArchive)
        case .assistant:
            AssistantDashboardView(store: controller.assistantStateStore)
        case .workspaceRestore:
            WorkspaceRestoreView(vm: restoreVM)
        case .settings:
            SettingsView(
                controller:      controller,
                screenshotStore: screenshotStore,
                cameraManager:   cameraManager,
                hotkeyManager:   hotkeyManager,
                screenCapture:   screenCapture,
                tabVisibility:   tabVisibility
            )
        }
    }

    // MARK: - 단축키 핸들러 등록

    private func setupHotkeys() {
        hotkeyManager.setHandler(for: .openScreenshot) { controller.openTab(.screenshot) }
        hotkeyManager.setHandler(for: .openTextMemory) { controller.openTab(.textMemory) }
        hotkeyManager.setHandler(for: .openWeb)        { controller.openTab(.web) }
        hotkeyManager.setHandler(for: .openMirror)     { controller.openTab(.mirror) }
        hotkeyManager.setHandler(for: .openTools)      { controller.openTab(.tools) }
        hotkeyManager.setHandler(for: .openTimer)      { controller.openTab(.timer) }
        hotkeyManager.setHandler(for: .openFileTray)   { controller.openTab(.fileTray) }
        hotkeyManager.setHandler(for: .captureScreenshot) {
            Task { @MainActor in
                await runSelectionScreenshotCapture(trigger: "shortcut")
            }
        }
        hotkeyManager.setHandler(for: .captureActiveWindowScreenshot) {
            Task { @MainActor in
                let scope = WindowCaptureScope.stored(windowCaptureScopeRaw)
                if let image = await screenCapture.captureActiveWindow(scope: scope) {
                    processCapturedImage(image)
                }
            }
        }
        hotkeyManager.setHandler(for: .clearScreenshots) {
            screenshotStore.deleteAll()
            controller.openTab(.screenshot)
        }
        hotkeyManager.setHandler(for: .captureSelectedTextMemory) {
            Task { @MainActor in
                await captureSelectedTextForMemory(action: .captureSelectedTextMemory)
            }
        }
        hotkeyManager.setHandler(for: .pasteLatestScrapedTextMemory) {
            Task { @MainActor in
                await pasteLatestScrapedText(action: .pasteLatestScrapedTextMemory)
            }
        }
        for slot in 1...AppAction.favoriteTextMemorySlotActions.count {
            guard let action = AppAction.favoriteTextMemorySlotAction(slot) else { continue }
            hotkeyManager.setHandler(for: action) {
                Task { @MainActor in await pasteFavoriteText(slot: slot, action: action) }
            }
        }
        hotkeyManager.setHandler(for: .openWorkspace) { controller.openTab(.workspaceRestore) }
        hotkeyManager.setHandler(for: .saveWorkspace) { restoreVM.saveCurrentWorkspace() }
        hotkeyManager.setHandler(for: .restoreLatestWorkspace) {
            controller.openTab(.workspaceRestore)
            restoreVM.restoreLatestWorkspace()
        }
        hotkeyManager.setHandler(for: .toggleCamera) {
            cameraManager.toggleSession()
            controller.openTab(.mirror)
        }
        hotkeyManager.setHandler(for: .restartDust) {
            controller.restartDustAvatar()
        }
        hotkeyManager.setHandler(for: .quitDust) {
            controller.stopDustAvatar()
        }
        hotkeyManager.setHandler(for: .restartApp) {
            AppRelauncher.relaunch()
        }
        hotkeyManager.setHandler(for: .quitApp) {
            NSApplication.shared.terminate(nil)
        }
        hotkeyManager.setHandler(for: .killAllApps) {
            SystemControlManager.shared.killAllApps()
        }
        hotkeyManager.setHandler(for: .killAllAndShutdown) {
            SystemControlManager.shared.killAllAndShutdown { msg in
                let a = NSAlert()
                a.messageText = "시스템 종료 실패"
                a.informativeText = msg
                a.runModal()
            }
        }
        hotkeyManager.registerAll()

        // 메뉴바 빠른 실행은 위 핸들러를 그대로 실행한다 (단축키와 동일한 경로).
        controller.bindAppActions(
            perform: { hotkeyManager.perform($0) },
            isAvailable: { action in
                switch action {
                // 저장은 대기 상태에서만 동작한다 — 불가능할 때 메뉴 항목을 비활성화해 조용한 무시를 드러낸다.
                case .saveWorkspace:          return restoreVM.canSave
                case .restoreLatestWorkspace: return restoreVM.canRestoreLatest
                default:                      return true
                }
            }
        )
    }

    private func runSelectionScreenshotCapture(trigger: String) async {
        NSLog("[Capture] %@ invoked", trigger)
        let mode = ScreenshotCaptureMode.stored(screenshotCaptureModeRaw)
        NSLog("[Capture] mode read %@", mode.rawValue)
        await prepareForScreenshotCapture(mode: mode)
        defer {
            controller.endDustScreenshotCapture(mode: mode)
            NSLog("[Capture] capture finished/cancelled")
        }

        NSLog("[Capture] selection overlay starting")
        if let image = await screenCapture.captureWithSelection(mode: mode) {
            processCapturedImage(image)
        }
    }

    private func processCapturedImage(_ image: NSImage) {
        screenshotWorkflow.process(
            image: image,
            store: screenshotStore,
            mode: ScreenshotWorkflowMode.stored(screenshotWorkflowModeRaw)
        )
    }

    private func prepareForScreenshotCapture(mode: ScreenshotCaptureMode) async {
        controller.beginDustScreenshotCapture(mode: mode)
        NSLog("[Capture] beginScreenshotCapture sent")
        guard mode == .includeDust else { return }
        try? await Task.sleep(nanoseconds: 180_000_000)
    }

    private func captureSelectedTextForMemory(action: AppAction? = nil) async {
        guard !isTextCaptureInFlight else {
            NSLog("[TextCapture] ignored reason=alreadyRunning")
            return
        }
        isTextCaptureInFlight = true
        defer { isTextCaptureInFlight = false }

        do {
            let keyCode = action.flatMap { hotkeyManager.bindings[$0.id]?.keyCode }.map { CGKeyCode($0) }
            let captured = try await textCaptureService.captureSelectedText(triggerKeyCode: keyCode)
            textMemoryStore.needsAccessibilityPermission = false
            let saved = textMemoryStore.addText(
                captured.text,
                source: .scraped,
                sourceApp: captured.sourceApp,
                sourceBundleID: captured.sourceBundleID,
                captureMethod: captured.method,
                capturedAt: captured.capturedAt
            )
            if saved != nil {
                textMemoryStore.statusMessage = "스크랩에 저장했습니다 · \(captured.sourceApp)"
                textCaptureFeedback = TextCaptureFeedback(
                    message: "스크랩 저장 · \(captured.sourceApp)",
                    isError: false
                )
            } else {
                showTextCaptureError(textMemoryStore.lastError ?? "텍스트를 저장하지 못했습니다.")
            }
        } catch TextSelectionCaptureError.accessibilityPermissionRequired {
            textMemoryStore.needsAccessibilityPermission = true
            controller.openTab(.textMemory)
        } catch {
            showTextCaptureError(error.localizedDescription)
        }
    }

    private func pasteLatestScrapedText(action: AppAction? = nil) async {
        let keyCode = action.flatMap { hotkeyManager.bindings[$0.id]?.keyCode }.map { CGKeyCode($0) }
        do {
            guard try await textPasteService.pasteLatestScraped(from: textMemoryStore, triggerKeyCode: keyCode) else {
                textMemoryStore.lastError = "붙여넣을 스크랩이 없습니다."
                controller.openTab(.textMemory)
                return
            }
            textMemoryStore.needsAccessibilityPermission = false
            textCaptureFeedback = TextCaptureFeedback(message: "최근 스크랩 붙여넣기", isError: false)
            NSLog("[TextPaste] success source=latestScraped")
        } catch TextMemoryPasteError.accessibilityPermissionRequired {
            textMemoryStore.needsAccessibilityPermission = true
            controller.openTab(.textMemory)
        } catch {
            showTextCaptureError(error.localizedDescription)
        }
    }

    private func pasteFavoriteText(slot: Int, action: AppAction? = nil) async {
        let keyCode = action.flatMap { hotkeyManager.bindings[$0.id]?.keyCode }.map { CGKeyCode($0) }
        do {
            guard try await textPasteService.pasteFavorite(slot: slot, from: textMemoryStore, triggerKeyCode: keyCode) else {
                textMemoryStore.lastError = "붙여넣을 즐겨찾기(\(slot)번)가 없습니다."
                controller.openTab(.textMemory)
                return
            }
            textMemoryStore.needsAccessibilityPermission = false
            textCaptureFeedback = TextCaptureFeedback(message: "즐겨찾기 \(slot) 붙여넣기", isError: false)
            NSLog("[TextPaste] success source=favorite slot=%d", slot)
        } catch TextMemoryPasteError.accessibilityPermissionRequired {
            textMemoryStore.needsAccessibilityPermission = true
            controller.openTab(.textMemory)
        } catch {
            showTextCaptureError(error.localizedDescription)
        }
    }

    private func showTextCaptureError(_ message: String) {
        NSLog("[TextCapture] failed reason=%@", message)
        textCaptureFeedback = TextCaptureFeedback(message: message, isError: true)
    }
}
