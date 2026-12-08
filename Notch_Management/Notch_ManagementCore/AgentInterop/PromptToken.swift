import Foundation

// MARK: - Task 1 · 토큰 정의와 레지스트리

/// 토큰이 값을 얻어오는 Provider. **진단용 라벨이며 권한 판정이 아니다.**
///
/// # 왜 EditionCapability가 아닌가
/// 토큰이 capability를 들고 있으면, 렌더러가 그것을 보고 "이 형상에서 되는가"를
/// 판단하고 싶어진다. 그 순간 Edition 판정이 Provider Layer와 Prompt Layer 두 곳에
/// 생기고, 두 곳이 어긋나면 어느 쪽이 진실인지 알 수 없다.
///
/// 판정은 Provider Layer(`EditionCapabilities.gated`)에서 끝난다. 닫힌 Provider는
/// `editionRestricted`를 던지고, 렌더러는 **던져진 결과만** 보고 정책을 적용한다.
/// 이 라벨은 "어느 Provider 때문에 비었나"를 로그에 남기기 위한 것뿐이다.
enum PromptTokenSource: String, Sendable, CaseIterable, Codable {
    case clipboard
    case selection
    case screenshot
    case date
    case repository
    case workspace
}

// MARK: - PromptToken

/// 템플릿에 등장할 수 있는 토큰 하나의 정의.
///
/// # 왜 값 타입 + 클로저인가
/// 토큰마다 타입을 만들면(`ClipboardToken`, `BranchToken`, ...) 파일이 스무 개로 늘고,
/// 각 타입이 자기 Provider를 어떻게 부를지 따로 정하게 된다. 토큰은 대부분
/// "Provider 하나를 부르고 문자열 하나를 뽑는" 한 줄짜리 변환이다. 그 한 줄에
/// 타입 선언을 붙이는 것은 비용만 남는다.
///
/// # resolve의 반환값 규약
/// - `String` → 값이 있다.
/// - `nil` → **정상적 결측.** 클립보드가 비었거나, detached HEAD여서 브랜치가 없다.
///   오류가 아니므로 로그에 실패로 남지 않는다.
/// - `throw ProviderError` → 조회 자체가 실패했다.
///
/// 세 갈래를 두 갈래(값 / 실패)로 줄이면 "비었다"와 "못 읽었다"가 붕괴한다.
/// 그 구분이 곧 결측 정책의 입력이다.
struct PromptToken: Sendable {

    /// 값 생성을 제외한 모든 메타데이터.
    ///
    /// # 왜 메타데이터를 별도 값 타입으로 두는가
    /// 이 타입은 클로저를 들고 있어 `Equatable`이 될 수 없다. 그래서 토큰 자체로는
    /// 레지스트리의 내용을 해시해 버전을 만들 수 없다. 메타데이터만 값으로 떼어내면
    /// 그것이 가능해지고, `HandoffArtifact`가 "그때의 토큰 집합"을 기록할 수 있다.
    let descriptor: PromptTokenDescriptor

    /// 값을 만든다. Provider 접근은 `scope`를 통해서만 한다.
    let resolve: @Sendable (PromptResolutionScope) async throws -> String?

    /// 정규화된 이름. 소문자이며 중괄호를 포함하지 않는다.
    var name: String { descriptor.tokenName }

    /// 값의 출처 라벨.
    var source: PromptTokenSource { descriptor.providerDependency }

    /// 사람이 읽을 한 줄 설명. 설정 UI의 토큰 목록과 문서에 쓴다.
    var summary: String { descriptor.summary }

    init(
        descriptor: PromptTokenDescriptor,
        resolve: @escaping @Sendable (PromptResolutionScope) async throws -> String?
    ) {
        self.descriptor = descriptor
        self.resolve = resolve
    }

