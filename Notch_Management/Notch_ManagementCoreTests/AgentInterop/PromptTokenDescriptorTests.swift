import Foundation
import Testing

// MARK: - Task 2 · 토큰 메타데이터

@Suite("PromptTokenDescriptor — 값 없이 답할 수 있는 질문들")
struct PromptTokenDescriptorTests {

    private let registry = PromptTokenRegistry.standard

    // MARK: 조회

    @Test("이름으로 메타데이터를 찾는다")
    func lookupByName() throws {
        let descriptor = try #require(registry.descriptor(named: "clipboard"))
        #expect(descriptor.tokenName == "clipboard")
        #expect(descriptor.providerDependency == .clipboard)
        #expect(descriptor.category == .content)
        #expect(!descriptor.summary.isEmpty)
        #expect(descriptor.placeholder == "{clipboard}")
    }

    @Test("조회는 대소문자와 앞뒤 공백을 무시한다")
    func lookupIsNormalized() {
        #expect(registry.descriptor(named: " CLIPBOARD ")?.tokenName == "clipboard")
        #expect(registry.descriptor(named: "Repo.Path")?.tokenName == "repo.path")
    }

    @Test("없는 이름은 nil이다")
    func missingIsNil() {
        #expect(registry.descriptor(named: "clipbord") == nil)
    }

    @Test("descriptors는 토큰과 개수·순서가 일치한다")
    func descriptorsMirrorTokens() {
        #expect(registry.descriptors.map(\.tokenName) == registry.names)
    }

    @Test("모든 표준 토큰에 메타데이터가 있다")
    func everyStandardTokenHasMetadata() {
        for name in registry.names {
            let descriptor = registry.descriptor(named: name)
            #expect(descriptor != nil, "\(name) 에 메타데이터가 없다")
            #expect(descriptor?.summary.isEmpty == false, "\(name) 에 설명이 없다")
        }
    }

    // MARK: Provider 의존

