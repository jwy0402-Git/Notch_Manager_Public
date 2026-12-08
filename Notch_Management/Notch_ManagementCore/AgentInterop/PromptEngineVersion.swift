import Foundation

// MARK: - Task 2 · 프롬프트 엔진 버전과 지문

/// 문자열 → 결정적 64비트 지문.
///
/// # 왜 Swift의 Hasher를 쓰지 않는가
/// `String.hashValue`는 **프로세스마다 다른 시드**로 계산된다. 앱을 재시작하면 같은
/// 템플릿이 다른 값을 갖는다. 그 값을 아티팩트에 적어 두면 "이 프롬프트가 그때와 같은
/// 템플릿에서 나왔는가"를 다음 실행에서 물을 수 없다. 추적을 위해 남긴 기록이
/// 재시작 한 번으로 무의미해진다.
///
/// FNV-1a는 짧고, 의존이 없고, **어느 실행에서도 같은 값**을 준다.
/// 암호학적 강도는 필요하지 않다 — 여기서 막아야 하는 것은 공격이 아니라 착각이다.
///
/// # 무엇을 하지 않는가
/// 이 지문을 **캐시 키로 쓰지 않는다.** 충돌하면 다른 템플릿의 AST를 돌려주게 되고,
/// 그 버그는 재현이 거의 불가능하다. 캐시는 원본 문자열 자체를 키로 쓴다
/// (`PromptTemplateCache` 참고). 지문은 사람과 로그가 읽을 **짧은 이름**일 뿐이다.
enum PromptDigest {

    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    /// UTF-8 바이트열에 대한 FNV-1a.
    static func fnv1a(_ text: String) -> UInt64 {
        var hash = offsetBasis
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return hash
    }

    /// 앞을 0으로 채운 16자리 소문자 16진수. 길이가 고정이라 로그에서 정렬된다.
    static func hex(_ text: String) -> String {
        let digits = String(fnv1a(text), radix: 16)
        guard digits.count < 16 else { return digits }
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}

// MARK: - 엔진 버전

/// 프롬프트 엔진의 동작 버전.
///
/// # 왜 손으로 올리는 상수인가
/// Renderer의 동작은 **코드**다. 코드에서 값을 유도하면(파일 해시 등) 주석 한 줄을
/// 고쳐도 버전이 바뀌고, 반대로 의미 있는 변경을 해도 버전이 그대로일 수 있다.
/// 반면 레지스트리의 내용은 **데이터**이므로 내용에서 유도한다
/// (`PromptTokenRegistry.version`). 두 값이 다른 방식으로 계산되는 이유가 이것이다.
enum PromptEngineVersion {

    /// 결측 정책·치환 규칙·진단 분류가 바뀌면 올린다.
    ///
    /// 이 값이 바뀌면 이전 버전으로 만들어진 `HandoffArtifact`의 프롬프트는
    /// 지금 다시 렌더할 때 다른 문자열이 될 수 있다. 그 사실을 추적하려고 기록한다.
    static let renderer = "1.0.0"
}

// MARK: - 템플릿 신원

/// "이 프롬프트가 어떤 기준으로 만들어졌는가"를 세 값으로 고정한다.
///
/// # 왜 프롬프트 문자열을 저장하지 않는가
/// 저장하면 두 개의 진실이 생긴다. 템플릿을 고친 뒤 아티팩트를 다시 열었을 때,
/// 저장된 문자열과 지금 렌더한 문자열 중 무엇을 보여줄지 답이 없다. 게다가 프롬프트에는
/// 클립보드 내용이 들어간다 — 사용자가 지운 줄 아는 텍스트가 디스크에 남는다.
///
/// 그래서 프롬프트는 **필요할 때 다시 만들고**(`HandoffArtifact.derivedPrompt`),
/// 저장하는 것은 "무엇으로 만들 수 있는가"뿐이다. 세 값이 지금과 다르면
/// `matches(template:renderer:)`가 `false`가 되고, 소비 측은 그 사실을 사용자에게
/// 알릴 수 있다.
struct PromptTemplateIdentity: Equatable, Hashable, Codable, Sendable {

    /// 템플릿 식별자. 설정에 저장된 템플릿이면 그 ID, 즉석 템플릿이면 원본의 지문.
    let templateID: String

    /// 원본 문자열의 지문. **항상 내용에서 계산된다.**
    ///
    /// # 왜 식별자와 따로 두는가
    /// 설정에 저장된 템플릿은 사용자가 편집해도 ID가 그대로다. 그것이 ID의 목적이다.
    /// 그런데 그러면 ID만으로는 "내용이 그때와 같은가"를 물을 수 없고, 추적 정보로서의
    /// 값이 사라진다. 반대로 지문만 두면 "어느 템플릿인가"를 잃는다.
    ///
    /// 두 질문이 다르므로 두 값을 둔다. 즉석 템플릿에서는 둘이 같은 값이 된다.
    let templateFingerprint: String

    /// 렌더러 동작 버전.
    let rendererVersion: String

    /// 토큰 레지스트리 내용 버전.
    let tokenRegistryVersion: String

    init(
        templateID: String,
        templateFingerprint: String? = nil,
        rendererVersion: String = PromptEngineVersion.renderer,
        tokenRegistryVersion: String
    ) {
        self.templateID = templateID
        self.templateFingerprint = templateFingerprint ?? templateID
        self.rendererVersion = rendererVersion
        self.tokenRegistryVersion = tokenRegistryVersion
    }

    /// 실제로 렌더에 쓸 템플릿과 렌더러에서 신원을 뽑는다.
    ///
    /// `templateID`를 넘기지 않으면 원본 문자열의 지문을 쓴다. 즉석 템플릿도
    /// 식별자를 갖게 되며, 같은 원본이면 어느 실행에서도 같은 값이 된다.
    init(
        template: PromptTemplate,
        renderer: PromptTemplateRenderer,
        templateID: String? = nil
    ) {
        let fingerprint = template.fingerprint
        self.init(
            templateID: templateID ?? fingerprint,
            templateFingerprint: fingerprint,
            rendererVersion: PromptTemplateRenderer.version,
            tokenRegistryVersion: renderer.registry.version
        )
    }

    /// 지금의 템플릿·렌더러가 이 신원과 같은가.
    ///
    /// 식별자는 보존하고 나머지를 다시 계산해 비교한다. 식별자까지 다시 계산하면
    /// 설정에 저장된 템플릿(명시적 ID)이 항상 다르다고 나온다.
    func matches(template: PromptTemplate, renderer: PromptTemplateRenderer) -> Bool {
        self == PromptTemplateIdentity(
            template: template, renderer: renderer, templateID: templateID
        )
    }

    /// 로그 한 줄.
    var diagnosticDescription: String {
        "[Prompt] template=\(templateID) fingerprint=\(templateFingerprint) "
            + "renderer=\(rendererVersion) registry=\(tokenRegistryVersion)"
    }

    private enum CodingKeys: String, CodingKey {
        case templateID = "templateId"
        case templateFingerprint
        case rendererVersion
        case tokenRegistryVersion
    }

    /// 지문이 없는(이 필드가 추가되기 전의) 기록을 관용적으로 읽는다.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let identifier = try container.decode(String.self, forKey: .templateID)
        self.templateID = identifier
        self.templateFingerprint = try container.decodeIfPresent(
            String.self, forKey: .templateFingerprint
        ) ?? identifier
        self.rendererVersion = try container.decode(String.self, forKey: .rendererVersion)
        self.tokenRegistryVersion = try container.decode(
            String.self, forKey: .tokenRegistryVersion
        )
    }
}
