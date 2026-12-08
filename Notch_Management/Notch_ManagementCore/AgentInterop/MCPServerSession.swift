import Foundation

// MARK: - Task 3 · host-free MCP 서버

/// 서버가 광고하는 이름과 버전.
struct MCPServerIdentity: Equatable, Sendable {
    let name: String
    let version: String

    init(name: String = "Notch Manager", version: String = "0.1.0") {
        self.name = name
        self.version = version
    }

    var value: ToolValue {
        .object(["name": .string(name), "version": .string(version)])
    }
}

/// 이 구현이 이해하는 MCP 프로토콜 버전.
enum MCPProtocolVersion {
    /// 요청별 `_meta`를 쓰는 stateless 버전.
    static let current = "2026-07-28"

    /// `initialize`와 `notifications/initialized`를 쓰는 마지막 legacy 버전.
    static let latestLegacy = "2025-11-25"

    static let supported = [current, latestLegacy]
}

/// transport에 의존하지 않는 MCP 요청 처리기.
///
/// stdio와 loopback HTTP 중 무엇을 고르더라도 같은 디스패치를 사용하도록 JSON-RPC
/// 요청과 응답만 다룬다. 2026-07-28 요청은 요청별 `_meta`로 검증해 stateless하게
/// 처리하고, 이전 클라이언트는 한 연결마다 이 타입을 하나 만들어 legacy 초기화 상태를
/// 격리한다. Core Provider와 ToolRuntime은 앱 타깃에서 MainActor에 속하므로, 이 경계도
/// 같은 실행자에서 직렬화한다. transport의 블로킹 I/O는 이 타입 밖에서 수행해야 한다.
@MainActor
final class MCPServerSession {

    private enum LegacyPhase {
        case idle
        case awaitingInitializedNotification
        case ready
    }

    private let runtime: ToolRuntime
    private let context: AgentContext
    private let identity: MCPServerIdentity
    private let instructions: String?
    private var legacyPhase: LegacyPhase = .idle

    init(
        runtime: ToolRuntime,
        context: AgentContext,
        identity: MCPServerIdentity? = nil,
        instructions: String? = nil
    ) {
        self.runtime = runtime
        self.context = context
        self.identity = identity ?? MCPServerIdentity()
        self.instructions = instructions
    }

    /// transport가 읽은 JSON 한 건을 처리한다. 알림에는 응답하지 않는다.
    func handle(_ json: String) async -> MCPResponse? {
        do {
            return await handle(try MCPRequest.decode(json))
        } catch let error as MCPEnvelopeError {
            return .failure(id: nil, code: error.code, message: error.message)
        } catch {
            return .failure(
                id: nil,
                code: MCPErrorCode.internalError,
                message: "요청을 처리하지 못했다"
            )
        }
    }

    /// 이미 디코딩된 요청을 처리한다. 테스트와 in-process transport가 이 경로를 쓴다.
    func handle(_ request: MCPRequest) async -> MCPResponse? {
        guard let id = request.id else {
            consume(request)
            return nil
        }

        // initialize 자체는 요청별 메타데이터가 없는 legacy 진입점이다.
        if request.method == "initialize", request.params["_meta"] == nil {
            return initialize(id: id, params: request.params)
        }

        if let metadataValue = request.params["_meta"] {
            guard let metadata = metadataValue.objectValue else {
                return invalidParams(id: id, "_meta 는 객체여야 한다")
            }
            guard let requestedVersion = metadata[
                "modelcontextprotocol/protocolVersion"
            ]?.stringValue else {
                return invalidParams(id: id, "_meta 에 MCP 프로토콜 버전이 없다")
            }
            guard requestedVersion == MCPProtocolVersion.current else {
                return unsupportedVersion(id: id, requested: requestedVersion)
            }
            return await dispatchModern(request, id: id)
        }

        return await dispatchLegacy(request, id: id)
    }

    /// 같은 transport 연결을 재사용할 때 legacy 상태와 세션 승인을 함께 비운다.
    func reset() {
        legacyPhase = .idle
        runtime.resetSessionApprovals()
    }

    // MARK: 초기화와 버전

    private func initialize(
        id: MCPRequestID,
        params: [String: ToolValue]
    ) -> MCPResponse {
        guard legacyPhase == .idle else {
            return .failure(
                id: id,
                code: MCPErrorCode.invalidRequest,
                message: "MCP 세션이 이미 초기화되었다"
            )
        }
        guard params["protocolVersion"]?.stringValue != nil else {
            return invalidParams(id: id, "protocolVersion 이 없다")
        }
        guard params["capabilities"]?.objectValue != nil else {
            return invalidParams(id: id, "capabilities 는 객체여야 한다")
        }
        guard let clientInfo = params["clientInfo"]?.objectValue,
              clientInfo["name"]?.stringValue != nil,
              clientInfo["version"]?.stringValue != nil else {
            return invalidParams(id: id, "clientInfo 에 name 과 version 이 필요하다")
        }

        legacyPhase = .awaitingInitializedNotification

        var result: [String: ToolValue] = [
            "protocolVersion": .string(MCPProtocolVersion.latestLegacy),
            "capabilities": capabilitiesValue,
            "serverInfo": identity.value
        ]
        if let instructions { result["instructions"] = .string(instructions) }
        return .result(id: id, .object(result))
    }

    private func unsupportedVersion(id: MCPRequestID, requested: String) -> MCPResponse {
        .failure(
            id: id,
            code: MCPErrorCode.unsupportedProtocolVersion,
            message: "지원하지 않는 MCP 프로토콜 버전이다",
            data: .object([
                "requested": .string(requested),
                "supported": .strings(MCPProtocolVersion.supported)
            ])
        )
    }

    // MARK: 디스패치

