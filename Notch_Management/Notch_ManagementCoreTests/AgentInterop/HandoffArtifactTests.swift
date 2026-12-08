import Foundation
import Testing

// MARK: - Task 2 · 픽스처

enum HandoffFixture {

    static let createdAt = ProviderFixture.referenceDate

    /// 읽기 순서와 입력 순서가 **다른** 주석 묶음.
    ///
    /// 두 순서가 같으면 정렬이 동작하는지 알 수 없다.
    static let scatteredAnnotations = [
        ProviderFixture.annotation("아래 왼쪽", x: 0.10, y: 0.80),
        ProviderFixture.annotation("위 오른쪽", x: 0.90, y: 0.10),
        ProviderFixture.annotation("위 왼쪽", x: 0.12, y: 0.11)
    ]

    static func capture(
        id: String = "cap-1",
        annotations: [CaptureAnnotation] = scatteredAnnotations,
        bundleID: String? = "com.example.App"
    ) -> CaptureReference {
        ProviderFixture.capture(
            id: id,
            path: "/tmp/notch-test/\(id).png",
            annotations: annotations,
            bundleID: bundleID
        )
    }

    static func artifact(
        id: String = "h-001",
        capture: CaptureReference? = nil,
        identity: PromptTemplateIdentity? = nil,
        note: String? = "리뷰 요청"
    ) -> HandoffArtifact {
        HandoffArtifact(
            id: id,
            capture: capture ?? Self.capture(),
            templateIdentity: identity,
            createdAt: createdAt,
            note: note
        )
    }

    static let template = PromptTemplate(
        "{capture.path} 를 보고 다음을 처리해줘:\n{annotations}"
    )

    static func renderer() -> PromptTemplateRenderer {
        PromptTemplateRenderer(registry: .makeStandard(dateStyle: .utc))
    }
}

// MARK: - Task 2 · 식별자 방어

@Suite("HandoffArtifactID — 식별자가 경로가 된다")
struct HandoffArtifactIDTests {

    @Test("정상 식별자", arguments: [
        "h-001", "handoff_2026-07-31", "abc123", "a", "cap.1", "A9"
    ])
    func validIdentifiers(id: String) {
        #expect(HandoffArtifactID.isValid(id), "'\(id)' 이 거부됐다")
    }

    @Test("경로를 벗어나려는 식별자", arguments: [
        "..", "../evil", "a/../b", "a/b", "/etc/passwd", "..\\evil",
        ".hidden", ".", "", " ", "a b", "a\u{0}b", "한글", "a$b", "a:b",
        "a\nb", "-leading-dash", "_leading-underscore"
    ])
    func invalidIdentifiers(id: String) {
        #expect(!HandoffArtifactID.isValid(id), "'\(id)' 이 통과했다")
    }

    @Test("너무 긴 식별자는 거부된다")
    func lengthLimit() {
        #expect(HandoffArtifactID.isValid(String(repeating: "a", count: 96)))
        #expect(!HandoffArtifactID.isValid(String(repeating: "a", count: 97)))
    }

    @Test("선행 점을 막는 이유는 FileStore의 잔재 정리 규칙과 충돌하기 때문이다")
    func leadingDotIsRejected() {
        // `.name.tmp-…` 형태를 트랜잭션 잔재로 보고 지우는 규칙이 있다.
        #expect(!HandoffArtifactID.isValid(".h-001"))
    }
}

// MARK: - Task 2 · 주석 순서와 라벨 없는 캡처

@Suite("HandoffArtifact — 주석은 저장 순서, 소비는 읽기 순서")
struct HandoffArtifactAnnotationTests {