    /// 메타데이터를 풀어서 받는 편의 생성자.
    ///
    /// 기존 호출 형태(`name`·`source`·`summary` + 트레일링 클로저)를 그대로 유지한다.
    /// 새 필드는 전부 기본값을 가지므로, 메타데이터를 신경 쓰지 않는 토큰은
    /// 한 글자도 바꾸지 않아도 된다.
    init(
        name: String,
        source: PromptTokenSource,
        summary: String,
        capabilityHint: String? = nil,
        supportsCaching: Bool = false,
        category: PromptTokenCategory? = nil,
        resolve: @escaping @Sendable (PromptResolutionScope) async throws -> String?
    ) {
        self.init(
            descriptor: PromptTokenDescriptor(
                tokenName: name,
                summary: summary,
                providerDependency: source,
                capabilityHint: capabilityHint,
                supportsCaching: supportsCaching,
                category: category
            ),
            resolve: resolve
        )
    }
}

// MARK: - 이름 정규화

/// 토큰 이름의 표기 규칙. 파서와 레지스트리가 **같은 규칙**을 써야 한다.
///
/// 파서는 `{Clipboard}`를 만나고 레지스트리에는 `clipboard`가 등록돼 있다면,
/// 정규화가 한쪽에만 있으면 조회가 실패한다. 규칙을 한 지점에 둔다.
enum PromptTokenName {

    /// 이름에 허용되는 문자. 문자·숫자·`_`·`.`
    ///
    /// `.`을 허용하는 이유: `{repo.path}` 처럼 계층을 표현할 여지를 남긴다.
    /// 공백과 `-`는 배제한다 — 템플릿에서 토큰 경계를 눈으로 찾기 어려워진다.
    ///
    /// # 왜 ASCII로 제한하지 않는가
    /// 표준 토큰은 모두 영문이지만, 사용자 정의 토큰은 한글일 수 있다.
    /// ASCII로 제한하면 `{요약}` 같은 이름을 아예 등록할 수 없다.
    /// 반대로 허용해도 위험은 없다 — 등록되지 않은 이름은 미지 토큰으로 분류되고,
    /// 기본 정책은 그것을 원형(`{요약}`)으로 남기므로 리터럴로 쓴 경우와 결과가 같다.
    static func isValidCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "."
    }

    /// 대소문자를 무시하고, 앞뒤 공백을 제거한다.
    static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func isValid(_ normalizedName: String) -> Bool {
        !normalizedName.isEmpty && normalizedName.allSatisfy(isValidCharacter)
    }
}

// MARK: - PromptTokenRegistry

/// 이름 → 토큰 정의.
///
/// # 왜 파서가 이것을 모르는가
/// 파서가 레지스트리를 참조하면 **AST가 레지스트리에 종속된다.** 토큰을 하나 추가할 때
/// 캐시된 AST가 전부 무효가 되고, "이 템플릿이 어떤 레지스트리로 파싱됐나"를
/// 캐시 키에 넣어야 한다.
///
/// 파서는 구조만 본다(`{x}` 는 토큰 자리다). 그 이름이 알려진 토큰인지는 렌더 시점의
/// 질문이다. 그래서 레지스트리가 늘어나도 캐시된 AST는 유효하고, 미지 토큰은
/// 결측 정책의 한 갈래로 처리된다.
struct PromptTokenRegistry: Sendable {

    private let tokensByName: [String: PromptToken]

    /// 이 레지스트리의 내용 버전. 등록된 토큰 집합이 바뀌면 바뀐다.
    ///
    /// # 왜 내용에서 유도하는가
    /// 손으로 올리는 상수는 잊힌다. 토큰을 하나 추가하면서 버전을 안 올리면,
    /// 아티팩트에 적힌 버전은 "무엇도 보장하지 않는 숫자"가 된다.
    ///
    /// 반대로 Renderer의 버전은 손으로 올린다(`PromptEngineVersion.renderer`).
    /// 그쪽은 **코드**이므로 내용에서 유도할 방법이 없다. 데이터는 유도하고 코드는
    /// 선언한다 — 두 값의 계산 방식이 다른 이유다.
    ///
    /// # 왜 생성 시점에 계산하는가
    /// 레지스트리 생성은 드물고(앱 시작·확장 시 각 1회) 조회는 잦다.
    /// 아티팩트를 만들 때마다 17개 토큰을 다시 정렬해 해시할 이유가 없다.
    let version: String

