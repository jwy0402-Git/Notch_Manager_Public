import SwiftUI
import AppKit
import ServiceManagement

// MARK: - SettingsView

struct SettingsView: View {

    @ObservedObject var controller     : NotchWindowController
    @ObservedObject var screenshotStore: ScreenshotStore
    @ObservedObject var cameraManager  : CameraManager
    @ObservedObject var hotkeyManager  : HotkeyManager
    @ObservedObject var screenCapture  : ScreenCaptureManager
    @ObservedObject var tabVisibility  : TabVisibilityStore

    // Glass Appearance Settings
    @StateObject private var glassSettings = GlassAppearanceSettings.shared

    @AppStorage("collapseDelay")          private var storedDelay:      Double = 1.2
    @AppStorage("displayAutomationLevel") private var automationLevel: String = AutomationLevel.publicSafe.rawValue
    @AppStorage("sidecarShortcutName")    private var sidecarShortcutName: String = ""
    @AppStorage("screenshotCaptureMode")  private var screenshotCaptureModeRaw: String = ScreenshotCaptureMode.clean.rawValue
    @AppStorage("windowCaptureScope") private var windowCaptureScopeRaw: String = WindowCaptureScope.activeWindow.rawValue
    @AppStorage("screenshotWorkflowMode") private var screenshotWorkflowModeRaw: String = ScreenshotWorkflowMode.saveClipboardDrag.rawValue
    @AppStorage("screenshotDebugOverlay") private var screenshotDebugOverlay = false
    @AppStorage(CodingQuotaPopoverPreferences.autoCloseDelayKey)
    private var quotaAutoCloseDelay: Double = CodingQuotaPopoverPreferences.defaultDelay
    @AppStorage(CodingQuotaRefreshSettings.Keys.autoUpdateEnabled)
    private var quotaAutoUpdateEnabled: Bool = true
    @AppStorage(CodingQuotaRefreshSettings.Keys.intervalMinutes)
    private var quotaUpdateIntervalMinutes: Int = CodingQuotaRefreshSettings.Interval.fiveMinutes.rawValue
    @AppStorage(CodingQuotaRefreshSettings.Keys.refreshOnLaunch)
    private var quotaRefreshOnLaunch: Bool = true
    @AppStorage(CodingQuotaRefreshSettings.Keys.refreshOnMenuOpen)
    private var quotaRefreshOnMenuOpen: Bool = true
    @AppStorage(HotkeyManager.conflictPolicyDefaultsKey) private var hotkeyConflictPolicyRaw: String = HotkeyConflictPolicy.ask.rawValue

    private var hotkey: HotkeyManager { hotkeyManager }

    // GlassForeground for proper contrast on glass surfaces
    @State private var showReleaseNotes = false
    @Environment(\.colorScheme) private var colorScheme
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    // 설정 탭 자신은 제외한 나머지 탭들
    private let toggleableTabs: [NotchTab] = NotchTab.allCases.filter { $0 != .settings }

    private let tabActions        : [AppAction] = [.openScreenshot, .openWeb, .openMirror,
                                                    .openTextMemory, .openTools, .openTimer, .openFileTray]
    private let workspaceActions  : [AppAction] = [.openWorkspace, .saveWorkspace, .restoreLatestWorkspace]
    private let screenshotActions : [AppAction] = [.captureScreenshot, .captureActiveWindowScreenshot, .clearScreenshots]
    private let textMemoryActions : [AppAction] = [.captureSelectedTextMemory, .pasteLatestScrapedTextMemory]
        + AppAction.favoriteTextMemorySlotActions
    private let mirrorActions     : [AppAction] = [.toggleCamera]
    private let dustActions       : [AppAction] = [.restartDust, .quitDust]
    private let systemActions     : [AppAction] = [.restartApp, .quitApp, .killAllApps, .killAllAndShutdown]

