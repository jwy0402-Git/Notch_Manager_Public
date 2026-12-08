import Foundation

// MARK: - Task 3 · JSON-RPC 2.0 봉투

/// 요청 식별자. JSON-RPC는 수와 문자열을 모두 허용한다.
///
/// # 왜 Int로 통일하지 않는가
/// 클라이언트가 무엇을 보내는지 서버가 정하지 못한다. 응답의 `id`는 요청의 `id`와
/// **같은 타입이어야** 하며, 수로 바꿔 돌려주면 클라이언트는 자기 요청을 찾지 못한다.
/// 그 실패는 "서버가 응답하지 않는다"로 나타나고 원인이 보이지 않는다.
///
/// MCP는 `null` id를 요청에 쓰지 못하게 한다(JSON-RPC는 허용). 그래서 케이스에 없다.
/// 파싱 오류 응답에서만 `null`이 나가며, 그것은 `MCPResponse`가 직접 표현한다.
enum MCPRequestID: Equatable, Hashable, Sendable {
    case number(Int)
    case text(String)

    var jsonText: String {
        switch self {
        case .number(let value): return String(value)
        case .text(let value): return ToolValue.quoted(value)
        }
    }

    init?(_ value: ToolValue) {
        switch value {
        case .integer(let number): self = .number(number)
        case .string(let text): self = .text(text)
        default: return nil
        }
    }
}

// MARK: - 오류 코드

/// JSON-RPC 표준 코드와 이 서버의 구현 정의 코드.
///
/// # 왜 구현 정의 코드를 -32000대에서 고르는가
/// MCP 2026-07-28 개정이 오류 코드 배분 정책을 정했다. `-32000 … -32019`는
/// 구현 정의로 남고 `-32020 … -32099`는 명세가 쓴다. 명세 범위에서 코드를 고르면
/// 나중에 같은 번호가 다른 뜻으로 표준화되고, 그때 클라이언트는 이 서버의 오류를
/// 잘못 해석한다.
enum MCPErrorCode {

    // JSON-RPC 2.0 표준
    static let parseError = -32700
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
    static let internalError = -32603

    // 구현 정의 (-32000 … -32019)

    /// 이 형상에서 닫힌 도구를 불렀다.
    ///
    /// `invalidParams`로 뭉치지 않는 이유: 인자를 고쳐도 성공하지 않는다.
    /// 에이전트가 인자를 바꿔 재시도하는 것을 막아야 한다.
    static let toolRestricted = -32000

    /// `initialize` 전에 다른 요청이 왔다.
    static let notInitialized = -32001

    /// 요청별 메타데이터가 이 서버가 지원하지 않는 프로토콜 버전을 가리킨다.
    /// 2026-07-28 명세가 예약한 코드다.
    static let unsupportedProtocolVersion = -32022
}

// MARK: - 요청

/// 들어온 JSON-RPC 메시지.
struct MCPRequest: Equatable, Sendable {

    /// 알림(notification)이면 `nil`. 알림에는 응답하지 않는다.
    let id: MCPRequestID?
    let method: String
    let params: [String: ToolValue]

    init(id: MCPRequestID?, method: String, params: [String: ToolValue] = [:]) {
        self.id = id
        self.method = method
        self.params = params
    }

    var isNotification: Bool { id == nil }
}

/// 봉투 자체가 성립하지 않는 방식.
enum MCPEnvelopeError: Error, Equatable {

    /// JSON이 아니다. → `parseError`
    case parseError(String)

    /// JSON이지만 JSON-RPC 요청이 아니다. → `invalidRequest`
    case invalidRequest(String)

    var code: Int {
        switch self {
        case .parseError: return MCPErrorCode.parseError
        case .invalidRequest: return MCPErrorCode.invalidRequest
        }
    }

    var message: String {
        switch self {
        case .parseError: return "JSON을 읽을 수 없다"
        case .invalidRequest(let detail): return detail
        }
    }

    var diagnosticDescription: String {
        switch self {
        case .parseError(let detail): return "[MCP] 파싱 실패: \(detail)"
        case .invalidRequest(let detail): return "[MCP] 잘못된 요청: \(detail)"
        }
    }
}

extension MCPRequest {