    /// 같은 이름이 두 번 오면 **뒤에 온 것이 이긴다.**
    ///
    /// 표준 토큰 위에 사용자 정의 토큰을 덮어쓰는 것이 자연스러운 확장 방향이다.
    /// 충돌을 오류로 만들면 `standard.registering(...)` 이 실패 가능한 호출이 된다.
    init(_ tokens: [PromptToken]) {
        var map: [String: PromptToken] = [:]
        map.reserveCapacity(tokens.count)
        for token in tokens {
            map[token.name] = token
        }
        self.tokensByName = map
        self.version = Self.version(of: map)
    }

    /// 이름으로 찾는다. 대소문자·앞뒤 공백은 무시된다.
    func token(named name: String) -> PromptToken? {
        tokensByName[PromptTokenName.normalized(name)]
    }

    func contains(_ name: String) -> Bool {
        token(named: name) != nil
    }

    /// 등록된 모든 이름. 사전순 — 목록 UI와 테스트가 순서에 의존할 수 있어야 한다.
    var names: [String] {
        tokensByName.keys.sorted()
    }

    var tokens: [PromptToken] {
        names.compactMap { tokensByName[$0] }
    }

    /// 특정 Provider에서 값을 얻는 토큰들. 문서 생성과 진단에 쓴다.
    func tokens(from source: PromptTokenSource) -> [PromptToken] {
        tokens.filter { $0.source == source }
    }

    // MARK: 메타데이터 조회

    /// 이름으로 메타데이터만 찾는다. 값 생성 클로저를 들고 다니지 않아도 되는 경로용.
    func descriptor(named name: String) -> PromptTokenDescriptor? {
        token(named: name)?.descriptor
    }

    /// 등록된 모든 메타데이터. 이름 사전순.
    var descriptors: [PromptTokenDescriptor] {
        tokens.map(\.descriptor)
    }

    /// 분류별 목록. 설정 UI가 토큰을 묶어 보여줄 때.
    func descriptors(in category: PromptTokenCategory) -> [PromptTokenDescriptor] {
        descriptors.filter { $0.category == category }
    }

    /// 이 레지스트리가 광고하는 능력 라벨. 중복 없이 사전순.
    ///
    /// Task 3의 도구 목록이 "이 형상에서 무엇을 광고할 수 있는가"를 물을 때의 입력이다.
    var capabilityHints: [String] {
        Array(Set(descriptors.compactMap(\.capabilityHint))).sorted()
    }

    /// 토큰을 추가(또는 덮어쓰기)한 새 레지스트리.
    func registering(_ token: PromptToken) -> PromptTokenRegistry {
        PromptTokenRegistry(tokens + [token])
    }

    func registering(contentsOf added: [PromptToken]) -> PromptTokenRegistry {
        PromptTokenRegistry(tokens + added)
    }

    /// 토큰이 하나도 없는 레지스트리. 미지 토큰 정책을 검증할 때의 출발점.
    static let empty = PromptTokenRegistry([])

    // MARK: 내부

    /// 이름 사전순으로 정규 표현을 이어 붙여 지문을 낸다.
    ///
    /// 사전순으로 정렬하는 이유: 등록 **순서**는 레지스트리의 의미가 아니다.
    /// 같은 토큰 집합을 다른 순서로 등록했다고 다른 버전이 되면, 버전은 곧 무시된다.
    private static func version(of map: [String: PromptToken]) -> String {
        guard !map.isEmpty else { return "r1-empty" }
        let canonical = map.keys.sorted()
            .compactMap { map[$0]?.descriptor.canonicalDescription }
            .joined(separator: "\n")
        return "r1-\(PromptDigest.hex(canonical))"
    }
}
