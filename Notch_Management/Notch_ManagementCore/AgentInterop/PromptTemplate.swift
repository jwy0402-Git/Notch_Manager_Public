import Foundation

// MARK: - Task 1 · PromptTemplate

/// 파싱된 프롬프트 템플릿.
///
/// # 무엇을 하지 않는가
/// - **Capability를 판단하지 않는다.** 이 형상에서 클립보드를 읽을 수 있는지 묻지 않는다.
///   Provider가 값을 주면 쓰고, 오류를 던지면 정책을 적용한다. Edition 분기는
///   `EditionCapabilities.gated`에서 이미 끝나 있다.
/// - **Provider를 개별로 받지 않는다.** `AgentContext` 하나만 받는다. 토큰이 늘어도
///   시그니처가 바뀌지 않는다.
/// - **값을 만들어내지 않는다.** 결측일 때 그럴듯한 기본값을 채우지 않는다.
///   무엇을 넣을지는 `PromptRenderPolicy`가 정한다.
///
/// # 구조
/// ```
/// String  ──PromptTemplateParser──▶  PromptTemplateAST  ──PromptTemplateRenderer──▶  String
///                (순수·동기·캐시 가능)                        (Provider 접근·매번 새로)
/// ```
/// 이 타입은 좌측 절반을 값으로 굳혀 들고 있는 그릇이다. `Hashable`이므로 그대로
/// 캐시 키가 될 수 있고, `ast`가 값 타입이므로 캐시된 AST를 안전하게 공유할 수 있다.
struct PromptTemplate: Equatable, Hashable, Sendable {

    /// 사용자가 입력한 원본. 다시 편집할 수 있어야 하므로 보존한다.
    let source: String

    /// 파싱 결과.
    let ast: PromptTemplateAST

    /// 원본을 파싱한다. 파서는 총 함수이므로 실패하지 않는다
    /// (이유는 `PromptTemplateParser` 참고).
    init(_ source: String) {
        self.source = source
        self.ast = PromptTemplateParser.parse(source)
    }

    /// 이미 파싱된 AST로 만든다. AST 캐시가 도입되면 이 경로가 쓰인다.
    init(source: String, ast: PromptTemplateAST) {
        self.source = source
        self.ast = ast
    }

    // MARK: 정적 검사 — Provider를 만지지 않는다

    /// 등장 순서대로, 중복 없는 토큰 이름.
    var tokenNames: [String] { ast.tokenNames }

    /// 토큰이 없는가.
    var isStatic: Bool { ast.isStatic }

    /// 레지스트리에 없는 토큰 이름.
    ///
    /// # 왜 렌더 없이 알 수 있어야 하는가
    /// 설정 화면에서 템플릿을 저장할 때 오타를 잡아야 한다. 그 시점에 클립보드를 읽거나
    /// Accessibility 권한을 물을 이유는 없다. 이름 조회만으로 답할 수 있는 질문은
    /// 이름 조회로 답한다.
    func unknownTokens(in registry: PromptTokenRegistry = .standard) -> [String] {
        tokenNames.filter { !registry.contains($0) }
    }

    /// 이 템플릿이 값을 요구하는 Provider들.
    ///
    /// 미지 토큰은 어떤 Provider도 요구하지 않으므로 제외된다.
    /// 정렬은 열거 순서를 따른다 — 호출자가 순서에 의존할 수 있어야 한다.
    func requiredSources(in registry: PromptTokenRegistry = .standard) -> [PromptTokenSource] {
        let needed = Set(tokenNames.compactMap { registry.token(named: $0)?.source })
        return PromptTokenSource.allCases.filter(needed.contains)
    }

    // MARK: 메타데이터 조회 — 필요한 것만 준비하기 위한 입력

    /// 이 템플릿이 실제로 쓰는 토큰들의 메타데이터. 등장 순서.
    ///
    /// 미지 토큰은 메타데이터가 없으므로 빠진다. 그 사실은
    /// `unknownTokens(in:)`이 따로 답한다.
    func requiredDescriptors(
        in registry: PromptTokenRegistry = .standard
    ) -> [PromptTokenDescriptor] {
        tokenNames.compactMap { registry.descriptor(named: $0) }
    }

    /// 이 템플릿을 렌더하려면 열려 있어야 하는 능력 라벨. 중복 없이 사전순.
    ///
    /// # 무엇을 위한 값인가
    /// **필요한 Provider만 초기화하기 위한 입력**이다. `{date}` 하나짜리 템플릿을
    /// 렌더하는데 Accessibility 권한 대화상자가 뜨면, 사용자는 자기가 무엇을 눌렀는지
    /// 이해할 수 없다.
    ///
    /// # 무엇이 아닌가
    /// 판정이 아니다. 이 목록이 비어 있지 않다고 해서 렌더를 막지 않는다.
    /// 닫힌 Provider는 오류를 던지고, 그 오류가 결측 정책의 입력이 된다.
    /// 여기서 미리 거르면 판정이 두 곳에 생긴다.
    func capabilityHints(in registry: PromptTokenRegistry = .standard) -> [String] {
        Array(Set(requiredDescriptors(in: registry).compactMap(\.capabilityHint))).sorted()
    }

    /// 값을 렌더 사이에 재사용해도 되는 토큰들.
    func cacheableTokens(in registry: PromptTokenRegistry = .standard) -> [String] {
        requiredDescriptors(in: registry).filter(\.supportsCaching).map(\.tokenName)
    }

    /// 매 렌더마다 다시 조회해야 하는 토큰들.
    ///
    /// 하나라도 있으면 **렌더 결과 전체를 캐시할 수 없다.**
    func volatileTokens(in registry: PromptTokenRegistry = .standard) -> [String] {
        requiredDescriptors(in: registry).filter { !$0.supportsCaching }.map(\.tokenName)
    }

    /// 렌더 결과를 재사용해도 되는가. 미지 토큰이 있으면 판단하지 않고 `false`.
    func isResultCacheable(in registry: PromptTokenRegistry = .standard) -> Bool {
        unknownTokens(in: registry).isEmpty && volatileTokens(in: registry).isEmpty
    }

    /// 이 템플릿과 렌더러 조합의 신원.
    func identity(
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer(),
        templateID: String? = nil
    ) -> PromptTemplateIdentity {
        PromptTemplateIdentity(template: self, renderer: renderer, templateID: templateID)
    }

    // MARK: 렌더

    /// 컨텍스트로 렌더한다.
    func render(
        in context: AgentContext,
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) async throws -> PromptRenderResult {
        try await renderer.render(ast, in: context)
    }

    /// 최종 문자열만 필요할 때. 진단은 버려진다.
    func renderedText(
        in context: AgentContext,
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) async throws -> String {
        try await render(in: context, using: renderer).text
    }
}
