import Foundation

// MARK: - Phase 5 · Provider Mock

/// Provider Protocol의 테스트 대역.
///
/// # 왜 별도 파일로 두는가
/// Task 1(PromptTemplate)·3(ToolRegistry)·4(Read Tool)·5(Capture)·7(AgentCLI)·8(Push Workflow)이
/// 모두 같은 Provider를 대체해야 한다. Task마다 mock을 새로 만들면 여섯 벌의
/// 미묘하게 다른 대역이 생기고, "왜 이 테스트에서만 통과하나"를 추적할 지점이 늘어난다.
///
/// 이 파일은 Provider가 늘어날 때 함께 자라는 단일 대역 모음이다.

// MARK: - 호출 기록

/// Provider 호출 순서와 횟수를 기록한다.
///
/// # 왜 필요한가
/// "PromptTemplate은 필요한 토큰의 Provider만 조회한다"는 요구는 반환값으로 검증할 수 없다.
/// `{date}`만 있는 템플릿을 렌더링할 때 Accessibility 왕복이 필요한
/// `SelectionProvider`까지 부르면 렌더가 눈에 띄게 느려지는데, 결과 문자열은 똑같다.
/// 호출 자체를 관찰해야 그 회귀를 잡을 수 있다.
final class ProviderCallLog: @unchecked Sendable {

    private let lock = NSLock()
    private var entries: [String] = []

    init() {}

    func record(_ name: String) {
        lock.lock()
        entries.append(name)
        lock.unlock()
    }

    /// 기록된 호출 이름을 순서대로.
    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    var isEmpty: Bool { calls.isEmpty }

    func count(of name: String) -> Int {
        calls.filter { $0 == name }.count
    }

    func contains(_ name: String) -> Bool {
        calls.contains(name)
    }
}

// MARK: - Mock Provider

struct MockClipboardProvider: ClipboardProvider {
    let outcome: Result<String?, ProviderError>
    let log: ProviderCallLog?

    init(text: String?, log: ProviderCallLog? = nil) {
        self.outcome = .success(text)
        self.log = log
    }

    init(error: ProviderError, log: ProviderCallLog? = nil) {
        self.outcome = .failure(error)
        self.log = log
    }

    func text() async throws -> String? {
        log?.record("clipboard.text")
        return try outcome.get()
    }
}

struct MockSelectionProvider: SelectionProvider {
    let outcome: Result<String?, ProviderError>
    let log: ProviderCallLog?

    init(text: String?, log: ProviderCallLog? = nil) {
        self.outcome = .success(text)
        self.log = log
    }

    init(error: ProviderError, log: ProviderCallLog? = nil) {
        self.outcome = .failure(error)
        self.log = log
    }

    func selectedText() async throws -> String? {
        log?.record("selection.selectedText")
        return try outcome.get()
    }
}

struct MockScreenshotProvider: ScreenshotProvider {
    let outcome: Result<CaptureReference?, ProviderError>
    /// `capture(id:)`가 찾을 수 있는 캡처 집합.
    let byID: [String: CaptureReference]
    let log: ProviderCallLog?

    init(
        latest: CaptureReference?,
        byID: [String: CaptureReference] = [:],
        log: ProviderCallLog? = nil
    ) {
        self.outcome = .success(latest)
        self.byID = byID
        self.log = log
    }

    init(error: ProviderError, log: ProviderCallLog? = nil) {
        self.outcome = .failure(error)
        self.byID = [:]
        self.log = log
    }

    func latestCapture() async throws -> CaptureReference? {
        log?.record("screenshot.latestCapture")
        return try outcome.get()
    }

    func capture(id: String) async throws -> CaptureReference? {
        log?.record("screenshot.capture(\(id))")
        if case .failure(let error) = outcome { throw error }
        return byID[id]
    }
}

struct MockRepositoryProvider: RepositoryProvider {
    let outcome: Result<RepositoryContext?, ProviderError>
    let log: ProviderCallLog?

    init(context: RepositoryContext?, log: ProviderCallLog? = nil) {
        self.outcome = .success(context)
        self.log = log
    }

    init(error: ProviderError, log: ProviderCallLog? = nil) {
        self.outcome = .failure(error)
        self.log = log
    }

