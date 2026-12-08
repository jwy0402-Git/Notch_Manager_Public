import Foundation

// MARK: - Task 3 · 도구 입력 검증

/// 인자가 광고한 스키마와 어긋나는 방식.
///
/// # 왜 분류를 나누는가
/// MCP 명세는 서버에게 **모든 도구 입력을 검증하라**고 요구한다(Security Considerations).
/// 그런데 "잘못됐다"만 알려주면 에이전트는 무엇을 고쳐야 할지 모르고, 같은 실수를
/// 반복한다. 실제로 관측되는 실수는 네 가지로 갈린다.
///
/// - 필드 이름을 틀렸다(오타·다른 도구의 인자) → 이름을 고치면 된다.
/// - 필수 인자를 빠뜨렸다 → 그 인자를 채우면 된다.
/// - 타입을 틀렸다(문자열로 보낸 수) → 표기를 고치면 된다.
/// - 배열 원소의 타입을 틀렸다 → 원소를 고치면 된다.
///
/// 오류 문구가 이 네 갈래를 구별해 주면 다음 호출이 성공한다.
enum ToolInputError: Error, Equatable {

    /// 광고하지 않은 인자다. `additionalProperties: false`를 광고했으므로 받을 수 없다.
    case unknownArgument(tool: String, name: String)

    /// 필수 인자가 없다.
    case missingRequired(tool: String, name: String)

    /// 필수 인자가 `null`이다. 없는 것과 다르게 보고한다 —
    /// 클라이언트가 값을 계산하려 했고 실패했다는 뜻이기 때문이다.
    case requiredArgumentIsNull(tool: String, name: String)

    /// 타입이 광고와 다르다.
    case typeMismatch(tool: String, name: String, expected: ToolValueType, found: ToolValueType?)

    /// 배열 원소의 타입이 광고와 다르다.
    case itemTypeMismatch(
        tool: String, name: String, index: Int, expected: ToolValueType, found: ToolValueType?
    )

    /// 어느 인자에서 어긋났는가. 진단을 인자 이름으로 묶을 때 쓴다.
    var argumentName: String {
        switch self {
        case .unknownArgument(_, let name),
             .missingRequired(_, let name),
             .requiredArgumentIsNull(_, let name),
             .typeMismatch(_, let name, _, _),
             .itemTypeMismatch(_, let name, _, _, _):
            return name
        }
    }

    var toolName: String {
        switch self {
        case .unknownArgument(let tool, _),
             .missingRequired(let tool, _),
             .requiredArgumentIsNull(let tool, _),
             .typeMismatch(let tool, _, _, _),
             .itemTypeMismatch(let tool, _, _, _, _):
            return tool
        }
    }

    /// 에이전트에게 돌려줄 문구. **값을 담지 않는다.**
    ///
    /// 인자 값에는 클립보드 내용이나 파일 경로가 들어올 수 있다. 그것을 오류 문구에
    /// 넣으면 로그와 클라이언트 기록 양쪽에 남는다. 이름과 타입만으로 고칠 수 있다.
    var message: String {
        switch self {
        case .unknownArgument(let tool, let name):
            return "'\(tool)' 은(는) '\(name)' 인자를 받지 않는다"
        case .missingRequired(let tool, let name):
            return "'\(tool)' 의 필수 인자 '\(name)' 이(가) 없다"
        case .requiredArgumentIsNull(let tool, let name):
            return "'\(tool)' 의 필수 인자 '\(name)' 이(가) null 이다"
        case .typeMismatch(let tool, let name, let expected, let found):
            return "'\(tool)' 의 '\(name)' 은(는) \(expected.rawValue) 여야 한다"
                + " (받은 값: \(found?.rawValue ?? "null"))"
        case .itemTypeMismatch(let tool, let name, let index, let expected, let found):
            return "'\(tool)' 의 '\(name)[\(index)]' 은(는) \(expected.rawValue) 여야 한다"
                + " (받은 값: \(found?.rawValue ?? "null"))"
        }
    }

    var diagnosticDescription: String { "[Tool] \(message)" }
}

// MARK: - ToolArguments

/// **검증을 통과한** 도구 인자.
///
/// # 왜 검증 전 값과 다른 타입인가
/// 핸들러가 `[String: ToolValue]`를 그대로 받으면, 핸들러마다 "이 인자가 있는지",
/// "타입이 맞는지"를 다시 확인하게 된다. 확인을 빠뜨린 핸들러는 잘못된 인자에
/// 기본값으로 반응하고, 그 동작은 광고한 스키마와 어긋난다.
///
/// 이 타입의 값이 존재한다는 것 자체가 "스키마 검증을 통과했다"는 증거다.
/// 그래서 생성 경로를 `validate(...)` 하나로 좁힌다.
struct ToolArguments: Equatable, Sendable {

    /// 정규화된 인자. 선언되지 않은 키는 없고, `null`인 선택 인자는 제거돼 있다.
    let values: [String: ToolValue]

    /// 인자 없는 도구용.
    static let empty = ToolArguments(unchecked: [:])

    private init(unchecked values: [String: ToolValue]) {
        self.values = values
    }

    var isEmpty: Bool { values.isEmpty }

    /// 선언된 이름들. 사전순.
    var names: [String] { values.keys.sorted() }

    // MARK: 검증

