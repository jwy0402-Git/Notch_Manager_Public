import Foundation

// MARK: - Task 2 · 컴파일 캐시

/// 파싱된 AST의 보관소. **보관 정책의 경계**다.
///
/// # 왜 프로토콜로 분리하는가
/// 지금 필요한 정책은 "모두 보관"이다. 템플릿은 수십 개 수준이고, AST는 노드 배열
/// 하나짜리 값이다. 여기에 LRU를 먼저 넣으면 검증할 수 없는 복잡도만 남는다.
///
/// 그러나 사용자 정의 템플릿이 늘거나 미리보기가 타이핑마다 새 원본을 만들면
/// 상한이 필요해진다. 그때 바뀌어야 하는 것은 **보관 정책 하나**여야 한다.
/// 캐시 파사드(`PromptTemplateCache`)와 그것을 쓰는 렌더 경로는 그대로 두고,
/// 이 프로토콜의 다른 구현(`LRUPromptASTStore`)을 끼우면 끝나야 한다.
///
/// # 왜 키가 원본 문자열인가
/// 지문(해시)을 키로 쓰면 충돌 시 **다른 템플릿의 AST**를 돌려준다. 프롬프트가
/// 엉뚱한 내용으로 렌더되는데 원인은 지문 충돌이므로, 재현도 추적도 사실상 불가능하다.
///
/// 원본을 키로 두면 `Dictionary`가 해시로 버킷을 찾고 마지막에 `==`로 확인한다.
/// 해시의 속도를 얻으면서 충돌 위험은 사라진다. "Source → Hash → AST" 파이프라인의
/// 해시 단계는 `Dictionary`가 수행하는 것이며, 그것을 손으로 다시 만들 이유가 없다.
protocol PromptASTStore: AnyObject, Sendable {

    /// 보관된 AST. 없으면 `nil`.
    func ast(forSource source: String) -> PromptTemplateAST?

    /// 보관한다. 같은 원본이 이미 있으면 덮어쓴다(값이 같으므로 결과는 동일하다).
    func insert(_ ast: PromptTemplateAST, forSource source: String)

    /// 전부 버린다. 파서 문법이 바뀌는 경우와 테스트에서 쓴다.
    func removeAll()

    /// 현재 보관 중인 항목 수.
    var storedCount: Int { get }

    /// 정책에 의해 버려진 누적 항목 수. 상한이 없는 구현은 항상 0이다.
    var evictionCount: Int { get }
}

// MARK: - 무제한 보관

/// 상한 없이 전부 보관하는 기본 정책.
///
/// # 왜 잠금을 쓰는가
/// 프롬프트 미리보기(메인 스레드)와 실제 렌더(백그라운드 Task)가 같은 캐시를 본다.
/// `actor`로 만들면 조회가 `await`가 되고, 동기 초기화 경로(`PromptTemplate(_:)`)에서
/// 캐시를 쓸 수 없게 된다. 보관소가 하는 일은 사전 조회 한 번이므로, 짧은 임계 구역이
/// 액터 홉보다 저렴하고 호출 형태도 바꾸지 않는다.
final class UnboundedPromptASTStore: PromptASTStore, @unchecked Sendable {

    private let lock = NSLock()
    private var storage: [String: PromptTemplateAST] = [:]

    init() {}

    func ast(forSource source: String) -> PromptTemplateAST? {
        lock.lock()
        defer { lock.unlock() }
        return storage[source]
    }

    func insert(_ ast: PromptTemplateAST, forSource source: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[source] = ast
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }

    var storedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    /// 버리지 않는 정책이므로 항상 0이다.
    var evictionCount: Int { 0 }
}

// MARK: - 통계

/// 캐시가 실제로 일을 하고 있는지 확인하기 위한 계수기.
///
/// 캐시는 **결과를 바꾸지 않는다.** 그래서 잘못 구현해도 테스트가 통과한다
/// (매번 다시 파싱해도 AST는 같다). 적중/실패를 세지 않으면 캐시가 죽어 있는 것을
/// 알아낼 방법이 없다.
struct PromptTemplateCacheStatistics: Equatable, Sendable {

    /// 보관된 AST를 재사용한 횟수.
    var hits: Int
    /// 파서를 실제로 돌린 횟수.
    var misses: Int
    /// 현재 보관 중인 템플릿 수.
    var storedTemplates: Int
    /// 정책에 의해 버려진 누적 항목 수.
    var evictions: Int

    init(hits: Int = 0, misses: Int = 0, storedTemplates: Int = 0, evictions: Int = 0) {
        self.hits = hits
        self.misses = misses
        self.storedTemplates = storedTemplates
        self.evictions = evictions
    }

    /// 조회 총 횟수.
    var lookups: Int { hits + misses }

    /// 적중률. 조회가 없었다면 `nil` — 0으로 답하면 "캐시가 나쁘다"로 오독된다.
    var hitRate: Double? {
        guard lookups > 0 else { return nil }
        return Double(hits) / Double(lookups)
    }

