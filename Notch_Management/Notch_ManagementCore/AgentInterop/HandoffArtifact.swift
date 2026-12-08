import Foundation

// MARK: - Task 2 · HandoffArtifact

/// 아티팩트 식별자의 표기 규칙.
///
/// # 왜 별도 타입인가
/// 이 문자열은 **파일 이름의 일부가 된다.** `id`가 `"../../../.ssh/authorized_keys"`이면
/// 저장 경로가 컨테이너를 벗어난다. `FileStore.ensureDirectory`는 중간 디렉터리를
/// 조용히 만들어 주므로, 경로 검증을 하지 않으면 그 시도가 성공한다.
///
/// 방어를 저장 함수 안에 인라인으로 두면, 두 번째 저장 경로가 생길 때 빠뜨린다.
/// 규칙을 한 지점에 고정하고, 그 지점만 테스트한다.
///
/// # 왜 ASCII로 제한하는가
/// macOS 파일 시스템은 유니코드 이름을 정규화한다(NFD). `"café"`로 저장한 파일을
/// `"café"`(다른 합성 형태)로 찾으면 못 찾는 경우가 생긴다. 식별자는 사람이 읽는
/// 이름이 아니라 키이므로, 여기서 유니코드를 허용해 얻는 것이 없다.
enum HandoffArtifactID {

    /// 파일 이름 길이 한계(255바이트)에 접두사·확장자를 더해도 남는 여유.
    static let maxLength = 96

    /// 첫 글자는 영숫자여야 한다.
    ///
    /// # 왜 선행 점을 막는가
    /// `FileStore.recoverOrphans`는 `.`으로 시작하고 `.tmp-`/`.bak-`/`.del-`을 포함하는
    /// 파일을 트랜잭션 잔재로 보고 **지운다.** 점으로 시작하는 이름을 허용하면
    /// 언젠가 그 규칙과 충돌한다. 그리고 `..`를 원천 차단한다.
    static func isValid(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= maxLength else { return false }
        guard !raw.contains("..") else { return false }
        guard let first = raw.first, first.isASCII, first.isLetter || first.isNumber else {
            return false
        }
        return raw.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber
                    || character == "-" || character == "_" || character == ".")
        }
    }
}

// MARK: - HandoffArtifact

/// 캡처 한 장과 그 위의 주석을, 에이전트에게 넘길 수 있는 형태로 굳힌 기록.
///
/// # 무엇을 저장하는가
/// - 캡처 참조(경로·주석·시각) — 이미지 바이트가 아니라 경로다.
/// - 프롬프트를 **어떤 기준으로 만들 수 있는가**(`templateIdentity`).
/// - 생성 시각과 사용자 메모.
///
/// # 무엇을 저장하지 않는가
/// **완성된 프롬프트 문자열.** 두 가지 이유가 있다.
///
/// 1. 두 개의 진실이 생긴다. 템플릿을 고친 뒤 아티팩트를 열었을 때, 저장된 문자열과
///    지금 렌더한 문자열 중 무엇이 맞는지 답할 수 없다. 사용자는 자기가 고친 템플릿이
///    반영되지 않는 이유를 알 수 없다.
/// 2. 프롬프트에는 클립보드·선택 텍스트가 들어간다. 사용자가 지운 줄 아는 텍스트가
///    아티팩트 파일에 영구히 남는다.
///
/// 그래서 프롬프트는 **필요할 때 Renderer로 다시 만든다**(`derivedPrompt`).
/// 저장하는 것은 재현의 기준(`templateIdentity`)뿐이며, 그 기준이 지금과 다르면
/// `isStale(for:using:)`이 그 사실을 알려준다.
///
/// # 주석 순서에 대하여
/// 저장된 배열은 **입력 순서**를 유지한다. 사용자가 주석을 찍은 순서 자체가 정보다
/// (나중에 찍은 주석이 앞선 주석을 정정하는 경우가 있다). 읽기 순서(위→아래, 좌→우)는
/// 소비 시점에 `AnnotationOrdering`이 만든다. 저장 시점에 정렬해 버리면 원래 순서를
/// 되돌릴 수 없다.
struct HandoffArtifact: Equatable, Codable, Sendable {

    /// 현재 스키마 버전. 필드를 **제거하거나 의미를 바꿀 때만** 올린다.
    /// 필드 추가는 `decodeIfPresent`로 흡수되므로 버전을 올리지 않는다.
    static let currentSchemaVersion = 1

    let schemaVersion: Int

    /// 아티팩트 식별자. 파일 이름의 일부가 된다(`HandoffArtifactID` 참고).
    let id: String

    /// 넘길 캡처. 주석은 여기에 들어 있다.
    ///
    /// 주석을 별도 필드로 복제하지 않는 이유: 두 곳에 있으면 어느 쪽이 진실인지
    /// 물어야 하고, 편집 경로가 하나를 빠뜨리는 순간 둘이 어긋난다.
    let capture: CaptureReference

