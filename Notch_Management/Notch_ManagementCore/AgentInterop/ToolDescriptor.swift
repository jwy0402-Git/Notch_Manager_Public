import Foundation

// MARK: - Task 2 · 도구 서술 (Task 3 MCP의 토대)

/// 도구 입출력에 쓸 수 있는 값의 종류. JSON Schema의 `type` 어휘와 1:1이다.
///
/// # 왜 Swift 타입을 직접 쓰지 않는가
/// MCP는 도구를 **JSON Schema로 광고한다.** Swift 타입에서 스키마를 유도하려면
/// 리플렉션이나 매크로가 필요하고, 어느 쪽이든 "광고된 스키마"와 "실제 받는 타입"이
/// 어긋날 여지를 남긴다. 광고할 형태를 직접 선언하면 어긋날 곳이 없다.
enum ToolValueType: String, CaseIterable, Codable, Sendable {
    case string
    case number
    case integer
    case boolean
    case object
    case array
}

// MARK: - 스키마

/// 도구 입출력 스키마의 한 필드.
struct ToolSchemaProperty: Equatable, Hashable, Codable, Sendable {

    /// 필드 이름. JSON 키가 된다.
    let name: String

    let type: ToolValueType

    /// 에이전트가 읽을 설명. **이 문장이 도구 사용법의 전부다.**
    ///
    /// 에이전트는 코드를 볼 수 없고 스키마만 본다. 여기가 비어 있으면
    /// 에이전트는 필드의 의미를 추측하고, 추측은 잘못된 인자로 나타난다.
    let summary: String

    /// 반드시 있어야 하는가.
    let isRequired: Bool

    /// `type == .array`일 때 원소의 종류. 그 밖에는 `nil`.
    let itemType: ToolValueType?

    init(
        name: String,
        type: ToolValueType,
        summary: String,
        isRequired: Bool = false,
        itemType: ToolValueType? = nil
    ) {
        self.name = name
        self.type = type
        self.summary = summary
        self.isRequired = isRequired
        self.itemType = type == .array ? (itemType ?? .string) : nil
    }
}

/// 도구 하나의 입력 또는 출력 형태.
///
/// # 왜 객체 스키마로 한정하는가
/// MCP 도구의 입력은 항상 이름 있는 인자들의 묶음이다. 임의의 JSON Schema를
/// 표현할 수 있게 만들면(재귀 타입, `oneOf`, `$ref` …) 이 계층이 스키마 언어의
/// 구현체가 된다. 지금 필요한 것은 도구 하나를 정직하게 광고하는 것이며,
/// 중첩이 필요한 필드는 `.object`로 선언하고 그 안쪽 설명을 `summary`에 적는다.
///
/// 더 표현력이 필요해지는 시점이 오면, 그때 필요한 것이 무엇인지 알고 있을 것이다.
struct ToolSchema: Equatable, Hashable, Codable, Sendable {

    let properties: [ToolSchemaProperty]

    init(_ properties: [ToolSchemaProperty] = []) {
        self.properties = properties
    }

    /// 인자가 없는 도구, 또는 값을 돌려주지 않는 도구의 스키마.
    static let empty = ToolSchema()

    var isEmpty: Bool { properties.isEmpty }

    func property(named name: String) -> ToolSchemaProperty? {
        properties.first { $0.name == name }
    }

    /// 필수 필드 이름. 선언 순서를 유지한다.
    var requiredNames: [String] {
        properties.filter(\.isRequired).map(\.name)
    }

    /// JSON Schema(draft-07 형태) 문자열.
    ///
    /// # 왜 손으로 직렬화하는가
    /// `JSONSerialization`은 딕셔너리를 받으므로 **키 순서가 보장되지 않는다.**
    /// 광고 문자열이 실행마다 달라지면 스냅샷 테스트가 불가능하고, 도구 목록의
    /// 지문을 낼 수도 없다. 선언 순서를 그대로 내보내는 편이 읽기에도 낫다.
    var jsonSchemaText: String {
        var fields: [String] = ["\"type\":\"object\""]

        let encoded = properties.map { property -> String in
            var parts = ["\"type\":\"\(property.type.rawValue)\""]
            if let itemType = property.itemType {
                parts.append("\"items\":{\"type\":\"\(itemType.rawValue)\"}")
            }
            parts.append("\"description\":\(Self.jsonString(property.summary))")
            return "\(Self.jsonString(property.name)):{\(parts.joined(separator: ","))}"
        }
        fields.append("\"properties\":{\(encoded.joined(separator: ","))}")

        let required = requiredNames.map(Self.jsonString).joined(separator: ",")
        fields.append("\"required\":[\(required)]")

        // 광고하지 않은 필드를 받지 않는다. 오타 난 인자가 조용히 무시되면
        // 에이전트는 자기 호출이 왜 아무 효과도 없는지 알 수 없다.
        fields.append("\"additionalProperties\":false")

        return "{\(fields.joined(separator: ","))}"
    }

    /// JSON 문자열 리터럴로 감싼다. 제어 문자까지 이스케이프한다.
    private static func jsonString(_ raw: String) -> String {
        var output = "\""
        for character in raw.unicodeScalars {
            switch character {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if character.value < 0x20 {
                    output += String(format: "\\u%04x", character.value)
                } else {
                    output.unicodeScalars.append(character)
                }
            }
        }
        return output + "\""
    }
}

// MARK: - 확인 정책

/// 도구를 실행하기 전에 사용자 확인을 받아야 하는가.
///
/// # 왜 도구가 스스로 선언하는가
/// 확인 여부를 호출 지점에서 정하면, 새 호출 경로가 생길 때마다 "이건 확인이
/// 필요한가"를 다시 판단하게 된다. 한 번이라도 빠뜨리면 되돌릴 수 없는 작업이
/// 조용히 실행된다. 위험은 도구의 성질이므로 도구가 들고 있어야 한다.
enum ToolConfirmationPolicy: String, CaseIterable, Codable, Sendable {

