import SwiftUI

// Phase C5: WorkspaceRestoreView 분리 — preparing(디스플레이 준비) / executing(복원 실행) 단계.

// MARK: - Display preparation progress (preparing phase)

struct PreparationProgressView: View {
    let progress: DisplayPreparationProgress

    var body: some View {
        VStack(spacing: DS.Spacing.l) {
            ProgressView()
                .scaleEffect(1.4)
                .padding(.bottom, DS.Spacing.s)

            Text(title)
                .font(DS.Typography.labelMedium)
                .foregroundStyle(DS.Color.primary)

            Text(detail)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(DS.Spacing.xxl)
        .animation(DS.Animation.micro, value: title)
    }

    private var title: String {
        switch progress {
        case .classifyingDisplays:                     return "디스플레이 확인 중..."
        case .wakingPhysical(let name, _):             return "'\(name ?? "모니터")' 깨우는 중..."
        case .requestingSidecar(let name):             return "Sidecar 요청 중 (\(name))..."
        case .waitingForDisplay(let name, let secs):   return "'\(name ?? "디스플레이")' 응답 대기 중... (\(secs)초)"
        case .stabilizingTopology(let secs, let stable, let required):
            return "디스플레이 안정화 대기 중... (\(stable)/\(required), \(secs)초)"
        case .revalidating:                            return "연결 확인 중..."
        }
    }

    private var detail: String {
        switch progress {
        case .classifyingDisplays:
            return "스냅샷 디스플레이와 현재 연결 상태를 비교하고 있습니다."
        case .wakingPhysical:
            return "수면 중인 모니터에 깨우기 신호를 보내고 있습니다.\n모니터 전원 버튼을 확인해 주세요."
        case .requestingSidecar:
            return "Sidecar 활성화 Shortcut을 실행하고 있습니다."
        case .waitingForDisplay:
            return "디스플레이가 활성화될 때까지 대기합니다."
        case .stabilizingTopology:
            return "디스플레이 배열 변경이 멈출 때까지 연속 샘플을 확인합니다."
        case .revalidating:
            return "디스플레이 토폴로지를 재검사하고 있습니다."
        }
    }
}

// MARK: - Restore progress (executing phase)

// Phase A1+A2: 창 단위 진행률 + 취소 버튼
struct RestoreProgressView: View {
    @ObservedObject var vm: RestoreViewModel

    var body: some View {
        VStack(spacing: 0) {
            progressHeader
            Divider().overlay(DS.Color.divider)
            entryList
            Spacer(minLength: 0)
            cancelFooter
        }
    }

    private var progress: RestoreExecutionProgress? { vm.executionProgress }

    private var progressHeader: some View {
        HStack(spacing: DS.Spacing.m) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                Text(headerTitle)
                    .font(DS.Typography.labelMedium)
                    .foregroundStyle(DS.Color.primary)
                Text("완료될 때까지 창을 건드리지 마세요.")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
            }
            Spacer()
            if let p = progress, p.totalCount > 0 {
                Text("\(p.completedCount) / \(p.totalCount)")
                    .font(DS.Typography.monoMedium)
                    .foregroundStyle(DS.Color.secondary)
            }
        }
        .padding(.horizontal, DS.Spacing.xl)
        .frame(height: 52)
        .animation(DS.Animation.micro, value: progress?.completedCount)
    }

    private var headerTitle: String {
        if let name = progress?.currentAppName { return "'\(name)' 복원 중..." }
        return "복원 중..."
    }

    private var entryList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: DS.Spacing.xxs) {
                    ForEach(Array((progress?.entries ?? []).enumerated()), id: \.offset) { i, entry in
                        progressEntryRow(entry)
                            .id(i)
                    }
                }
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.xs)
            }
            .onChange(of: progress?.entries.count) { count in
                guard let count, count > 0 else { return }
                withAnimation(DS.Animation.micro) { proxy.scrollTo(count - 1, anchor: .bottom) }
            }
        }
    }

    private func progressEntryRow(_ entry: RestoreExecutionProgress.Entry) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Circle()
                .fill(entry.status == .succeeded ? DS.Color.success : DS.Color.destructive)
                .frame(width: 6, height: 6)
            Text(entry.appName)
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.primary)
                .lineLimit(1)
            Spacer()
            Text(entry.status.summaryText)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(entry.status == .succeeded ? DS.Color.tertiary : DS.Color.destructive)
        }
        .padding(.horizontal, DS.Spacing.s)
        .padding(.vertical, DS.Spacing.xxs)
    }

    private var cancelFooter: some View {
        Button {
            vm.cancelRestore()
        } label: {
            Text("취소")
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.destructive)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.s)
        }
        .buttonStyle(.plain)
        .help("복원을 중단합니다. 이미 이동된 창은 그대로 유지됩니다.")
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.m)
    }
}
