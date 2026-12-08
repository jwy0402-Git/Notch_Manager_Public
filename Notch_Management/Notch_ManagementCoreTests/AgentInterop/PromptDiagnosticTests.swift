import Foundation
import Testing

// MARK: - Task 2 · 진단 심각도

@Suite("PromptDiagnosticSeverity — 세 등급으로 갈라진다")
struct PromptDiagnosticSeverityTests {

    @Test("등급 순서가 정의돼 있다")
    func severityIsOrdered() {
        #expect(PromptDiagnosticSeverity.info < .warning)
        #expect(PromptDiagnosticSeverity.warning < .error)
        #expect([PromptDiagnosticSeverity.error, .info, .warning].max() == .error)
        #expect([PromptDiagnosticSeverity.error, .info, .warning].sorted()
                == [.info, .warning, .error])
    }

    @Test("등급은 셋뿐이다")
    func threeSeverities() {
        #expect(PromptDiagnosticSeverity.allCases == [.info, .warning, .error])
    }

    @Test("모든 진단 코드에 심각도가 있다")
    func everyCodeHasSeverity() {
        for code in PromptDiagnosticCode.allCases {
            #expect(PromptDiagnosticSeverity.allCases.contains(code.severity))
        }
    }

    @Test("모든 조회 실패 분류가 코드로 매핑된다", arguments: ProviderError.Kind.allCases)
    func everyProviderErrorKindMapsToCode(kind: ProviderError.Kind) {
        // 분류가 하나 늘었는데 매핑을 빠뜨리면 진단이 조용히 잘못된 코드를 달게 된다.
        let code = PromptDiagnosticCode(providerErrorKind: kind)
        #expect(code.rawValue.hasPrefix("prompt.provider."))
    }

    @Test("코드 → 심각도 표", arguments: [
        (PromptDiagnosticCode.tokenResolved, PromptDiagnosticSeverity.info),
        (.tokenAbsent, .info),
        (.emptyTemplate, .info),
        (.providerUnavailable, .info),
        (.editionRestricted, .info),
        (.unknownToken, .warning),
        (.permissionDenied, .warning),
        (.timeout, .warning),
        (.invalidContext, .error),
        (.providerFailed, .error)
    ])
    func severityTable(code: PromptDiagnosticCode, severity: PromptDiagnosticSeverity) {
        #expect(code.severity == severity)
    }

    @Test("코드 문자열이 고정돼 있다 — 로그 검색과 테스트가 여기 의존한다")
    func codesAreStable() {
        #expect(PromptDiagnosticCode.allCases.map(\.rawValue).sorted() == [
            "prompt.provider.editionRestricted",
            "prompt.provider.failed",
            "prompt.provider.invalidContext",
            "prompt.provider.permissionDenied",
            "prompt.provider.timeout",
            "prompt.provider.unavailable",
            "prompt.template.empty",
            "prompt.token.absent",
            "prompt.token.resolved",
            "prompt.token.unknown"
        ])
    }

    @Test("심각도는 코드에서 유도되므로 둘이 어긋날 수 없다")
    func severityIsDerivedFromCode() {
        let record = PromptDiagnostic(code: .permissionDenied, message: "권한 없음", token: "selection")
        #expect(record.severity == .warning)
    }

    @Test("템플릿 전체에 대한 진단은 토큰이 없다")
    func templateLevelDiagnosticHasNoToken() {
        #expect(PromptDiagnostic(code: .emptyTemplate, message: "고정 문구").token == nil)
    }

    @Test("로그 한 줄에 등급·코드·토큰이 모두 들어간다")
    func diagnosticDescriptionIsGreppable() {
        let record = PromptDiagnostic(code: .timeout, message: "시간이 초과됐다", token: "selection")
        #expect(record.diagnosticDescription
                == "[Prompt] warning prompt.provider.timeout {selection} 시간이 초과됐다")
    }
}

// MARK: - Task 2 · 렌더 진단

@Suite("PromptRenderResult — 진단이 심각도를 갖는다")
struct PromptRenderDiagnosticTests {

    private let renderer = PromptTemplateRenderer(registry: .makeStandard(dateStyle: .utc))

    private func render(
        _ source: String,
        in context: AgentContext,
        policy: PromptRenderPolicy = .default
    ) async throws -> PromptRenderResult {
        try await renderer.with(policy: policy).render(source, in: context)
    }

    // MARK: 정상

    @Test("값을 얻은 토큰은 info로 기록된다")
    func resolvedIsInfo() async throws {
        let result = try await render("{date}", in: MockProviderFactory.personalContext())
        #expect(result.records.map(\.code) == [.tokenResolved])
        #expect(result.highestSeverity == .info)
        #expect(!result.hasUserVisibleIssues)
        #expect(result.severitySummary == nil, "정상 렌더가 로그를 남긴다")
    }

