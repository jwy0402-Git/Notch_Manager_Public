import Foundation
import Testing

// MARK: - Task 2 · 도구 서술 픽스처

enum ToolFixture {

    /// 읽기 전용 도구. Public 형상에서도 열려 있다.
    static func readCapture(name: String = "capture.read") -> ToolDescriptor {
        ToolDescriptor(
            name: name,
            summary: "저장된 캡처와 주석을 읽는다",
            inputSchema: ToolSchema([
                ToolSchemaProperty(
                    name: "id", type: .string, summary: "캡처 식별자", isRequired: true
                ),
                ToolSchemaProperty(
                    name: "includeAnnotations", type: .boolean, summary: "주석을 포함할지"
                )
            ]),
            outputSchema: ToolSchema([
                ToolSchemaProperty(name: "imagePath", type: .string, summary: "이미지 경로", isRequired: true),
                ToolSchemaProperty(
                    name: "annotations", type: .array, summary: "읽기 순서 주석", itemType: .string
                )
            ]),
            requiredCapability: .captureRead,
            confirmationPolicy: .notRequired,
            category: .read
        )
    }

    /// Public 형상에서 닫히는 도구. `selectionRead`는 샌드박스에서 불가능하다.
    static func readSelection() -> ToolDescriptor {
        ToolDescriptor(
            name: "selection.read",
            summary: "최전면 앱의 선택 텍스트를 읽는다",
            requiredCapability: .selectionRead,
            confirmationPolicy: .oncePerSession,
            category: .read
        )
    }

    /// 되돌릴 수 없는 도구.
    static func restoreWorkspace() -> ToolDescriptor {
        ToolDescriptor(
            name: "workspace.restore",
            summary: "저장된 배치로 창을 되돌린다",
            requiredCapability: .windowPositioning,
            confirmationPolicy: .everyInvocation,
            category: .workspace
        )
    }
}

// MARK: - Task 2 · 스키마

@Suite("ToolSchema — 광고할 형태를 직접 선언한다")
struct ToolSchemaTests {

    @Test("빈 스키마도 유효한 객체 스키마다")
    func emptySchemaIsValid() {
        #expect(ToolSchema.empty.isEmpty)
        #expect(ToolSchema.empty.jsonSchemaText
                == #"{"type":"object","properties":{},"required":[],"additionalProperties":false}"#)
    }

    @Test("필수 필드가 선언 순서대로 나온다")
    func requiredNamesFollowDeclarationOrder() {
        let schema = ToolSchema([
            ToolSchemaProperty(name: "b", type: .string, summary: "", isRequired: true),
            ToolSchemaProperty(name: "a", type: .string, summary: ""),
            ToolSchemaProperty(name: "c", type: .integer, summary: "", isRequired: true)
        ])
        #expect(schema.requiredNames == ["b", "c"])
    }

