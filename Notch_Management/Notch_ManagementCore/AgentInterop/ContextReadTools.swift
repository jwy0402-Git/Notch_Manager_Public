import Foundation

// MARK: - Task 4 · 컨텍스트 읽기 도구
//
// 지금까지 `ToolRuntime`과 `MCPServerSession`은 완성돼 있었지만 등록할 도구가
// 하나도 없었다. `tools/list`는 빈 배열을, `tools/call`은 항상 미등록 오류를 냈다.
// 여기서 Provider 6종을 도구로 광고해 그 배관이 실제 값을 나른다.
//
// # 왜 Provider마다 도구를 하나씩 두는가
// 하나의 `context.get(kind:)`로 묶으면 스키마가 "kind에 따라 달라지는 객체"가 되고,
// 에이전트는 어떤 필드가 돌아올지 스키마만 보고는 알 수 없다. MCP에서 도구 설명은
// 사용법의 전부이므로(`ToolSchemaProperty.summary` 주석), 반환 형태가 다르면
// 도구를 나누는 편이 에이전트에게 정직하다.
//
// # 왜 전부 notRequired 인가
// 여섯 도구 모두 읽기 전용이고 부작용이 없다. `ToolConfirmationPolicy.notRequired`
// 주석이 요구하는 조건 그대로다. 읽기에 확인을 걸면 사용자는 의미 없는 대화상자에
// 길들여지고, 정작 쓰기 확인을 받을 때 그냥 승인하게 된다.
//
// # 값이 없을 때와 못 읽을 때
// Provider는 값이 없으면 `nil`을, 능력이 없으면 `ProviderError`를 던진다. 전자는
// 정상 결과(`null`)로, 후자는 `ToolOutcome.failure`로 나간다. 둘을 뭉치면
// 에이전트가 "클립보드가 비었다"와 "클립보드를 읽을 수 없다"를 구별하지 못한다.

// MARK: - 클립보드

struct ClipboardReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.clipboard",
        summary: "현재 클립보드의 텍스트를 읽는다. 비어 있으면 text 가 null 이다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "text", type: .string,
                               summary: "클립보드 텍스트. 텍스트가 아니거나 비었으면 null")
        ]),
        requiredCapability: .clipboardRead,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        .object(["text": .string(orNull: try await context.clipboard.text())])
    }
}

// MARK: - 선택 텍스트

struct SelectionReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.selection",
        summary: "최전면 앱에서 선택된 텍스트를 읽는다. 선택이 없으면 text 가 null 이다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "text", type: .string,
                               summary: "선택된 텍스트. 선택이 없으면 null")
        ]),
        requiredCapability: .selectionRead,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        .object(["text": .string(orNull: try await context.selection.selectedText())])
    }
}

// MARK: - 캡처

struct CaptureReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.capture",
        summary: "저장된 화면 캡처 하나를 조회한다. id 를 주지 않으면 가장 최근 캡처를 돌려준다. "
               + "새 캡처를 만들지는 않는다.",
        inputSchema: ToolSchema([
            ToolSchemaProperty(name: "id", type: .string,
                               summary: "조회할 캡처 식별자. 생략하면 최근 캡처")
        ]),
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "capture", type: .object,
                               summary: "캡처 정보. 해당 캡처가 없으면 null")
        ]),
        requiredCapability: .captureRead,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        let reference: CaptureReference?
        if let id = arguments.string("id"), !id.isEmpty {
            reference = try await context.screenshot.capture(id: id)
        } else {
            reference = try await context.screenshot.latestCapture()
        }
        return .object(["capture": AgentToolValues.capture(reference)])
    }
}

// MARK: - 리포지터리

struct RepositoryReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.repository",
        summary: "현재 작업 중인 git 리포지터리의 경로·브랜치·worktree 를 읽는다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "repository", type: .object,
                               summary: "리포지터리 정보. 리포지터리 맥락이 없으면 null")
        ]),
        requiredCapability: .repositoryContext,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        .object(["repository": AgentToolValues.repository(try await context.repository.current())])
    }
}

// MARK: - 워크스페이스

