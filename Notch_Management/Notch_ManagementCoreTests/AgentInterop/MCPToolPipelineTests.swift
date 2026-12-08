import Foundation
import Testing

// MCPServerSession · ToolRuntime · 도구는 각각 따로 검증돼 있다. 그런데 셋을 잇는
// 배관이 끊겨 있으면 어느 단위 테스트도 실패하지 않는다 — 실제로 이번 작업 직전까지
// 등록된 도구가 하나도 없어 `tools/list`가 빈 배열을 돌려주고 있었고, 그것을
// 알아차린 테스트는 없었다.
//
// 여기서는 JSON 한 줄을 넣고 JSON 한 줄을 받는다. 그 사이의 계층은 보지 않는다.

@MainActor
private func session(
    tools: [any ToolHandler],
    context: AgentContext = AgentContext.personalEdition(providers: ProviderFixture.fullyStubbed()),
    gate: any ToolConfirmationGate = ApprovingToolConfirmationGate()
) -> MCPServerSession {
    let runtime = ToolRuntime(confirmationGate: gate)
    try! runtime.register(contentsOf: tools)
    return MCPServerSession(runtime: runtime, context: context)
}

/// 2026-07-28 stateless 요청.
///
/// 이 버전은 요청마다 `_meta`로 프로토콜 버전을 실어야 하고, 그것이 없으면 legacy
/// 경로로 떨어져 `initialize` 전 요청으로 거부된다. 그 규칙까지가 배관의 일부다.
private func request(_ method: String, arguments: String = "") -> String {
    let meta = #""_meta":{"modelcontextprotocol/protocolVersion":"\#(MCPProtocolVersion.current)"}"#
    let params = arguments.isEmpty ? "{\(meta)}" : "{\(arguments),\(meta)}"
    return #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
}

private func resultObject(_ response: MCPResponse?) -> [String: ToolValue]? {
    guard let json = response?.jsonText,
          let parsed = try? ToolValue.parseObject(json) else { return nil }
    return parsed["result"]?.objectValue
}

// MARK: - 광고

@MainActor
@Suite("MCP 배관 — tools/list 가 실제 도구를 광고한다")
struct MCPToolListPipelineTests {

    @Test("등록한 읽기 도구가 JSON으로 광고된다")
    func advertisesRegisteredTools() async throws {
        let response = await session(tools: ToolRuntime.contextReadTools)
            .handle(request("tools/list"))
        let tools = resultObject(response)?["tools"]?.arrayValue ?? []

        let names = Set(tools.compactMap { $0.objectValue?["name"]?.stringValue })
        #expect(names.contains("context.clipboard"))
        #expect(names.contains("context.displays"))
        #expect(tools.count == ToolRuntime.contextReadTools.count)
    }

    @Test("도구마다 설명과 입력 스키마가 함께 나간다 — 에이전트가 보는 것은 이것뿐이다")
    func advertisesSchemas() async throws {
        let response = await session(tools: ToolRuntime.contextReadTools)
            .handle(request("tools/list"))
        let tools = resultObject(response)?["tools"]?.arrayValue ?? []

        for tool in tools {
            let object = tool.objectValue
            #expect(object?["description"]?.stringValue?.isEmpty == false)
            #expect(object?["inputSchema"]?.objectValue != nil)
        }
    }

    @Test("Public Edition 세션은 샌드박스가 막는 도구를 광고하지 않는다")
    func publicEditionAdvertisesLess() async throws {
        let response = await session(
            tools: ToolRuntime.contextReadTools,
            context: AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed())
        ).handle(request("tools/list"))

        let names = Set(
            (resultObject(response)?["tools"]?.arrayValue ?? [])
                .compactMap { $0.objectValue?["name"]?.stringValue }
        )
        #expect(names.contains("context.selection") == false)
        #expect(names.contains("context.clipboard"))
    }
}

// MARK: - 호출

@MainActor
@Suite("MCP 배관 — tools/call 이 실제 값을 돌려준다")
struct MCPToolCallPipelineTests {

