import Foundation

// MARK: - Task 3 · 도구가 주고받는 값

/// 도구 인자와 결과에 실릴 수 있는 JSON 값.
///
/// # 왜 Any나 [String: Any]를 쓰지 않는가
/// MCP의 인자는 클라이언트가 만든 임의의 JSON이다. 그것을 `[String: Any]`로 들고 다니면
/// 값을 꺼낼 때마다 `as?` 캐스팅이 필요하고, 캐스팅 실패는 **조용한 nil**이 된다.
/// 도구가 인자를 잘못 읽었다는 사실이 오류로 드러나지 않고 "값이 없다"로 붕괴한다.
/// 게다가 `Any`는 `Sendable`이 아니므로 이 계층의 동시성 규약을 통째로 깨뜨린다.
///
/// # 왜 Bool과 Int를 따로 두는가
/// JSON에는 정수 타입이 없다. 그런데 `ToolValueType`은 `.integer`와 `.number`를 나눠
/// 광고한다(그래야 에이전트가 `1.5`를 보내지 않는다). 광고한 구분을 검증할 수 있어야
/// 하므로 값 쪽에도 구분이 있어야 한다. `true`를 `1`로 읽는 사고를 막기 위해
/// 디코딩 순서도 Bool을 먼저 시도한다.
///
/// # 왜 직렬화를 손으로 하는가
/// `JSONSerialization`은 딕셔너리 키 순서를 보장하지 않는다. 도구 응답이 실행마다
/// 다른 바이트로 나가면 응답을 문자열로 비교하는 테스트가 불가능하고,
/// 클라이언트 쪽 캐시(2026 개정의 `ttlMs`)도 근거를 잃는다. 키를 사전순으로 고정한다.
enum ToolValue: Equatable, Hashable, Sendable {
    case string(String)
    case integer(Int)
    case number(Double)
    case boolean(Bool)
    case array([ToolValue])
    case object([String: ToolValue])
    case null

    // MARK: 종류

    /// 이 값이 광고 어휘의 어느 종류인가. `null`은 종류가 없다.
    var valueType: ToolValueType? {
        switch self {
        case .string: return .string
        case .integer: return .integer
        case .number: return .number
        case .boolean: return .boolean
        case .array: return .array
        case .object: return .object
        case .null: return nil
        }
    }

    var isNull: Bool { self == .null }

    // MARK: 꺼내기

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    /// 정수 값. `.number`가 정수로 딱 떨어지는 경우도 받아들인다 —
    /// JSON `1`과 `1.0`은 같은 값이고, 그 차이는 클라이언트 구현의 우연이다.
    var integerValue: Int? {
        switch self {
        case .integer(let value):
            return value
        case .number(let value):
            guard value.isFinite, value == value.rounded(),
                  value >= Double(Int.min), value <= Double(Int.max) else { return nil }
            return Int(value)
        default:
            return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .integer(let value): return Double(value)
        default: return nil
        }
    }

    var booleanValue: Bool? {
        guard case .boolean(let value) = self else { return nil }
        return value
    }

    var arrayValue: [ToolValue]? {
        guard case .array(let values) = self else { return nil }
        return values
    }

    var objectValue: [String: ToolValue]? {
        guard case .object(let values) = self else { return nil }
        return values
    }

    // MARK: 만들기

    /// 결측을 `null`로 환원한다.
    ///
    /// 도구 응답에서 "값이 없다"를 **키를 빼는 것으로** 표현하면, 에이전트는 그 도구가
    /// 그 필드를 아예 지원하지 않는 것과 구별할 수 없다. `null`은 "조회했고 없었다"다.
    static func string(orNull value: String?) -> ToolValue {
        value.map(ToolValue.string) ?? .null
    }

    static func integer(orNull value: Int?) -> ToolValue {
        value.map(ToolValue.integer) ?? .null
    }

    /// 문자열 배열. 빈 배열은 빈 배열로 남는다(결측이 아니다).
    static func strings(_ values: [String]) -> ToolValue {
        .array(values.map(ToolValue.string))
    }

    // MARK: 직렬화

