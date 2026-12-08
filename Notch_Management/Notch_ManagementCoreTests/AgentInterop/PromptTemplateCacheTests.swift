import Foundation
import Testing

// MARK: - Task 2 · 컴파일 캐시

/// 상한이 1인 보관 정책. **프로토콜 분리가 실제로 성립하는지** 확인하기 위한 구현이다.
///
/// LRU를 프로덕션에 넣지 않기로 했지만, 넣어야 할 때 캐시 파사드와 렌더 경로를
/// 건드리지 않아도 되는지는 지금 확인할 수 있다. 이 스토어를 끼워 넣어 동작이
/// 유지되면, 나중의 LRU도 같은 자리에 들어간다.
private final class SingleEntryASTStore: PromptASTStore, @unchecked Sendable {

    private let lock = NSLock()
    private var entry: (source: String, ast: PromptTemplateAST)?
    private var evictions = 0

    func ast(forSource source: String) -> PromptTemplateAST? {
        lock.lock()
        defer { lock.unlock() }
        return entry?.source == source ? entry?.ast : nil
    }

    func insert(_ ast: PromptTemplateAST, forSource source: String) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = entry, existing.source != source { evictions += 1 }
        entry = (source, ast)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entry = nil
        evictions = 0
    }

    var storedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entry == nil ? 0 : 1
    }

    var evictionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return evictions
    }
}

@Suite("PromptTemplateCache — 같은 원본을 두 번 파싱하지 않는다")
struct PromptTemplateCacheTests {

    private let source = "리포지터리 {repo} 의 {branch} 에서 {clipboard} 를 검토해줘"

