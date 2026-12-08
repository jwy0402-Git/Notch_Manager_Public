import Foundation

// MARK: - CodingQuotaSnapshotEvaluator
// menubar-quota.json 스냅샷 1회 읽기를 Provider별 부분 성공/실패로 평가하는 순수 로직.
// 실패한 Provider는 이전 상태의 마지막 성공 데이터를 유지한 채 오류만 표시한다.

enum CodingQuotaSnapshotEvaluator {

    /// Dust는 구동 중이면 수 초 간격으로 파일을 다시 쓴다. 이 시간 이상 멈추면 수집 중단으로 본다.
    static let dustAliveThreshold: TimeInterval = 90

    static func evaluate(
        snapshot: MenubarQuotaSnapshot?,
        previous: [CodingProvider: CodingQuotaProviderState],
        now: Date = Date()
    ) -> (states: [CodingProvider: CodingQuotaProviderState], outcome: CodingQuotaRefreshOutcome) {
        var states: [CodingProvider: CodingQuotaProviderState] = [:]
        var succeeded: [CodingProvider] = []
        var failed: [CodingProvider] = []

        for provider in CodingProvider.allCases {
            let state = evaluateProvider(provider, snapshot: snapshot,
                                         previous: previous[provider], now: now)
            states[provider] = state
            if state.lastError == nil { succeeded.append(provider) } else { failed.append(provider) }
        }
        let outcome = CodingQuotaRefreshOutcome(succeeded: succeeded, failed: failed, finishedAt: now)
        return (states, outcome)
    }

    private static func evaluateProvider(
        _ provider: CodingProvider,
        snapshot: MenubarQuotaSnapshot?,
        previous: CodingQuotaProviderState?,
        now: Date
    ) -> CodingQuotaProviderState {
        guard let snapshot else {
            return failure(provider, error: .snapshotUnavailable, previous: previous)
        }
        guard snapshotIsAlive(snapshot, now: now) else {
            return failure(provider, error: .dustNotRunning, previous: previous)
        }
        let quota = snapshot.quota(for: provider)
        guard quota.hasDisplayableData else {
            return failure(provider, error: .providerDataMissing, previous: previous)
        }
        return CodingQuotaProviderState(
            provider: provider,
            quota: quota,
            lastSuccessAt: lastSuccessDate(quota: quota, snapshot: snapshot, previous: previous),
            lastError: nil,
            isLoading: false
        )
    }

    private static func failure(
        _ provider: CodingProvider,
        error: CodingQuotaFetchError,
        previous: CodingQuotaProviderState?
    ) -> CodingQuotaProviderState {
        CodingQuotaProviderState(
            provider: provider,
            quota: previous?.quota,
            lastSuccessAt: previous?.lastSuccessAt,
            lastError: error,
            isLoading: false
        )
    }

    private static func snapshotIsAlive(_ snapshot: MenubarQuotaSnapshot, now: Date) -> Bool {
        let updated = Date(timeIntervalSince1970: snapshot.updatedAt / 1000)
        return now.timeIntervalSince(updated) <= dustAliveThreshold
    }

    /// Provider 데이터의 기준 시각.
    /// 1순위: window들의 observedAt 최댓값(실제 관측 시각).
    /// 2순위: observedAt이 없는 과거 형식이면, stale로 표시되지 않은 window가 있을 때만
    ///        스냅샷 갱신 시각을 사용한다(오래된 carry-forward를 최신처럼 보이게 하지 않기 위함).
    private static func lastSuccessDate(
        quota: MenubarToolQuota,
        snapshot: MenubarQuotaSnapshot,
        previous: CodingQuotaProviderState?
    ) -> Date? {
        if let observed = quota.lastObservedDate { return observed }
        let hasFreshLegacyWindow = quota.allWindows.contains {
            $0.stale != true && $0.canonicalRemainingPercent != nil && $0.observedAt == nil
        }
        if hasFreshLegacyWindow {
            return Date(timeIntervalSince1970: snapshot.updatedAt / 1000)
        }
        return previous?.lastSuccessAt
    }
}

// MARK: - CodingQuotaUsageStatusEngine
// Recommendation을 대체하는 사실 기반 사용량 알림. Provider 선택 유도 문구는 만들지 않는다.

struct CodingQuotaUsageAlert: Equatable, Identifiable {
    enum Severity: Equatable {
        case info
        case warning
    }

    let id: String
    let severity: Severity
    let text: String
}

enum CodingQuotaUsageStatusEngine {

    static let lowRemainingThreshold: Double = 15

    static func alerts(
        states: [CodingProvider: CodingQuotaProviderState],
        policy: CodingQuotaFreshnessPolicy,
        now: Date = Date()
    ) -> [CodingQuotaUsageAlert] {
        CodingProvider.allCases.flatMap { provider -> [CodingQuotaUsageAlert] in
            guard let state = states[provider] else { return [] }
            return providerAlerts(state: state, policy: policy, now: now)
        }
    }

    private static func providerAlerts(
        state: CodingQuotaProviderState,
        policy: CodingQuotaFreshnessPolicy,
        now: Date
    ) -> [CodingQuotaUsageAlert] {
        let name = state.provider.displayName
        var alerts: [CodingQuotaUsageAlert] = []

        if state.lastError != nil {
            alerts.append(.init(id: "\(state.provider.rawValue)-error", severity: .warning,
                                text: "최근 조회에서 \(name) 데이터 수집에 실패했습니다."))
        }
        let status = state.status(policy: policy, now: now)
        if status == .delayed || status == .stale, let age = state.age(now: now) {
            let minutes = max(1, Int(age / 60))
            alerts.append(.init(id: "\(state.provider.rawValue)-age", severity: .warning,
                                text: "\(name) 데이터가 \(ageText(minutes: minutes)) 동안 갱신되지 않았습니다."))
        }
        alerts.append(contentsOf: lowRemainingAlerts(state: state, name: name))
        return alerts
    }

    private static func lowRemainingAlerts(
        state: CodingQuotaProviderState,
        name: String
    ) -> [CodingQuotaUsageAlert] {
        guard state.lastError == nil, let quota = state.quota else { return [] }
        return namedWindows(quota).compactMap { title, window in
            guard window.stale != true,
                  let remaining = window.canonicalRemainingPercent,
                  remaining <= lowRemainingThreshold else { return nil }
            let id = "\(state.provider.rawValue)-low-\(title)"
            let percent = Int(remaining.rounded())
            return .init(id: id, severity: .warning,
                         text: "\(name) \(title) 잔여량이 \(percent)%입니다.")
        }
    }

    private static func namedWindows(_ quota: MenubarToolQuota) -> [(String, MenubarQuotaWindow)] {
        var rows: [(String, MenubarQuotaWindow)] = []
        if let fiveHour = quota.fiveHour { rows.append(("5시간 한도", fiveHour)) }
        if let sevenDay = quota.sevenDay { rows.append(("주간 한도", sevenDay)) }
        rows.append(contentsOf: quota.additionalWindows.map { ("주간 \($0.label) 한도", $0.window) })
        return rows
    }

    private static func ageText(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes)분" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)시간" : "\(hours)시간 \(rest)분"
    }
}
