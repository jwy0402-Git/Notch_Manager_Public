import SwiftUI
import Combine

// MARK: - SystemInfoView

struct SystemInfoView: View {

    @ObservedObject var controller: NotchWindowController
    @ObservedObject var hotkeyManager: HotkeyManager

    /// 컨트롤러가 소유한 단일 모니터를 공유받는다.
    @ObservedObject var mem: MemoryMonitor

    @StateObject private var glassSettings = GlassAppearanceSettings.shared

    @Environment(\.colorScheme) private var colorScheme
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    @State private var automationGranted: Bool? = nil

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                memoryRingSection
                topProcessesSection
                memoryHistorySection
                weatherSection
                avatarControlSection
                systemControlSection
            }
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, DS.Spacing.m)
        }
        .onAppear    { mem.addDemand(.systemInfoTab, interval: 2.0) }
        .onDisappear { mem.removeDemand(.systemInfoTab) }
    }

    // MARK: - 메모리 도넛 링

    private var memoryRingSection: some View {
        VStack(spacing: DS.Spacing.m) {
            NotchSectionHeader(title: "메모리", icon: "memorychip")
            HStack(spacing: DS.Spacing.l) {
                MemoryDonutView(mem: mem).frame(width: 82, height: 82)
                memoryLegend
            }
        }
        .padding(DS.Spacing.m)
        .glassSurface()
    }

    private var memoryLegend: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            legendRow("사용",  color: pressureColor(mem.usedFrac), gb: mem.usedGB)
            legendRow("Wired", color: .orange,                     gb: mem.wiredGB)
            legendRow("압축",  color: .purple,                     gb: mem.compressedGB)
            legendRow("여유",  color: .gray,                       gb: mem.freeGB)
        }
    }

    private func legendRow(_ label: String, color: Color, gb: Double) -> some View {
        HStack(spacing: DS.Spacing.xs) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(DS.Typography.labelMicro).foregroundStyle(fg.secondary)
            Spacer()
            Text(String(format: "%.1fG", gb))
                .font(DS.Typography.monoSmall).foregroundStyle(fg.tertiary)
        }
    }

    // MARK: - 메모리 점유 앱 Top 5

    private var topProcessesSection: some View {
        VStack(spacing: DS.Spacing.m) {
            NotchSectionHeader(title: "메모리 점유 앱 Top 5", icon: "chart.bar.fill")
            VStack(spacing: DS.Spacing.xs) {
                if mem.topProcesses.isEmpty {
                    Text("수집 중…")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.m)
                } else {
                    ForEach(mem.topProcesses) { proc in
                        processRow(proc)
                    }
                }
            }
        }
        .padding(DS.Spacing.m)
        .glassSurface()
    }

    private func processRow(_ proc: ProcessMemInfo) -> some View {
        let barFrac = mem.totalGB > 0
            ? min(1.0, proc.usedMB / (mem.totalGB * 1024))
            : 0.0

        return HStack(spacing: DS.Spacing.s) {
            Image(nsImage: proc.icon)
                .resizable().scaledToFit()
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            Text(proc.name)
                .font(DS.Typography.labelSmall)
                .foregroundStyle(fg.primary)
                .lineLimit(1)

            Spacer()

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(DS.Color.surfaceBorder)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(pressureColor(mem.usedFrac).opacity(0.75))
                        .frame(width: geo.size.width * CGFloat(barFrac))
                }
            }
            .frame(width: 56, height: 4)

            Text(proc.usedMB >= 1024
                 ? String(format: "%.1fG", proc.usedMB / 1024)
                 : String(format: "%.0fM", proc.usedMB))
                .font(DS.Typography.monoSmall)
                .foregroundStyle(fg.tertiary)
                .frame(width: 44, alignment: .trailing)
        }
    }

    // MARK: - 스파크라인

    private var memoryHistorySection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("최근 2분 추이")
                    .font(DS.Typography.labelSmall).foregroundStyle(fg.secondary)
                Spacer()
                Text(String(format: "%.0f%%", mem.usedFrac * 100))
                    .font(DS.Typography.monoSmall).foregroundStyle(fg.tertiary)
            }
            SparklineView(history: mem.usageHistory, frac: mem.usedFrac)
                .frame(height: 44)
                .padding(.horizontal, DS.Spacing.xxs)
        }
        .padding(DS.Spacing.m)
        .glassSurface()
    }

    // MARK: - 날씨

    /// 날씨는 사용자가 켤 때만 위치 권한을 요청한다(기본 꺼짐).
    private var weatherSection: some View {
        VStack(spacing: DS.Spacing.s) {
            NotchSectionHeader(title: "날씨", icon: "cloud.sun")
            WeatherToggleRow(weather: controller.weatherManager, fg: fg)
        }
    }

    // MARK: - 시스템 제어

    private var avatarControlSection: some View {
        VStack(spacing: DS.Spacing.s) {
            NotchSectionHeader(title: "아바타", icon: "sparkles")
            avatarAutoStartRow
            systemActionRow(label: "아바타 재시작",
                            icon: "arrow.clockwise", tint: .blue,
                            action: .restartDust) {
                controller.restartDustAvatar()
            }
            systemActionRow(label: "아바타 종료",
                            icon: "power", tint: .red,
                            action: .quitDust) {
                controller.stopDustAvatar()
            }
            .disabled(!isAvatarShown)
            .opacity(isAvatarShown ? 1 : 0.55)
        }
        .onAppear { controller.refreshDustStatus() }
    }

    private var avatarAutoStartRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Toggle(isOn: Binding(
                get: { controller.dustCompanionStatus.isEnabled },
                set: { controller.setDustAvatarEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dust 아바타")
                        .font(DS.Typography.labelSmall)
                        .foregroundStyle(fg.primary)
                    Text(avatarStatusText)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.secondary)
                }
            }
            .toggleStyle(.switch)
        }
        .padding(DS.Spacing.m)
        .glassSurface()
    }

    private var isAvatarShown: Bool {
        controller.dustCompanionStatus.isEnabled && controller.dustCompanionStatus.isRunning
    }

    /// Off여도 프로세스는 메뉴바 쿼터 수집기로 남아 있으므로 두 상태를 구분해 보여준다.
    private var avatarStatusText: String {
        let status = controller.dustCompanionStatus
        let state: String
        switch (status.isEnabled, status.isRunning) {
        case (true, true):   state = "켜짐 · 실행 중"
        case (true, false):  state = "켜짐 · 중지됨"
        case (false, true):  state = "꺼짐 · 쿼터 수집만 실행 중"
        case (false, false): state = "꺼짐 · 쿼터 수집 중지됨"
        }
        guard let pid = status.pid else { return state }
        return "\(state) · PID \(pid)"
    }

    private var systemControlSection: some View {
        VStack(spacing: DS.Spacing.s) {
            NotchSectionHeader(title: "시스템 제어", icon: "power")
            automationPermissionRow
            systemActionRow(label: "Notch Manager 재시작",
                            icon: "arrow.clockwise.circle", tint: .blue,
                            action: .restartApp) {
                AppRelauncher.relaunch()
            }
            systemActionRow(label: "Notch Manager 종료",
                            icon: "power.circle", tint: .blue,
                            action: .quitApp) {
                NSApplication.shared.terminate(nil)
            }
            systemActionRow(label: "실행 중인 앱 전체 종료",
                            icon: "xmark.app", tint: .orange,
                            action: .killAllApps) {
                SystemControlManager.shared.killAllApps()
            }
            systemActionRow(label: "앱 종료 후 시스템 종료",
                            icon: "power", tint: .red,
                            action: .killAllAndShutdown) {
                confirmShutdown()
            }
        }
        .onAppear {
            SystemControlManager.shared.requestAutomationPermission { granted in
                automationGranted = granted
            }
        }
    }

    private func systemActionRow(label: String, icon: String,
                                 tint: Color, action: AppAction,
                                 onTap: @escaping () -> Void) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Button(action: onTap) {
                Label(label, systemImage: icon)
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(tint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            ShortcutChip(action: action, manager: hotkeyManager)
        }
        .padding(DS.Spacing.m)
        .glassSurface()
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .strokeBorder(tint.opacity(0.35), lineWidth: 0.5)
        )
    }

    private var automationPermissionRow: some View {
        let granted = automationGranted == true
        return HStack(spacing: DS.Spacing.s) {
            Image(systemName: granted ? "checkmark.circle.fill" : "lock.circle")
                .foregroundStyle(granted ? Color.green : Color.orange)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(granted ? "자동화 권한 허용됨" : "자동화 권한 필요")
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(granted ? fg.primary : Color.orange)
                if !granted {
                    Text("시스템 종료 기능에 필요합니다")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(fg.secondary)
                }
            }
            Spacer()
            if automationGranted == false {
                Button("환경설정 열기") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
                .font(DS.Typography.labelMicro)
                .foregroundStyle(Color.red)
            }
        }
        .padding(DS.Spacing.m)
        .glassSurface()
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .strokeBorder((granted ? Color.green : Color.orange).opacity(0.35), lineWidth: 0.5)
        )
    }

    // MARK: - 헬퍼

    private func confirmShutdown() {
        let alert = NSAlert()
        alert.messageText     = "시스템 종료"
        alert.informativeText = "실행 중인 모든 앱을 종료하고 Mac을 끕니다."
        alert.alertStyle      = .critical
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "종료")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        SystemControlManager.shared.killAllAndShutdown { msg in
            automationGranted = false
            let err = NSAlert()
            err.messageText     = "시스템 제어 오류"
            err.informativeText = msg
            err.alertStyle      = .warning
            err.addButton(withTitle: "확인")
            err.addButton(withTitle: "자동화 설정 열기")
            if err.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            }
        }
    }

    private func pressureColor(_ frac: Double) -> Color {
        switch frac {
        case ..<0.50: return DS.Color.pressureLow
        case ..<0.70: return DS.Color.pressureMid
        case ..<0.85: return DS.Color.pressureHigh
        default:      return DS.Color.pressureUrgent
        }
    }
}