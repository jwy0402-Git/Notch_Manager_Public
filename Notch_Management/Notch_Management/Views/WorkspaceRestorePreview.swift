import SwiftUI

// Phase C5: WorkspaceRestoreView 분리 — previewing 단계 (스냅샷 미리보기 + 토폴로지 + 복원 시작).

// MARK: - Snapshot preview (previewing phase)

struct SnapshotPreviewView: View {
    @ObservedObject var vm: RestoreViewModel
    let snapshot: WorkspaceSnapshot
    let plan: RestorePlan

    @State private var isAliasEditorExpanded: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            previewHeader
            ErrorBannerView(message: $vm.lastError)
            Divider().overlay(DS.Color.divider)
            if !vm.isAccessibilityGranted { accessibilityWarning }
            if let errorMsg = vm.preparationError { preparationErrorBanner(errorMsg) }
            topologyStatus
            displayAliasSection
            intentList
            Divider().overlay(DS.Color.divider)
            restoreFooter
        }
    }

    private var previewHeader: some View {
        HStack {
            Button {
                vm.reset()
            } label: {
                HStack(spacing: DS.Spacing.xxs) {
                    Image(systemName: "chevron.left").font(DS.Typography.captionSemibold)
                    Text("목록").font(DS.Typography.labelMicro)
                }
                .foregroundStyle(DS.Color.accent)
            }
            .buttonStyle(.plain)

            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(snapshot.title ?? snapshotDisplayFmt.string(from: snapshot.timestamp))
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(snapshot.title == nil ? DS.Color.tertiary : DS.Color.primary)
                if snapshot.title != nil {
                    Text(snapshotDisplayFmt.string(from: snapshot.timestamp))
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                }
            }
        }
        .padding(.horizontal, DS.Spacing.xl)
        .frame(minHeight: 36)
    }

    private var accessibilityWarning: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(DS.Color.warning)
                    .font(DS.Typography.labelMicro)
                Text("손쉬운 사용 권한이 인식되지 않습니다. 재빌드 후에는 서명이 바뀌어 실행 중인 앱이 새 권한을 못 받을 수 있습니다 — 먼저 \"앱 재시작\"을 눌러보세요.")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            HStack(spacing: DS.Spacing.m) {
                Button("설정 열기") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                    )
                }
                Button("권한 재확인") {
                    WindowPositioningService.shared.requestAccessibilityPermission()
                }
                Button("앱 재시작") {
                    AppRelauncher.relaunch()
                }
                if let report = vm.diagnosticsReport {
                    Spacer()
                    diagnosticsDisclosure(report)
                }
            }
            .font(DS.Typography.labelMicro)
            .buttonStyle(.plain)
            .foregroundStyle(DS.Color.accent)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.xs)
        .background(DS.Color.warning.opacity(0.12))
    }

    // Phase A6 — item 6: Runtime Diagnostic Mode 요약을 배너 안에서 바로 확인.
    private func diagnosticsDisclosure(_ report: RestoreDiagnosticsReport) -> some View {
        Menu("진단 보기") {
            ForEach(report.consoleLines, id: \.self) { line in
                Text(line)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // Feature 1: shows waking banner OR topology status
    @ViewBuilder
    private var topologyStatus: some View {
        if vm.isWakingDisplays {
            HStack(spacing: DS.Spacing.s) {
                ProgressView().scaleEffect(0.65)
                Text("모니터 연결 시도 중...")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.accent)
                Spacer()
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, DS.Spacing.xs)
            .background(DS.Color.accent.opacity(0.10))
        } else {
            switch vm.topologyResult {
            case .degradedMatch(_, let missing):
                topologyBanner(
                    message: missingDisplaysMessage(missing) + " — 창 위치가 다르게 복원될 수 있습니다.",
                    color: DS.Color.warning,
                    icon: "display.trianglebadge.exclamationmark"
                )
            case .abort(let reason):
                abortBanner(for: reason)
            default:
                EmptyView()
            }
        }
    }

    private func missingDisplaysMessage(_ missing: [DisplaySignature]) -> String {
        let virtualCount  = missing.filter { $0.isPhysical == false }.count
        let physicalCount = missing.count - virtualCount
        var parts: [String] = []
        if physicalCount > 0 { parts.append("외부 모니터 \(physicalCount)개") }
        if virtualCount  > 0 { parts.append("Sidecar/AirPlay \(virtualCount)개") }
        return parts.isEmpty ? "디스플레이 \(missing.count)개 미연결" : parts.joined(separator: " + ") + " 미연결"
    }

    private func topologyBanner(
        message: String, color: Color, icon: String,
        actionLabel: String? = nil, action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(DS.Typography.labelMicro)
            Text(message)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(color)
            Spacer()
            if let label = actionLabel, let action {
                Button(label, action: action)
                    .font(DS.Typography.labelMicro)
                    .buttonStyle(.plain)
                    .foregroundStyle(color)
            }
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.xs)
        .background(color.opacity(0.12))
    }

    @ViewBuilder
    private func abortBanner(for reason: TopologyAbortReason) -> some View {
        switch reason {
        case .primaryDisplayMissing:
            topologyBanner(
                message: "메인 모니터 미연결 — 복원을 실행할 수 없습니다.",
                color: DS.Color.destructive, icon: "xmark.display"
            )
        case .requiredDisplayMissing(let sig) where sig.isPhysical == false:
            topologyBanner(
                message: "\(sig.name ?? "무선 디스플레이") 연결 필요 — Sidecar 또는 AirPlay를 먼저 시작해 주세요.",
                color: DS.Color.destructive, icon: "xmark.display",
                actionLabel: "디스플레이 설정",
                action: {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!
                    )
                }
            )
        case .requiredDisplayMissing(let sig):
            // Physical display (isPhysical == true or nil for legacy snapshots).
            // Delegates to a non-ViewBuilder helper so if/else chains on Set membership
            // don't conflict with ViewBuilder result-type inference.
            // vm.sleepingPhysicalRawIDs / absentPhysicalRawIDs are Set-based for
            // future multi-display expansion.
            physicalAbortBanner(sig: sig)
        case .userCancelled:
            topologyBanner(
                message: "복원이 취소되었습니다.",
                color: DS.Color.destructive, icon: "xmark.display"
            )
        }
    }

    /// Renders the appropriate abort banner for a physical (or legacy) required display.
    /// Distinguishes three states: sleeping (online but inactive), absent (cable disconnected),
    /// and unclassifiable (rawID unknown or classification indeterminate).
    /// All branches call topologyBanner so the return type stays concrete and uniform.
    private func physicalAbortBanner(sig: DisplaySignature) -> some View {
        let name = sig.name ?? "알 수 없는 모니터"
        if let rawID = sig.rawID, vm.sleepingPhysicalRawIDs.contains(rawID) {
            return topologyBanner(
                message: "'\(name)' 수면 중 — 깨우기를 시도하고 있습니다.",
                color: DS.Color.warning, icon: "display.trianglebadge.exclamationmark"
            )
        }
        if let rawID = sig.rawID, vm.absentPhysicalRawIDs.contains(rawID) {
            return topologyBanner(
                message: "'\(name)' 케이블 미연결 — 연결 후 다시 시도해 주세요.",
                color: DS.Color.destructive, icon: "xmark.display"
            )
        }
        return topologyBanner(
            message: "필수 모니터 '\(name)' 미연결 — 복원을 실행할 수 없습니다.",
            color: DS.Color.destructive, icon: "xmark.display"
        )
    }

    private func preparationErrorBanner(_ message: String) -> some View {
        topologyBanner(
            message: message,
            color: DS.Color.destructive,
            icon: "exclamationmark.triangle.fill",
            actionLabel: "닫기",
            action: { vm.preparationError = nil }
        )
    }

    // Feature 3: collapsible display alias editor
    @ViewBuilder
    private var displayAliasSection: some View {
        let displays = snapshot.displayTopology?.displays.filter { $0.uuid != nil } ?? []
        if !displays.isEmpty {
            VStack(spacing: 0) {
                Button {
                    withAnimation(DS.Animation.micro) {
                        isAliasEditorExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Text("디스플레이 별칭")
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(DS.Color.tertiary)
                        Spacer()
                        Image(systemName: isAliasEditorExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(DS.Color.tertiary)
                    }
                    .padding(.horizontal, DS.Spacing.xl)
                    .padding(.vertical, DS.Spacing.xs)
                }
                .buttonStyle(.plain)

                if isAliasEditorExpanded {
                    VStack(spacing: DS.Spacing.xxs) {
                        ForEach(displays.indices, id: \.self) { i in
                            DisplayAliasRow(display: displays[i], vm: vm)
                        }
                    }
                    .padding(.horizontal, DS.Spacing.m)
                    .padding(.bottom, DS.Spacing.xs)
                }
            }
            .background(DS.Color.surfacePrimary.opacity(0.5))
        }
    }

    // Feature 2: intent list with checkboxes and select-all toggle
    private var intentList: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                Text("복원 예정 창 — \(plan.intents.count)개")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                Spacer()
                Button(vm.selectedIntentCount == plan.intents.count ? "전체 해제" : "전체 선택") {
                    if vm.selectedIntentCount == plan.intents.count {
                        vm.deselectAllIntents(count: plan.intents.count)
                    } else {
                        vm.selectAllIntents()
                    }
                }
                .font(DS.Typography.labelMicro)
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.accent)
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.top, DS.Spacing.s)

            ScrollView {
                LazyVStack(spacing: DS.Spacing.xxs) {
                    ForEach(plan.intents.indices, id: \.self) { i in
                        AppWindowIntentRow(
                            intent: plan.intents[i],
                            isSelected: vm.isIntentSelected(at: i),
                            onToggle: { vm.toggleIntent(at: i) }
                        )
                    }
                }
                .padding(.horizontal, DS.Spacing.m)
                .padding(.bottom, DS.Spacing.s)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var restoreFooter: some View {
        HStack {
            if plan.hasAborted {
                Label("복원 불가: 스냅샷 스키마 오류", systemImage: "xmark.circle")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.destructive)
            } else {
                Button {
                    vm.startRestore()
                } label: {
                    let selected = vm.selectedIntentCount
                    let label = selected == plan.intents.count ? "복원 시작" : "\(selected)개 창 복원"
                    Label(label, systemImage: "arrow.uturn.backward.circle.fill")
                        .font(DS.Typography.labelMedium)
                        .foregroundStyle(canRestore ? .white : DS.Color.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.s)
                        .background(
                            RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
                                .fill(canRestore ? DS.Color.accent : DS.Color.surfacePrimary)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canRestore)
            }
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.m)
    }

    private var canRestore: Bool {
        vm.isAccessibilityGranted
            && !vm.isTopologyAbort
            && !vm.isWakingDisplays
            && vm.selectedIntentCount > 0
    }
}

