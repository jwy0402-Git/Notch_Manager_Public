import Foundation
import Testing

// ToolRuntime과 MCPServerSession은 완성돼 있었지만 등록할 도구가 없었다.
// tools/list는 빈 배열을, tools/call은 항상 미등록 오류를 냈다.
//
// 여기서 검증하는 것은 그 배관이 실제 값을 나르는가, 그리고 **에이전트에게
// 정직한가**다. 값이 없는 것과 못 읽는 것을 구별하는가, Public Edition에서
// 광고하면 안 되는 도구를 감추는가, 읽기 도구가 확인을 요구하지 않는가.

private func runtime(_ handlers: [any ToolHandler] = ToolRuntime.contextReadTools) -> ToolRuntime {
    let value = ToolRuntime()
    try! value.register(contentsOf: handlers)
    return value
}

private func personalContext(_ providers: ContextProviders) -> AgentContext {
    AgentContext.personalEdition(providers: providers)
}

// MARK: - 등록과 광고

@Suite("컨텍스트 읽기 도구 — 무엇을 광고하는가")
struct ContextReadToolAdvertisementTests {

    @Test("여섯 도구가 모두 등록된다")
    func allToolsRegister() {
        let names = Set(runtime().tools(availableIn: .personalEdition).map(\.name))
        #expect(names == [
            "context.clipboard", "context.selection", "context.capture",
            "context.repository", "context.workspaces", "context.displays"
        ])
    }

    @Test("읽기 도구는 확인을 요구하지 않는다 — 의미 없는 대화상자는 쓰기 확인을 무디게 만든다")
    func readToolsNeverConfirm() {
        for descriptor in runtime().tools(availableIn: .personalEdition) {
            #expect(descriptor.confirmationPolicy == .notRequired)
            #expect(descriptor.category == .read)
        }
    }

    @Test("Public Edition에서는 샌드박스가 막는 도구가 광고되지 않는다")
    func publicEditionHidesSandboxBlockedTools() {
        let names = Set(runtime().tools(availableIn: .publicEdition).map(\.name))

        // 선택 텍스트(AX 트리)와 임의 경로 git 접근은 샌드박스에서 차단된다.
        #expect(names.contains("context.selection") == false)
        #expect(names.contains("context.repository") == false)
        // 클립보드·캡처·워크스페이스는 컨테이너 안에서 가능하다.
        #expect(names.contains("context.clipboard"))
        #expect(names.contains("context.capture"))
        #expect(names.contains("context.workspaces"))
    }

    @Test("모든 도구가 출력 스키마를 선언한다 — 스키마가 곧 사용법이다")
    func everyToolDeclaresOutputSchema() {
        for descriptor in runtime().tools(availableIn: .personalEdition) {
            #expect(descriptor.outputSchema.properties.isEmpty == false)
            #expect(descriptor.summary.isEmpty == false)
            for property in descriptor.outputSchema.properties {
                #expect(property.summary.isEmpty == false)
            }
        }
    }
}

// MARK: - 값 전달

@Suite("컨텍스트 읽기 도구 — 값을 그대로 나른다")
struct ContextReadToolValueTests {

    private func invoke(_ name: String) async throws -> ToolValue {
        try await runtime()
            .invoke(name, arguments: [:], in: personalContext(ProviderFixture.fullyStubbed()))
            .value
    }

    @Test("클립보드 텍스트를 돌려준다")
    func readsClipboard() async throws {
        #expect(try await invoke("context.clipboard").objectValue?["text"]?.stringValue == "클립보드 내용")
    }

    @Test("선택 텍스트를 돌려준다")
    func readsSelection() async throws {
        #expect(try await invoke("context.selection").objectValue?["text"]?.stringValue == "선택된 텍스트")
    }

    @Test("리포지터리 경로와 브랜치를 돌려준다")
    func readsRepository() async throws {
        let repository = try await invoke("context.repository").objectValue?["repository"]?.objectValue
        #expect(repository?["branch"]?.stringValue == "feat/agent-interop")
        #expect(repository?["repoPath"]?.stringValue == ProviderFixture.repository.repoPath)
        #expect(repository?["worktreeID"]?.stringValue == "wt-42")
    }

