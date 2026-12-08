import Foundation

// MARK: - Phase 5 · Core Provider Layer

/// Agent Interop 계층이 외부 세계를 만나는 **유일한 경계**.
///
/// # 왜 필요한가
/// PromptTemplate·ToolRegistry·MCPServer·AgentCLI가 각자 `NSPasteboard`,
/// `AXUIElement`, `SCShareableContent`를 직접 부르면 세 가지가 동시에 깨진다.
///
/// 1. 순수 Unit Test가 불가능해진다. 클립보드를 읽는 코드를 테스트하려면
///    실제 클립보드를 오염시켜야 하고, 화면 캡처를 테스트하려면 권한 대화상자를 만난다.
/// 2. Public/Personal Edition 분기가 호출 지점마다 흩어진다.
/// 3. 같은 값(예: 현재 브랜치)을 얻는 방법이 파일마다 달라진다.
///
/// 그래서 값 조회는 전부 Protocol 뒤로 보낸다. 구현체는 Edition 또는 Platform Layer가
/// 제공하고, Core는 인터페이스만 안다 (Dependency Inversion).
///
/// # 규약
/// - 조회 성공 + 내용 없음 → `nil` 반환. 오류가 아니다(빈 클립보드는 정상 상태다).
/// - 권한 없음 / 구현체 없음 / 실제 실패 → `throw`. 삼키지 않는다.
///   실패 분류는 `ProviderError`(별도 파일)가 정의한다.
/// - 어떤 Provider도 사용자에게 대화상자를 띄우지 않는다. 권한 요청은 UI 계층의 책임이다.

// MARK: - Provider Protocols

/// 클립보드 텍스트 조회.
protocol ClipboardProvider: Sendable {
    /// 클립보드의 평문 텍스트. 비어 있거나 텍스트가 아니면 `nil`.
    func text() async throws -> String?
}

/// 최전면 앱의 선택 텍스트 조회.
protocol SelectionProvider: Sendable {
    /// 현재 선택된 텍스트. 선택이 없으면 `nil`.
    ///
    /// 구현체는 Accessibility 왕복이 필요하므로 느릴 수 있다. 호출 측은
    /// 이 값을 필요할 때만(lazy) 조회해야 한다.
    func selectedText() async throws -> String?
}

/// 캡처 아티팩트 조회.
protocol ScreenshotProvider: Sendable {
    /// 가장 최근 캡처. 하나도 없으면 `nil`.
    func latestCapture() async throws -> CaptureReference?

    /// ID로 특정 캡처를 찾는다. 없으면 `nil`.
    func capture(id: String) async throws -> CaptureReference?
}

/// 현재 시각 조회.
///
/// # 왜 이런 것까지 Protocol인가
/// `{date}` 토큰을 렌더링하는 테스트가 `Date()`를 쓰면 검증할 값이 매 실행마다 달라진다.
/// 시간을 주입 가능하게 만드는 것이 이 Layer에서 가장 값싼 결정론 확보 수단이다.
protocol DateProvider: Sendable {
    var now: Date { get }
}

/// 리포지터리/worktree 컨텍스트 조회.
///
/// Public Edition에서는 구현체가 없어 `ProviderError.unavailable`을 던진다.
/// Personal Edition에서 `AgentCLI`(Orca 등) 또는 파일 기반 구현체가 주입된다.
protocol RepositoryProvider: Sendable {
    /// 현재 활성 리포지터리 컨텍스트. 판별할 수 없으면 `nil`.
    func current() async throws -> RepositoryContext?
}

/// 워크스페이스/스냅샷/디스플레이 상태 조회.
///
/// **읽기 전용이다.** 저장·복원 같은 상태 변경은 이 Protocol에 넣지 않는다.
/// `SnapshotManager`/`RestoreEngine`의 책임을 침범하지 않기 위한 경계이며,
/// 쓰기 도구는 Task 6에서 별도 Confirmation Gate와 함께 도입한다.
protocol WorkspaceProvider: Sendable {
    /// 현재 데스크톱 배치의 요약. 아직 산출할 수 없으면 `nil`.
    func currentWorkspace() async throws -> WorkspaceReference?

    /// 저장된 워크스페이스 목록. 최신순 정렬은 구현체 책임.
    func savedWorkspaces() async throws -> [WorkspaceReference]

    /// 가장 최근 저장된 스냅샷. 없으면 `nil`.
    func latestSnapshot() async throws -> WorkspaceReference?

    /// 현재 연결된 디스플레이 요약. 조회 실패 시 `throw`하며, 빈 배열을 꾸며내지 않는다.
    func displayTopology() async throws -> DisplayTopologySummary
}

// MARK: - ContextProviders

/// Provider 6종을 한 묶음으로 주입하는 컨테이너.
///
/// # 왜 개별 인자로 넘기지 않는가
/// PromptTemplate·ToolRegistry·Push Workflow가 모두 이 중 일부를 필요로 한다.
/// 생성자마다 4~6개 인자를 늘어놓으면 Provider가 하나 늘 때 모든 호출 지점이 깨진다.
/// 묶음으로 넘기면 확장이 한 곳에서 끝난다.
///
/// # 없는 Provider는 어떻게 표현하나
/// `nil`을 허용하지 않는다. 대신 `Unavailable*Provider`(Null Object)를 넣어
/// `ProviderError.unavailable`을 던지게 한다. 호출 지점마다 `if let`을 쓰지 않아도
/// 되고, "구현체가 없다"는 사실이 오류 타입으로 명시된다.
struct ContextProviders: Sendable {

    let clipboard: any ClipboardProvider
    let selection: any SelectionProvider
    let screenshot: any ScreenshotProvider
    let date: any DateProvider
    let repository: any RepositoryProvider
    let workspace: any WorkspaceProvider

    init(
        clipboard: any ClipboardProvider,
        selection: any SelectionProvider,
        screenshot: any ScreenshotProvider,
        date: any DateProvider,
        repository: any RepositoryProvider,
        workspace: any WorkspaceProvider
    ) {
        self.clipboard = clipboard
        self.selection = selection
        self.screenshot = screenshot
        self.date = date
        self.repository = repository
        self.workspace = workspace
    }

    /// 아무 구현체도 없는 기본 조합. `DateProvider`만 실제로 동작한다.
    ///
    /// Public Edition의 출발점이자 테스트의 기본값으로 쓴다. 필요한 Provider만
    /// `replacing(...)`으로 갈아끼우면 테스트가 관심 있는 축만 드러난다.
    static func allUnavailable(date: any DateProvider = SystemDateProvider()) -> ContextProviders {
        ContextProviders(
            clipboard: UnavailableClipboardProvider(),
            selection: UnavailableSelectionProvider(),
            screenshot: UnavailableScreenshotProvider(),
            date: date,
            repository: UnavailableRepositoryProvider(),
            workspace: UnavailableWorkspaceProvider()
        )
    }

    /// 일부 Provider만 교체한 새 묶음을 만든다.
    func replacing(
        clipboard: (any ClipboardProvider)? = nil,
        selection: (any SelectionProvider)? = nil,
        screenshot: (any ScreenshotProvider)? = nil,
        date: (any DateProvider)? = nil,
        repository: (any RepositoryProvider)? = nil,
        workspace: (any WorkspaceProvider)? = nil
    ) -> ContextProviders {
        ContextProviders(
            clipboard: clipboard ?? self.clipboard,
            selection: selection ?? self.selection,
            screenshot: screenshot ?? self.screenshot,
            date: date ?? self.date,
            repository: repository ?? self.repository,
            workspace: workspace ?? self.workspace
        )
    }
}