    /// 확인 없이 실행한다. **부작용이 없는 읽기 전용 도구만** 여기 속한다.
    case notRequired

    /// 세션에서 처음 호출할 때만 확인한다. 반복 호출이 자연스러운 도구.
    case oncePerSession

    /// 매 호출마다 확인한다. 되돌릴 수 없거나 외부에 영향을 주는 작업.
    case everyInvocation

    var requiresConfirmation: Bool { self != .notRequired }

    /// 한 번 받은 동의를 기억해도 되는가.
    var isRemembered: Bool { self == .oncePerSession }
}

// MARK: - 분류

/// 도구를 사용자와 에이전트에게 보여줄 때의 묶음.
enum ToolCategory: String, CaseIterable, Codable, Sendable {
    /// 상태를 읽는다. 부작용이 없다.
    case read
    /// 새 캡처를 만든다.
    case capture
    /// 창 배치·스냅샷을 바꾼다.
    case workspace
    /// 에이전트에게 작업을 넘긴다.
    case handoff
    /// 그 밖의 시스템 조작.
    case system
}

// MARK: - 이름 규칙

/// 도구 이름의 표기 규칙.
///
/// MCP 클라이언트는 이름을 식별자로 다룬다. 공백이나 대문자가 섞이면 클라이언트마다
/// 다르게 정규화하고, 같은 도구가 다른 이름으로 보인다. 규칙을 한 지점에 둔다.
enum ToolName {

    /// 소문자·숫자·`_`·`.`·`-`
    static func isValidCharacter(_ character: Character) -> Bool {
        character.isASCII
            && (character.isLowercase || character.isNumber
                || character == "_" || character == "." || character == "-")
    }

    static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func isValid(_ normalizedName: String) -> Bool {
        !normalizedName.isEmpty
            && normalizedName.count <= 64
            && normalizedName.allSatisfy(isValidCharacter)
    }
}

// MARK: - ToolDescriptor

/// 도구 하나의 **실행을 제외한 모든 것.**
///
/// # 왜 실행부와 분리하는가
/// Task 3에서 MCP 서버가, Task 4에서 read 도구가, Task 8에서 push 도구가 붙는다.
/// 그때 필요한 것은 "무엇을 광고할 수 있는가"를 실행부 없이 답하는 능력이다.
///
/// - 도구 목록 광고(`tools/list`)는 실행부를 만들지 않고 답해야 한다.
///   목록을 보여주는 것만으로 캡처 권한 대화상자가 뜨면 안 된다.
/// - Public 형상에서 닫힌 도구는 **목록에서 빠져야 한다.** 광고한 뒤 거부하면
///   에이전트는 같은 도구를 계속 다시 시도한다.
/// - 확인 정책은 실행 전에 알아야 한다. 실행부에 들어 있으면 이미 늦다.
///
/// 그래서 서술을 먼저 세운다. 실행부는 이 서술에 **붙는다.**
///
/// # 왜 requiredCapability가 옵셔널이 아닌가
/// 권한이 필요 없는 도구는 없다. 최소한 도구를 노출하는 경로 자체(로컬 MCP 서버)가
/// 열려 있어야 한다. 옵셔널로 두면 "아직 안 정했다"는 상태가 생기고, 그 상태의 도구가
/// 어느 형상에서 광고되는지 아무도 답할 수 없다.
struct ToolDescriptor: Equatable, Hashable, Sendable {

    /// 정규화된 도구 이름. MCP `tools/list`의 `name`이 된다.
    let name: String

    /// 에이전트가 읽을 설명. 언제 이 도구를 골라야 하는지를 적는다.
    let summary: String

    let inputSchema: ToolSchema
    let outputSchema: ToolSchema

    /// 이 도구를 광고하고 실행하기 위해 필요한 능력.
    let requiredCapability: EditionCapability

    let confirmationPolicy: ToolConfirmationPolicy
    let category: ToolCategory

    init(
        name: String,
        summary: String,
        inputSchema: ToolSchema = .empty,
        outputSchema: ToolSchema = .empty,
        requiredCapability: EditionCapability,
        confirmationPolicy: ToolConfirmationPolicy,
        category: ToolCategory
    ) {
        self.name = ToolName.normalized(name)
        self.summary = summary
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.requiredCapability = requiredCapability
        self.confirmationPolicy = confirmationPolicy
        self.category = category
    }

    /// 이 능력 집합에서 광고해도 되는가.
    ///
    /// # 왜 여기서는 capability를 물어도 되는가
    /// Prompt 계층과 달리 도구 목록은 **형상에 따라 다르게 광고해야 한다.**
    /// 닫힌 도구를 광고한 뒤 거부하면 에이전트는 실패를 학습하지 못하고 재시도한다.
    /// `AgentContext.capabilities`가 남아 있는 이유가 이 질문이다.
    func isAvailable(in capabilities: EditionCapabilities) -> Bool {
        capabilities.supports(requiredCapability)
    }

    /// 이 도구가 이 형상에서 닫혀 있는 이유. 열려 있으면 `nil`.
    func restriction(in capabilities: EditionCapabilities) -> ProviderError? {
        guard !isAvailable(in: capabilities) else { return nil }
        return .editionRestricted(
            capability: requiredCapability.rawValue, edition: capabilities.edition
        )
    }

    /// 로그 한 줄.
    var diagnosticDescription: String {
        "[Tool] \(name) category=\(category.rawValue) "
            + "capability=\(requiredCapability.rawValue) confirm=\(confirmationPolicy.rawValue)"
    }
}