    @Test("워크스페이스는 현재·최근·목록을 함께 돌려준다")
    func readsWorkspaces() async throws {
        let value = try await invoke("context.workspaces").objectValue
        #expect(value?["current"]?.objectValue?["id"]?.stringValue == "ws-current")
        #expect(value?["latest"]?.objectValue?["id"]?.stringValue == "ws-2")
        #expect(value?["saved"]?.arrayValue?.count == 2)
    }

    @Test("디스플레이 구성을 돌려준다 — 창 배치를 계획하려면 필요하다")
    func readsDisplays() async throws {
        let displays = try await invoke("context.displays").objectValue?["displays"]?.arrayValue
        #expect(displays?.count == 2)
        #expect(displays?.first?.objectValue?["identifier"]?.stringValue == "built-in")
        #expect(displays?.first?.objectValue?["isMain"]?.booleanValue == true)
    }

    @Test("캡처는 id 를 주지 않으면 최근 것을 돌려준다")
    func readsLatestCaptureByDefault() async throws {
        let capture = try await invoke("context.capture").objectValue?["capture"]?.objectValue
        #expect(capture?["id"]?.stringValue == "cap-1")
        #expect(capture?["sourceBundleID"]?.stringValue == "com.example.App")
    }

    @Test("캡처는 id 를 주면 그 캡처를 돌려준다")
    func readsCaptureByID() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            screenshot: MockScreenshotProvider(
                latest: ProviderFixture.capture(id: "latest"),
                byID: ["wanted": ProviderFixture.capture(id: "wanted", path: "/tmp/w.png")]
            )
        )
        let outcome = try await runtime().invoke(
            "context.capture", arguments: ["id": .string("wanted")], in: personalContext(providers)
        )

        #expect(outcome.value.objectValue?["capture"]?.objectValue?["id"]?.stringValue == "wanted")
    }

    @Test("캡처 주석이 함께 실린다 — 사용자의 지시가 거기 있다")
    func carriesAnnotations() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            screenshot: MockScreenshotProvider(latest: ProviderFixture.capture(
                annotations: [ProviderFixture.annotation("여기를 고쳐줘", x: 0.5, y: 0.25)]
            ))
        )
        let outcome = try await runtime().invoke(
            "context.capture", arguments: [:], in: personalContext(providers)
        )

        let annotations = outcome.value.objectValue?["capture"]?
            .objectValue?["annotations"]?.arrayValue
        #expect(annotations?.count == 1)
        #expect(annotations?.first?.objectValue?["text"]?.stringValue == "여기를 고쳐줘")
        #expect(annotations?.first?.objectValue?["normalizedY"]?.doubleValue == 0.25)
    }
}

// MARK: - 비어 있음 vs 못 읽음

@Suite("컨텍스트 읽기 도구 — 비어 있는 것과 못 읽는 것을 구별한다")
struct ContextReadToolAbsenceTests {

    @Test("값이 없으면 null 을 돌려준다 — 실패가 아니다")
    func emptyValueIsNotFailure() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            clipboard: MockClipboardProvider(text: nil)
        )
        let outcome = try await runtime().invoke(
            "context.clipboard", arguments: [:], in: personalContext(providers)
        )

        #expect(outcome.isError == false)
        #expect(outcome.value.objectValue?["text"]?.isNull == true)
    }

    @Test("없는 캡처를 물으면 null — 오류로 만들지 않는다")
    func missingCaptureIsNull() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            screenshot: MockScreenshotProvider(latest: nil, byID: [:])
        )
        let outcome = try await runtime().invoke(
            "context.capture", arguments: ["id": .string("없음")], in: personalContext(providers)
        )

        #expect(outcome.isError == false)
        #expect(outcome.value.objectValue?["capture"]?.isNull == true)
    }

    @Test("Provider가 실패하면 오류로 전달된다 — 비었다고 속이지 않는다")
    func providerFailureSurfacesAsError() async throws {
        let providers = ProviderFixture.fullyStubbed().replacing(
            clipboard: MockClipboardProvider(error: .unavailable(capability: "clipboardRead"))
        )
        let outcome = try await runtime().invoke(
            "context.clipboard", arguments: [:], in: personalContext(providers)
        )

        #expect(outcome.isError)
    }

    @Test("능력이 없는 Edition에서는 호출 자체가 거부된다")
    func unavailableCapabilityRejectsInvocation() async {
        let context = AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed())

        await #expect(throws: ToolInvocationFailure.self) {
            _ = try await runtime().invoke("context.selection", arguments: [:], in: context)
        }
    }
}