    /// 한 줄의 JSON을 요청으로 읽는다.
    ///
    /// # 왜 jsonrpc 버전을 확인하는가
    /// `"jsonrpc":"2.0"`이 없는 메시지는 1.0 클라이언트이거나 다른 프로토콜이다.
    /// 관용적으로 받아들이면 응답 형태가 맞지 않아 클라이언트가 조용히 멈춘다.
    /// 거절하면 클라이언트는 이유를 받는다.
    ///
    /// # 왜 params가 없어도 되는가
    /// `tools/list`와 `ping`은 인자가 없다. JSON-RPC는 `params` 생략을 허용하므로
    /// 없으면 빈 객체로 본다. 반대로 `params`가 객체가 아니면(배열 등) 거절한다 —
    /// MCP의 모든 메서드는 이름 있는 인자를 쓴다.
    static func decode(_ json: String) throws -> MCPRequest {
        let object: [String: ToolValue]
        do {
            object = try ToolValue.parseObject(json)
        } catch let error as ToolValueParseError {
            switch error {
            case .malformed(let detail):
                throw MCPEnvelopeError.parseError(detail)
            case .notAnObject:
                throw MCPEnvelopeError.invalidRequest("최상위 값이 객체가 아니다")
            }
        }

        guard object["jsonrpc"]?.stringValue == "2.0" else {
            throw MCPEnvelopeError.invalidRequest("jsonrpc 는 \"2.0\" 이어야 한다")
        }
        guard let method = object["method"]?.stringValue, !method.isEmpty else {
            throw MCPEnvelopeError.invalidRequest("method 가 없다")
        }

        let id: MCPRequestID?
        switch object["id"] {
        case .none:
            id = nil
        case .some(.null):
            throw MCPEnvelopeError.invalidRequest("id 는 null 일 수 없다")
        case .some(let value):
            guard let parsed = MCPRequestID(value) else {
                throw MCPEnvelopeError.invalidRequest("id 는 수 또는 문자열이어야 한다")
            }
            id = parsed
        }

        let params: [String: ToolValue]
        switch object["params"] {
        case .none, .some(.null):
            params = [:]
        case .some(let value):
            guard let object = value.objectValue else {
                throw MCPEnvelopeError.invalidRequest("params 는 객체여야 한다")
            }
            params = object
        }

        return MCPRequest(id: id, method: method, params: params)
    }
}

// MARK: - 오류 본문

struct MCPErrorPayload: Equatable, Sendable {
    let code: Int
    let message: String
    /// 기계가 읽을 부가 정보. 사용자 데이터를 담지 않는다.
    let data: ToolValue?

    init(code: Int, message: String, data: ToolValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    var value: ToolValue {
        var fields: [String: ToolValue] = [
            "code": .integer(code),
            "message": .string(message)
        ]
        if let data { fields["data"] = data }
        return .object(fields)
    }
}

// MARK: - 응답

/// 나가는 JSON-RPC 메시지.
enum MCPResponse: Equatable, Sendable {

    case result(id: MCPRequestID, ToolValue)

    /// 실패. `id`가 `nil`이면 `"id":null`로 나간다 — 요청 식별자를 읽지 못한 경우다.
    case failure(id: MCPRequestID?, MCPErrorPayload)

    /// 서버→클라이언트 알림. `id`가 없다.
    case notification(method: String, params: ToolValue?)

    /// 와이어에 나갈 문자열. 키는 사전순으로 고정된다.
    ///
    /// 봉투를 `ToolValue.object`로 만들고 `jsonText`에 맡기지 않는 이유:
    /// `id`는 수와 문자열을 모두 가질 수 있고, `.null`도 유효한 값이다.
    /// `ToolValue`로 옮기면 두 표현 사이에 변환이 하나 더 생긴다.
    var jsonText: String {
        switch self {
        case .result(let id, let value):
            return "{\"id\":\(id.jsonText),\"jsonrpc\":\"2.0\",\"result\":\(value.jsonText)}"
        case .failure(let id, let payload):
            let identifier = id?.jsonText ?? "null"
            return "{\"error\":\(payload.value.jsonText),\"id\":\(identifier),\"jsonrpc\":\"2.0\"}"
        case .notification(let method, let params):
            guard let params else {
                return "{\"jsonrpc\":\"2.0\",\"method\":\(ToolValue.quoted(method))}"
            }
            return "{\"jsonrpc\":\"2.0\",\"method\":\(ToolValue.quoted(method)),"
                + "\"params\":\(params.jsonText)}"
        }
    }

    /// 오류 응답을 만든다.
    static func failure(
        id: MCPRequestID?,
        code: Int,
        message: String,
        data: ToolValue? = nil
    ) -> MCPResponse {
        .failure(id: id, MCPErrorPayload(code: code, message: message, data: data))
    }
}