    func current() async throws -> RepositoryContext? {
        log?.record("repository.current")
        return try outcome.get()
    }
}

struct MockWorkspaceProvider: WorkspaceProvider {
    let current: WorkspaceReference?
    let saved: [WorkspaceReference]
    let latest: WorkspaceReference?
    let topology: DisplayTopologySummary
    let error: ProviderError?
    let log: ProviderCallLog?

    init(
        current: WorkspaceReference? = nil,
        saved: [WorkspaceReference] = [],
        latest: WorkspaceReference? = nil,
        topology: DisplayTopologySummary = .empty,
        log: ProviderCallLog? = nil
    ) {
        self.current = current
        self.saved = saved
        self.latest = latest
        self.topology = topology
        self.error = nil
        self.log = log
    }

    init(error: ProviderError, log: ProviderCallLog? = nil) {
        self.current = nil
        self.saved = []
        self.latest = nil
        self.topology = .empty
        self.error = error
        self.log = log
    }

    func currentWorkspace() async throws -> WorkspaceReference? {
        log?.record("workspace.currentWorkspace")
        if let error { throw error }
        return current
    }

    func savedWorkspaces() async throws -> [WorkspaceReference] {
        log?.record("workspace.savedWorkspaces")
        if let error { throw error }
        return saved
    }

    func latestSnapshot() async throws -> WorkspaceReference? {
        log?.record("workspace.latestSnapshot")
        if let error { throw error }
        return latest
    }

    func displayTopology() async throws -> DisplayTopologySummary {
        log?.record("workspace.displayTopology")
        if let error { throw error }
        return topology
    }
}

// MARK: - 픽스처

/// 테스트에서 반복되는 값을 한 곳에 모은다.
enum ProviderFixture {

    /// 결정론적 기준 시각. 2026-07-31 09:00:00 UTC.
    static let referenceDate = Date(timeIntervalSince1970: 1_785_488_400)

    static let dateProvider = FixedDateProvider(referenceDate)

    static func capture(
        id: String = "cap-1",
        path: String = "/tmp/notch-test/cap-1.png",
        annotations: [CaptureAnnotation] = [],
        bundleID: String? = "com.example.App",
        capturedAt: Date = referenceDate
    ) -> CaptureReference {
        CaptureReference(
            id: id,
            imagePath: URL(fileURLWithPath: path),
            annotations: annotations,
            sourceBundleID: bundleID,
            capturedAt: capturedAt
        )
    }

    static func annotation(_ text: String, x: Double, y: Double) -> CaptureAnnotation {
        CaptureAnnotation(text: text, normalizedX: x, normalizedY: y)
    }

    static func workspace(
        id: String = "ws-1",
        title: String? = "테스트 워크스페이스",
        capturedAt: Date = referenceDate,
        itemCount: Int = 3
    ) -> WorkspaceReference {
        WorkspaceReference(id: id, title: title, capturedAt: capturedAt, itemCount: itemCount)
    }

    static let repository = RepositoryContext(
        repoPath: "/Users/dev/Projects/Notch_Manager",
        branch: "feat/agent-interop",
        worktreeID: "wt-42",
        worktreePath: "/Users/dev/Projects/.worktrees/agent-interop"
    )

    static let topology = DisplayTopologySummary(displays: [
        .init(identifier: "built-in", widthPoints: 1512, heightPoints: 982, scale: 2.0, isMain: true),
        .init(identifier: "external-1", widthPoints: 2560, heightPoints: 1440, scale: 1.0, isMain: false)
    ])

    /// 모든 Provider가 값을 돌려주는 완전한 묶음.
    static func fullyStubbed(log: ProviderCallLog? = nil) -> ContextProviders {
        ContextProviders(
            clipboard: MockClipboardProvider(text: "클립보드 내용", log: log),
            selection: MockSelectionProvider(text: "선택된 텍스트", log: log),
            screenshot: MockScreenshotProvider(latest: capture(), log: log),
            date: dateProvider,
            repository: MockRepositoryProvider(context: repository, log: log),
            workspace: MockWorkspaceProvider(
                current: workspace(id: "ws-current"),
                saved: [workspace(id: "ws-1"), workspace(id: "ws-2")],
                latest: workspace(id: "ws-2"),
                topology: topology,
                log: log
            )
        )
    }
}
