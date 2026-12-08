import Foundation

// MARK: - Phase 5 · AgentContext

/// Agent Interop 계층이 주고받는 **단일 주입 단위**.
///
/// # 왜 ContextProviders만으로 부족한가
/// `ContextProviders`는 "값을 어디서 얻는가"만 안다. 그런데 상위 계층이 필요한 것은
/// 하나 더 있다. **어떤 형상에서 실행 중인지에 따라 이미 닫혀 있는 Provider**다.
///
/// 이 두 가지를 따로 넘기면 호출 지점마다 다음이 반복된다.
///
/// ```swift
/// let gated = capabilities.gated(providers)   // 빠뜨리면? Public 빌드에서 막혀야 할 값이 샌다
/// ```
///
/// 게이팅을 잊는 것은 컴파일 오류가 아니다. 조용히 Personal 동작이 되고, 테스트도
/// 통과한다. 그래서 게이팅을 **생성 시점에 강제**한다. `AgentContext`를 만드는 순간
/// 이미 게이팅이 끝나 있으므로, 상위 계층에는 잊을 기회 자체가 없다.
///
/// # PromptTemplate는 Provider를 개별로 받지 않는다
/// Task 1의 렌더러가 `ClipboardProvider`·`DateProvider`·`RepositoryProvider`를 각각
/// 인자로 받으면, 토큰이 하나 늘 때마다 생성자 시그니처가 바뀌고 모든 호출 지점이 깨진다.
/// 토큰 레지스트리는 확장을 전제로 하므로 이 비용은 반드시 발생한다.
/// 컨텍스트 하나만 넘기면 확장이 레지스트리 안에서 끝난다.
///
/// # Capability를 노출하지만, 상위 계층은 그것을 묻지 않는다
/// `capabilities`는 ToolRegistry(Task 3)·MCP(Task 4)처럼 **도구 목록 자체를 형상에 따라
/// 다르게 광고해야 하는** 계층을 위해 남겨 둔다.
/// Prompt 계층은 이것을 읽지 않는다. 읽는 순간 Edition 판정이 두 곳으로 갈라진다.
/// 이 규약은 `AgentInteropArchitectureGuardTests`가 소스 수준에서 강제한다.
struct AgentContext: Sendable {

    /// 이 컨텍스트가 대표하는 형상.
    let capabilities: EditionCapabilities

    /// **이미 게이팅된** Provider 묶음. 원본이 아니다.
    let providers: ContextProviders

    /// 형상과 Provider를 묶는다. 게이팅은 여기서 한 번 적용된다.
    ///
    /// 게이팅은 멱등이므로(이미 Null Object인 것을 다시 바꿔도 결과가 같다)
    /// 게이팅된 묶음을 다시 넣어도 안전하다.
    init(capabilities: EditionCapabilities, providers: ContextProviders) {
        self.capabilities = capabilities
        self.providers = capabilities.gated(providers)
    }

    var edition: Edition { capabilities.edition }

    // MARK: Provider 접근

    var clipboard: any ClipboardProvider { providers.clipboard }
    var selection: any SelectionProvider { providers.selection }
    var screenshot: any ScreenshotProvider { providers.screenshot }
    var date: any DateProvider { providers.date }
    var repository: any RepositoryProvider { providers.repository }
    var workspace: any WorkspaceProvider { providers.workspace }

    /// 이 컨텍스트가 보는 현재 시각.
    ///
    /// `Date()`를 직접 부르는 코드를 이 계층에서 없애기 위한 유일한 창구다.
    var now: Date { providers.date.now }

    // MARK: 생성

    /// 이 빌드의 형상으로 컨텍스트를 만든다. 프로덕션 경로의 기본 생성자.
    static func current(providers: ContextProviders) -> AgentContext {
        AgentContext(capabilities: .current, providers: providers)
    }

    /// Public 형상으로 강제한다. 형상별 동작을 검증할 때 쓴다.
    static func publicEdition(providers: ContextProviders) -> AgentContext {
        AgentContext(capabilities: .publicEdition, providers: providers)
    }

    /// Personal 형상으로 강제한다.
    static func personalEdition(providers: ContextProviders) -> AgentContext {
        AgentContext(capabilities: .personalEdition, providers: providers)
    }

    /// 아무 Provider도 값을 주지 못하는 컨텍스트. `DateProvider`만 동작한다.
    ///
    /// 결측 정책을 검증할 때의 출발점이다. 형상은 Personal로 둔다 —
    /// Edition 제한이 아니라 **구현체 부재**를 보고해야 하기 때문이다.
    /// Public으로 두면 `unavailable`과 `editionRestricted`가 섞여 원인이 흐려진다.
    static func allUnavailable(date: any DateProvider = SystemDateProvider()) -> AgentContext {
        AgentContext(
            capabilities: .personalEdition,
            providers: .allUnavailable(date: date)
        )
    }

    /// 일부 Provider만 교체한 새 컨텍스트. 형상은 유지되고 게이팅이 다시 적용된다.
    func replacingProviders(
        clipboard: (any ClipboardProvider)? = nil,
        selection: (any SelectionProvider)? = nil,
        screenshot: (any ScreenshotProvider)? = nil,
        date: (any DateProvider)? = nil,
        repository: (any RepositoryProvider)? = nil,
        workspace: (any WorkspaceProvider)? = nil
    ) -> AgentContext {
        AgentContext(
            capabilities: capabilities,
            providers: providers.replacing(
                clipboard: clipboard,
                selection: selection,
                screenshot: screenshot,
                date: date,
                repository: repository,
                workspace: workspace
            )
        )
    }

    /// Provider는 그대로 두고 형상만 바꾼다.
    ///
    /// 게이팅은 원본이 아니라 **현재 묶음**에 적용되므로, 한 번 닫힌 Provider가
    /// 형상을 넓혀도 되살아나지 않는다. 이는 의도된 성질이다 — 닫힌 것을 되살릴 수 있다면
    /// 게이팅이 우회 가능한 장치가 된다.
    func withCapabilities(_ capabilities: EditionCapabilities) -> AgentContext {
        AgentContext(capabilities: capabilities, providers: providers)
    }
}