    @Test("저장된 배열은 입력 순서를 유지한다")
    func storageKeepsInputOrder() {
        let artifact = HandoffFixture.artifact()
        #expect(artifact.capture.annotations.map(\.text)
                == ["아래 왼쪽", "위 오른쪽", "위 왼쪽"])
    }

    @Test("소비 시점에 읽기 순서(위→아래, 좌→우)로 정렬된다")
    func consumptionUsesReadingOrder() {
        #expect(HandoffFixture.artifact().orderedAnnotations.map(\.text)
                == ["위 왼쪽", "위 오른쪽", "아래 왼쪽"])
    }

    @Test("정렬 규칙은 AnnotationOrdering 하나에서만 나온다")
    func orderingDelegatesToSharedRule() {
        let artifact = HandoffFixture.artifact()
        #expect(artifact.orderedAnnotations
                == AnnotationOrdering.sorted(artifact.capture.annotations))
    }

    @Test("지시문 목록은 번호가 매겨진다")
    func instructionListIsNumbered() {
        #expect(HandoffFixture.artifact().instructionList == """
            1. 위 왼쪽
            2. 위 오른쪽
            3. 아래 왼쪽
            """)
    }

    @Test("주석이 없는 캡처는 오류가 아니다 — 지시문만 비어 있다")
    func captureWithoutAnnotations() {
        let artifact = HandoffFixture.artifact(capture: HandoffFixture.capture(annotations: []))
        #expect(artifact.orderedAnnotations.isEmpty)
        #expect(artifact.orderedInstructions.isEmpty)
        #expect(artifact.instructionList == nil)
        #expect(!artifact.hasInstructions)
    }

    @Test("라벨이 비어 있는 주석은 지시문에서 빠진다")
    func blankLabelsAreDropped() {
        let artifact = HandoffFixture.artifact(capture: HandoffFixture.capture(annotations: [
            ProviderFixture.annotation("첫 지시", x: 0.1, y: 0.1),
            ProviderFixture.annotation("   \n ", x: 0.5, y: 0.2),
            ProviderFixture.annotation("", x: 0.5, y: 0.3),
            ProviderFixture.annotation("둘째 지시", x: 0.1, y: 0.4)
        ]))

        #expect(artifact.orderedAnnotations.count == 4, "핀 자체는 보존돼야 한다")
        #expect(artifact.orderedInstructions == ["첫 지시", "둘째 지시"])
        #expect(artifact.instructionList == "1. 첫 지시\n2. 둘째 지시",
                "빈 항목이 번호를 차지하면 에이전트가 없는 지시를 되묻는다")
    }

    @Test("라벨이 전부 비어 있으면 지시문이 없는 것과 같다")
    func allBlankLabelsMeanNoInstructions() {
        let artifact = HandoffFixture.artifact(capture: HandoffFixture.capture(annotations: [
            ProviderFixture.annotation("  ", x: 0.1, y: 0.1),
            ProviderFixture.annotation("", x: 0.2, y: 0.2)
        ]))
        #expect(artifact.instructionList == nil)
        #expect(!artifact.hasInstructions)
    }

    @Test("같은 줄의 주석은 좌→우로, 동률은 입력 순서로")
    func sameRowIsOrderedLeftToRight() {
        let artifact = HandoffFixture.artifact(capture: HandoffFixture.capture(annotations: [
            ProviderFixture.annotation("오른쪽", x: 0.9, y: 0.500),
            ProviderFixture.annotation("가운데", x: 0.5, y: 0.515),   // 허용오차 안 = 같은 줄
            ProviderFixture.annotation("왼쪽", x: 0.1, y: 0.505)
        ]))
        #expect(artifact.orderedInstructions == ["왼쪽", "가운데", "오른쪽"])
    }
}

// MARK: - Task 2 · 프롬프트는 저장하지 않고 렌더한다

@Suite("HandoffArtifact — 프롬프트는 Renderer가 만든다")
struct HandoffArtifactPromptTests {

    @Test("프롬프트는 아티팩트의 캡처에 묶인다 — 최근 캡처가 아니다")
    func promptBindsToArtifactCapture() async throws {
        // Provider는 다른 캡처를 최신으로 들고 있다. 아티팩트를 나중에 열었을 때
        // 그 캡처가 새어 들어오면 사용자는 다른 화면에 대한 지시문을 받는다.
        let context = MockProviderFactory.personalContext().replacingProviders(
            screenshot: MockScreenshotProvider(
                latest: ProviderFixture.capture(
                    id: "cap-latest",
                    path: "/tmp/notch-test/cap-latest.png",
                    annotations: [ProviderFixture.annotation("최근 캡처의 주석", x: 0.5, y: 0.5)]
                )
            )
        )
        let artifact = HandoffFixture.artifact()
        let result = try await artifact.derivedPrompt(
            HandoffFixture.template, in: context, using: HandoffFixture.renderer()
        )

        #expect(result.text.contains("/tmp/notch-test/cap-1.png"))
        #expect(!result.text.contains("cap-latest"), "최근 캡처가 새어 들어왔다")
        #expect(result.text.contains("1. 위 왼쪽"))
        #expect(!result.text.contains("최근 캡처의 주석"))
        #expect(result.isComplete)
    }

    @Test("아티팩트 토큰은 Provider를 부르지 않는다")
    func artifactTokensDoNotTouchProviders() async throws {
        let log = ProviderCallLog()
        let context = MockProviderFactory.personalContext(log: log)
        _ = try await HandoffFixture.artifact().derivedPrompt(
            HandoffFixture.template, in: context, using: HandoffFixture.renderer()
        )
        #expect(log.calls.isEmpty, "값이 이미 아티팩트 안에 있는데 조회가 일어났다")
    }

    @Test("표준 토큰은 그대로 동작한다 — 오버레이는 캡처 토큰만 덮는다")
    func standardTokensStillWork() async throws {
        let artifact = HandoffFixture.artifact()
        let template = PromptTemplate("{date} · {repo} · {capture.id}")
        let text = try await artifact.derivedPromptText(
            template,
            in: MockProviderFactory.personalContext(),
            using: HandoffFixture.renderer()
        )
        #expect(text == "2026-07-31 · Notch_Manager · cap-1")
    }

    @Test("아티팩트 전용 토큰이 추가된다")
    func artifactAddsItsOwnTokens() async throws {
        let artifact = HandoffFixture.artifact(id: "h-042")
        let text = try await artifact.derivedPromptText(
            PromptTemplate("{handoff.id} / {capture.app}"),
            in: MockProviderFactory.personalContext(),
            using: HandoffFixture.renderer()
        )
        #expect(text == "h-042 / com.example.App")
    }

    @Test("전체 화면 캡처는 앱 번들 ID가 결측이다")
    func fullScreenCaptureHasNoBundleID() async throws {
        let artifact = HandoffFixture.artifact(
            capture: HandoffFixture.capture(bundleID: nil)
        )
        let result = try await artifact.derivedPrompt(
            PromptTemplate("[{capture.app}]"),
            in: MockProviderFactory.personalContext(),
            using: HandoffFixture.renderer()
        )
        #expect(result.text == "[]", "기본 정책은 정상 결측을 조용히 비운다")
        #expect(result.records.map(\.code) == [.tokenAbsent])
    }

    @Test("주석 없는 아티팩트도 프롬프트가 만들어진다 — fail-soft")
    func promptSurvivesMissingAnnotations() async throws {
        let artifact = HandoffFixture.artifact(
            capture: HandoffFixture.capture(annotations: [])
        )
        let result = try await artifact.derivedPrompt(
            HandoffFixture.template,
            in: MockProviderFactory.personalContext(),
            using: HandoffFixture.renderer()
        )

        #expect(result.text.contains("/tmp/notch-test/cap-1.png"))
        #expect(result.text.hasSuffix("처리해줘:\n"), "주석 자리만 비어야 한다")
        #expect(result.records.map(\.code) == [.tokenResolved, .tokenAbsent])
        #expect(result.highestSeverity == .info, "라벨 없는 캡처는 경고가 아니다")
    }

    @Test("아티팩트 토큰은 캐시 가능으로 표시된다 — 캡처는 불변이다")
    func artifactTokensAreCacheable() {
        let registry = HandoffArtifact.registry(
            for: HandoffFixture.capture(), artifactID: "h-001"
        )
        for name in ["capture.path", "capture.id", "capture.app", "annotations", "handoff.id"] {
            #expect(registry.descriptor(named: name)?.supportsCaching == true,
                    "\(name) 이 휘발성으로 표시됐다")
        }
        // 표준 레지스트리의 같은 이름은 휘발성이다(최근 캡처를 가리키므로).
        #expect(PromptTokenRegistry.standard.descriptor(named: "capture.path")?.supportsCaching
                == false)
    }

    @Test("오버레이 레지스트리는 표준 토큰을 잃지 않는다")
    func overlayKeepsStandardTokens() {
        let registry = HandoffArtifact.registry(
            for: HandoffFixture.capture(), artifactID: "h-001"
        )
        #expect(registry.contains("date"))
        #expect(registry.contains("clipboard"))
        #expect(registry.names.count == PromptTokenRegistry.standard.names.count + 2,
                "capture.app 과 handoff.id 두 개만 늘어야 한다")
    }
}

// MARK: - Task 2 · 신원 메타데이터

@Suite("HandoffArtifact — 어떤 기준으로 만들어졌는지 기록한다")
struct HandoffArtifactIdentityTests {

    @Test("make는 세 값을 함께 기록한다")
    func makeRecordsIdentity() throws {
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        let identity = try #require(artifact.templateIdentity)

        #expect(identity.templateID == HandoffFixture.template.fingerprint)
        #expect(identity.templateFingerprint == HandoffFixture.template.fingerprint)
        #expect(identity.rendererVersion == PromptEngineVersion.renderer)
        #expect(identity.tokenRegistryVersion.hasPrefix("r1-"))
        #expect(artifact.isTraceable)
    }

    @Test("설정에 저장된 템플릿 ID를 쓸 수 있다")
    func explicitTemplateIDIsUsed() throws {
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            createdAt: HandoffFixture.createdAt,
            templateID: "user.template.7"
        )
        #expect(artifact.templateIdentity?.templateID == "user.template.7")
        #expect(artifact.templateIdentity?.templateFingerprint
                == HandoffFixture.template.fingerprint,
                "명시적 ID를 쓰면 내용 추적을 잃는다")
    }

    @Test("명시적 ID를 쓴 템플릿도 내용이 바뀌면 낡았다고 알린다")
    func explicitIDStillDetectsContentChange() {
        // ID는 사용자가 편집해도 그대로다. 그것이 ID의 목적이므로,
        // 내용 변경은 지문으로만 잡을 수 있다.
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt,
            templateID: "user.template.7"
        )
        #expect(!artifact.isStale(for: HandoffFixture.template, using: HandoffFixture.renderer()))
        #expect(artifact.isStale(
            for: PromptTemplate("{capture.path} 만 확인해줘"), using: HandoffFixture.renderer()
        ))
    }

    @Test("기록된 레지스트리 버전은 오버레이를 포함한 실제 렌더 레지스트리다")
    func identityReflectsBoundRegistry() throws {
        let renderer = HandoffFixture.renderer()
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: renderer,
            createdAt: HandoffFixture.createdAt
        )
        let identity = try #require(artifact.templateIdentity)

        #expect(identity.tokenRegistryVersion != renderer.registry.version,
                "실제 렌더에 쓰이지 않는 레지스트리 버전을 기록했다")
        #expect(identity.tokenRegistryVersion
                == artifact.promptRenderer(basedOn: renderer).registry.version)
    }

    @Test("같은 템플릿·렌더러면 낡지 않았다")
    func sameInputsAreNotStale() {
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        #expect(!artifact.isStale(for: HandoffFixture.template, using: HandoffFixture.renderer()))
    }

    @Test("템플릿이 바뀌면 낡았다고 알린다")
    func changedTemplateIsStale() {
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        let edited = PromptTemplate("{capture.path} 만 확인해줘")
        #expect(artifact.isStale(for: edited, using: HandoffFixture.renderer()))
    }

    @Test("레지스트리가 바뀌면 낡았다고 알린다")
    func changedRegistryIsStale() {
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        let extended = PromptTemplateRenderer(
            registry: PromptTokenRegistry.makeStandard(dateStyle: .utc).registering(
                PromptToken(name: "extra", source: .date, summary: "추가") { _ in nil }
            )
        )
        #expect(artifact.isStale(for: HandoffFixture.template, using: extended))
    }

    @Test("기준이 없는 아티팩트는 낡았다고 단정하지 않는다")
    func untraceableArtifactIsNotStale() {
        let artifact = HandoffFixture.artifact(identity: nil)
        #expect(!artifact.isTraceable)
        #expect(!artifact.isStale(for: HandoffFixture.template))
    }

    @Test("신원은 JSON에서 templateId 라는 키로 나온다")
    func identityUsesTaskFieldNames() throws {
        let identity = PromptTemplateIdentity(templateID: "t-1", tokenRegistryVersion: "r1-abc")
        let text = try #require(
            String(data: try JSONEncoder().encode(identity), encoding: .utf8)
        )
        #expect(text.contains("\"templateId\""))
        #expect(text.contains("\"rendererVersion\""))
        #expect(text.contains("\"tokenRegistryVersion\""))
        #expect(text.contains("\"templateFingerprint\""))
    }

    @Test("신원은 Codable 왕복이 된다")
    func identityRoundTrips() throws {
        let original = PromptTemplateIdentity(
            templateID: "t-1", templateFingerprint: "abc0000000000000",
            tokenRegistryVersion: "r1-abc"
        )
        let decoded = try JSONDecoder().decode(
            PromptTemplateIdentity.self, from: try JSONEncoder().encode(original)
        )
        #expect(decoded == original)
    }

    @Test("지문이 없는 기록은 식별자를 지문으로 본다")
    func missingFingerprintFallsBackToIdentifier() throws {
        let json = """
        {"templateId":"t-1","rendererVersion":"1.0.0","tokenRegistryVersion":"r1-abc"}
        """
        let identity = try JSONDecoder().decode(
            PromptTemplateIdentity.self, from: Data(json.utf8)
        )
        #expect(identity.templateFingerprint == "t-1")
    }
}

// MARK: - Task 2 · 영속화

@Suite("HandoffArtifactStore — 저장 경계와 경로 방어")
struct HandoffArtifactStoreTests {

    private func store(_ directory: TemporaryDirectory, fileStore: FileStore = FileStore())
        -> HandoffArtifactStore {
        HandoffArtifactStore(directory: directory.url, fileStore: fileStore)
    }

    // MARK: 왕복

    @Test("JSON 왕복 — 저장하고 읽으면 같은 값이다")
    func jsonRoundTrip() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt,
            note: "리뷰 요청"
        )

        try store(dir).save(artifact)
        #expect(try store(dir).load(id: "h-001") == artifact)
    }

    @Test("주석과 좌표가 왕복에서 보존된다")
    func annotationsSurviveRoundTrip() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffFixture.artifact()
        try store(dir).save(artifact)

        let loaded = try store(dir).load(id: artifact.id)
        #expect(loaded.capture.annotations == artifact.capture.annotations)
        #expect(loaded.orderedInstructions == artifact.orderedInstructions)
        #expect(loaded.createdAt == artifact.createdAt, "시각이 왕복에서 어긋났다")
    }

    @Test("메타데이터가 파일에 기록된다")
    func metadataIsPersisted() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        let url = try store(dir).save(artifact)
        let text = try #require(String(data: try Data(contentsOf: url), encoding: .utf8))

        #expect(text.contains("templateId"))
        #expect(text.contains("rendererVersion"))
        #expect(text.contains("tokenRegistryVersion"))
        #expect(text.contains(PromptEngineVersion.renderer))
    }

    @Test("완성된 프롬프트 문자열은 저장되지 않는다")
    func promptTextIsNeverPersisted() async throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffArtifact.make(
            id: "h-001",
            capture: HandoffFixture.capture(),
            template: HandoffFixture.template,
            renderer: HandoffFixture.renderer(),
            createdAt: HandoffFixture.createdAt
        )
        let rendered = try await artifact.derivedPromptText(
            HandoffFixture.template,
            in: MockProviderFactory.personalContext(),
            using: HandoffFixture.renderer()
        )
        let url = try store(dir).save(artifact)
        let text = try #require(String(data: try Data(contentsOf: url), encoding: .utf8))

        #expect(rendered.contains("1. 위 왼쪽"), "먼저 렌더가 실제로 됐는지 확인한다")
        #expect(!text.contains("를 보고 다음을 처리해줘"),
                "프롬프트 문자열이 파일에 남았다 — 두 개의 진실이 생긴다")
        #expect(!text.contains("1. 위 왼쪽"), "정렬된 지시문 목록이 파일에 남았다")
    }

    @Test("아티팩트에 프롬프트를 담는 필드가 없다")
    func artifactHasNoPromptField() {
        let labels = Mirror(reflecting: HandoffFixture.artifact()).children
            .compactMap(\.label)
        #expect(!labels.isEmpty)
        for label in labels {
            #expect(!label.lowercased().contains("prompt"),
                    "프롬프트를 담는 필드가 생겼다: \(label)")
        }
    }

    @Test("파일 이름은 식별자에서 유도되고 되돌릴 수 있다")
    func fileNameRoundTrips() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let url = try store(dir).fileURL(for: "h-001")
        #expect(url.lastPathComponent == "handoff_h-001.json")
        #expect(HandoffArtifactStore.identifier(fromFileName: url.lastPathComponent) == "h-001")
        #expect(HandoffArtifactStore.identifier(fromFileName: "other.json") == nil)
        #expect(HandoffArtifactStore.identifier(fromFileName: "handoff_.json") == nil)
    }

    @Test("파일 이름이 점으로 시작하지 않는다")
    func fileNameIsNotHidden() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        #expect(!(try store(dir).fileURL(for: "h-001").lastPathComponent.hasPrefix(".")))
    }

    // MARK: 경로 방어

    @Test("경로를 벗어나려는 식별자는 저장되지 않는다", arguments: [
        "../evil", "..", "a/b", "/etc/passwd", ".hidden", "", "a/../../b"
    ])
    func traversalIsRejected(id: String) throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffFixture.artifact(id: id)

        #expect(throws: HandoffArtifactStoreError.invalidIdentifier(id)) {
            try store(dir).save(artifact)
        }
        #expect(throws: HandoffArtifactStoreError.invalidIdentifier(id)) {
            _ = try store(dir).fileURL(for: id)
        }
    }

    @Test("탈출 시도가 파일을 만들지 않는다")
    func traversalCreatesNoFile() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let outside = dir.url.deletingLastPathComponent()
            .appendingPathComponent("escaped.json")

        #expect(throws: (any Error).self) {
            try store(dir).save(HandoffFixture.artifact(id: "../escaped"))
        }
        #expect(!FileManager.default.fileExists(atPath: outside.path),
                "보관 디렉터리 밖에 파일이 생겼다")
        #expect(store(dir).artifactURLs().isEmpty)
    }

    @Test("정상 식별자의 경로는 보관 디렉터리 바로 아래다")
    func validPathStaysInsideDirectory() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let url = try store(dir).fileURL(for: "h-001")
        #expect(url.deletingLastPathComponent().standardizedFileURL.path
                == dir.url.standardizedFileURL.path)
    }

    // MARK: 하위 호환

    @Test("schemaVersion이 없는 JSON은 1로 읽는다")
    func legacyJSONWithoutSchemaVersion() throws {
        let json = """
        {
          "id": "legacy-1",
          "capture": {
            "id": "cap-9",
            "imagePath": "file:///tmp/notch-test/cap-9.png",
            "annotations": [],
            "capturedAt": 800000000
          },
          "createdAt": 800000000
        }
        """
        let artifact = try HandoffArtifactStore.decode(Data(json.utf8))

        #expect(artifact.schemaVersion == 1)
        #expect(artifact.id == "legacy-1")
        #expect(artifact.templateIdentity == nil, "없는 메타데이터가 오류가 됐다")
        #expect(artifact.note == nil)
        #expect(!artifact.isTraceable)
    }

    @Test("메타데이터가 없는 구버전 파일도 읽고 다시 쓸 수 있다")
    func legacyArtifactSurvivesReSave() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let legacy = HandoffFixture.artifact(id: "legacy-2", identity: nil, note: nil)

        try store(dir).save(legacy)
        let loaded = try store(dir).load(id: "legacy-2")
        #expect(loaded == legacy)
        #expect(loaded.templateIdentity == nil)
    }

    @Test("모르는 필드가 있어도 읽는다 — 앞으로 추가될 필드에 관용적이다")
    func unknownFieldsAreIgnored() throws {
        let json = """
        {
          "schemaVersion": 1,
          "id": "tolerant-1",
          "capture": {
            "id": "cap-9",
            "imagePath": "file:///tmp/x.png",
            "annotations": [],
            "capturedAt": 800000000
          },
          "createdAt": 800000000,
          "futureField": {"nested": true}
        }
        """
        #expect(try HandoffArtifactStore.decode(Data(json.utf8)).id == "tolerant-1")
    }

    @Test("모르는 스키마 버전은 거부한다 — 잘못 읽는 것보다 안 읽는 것이 낫다")
    func futureSchemaIsRejected() {
        let json = """
        {
          "schemaVersion": 99,
          "id": "future-1",
          "capture": {
            "id": "cap-9",
            "imagePath": "file:///tmp/x.png",
            "annotations": [],
            "capturedAt": 800000000
          },
          "createdAt": 800000000
        }
        """
        #expect(throws: HandoffArtifactStoreError.schemaUnsupported(id: "future-1", version: 99)) {
            _ = try HandoffArtifactStore.decode(Data(json.utf8))
        }
    }

    @Test("파일 이름과 내용의 식별자가 다르면 거부한다")
    func identifierMismatchIsRejected() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().writeJSON(
            HandoffFixture.artifact(id: "real-id"),
            to: dir.file("handoff_other-id.json"),
            encoder: HandoffArtifactStore.encoder
        )
        #expect(throws: HandoffArtifactStoreError
            .identifierMismatch(expected: "other-id", found: "real-id")) {
            _ = try store(dir).load(id: "other-id")
        }
    }

    // MARK: 목록 · 삭제

    @Test("없는 아티팩트를 읽으면 notFound다")
    func missingArtifact() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        #expect(!store(dir).exists(id: "h-404"))
        #expect(throws: HandoffArtifactStoreError.notFound("h-404")) {
            _ = try store(dir).load(id: "h-404")
        }
    }

    @Test("목록은 최신 우선이다")
    func loadAllIsNewestFirst() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let base = HandoffFixture.createdAt

        for (index, offset) in [0.0, 120.0, 60.0].enumerated() {
            try store(dir).save(
                HandoffArtifact(
                    id: "h-\(index)",
                    capture: HandoffFixture.capture(id: "cap-\(index)"),
                    createdAt: base.addingTimeInterval(offset)
                )
            )
        }

        let summary = store(dir).loadAll()
        #expect(summary.artifacts.map(\.id) == ["h-1", "h-2", "h-0"])
        #expect(!summary.hasFailures)
    }

    @Test("같은 시각이면 식별자 사전순으로 고정된다")
    func tiesAreBrokenDeterministically() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        for id in ["h-b", "h-a", "h-c"] {
            try store(dir).save(HandoffFixture.artifact(id: id, identity: nil))
        }
        #expect(store(dir).loadAll().artifacts.map(\.id) == ["h-a", "h-b", "h-c"])
    }

    @Test("손상된 파일 하나가 목록 전체를 막지 않는다")
    func corruptFileIsReportedNotFatal() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try store(dir).save(HandoffFixture.artifact(id: "good-1"))
        try FileStore().write(Data("{ 반쪽짜리".utf8), to: dir.file("handoff_broken.json"))

        let summary = store(dir).loadAll()
        #expect(summary.artifacts.map(\.id) == ["good-1"])
        #expect(summary.failures.count == 1)
        #expect(summary.failures.first?.url.lastPathComponent == "handoff_broken.json")
        #expect(summary.hasFailures)
    }

    @Test("아티팩트가 아닌 파일은 목록에 들어오지 않는다")
    func unrelatedFilesAreIgnored() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try store(dir).save(HandoffFixture.artifact(id: "good-1"))
        try FileStore().write(Data("x".utf8), to: dir.file("notes.txt"))
        try FileStore().write(Data("x".utf8), to: dir.file("snapshot_2026.json"))

        #expect(store(dir).artifactURLs().map(\.lastPathComponent) == ["handoff_good-1.json"])
        #expect(!store(dir).loadAll().hasFailures)
    }

    @Test("삭제한다")
    func deleteRemovesFile() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try store(dir).save(HandoffFixture.artifact(id: "h-001"))

        try store(dir).delete(id: "h-001")
        #expect(!store(dir).exists(id: "h-001"))
        #expect(store(dir).loadAll().artifacts.isEmpty)
    }

    @Test("없는 것을 삭제하면 notFound다")
    func deleteMissingThrows() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        #expect(throws: HandoffArtifactStoreError.notFound("h-404")) {
            try store(dir).delete(id: "h-404")
        }
    }

    @Test("경로를 벗어나려는 삭제도 막힌다")
    func deleteTraversalIsRejected() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        #expect(throws: HandoffArtifactStoreError.invalidIdentifier("../evil")) {
            try store(dir).delete(id: "../evil")
        }
    }

    // MARK: 원자성

    @Test("쓰기가 실패하면 기존 파일이 보존된다")
    func failedWritePreservesExisting() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let original = HandoffFixture.artifact(id: "h-001", note: "원본")
        try store(dir).save(original)

        let failing = FileStore(failureInjector: { stage, _ in
            stage == .writeTemporary ? InjectedFailure() : nil
        })
        #expect(throws: (any Error).self) {
            try store(dir, fileStore: failing).save(
                HandoffFixture.artifact(id: "h-001", note: "교체")
            )
        }
        #expect(try store(dir).load(id: "h-001").note == "원본")
    }

    @Test("저장은 FileStore 경계를 통과한다 — 디렉터리가 없어도 만들어진다")
    func saveCreatesDirectory() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let nested = HandoffArtifactStore(
            directory: dir.url.appendingPathComponent("handoff", isDirectory: true)
        )
        let url = try nested.save(HandoffFixture.artifact())
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("저장된 JSON은 키가 정렬돼 있다 — 같은 값이 같은 바이트로 저장된다")
    func encodingIsDeterministic() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let artifact = HandoffFixture.artifact()
        let first = try Data(contentsOf: try store(dir).save(artifact))
        let second = try Data(contentsOf: try store(dir).save(artifact))
        #expect(first == second)
    }
}