    @Test("정상적 결측은 info다 — 빈 클립보드는 사건이 아니다")
    func absentIsInfo() async throws {
        let result = try await render("{clipboard}", in: MockProviderFactory.emptyContext())
        #expect(result.records.map(\.code) == [.tokenAbsent])
        #expect(result.records.map(\.severity) == [.info])
        #expect(!result.hasUserVisibleIssues)
        #expect(result.text.isEmpty, "기본 정책은 정상 결측을 조용히 비운다")
    }

    @Test("구현체 부재와 Edition 제한은 info다 — 사용자가 할 수 있는 일이 없다")
    func unavailableAndRestrictedAreInfo() async throws {
        let unavailable = try await render("{clipboard}", in: MockProviderFactory.unavailableContext())
        #expect(unavailable.records.map(\.code) == [.providerUnavailable])
        #expect(unavailable.highestSeverity == .info)

        // Public 형상에서 selection 축은 게이팅으로 닫혀 있다.
        let restricted = try await render("{selection}", in: MockProviderFactory.publicContext())
        #expect(restricted.records.map(\.code) == [.editionRestricted])
        #expect(restricted.highestSeverity == .info)
    }

    // MARK: 경고

    @Test("미지 토큰은 warning이다 — 오타를 삼키지 않는다")
    func unknownTokenIsWarning() async throws {
        let result = try await render("{clipbord}", in: MockProviderFactory.personalContext())
        let record = try #require(result.records.first)
        #expect(record.code == .unknownToken)
        #expect(record.severity == .warning)
        #expect(record.token == "clipbord")
        #expect(result.hasUserVisibleIssues)
        #expect(result.text == "{clipbord}", "기본 정책은 미지 토큰을 원형으로 남긴다")
    }

    @Test("권한 없음은 warning이다 — 사용자가 고칠 수 있다")
    func permissionDeniedIsWarning() async throws {
        let context = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        let result = try await render("{selection}", in: context)

        let record = try #require(result.records.first)
        #expect(record.code == .permissionDenied)
        #expect(record.severity == .warning)
        #expect(record.token == "selection")
        #expect(result.hasUserVisibleIssues)
        #expect(!result.hasErrors)
    }

    @Test("시간 초과는 warning이다 — 다시 시도하면 될 수 있다")
    func timeoutIsWarning() async throws {
        let context = MockProviderFactory
            .failingContext(.timeout(capability: "x", seconds: 1.5))
        let result = try await render("{repo}", in: context)

        let record = try #require(result.records.first)
        #expect(record.code == .timeout)
        #expect(record.severity == .warning)
        #expect(result.hasUserVisibleIssues)
    }

    // MARK: 오류

    @Test("요청 오류와 실제 실패는 error다", arguments: [
        ProviderError.invalidContext(capability: "x", reason: "성립하지 않는다"),
        ProviderError.failed(capability: "x", detail: "내부 오류")
    ])
    func invalidAndFailedAreErrors(error: ProviderError) async throws {
        let result = try await render(
            "{clipboard}", in: MockProviderFactory.failingContext(error)
        )
        #expect(result.hasErrors)
        #expect(result.highestSeverity == .error)
    }

    // MARK: Fail-soft

    @Test("경고와 오류가 있어도 프롬프트는 계속 만들어진다")
    func renderingContinuesDespiteFailures() async throws {
        let context = MockProviderFactory
            .failingContext(.failed(capability: "x", detail: "터졌다"))
        let result = try await render("앞 {clipboard} 뒤 {nope} 끝", in: context)

        #expect(result.text.hasPrefix("앞 "))
        #expect(result.text.hasSuffix(" 끝"))
        #expect(result.text.contains("{nope}"))
        #expect(result.hasErrors, "실패가 기록되지 않았다")
        // 실패했는데도 문자열이 나왔다는 사실 자체가 fail-soft의 정의다.
    }

    @Test("가장 심각한 등급 하나로 요약된다")
    func highestSeverityWins() async throws {
        let context = MockProviderFactory
            .failingContext(.permissionDenied(capability: "x"))
        let result = try await render("{date} {clipboard} {nope}", in: context)

        #expect(result.severityCounts[.info] == 1)      // date
        #expect(result.severityCounts[.warning] == 2)   // clipboard(권한) + nope(미지)
        #expect(result.highestSeverity == .warning)
        #expect(!result.hasErrors)
    }

