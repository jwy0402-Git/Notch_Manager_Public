import Foundation

// MARK: - Phase 5 · 값을 제공하지 못하는 Provider (Null Object)

/// "이 조회는 성립하지 않는다"를 값으로 표현한다.
///
/// # 왜 nil 대신 이것인가
/// `ContextProviders`가 옵셔널 필드를 가지면 모든 호출 지점이
/// `guard let clipboard = providers.clipboard else { ... }`로 오염된다.
/// 그 분기는 대부분 "조용히 건너뛴다"로 끝나고, 결국 **왜 값이 비었는지**가
/// 로그에도 UI에도 남지 않는다.
///
/// Null Object는 호출을 받아 `ProviderError`를 던진다. 호출 지점은 분기 없이 그대로 쓰고,
/// 실패 이유는 오류 분류에 명시된다.
///
/// # 왜 오류를 주입받는가
/// 같은 Null Object가 두 가지 사실을 표현해야 한다.
///
/// - 구현체가 아직 없다 → `.unavailable` (기본값)
/// - Edition 정책이 닫았다 → `.editionRestricted` (`restricted(by:)`)
///
/// 두 사실에 각각 별도 타입을 만들면 Provider 6종 × 2 = 12개 타입이 되고,
/// 새 분류가 생길 때마다 6개가 더 늘어난다. 오류를 값으로 받으면 타입은 6개로 유지된다.

// MARK: - Clipboard

struct UnavailableClipboardProvider: ClipboardProvider {

    static let capabilityName = "clipboard"

    let error: ProviderError

    init(error: ProviderError? = nil) {
        self.error = error ?? .unavailable(capability: Self.capabilityName)
    }

    /// Edition 정책이 막은 상태.
    static func restricted(by edition: Edition) -> UnavailableClipboardProvider {
        UnavailableClipboardProvider(
            error: .editionRestricted(capability: capabilityName, edition: edition)
        )
    }

    func text() async throws -> String? {
        throw error
    }
}

// MARK: - Selection

struct UnavailableSelectionProvider: SelectionProvider {

    static let capabilityName = "selection"

    let error: ProviderError

    init(error: ProviderError? = nil) {
        self.error = error ?? .unavailable(capability: Self.capabilityName)
    }

    static func restricted(by edition: Edition) -> UnavailableSelectionProvider {
        UnavailableSelectionProvider(
            error: .editionRestricted(capability: capabilityName, edition: edition)
        )
    }

    func selectedText() async throws -> String? {
        throw error
    }
}

// MARK: - Screenshot

struct UnavailableScreenshotProvider: ScreenshotProvider {

    static let capabilityName = "screenshot"

    let error: ProviderError

    init(error: ProviderError? = nil) {
        self.error = error ?? .unavailable(capability: Self.capabilityName)
    }

    static func restricted(by edition: Edition) -> UnavailableScreenshotProvider {
        UnavailableScreenshotProvider(
            error: .editionRestricted(capability: capabilityName, edition: edition)
        )
    }

    func latestCapture() async throws -> CaptureReference? {
        throw error
    }

    /// ID 조회도 `nil`로 삼키지 않는다. "그 캡처가 없다"와 "조회할 수 없다"는 다른 사실이다.
    func capture(id: String) async throws -> CaptureReference? {
        throw error
    }
}

// MARK: - Repository

struct UnavailableRepositoryProvider: RepositoryProvider {

    static let capabilityName = "repository"

    let error: ProviderError

    init(error: ProviderError? = nil) {
        self.error = error ?? .unavailable(capability: Self.capabilityName)
    }

    static func restricted(by edition: Edition) -> UnavailableRepositoryProvider {
        UnavailableRepositoryProvider(
            error: .editionRestricted(capability: capabilityName, edition: edition)
        )
    }

    func current() async throws -> RepositoryContext? {
        throw error
    }
}

// MARK: - Workspace

struct UnavailableWorkspaceProvider: WorkspaceProvider {

    static let capabilityName = "workspace"
    static let topologyCapabilityName = "workspace.displayTopology"

    let error: ProviderError
    /// 토폴로지 조회는 하위 capability 이름을 갖는다. 분류는 `error`와 동일하다.
    let topologyError: ProviderError

    init(error: ProviderError? = nil) {
        let base = error ?? .unavailable(capability: Self.capabilityName)
        self.error = base
        self.topologyError = base.withCapability(Self.topologyCapabilityName)
    }

    static func restricted(by edition: Edition) -> UnavailableWorkspaceProvider {
        UnavailableWorkspaceProvider(
            error: .editionRestricted(capability: capabilityName, edition: edition)
        )
    }

    func currentWorkspace() async throws -> WorkspaceReference? {
        throw error
    }

    func savedWorkspaces() async throws -> [WorkspaceReference] {
        throw error
    }

    func latestSnapshot() async throws -> WorkspaceReference? {
        throw error
    }

    /// 빈 배열을 돌려주지 않는다. "모니터가 없다"와 "조회할 수 없다"가 구별되어야 한다.
    func displayTopology() async throws -> DisplayTopologySummary {
        throw topologyError
    }
}