struct WorkspaceReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.workspaces",
        summary: "저장된 워크스페이스 스냅샷 목록과 현재 워크스페이스를 읽는다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "current", type: .object,
                               summary: "현재 워크스페이스. 없으면 null"),
            ToolSchemaProperty(name: "latest", type: .object,
                               summary: "가장 최근 저장된 스냅샷. 없으면 null"),
            ToolSchemaProperty(name: "saved", type: .array,
                               summary: "저장된 스냅샷 목록", itemType: .object)
        ]),
        requiredCapability: .workspaceRead,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        let workspace = context.workspace
        return .object([
            "current": AgentToolValues.workspace(try await workspace.currentWorkspace()),
            "latest": AgentToolValues.workspace(try await workspace.latestSnapshot()),
            "saved": .array(try await workspace.savedWorkspaces().map { AgentToolValues.workspace($0) })
        ])
    }
}

// MARK: - 디스플레이

struct DisplayTopologyReadTool: ToolHandler {

    let descriptor = ToolDescriptor(
        name: "context.displays",
        summary: "현재 연결된 디스플레이 구성을 읽는다. 창 배치를 계획할 때 쓴다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "displays", type: .array,
                               summary: "디스플레이 목록", itemType: .object)
        ]),
        requiredCapability: .workspaceRead,
        confirmationPolicy: .notRequired,
        category: .read
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        let topology = try await context.workspace.displayTopology()
        return .object([
            "displays": .array(topology.displays.map { AgentToolValues.display($0) })
        ])
    }
}

// MARK: - Provider 값 → ToolValue

/// Provider가 돌려주는 값 타입을 MCP가 나를 수 있는 형태로 옮긴다.
///
/// # 왜 Codable 자동 인코딩을 쓰지 않는가
/// `ToolDescriptor`가 스키마를 손으로 선언하는 것과 같은 이유다. 자동 인코딩은
/// Swift 프로퍼티 이름을 그대로 흘려보내므로, 타입을 리팩터링하면 **광고한 스키마는
/// 그대로인데 실제 필드 이름만 조용히 바뀐다.** 옮기는 코드를 눈에 보이게 두면
/// 스키마와 함께 고치게 된다.

enum AgentToolValues {

    static func capture(_ reference: CaptureReference?) -> ToolValue {
        guard let reference else { return .null }
        return .object([
            "id": .string(reference.id),
            "imagePath": .string(reference.imagePath.path),
            "sourceBundleID": .string(orNull: reference.sourceBundleID),
            "capturedAt": .string(ISO8601DateFormatter().string(from: reference.capturedAt)),
            "annotations": .array(reference.annotations.map { annotation($0) })
        ])
    }

    static func annotation(_ value: CaptureAnnotation) -> ToolValue {
        .object([
            "text": .string(value.text),
            "normalizedX": .number(value.normalizedX),
            "normalizedY": .number(value.normalizedY)
        ])
    }

    static func repository(_ value: RepositoryContext?) -> ToolValue {
        guard let value else { return .null }
        return .object([
            "repoPath": .string(value.repoPath),
            "branch": .string(orNull: value.branch),
            "worktreeID": .string(orNull: value.worktreeID),
            "worktreePath": .string(orNull: value.worktreePath)
        ])
    }

    static func workspace(_ value: WorkspaceReference?) -> ToolValue {
        guard let value else { return .null }
        return .object([
            "id": .string(value.id),
            "title": .string(orNull: value.title),
            "capturedAt": .string(ISO8601DateFormatter().string(from: value.capturedAt)),
            "itemCount": .integer(value.itemCount)
        ])
    }

    static func display(_ value: DisplayTopologySummary.Display) -> ToolValue {
        .object([
            "identifier": .string(value.identifier),
            "widthPoints": .number(value.widthPoints),
            "heightPoints": .number(value.heightPoints),
            "scale": .number(value.scale),
            "isMain": .boolean(value.isMain)
        ])
    }
}

// MARK: - 묶음 등록

extension ToolRuntime {

    /// 읽기 도구 6종. 등록은 원자적이므로 하나라도 이름이 겹치면 아무것도 붙지 않는다.
    ///
    /// 여기 없는 것은 의도적이다 — 새 캡처(`screenCapture`)나 창 이동
    /// (`windowPositioning`)은 부작용이 있어 확인 정책과 함께 따로 다뤄야 한다.
    static var contextReadTools: [any ToolHandler] {
        [
            ClipboardReadTool(),
            SelectionReadTool(),
            CaptureReadTool(),
            RepositoryReadTool(),
            WorkspaceReadTool(),
            DisplayTopologyReadTool()
        ]
    }
}