    @Test("경고 이상만 로그에 남는다")
    func summaryFiltersInfo() async throws {
        let context = MockProviderFactory
            .failingContext(.permissionDenied(capability: "x"))
        let result = try await render("{date} {clipboard}", in: context)
        let summary = try #require(result.severitySummary)

        #expect(summary.contains("prompt.provider.permissionDenied"))
        #expect(!summary.contains("prompt.token.resolved"), "정상 동작이 로그를 채운다")
        #expect(summary.split(separator: "\n").count == 1)
    }

    @Test("등급으로 걸러낼 수 있다")
    func filterBySeverity() async throws {
        let context = MockProviderFactory
            .failingContext(.invalidContext(capability: "x", reason: "이유"))
        let result = try await render("{date} {clipboard}", in: context)

        #expect(result.records(atLeast: .info).count == 2)
        #expect(result.records(atLeast: .warning).count == 1)
        #expect(result.records(atLeast: .error).count == 1)
    }

    @Test("정적 템플릿은 진단이 없다 — 조회 자체가 일어나지 않는다")
    func staticTemplateHasNoRecords() async throws {
        let result = try await render("고정 문구", in: MockProviderFactory.personalContext())
        #expect(result.records.isEmpty)
        #expect(result.highestSeverity == nil)
        #expect(result.isComplete)
    }

    // MARK: 개인정보

    @Test("진단 메시지에 토큰 값이 들어가지 않는다")
    func recordsNeverCarryValues() async throws {
        let secret = "비밀-1234-클립보드-내용"
        let context = MockProviderFactory.personalContext()
            .replacingProviders(clipboard: MockClipboardProvider(text: secret))
        let result = try await render("{clipboard}", in: context)

        #expect(result.text == secret, "값이 프롬프트에는 들어가야 한다")
        for record in result.records {
            #expect(!record.message.contains(secret), "진단 메시지에 값이 새어 나왔다")
            #expect(!record.diagnosticDescription.contains(secret))
        }
    }

    // MARK: 기존 API 보존

    @Test("기존 diagnostics와 새 records가 같은 토큰을 같은 순서로 본다")
    func recordsMirrorDiagnostics() async throws {
        let result = try await render(
            "{date} {clipboard} {nope}", in: MockProviderFactory.emptyContext()
        )
        #expect(result.records.compactMap(\.token) == result.diagnostics.map(\.token))
        #expect(result.records.count == result.diagnostics.count)
    }

    @Test("기존 진단 조회가 그대로 동작한다")
    func legacyQueriesStillWork() async throws {
        let result = try await render("{clipboard} {nope}", in: MockProviderFactory.emptyContext())
        #expect(result.unresolvedTokens == ["clipboard", "nope"])
        #expect(result.unknownTokens == ["nope"])
        #expect(result.diagnosticDescription == "[Prompt] unresolved: clipboard=absent, nope=unknown")
    }

    @Test("strict 정책은 여전히 던진다 — 심각도가 정책을 대체하지 않는다")
    func strictPolicyStillThrows() async {
        await #expect(throws: PromptRenderError.unknownToken(name: "nope")) {
            try await render("{nope}", in: MockProviderFactory.personalContext(), policy: .strict)
        }
    }
}

// MARK: - Task 2 · 렌더 없는 진단

@Suite("PromptTemplate.staticDiagnostics — Provider를 만지지 않는다")
struct PromptStaticDiagnosticTests {

    @Test("미지 토큰이 경고로 나온다")
    func unknownTokenIsReported() {
        let records = PromptTemplate("{date} {clipbord} {nope}").staticDiagnostics()
        #expect(records.map(\.code) == [.unknownToken, .unknownToken])
        #expect(records.map(\.token) == ["clipbord", "nope"])
        #expect(records.allSatisfy { $0.severity == .warning })
    }

    @Test("정상 템플릿은 진단이 없다")
    func validTemplateIsClean() {
        #expect(PromptTemplate("{date} {clipboard}").staticDiagnostics().isEmpty)
    }

    @Test("토큰이 없는 템플릿은 info로 알린다 — 토큰 없는 진단이다")
    func staticTemplateIsReportedWithoutToken() throws {
        let records = PromptTemplate("고정 문구").staticDiagnostics()
        let record = try #require(records.first)
        #expect(record.code == .emptyTemplate)
        #expect(record.severity == .info)
        #expect(record.token == nil)
    }

    @Test("빈 레지스트리에서는 모든 토큰이 미지다")
    func emptyRegistrySeesEverythingAsUnknown() {
        let records = PromptTemplate("{date} {clipboard}").staticDiagnostics(in: .empty)
        #expect(records.map(\.token) == ["date", "clipboard"])
    }
}