// MARK: - Display alias row (Feature 3)

struct DisplayAliasRow: View {
    let display: DisplaySignature
    @ObservedObject var vm: RestoreViewModel
    @State private var editingAlias: String = ""
    @FocusState private var isFocused: Bool

    private var uuid: String { display.uuid ?? "" }
    private var hardwareName: String { display.name ?? "알 수 없는 모니터" }

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "display")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .frame(width: 16)

            Text(hardwareName)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.secondary)
                .lineLimit(1)

            Spacer()

            TextField("별칭", text: $editingAlias)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.primary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
                .focused($isFocused)
                .onSubmit { saveAlias() }
                .onChange(of: isFocused) { focused in
                    if !focused { saveAlias() }
                }
        }
        .padding(.horizontal, DS.Spacing.s)
        .padding(.vertical, DS.Spacing.xxs)
        .onAppear { editingAlias = vm.displayAliases[uuid] ?? "" }
    }

    private func saveAlias() {
        vm.updateAlias(for: uuid, to: editingAlias)
    }
}

// MARK: - App window intent row (Feature 2: with checkbox)

struct AppWindowIntentRow: View {
    let intent: RestoreIntent
    let isSelected: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Button(action: onToggle) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(DS.Typography.tabIcon)
                    .foregroundStyle(isSelected ? DS.Color.accent : DS.Color.tertiary)
            }
            .buttonStyle(.plain)

            Circle()
                .fill(intent.displayFallbackApplied ? DS.Color.warning : DS.Color.success)
                .frame(width: 6, height: 6)

            Text(intent.appName)
                .font(DS.Typography.labelSmall)
                .foregroundStyle(isSelected ? DS.Color.primary : DS.Color.tertiary)
                .lineLimit(1)

            if let title = intent.windowTitle, !title.isEmpty {
                Text("\"\(title)\"")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if intent.isMinimized {
                Text("최소화")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .padding(.horizontal, DS.Spacing.xs)
                    .background(
                        Capsule().fill(DS.Color.surfaceSecondary)
                    )
            }
        }
        .padding(.horizontal, DS.Spacing.s)
        .padding(.vertical, DS.Spacing.xxs)
        .opacity(isSelected ? 1.0 : 0.45)
        .animation(DS.Animation.micro, value: isSelected)
    }
}