    private func dispatchModern(
        _ request: MCPRequest,
        id: MCPRequestID
    ) async -> MCPResponse {
        switch request.method {
        case "server/discover":
            var result: [String: ToolValue] = [
                "supportedVersions": .strings(MCPProtocolVersion.supported),
                "capabilities": capabilitiesValue,
                "_meta": serverMetadata
            ]
            if let instructions { result["instructions"] = .string(instructions) }
            return .result(id: id, .object(result))
        case "ping":
            return .result(id: id, withServerMetadata(.object([:])))
        case "tools/list":
            return listTools(id: id, params: request.params, includeModernMetadata: true)
        case "tools/call":
            return await callTool(id: id, params: request.params, includeModernMetadata: true)
        default:
            return methodNotFound(id: id, method: request.method)
        }
    }

    private func dispatchLegacy(
        _ request: MCPRequest,
        id: MCPRequestID
    ) async -> MCPResponse {
        guard legacyPhase == .ready else {
            return .failure(
                id: id,
                code: MCPErrorCode.notInitialized,
                message: "initialize 완료 전에 요청을 처리할 수 없다"
            )
        }

        switch request.method {
        case "ping":
            return .result(id: id, .object([:]))
        case "tools/list":
            return listTools(id: id, params: request.params, includeModernMetadata: false)
        case "tools/call":
            return await callTool(id: id, params: request.params, includeModernMetadata: false)
        default:
            return methodNotFound(id: id, method: request.method)
        }
    }

    /// JSON-RPC notification은 응답하지 않는다. legacy 초기화 완료 알림만 상태를 바꾼다.
    private func consume(_ request: MCPRequest) {
        guard request.method == "notifications/initialized",
              request.params["_meta"] == nil,
              legacyPhase == .awaitingInitializedNotification else { return }
        legacyPhase = .ready
    }

    // MARK: 도구 목록

    private func listTools(
        id: MCPRequestID,
        params: [String: ToolValue],
        includeModernMetadata: Bool
    ) -> MCPResponse {
        if let cursor = params["cursor"], !cursor.isNull {
            return invalidParams(id: id, "이 서버가 발급하지 않은 cursor 다")
        }

        do {
            let tools = try runtime.tools(availableIn: context.capabilities).map(toolValue)
            var result: ToolValue = .object(["tools": .array(tools)])
            if includeModernMetadata { result = withServerMetadata(result) }
            return .result(id: id, result)
        } catch {
            return .failure(
                id: id,
                code: MCPErrorCode.internalError,
                message: "도구 스키마를 직렬화하지 못했다"
            )
        }
    }

    private func toolValue(_ descriptor: ToolDescriptor) throws -> ToolValue {
        .object([
            "name": .string(descriptor.name),
            "description": .string(descriptor.summary),
            "inputSchema": try ToolValue.parse(descriptor.inputSchema.jsonSchemaText),
            "outputSchema": try ToolValue.parse(descriptor.outputSchema.jsonSchemaText)
        ])
    }

    // MARK: 도구 호출

    private func callTool(
        id: MCPRequestID,
        params: [String: ToolValue],
        includeModernMetadata: Bool
    ) async -> MCPResponse {
        guard let name = params["name"]?.stringValue, !name.isEmpty else {
            return invalidParams(id: id, "도구 name 이 없다")
        }

        let arguments: [String: ToolValue]
        switch params["arguments"] {
        case .none, .some(.null):
            arguments = [:]
        case .some(let value):
            guard let object = value.objectValue else {
                return invalidParams(id: id, "arguments 는 객체여야 한다")
            }
            arguments = object
        }

        do {
            let outcome = try await runtime.invoke(name, arguments: arguments, in: context)
            var result: ToolValue = .object([
                "content": .array([
                    .object(["type": .string("text"), "text": .string(outcome.text)])
                ]),
                "structuredContent": outcome.value,
                "isError": .boolean(outcome.isError)
            ])
            if includeModernMetadata { result = withServerMetadata(result) }
            return .result(id: id, result)
        } catch let failure as ToolInvocationFailure {
            return invocationFailure(failure, id: id)
        } catch {
            return .failure(
                id: id,
                code: MCPErrorCode.internalError,
                message: "도구 호출을 처리하지 못했다"
            )
        }
    }

    private func invocationFailure(
        _ failure: ToolInvocationFailure,
        id: MCPRequestID
    ) -> MCPResponse {
        let code: Int
        switch failure {
        case .notRegistered, .invalidArguments:
            code = MCPErrorCode.invalidParams
        case .restricted:
            code = MCPErrorCode.toolRestricted
        case .notImplemented:
            code = MCPErrorCode.internalError
        }
        return .failure(
            id: id,
            code: code,
            message: failure.message,
            data: .object(["tool": .string(failure.toolName)])
        )
    }

    // MARK: 응답 공통부

    private var capabilitiesValue: ToolValue {
        .object(["tools": .object(["listChanged": .boolean(false)])])
    }

    private var serverMetadata: ToolValue {
        .object(["io.modelcontextprotocol/serverInfo": identity.value])
    }

    private func withServerMetadata(_ value: ToolValue) -> ToolValue {
        guard case .object(var fields) = value else { return value }
        fields["_meta"] = serverMetadata
        return .object(fields)
    }

    private func invalidParams(id: MCPRequestID, _ message: String) -> MCPResponse {
        .failure(id: id, code: MCPErrorCode.invalidParams, message: message)
    }

    private func methodNotFound(id: MCPRequestID, method: String) -> MCPResponse {
        .failure(
            id: id,
            code: MCPErrorCode.methodNotFound,
            message: "지원하지 않는 MCP 메서드다",
            data: .object(["method": .string(method)])
        )
    }
}
