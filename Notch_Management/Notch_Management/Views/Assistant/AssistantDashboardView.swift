import SwiftUI

struct AssistantDashboardView: View {
    @ObservedObject var store: AssistantStateStore
    @ObservedObject private var history: AssistantCommandHistoryStore
    @State private var section: Section = .overview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Section: String, CaseIterable {
        case overview = "Overview"
        case commands = "Commands"
        case guide = "Voice Guide"
    }

    init(store: AssistantStateStore) {
        self.store = store
        self._history = ObservedObject(wrappedValue: store.history)
    }

    var body: some View {
        VStack(spacing: 0) {
            SegmentedPicker(selection: $section, options: Section.allCases) { $0.rawValue }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.s)
            Group {
                switch section {
                case .overview: overview
                case .commands: commands
                case .guide: VoiceCommandGuideView()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var overview: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                hero
                pipeline
                statusGrid
                recentActivity
            }
            .padding(.horizontal, DS.Spacing.l)
            .padding(.bottom, DS.Spacing.l)
        }
    }

    private var hero: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(heroColor.opacity(0.14)).frame(width: 46, height: 46)
                Circle().stroke(heroColor.opacity(0.65), lineWidth: 1).frame(width: 46, height: 46)
                Image(systemName: heroIcon).font(.system(size: 18, weight: .semibold)).foregroundStyle(heroColor)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Assistant").font(DS.Typography.labelLarge)
                Text(heroTitle).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.secondary)
                if !store.transcript.isEmpty {
                    Text(store.transcript).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1)
                }
            }
            Spacer()
            audioMeter
        }
        .padding(12)
        .background(surface)
    }

    private var pipeline: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("VOICE PIPELINE").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.tertiary)
            HStack(spacing: 4) {
                ForEach(Array(AssistantPipelineStage.allCases.enumerated()), id: \.element) { index, stage in
                    pipelineStep(stage)
                    if index < AssistantPipelineStage.allCases.count - 1 {
                        Rectangle().fill(connectorColor(after: stage)).frame(height: 1)
                    }
                }
            }
        }
        .padding(12)
        .background(surface)
    }

    private func pipelineStep(_ stage: AssistantPipelineStage) -> some View {
        let active = store.currentStage == stage
        let failed = store.failedStage == stage
        return VStack(spacing: 5) {
            ZStack {
                Circle().fill(stageColor(stage).opacity(active ? 0.22 : 0.08)).frame(width: 25, height: 25)
                Image(systemName: failed ? "xmark" : (isCompleted(stage) ? "checkmark" : stageIcon(stage)))
                    .font(.system(size: 9, weight: .bold)).foregroundStyle(stageColor(stage))
            }
            .scaleEffect(active && !reduceMotion ? 1.08 : 1)
            .animation(active && !reduceMotion
                       ? .easeInOut(duration: 0.65).repeatForever(autoreverses: true)
                       : DS.Animation.micro, value: active)
            Text(stage.rawValue).font(.system(size: 8, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? DS.Color.primary : DS.Color.tertiary).lineLimit(1)
        }
        .frame(minWidth: 56)
    }

    private var statusGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(store.statusItems) { item in statusCard(item) }
        }
    }

    private func statusCard(_ item: AssistantStatusItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.icon).font(.system(size: 12, weight: .medium))
                .foregroundStyle(toneColor(item.tone)).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.tertiary)
                Text(item.value).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.primary).lineLimit(1)
                Text(item.detail).font(.system(size: 9)).foregroundStyle(DS.Color.tertiary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(9).frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
        .background(surface)
    }

    private var recentActivity: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("RECENT ACTIVITY").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.tertiary)
                Spacer()
                Button("View all") { section = .commands }.buttonStyle(.plain)
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
            }
            if history.items.isEmpty {
                Text("Completed workflows will appear here.")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            } else {
                ForEach(history.items.prefix(3)) { commandRow($0, compact: true) }
            }
        }
        .padding(12).background(surface)
    }

    private var commands: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                commandSection("PINNED COMMANDS", items: history.items.filter(\.isPinned))
                commandSection("FAVORITE COMMANDS", items: history.items.filter(\.isFavorite))
                commandSection("RECENT COMMANDS", items: history.items)
            }
            .padding(.horizontal, DS.Spacing.l).padding(.bottom, DS.Spacing.l)
        }
    }

    @ViewBuilder
    private func commandSection(_ title: String, items: [AssistantCommandRecord]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.tertiary)
            if items.isEmpty {
                Text("No commands yet").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(surface)
            } else {
                ForEach(items) { commandRow($0, compact: false) }
            }
        }
    }

    private func commandRow(_ record: AssistantCommandRecord, compact: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: statusIcon(record.status)).foregroundStyle(statusColor(record.status)).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.primary)
                Text(record.failureReason ?? record.status.rawValue.capitalized)
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1)
            }
            Spacer()
            if !compact {
                Button { history.togglePinned(id: record.id) } label: {
                    Image(systemName: record.isPinned ? "pin.fill" : "pin")
                }.buttonStyle(.plain)
                Button { history.toggleFavorite(id: record.id) } label: {
                    Image(systemName: record.isFavorite ? "star.fill" : "star")
                }.buttonStyle(.plain)
            }
        }
        .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
        .padding(.horizontal, 10).padding(.vertical, 8).background(surface)
    }

    private var audioMeter: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Capsule().fill(DS.Color.surfaceSecondary)
                Capsule().fill(DS.Color.active)
                    .frame(height: geometry.size.height * min(CGFloat(store.audioLevel / 0.045), 1))
            }
        }.frame(width: 6, height: 38)
    }

    private var surface: some View {
        RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
            .fill(DS.Color.surfacePrimary)
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.surface).stroke(DS.Color.surfaceBorder, lineWidth: 0.5))
    }

    private var heroTitle: String { store.failureReason ?? store.currentStage?.rawValue ?? "Ready for voice commands" }
    private var heroIcon: String { store.failedStage == nil ? "waveform.and.mic" : "exclamationmark.triangle.fill" }
    private var heroColor: Color { store.failedStage == nil ? DS.Color.active : DS.Color.destructive }

    private func isCompleted(_ stage: AssistantPipelineStage) -> Bool {
        guard let current = store.currentStage,
              let stageIndex = AssistantPipelineStage.allCases.firstIndex(of: stage),
              let currentIndex = AssistantPipelineStage.allCases.firstIndex(of: current) else { return false }
        return stageIndex < currentIndex && store.failedStage == nil
    }

    private func connectorColor(after stage: AssistantPipelineStage) -> Color {
        isCompleted(stage) ? DS.Color.active.opacity(0.7) : DS.Color.divider
    }

    private func stageColor(_ stage: AssistantPipelineStage) -> Color {
        if store.failedStage == stage { return DS.Color.destructive }
        return store.currentStage == stage || isCompleted(stage) ? DS.Color.active : DS.Color.tertiary
    }

    private func stageIcon(_ stage: AssistantPipelineStage) -> String {
        switch stage {
        case .listening: "ear"
        case .recognizing: "waveform"
        case .thinking: "arrow.triangle.branch"
        case .executing: "bolt.fill"
        case .completed: "checkmark"
        }
    }

    private func toneColor(_ tone: AssistantStatusTone) -> Color {
        switch tone { case .ready: DS.Color.success; case .active: DS.Color.active
        case .waiting: DS.Color.tertiary; case .failed: DS.Color.destructive }
    }
    private func statusIcon(_ status: AssistantCommandStatus) -> String {
        switch status { case .running: "arrow.triangle.2.circlepath"; case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill" }
    }
    private func statusColor(_ status: AssistantCommandStatus) -> Color {
        switch status { case .running: DS.Color.active; case .completed: DS.Color.success
        case .failed: DS.Color.destructive }
    }
}