    /// 키를 사전순으로 고정한 JSON 문자열. 같은 값은 항상 같은 바이트가 된다.
    var jsonText: String {
        switch self {
        case .string(let value):
            return Self.quoted(value)
        case .integer(let value):
            return String(value)
        case .number(let value):
            return Self.numberText(value)
        case .boolean(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .array(let values):
            return "[\(values.map(\.jsonText).joined(separator: ","))]"
        case .object(let values):
            let fields = values.keys.sorted().map { key in
                "\(Self.quoted(key)):\(values[key]!.jsonText)"
            }
            return "{\(fields.joined(separator: ","))}"
        }
    }

    /// 사람이 읽을 여러 줄 JSON. 진단 로그와 실패 메시지에 쓴다.
    var prettyJSONText: String {
        prettyJSONText(indent: 0)
    }

    private func prettyJSONText(indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let innerPad = String(repeating: "  ", count: indent + 1)
        switch self {
        case .array(let values) where !values.isEmpty:
            let body = values
                .map { innerPad + $0.prettyJSONText(indent: indent + 1) }
                .joined(separator: ",\n")
            return "[\n\(body)\n\(pad)]"
        case .object(let values) where !values.isEmpty:
            let body = values.keys.sorted().map { key in
                "\(innerPad)\(Self.quoted(key)): \(values[key]!.prettyJSONText(indent: indent + 1))"
            }.joined(separator: ",\n")
            return "{\n\(body)\n\(pad)}"
        default:
            return jsonText
        }
    }

    /// `Double`을 JSON 수로 적는다.
    ///
    /// 정수로 딱 떨어지면 소수점을 남기지 않는다(`1512.0` → `1512`). `PromptTokenValue`가
    /// 디스플레이 크기에 쓰는 규칙과 같다 — 같은 수가 두 경로에서 다르게 보이면
    /// 사용자는 둘 중 하나가 틀렸다고 의심한다.
    ///
    /// 유한하지 않은 값은 JSON에 존재하지 않으므로 `null`로 환원한다. 문자열
    /// `"inf"`를 적으면 클라이언트의 스키마 검증이 타입 오류로 실패한다.
    private static func numberText(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int(value))
        }
        return String(value)
    }

    /// JSON 문자열 리터럴. 제어 문자까지 이스케이프한다.
    ///
    /// `ToolSchema.jsonString`과 같은 규칙이지만 그쪽은 `private`이고 스키마 전용이다.
    /// 노출해 공유하면 스키마 문자열의 표기를 값 직렬화가 따라 바뀔 수 있게 되고,
    /// 광고 문자열은 이미 테스트로 고정돼 있다. 규칙이 같다는 사실은 테스트로 묶는다.
    static func quoted(_ raw: String) -> String {
        var output = "\""
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }
}

// MARK: - Codable

/// 디코딩은 Foundation에 맡긴다. 손으로 파서를 쓰면 유니코드 이스케이프와
/// 지수 표기에서 반드시 어긋난다 — 그리고 그 버그는 클라이언트마다 다르게 나타난다.
///
/// `JSONSerialization`이 아니라 `JSONDecoder`를 쓰는 이유: `JSONSerialization`은
/// `true`와 `1`을 모두 `NSNumber`로 돌려주므로 Bool과 Int를 구별하려면
/// `CFBooleanGetTypeID` 같은 CoreFoundation 우회가 필요하다. `JSONDecoder`는
/// `decode(Bool.self)`가 JSON `1`에 대해 정직하게 실패한다.
extension ToolValue: Codable {

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ToolValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: ToolValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "JSON 값으로 읽을 수 없다"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        case .array(let values): try container.encode(values)
        case .object(let values): try container.encode(values)
        case .null: try container.encodeNil()
        }
    }
}

// MARK: - 파싱

enum ToolValueParseError: Error, Equatable {
    /// JSON으로 읽을 수 없다.
    case malformed(String)
    /// JSON이지만 객체가 아니다.
    case notAnObject

    var diagnosticDescription: String {
        switch self {
        case .malformed(let detail):
            return "[Tool] JSON을 읽을 수 없다: \(detail)"
        case .notAnObject:
            return "[Tool] 최상위 값이 객체가 아니다"
        }
    }
}

extension ToolValue {

    /// JSON 문자열을 읽는다.
    static func parse(_ json: String) throws -> ToolValue {
        do {
            return try JSONDecoder().decode(ToolValue.self, from: Data(json.utf8))
        } catch {
            throw ToolValueParseError.malformed(String(describing: error))
        }
    }

    /// JSON 객체를 읽는다. 객체가 아니면 던진다.
    ///
    /// JSON-RPC 메시지와 도구 인자는 **항상** 객체다. 최상위가 배열이나 수인 입력을
    /// 관용적으로 받아들이면, 그 뒤의 모든 조회가 결측으로 나타나고 원인이 사라진다.
    static func parseObject(_ json: String) throws -> [String: ToolValue] {
        guard let object = try parse(json).objectValue else {
            throw ToolValueParseError.notAnObject
        }
        return object
    }
}