    // SMAppService는 macOS 13.0+ 전용 — 배포 타깃 12.3에서는 로그인 항목 토글을 비활성화한다.
    private var supportsLaunchAtLoginToggle: Bool {
        if #available(macOS 13.0, *) { return true } else { return false }
    }
    @State private var launchAtLogin: Bool = {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }()

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // v0.1.2_B3: 누르면 이 빌드의 릴리스 노트(번들의 RELEASES.md).
                Button { showReleaseNotes = true } label: {
                    HStack(spacing: 4) {
                        Text("Version \(ReleaseNotesSource.bundleVersion) · Build \(ReleaseNotesSource.bundleBuild)")
                        Image(systemName: "info.circle")
                    }
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("릴리스 노트 보기")
                .accessibilityLabel("Version \(ReleaseNotesSource.bundleVersion) Build \(ReleaseNotesSource.bundleBuild), 릴리스 노트 보기")
                .padding(.bottom, 16)
                .sheet(isPresented: $showReleaseNotes) { ReleaseNotesView() }

                // ── Glass Appearance ──────────────────────────────────────
                sectionHeader("Glass Appearance", icon: "circle.lefthalf.filled")
                    .padding(.bottom, 8)

                glassAppearanceSection
                    .padding(.bottom, 24)

                // ── 작업 상태 Glow (Build 4) ─────────────────────────────
                sectionHeader("작업 상태 Glow", icon: "light.max")
                    .padding(.bottom, 8)

                NotchGlowSettingsView(center: controller.activityCenter, fg: fg)
                    .padding(.bottom, 24)

                // ── 탭 표시 설정 ─────────────────────────────────────────
                sectionHeader("탭 표시", icon: "square.grid.2x2")
                    .padding(.bottom, 8)

                tabVisibilityGrid
                    .padding(.bottom, 24)

                // ── 패널 유지 시간 ────────────────────────────────────────
                sectionHeader("패널 유지 시간", icon: "timer")
                    .padding(.bottom, 8)

                delayRow
                    .padding(.bottom, 24)

                sectionHeader("Coding Quota", icon: "chart.bar.xaxis")
                    .padding(.bottom, 8)

                quotaRefreshPolicyRow
                    .padding(.bottom, 8)

                quotaAutoCloseRow
                    .padding(.bottom, 24)

                // ── 메뉴바 빠른 실행 ─────────────────────────────────────
                sectionHeader("메뉴바 빠른 실행", icon: "menubar.rectangle")
                    .padding(.bottom, 8)

                QuickLaunchSettingsView(pins: controller.menuBarPinStore)
                    .padding(.bottom, 24)

                // ── 단축키 충돌 정책 ───────────────────────────────────
                sectionHeader("단축키 정책", icon: "keyboard")
                    .padding(.bottom, 8)

                hotkeyConflictPolicySection
                    .padding(.bottom, 24)

                // ── 탭 전환 단축키 ───────────────────────────────────────
                sectionHeader("탭 열기", icon: "rectangle.3.group")
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(tabActions) { action in
                        shortcutRow(action: action) {
                            controller.openTab(tabForAction(action))
                        }
                    }
                }
                .padding(.bottom, 24)

                // ── 스크린샷 단축키 ──────────────────────────────────────
                sectionHeader("스크린샷", icon: "photo.on.rectangle")
                    .padding(.bottom, 8)

                screenshotCaptureModeCard
                    .padding(.bottom, 8)

                screenshotWindowScopeCard
                    .padding(.bottom, 8)

                screenshotWorkflowCard
                    .padding(.bottom, 8)