    var diagnosticDescription: String {
        "[Prompt] cache hits=\(hits) misses=\(misses) stored=\(storedTemplates) evicted=\(evictions)"
    }
}

// MARK: - 캐시 파사드

/// 같은 원본을 두 번 파싱하지 않게 한다.
///
/// # 왜 필요한가
/// 노치 UI의 프롬프트 미리보기는 **타이핑마다** 갱신된다. 갱신 한 번이 파싱 한 번이면
/// 사용자가 문장 하나를 쓰는 동안 수십 번 파싱한다. 파싱은 문자 단위 순회이므로
/// 짧은 템플릿에서는 싸지만, 캡처 주석과 코드 블록이 섞인 긴 템플릿에서는 그렇지 않다.
///
/// # 왜 결과가 안전한가
/// `PromptTemplateAST`는 `let`만 가진 값 타입이고 노드도 값이다. 보관된 AST를
/// 여러 호출자가 동시에 들고 가도 서로의 것을 바꿀 수 없다. 게다가 AST는
/// 레지스트리와 Provider를 모르므로, 토큰이 추가되거나 클립보드가 바뀌어도 낡지 않는다.
/// **낡을 수 있는 것을 담지 않는 것**이 이 캐시가 성립하는 유일한 근거다.
///
/// # 외부 API는 바뀌지 않는다
/// `PromptTemplate(_:)`·`PromptTemplateRenderer.render(_:in:)`의 시그니처와 동작은
/// 그대로다. 캐시를 쓰고 싶은 호출자만 `compiled(_:)`를 부른다. 캐시가 비어 있거나
/// 꺼져 있어도 결과는 동일하다 — 캐시는 성능의 문제이며 의미의 문제가 아니다.
///
/// # 동시성에 대하여
/// 두 스레드가 같은 원본에서 동시에 실패하면 파싱이 두 번 일어난다. 파서는 순수
/// 함수이므로 결과는 같고, 통계에는 실패 2회로 정확히 기록된다. 이 창을 없애려면
/// 파싱 중에도 잠금을 유지해야 하는데, 그러면 서로 다른 템플릿의 파싱이 직렬화된다.
/// 드문 중복 작업이 상시 직렬화보다 싸다.
final class PromptTemplateCache: @unchecked Sendable {

    /// 프로세스 공용 캐시. 미리보기와 렌더가 같은 보관소를 보게 한다.
    static let shared = PromptTemplateCache()

    private let store: any PromptASTStore
    private let lock = NSLock()
    private var hits = 0
    private var misses = 0

    init(store: any PromptASTStore = UnboundedPromptASTStore()) {
        self.store = store
    }

    // MARK: 조회

    /// 원본에 대응하는 AST. 보관돼 있으면 재사용하고, 없으면 파싱해 보관한다.
    func ast(for source: String) -> PromptTemplateAST {
        if let cached = store.ast(forSource: source) {
            recordHit()
            return cached
        }
        recordMiss()
        let parsed = PromptTemplateParser.parse(source)
        store.insert(parsed, forSource: source)
        return parsed
    }

    /// 캐시된 AST로 만든 템플릿. `PromptTemplate(source)`와 **결과가 같다.**
    func compiled(_ source: String) -> PromptTemplate {
        PromptTemplate(source: source, ast: ast(for: source))
    }

    /// 보관 없이 들여다본다. 테스트가 적중/실패를 오염시키지 않고 상태를 확인할 때.
    func cachedAST(for source: String) -> PromptTemplateAST? {
        store.ast(forSource: source)
    }

    // MARK: 관리

    func removeAll() {
        store.removeAll()
        lock.lock()
        defer { lock.unlock() }
        hits = 0
        misses = 0
    }

    var statistics: PromptTemplateCacheStatistics {
        lock.lock()
        let (hitCount, missCount) = (hits, misses)
        lock.unlock()
        return PromptTemplateCacheStatistics(
            hits: hitCount,
            misses: missCount,
            storedTemplates: store.storedCount,
            evictions: store.evictionCount
        )
    }

    // MARK: 내부

    private func recordHit() {
        lock.lock()
        hits += 1
        lock.unlock()
    }

    private func recordMiss() {
        lock.lock()
        misses += 1
        lock.unlock()
    }
}

// MARK: - 템플릿 편의

extension PromptTemplate {

    /// 캐시를 통해 컴파일한다. 캐시를 넘기지 않으면 프로세스 공용 캐시를 쓴다.
    static func compiled(
        _ source: String,
        cache: PromptTemplateCache = .shared
    ) -> PromptTemplate {
        cache.compiled(source)
    }

    /// 원본의 결정적 지문. 즉석 템플릿의 식별자로 쓴다.
    var fingerprint: String {
        PromptDigest.hex(source)
    }
}
