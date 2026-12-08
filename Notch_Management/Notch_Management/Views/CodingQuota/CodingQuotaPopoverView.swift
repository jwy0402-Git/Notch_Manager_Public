import SwiftUI

// MARK: - CodingQuotaPopoverView
// Coding Quota 팝오버. 상단에 데이터 기준 시점과 전체 새로고침 하나만 제공하고,
// Provider 카드는 Remaining(주) · Used(보조) · Reset · 데이터 신선도를 표시한다.
// Provider 간 비교/추천은 제공하지 않는다(사실 기반 Usage Status만 표시).

struct CodingQuotaPopoverView: View {
    @ObservedObject var manager: CodingQuotaStatusManager
    @ObservedObject var coordinator: CodingQuotaRefreshCoordinator

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    refreshMetaSection(now: context.date)
                    providerCard(.claude, now: context.date)
                    providerCard(.codex, now: context.date)
                    usageStatusCard(now: context.date)
                }
                .padding(14)
            }
        }
        .frame(width: 340, height: 520)
        .contentShape(Rectangle())
        .onHover { manager.setPopoverPointerInside($0) }
        .preferredColorScheme(.dark)
    }

    // MARK: Header + 전체 새로고침

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Coding Quota")
                    .font(DS.Typography.labelLarge)
                Text("Provider usage monitor")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
            }
            Spacer()
            refreshButton
        }
    }

    private var refreshButton: some View {
        Button {
            coordinator.refresh(trigger: .manual)
        } label: {
            HStack(spacing: 5) {
                if coordinator.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                    Text("조회 중")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text("전체 새로고침")
                }
            }
            .font(DS.Typography.captionSemibold)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(coordinator.isRefreshing)
    }

    private func refreshMetaSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let checked = coordinator.lastCheckedAt {
                Text("마지막 확인: \(CodingQuotaDisplayFormat.clockText(checked))")
            } else {
                Text("마지막 확인: —")
            }
            HStack(spacing: 6) {
                Text(coordinator.settings.policySummaryText)
                if let next = coordinator.nextRefreshAt {
                    Text("· 다음 확인: \(CodingQuotaDisplayFormat.clockText(next))")
                }
            }
            if let outcome = coordinator.lastOutcome, !outcome.failed.isEmpty {
                Label(outcome.summaryText, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DS.Color.warning)
            }
        }
        .font(DS.Typography.caption)
        .foregroundStyle(DS.Color.secondary)
    }

    // MARK: Provider cards

    private func providerCard(_ provider: CodingProvider, now: Date) -> some View {
        CodingQuotaProviderCardView(
            state: coordinator.state(for: provider),
            status: coordinator.state(for: provider)
                .status(policy: coordinator.freshnessPolicy, now: now),
            now: now
        )
    }

    // MARK: Usage Status (사실 기반 알림 — Recommendation 대체)

    private func usageStatusCard(now: Date) -> some View {
        let alerts = CodingQuotaUsageStatusEngine.alerts(
            states: coordinator.providerStates,
            policy: coordinator.freshnessPolicy,
            now: now
        )
        return VStack(alignment: .leading, spacing: 8) {
            Label("사용량 알림", systemImage: "bell.badge")
                .font(DS.Typography.captionSemibold)
            if alerts.isEmpty {
                Text("특이사항 없음")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
            } else {
                ForEach(alerts) { alert in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: alert.severity == .warning
                              ? "exclamationmark.triangle" : "info.circle")
                            .font(.system(size: 10))
                            .foregroundStyle(alert.severity == .warning
                                             ? DS.Color.warning : DS.Color.tertiary)
                        Text(alert.text)
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("플랫폼별 quota 비율은 산정 기준이 달라 서로 직접 비교할 수 없습니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(CodingQuotaCardBackground())
    }
}

// MARK: - 공용 표시 도우미

enum CodingQuotaDisplayFormat {
    static func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    static func shortClockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func relativeAgeText(from date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "방금 전" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes)분 전" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)시간 전" }
        return "\(hours / 24)일 전"
    }

    static func percentText(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int(ceil(seconds / 60)))
        let days = minutes / 1_440
        let hours = minutes % 1_440 / 60
        let mins = minutes % 60
        if days > 0 { return "\(days)일 \(hours)시간" }
        if hours > 0 { return "\(hours)시간 \(mins)분" }
        return "\(mins)분"
    }
}

struct CodingQuotaCardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
            .fill(DS.Color.surfacePrimary)
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.surface)
                .stroke(DS.Color.surfaceBorder, lineWidth: 0.5))
    }
}