    /// 스키마를 근거로 인자를 검증하고 정규화한다.
    ///
    /// # 정규화가 하는 일
    /// 1. `null`인 **선택** 인자를 제거한다. 클라이언트는 값이 없을 때 키를 빼는 대신
    ///    `null`을 보내는 경우가 많다. 두 표현을 다르게 취급하면 같은 의도가 다른
    ///    결과를 낳는다. 필수 인자의 `null`은 제거하지 않고 오류로 만든다.
    /// 2. `.integer`로 광고된 자리에 온 정수형 `.number`(`1.0`)를 `.integer`로 접는다.
    ///    JSON에는 정수 타입이 없으므로 이 차이는 클라이언트 구현의 우연이다.
    ///
    /// # 왜 첫 오류에서 멈추는가
    /// 오류를 모아 돌려주면 소비 측이 그것을 하나의 문구로 접어야 하고, 그 문구는
    /// 어느 인자가 진짜 문제인지 흐린다. 인자 검증은 고치면 다시 호출되는 값싼 왕복이다.
    static func validate(
        _ raw: [String: ToolValue],
        against schema: ToolSchema,
        toolName: String
    ) throws -> ToolArguments {
        // 1) 광고하지 않은 인자 — 먼저 본다. 오타 난 필수 인자는 "이름이 틀렸다"와
        //    "빠뜨렸다"로 동시에 보이는데, 전자가 실제 원인이다.
        for name in raw.keys.sorted() where schema.property(named: name) == nil {
            throw ToolInputError.unknownArgument(tool: toolName, name: name)
        }

        var normalized: [String: ToolValue] = [:]
        normalized.reserveCapacity(raw.count)

        for property in schema.properties {
            let provided = raw[property.name]

            guard let value = provided, !value.isNull else {
                if property.isRequired {
                    throw provided == nil
                        ? ToolInputError.missingRequired(tool: toolName, name: property.name)
                        : ToolInputError.requiredArgumentIsNull(tool: toolName, name: property.name)
                }
                continue
            }

            normalized[property.name] = try coerce(value, to: property, toolName: toolName)
        }

        return ToolArguments(unchecked: normalized)
    }

    /// 하나의 값을 선언된 형태로 맞춘다. 맞출 수 없으면 던진다.
    private static func coerce(
        _ value: ToolValue,
        to property: ToolSchemaProperty,
        toolName: String
    ) throws -> ToolValue {
        switch property.type {
        case .integer:
            guard let integer = value.integerValue else {
                throw ToolInputError.typeMismatch(
                    tool: toolName, name: property.name,
                    expected: .integer, found: value.valueType
                )
            }
            return .integer(integer)

        case .number:
            guard let number = value.doubleValue else {
                throw ToolInputError.typeMismatch(
                    tool: toolName, name: property.name,
                    expected: .number, found: value.valueType
                )
            }
            // 정수로 온 값은 정수로 남긴다. `.number` 광고는 소수를 **허용**한다는
            // 뜻이지 소수로 **바꾼다**는 뜻이 아니다.
            return value.valueType == .integer ? value : .number(number)

        case .array:
            guard let items = value.arrayValue else {
                throw ToolInputError.typeMismatch(
                    tool: toolName, name: property.name,
                    expected: .array, found: value.valueType
                )
            }
            guard let itemType = property.itemType else { return value }
            var coerced: [ToolValue] = []
            coerced.reserveCapacity(items.count)
            for (index, item) in items.enumerated() {
                guard let matched = matching(item, itemType) else {
                    throw ToolInputError.itemTypeMismatch(
                        tool: toolName, name: property.name, index: index,
                        expected: itemType, found: item.valueType
                    )
                }
                coerced.append(matched)
            }
            return .array(coerced)

        case .string, .boolean, .object:
            guard value.valueType == property.type else {
                throw ToolInputError.typeMismatch(
                    tool: toolName, name: property.name,
                    expected: property.type, found: value.valueType
                )
            }
            return value
        }
    }

    /// 원소가 그 종류로 읽히면 정규화된 값을, 아니면 `nil`.
    private static func matching(_ value: ToolValue, _ type: ToolValueType) -> ToolValue? {
        switch type {
        case .integer:
            return value.integerValue.map(ToolValue.integer)
        case .number:
            guard let number = value.doubleValue else { return nil }
            return value.valueType == .integer ? value : .number(number)
        case .string, .boolean, .object, .array:
            return value.valueType == type ? value : nil
        }
    }

    // MARK: 꺼내기

    /// 값이 있으면 돌려준다. 검증을 통과했으므로 타입은 이미 맞다.
    func value(_ name: String) -> ToolValue? { values[name] }

    func string(_ name: String) -> String? { values[name]?.stringValue }

    func integer(_ name: String) -> Int? { values[name]?.integerValue }

    func number(_ name: String) -> Double? { values[name]?.doubleValue }

    /// 불리언 인자. **선택 인자에는 기본값이 필요하다.**
    ///
    /// 광고한 스키마에 없는 인자를 `false`로 읽으면 도구의 기본 동작이 문서화되지 않은
    /// 곳에 숨는다. 호출자가 기본값을 적게 만들어 그 사실이 코드에 남게 한다.
    func boolean(_ name: String, default fallback: Bool) -> Bool {
        values[name]?.booleanValue ?? fallback
    }

    /// 문자열 배열. 없으면 빈 배열.
    func strings(_ name: String) -> [String] {
        values[name]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// 로그 한 줄. **값을 담지 않는다.** 인자에는 사용자 텍스트가 들어온다.
    var diagnosticDescription: String {
        names.isEmpty ? "[Tool] arguments=none" : "[Tool] arguments=\(names.joined(separator: ","))"
    }
}