    @Test("클립보드 값이 structuredContent 로 나온다")
    func returnsStructuredContent() async throws {
        let response = await session(tools: ToolRuntime.contextReadTools).handle(
            request("tools/call", arguments: #""name":"context.clipboard","arguments":{}"#)
        )
        let result = resultObject(response)

        #expect(result?["isError"]?.booleanValue == false)
        #expect(result?["structuredContent"]?.objectValue?["text"]?.stringValue == "클립보드 내용")
    }

    @Test("텍스트 블록에도 같은 내용이 실린다 — 구조화 결과를 못 읽는 클라이언트를 위해")
    func returnsTextBlock() async throws {
        let response = await session(tools: ToolRuntime.contextReadTools).handle(
            request("tools/call", arguments: #""name":"context.clipboard","arguments":{}"#)
        )
        let content = resultObject(response)?["content"]?.arrayValue?.first?.objectValue

        #expect(content?["type"]?.stringValue == "text")
        #expect(content?["text"]?.stringValue?.contains("클립보드 내용") == true)
    }

    @Test("인자가 도구까지 전달된다")
    func forwardsArguments() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            screenshot: MockScreenshotProvider(
                latest: ProviderFixture.capture(id: "latest"),
                byID: ["wanted": ProviderFixture.capture(id: "wanted")]
            )
        )
        let response = await session(
            tools: ToolRuntime.contextReadTools,
            context: AgentContext.personalEdition(providers: providers)
        ).handle(
            request("tools/call", arguments: #""name":"context.capture","arguments":{"id":"wanted"}"#)
        )

        let capture = resultObject(response)?["structuredContent"]?
            .objectValue?["capture"]?.objectValue
        #expect(capture?["id"]?.stringValue == "wanted")
    }

    @Test("등록되지 않은 도구는 오류로 돌아온다")
    func unknownToolFails() async throws {
        let response = await session(tools: ToolRuntime.contextReadTools).handle(
            request("tools/call", arguments: #""name":"context.nothing","arguments":{}"#)
        )
        let json = response?.jsonText ?? ""

        #expect(json.contains("\"error\""))
    }

    @Test("Provider 실패는 isError 로 표시된다 — JSON-RPC 오류로 승격하지 않는다")
    func providerFailureIsToolError() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            clipboard: MockClipboardProvider(error: .permissionDenied(capability: "clipboardRead"))
        )
        let response = await session(
            tools: ToolRuntime.contextReadTools,
            context: AgentContext.personalEdition(providers: providers)
        ).handle(
            request("tools/call", arguments: #""name":"context.clipboard","arguments":{}"#)
        )

        #expect(resultObject(response)?["isError"]?.booleanValue == true)
    }
}

// MARK: - Handoff 왕복

@MainActor
@Suite("MCP 배관 — Handoff 저장 후 조회")
struct MCPHandoffPipelineTests {

    @Test("저장한 아티팩트를 같은 세션에서 다시 읽는다")
    func saveThenList() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mcp-handoff-\(UUID().uuidString)", isDirectory: true)
        let store = HandoffArtifactStore(directory: directory)
        let server = session(tools: ToolRuntime.handoffTools(store: store))

        let saved = await server.handle(request(
            "tools/call",
            arguments: #""name":"handoff.save","arguments":{"id":"round-trip","note":"완료"}"#
        ))
        #expect(resultObject(saved)?["isError"]?.booleanValue == false)

        let listed = await server.handle(request(
            "tools/call", arguments: #""name":"handoff.list","arguments":{}"#
        ))
        let artifacts = resultObject(listed)?["structuredContent"]?
            .objectValue?["artifacts"]?.arrayValue

        #expect(artifacts?.count == 1)
        #expect(artifacts?.first?.objectValue?["note"]?.stringValue == "완료")
    }

    @Test("승인하지 않으면 저장되지 않고 목록도 비어 있다")
    func deniedSaveLeavesNothing() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mcp-handoff-\(UUID().uuidString)", isDirectory: true)
        let store = HandoffArtifactStore(directory: directory)
        let server = session(
            tools: ToolRuntime.handoffTools(store: store),
            gate: DenyingToolConfirmationGate()
        )

        let saved = await server.handle(request(
            "tools/call", arguments: #""name":"handoff.save","arguments":{"id":"denied"}"#
        ))
        #expect(resultObject(saved)?["isError"]?.booleanValue == true)
        #expect(store.exists(id: "denied") == false)
    }
}
