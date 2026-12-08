import SwiftUI

// MARK: - CodingQuotaProviderCardView
// Provider 카드 1장. window별 행(합치지 않음) + 마지막 성공 시각/신선도 상태를 표시한다.
// stale/error/unknown이면 수치를 흐리게 그리고 텍스트 상태를 함께 보여준다(색상 단독 구분 금지).

struct CodingQuotaProviderCardView: View {
    let state: CodingQuotaProviderState
    let status: CodingQuotaDataStatus
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(state.provider.displayName)
                    .font(DS.Typography.sectionHeader)
                Spacer()
                Circle().fill(Color(nsColor: state.provider.brandColor))
                    .frame(width: 7, height: 7)
            }
            freshnessLine
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().overlay(DS.Color.divider) }
                CodingQuotaWindowRowView(title: row.title, window: row.window,
                                         dimmed: status.isDegraded, now: now)
            }
        }
        .padding(12)
        .background(CodingQuotaCardBackground())
    }

    // MARK: 신선도 표시

    private var freshnessLine: some View {
        HStack(spacing: 5) {
            Image(systemName: status.systemImage)
                .font(.system(size: 10))
            Text(freshnessText)
        }
        .font(DS.Typography.captionSemibold)
        .foregroundStyle(freshnessColor)
    }

    private var freshnessText: String {
        if state.isLoading { return status.label }
        if state.lastError != nil {
            guard let last = state.lastSuccessAt else {
                return "\(status.label) · \(state.lastError?.localizedText ?? "")"
            }
            return "마지막 성공: \(CodingQuotaDisplayFormat.shortClockText(last)) · \(status.label)"
        }
        guard let last = state.lastSuccessAt else { return status.label }
        return "\(CodingQuotaDisplayFormat.relativeAgeText(from: last, now: now)) 업데이트 · \(status.label)"
    }

    private var freshnessColor: Color {
        switch status {
        case .fresh: DS.Color.secondary
        case .loading, .unknown: DS.Color.tertiary
        case .delayed, .stale, .error: DS.Color.warning
        }
    }

    // MARK: window 행 구성 — 제공되는 window만 표시하고 임의 합산하지 않는다.

    private var rows: [CodingQuotaWindowRow] {
        guard let quota = state.quota else {
            return [
                .init(id: "five-hour", title: "5시간 한도", window: nil),
                .init(id: "seven-day", title: "주간 한도 · All models", window: nil),
            ]
        }
        return CodingQuotaWindowRows.make(quota: quota)
    }
}

struct CodingQuotaWindowRow {
    let id: String
    let title: String
    let window: MenubarQuotaWindow?
}

enum CodingQuotaWindowRows {
    static func make(quota: MenubarToolQuota) -> [CodingQuotaWindowRow] {
        var rows: [CodingQuotaWindowRow] = []
        if let window = quota.fiveHour {
            rows.append(.init(id: "five-hour", title: "5시간 한도", window: window))
        }
        if let window = quota.sevenDay {
            rows.append(.init(id: "seven-day", title: "주간 한도 · All models", window: window))
        }
        rows += quota.additionalWindows.map {
            .init(id: $0.id, title: "주간 한도 · \($0.label)", window: $0.window)
        }
        return rows
    }
}

// MARK: - CodingQuotaWindowRowView
// Remaining을 주 수치로, Used를 보조 수치로, Reset 시점을 함께 표시한다.

struct CodingQuotaWindowRowView: View {
    let title: String
    let window: MenubarQuotaWindow?
    let dimmed: Bool
    let now: Date

    private var remaining: Double? { window?.canonicalRemainingPercent }
    private var tone: CodingQuotaTone? { remaining.map(CodingQuotaTone.init) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(DS.Typography.captionSemibold)
                    .foregroundStyle(DS.Color.tertiary)
                Spacer()
                if let badge = windowBadge {
                    Text(badge)
                        .font(DS.Typography.captionSemibold)
                        .foregroundStyle(DS.Color.warning)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(CodingQuotaDisplayFormat.percentText(remaining))
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(toneColor)
                Text("Remaining")
                    .font(DS.Typography.captionMedium)
                    .foregroundStyle(DS.Color.secondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Used  \(CodingQuotaDisplayFormat.percentText(window?.canonicalUsedPercent))")
                    Text("Reset  \(resetText)")
                }
                .font(DS.Typography.monoSmall)
                .foregroundStyle(DS.Color.tertiary)
            }
            .opacity(valueOpacity)
            progressBar
                .opacity(valueOpacity)
            predictionRow
        }
    }

    /// 개별 window가 자리표시자/carry-forward일 때의 상태 배지.
    private var windowBadge: String? {
        if window?.isResetInferredPlaceholder == true { return "리셋 후 데이터 대기" }
        if window?.stale == true { return "이전 값" }
        return nil
    }

    private var valueOpacity: Double {
        dimmed || window?.stale == true ? 0.45 : 1
    }

    private var toneColor: Color {
        switch tone {
        case .healthy: .green
        case .watch: .yellow
        case .warning: .orange
        case .critical: .red
        case nil: DS.Color.tertiary
        }
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.surfaceSecondary)
                Capsule()
                    .fill(toneColor)
                    .frame(width: geometry.size.width * fraction(remaining))
            }
        }
        .frame(height: 5)
    }

    @ViewBuilder
    private var predictionRow: some View {
        if let window, let prediction = CodingQuotaPredictor.predict(window: window, now: now) {
            HStack(spacing: 5) {
                Image(systemName: prediction.kind == .expectedDepletion
                      ? "hourglass.bottomhalf.filled" : "clock")
                Text(predictionText(prediction))
            }
            .font(DS.Typography.caption)
            .foregroundStyle(DS.Color.secondary)
        }
    }

    private var resetText: String {
        guard let window, !window.isResetInferredPlaceholder else { return "—" }
        guard let seconds = window.resetCountdown(now: now) else { return "—" }
        return CodingQuotaDisplayFormat.durationText(seconds)
    }

    private func fraction(_ value: Double?) -> CGFloat {
        CGFloat(min(max(value ?? 0, 0), 100) / 100)
    }

    private func predictionText(_ prediction: CodingQuotaPrediction) -> String {
        if prediction.kind == .expectedDepletion {
            let formatter = DateFormatter()
            formatter.dateFormat = Calendar.current.isDateInToday(prediction.date)
                ? "'오늘' HH:mm" : "M월 d일 HH:mm"
            return "현재 속도 유지 시 소진 예상  \(formatter.string(from: prediction.date))"
        }
        return "Reset까지 사용 가능 예상  \(CodingQuotaDisplayFormat.durationText(prediction.duration))"
    }
}