    /// 이 아티팩트의 프롬프트를 만들 때 쓰인 기준. 추적할 수 없으면 `nil`.
    let templateIdentity: PromptTemplateIdentity?

    /// 생성 시각.
    ///
    /// 주입받는다. 이 계층은 `Date()`를 부르지 않는다 — 시각을 코드가 정하면
    /// 테스트가 실행 시점에 의존하고, 같은 입력에 같은 결과를 얻을 수 없다.
    let createdAt: Date

    /// 사용자 메모. 주석과 달리 좌표가 없는 자유 서술.
    let note: String?

    init(
        id: String,
        capture: CaptureReference,
        templateIdentity: PromptTemplateIdentity? = nil,
        createdAt: Date,
        note: String? = nil,
        schemaVersion: Int = HandoffArtifact.currentSchemaVersion
    ) {
        self.id = id
        self.capture = capture
        self.templateIdentity = templateIdentity
        self.createdAt = createdAt
        self.note = note
        self.schemaVersion = schemaVersion
    }

    // MARK: 신원 기록

    /// 렌더에 쓸 템플릿·렌더러의 신원을 함께 기록하며 만든다.
    ///
    /// `templateID`를 넘기지 않으면 원본의 지문이 쓰인다. 즉석 템플릿도 식별자를 갖는다.
    ///
    /// # 왜 여기서 렌더하지 않는가
    /// 렌더는 Provider를 만진다. 아티팩트를 만드는 것만으로 클립보드를 읽거나
    /// 권한 대화상자가 뜨면, 저장 버튼의 의미가 사용자에게 설명되지 않는다.
    /// 만드는 것과 렌더하는 것은 다른 시점의 일이다.
    static func make(
        id: String,
        capture: CaptureReference,
        template: PromptTemplate,
        renderer: PromptTemplateRenderer = PromptTemplateRenderer(),
        createdAt: Date,
        note: String? = nil,
        templateID: String? = nil
    ) -> HandoffArtifact {
        let bound = renderer.with(
            registry: Self.registry(for: capture, artifactID: id, basedOn: renderer.registry)
        )
        return HandoffArtifact(
            id: id,
            capture: capture,
            templateIdentity: PromptTemplateIdentity(
                template: template, renderer: bound, templateID: templateID
            ),
            createdAt: createdAt,
            note: note
        )
    }

    /// 기록된 기준이 지금의 템플릿·렌더러와 다른가.
    ///
    /// 기준이 없는(구버전) 아티팩트는 **낡았다고 단정하지 않는다.** 모른다는 것과
    /// 다르다는 것은 다른 사실이고, 모름을 경고로 승격하면 경고는 곧 무시된다.
    func isStale(
        for template: PromptTemplate,
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) -> Bool {
        guard let identity = templateIdentity else { return false }
        let bound = renderer.with(
            registry: Self.registry(for: capture, artifactID: id, basedOn: renderer.registry)
        )
        return !identity.matches(template: template, renderer: bound)
    }

    /// 추적 정보가 있는가.
    var isTraceable: Bool { templateIdentity != nil }

    // MARK: 주석

    /// 읽기 순서(위→아래, 좌→우)로 정렬한 주석.
    ///
    /// 정렬 규칙은 `AnnotationOrdering` 하나에만 있다. Task 4의 MCP read 도구도
    /// 같은 규칙을 쓰므로, 두 경로가 사용자에게 같은 순서를 보여준다.
    var orderedAnnotations: [CaptureAnnotation] {
        AnnotationOrdering.sorted(capture.annotations)
    }

    /// 지시문으로 쓸 수 있는 주석 텍스트. 공백만 있는 주석은 빠진다.
    ///
    /// # 왜 빈 주석을 버리는가
    /// 사용자가 주석 핀을 찍고 텍스트를 비워 둔 경우다. 그것을 목록에 넣으면
    /// `"2. "` 같은 빈 항목이 프롬프트에 들어가고, 에이전트는 그 번호를 지시로
    /// 세면서 "두 번째 지시가 무엇인지" 되묻는다.
    var orderedInstructions: [String] {
        orderedAnnotations.compactMap { PromptTokenValue.nonBlank($0.text) }
    }

    /// 번호 매긴 지시문 목록. 쓸 만한 주석이 없으면 `nil`.
    ///
    /// **라벨 없는 캡처는 오류가 아니다.** 주석 없이 캡처만 넘기는 것은 정상적인
    /// 사용 방식이며("이 화면을 봐줘"), 그 경우 이 값은 `nil`이 되고 `{annotations}`
    /// 토큰은 정상적 결측으로 처리된다. 프롬프트는 계속 만들어진다.
    var instructionList: String? {
        PromptTokenValue.numberedList(orderedInstructions)
    }

    /// 쓸 만한 주석이 하나라도 있는가.
    var hasInstructions: Bool { !orderedInstructions.isEmpty }

    // MARK: 프롬프트 생성

