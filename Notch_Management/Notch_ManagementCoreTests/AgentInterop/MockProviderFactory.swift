import Foundation

// MARK: - Phase 5 · AgentContext 팩토리

/// 테스트에 필요한 `AgentContext`를 **한 줄로** 만든다.
///
/// # 왜 필요한가
/// 컨텍스트 하나를 손으로 조립하면 다음이 필요하다.
///
/// ```swift
/// let providers = ContextProviders(
///     clipboard: MockClipboardProvider(text: "…"), selection: …, screenshot: …,
///     date: …, repository: …, workspace: …
/// )
/// let context = AgentContext(capabilities: .publicEdition, providers: providers)
/// ```
///
/// 여섯 줄이 테스트마다 반복되고, Provider가 하나 늘면 **모든 테스트가** 컴파일되지 않는다.
/// 게다가 각 테스트가 조금씩 다르게 조립하면 "왜 이 테스트에서만 통과하나"를 추적할 지점이 늘어난다.
///
/// 조립을 한 곳에 모으면 Provider 추가가 이 파일 안에서 끝난다.
///
/// # 세 가지 기본 형태
/// - `publicContext()` — Public 형상. Accessibility·리포지터리는 `editionRestricted`로 닫혀 있다.
/// - `personalContext()` — Personal 형상. 여섯 Provider 모두 값을 돌려준다.
/// - `unavailableContext()` — 구현체가 없는 상태. `DateProvider`만 동작한다.
///
/// 세부 조정은 `replacingProviders(...)`로 이어 붙인다.
///
/// ```swift
/// MockProviderFactory.personalContext().replacingProviders(
///     clipboard: MockClipboardProvider(error: .permissionDenied(capability: "clipboard"))
/// )
/// ```
enum MockProviderFactory {

    // MARK: 형상별 컨텍스트

    /// Public 형상 + 완전히 채워진 Provider.
    ///
    /// 게이팅 결과 `selection`·`repository`는 닫혀 있다. 이것이 Public 빌드의 실제 모습이다.
    static func publicContext(log: ProviderCallLog? = nil) -> AgentContext {
        AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed(log: log))
    }

    /// Personal 형상 + 완전히 채워진 Provider. 여섯 축 모두 값이 나온다.
    static func personalContext(log: ProviderCallLog? = nil) -> AgentContext {
        AgentContext.personalEdition(providers: ProviderFixture.fullyStubbed(log: log))
    }

    /// 구현체가 하나도 없는 컨텍스트. 모든 조회가 `unavailable`로 실패한다.
    ///
    /// 형상은 Personal이다 — Edition 제한이 아니라 **구현체 부재**를 관찰해야 하기 때문이다.
    static func unavailableContext(
        date: any DateProvider = ProviderFixture.dateProvider
    ) -> AgentContext {
        AgentContext.allUnavailable(date: date)
    }

    /// 이 빌드의 형상 + 완전히 채워진 Provider. `EditionCapabilities.current` 경로 검증용.
    static func currentEditionContext(log: ProviderCallLog? = nil) -> AgentContext {
        AgentContext.current(providers: ProviderFixture.fullyStubbed(log: log))
    }

    // MARK: 결측·실패 컨텍스트

    /// 조회는 성공하지만 값이 없는 컨텍스트.
    ///
    /// 빈 클립보드, 선택 없음, 캡처 없음, detached HEAD, 스냅샷 없음 —
    /// 전부 **정상 상태**다. 실패와 구별되어야 하는 갈래이므로 별도로 제공한다.
    /// 디스플레이 토폴로지는 빈 배열을 돌려준다(조회 성공 + 화면 없음).
    static func emptyContext(log: ProviderCallLog? = nil) -> AgentContext {
        AgentContext.personalEdition(
            providers: ContextProviders(
                clipboard: MockClipboardProvider(text: nil, log: log),
                selection: MockSelectionProvider(text: nil, log: log),
                screenshot: MockScreenshotProvider(latest: nil, log: log),
                date: ProviderFixture.dateProvider,
                repository: MockRepositoryProvider(context: nil, log: log),
                workspace: MockWorkspaceProvider(
                    current: nil, saved: [], latest: nil, topology: .empty, log: log
                )
            )
        )
    }

    /// 모든 Provider가 같은 분류로 실패하는 컨텍스트.
    ///
    /// capability 이름은 Provider별로 좁혀진다(`withCapability`). 하나의 이름을 그대로
    /// 쓰면 어느 Provider가 실패했는지 진단에서 구별되지 않는다.
    static func failingContext(
        _ error: ProviderError,
        log: ProviderCallLog? = nil
    ) -> AgentContext {
        AgentContext.personalEdition(
            providers: ContextProviders(
                clipboard: MockClipboardProvider(error: error.withCapability("clipboard"), log: log),
                selection: MockSelectionProvider(error: error.withCapability("selection"), log: log),
                screenshot: MockScreenshotProvider(error: error.withCapability("screenshot"), log: log),
                date: ProviderFixture.dateProvider,
                repository: MockRepositoryProvider(error: error.withCapability("repository"), log: log),
                workspace: MockWorkspaceProvider(error: error.withCapability("workspace"), log: log)
            )
        )
    }

    // MARK: 임의 조합

    /// 형상을 값으로 골라 만든다. 형상별로 같은 검증을 반복할 때(`arguments:`) 쓴다.
    static func context(
        edition: Edition,
        providers: ContextProviders? = nil,
        log: ProviderCallLog? = nil
    ) -> AgentContext {
        AgentContext(
            capabilities: capabilities(for: edition),
            providers: providers ?? ProviderFixture.fullyStubbed(log: log)
        )
    }

    static func capabilities(for edition: Edition) -> EditionCapabilities {
        switch edition {
        case .publicEdition: return .publicEdition
        case .personalEdition: return .personalEdition
        }
    }
}
