import Foundation

// MARK: - Task 1 · 렌더 1회 동안의 Provider 조회 범위

/// 한 번의 렌더 동안 Provider 조회를 **최대 1회로 묶는다.**
///
/// # 왜 필요한가
/// 서로 다른 토큰이 같은 Provider 호출을 공유한다.
/// `{branch}` · `{repo}` · `{worktree}` 는 모두 `RepositoryProvider.current()` 하나에서 나온다.
/// 토큰마다 Provider를 부르면 `"{repo}/{branch} ({worktree})"` 한 줄이 git 조회를 세 번 한다.
/// Accessibility 왕복이 필요한 `SelectionProvider`나 외부 프로세스를 띄우는 구현체에서는
/// 이 차이가 사용자에게 그대로 체감된다. 그런데 **렌더 결과는 똑같아서** 회귀를 눈치챌 수 없다.
///
/// # 왜 실패도 캐시하는가
/// 권한이 없어 실패한 조회를 토큰마다 다시 시도하면, 실패 경로가 오히려 성공 경로보다
/// 비싸진다. 게다가 첫 번째 토큰은 실패하고 두 번째는 성공하는 상황이 생기면
/// 같은 프롬프트 안에서 값이 어긋난다. 성공이든 실패든 **렌더 1회 = 사실 1개**로 고정한다.
///
/// # 왜 시각을 init에서 고정하는가
/// `SystemDateProvider.now`는 부를 때마다 다른 값이다. `{date} {time}`이 자정을 걸치면
/// 날짜와 시각이 서로 다른 날을 가리킬 수 있다. 렌더는 하나의 시점에 대한 스냅샷이어야 한다.
///
/// # 재진입에 대하여
/// 이 액터는 토큰을 **순차적으로** 해석하는 렌더러를 전제한다. 동시 해석을 도입하면
/// 같은 Provider에 대해 캐시 미스가 두 번 날 수 있다(정확성은 유지되지만 조회가 2회가 된다).
/// 그때는 `Task` 핸들 자체를 캐시하는 방식으로 바꿔야 한다.
actor PromptResolutionScope {

    /// 값의 출처. Provider 접근은 이 컨텍스트를 통해서만 이뤄진다.
    private let context: AgentContext

    /// 이 렌더가 기준으로 삼는 시각. 렌더 내내 변하지 않는다.
    let now: Date

    private var clipboardCache: Result<String?, Error>?
    private var selectionCache: Result<String?, Error>?
    private var captureCache: Result<CaptureReference?, Error>?
    private var repositoryCache: Result<RepositoryContext?, Error>?
    private var currentWorkspaceCache: Result<WorkspaceReference?, Error>?
    private var latestSnapshotCache: Result<WorkspaceReference?, Error>?
    private var topologyCache: Result<DisplayTopologySummary, Error>?

    init(context: AgentContext) {
        self.context = context
        self.now = context.now
    }

    // MARK: 조회

    func clipboardText() async throws -> String? {
        if let cached = clipboardCache { return try cached.get() }
        do {
            let value = try await context.clipboard.text()
            clipboardCache = .success(value)
            return value
        } catch {
            clipboardCache = .failure(error)
            throw error
        }
    }

    func selectedText() async throws -> String? {
        if let cached = selectionCache { return try cached.get() }
        do {
            let value = try await context.selection.selectedText()
            selectionCache = .success(value)
            return value
        } catch {
            selectionCache = .failure(error)
            throw error
        }
    }

    func latestCapture() async throws -> CaptureReference? {
        if let cached = captureCache { return try cached.get() }
        do {
            let value = try await context.screenshot.latestCapture()
            captureCache = .success(value)
            return value
        } catch {
            captureCache = .failure(error)
            throw error
        }
    }

    func repositoryContext() async throws -> RepositoryContext? {
        if let cached = repositoryCache { return try cached.get() }
        do {
            let value = try await context.repository.current()
            repositoryCache = .success(value)
            return value
        } catch {
            repositoryCache = .failure(error)
            throw error
        }
    }

    func currentWorkspace() async throws -> WorkspaceReference? {
        if let cached = currentWorkspaceCache { return try cached.get() }
        do {
            let value = try await context.workspace.currentWorkspace()
            currentWorkspaceCache = .success(value)
            return value
        } catch {
            currentWorkspaceCache = .failure(error)
            throw error
        }
    }

    func latestSnapshot() async throws -> WorkspaceReference? {
        if let cached = latestSnapshotCache { return try cached.get() }
        do {
            let value = try await context.workspace.latestSnapshot()
            latestSnapshotCache = .success(value)
            return value
        } catch {
            latestSnapshotCache = .failure(error)
            throw error
        }
    }

    func displayTopology() async throws -> DisplayTopologySummary {
        if let cached = topologyCache { return try cached.get() }
        do {
            let value = try await context.workspace.displayTopology()
            topologyCache = .success(value)
            return value
        } catch {
            topologyCache = .failure(error)
            throw error
        }
    }
}