    /// 이 아티팩트의 캡처에 묶인 토큰들.
    ///
    /// # 왜 오버레이가 필요한가
    /// 표준 `{capture.path}`·`{annotations}`는 *가장 최근* 캡처를 가리킨다. 아티팩트를
    /// 나중에 열어 프롬프트를 다시 만들 때 그 토큰들이 최근 캡처를 읽으면, 사용자는
    /// **다른 화면에 대한 지시문**을 받는다. 아티팩트는 특정 캡처에 대한 기록이므로,
    /// 그 캡처에 토큰을 고정한다.
    ///
    /// # 왜 Provider를 부르지 않는가
    /// 값이 이미 아티팩트 안에 있다. 조회할 것이 없으므로 `scope`를 쓰지 않는다.
    /// 그래서 이 토큰들은 캐시 가능하다(`supportsCaching == true`) — 캡처는 불변이고,
    /// 식별자가 다르면 다른 캡처다.
    static func promptTokens(
        for capture: CaptureReference,
        artifactID: String
    ) -> [PromptToken] {
        let ordered = AnnotationOrdering.sorted(capture.annotations)
        let numbered = PromptTokenValue.numberedList(ordered.map(\.text))
        let path = capture.imagePath.path
        let captureID = capture.id
        let bundleID = capture.sourceBundleID

        return [
            PromptToken(
                name: "capture.path",
                source: .screenshot,
                summary: "이 아티팩트가 가리키는 캡처 이미지의 파일 경로",
                supportsCaching: true
            ) { _ in
                PromptTokenValue.nonBlank(path)
            },
            PromptToken(
                name: "capture.id",
                source: .screenshot,
                summary: "이 아티팩트가 가리키는 캡처의 식별자",
                supportsCaching: true
            ) { _ in
                PromptTokenValue.nonBlank(captureID)
            },
            PromptToken(
                name: "capture.app",
                source: .screenshot,
                summary: "캡처 대상 앱의 번들 ID (전체 화면 캡처면 비어 있다)",
                supportsCaching: true
            ) { _ in
                PromptTokenValue.nonBlank(bundleID)
            },
            PromptToken(
                name: "annotations",
                source: .screenshot,
                summary: "이 아티팩트의 주석을 읽기 순서(위→아래, 좌→우)로 번호 매긴 목록",
                supportsCaching: true
            ) { _ in
                numbered
            },
            PromptToken(
                name: "handoff.id",
                source: .screenshot,
                summary: "아티팩트 식별자",
                supportsCaching: true
            ) { _ in
                PromptTokenValue.nonBlank(artifactID)
            }
        ]
    }

    /// 아티팩트 토큰을 얹은 레지스트리.
    static func registry(
        for capture: CaptureReference,
        artifactID: String,
        basedOn base: PromptTokenRegistry = .standard
    ) -> PromptTokenRegistry {
        base.registering(contentsOf: promptTokens(for: capture, artifactID: artifactID))
    }

    /// 이 아티팩트가 쓸 렌더러. 캡처에 묶인 토큰이 표준 토큰을 덮는다.
    func promptRenderer(
        basedOn renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) -> PromptTemplateRenderer {
        renderer.with(
            registry: Self.registry(for: capture, artifactID: id, basedOn: renderer.registry)
        )
    }

    /// 프롬프트를 **지금** 만든다.
    ///
    /// 저장된 문자열을 돌려주지 않는다. 항상 Renderer를 통과하므로, 결측 정책·진단·
    /// 심각도 분류가 다른 프롬프트 경로와 완전히 같다. 이 경로만 다른 규칙을 쓰면
    /// 사용자는 "노치에서 본 프롬프트와 에이전트가 받은 프롬프트가 다르다"를 겪는다.
    func derivedPrompt(
        _ template: PromptTemplate,
        in context: AgentContext,
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) async throws -> PromptRenderResult {
        try await template.render(in: context, using: promptRenderer(basedOn: renderer))
    }

    /// 최종 문자열만 필요할 때. 진단은 버려진다.
    func derivedPromptText(
        _ template: PromptTemplate,
        in context: AgentContext,
        using renderer: PromptTemplateRenderer = PromptTemplateRenderer()
    ) async throws -> String {
        try await derivedPrompt(template, in: context, using: renderer).text
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case capture
        case templateIdentity
        case createdAt
        case note
    }

    /// 구버전 JSON을 관용적으로 읽는다.
    ///
    /// `schemaVersion`이 없는 파일은 1로 본다. `templateIdentity`가 없는 파일은
    /// 추적 정보 없이 만들어진 것이므로 `nil`로 둔다 — 결측을 오류로 만들면
    /// 이 기능이 추가되기 전에 저장된 아티팩트를 전부 못 읽게 된다.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.id = try container.decode(String.self, forKey: .id)
        self.capture = try container.decode(CaptureReference.self, forKey: .capture)
        self.templateIdentity = try container.decodeIfPresent(
            PromptTemplateIdentity.self, forKey: .templateIdentity
        )
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.note = try container.decodeIfPresent(String.self, forKey: .note)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(capture, forKey: .capture)
        try container.encodeIfPresent(templateIdentity, forKey: .templateIdentity)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(note, forKey: .note)
    }
}
