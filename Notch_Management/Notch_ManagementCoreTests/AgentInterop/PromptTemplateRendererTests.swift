import Foundation
import Testing

// MARK: - Task 1 · 렌더러

/// 시간대에 좌우되지 않는 렌더러. 모든 테스트가 이것을 쓴다.
private let deterministicRenderer = PromptTemplateRenderer(
    registry: PromptTokenRegistry.makeStandard(dateStyle: .utc)
)

private func render(
    _ source: String,
    in context: AgentContext,
    policy: PromptRenderPolicy = .default
) async throws -> PromptRenderResult {
    try await deterministicRenderer.with(policy: policy).render(source, in: context)
}

@Suite("PromptTemplateRenderer — 값이 있을 때")
struct PromptRendererHappyPathTests {

    @Test("토큰이 값으로 치환된다")
    func tokensAreSubstituted() async throws {
        let result = try await render(
            "{repo}/{branch} 에서 다음을 검토해줘:\n{clipboard}",
            in: MockProviderFactory.personalContext()
        )
        #expect(result.text == """
            Notch_Manager/feat/agent-interop 에서 다음을 검토해줘:
            클립보드 내용
            """)
        #expect(result.isComplete)
        #expect(result.diagnosticDescription == nil)
    }

    @Test("정적 템플릿은 그대로 나온다")
    func staticTemplatePassesThrough() async throws {
        let result = try await render("고정 지시문", in: MockProviderFactory.personalContext())
        #expect(result.text == "고정 지시문")
        #expect(result.diagnostics.isEmpty)
    }

    @Test("이스케이프된 중괄호가 리터럴로 출력된다")
    func escapesSurviveRendering() async throws {
        let result = try await render(
            "{{clipboard}} 는 토큰이 아니고 {clipboard} 는 토큰이다",
            in: MockProviderFactory.personalContext()
        )
        #expect(result.text == "{clipboard} 는 토큰이 아니고 클립보드 내용 는 토큰이다")
    }

    @Test("진단은 토큰당 한 항목이며 등장 순서를 따른다")
    func diagnosticsAreOrderedAndDeduplicated() async throws {
        let result = try await render(
            "{date} {clipboard} {date}",
            in: MockProviderFactory.personalContext()
        )
        #expect(result.diagnostics.map(\.token) == ["date", "clipboard"])
        #expect(result.isComplete)
    }

    @Test("삽입된 문자열이 진단에 기록된다")
    func diagnosticRecordsSubstitution() async throws {
        let result = try await render("{date}", in: MockProviderFactory.personalContext())
        #expect(result.diagnostics.first?.substitution == "2026-07-31")
    }
}

@Suite("PromptTemplateRenderer — 조회는 필요한 만큼만")
struct PromptRendererLazinessTests {

    @Test("템플릿에 없는 토큰의 Provider는 호출되지 않는다")
    func unusedProvidersAreNeverCalled() async throws {
        // {date}만 있는 템플릿이 Accessibility 왕복을 유발하면 렌더가 눈에 띄게 느려진다.
        // 그런데 결과 문자열은 똑같아서, 호출을 관찰하지 않으면 회귀를 잡을 수 없다.
        let log = ProviderCallLog()
        _ = try await render("{date}", in: MockProviderFactory.personalContext(log: log))
        #expect(log.isEmpty)
    }

    @Test("정적 템플릿은 Provider를 전혀 만지지 않는다")
    func staticTemplateTouchesNothing() async throws {
        let log = ProviderCallLog()
        _ = try await render("토큰 없음", in: MockProviderFactory.personalContext(log: log))
        #expect(log.isEmpty)
    }

    @Test("같은 토큰이 여러 번 나와도 조회는 한 번이다")
    func duplicateTokenQueriesOnce() async throws {
        let log = ProviderCallLog()
        let result = try await render(
            "{clipboard} … {clipboard} … {clipboard}",
            in: MockProviderFactory.personalContext(log: log)
        )
        #expect(log.count(of: "clipboard.text") == 1)
        #expect(result.text == "클립보드 내용 … 클립보드 내용 … 클립보드 내용")
    }

    @Test("한 Provider를 공유하는 토큰들은 조회를 합친다")
    func tokensSharingAProviderQueryOnce() async throws {
        let log = ProviderCallLog()
        _ = try await render(
            "{repo}/{branch} ({worktree}) @ {repo.path}",
            in: MockProviderFactory.personalContext(log: log)
        )
        #expect(log.count(of: "repository.current") == 1)
    }

    @Test("서로 다른 Provider는 각각 한 번씩 호출된다")
    func distinctProvidersEachCalledOnce() async throws {
        let log = ProviderCallLog()
        _ = try await render(
            "{clipboard} {selection} {capture.id} {workspace}",
            in: MockProviderFactory.personalContext(log: log)
        )
        #expect(log.calls == [
            "clipboard.text", "selection.selectedText",
            "screenshot.latestCapture", "workspace.currentWorkspace"
        ])
    }
}

@Suite("PromptTemplateRenderer — 기본 정책의 결측 처리")
struct PromptRendererDefaultPolicyTests {

    @Test("정상 결측은 조용히 비워진다")
    func absentValueIsBlanked() async throws {
        let result = try await render("[{clipboard}]", in: MockProviderFactory.emptyContext())
        #expect(result.text == "[]")
        #expect(result.diagnostics.first?.outcome == .absent)
        #expect(!result.isComplete)
        #expect(result.unresolvedTokens == ["clipboard"])
    }

    @Test("구현체 부재도 조용히 비워진다 — 사용자가 할 수 있는 일이 없다")
    func unavailableIsBlanked() async throws {
        let result = try await render("[{clipboard}]", in: MockProviderFactory.unavailableContext())
        #expect(result.text == "[]")
        #expect(result.diagnostics.first?.outcome
                == .providerFailure(.unavailable(capability: "clipboard")))
    }

    @Test("Edition 제한도 조용히 비워진다 — Public 빌드의 정상 동작이다")
    func editionRestrictionIsBlanked() async throws {
        let result = try await render("[{selection}]", in: MockProviderFactory.publicContext())
        #expect(result.text == "[]")
        #expect(result.diagnostics.first?.outcome
                == .providerFailure(.editionRestricted(capability: "selection", edition: .publicEdition)))
    }

    @Test("권한 거부는 사유를 남긴다 — 사용자가 고칠 수 있는 실패다")
    func permissionDeniedLeavesReason() async throws {
        let context = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        let result = try await render("[{clipboard}]", in: context)
        #expect(result.text == "[[clipboard: 권한 없음]]")
    }

    @Test("시간 초과와 요청 오류도 사유를 남긴다")
    func timeoutAndInvalidContextLeaveReason() async throws {
        let timedOut = MockProviderFactory.failingContext(.timeout(capability: "x", seconds: 2))
        #expect(try await render("{selection}", in: timedOut).text == "[selection: 시간 초과]")

        let invalid = MockProviderFactory.failingContext(
            .invalidContext(capability: "x", reason: "없는 ID")
        )
        #expect(try await render("{capture.id}", in: invalid).text == "[capture.id: 대상 없음]")
    }

    @Test("미지 토큰은 원형으로 남는다 — 오타를 삼키지 않는다")
    func unknownTokenIsKept() async throws {
        let result = try await render("{clipbord}", in: MockProviderFactory.personalContext())
        #expect(result.text == "{clipbord}")
        #expect(result.unknownTokens == ["clipbord"])
        #expect(result.diagnostics.first?.outcome == .unknownToken)
    }

    @Test("미지 토큰 조회는 어떤 Provider도 부르지 않는다")
    func unknownTokenQueriesNothing() async throws {
        let log = ProviderCallLog()
        _ = try await render("{없는토큰}", in: MockProviderFactory.personalContext(log: log))
        #expect(log.isEmpty)
    }

    @Test("성공과 실패가 한 렌더 안에서 공존한다")
    func partialSuccessIsPossible() async throws {
        // Public 형상: 클립보드는 되고 선택은 닫혀 있다. 이것이 실제 사용 모습이다.
        let result = try await render(
            "선택: [{selection}] 클립보드: [{clipboard}] 날짜: {date}",
            in: MockProviderFactory.publicContext()
        )
        #expect(result.text == "선택: [] 클립보드: [클립보드 내용] 날짜: 2026-07-31")
        #expect(result.unresolvedTokens == ["selection"])
        #expect(result.failures.count == 1)
        #expect(result.failures.first?.error.kind == .editionRestricted)
    }

    @Test("진단 로그 한 줄에 실패 분류가 남는다")
    func diagnosticLineNamesKinds() async throws {
        let result = try await render(
            "{selection}{clipbord}",
            in: MockProviderFactory.publicContext()
        )
        let line = try #require(result.diagnosticDescription)
        #expect(line.contains("selection=editionRestricted"))
        #expect(line.contains("clipbord=unknown"))
    }
}

@Suite("PromptTemplateRenderer — 정책을 바꾸면 결과가 바뀐다")
struct PromptRendererPolicyTests {

    @Test("strict 정책은 결측에서 렌더를 실패시킨다")
    func strictFailsOnAbsence() async {
        await #expect(throws: PromptRenderError.tokenValueMissing(token: "clipboard")) {
            try await render("{clipboard}", in: MockProviderFactory.emptyContext(), policy: .strict)
        }
    }

    @Test("strict 정책은 Provider 실패를 원인과 함께 올린다")
    func strictSurfacesUnderlyingError() async {
        let context = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        await #expect(throws: PromptRenderError.tokenResolutionFailed(
            token: "clipboard", underlying: .permissionDenied(capability: "clipboard")
        )) {
            try await render("{clipboard}", in: context, policy: .strict)
        }
    }

    @Test("strict 정책은 미지 토큰도 실패로 본다")
    func strictRejectsUnknownToken() async {
        await #expect(throws: PromptRenderError.unknownToken(name: "clipbord")) {
            try await render("{clipbord}", in: MockProviderFactory.personalContext(), policy: .strict)
        }
    }

    @Test("strict 정책도 값이 다 있으면 통과한다")
    func strictPassesWhenComplete() async throws {
        let result = try await render(
            "{date} {clipboard}",
            in: MockProviderFactory.personalContext(),
            policy: .strict
        )
        #expect(result.isComplete)
    }

    @Test("diagnostic 정책은 모든 결측에 사유를 남긴다")
    func diagnosticPolicyExplainsEverything() async throws {
        let blank = try await render(
            "{clipboard}", in: MockProviderFactory.emptyContext(), policy: .diagnostic
        )
        #expect(blank.text == "[clipboard: 값 없음]")

        let restricted = try await render(
            "{selection}", in: MockProviderFactory.publicContext(), policy: .diagnostic
        )
        #expect(restricted.text == "[selection: 이 버전에서 제한됨]")

        let unknown = try await render(
            "{clipbord}", in: MockProviderFactory.personalContext(), policy: .diagnostic
        )
        #expect(unknown.text == "[clipbord: 알 수 없는 토큰]")
    }

    @Test("blanking 정책은 모든 결측을 비운다 — 에이전트에 보낼 최종 프롬프트용")
    func blankingPolicyErasesEverything() async throws {
        let context = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        let result = try await render("[{clipboard}][{clipbord}]", in: context, policy: .blanking)
        #expect(result.text == "[][]")
        // 문자열에서는 사라졌지만 진단에는 남는다. 사라진 이유를 답할 수 있어야 한다.
        #expect(result.unresolvedTokens == ["clipboard", "clipbord"])
    }

    @Test("자리표시자 정책은 지정한 문구를 넣는다")
    func placeholderPolicyInsertsGivenText() async throws {
        var policy = PromptRenderPolicy.default
        policy.absent = .placeholder("(없음)")
        let result = try await render(
            "{clipboard}", in: MockProviderFactory.emptyContext(), policy: policy
        )
        #expect(result.text == "(없음)")
    }

    @Test("keepToken 정책은 토큰을 그대로 남긴다")
    func keepTokenPolicyLeavesToken() async throws {
        var policy = PromptRenderPolicy.default
        policy.unavailable = .keepToken
        let result = try await render(
            "{clipboard}", in: MockProviderFactory.unavailableContext(), policy: policy
        )
        #expect(result.text == "{clipboard}")
    }

    @Test("분류별로 다른 처리를 지정할 수 있다")
    func policyIsPerKind() async throws {
        var policy = PromptRenderPolicy.blanking
        policy.permissionDenied = .placeholder("[권한 필요]")

        let denied = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        #expect(try await render("{clipboard}", in: denied, policy: policy).text == "[권한 필요]")

        // 다른 분류는 여전히 비워진다.
        let unavailable = MockProviderFactory.unavailableContext()
        #expect(try await render("{clipboard}", in: unavailable, policy: policy).text == "")
    }

    @Test("정책 표가 모든 분류를 덮는다", arguments: ProviderError.Kind.allCases)
    func everyKindHasAFallback(kind: ProviderError.Kind) {
        // 분류가 추가됐는데 정책 표에 빠지면, 그 실패는 기본값으로 조용히 흡수된다.
        #expect(PromptRenderPolicy.strict.fallback(for: kind) == .fail)
        #expect(PromptRenderPolicy.blanking.fallback(for: kind) == .blank)
        #expect(PromptRenderPolicy.diagnostic.fallback(for: kind) == .diagnostic)
    }

    @Test("with(policy:)는 레지스트리를 보존한다")
    func withPolicyKeepsRegistry() async throws {
        let renderer = PromptTemplateRenderer(
            registry: PromptTokenRegistry.empty.registering(
                PromptToken(name: "x", source: .date, summary: "") { _ in "값" }
            )
        )
        let strict = renderer.with(policy: .strict)
        let result = try await strict.render("{x}", in: MockProviderFactory.personalContext())
        #expect(result.text == "값")
        #expect(strict.policy == .strict)
    }
}

@Suite("PromptTemplate — 파사드 렌더")
struct PromptTemplateRenderTests {

    @Test("템플릿을 컨텍스트로 렌더한다")
    func templateRenders() async throws {
        let template = PromptTemplate("{branch} 확인")
        let result = try await template.render(
            in: MockProviderFactory.personalContext(),
            using: deterministicRenderer
        )
        #expect(result.text == "feat/agent-interop 확인")
    }

    @Test("문자열만 필요할 때는 renderedText를 쓴다")
    func renderedTextReturnsOnlyString() async throws {
        let text = try await PromptTemplate("{date}").renderedText(
            in: MockProviderFactory.personalContext(),
            using: deterministicRenderer
        )
        #expect(text == "2026-07-31")
    }

    @Test("같은 AST를 두 번 렌더해도 서로 영향이 없다")
    func repeatedRendersAreIndependent() async throws {
        // AST 캐시가 도입되면 같은 AST 인스턴스가 여러 렌더에 재사용된다.
        // AST가 렌더 상태를 품고 있으면 두 번째 렌더가 오염된다.
        let template = PromptTemplate("{clipboard}")
        let first = try await template.render(
            in: MockProviderFactory.personalContext(), using: deterministicRenderer
        )
        let second = try await template.render(
            in: MockProviderFactory.emptyContext(), using: deterministicRenderer
        )

        #expect(first.text == "클립보드 내용")
        #expect(second.text == "")
        #expect(template.tokenNames == ["clipboard"])
    }

    @Test("한 템플릿을 두 형상에서 렌더하면 결과가 다르다 — Edition 분기는 Provider가 한다")
    func sameTemplateDiffersByEdition() async throws {
        let template = PromptTemplate("[{selection}]")

        let personal = try await template.render(
            in: MockProviderFactory.personalContext(), using: deterministicRenderer
        )
        let publicResult = try await template.render(
            in: MockProviderFactory.publicContext(), using: deterministicRenderer
        )

        #expect(personal.text == "[선택된 텍스트]")
        #expect(publicResult.text == "[]")
        // 렌더러도 템플릿도 형상을 묻지 않았다. 차이는 전부 컨텍스트에서 나왔다.
        #expect(publicResult.failures.first?.error.kind == .editionRestricted)
    }
}
