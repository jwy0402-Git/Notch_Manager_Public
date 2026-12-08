import Foundation

// MARK: - CodingQuotaDataStatus
// Provider별 데이터 신선도 공통 상태. 색상만으로 구분하지 않도록 항상 텍스트 라벨을 함께 쓴다.

enum CodingQuotaDataStatus: String, Equatable, CaseIterable {
    case loading
    case fresh
    case delayed
    case stale
    case error
    case unknown

    var label: String {
        switch self {
        case .loading: "조회 중"
        case .fresh: "최신"
        case .delayed: "지연"
        case .stale: "오래된 데이터"
        case .error: "조회 실패"
        case .unknown: "확인 불가"
        }
    }

    var systemImage: String {
        switch self {
        case .loading: "arrow.triangle.2.circlepath"
        case .fresh: "checkmark.circle"
        case .delayed: "clock.badge.exclamationmark"
        case .stale: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        case .unknown: "questionmark.circle"
        }
    }

    /// 수치를 흐리게 표시해야 하는 상태.
    var isDegraded: Bool {
        switch self {
        case .stale, .error, .unknown: true
        case .loading, .fresh, .delayed: false
        }
    }
}

// MARK: - CodingQuotaFreshnessPolicy
// 자동 업데이트 주기를 기준으로 데이터 나이를 상태로 변환한다.
// fresh: 주기 이내 · delayed: 주기의 6배 이내 · stale: 그 초과.

struct CodingQuotaFreshnessPolicy: Equatable {
    let expectedInterval: TimeInterval

    static let delayedLimitMultiplier: Double = 6

    init(expectedInterval: TimeInterval) {
        self.expectedInterval = max(60, expectedInterval)
    }

    init(settings: CodingQuotaRefreshSettings) {
        self.init(expectedInterval: settings.freshnessBaseInterval)
    }

    func status(age: TimeInterval?) -> CodingQuotaDataStatus {
        guard let age, age >= 0 else { return .unknown }
        if age <= expectedInterval { return .fresh }
        if age <= expectedInterval * Self.delayedLimitMultiplier { return .delayed }
        return .stale
    }
}

// MARK: - CodingQuotaRefreshSettings
// 자동 업데이트 정책. 기본 5분, "수동만" 선택 시 타이머를 걸지 않는다.

struct CodingQuotaRefreshSettings: Equatable {
    enum Interval: Int, CaseIterable, Identifiable {
        case fiveMinutes = 5
        case tenMinutes = 10
        case fifteenMinutes = 15
        case thirtyMinutes = 30
        case manualOnly = 0

        var id: Int { rawValue }

        var displayName: String {
            self == .manualOnly ? "수동만" : "\(rawValue)분마다"
        }

        var seconds: TimeInterval? {
            self == .manualOnly ? nil : TimeInterval(rawValue * 60)
        }
    }

    var autoUpdateEnabled: Bool = true
    var interval: Interval = .fiveMinutes
    var refreshOnLaunch: Bool = true
    var refreshOnMenuOpen: Bool = true

    /// 타이머에 쓸 주기. 자동 업데이트 꺼짐/수동만이면 nil.
    var effectiveIntervalSeconds: TimeInterval? {
        autoUpdateEnabled ? interval.seconds : nil
    }

    /// 신선도 판정의 기준 주기. 수동 모드에서도 판정은 해야 하므로 10분을 기본으로 쓴다.
    var freshnessBaseInterval: TimeInterval {
        effectiveIntervalSeconds ?? 600
    }

    var policySummaryText: String {
        guard autoUpdateEnabled, interval != .manualOnly else { return "자동 업데이트: 수동" }
        return "자동 업데이트: \(interval.displayName)"
    }

    // MARK: UserDefaults

    enum Keys {
        static let autoUpdateEnabled = "codingQuotaAutoUpdateEnabled"
        static let intervalMinutes = "codingQuotaUpdateIntervalMinutes"
        static let refreshOnLaunch = "codingQuotaRefreshOnLaunch"
        static let refreshOnMenuOpen = "codingQuotaRefreshOnMenuOpen"
    }

    static func load(from defaults: UserDefaults = .standard) -> CodingQuotaRefreshSettings {
        var settings = CodingQuotaRefreshSettings()
        if let enabled = defaults.object(forKey: Keys.autoUpdateEnabled) as? Bool {
            settings.autoUpdateEnabled = enabled
        }
        if let minutes = defaults.object(forKey: Keys.intervalMinutes) as? Int {
            settings.interval = Interval(rawValue: minutes) ?? .fiveMinutes
        }
        if let onLaunch = defaults.object(forKey: Keys.refreshOnLaunch) as? Bool {
            settings.refreshOnLaunch = onLaunch
        }
        if let onOpen = defaults.object(forKey: Keys.refreshOnMenuOpen) as? Bool {
            settings.refreshOnMenuOpen = onOpen
        }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(autoUpdateEnabled, forKey: Keys.autoUpdateEnabled)
        defaults.set(interval.rawValue, forKey: Keys.intervalMinutes)
        defaults.set(refreshOnLaunch, forKey: Keys.refreshOnLaunch)
        defaults.set(refreshOnMenuOpen, forKey: Keys.refreshOnMenuOpen)
    }
}

// MARK: - Fetch error / provider state

enum CodingQuotaFetchError: Equatable {
    /// 스냅샷 파일이 없거나 읽기/디코딩 실패 — Dust 연동 자체가 끊어진 상태.
    case snapshotUnavailable
    /// Dust가 파일을 갱신하지 않고 있음(프로세스 중단 추정).
    case dustNotRunning
    /// 스냅샷은 있으나 해당 Provider의 표시 가능한 데이터가 없음.
    case providerDataMissing

    var localizedText: String {
        switch self {
        case .snapshotUnavailable: "쿼터 스냅샷 파일을 읽지 못했습니다"
        case .dustNotRunning: "Dust 수집기가 갱신을 멈췄습니다"
        case .providerDataMissing: "Provider 데이터 수집에 실패했습니다"
        }
    }
}

/// Provider 하나의 표시 상태. 조회 실패 시에도 마지막 성공 데이터(quota)는 유지한다.
struct CodingQuotaProviderState: Equatable {
    let provider: CodingProvider
    var quota: MenubarToolQuota?
    var lastSuccessAt: Date?
    var lastError: CodingQuotaFetchError?
    var isLoading: Bool = false

    static func initial(_ provider: CodingProvider) -> CodingQuotaProviderState {
        CodingQuotaProviderState(provider: provider, quota: nil, lastSuccessAt: nil,
                                 lastError: nil, isLoading: true)
    }

    func age(now: Date = Date()) -> TimeInterval? {
        lastSuccessAt.map { now.timeIntervalSince($0) }
    }

    func status(policy: CodingQuotaFreshnessPolicy, now: Date = Date()) -> CodingQuotaDataStatus {
        if isLoading { return .loading }
        if lastError != nil { return .error }
        guard quota?.hasDisplayableData == true else { return .unknown }
        return policy.status(age: age(now: now))
    }
}

// MARK: - Refresh outcome

/// 전체 새로고침 1회의 Provider별 부분 성공/실패 결과.
struct CodingQuotaRefreshOutcome: Equatable {
    let succeeded: [CodingProvider]
    let failed: [CodingProvider]
    let finishedAt: Date

    var summaryText: String {
        if failed.isEmpty { return "갱신 완료 · 성공 \(succeeded.count)" }
        if succeeded.isEmpty { return "전체 조회 실패" }
        return "일부 Provider 조회 실패 · 성공 \(succeeded.count) · 실패 \(failed.count)"
    }
}
