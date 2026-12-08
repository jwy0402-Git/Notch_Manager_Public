import AppKit
import ApplicationServices

// MARK: - 경계 프로토콜
//
// RestoreViewModel은 복원 UI의 상태 기계다. 감사(2026-07-30) 기준 커버리지
// 0.00%였는데, 그 이유는 이 타입이 하는 일이 어려워서가 아니라 생성하는 순간
// SnapshotManager, DisplayPreparation, DisplayWakeService, DisplayPreparationEngine,
// AXIsProcessTrusted, UserDefaults에 동시에 닿기 때문이었다.
//
// 여기서 검증하려는 것은 화면도 파일도 아니고 **상태 전이**다.
//   - 권한이 없을 때 복원을 시작하지 않고 진단 리포트를 채우는가
//   - 준비 단계 결과에 따라 실행으로 갈지 미리보기로 되돌아갈지
//   - 화면 구성이 바뀌었을 때 계획을 다시 만들되 사용자의 선택 해제를 보존하는가
//   - 저장·삭제·별칭 실패가 사용자에게 보이는 오류로 남는가
//
// 그것이 틀리면 사용자가 선택 해제한 창이 복원되거나, 권한이 없는데 복원이
// 시작되거나, 실패가 조용히 삼켜진다.

// MARK: 스냅샷 저장소

protocol SnapshotStoring {
    func listSavedSnapshots() -> [URL]
    func load(from url: URL) throws -> WorkspaceSnapshot
    func save(_ snapshot: WorkspaceSnapshot) throws
    func captureCurrentWorkspace(title: String?, tags: [String]) -> WorkspaceSnapshot
    func updateMetadata(for url: URL, title: String?, tags: [String]) throws -> WorkspaceSnapshot
    func delete(_ url: URL) throws
    func loadAliases(forSnapshotURL url: URL) -> [String: String]
    func saveAliases(_ aliases: [String: String], forSnapshotURL url: URL) throws
    func deleteAliases(forSnapshotURL url: URL)
    func makeProfile(from snapshot: WorkspaceSnapshot, name: String) -> WorkspaceProfile
}

extension SnapshotManager: SnapshotStoring {}

// MARK: 토폴로지 평가

protocol TopologyEvaluating {
    func evaluate(profile: WorkspaceProfile) -> TopologyValidationResult
    func observeDisplayChanges(handler: @escaping () -> Void) -> NSObjectProtocol
}

struct SystemTopologyEvaluator: TopologyEvaluating {
    func evaluate(profile: WorkspaceProfile) -> TopologyValidationResult {
        DisplayPreparation.evaluate(profile: profile)
    }

    func observeDisplayChanges(handler: @escaping () -> Void) -> NSObjectProtocol {
        DisplayPreparation.observeDisplayChanges(handler: handler)
    }
}

// MARK: 디스플레이 깨우기

protocol DisplayWaking {
    func inactiveDisplayIDs() -> [CGDirectDisplayID]
    func fetchOnlineIDs() -> [CGDirectDisplayID]
    func hasInactiveMatchFor(required: [DisplaySignature]) -> Bool
    func wakeMatchingDisplays(required: [DisplaySignature]) -> [CGDirectDisplayID]
    func waitForDisplayToActivate(rawID: CGDirectDisplayID, timeout: TimeInterval) async -> Bool
}

struct SystemDisplayWaker: DisplayWaking {
    func inactiveDisplayIDs() -> [CGDirectDisplayID] { DisplayWakeService.inactiveDisplayIDs() }
    func fetchOnlineIDs() -> [CGDirectDisplayID] { DisplayWakeService.fetchOnlineIDs() }

    func hasInactiveMatchFor(required: [DisplaySignature]) -> Bool {
        DisplayWakeService.hasInactiveMatchFor(required: required)
    }

    func wakeMatchingDisplays(required: [DisplaySignature]) -> [CGDirectDisplayID] {
        DisplayWakeService.wakeMatchingDisplays(required: required)
    }

    func waitForDisplayToActivate(rawID: CGDirectDisplayID, timeout: TimeInterval) async -> Bool {
        await DisplayWakeService.waitForDisplayToActivate(rawID: rawID, timeout: timeout)
    }
}

// MARK: 디스플레이 준비

protocol DisplayPreparing {
    func prepare(
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> DisplayReadinessResult
}

struct SystemDisplayPreparer: DisplayPreparing {
    func prepare(
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> DisplayReadinessResult {
        await DisplayPreparationEngine.prepare(
            profile: profile, policy: policy, progressHandler: progressHandler
        )
    }
}

// MARK: 손쉬운 사용 권한

/// 권한 상태는 **캐시하지 않는다**. 사용자가 시스템 설정에서 언제든 바꿀 수 있고,
/// 캐시된 값으로 복원을 시작하면 절반쯤 진행된 뒤에야 실패한다.
protocol AccessibilityChecking {
    func isTrusted() -> Bool
    /// 시스템이 손쉬운 사용 항목을 다시 제시하도록 유도한다.
    func requestPermission()
}

struct SystemAccessibilityChecker: AccessibilityChecking {
    func isTrusted() -> Bool { AXIsProcessTrusted() }

    func requestPermission() {
        WindowPositioningService.shared.requestAccessibilityPermission()
    }
}

// MARK: - 복원 UI 환경

/// RestoreViewModel이 바깥 세계에 닿는 지점 전부.
struct RestoreViewModelEnvironment {

    let snapshots: SnapshotStoring
    let topology: TopologyEvaluating
    let displays: DisplayWaking
    let preparation: DisplayPreparing
    let accessibility: AccessibilityChecking
    let defaults: UserDefaults
    /// RestoreEngine.execute에 넘길 환경. 여기서 만들어 두면 nonisolated async
    /// 경계를 넘길 때 main actor 격리 문제가 생기지 않는다.
    let restore: RestoreEnvironment

    init(snapshots: SnapshotStoring = SnapshotManager.shared,
         topology: TopologyEvaluating = SystemTopologyEvaluator(),
         displays: DisplayWaking = SystemDisplayWaker(),
         preparation: DisplayPreparing = SystemDisplayPreparer(),
         accessibility: AccessibilityChecking = SystemAccessibilityChecker(),
         defaults: UserDefaults = .standard,
         restore: RestoreEnvironment = .system) {
        self.snapshots = snapshots
        self.topology = topology
        self.displays = displays
        self.preparation = preparation
        self.accessibility = accessibility
        self.defaults = defaults
        self.restore = restore
    }

    static var system: RestoreViewModelEnvironment { RestoreViewModelEnvironment() }
}
