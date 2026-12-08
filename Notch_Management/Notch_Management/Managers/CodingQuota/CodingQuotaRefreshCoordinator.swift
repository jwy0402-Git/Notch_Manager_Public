import Foundation
import Combine

// MARK: - CodingQuotaRefreshCoordinator
//
// Coding Quota의 데이터 갱신 전담. 화면 상단의 "전체 새로고침" 하나로 모든 Provider를
// 동시에 평가하고(부분 성공 허용), 자동 업데이트 타이머와 설정을 관리한다.
// 데이터 출처는 Dust(Electron)가 기록하는 ~/.dust/usage/menubar-quota.json 하나이며,
// Provider별 성공/실패 판정은 CodingQuotaSnapshotEvaluator가 수행한다.

@MainActor
final class CodingQuotaRefreshCoordinator: ObservableObject {

    enum RefreshTrigger {
        case launch
        case timer
        case menuOpen
        case manual
    }

    @Published private(set) var providerStates: [CodingProvider: CodingQuotaProviderState]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastOutcome: CodingQuotaRefreshOutcome?
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var nextRefreshAt: Date?
    @Published private(set) var settings: CodingQuotaRefreshSettings
    @Published private(set) var snapshot: MenubarQuotaSnapshot?

    private let snapshotURL: URL
    private let defaults: UserDefaults
    private var refreshTimer: Timer?
    private var defaultsObserver: NSObjectProtocol?

    init(snapshotURL: URL = CodingQuotaStatusManager.defaultSnapshotURL,
         defaults: UserDefaults = .standard) {
        self.snapshotURL = snapshotURL
        self.defaults = defaults
        self.settings = .load(from: defaults)
        self.providerStates = Dictionary(uniqueKeysWithValues:
            CodingProvider.allCases.map { ($0, .initial($0)) })
    }

    var freshnessPolicy: CodingQuotaFreshnessPolicy {
        CodingQuotaFreshnessPolicy(settings: settings)
    }

    func state(for provider: CodingProvider) -> CodingQuotaProviderState {
        providerStates[provider] ?? .initial(provider)
    }

    // MARK: Lifecycle

    func start() {
        observeSettingsChanges()
        if settings.refreshOnLaunch {
            refresh(trigger: .launch)
        } else {
            refresh(trigger: .timer) // 최초 1회는 화면 구성을 위해 읽되, 이후는 정책을 따른다.
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        nextRefreshAt = nil
        if let observer = defaultsObserver {
            NotificationCenter.default.removeObserver(observer)
            defaultsObserver = nil
        }
    }

    func menuOpened() {
        guard settings.refreshOnMenuOpen else { return }
        refresh(trigger: .menuOpen)
    }

    // MARK: Refresh

    /// 전체 새로고침. 진행 중이면 중복 실행하지 않는다.
    /// 데이터 출처가 로컬 스냅샷 파일 하나라 읽기는 즉시 끝난다(원격 조회 없음).
    func refresh(trigger: RefreshTrigger) {
        guard !isRefreshing else { return }
        isRefreshing = true
        apply(snapshot: Self.loadSnapshot(from: snapshotURL))
    }

    private func apply(snapshot loaded: MenubarQuotaSnapshot?) {
        let result = CodingQuotaSnapshotEvaluator.evaluate(
            snapshot: loaded,
            previous: providerStates
        )
        snapshot = loaded
        providerStates = result.states
        lastOutcome = result.outcome
        lastCheckedAt = result.outcome.finishedAt
        isRefreshing = false
        scheduleNextRefresh()
    }

    nonisolated static func loadSnapshot(from url: URL) -> MenubarQuotaSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MenubarQuotaSnapshot.self, from: data)
    }

    // MARK: Auto-update timer

    private func scheduleNextRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard let interval = settings.effectiveIntervalSeconds else {
            nextRefreshAt = nil
            return
        }
        nextRefreshAt = Date().addingTimeInterval(interval)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh(trigger: .timer) }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func observeSettingsChanges() {
        guard defaultsObserver == nil else { return }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadSettingsIfChanged() }
        }
    }

    private func reloadSettingsIfChanged() {
        let reloaded = CodingQuotaRefreshSettings.load(from: defaults)
        guard reloaded != settings else { return }
        settings = reloaded
        scheduleNextRefresh()
    }
}