                screenshotDiagnosticsCard
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(screenshotActions) { action in
                        shortcutRow(action: action) {
                            screenshotStore.deleteAll()
                            controller.openTab(.screenshot)
                        }
                    }
                }
                .padding(.bottom, 24)

                // ── 텍스트 메모리 단축키 ────────────────────────────────
                sectionHeader("텍스트 메모리", icon: "text.quote")
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(textMemoryActions) { action in
                        shortcutRow(action: action) {}
                    }
                }
                .padding(.bottom, 24)

                // ── 워크스페이스 단축키 ─────────────────────────────────
                sectionHeader("워크스페이스", icon: "clock.arrow.circlepath")
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(workspaceActions) { action in
                        shortcutRow(action: action) {}
                    }
                }
                .padding(.bottom, 24)

                // ── 미러 단축키 ──────────────────────────────────────────
                sectionHeader("미러", icon: "camera.fill")
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(mirrorActions) { action in
                        shortcutRow(action: action) {
                            cameraManager.toggleSession()
                            controller.openTab(.mirror)
                        }
                    }
                }
                .padding(.bottom, 24)

                // ── 디스플레이 준비 자동화 ────────────────────────────────
                sectionHeader("디스플레이 자동화", icon: "display.2")
                    .padding(.bottom, 8)

                automationLevelSection
                    .padding(.bottom, 24)

                // ── 시동 ────────────────────────────────────────────────
                sectionHeader("시동", icon: "sunrise.fill")
                    .padding(.bottom, 8)

                launchAtLoginRow
                    .padding(.bottom, 24)

                // ── 아바타 단축키 ───────────────────────────────────────
                sectionHeader("아바타 단축키", icon: "sparkles")
                    .padding(.bottom, 8)

                Toggle("Dust 아바타 사용", isOn: Binding(
                    get: { controller.dustCompanionStatus.isEnabled },
                    set: { controller.setDustAvatarEnabled($0) }
                ))
                .toggleStyle(.switch)
                .padding(12)
                .glassSurface()
                .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(dustActions) { action in
                        shortcutRow(action: action) {
                            switch action {
                            case .restartDust: controller.restartDustAvatar()
                            case .quitDust:    controller.stopDustAvatar()
                            default: break
                            }
                        }
                    }
                }
                .padding(.bottom, 24)

                // ── 종료 ────────────────────────────────────────────────
                sectionHeader("종료", icon: "power")
                    .padding(.bottom, 8)

                VStack(spacing: 0) {
                    ForEach(systemActions) { action in
                        shortcutRow(action: action) {
                            switch action {
                            case .restartApp:         AppRelauncher.relaunch()
                            case .quitApp:            NSApplication.shared.terminate(nil)
                            case .killAllApps:        SystemControlManager.shared.killAllApps()
                            case .killAllAndShutdown: SystemControlManager.shared.killAllAndShutdown { msg in
                                let a = NSAlert()
                                a.messageText = "시스템 종료 실패"
                                a.informativeText = msg
                                a.runModal()
                            }
                            default: break
                            }
                        }
                    }
                }

                Spacer(minLength: 20)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .onAppear { controller.setCollapseDelay(storedDelay) }
        .onAppear { controller.refreshDustStatus() }
        .onAppear {
            quotaAutoCloseDelay = CodingQuotaPopoverPreferences.normalizedDelay(quotaAutoCloseDelay)
        }
    }

    // MARK: - Hotkey policy

    private var hotkeyConflictPolicySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("mac os 단축키 중복", selection: $hotkeyConflictPolicyRaw) {
                ForEach(HotkeyConflictPolicy.allCases) { policy in
                    Text(policy.title).tag(policy.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(currentHotkeyConflictPolicy.description)
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .glassSurface()
    }

    private var currentHotkeyConflictPolicy: HotkeyConflictPolicy {
        HotkeyConflictPolicy(rawValue: hotkeyConflictPolicyRaw) ?? .ask
    }

    private var screenshotCaptureModeCard: some View {
        let mode = ScreenshotCaptureMode.stored(screenshotCaptureModeRaw)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("캡처 모드")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.primary)
                    Text(mode.description)
                        .font(DS.Typography.caption)
                        .foregroundStyle(fg.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
            }
            Picker("캡처 모드", selection: $screenshotCaptureModeRaw) {
                ForEach(ScreenshotCaptureMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(12)
        .glassSurface()
    }

    private var screenshotWindowScopeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("활성 창 단축키 범위")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.primary)
            Picker("활성 창 캡처 범위", selection: $windowCaptureScopeRaw) {
                ForEach(WindowCaptureScope.allCases) { scope in
                    Text(scope.title).tag(scope.rawValue)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            Text("Focused Dialog는 대화상자만, Active Window는 대화상자와 연결된 메인 창을 함께 캡처합니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .glassSurface()
    }

    private var screenshotWorkflowCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("캡처 이후 동작")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.primary)
            Picker("캡처 이후 동작", selection: $screenshotWorkflowModeRaw) {
                ForEach(ScreenshotWorkflowMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            Text("Drag 옵션은 캡처 직후 우측 하단 thumbnail에서 바로 끌어 놓을 수 있습니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
        }
        .padding(12)
        .glassSurface()
    }

    private var screenshotDiagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("캡처 대상 Debug Overlay", isOn: $screenshotDebugOverlay)
                .font(DS.Typography.labelMicro)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .onChange(of: screenshotDebugOverlay) { enabled in
                    screenCapture.debugOverlayEnabled = enabled
                }
            Text(screenCapture.lastDiagnostics?.summary ?? "아직 활성 창 캡처 기록이 없습니다.")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(fg.tertiary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .glassSurface()
        .onAppear { screenCapture.debugOverlayEnabled = screenshotDebugOverlay }
    }

    // MARK: - Launch at Login row

    private var launchAtLoginRow: some View {
        HStack {
            Text("Mac 시작 시 자동 실행")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.primary)
            Spacer()
            Toggle("", isOn: $launchAtLogin)
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!supportsLaunchAtLoginToggle)
                .onChange(of: launchAtLogin) { enabled in
                    guard #available(macOS 13.0, *) else { return }
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else       { try SMAppService.mainApp.unregister() }
                    } catch {
                        NSLog("[Notch] LaunchAtLogin error: \(error)")
                        launchAtLogin = !enabled
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassSurface()
        .padding(.bottom, 6)
    }

    // MARK: - 디스플레이 자동화 수준 섹션

    private var automationLevelSection: some View {
        let current = AutomationLevel(rawValue: automationLevel) ?? .publicSafe
        return VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text("복원 시작 전 디스플레이 준비 자동화 수준을 선택합니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)

            ForEach(AutomationLevel.allCases, id: \.rawValue) { level in
                HStack(spacing: DS.Spacing.m) {
                    Circle()
                        .strokeBorder(current == level ? DS.Color.accent : fg.tertiary, lineWidth: 1.5)
                        .background(Circle().fill(current == level ? DS.Color.accent : .clear))
                        .frame(width: 14, height: 14)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(level.displayName)
                            .font(.system(size: 12, weight: current == level ? .medium : .regular))
                            .foregroundStyle(fg.primary)
                        Text(level.displayDescription)
                            .font(DS.Typography.caption)
                            .foregroundStyle(fg.tertiary)
                    }

                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture { automationLevel = level.rawValue }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassSurface()
            }

            if current == .personalBestEffort {
                sidecarShortcutField
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(DS.Animation.micro, value: current == .personalBestEffort)
    }

    private var sidecarShortcutField: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text("Sidecar 활성화 Shortcut 이름")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
                TextField("예: Activate Sidecar", text: $sidecarShortcutName)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .glassSurface()
            Text("단축어 앱에서 미리 Shortcut을 만들어 두세요. 'shortcuts run <이름>'으로 실행됩니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 탭 가시성 그리드

    private var tabVisibilityGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
            spacing: 6
        ) {
            ForEach(toggleableTabs, id: \.rawValue) { tab in
                HStack(spacing: 8) {
                    Image(systemName: tab.rawValue)
                        .font(DS.Typography.caption)
                        .frame(width: 16, alignment: .center)
                        .foregroundStyle(fg.secondary)
                    Text(tab.label)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.primary)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { tabVisibility.isVisible(tab) },
                        set: { visible in
                            tabVisibility.setVisible(tab, visible: visible)
                            if !visible && controller.selectedTab == tab {
                                controller.selectUserTab(.settings)
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface()
            }
        }
    }

    // MARK: - 패널 유지 시간 row

    private var delayRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("커서가 패널 밖으로 나간 후 닫히기까지 대기 시간")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)

            HStack(spacing: 10) {
                Slider(value: $storedDelay, in: 0.3...5.0, step: 0.1)
                    .tint(Color.accentColor)
                    .onChange(of: storedDelay) { v in controller.setCollapseDelay(v) }

                Text(String(format: "%.1f 초", storedDelay))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(fg.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        }
        .padding(12)
        .glassSurface()
    }

    // MARK: - Coding Quota 자동 업데이트 정책

    private var quotaRefreshPolicyRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("사용량 자동 업데이트", isOn: $quotaAutoUpdateEnabled)
                .font(DS.Typography.labelMicro)
                .toggleStyle(.switch)
                .controlSize(.mini)

            HStack(spacing: 10) {
                Text("갱신 주기")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
                Picker("", selection: $quotaUpdateIntervalMinutes) {
                    ForEach(CodingQuotaRefreshSettings.Interval.allCases) { interval in
                        Text(interval.displayName).tag(interval.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .labelsHidden()
                .disabled(!quotaAutoUpdateEnabled)
            }

            Toggle("앱 실행 시 갱신", isOn: $quotaRefreshOnLaunch)
                .font(DS.Typography.caption)
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Coding Quota 창 열 때 갱신", isOn: $quotaRefreshOnMenuOpen)
                .font(DS.Typography.caption)
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(12)
        .glassSurface()
    }

    private var quotaAutoCloseRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("메뉴 막대의 Coding Quota 창을 자동으로 닫는 시간")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)

            HStack(spacing: 10) {
                Slider(value: $quotaAutoCloseDelay,
                       in: CodingQuotaPopoverPreferences.allowedDelay,
                       step: 1)
                    .tint(Color.accentColor)

                Text("\(Int(quotaAutoCloseDelay.rounded())) 초")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(fg.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        }
        .padding(12)
        .glassSurface()
    }

    // MARK: - 단축키 row

    private func shortcutRow(action: AppAction, onFire: @escaping () -> Void) -> some View {
        let isRecording = hotkey.recordingAction == action
        let binding     = hotkey.bindings[action.id]

        return HStack(spacing: 10) {
            Text(action.label)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                if isRecording { hotkey.cancelRecording() }
                else           { hotkey.startRecording(action: action) }
            } label: {
                Group {
                    if isRecording {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini).tint(fg.primary)
                            Text("입력 대기…")
                                .font(DS.Typography.caption)
                                .foregroundStyle(fg.secondary)
                        }
                    } else if let b = binding {
                        Text(b.displayText)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(fg.primary)
                    } else {
                        Text("없음")
                            .font(DS.Typography.caption)
                            .foregroundStyle(fg.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isRecording
                              ? Color.accentColor.opacity(0.25)
                              : DS.Color.surfacePrimary)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isRecording
                                        ? Color.accentColor.opacity(0.7)
                                        : DS.Color.divider,
                                        lineWidth: isRecording ? 1.5 : 0.5)
                        )
                )
            }
            .buttonStyle(.plain)
            .frame(minWidth: 80)

            if binding != nil && !isRecording {
                Button {
                    hotkey.clearBinding(for: action)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Typography.tabIcon)
                        .foregroundStyle(fg.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .glassSurface()
        .padding(.bottom, 6)
        .animation(DS.Animation.micro, value: isRecording)
    }

    // MARK: - 헬퍼

    private func tabForAction(_ action: AppAction) -> NotchTab {
        switch action {
        case .openScreenshot, .captureScreenshot, .captureActiveWindowScreenshot, .clearScreenshots: return .screenshot
        case .openTextMemory, .captureSelectedTextMemory, .pasteLatestScrapedTextMemory,
             .pasteFavoriteTextMemory1, .pasteFavoriteTextMemory2, .pasteFavoriteTextMemory3,
             .pasteFavoriteTextMemory4, .pasteFavoriteTextMemory5, .pasteFavoriteTextMemory6,
             .pasteFavoriteTextMemory7, .pasteFavoriteTextMemory8, .pasteFavoriteTextMemory9,
             .pasteFavoriteTextMemory10: return .textMemory
        case .openWeb:                                               return .web
        case .openMirror, .toggleCamera:                             return .mirror
        case .restartDust, .quitDust:                                return .systemInfo
        case .openTools:                                             return .tools
        case .openTimer:                                             return .timer
        case .openFileTray:                                          return .fileTray
        case .openWorkspace, .saveWorkspace, .restoreLatestWorkspace: return .workspaceRestore
        case .restartApp, .quitApp, .killAllApps, .killAllAndShutdown: return .systemInfo
        }
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        NotchSectionHeader(title: title, icon: icon)
    }

    // MARK: - Glass Appearance Section

    private var glassAppearanceSection: some View {
        VStack(spacing: DS.Spacing.l) {
            // Texture Picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Glass Texture")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)

                Picker("Glass Texture", selection: $glassSettings.texture) {
                    ForEach(GlassTexture.allCases) { texture in
                        Text(texture.displayName).tag(texture)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .frame(maxWidth: .infinity, alignment: .leading)   // 다른 설정 상자와 같은 전체 폭
            .padding(12)
            .glassSurface()

            // Opacity Slider
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Glass Opacity")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.primary)
                    Spacer()
                    Text("\(Int(glassSettings.opacity * 100))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(fg.secondary)
                }

                Slider(value: $glassSettings.opacity, in: 0.30...0.95, step: 0.01)
                    .tint(Color.accentColor)
            }
            .padding(12)
            .glassSurface()

            // Tint Picker
            VStack(alignment: .leading, spacing: 8) {
                Text("Glass Tint")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)

                Picker("Glass Tint", selection: $glassSettings.tint) {
                    ForEach(GlassTint.allCases) { tint in
                        Text(tint.displayName).tag(tint)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)

                // Custom Color Picker
                if glassSettings.tint == .custom {
                    HStack(spacing: 8) {
                        Text("Custom Color")
                            .font(DS.Typography.caption)
                            .foregroundStyle(fg.tertiary)
                        ColorPicker("", selection: $glassSettings.customTintColor, supportsOpacity: false)
                            .labelsHidden()
                            .frame(width: 36, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .padding(.top, 4)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .onDisappear {
                        // ColorPicker가 연 공유 색상 패널은 피커가 사라져도 논리적으로 열린 채 남아,
                        // 앱이 다시 활성화될 때(화면 캡처의 NSApp.activate 등) 엉뚱하게 다시 나타난다.
                        // 피커(설정 탭·펼친 패널·Custom 선택)와 수명을 맞춘다.
                        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.close() }
                    }
                }
            }
            .padding(12)
            .glassSurface()
            .animation(DS.Animation.micro, value: glassSettings.tint)

            // Live Preview
            VStack(alignment: .leading, spacing: 8) {
                Text("Live Preview")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)

                GlassPreview(
                    texture: glassSettings.texture,
                    opacity: glassSettings.opacity,
                    tintColor: glassSettings.effectiveTintColor(for: .dark),
                    reduceTransparency: glassSettings.reduceTransparency,
                    reduceMotion: glassSettings.reduceMotion
                )
            }
            .padding(12)
            .glassSurface()

            // Accessibility Status
            VStack(alignment: .leading, spacing: 6) {
                Text("Accessibility")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)

                HStack(spacing: 16) {
                    Label(
                        glassSettings.reduceTransparency ? "Reduce Transparency: On" : "Reduce Transparency: Off",
                        systemImage: glassSettings.reduceTransparency ? "checkmark.circle.fill" : "circle"
                    )
                    .font(DS.Typography.caption)
                    .foregroundStyle(glassSettings.reduceTransparency ? Color.green : fg.tertiary)

                    Label(
                        glassSettings.reduceMotion ? "Reduce Motion: On" : "Reduce Motion: Off",
                        systemImage: glassSettings.reduceMotion ? "checkmark.circle.fill" : "circle"
                    )
                    .font(DS.Typography.caption)
                    .foregroundStyle(glassSettings.reduceMotion ? Color.green : fg.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)   // 다른 설정 상자와 같은 전체 폭
            .padding(12)
            .glassSurface()

            // Reset Button
            Button("Restore Default Glass Appearance") {
                glassSettings.resetToDefaults()
            }
            .font(DS.Typography.labelMicro)
            .foregroundStyle(fg.secondary)
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }
}