    @Test("JSON Schema 문자열이 결정적이다")
    func jsonSchemaIsDeterministic() {
        let schema = ToolFixture.readCapture().inputSchema
        #expect(schema.jsonSchemaText == schema.jsonSchemaText)
        #expect(schema.jsonSchemaText == """
            {"type":"object","properties":{\
            "id":{"type":"string","description":"캡처 식별자"},\
            "includeAnnotations":{"type":"boolean","description":"주석을 포함할지"}},\
            "required":["id"],"additionalProperties":false}
            """)
    }

    @Test("배열 필드는 원소 타입을 함께 광고한다")
    func arrayAdvertisesItemType() {
        let schema = ToolFixture.readCapture().outputSchema
        #expect(schema.jsonSchemaText.contains(#""items":{"type":"string"}"#))
        #expect(schema.property(named: "annotations")?.itemType == .string)
    }

    @Test("배열이 아니면 원소 타입을 갖지 않는다")
    func nonArrayHasNoItemType() {
        let property = ToolSchemaProperty(
            name: "x", type: .string, summary: "", itemType: .number
        )
        #expect(property.itemType == nil, "배열이 아닌데 원소 타입이 남았다")
    }

    @Test("원소 타입을 생략한 배열은 문자열 배열로 본다")
    func arrayDefaultsToStringItems() {
        #expect(ToolSchemaProperty(name: "x", type: .array, summary: "").itemType == .string)
    }

    @Test("설명의 특수 문자가 이스케이프된다")
    func descriptionIsEscaped() {
        let schema = ToolSchema([
            ToolSchemaProperty(name: "q", type: .string, summary: "\"인용\" 과 줄바꿈\n과 역슬래시\\")
        ])
        let text = schema.jsonSchemaText
        #expect(text.contains(#"\"인용\""#))
        #expect(text.contains(#"\n"#))
        #expect(text.contains(#"\\"#))
        // 실제로 파싱 가능한 JSON이어야 한다.
        let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        #expect(parsed != nil, "생성된 스키마가 유효한 JSON이 아니다")
    }

    @Test("광고하지 않은 필드는 받지 않는다")
    func additionalPropertiesAreRejected() {
        #expect(ToolFixture.readCapture().inputSchema.jsonSchemaText
            .contains(#""additionalProperties":false"#))
    }

    @Test("스키마는 Codable 왕복이 된다")
    func schemaRoundTrips() throws {
        let original = ToolFixture.readCapture().inputSchema
        let decoded = try JSONDecoder().decode(
            ToolSchema.self, from: try JSONEncoder().encode(original)
        )
        #expect(decoded == original)
    }
}

// MARK: - Task 2 · 도구 서술

@Suite("ToolDescriptor — 실행 없이 광고를 결정한다")
struct ToolDescriptorTests {

    @Test("이름은 생성 시점에 정규화된다")
    func nameIsNormalized() {
        #expect(ToolFixture.readCapture(name: " Capture.Read ").name == "capture.read")
    }

    @Test("이름 규칙", arguments: [
        ("capture.read", true),
        ("capture_read", true),
        ("capture-read-2", true),
        ("", false),
        ("Capture", false),          // 대문자는 정규화 전에는 무효
        ("capture read", false),     // 공백
        ("capture/read", false),     // 경로 구분자
        ("캡처", false),              // 비ASCII
        (String(repeating: "a", count: 65), false)
    ])
    func nameRules(candidate: String, isValid: Bool) {
        #expect(ToolName.isValid(candidate) == isValid, "'\(candidate)' 판정이 다르다")
    }

    @Test("Public 형상에서 샌드박스 불가 도구는 광고되지 않는다")
    func restrictedToolIsNotAvailableInPublic() {
        let tool = ToolFixture.readSelection()
        #expect(!tool.isAvailable(in: .publicEdition))
        #expect(tool.isAvailable(in: .personalEdition))
    }

    @Test("닫힌 이유가 editionRestricted로 설명된다")
    func restrictionExplainsItself() throws {
        let tool = ToolFixture.readSelection()
        let reason = try #require(tool.restriction(in: .publicEdition))
        #expect(reason == .editionRestricted(capability: "selectionRead", edition: .publicEdition))
        #expect(tool.restriction(in: .personalEdition) == nil)
    }

    @Test("읽기 전용 도구는 두 형상 모두에서 열려 있다")
    func readOnlyToolIsAlwaysAvailable() {
        let tool = ToolFixture.readCapture()
        #expect(tool.isAvailable(in: .publicEdition))
        #expect(tool.isAvailable(in: .personalEdition))
    }

    @Test("확인 정책의 세 갈래")
    func confirmationPolicies() {
        #expect(!ToolConfirmationPolicy.notRequired.requiresConfirmation)
        #expect(!ToolConfirmationPolicy.notRequired.isRemembered)

        #expect(ToolConfirmationPolicy.oncePerSession.requiresConfirmation)
        #expect(ToolConfirmationPolicy.oncePerSession.isRemembered)

        #expect(ToolConfirmationPolicy.everyInvocation.requiresConfirmation)
        #expect(!ToolConfirmationPolicy.everyInvocation.isRemembered,
                "매번 확인하는 도구가 동의를 기억한다")
    }

    @Test("로그 한 줄에 분류·능력·확인 정책이 들어간다")
    func diagnosticDescriptionIsComplete() {
        let text = ToolFixture.restoreWorkspace().diagnosticDescription
        #expect(text.contains("workspace.restore"))
        #expect(text.contains("windowPositioning"))
        #expect(text.contains("everyInvocation"))
    }
}

// MARK: - Task 2 · 도구 레지스트리

@Suite("ToolRegistry — 도구 목록은 하나다")
struct ToolRegistryTests {

    // MARK: 등록

    @Test("등록하고 조회한다")
    func registerAndLookup() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())

        #expect(registry.count == 1)
        #expect(registry.lookup("capture.read")?.name == "capture.read")
        #expect(registry.contains("capture.read"))
    }

    @Test("조회는 대소문자와 앞뒤 공백을 무시한다")
    func lookupIsNormalized() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())
        #expect(registry.lookup(" CAPTURE.READ ") != nil)
    }

    @Test("없는 이름은 nil이다")
    func missingIsNil() {
        #expect(ToolRegistry().lookup("nope") == nil)
        #expect(ToolRegistry().isEmpty)
    }

    @Test("중복 등록을 막는다 — 조용히 덮어쓰지 않는다")
    func duplicateRegistrationIsRejected() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())

        #expect(throws: ToolRegistryError.duplicateName("capture.read")) {
            try registry.register(ToolFixture.readCapture())
        }
        #expect(registry.count == 1, "실패한 등록이 목록을 바꿨다")
    }

    @Test("정규화 후 같은 이름도 중복이다")
    func duplicateAfterNormalization() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture(name: "capture.read"))
        #expect(throws: ToolRegistryError.duplicateName("capture.read")) {
            try registry.register(ToolFixture.readCapture(name: " Capture.Read "))
        }
    }

    @Test("잘못된 이름은 등록되지 않는다")
    func invalidNameIsRejected() {
        let registry = ToolRegistry()
        #expect(throws: ToolRegistryError.invalidName("capture read")) {
            try registry.register(ToolFixture.readCapture(name: "capture read"))
        }
        #expect(registry.isEmpty)
    }

    @Test("여러 개를 함께 등록한다")
    func registerMany() throws {
        let registry = ToolRegistry()
        try registry.register(contentsOf: [
            ToolFixture.readCapture(), ToolFixture.readSelection(), ToolFixture.restoreWorkspace()
        ])
        #expect(registry.count == 3)
    }

    @Test("묶음 등록은 하나라도 실패하면 아무것도 등록하지 않는다")
    func batchRegistrationIsAtomic() {
        let registry = ToolRegistry()
        #expect(throws: ToolRegistryError.duplicateName("capture.read")) {
            try registry.register(contentsOf: [
                ToolFixture.readCapture(),
                ToolFixture.readSelection(),
                ToolFixture.readCapture()   // 묶음 안에서의 충돌
            ])
        }
        #expect(registry.isEmpty, "절반만 광고된 상태가 만들어졌다")
    }

    @Test("묶음 등록이 기존 목록과 충돌하면 기존 목록이 보존된다")
    func batchConflictPreservesExisting() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())

        #expect(throws: ToolRegistryError.duplicateName("capture.read")) {
            try registry.register(contentsOf: [
                ToolFixture.readSelection(), ToolFixture.readCapture()
            ])
        }
        #expect(registry.allTools().map(\.name) == ["capture.read"])
    }

    @Test("생성자로 미리 채울 수 있다")
    func initializerFillsRegistry() throws {
        let registry = try ToolRegistry([ToolFixture.readCapture(), ToolFixture.readSelection()])
        #expect(registry.count == 2)
    }

    // MARK: 제거

    @Test("제거하면 제거된 서술이 나온다")
    func unregisterReturnsDescriptor() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())

        #expect(registry.unregister("capture.read")?.name == "capture.read")
        #expect(registry.isEmpty)
        #expect(registry.lookup("capture.read") == nil)
    }

    @Test("없는 것을 제거해도 오류가 아니다 — 정리 경로가 목록을 몰라도 된다")
    func unregisterMissingIsSilent() {
        #expect(ToolRegistry().unregister("nope") == nil)
    }

    @Test("명시적 해제는 없으면 던진다")
    func requireUnregisterThrows() throws {
        let registry = ToolRegistry()
        #expect(throws: ToolRegistryError.notRegistered("nope")) {
            try registry.requireUnregister("nope")
        }
        try registry.register(ToolFixture.readCapture())
        try registry.requireUnregister("Capture.Read")
        #expect(registry.isEmpty)
    }

    @Test("제거 후 같은 이름을 다시 등록할 수 있다 — 의도적 교체 경로")
    func replaceViaUnregisterThenRegister() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.readCapture())
        registry.unregister("capture.read")
        try registry.register(ToolFixture.readCapture())
        #expect(registry.count == 1)
    }

    @Test("removeAll은 전부 비운다")
    func removeAllEmptiesRegistry() throws {
        let registry = try ToolRegistry([ToolFixture.readCapture(), ToolFixture.readSelection()])
        registry.removeAll()
        #expect(registry.isEmpty)
    }

    // MARK: 목록

    @Test("allTools는 이름 사전순이다 — 광고 순서가 실행마다 달라지면 안 된다")
    func allToolsIsSorted() throws {
        let registry = ToolRegistry()
        try registry.register(ToolFixture.restoreWorkspace())
        try registry.register(ToolFixture.readSelection())
        try registry.register(ToolFixture.readCapture())

        #expect(registry.allTools().map(\.name)
                == ["capture.read", "selection.read", "workspace.restore"])
    }

    @Test("형상에 따라 광고 목록이 달라진다")
    func availabilityFiltersList() throws {
        let registry = try ToolRegistry([
            ToolFixture.readCapture(), ToolFixture.readSelection(), ToolFixture.restoreWorkspace()
        ])

        #expect(registry.tools(availableIn: .publicEdition).map(\.name) == ["capture.read"])
        #expect(registry.tools(availableIn: .personalEdition).map(\.name)
                == ["capture.read", "selection.read", "workspace.restore"])
    }

    @Test("분류별로 묶어 볼 수 있다")
    func toolsByCategory() throws {
        let registry = try ToolRegistry([
            ToolFixture.readCapture(), ToolFixture.readSelection(), ToolFixture.restoreWorkspace()
        ])
        #expect(registry.tools(in: .read).map(\.name) == ["capture.read", "selection.read"])
        #expect(registry.tools(in: .workspace).map(\.name) == ["workspace.restore"])
        #expect(registry.tools(in: .handoff).isEmpty)
    }

    @Test("확인이 필요한 도구를 골라낼 수 있다")
    func confirmationRequiredTools() throws {
        let registry = try ToolRegistry([
            ToolFixture.readCapture(), ToolFixture.readSelection(), ToolFixture.restoreWorkspace()
        ])
        #expect(registry.toolsRequiringConfirmation().map(\.name)
                == ["selection.read", "workspace.restore"])
    }

    // MARK: 버전

    @Test("빈 레지스트리의 버전은 고정 문자열이다")
    func emptyVersion() {
        #expect(ToolRegistry().version == "t1-empty")
    }

    @Test("목록이 바뀌면 버전이 바뀐다")
    func versionTracksList() throws {
        let registry = ToolRegistry()
        let empty = registry.version

        try registry.register(ToolFixture.readCapture())
        let one = registry.version
        #expect(one != empty)

        try registry.register(ToolFixture.readSelection())
        #expect(registry.version != one)

        registry.unregister("selection.read")
        #expect(registry.version == one, "같은 목록으로 돌아왔는데 버전이 다르다")
    }

    @Test("등록 순서는 버전에 영향을 주지 않는다")
    func versionIgnoresOrder() throws {
        let first = try ToolRegistry([ToolFixture.readCapture(), ToolFixture.readSelection()])
        let second = try ToolRegistry([ToolFixture.readSelection(), ToolFixture.readCapture()])
        #expect(first.version == second.version)
    }

    @Test("스키마가 바뀌면 버전이 바뀐다 — 광고 내용이 달라졌다")
    func versionReactsToSchemaChange() throws {
        let plain = try ToolRegistry([
            ToolDescriptor(
                name: "t", summary: "s",
                requiredCapability: .captureRead,
                confirmationPolicy: .notRequired, category: .read
            )
        ])
        let withInput = try ToolRegistry([
            ToolDescriptor(
                name: "t", summary: "s",
                inputSchema: ToolSchema([
                    ToolSchemaProperty(name: "id", type: .string, summary: "식별자")
                ]),
                requiredCapability: .captureRead,
                confirmationPolicy: .notRequired, category: .read
            )
        ])
        #expect(plain.version != withInput.version)
    }

    // MARK: 동시성

    @Test("동시 등록에서도 목록이 깨지지 않는다")
    func concurrentRegistrationIsSafe() async {
        let registry = ToolRegistry()

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                group.addTask {
                    try? registry.register(ToolFixture.readCapture(name: "tool.\(index)"))
                }
            }
        }
        #expect(registry.count == 24)
        #expect(registry.allTools().map(\.name) == registry.allTools().map(\.name).sorted())
    }
}