    @Test("메타데이터의 Provider 의존은 토큰의 출처와 같다")
    func providerDependencyMatchesTokenSource() {
        for token in registry.tokens {
            #expect(token.descriptor.providerDependency == token.source,
                    "\(token.name) 의 두 값이 어긋난다")
        }
    }

    @Test("Provider 축별 토큰이 메타데이터로도 갈라진다", arguments: PromptTokenSource.allCases)
    func descriptorsSplitBySource(source: PromptTokenSource) {
        let byToken = Set(registry.tokens(from: source).map(\.name))
        let byDescriptor = Set(
            registry.descriptors.filter { $0.providerDependency == source }.map(\.tokenName)
        )
        #expect(byToken == byDescriptor)
        #expect(!byToken.isEmpty, "\(source.rawValue) 축의 토큰이 없다")
    }

    // MARK: Capability 메타데이터

    @Test("모든 capability 라벨이 실제 능력 이름과 일치한다")
    func capabilityHintsAreRealCapabilities() {
        // Prompt 계층은 EditionCapability 타입을 들 수 없다(아키텍처 가드).
        // 그래서 라벨은 문자열이고, 실제 능력과의 대응은 **이 테스트가** 지킨다.
        // 이것이 없으면 오타 난 라벨이 조용히 살아남아 도구 목록 생성에서 터진다.
        let real = Set(EditionCapability.allCases.map(\.rawValue))
        for descriptor in registry.descriptors {
            guard let hint = descriptor.capabilityHint else { continue }
            #expect(real.contains(hint), "\(descriptor.tokenName) 의 라벨 '\(hint)' 은 없는 능력이다")
        }
    }

    @Test("Provider 축별 라벨이 게이팅 대상 능력과 대응한다", arguments: [
        (PromptTokenSource.clipboard, EditionCapability.clipboardRead),
        (.selection, .selectionRead),
        (.screenshot, .captureRead),
        (.repository, .repositoryContext),
        (.workspace, .workspaceRead)
    ])
    func hintMatchesGatedCapability(source: PromptTokenSource, capability: EditionCapability) {
        // 게이팅(EditionCapabilities.gated)이 각 축에 대해 확인하는 능력과 같아야 한다.
        // 어긋나면 "이 토큰에 필요한 권한"이라는 안내가 거짓이 된다.
        #expect(source.capabilityHint == capability.rawValue)
    }

    @Test("시각 축은 어떤 형상에서도 닫히지 않으므로 라벨이 없다")
    func dateSourceHasNoCapability() {
        #expect(PromptTokenSource.date.capabilityHint == nil)
        for descriptor in registry.descriptors where descriptor.providerDependency == .date {
            #expect(descriptor.capabilityHint == nil, "\(descriptor.tokenName) 에 라벨이 붙었다")
        }
    }

    @Test("레지스트리가 광고하는 라벨은 중복 없이 사전순이다")
    func registryCapabilityHints() {
        #expect(registry.capabilityHints == [
            "captureRead", "clipboardRead", "repositoryContext", "selectionRead", "workspaceRead"
        ])
    }

    // MARK: 캐시 가능성

    @Test("표준 토큰은 전부 휘발성이다 — 모두 '지금의 무엇'을 가리킨다")
    func standardTokensAreVolatile() {
        for descriptor in registry.descriptors {
            #expect(!descriptor.supportsCaching, "\(descriptor.tokenName) 이 캐시 가능으로 표시됐다")
        }
    }

    @Test("분류는 Provider 축에서 유도된다", arguments: [
        (PromptTokenSource.clipboard, PromptTokenCategory.content),
        (.selection, .content),
        (.date, .moment),
        (.repository, .repository),
        (.screenshot, .capture),
        (.workspace, .workspace)
    ])
    func categoryIsDerivedFromSource(source: PromptTokenSource, category: PromptTokenCategory) {
        #expect(PromptTokenCategory(providerDependency: source) == category)
    }

    @Test("분류별 목록이 전체를 덮는다")
    func categoriesPartitionRegistry() {
        let grouped = PromptTokenCategory.allCases
            .flatMap { registry.descriptors(in: $0) }
            .map(\.tokenName)
        #expect(Set(grouped) == Set(registry.names))
        #expect(grouped.count == registry.names.count, "한 토큰이 두 분류에 들어갔다")
    }

    @Test("메타데이터를 명시하면 유도값을 덮는다")
    func explicitMetadataOverridesDerivation() {
        let token = PromptToken(
            name: "my.token",
            source: .date,
            summary: "사용자 정의",
            capabilityHint: "agentCLI",
            supportsCaching: true,
            category: .custom
        ) { _ in "값" }

        #expect(token.descriptor.capabilityHint == "agentCLI")
        #expect(token.descriptor.supportsCaching)
        #expect(token.descriptor.category == .custom)
        #expect(token.name == "my.token")
        #expect(token.source == .date, "기존 접근자가 메타데이터와 어긋난다")
        #expect(token.summary == "사용자 정의")
    }

    @Test("기존 생성자 형태가 그대로 동작한다 — 메타데이터는 유도된다")
    func legacyInitializerStillWorks() {
        let token = PromptToken(name: " Greeting ", source: .clipboard, summary: "인사") { _ in "안녕" }
        #expect(token.name == "greeting")
        #expect(token.descriptor.tokenName == "greeting")
        #expect(token.descriptor.capabilityHint == "clipboardRead")
        #expect(token.descriptor.category == .content)
        #expect(!token.descriptor.supportsCaching)
    }

    // MARK: 레지스트리 버전

    @Test("같은 내용이면 같은 버전이다")
    func sameContentSameVersion() {
        #expect(PromptTokenRegistry.standard.version == PromptTokenRegistry.makeStandard().version)
    }

    @Test("등록 순서는 버전에 영향을 주지 않는다")
    func versionIgnoresRegistrationOrder() {
        let a = PromptToken(name: "a", source: .date, summary: "가") { _ in nil }
        let b = PromptToken(name: "b", source: .clipboard, summary: "나") { _ in nil }
        #expect(PromptTokenRegistry([a, b]).version == PromptTokenRegistry([b, a]).version)
    }

    @Test("토큰을 추가하면 버전이 바뀐다")
    func versionChangesWhenTokenAdded() {
        let extended = PromptTokenRegistry.standard.registering(
            PromptToken(name: "extra", source: .date, summary: "추가") { _ in nil }
        )
        #expect(extended.version != PromptTokenRegistry.standard.version)
    }

    @Test("설명 문구만 다듬으면 버전은 그대로다")
    func versionIgnoresSummaryEdits() {
        let first = PromptTokenRegistry([
            PromptToken(name: "x", source: .date, summary: "첫 설명") { _ in nil }
        ])
        let second = PromptTokenRegistry([
            PromptToken(name: "x", source: .date, summary: "다듬은 설명") { _ in nil }
        ])
        #expect(first.version == second.version, "문구 수정이 모든 아티팩트를 낡게 만든다")
    }

    @Test("의미가 바뀌면 버전이 바뀐다", arguments: ["capability", "caching", "category", "source"])
    func versionReactsToMeaningfulChange(axis: String) {
        let base = PromptToken(name: "x", source: .date, summary: "설명") { _ in nil }
        let changed: PromptToken
        switch axis {
        case "capability":
            changed = PromptToken(
                name: "x", source: .date, summary: "설명", capabilityHint: "agentCLI"
            ) { _ in nil }
        case "caching":
            changed = PromptToken(
                name: "x", source: .date, summary: "설명", supportsCaching: true
            ) { _ in nil }
        case "category":
            changed = PromptToken(
                name: "x", source: .date, summary: "설명", category: .custom
            ) { _ in nil }
        default:
            changed = PromptToken(name: "x", source: .clipboard, summary: "설명") { _ in nil }
        }
        #expect(PromptTokenRegistry([base]).version != PromptTokenRegistry([changed]).version)
    }

    @Test("빈 레지스트리의 버전은 고정 문자열이다")
    func emptyRegistryVersion() {
        #expect(PromptTokenRegistry.empty.version == "r1-empty")
    }

    @Test("버전에 스키마 접두사가 붙는다 — 계산 방식이 바뀔 때를 구별한다")
    func versionHasSchemePrefix() {
        #expect(PromptTokenRegistry.standard.version.hasPrefix("r1-"))
        #expect(PromptTokenRegistry.standard.version.count == 3 + 16)
    }

    // MARK: 템플릿이 필요한 것

    @Test("템플릿이 쓰는 토큰의 메타데이터만 나온다")
    func templateReportsOnlyUsedDescriptors() {
        let template = PromptTemplate("{date} 에 {repo} 를 본다")
        #expect(template.requiredDescriptors().map(\.tokenName) == ["date", "repo"])
    }

    @Test("미지 토큰은 메타데이터가 없으므로 빠진다")
    func unknownTokensHaveNoDescriptor() {
        let template = PromptTemplate("{date} {nope}")
        #expect(template.requiredDescriptors().map(\.tokenName) == ["date"])
        #expect(template.unknownTokens() == ["nope"])
    }

    @Test("템플릿이 요구하는 라벨만 광고된다 — 필요한 Provider만 준비한다")
    func templateReportsOnlyNeededCapabilities() {
        #expect(PromptTemplate("{date} {time}").capabilityHints() == [],
                "시각만 쓰는 템플릿이 권한을 요구한다")
        #expect(PromptTemplate("{clipboard}").capabilityHints() == ["clipboardRead"])
        #expect(PromptTemplate("{repo}/{branch} — {selection}").capabilityHints()
                == ["repositoryContext", "selectionRead"])
    }

    @Test("표준 토큰만 쓰는 템플릿의 결과는 캐시할 수 없다")
    func standardTemplateResultIsNotCacheable() {
        let template = PromptTemplate("{date} {clipboard}")
        #expect(template.volatileTokens() == ["date", "clipboard"])
        #expect(template.cacheableTokens().isEmpty)
        #expect(!template.isResultCacheable())
    }

    @Test("정적 템플릿의 결과는 캐시할 수 있다 — 조회할 것이 없다")
    func staticTemplateResultIsCacheable() {
        #expect(PromptTemplate("고정 문구").isResultCacheable())
    }

    @Test("미지 토큰이 있으면 캐시 가능 여부를 판단하지 않는다")
    func unknownTokenBlocksCacheDecision() {
        #expect(!PromptTemplate("{nope}").isResultCacheable())
    }

    @Test("캐시 가능한 토큰만 쓰면 결과를 캐시할 수 있다")
    func cacheableOverlayMakesResultCacheable() {
        let registry = PromptTokenRegistry.standard.registering(
            PromptToken(name: "fixed", source: .screenshot, summary: "고정", supportsCaching: true) { _ in "값" }
        )
        let template = PromptTemplate("{fixed}")
        #expect(template.cacheableTokens(in: registry) == ["fixed"])
        #expect(template.isResultCacheable(in: registry))
    }
}