    @Test("첫 조회는 실패, 두 번째부터는 적중")
    func missThenHit() {
        let cache = PromptTemplateCache()

        _ = cache.ast(for: source)
        #expect(cache.statistics == PromptTemplateCacheStatistics(
            hits: 0, misses: 1, storedTemplates: 1, evictions: 0))

        _ = cache.ast(for: source)
        _ = cache.ast(for: source)
        #expect(cache.statistics == PromptTemplateCacheStatistics(
            hits: 2, misses: 1, storedTemplates: 1, evictions: 0))
    }

    @Test("적중한 AST는 직접 파싱한 결과와 같다 — 캐시는 의미를 바꾸지 않는다")
    func cachedASTEqualsFreshParse() {
        let cache = PromptTemplateCache()
        let cached = cache.ast(for: source)
        #expect(cached == PromptTemplateParser.parse(source))
        #expect(cache.ast(for: source) == PromptTemplateParser.parse(source))
    }

    @Test("캐시를 거친 템플릿은 직접 만든 템플릿과 완전히 같다")
    func compiledTemplateEqualsDirectTemplate() {
        let cache = PromptTemplateCache()
        #expect(cache.compiled(source) == PromptTemplate(source))
        #expect(cache.compiled(source).source == source, "원본이 보존되지 않았다")
    }

    @Test("서로 다른 원본은 각각 실패한다")
    func differentSourcesMissSeparately() {
        let cache = PromptTemplateCache()
        _ = cache.ast(for: "{clipboard}")
        _ = cache.ast(for: "{selection}")
        #expect(cache.statistics.misses == 2)
        #expect(cache.statistics.storedTemplates == 2)
    }

    @Test("공백 하나 차이는 다른 템플릿이다 — 원본이 키다")
    func whitespaceMakesDifferentKey() {
        let cache = PromptTemplateCache()
        _ = cache.ast(for: "{clipboard}")
        _ = cache.ast(for: "{clipboard} ")
        #expect(cache.statistics.misses == 2, "정규화된 키를 쓰면 원본이 손실된다")
        #expect(cache.statistics.hits == 0)
    }

    @Test("지문이 같아도 원본이 다르면 같은 항목으로 보지 않는다")
    func fingerprintIsNotTheKey() {
        // 지문은 사람이 읽는 짧은 이름이지 키가 아니다. 키가 되면 충돌 시
        // 다른 템플릿의 AST를 돌려주고, 그 버그는 추적이 사실상 불가능하다.
        let cache = PromptTemplateCache()
        _ = cache.ast(for: "{date}")
        #expect(cache.cachedAST(for: "{time}") == nil)
    }

    @Test("cachedAST는 계수기를 오염시키지 않는다")
    func peekDoesNotCount() {
        let cache = PromptTemplateCache()
        #expect(cache.cachedAST(for: source) == nil)
        #expect(cache.statistics.lookups == 0)
    }

    @Test("removeAll은 보관과 계수기를 모두 비운다")
    func removeAllResets() {
        let cache = PromptTemplateCache()
        _ = cache.ast(for: source)
        _ = cache.ast(for: source)
        cache.removeAll()
        #expect(cache.statistics == PromptTemplateCacheStatistics())
        #expect(cache.cachedAST(for: source) == nil)
    }

    @Test("AST는 불변이다 — 꺼낸 값은 이후 캐시 활동에 영향받지 않는다")
    func astIsImmutable() {
        let cache = PromptTemplateCache()
        let taken = cache.ast(for: source)
        let takenNodes = taken.nodes

        // 다른 템플릿을 컴파일하고, 캐시를 비우고, 같은 원본을 다시 컴파일한다.
        _ = cache.ast(for: "{clipboard}{selection}{date}")
        cache.removeAll()
        _ = cache.ast(for: source)

        #expect(taken.nodes == takenNodes, "꺼낸 AST의 내용이 바뀌었다")
        #expect(taken == PromptTemplateParser.parse(source))
    }

    @Test("AST는 값 타입이다 — 복사본을 바꿔도 원본이 남는다")
    func astHasValueSemantics() {
        let cache = PromptTemplateCache()
        let original = cache.ast(for: source)
        var copy = original
        copy = .empty
        #expect(original != copy)
        #expect(original.tokenNames == ["repo", "branch", "clipboard"])
        #expect(cache.cachedAST(for: source) == original, "보관된 값이 함께 바뀌었다")
    }

    @Test("적중률은 조회가 없으면 nil이다")
    func hitRateIsNilWithoutLookups() {
        let cache = PromptTemplateCache()
        #expect(cache.statistics.hitRate == nil)
        _ = cache.ast(for: source)
        _ = cache.ast(for: source)
        #expect(cache.statistics.hitRate == 0.5)
    }

    @Test("보관 정책을 갈아끼울 수 있다 — 상한이 있으면 축출이 보고된다")
    func storePolicyIsReplaceable() {
        let cache = PromptTemplateCache(store: SingleEntryASTStore())

        _ = cache.ast(for: "{date}")
        _ = cache.ast(for: "{time}")     // 축출
        _ = cache.ast(for: "{date}")     // 다시 실패 + 축출

        let stats = cache.statistics
        #expect(stats.hits == 0)
        #expect(stats.misses == 3)
        #expect(stats.storedTemplates == 1)
        #expect(stats.evictions == 2)
        // 정책이 바뀌어도 결과는 같다. 캐시는 성능의 문제이며 의미의 문제가 아니다.
        #expect(cache.ast(for: "{date}") == PromptTemplateParser.parse("{date}"))
    }

    @Test("정적 템플릿도 캐시된다")
    func staticTemplateIsCachedToo() {
        let cache = PromptTemplateCache()
        let text = "토큰이 없는 고정 문구"
        #expect(cache.ast(for: text).isStatic)
        _ = cache.ast(for: text)
        #expect(cache.statistics.hits == 1)
    }

    @Test("빈 원본도 항목으로 보관된다")
    func emptySourceIsStored() {
        let cache = PromptTemplateCache()
        #expect(cache.ast(for: "") == .empty)
        #expect(cache.statistics.storedTemplates == 1)
        _ = cache.ast(for: "")
        #expect(cache.statistics.hits == 1)
    }

    @Test("PromptTemplate.compiled는 전용 캐시를 쓸 수 있다")
    func templateFacadeUsesGivenCache() {
        let cache = PromptTemplateCache()
        let template = PromptTemplate.compiled(source, cache: cache)
        #expect(template == PromptTemplate(source))
        #expect(cache.statistics.misses == 1)
    }

    @Test("같은 원본의 지문은 항상 같다")
    func fingerprintIsStable() {
        #expect(PromptTemplate(source).fingerprint == PromptTemplate(source).fingerprint)
        #expect(PromptTemplate("{date}").fingerprint != PromptTemplate("{time}").fingerprint)
        #expect(PromptTemplate(source).fingerprint.count == 16)
    }

    @Test("캐시를 거친 렌더와 거치지 않은 렌더의 결과가 같다")
    func cachedRenderMatchesDirectRender() async throws {
        let context = MockProviderFactory.personalContext()
        let renderer = PromptTemplateRenderer(registry: .makeStandard(dateStyle: .utc))
        let cache = PromptTemplateCache()

        let direct = try await renderer.render("{date} · {repo}", in: context)
        let cached = try await renderer.render("{date} · {repo}", in: context, cache: cache)

        #expect(direct.text == cached.text)
        #expect(direct.diagnostics == cached.diagnostics)
        #expect(cache.statistics.misses == 1)
    }

    @Test("동시 조회에서도 결과가 같다")
    func concurrentLookupsAgree() async {
        let cache = PromptTemplateCache()
        let expected = PromptTemplateParser.parse(source)

        await withTaskGroup(of: PromptTemplateAST.self) { group in
            for _ in 0..<32 {
                group.addTask { cache.ast(for: source) }
            }
            for await result in group {
                #expect(result == expected)
            }
        }
        #expect(cache.statistics.lookups == 32)
        #expect(cache.statistics.storedTemplates == 1)
    }
}

// MARK: - Task 2 · 결정적 지문

@Suite("PromptDigest — 실행이 달라도 같은 값")
struct PromptDigestTests {

    @Test("FNV-1a 64비트 표준 시험값", arguments: [
        ("", "cbf29ce484222325"),
        ("a", "af63dc4c8601ec8c"),
        ("foobar", "85944171f73967e8")
    ])
    func matchesKnownVectors(input: String, expected: String) {
        // 표준 시험값에 고정한다. 구현을 바꿔도 이전 실행이 남긴 지문과 호환돼야 하고,
        // 그 호환성은 "우리 구현끼리 같다"로는 검증되지 않는다.
        #expect(PromptDigest.hex(input) == expected)
    }

    @Test("길이는 항상 16자다")
    func hexIsFixedWidth() {
        for text in ["", "a", "매우 긴 한글 문자열 " + String(repeating: "x", count: 500)] {
            #expect(PromptDigest.hex(text).count == 16)
        }
    }

    @Test("한 글자만 달라도 값이 달라진다")
    func differsOnSmallChange() {
        #expect(PromptDigest.hex("clipboard") != PromptDigest.hex("clipboarD"))
        #expect(PromptDigest.hex("clipboard") != PromptDigest.hex("clipboard "))
    }
}
