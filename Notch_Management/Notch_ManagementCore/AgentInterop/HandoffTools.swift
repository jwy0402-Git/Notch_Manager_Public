import Foundation

// MARK: - Task 4 · Handoff 도구
//
// 읽기 도구가 에이전트에게 **맥락을 주는** 쪽이라면, 이쪽은 에이전트가 만든 것을
// **남기는** 쪽이다. 산출물이 남지 않으면 대화가 끝나는 순간 작업도 사라진다.
//
// # 쓰기 범위를 아티팩트로 한정한 이유
// 이 도구는 외부 에이전트가 사용자 디스크에 무언가를 남기는 첫 경로다. 임의 경로
// 쓰기를 허용하면 `HandoffArtifactID`가 지키는 경계가 의미를 잃는다. 여기서는
// 저장소가 지정한 디렉터리 안에, 식별자 규칙을 통과한 이름으로만 쓴다.
//
// # 왜 덮어쓰기를 거부하는가
// 에이전트는 같은 id를 재사용하기 쉽다(예: "result", "output"). 조용히 덮어쓰면
// 앞선 산출물이 사라지고, 사용자는 사라진 줄도 모른다. 실패로 알리면 에이전트가
// 다른 이름을 고르거나 사용자에게 묻는다.

// MARK: - 저장

struct HandoffSaveTool: ToolHandler {

    private let store: HandoffArtifactStore

    init(store: HandoffArtifactStore) {
        self.store = store
    }

    let descriptor = ToolDescriptor(
        name: "handoff.save",
        summary: "에이전트 산출물을 Handoff 아티팩트로 저장한다. 캡처 하나에 메모를 붙여 남긴다. "
               + "같은 id 가 이미 있으면 덮어쓰지 않고 실패한다.",
        inputSchema: ToolSchema([
            ToolSchemaProperty(
                name: "id", type: .string,
                summary: "아티팩트 식별자. 영숫자로 시작하고 영숫자·'-'·'_'·'.' 만 쓸 수 있다",
                isRequired: true
            ),
            ToolSchemaProperty(
                name: "captureID", type: .string,
                summary: "함께 남길 캡처의 식별자. 생략하면 가장 최근 캡처"
            ),
            ToolSchemaProperty(
                name: "note", type: .string,
                summary: "이 산출물에 대한 설명. 나중에 사람이 읽는다"
            )
        ]),
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "id", type: .string, summary: "저장된 아티팩트 식별자"),
            ToolSchemaProperty(name: "path", type: .string, summary: "저장된 파일 경로"),
            ToolSchemaProperty(name: "captureID", type: .string, summary: "함께 저장된 캡처 식별자")
        ]),
        requiredCapability: .handoffWrite,
        confirmationPolicy: .oncePerSession,
        category: .handoff
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        // id 는 스키마가 필수로 광고하므로 ToolArguments.validate 가 먼저 걸러낸다.
        // 식별자 규칙과 덮어쓰기 방어는 저장소가 던진다 — 방어를 한 곳에 모은다.
        let id = arguments.string("id") ?? ""
        let capture = try await resolveCapture(arguments, in: context)
        let artifact = HandoffArtifact(
            id: id,
            capture: capture,
            createdAt: context.now,
            note: arguments.string("note")
        )
        let url = try store.saveNew(artifact)

        return .object([
            "id": .string(artifact.id),
            "path": .string(url.path),
            "captureID": .string(capture.id)
        ])
    }

    /// 캡처가 없으면 아티팩트를 만들 수 없다. 빈 아티팩트를 남기는 것보다
    /// 실패가 정직하다 — 에이전트는 캡처를 먼저 만들면 된다.
    private func resolveCapture(
        _ arguments: ToolArguments, in context: AgentContext
    ) async throws -> CaptureReference {
        let requested = arguments.string("captureID")
        let found: CaptureReference?
        if let requested, !requested.isEmpty {
            found = try await context.screenshot.capture(id: requested)
        } else {
            found = try await context.screenshot.latestCapture()
        }
        guard let found else {
            throw ProviderError.invalidContext(
                capability: EditionCapability.captureRead.rawValue,
                reason: requested.map { "캡처 '\($0)' 을(를) 찾을 수 없다" }
                    ?? "저장된 캡처가 없다. 먼저 캡처를 만들라"
            )
        }
        return found
    }
}

// MARK: - 조회

struct HandoffListTool: ToolHandler {

    private let store: HandoffArtifactStore

    init(store: HandoffArtifactStore) {
        self.store = store
    }

    let descriptor = ToolDescriptor(
        name: "handoff.list",
        summary: "저장된 Handoff 아티팩트 목록을 읽는다. 읽을 수 없는 파일은 skipped 에 남는다.",
        outputSchema: ToolSchema([
            ToolSchemaProperty(name: "artifacts", type: .array,
                               summary: "아티팩트 목록", itemType: .object),
            ToolSchemaProperty(name: "skippedCount", type: .integer,
                               summary: "읽지 못한 파일 수. 0 이 아니면 저장소가 손상됐을 수 있다")
        ]),
        // 조회는 읽기다. 저장과 같은 capability로 묶으면 "산출물을 읽기만 하고
        // 만들지는 못하게" 하는 형상을 표현할 수 없다.
        requiredCapability: .handoffRead,
        confirmationPolicy: .notRequired,
        category: .handoff
    )

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        let summary = store.loadAll()
        return .object([
            "artifacts": .array(summary.artifacts.map { HandoffToolValues.artifact($0) }),
            "skippedCount": .integer(summary.failures.count)
        ])
    }
}

// MARK: - 값 변환

enum HandoffToolValues {

    /// 아티팩트를 에이전트가 읽을 형태로 옮긴다.
    ///
    /// 캡처 전체를 중첩해 싣는 이유: 목록을 받은 뒤 각 항목마다 `context.capture`를
    /// 다시 부르게 하면 왕복이 늘고, 그 사이 캡처가 지워지면 목록과 어긋난다.
    static func artifact(_ value: HandoffArtifact) -> ToolValue {
        .object([
            "id": .string(value.id),
            "note": .string(orNull: value.note),
            "createdAt": .string(ISO8601DateFormatter().string(from: value.createdAt)),
            "capture": AgentToolValues.capture(value.capture),
            "instructions": .strings(value.orderedInstructions),
            "isTraceable": .boolean(value.isTraceable)
        ])
    }
}

// MARK: - 묶음 등록

extension ToolRuntime {

    /// Handoff 도구 2종. 저장소를 밖에서 받는 이유는 디렉터리 결정이 Core의
    /// 몫이 아니기 때문이다 — 앱은 Application Support를, 테스트는 임시 경로를 준다.
    static func handoffTools(store: HandoffArtifactStore) -> [any ToolHandler] {
        [HandoffSaveTool(store: store), HandoffListTool(store: store)]
    }
}
