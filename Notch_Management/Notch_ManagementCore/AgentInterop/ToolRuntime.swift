import Foundation

// MARK: - Task 3 · 도구 실행부

/// 도구 하나의 실행.
///
/// # 왜 서술과 실행을 한 타입에 담는가
/// `ToolDescriptor`(Task 2)는 실행 없이 광고를 결정하기 위해 실행부와 분리됐다.
/// 그 분리는 **레지스트리 층**에서 필요하다 — `tools/list`는 핸들러를 만들지 않고
/// 답해야 한다. 그러나 실행 시점에는 둘이 반드시 함께 있어야 한다. 따로 두고 이름으로
/// 짝지으면 "서술은 있는데 핸들러가 없는" 상태와 "핸들러가 다른 스키마를 기대하는"
/// 상태가 생기고, 둘 다 실행 직전에야 드러난다.
///
/// 그래서 핸들러가 자기 서술을 들고 있게 하고, 등록은 그 서술로 한다
/// (`ToolRuntime.register(_:)`). 짝이 어긋날 곳이 없어진다.
protocol ToolHandler: Sendable {

    /// 이 도구가 무엇을 광고하는가.
    var descriptor: ToolDescriptor { get }

    /// 실행한다. 인자는 **이미 스키마 검증을 통과했다**(`ToolArguments`).
    ///
    /// # 규약
    /// - 결과는 `outputSchema`가 광고한 형태여야 한다. 어긋나면 클라이언트의 검증이 실패한다.
    /// - 조회 성공 + 값 없음은 오류가 아니다. 해당 필드를 `.null`로 둔다.
    /// - Provider 실패는 **삼키지 않는다.** 던지면 실행부가 `isError` 결과로 환원하고
    ///   그 사유를 에이전트에게 전달한다. 삼키면 에이전트는 값이 없는 이유를 알 수 없다.
    /// - 사용자에게 대화상자를 띄우지 않는다. 확인은 `ToolConfirmationGate`의 책임이다.
    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue
}

// MARK: - 결과

/// 도구 실행의 결과.
///
/// # 왜 성공과 실패를 한 타입에 담는가
/// MCP는 실패를 두 갈래로 나눈다. **프로토콜 오류**(없는 도구, 잘못된 인자)는 JSON-RPC
/// 오류로 보내고, **실행 오류**(권한 없음, 조회 실패)는 정상 응답의 `isError: true`로 보낸다.
/// 후자를 JSON-RPC 오류로 보내면 대화가 끊기고, 에이전트는 그 도구가 고장 났다고 판단해
/// 다시 시도하지 않는다. 실제로는 사용자가 권한을 켜면 되는 상황인데도 그렇다.
///
/// 그래서 실행 단계의 실패는 결과의 한 형태다.
struct ToolOutcome: Equatable, Sendable {

    /// 구조화 결과. MCP `structuredContent`가 된다.
    let value: ToolValue

    /// 텍스트 표현. MCP `content[0].text`가 된다.
    ///
    /// 명세는 구조화 결과를 돌려주는 도구가 **직렬화된 JSON을 텍스트 블록에도** 담기를
    /// 권한다(하위 호환). 그래서 기본값은 `value`의 JSON이다.
    let text: String

    let isError: Bool

    init(value: ToolValue, text: String? = nil, isError: Bool = false) {
        self.value = value
        self.text = text ?? value.prettyJSONText
        self.isError = isError
    }

    /// 실행 중 실패. 사유는 에이전트가 읽는다.
    ///
    /// 구조화 결과에도 사유를 담는 이유: 텍스트만 담으면 클라이언트가 `outputSchema`로
    /// 검증할 때 형태가 어긋난다. `error` 객체는 어느 스키마와도 충돌하지 않는 별도 형태다.
    static func failure(_ reason: String, kind: String) -> ToolOutcome {
        ToolOutcome(
            value: .object(["error": .object(["kind": .string(kind), "reason": .string(reason)])]),
            text: reason,
            isError: true
        )
    }

    /// Provider 실패를 결과로 환원한다.
    ///
    /// `diagnosticDescription`이 아니라 `userFacingReason`을 쓴다 — 전자에는 경로와
    /// detail 문자열이 들어 있고, 그것은 에이전트를 통해 외부 모델로 나간다.
    static func failure(_ error: ProviderError) -> ToolOutcome {
        failure(
            "\(error.capability): \(error.userFacingReason)",
            kind: error.kind.rawValue
        )
    }
}

// MARK: - 확인 게이트

/// 사용자가 실행을 승인했는가.
enum ToolConfirmationDecision: Equatable, Sendable {
    /// 이번 호출만 승인.
    case approved
    /// 이번 호출을 승인하고, 이 세션에서 같은 도구를 다시 묻지 않는다.
    /// `.oncePerSession` 도구에만 의미가 있다.
    case approvedForSession
    /// 거부.
    case denied

    var isApproved: Bool { self != .denied }
}

/// 실행 전 사용자 확인을 받는 창구.
///
/// # 왜 Protocol인가
/// 확인 UI는 노치 창(앱 타깃)이다. Core가 그것을 직접 부르면 이 계층이 UI 프로세스를
/// 전제하게 되고, 순수 Unit Test로 확인 흐름을 검증할 수 없다.
///
/// # 왜 인자를 함께 넘기는가
/// MCP 명세는 클라이언트에게 "도구 입력을 사용자에게 보여주라"고 권한다 —
/// 데이터 유출을 막기 위해서다. 확인 화면이 "무엇을 하려는가"를 보여주려면
/// 도구 이름만으로는 부족하다.
protocol ToolConfirmationGate: Sendable {
    func requestConfirmation(
        for descriptor: ToolDescriptor,
        arguments: ToolArguments
    ) async -> ToolConfirmationDecision
}

/// 아무것도 묻지 않고 거부하는 게이트. **기본값이다.**
///
/// # 왜 기본값이 거부인가
/// 게이트 주입을 빠뜨렸을 때 무엇이 일어나야 하는가의 문제다. 기본값이 승인이면
/// 되돌릴 수 없는 도구가 확인 없이 실행되고, 그 사고는 조용하다. 기본값이 거부면
/// 기능이 동작하지 않는 것으로 즉시 드러난다.
///
/// 읽기 전용 도구(`.notRequired`)는 게이트를 통과하지 않으므로 이 기본값에 영향받지 않는다.
struct DenyingToolConfirmationGate: ToolConfirmationGate {
    init() {}
    func requestConfirmation(
        for descriptor: ToolDescriptor,
        arguments: ToolArguments
    ) async -> ToolConfirmationDecision {
        .denied
    }
}

/// 항상 승인하는 게이트. 확인이 관심사가 아닌 테스트와, 확인을 이미 받은
/// 호출 경로(사용자가 노치에서 직접 누른 실행)에서 쓴다.
struct ApprovingToolConfirmationGate: ToolConfirmationGate {
    let remembersSession: Bool

    init(remembersSession: Bool = false) {
        self.remembersSession = remembersSession
    }

    func requestConfirmation(
        for descriptor: ToolDescriptor,
        arguments: ToolArguments
    ) async -> ToolConfirmationDecision {
        remembersSession ? .approvedForSession : .approved
    }
}

// MARK: - 실패 분류

/// 호출이 **성립하지 않은** 방식. JSON-RPC 오류가 된다.
///
/// 실행 중 실패(`ToolOutcome.isError`)와 구별된다. 이쪽은 "그 호출은 애초에 유효하지
/// 않았다"이고, 저쪽은 "유효한 호출이었지만 값을 만들지 못했다"다.
/// 두 갈래를 섞으면 에이전트가 인자를 고쳐야 할 때 권한을 요청하고,
/// 권한을 요청해야 할 때 인자를 바꾼다.
enum ToolInvocationFailure: Error, Equatable {

    /// 등록되지 않은 도구다.
    case notRegistered(String)

    /// 서술은 등록됐지만 실행부가 없다. 등록 경로의 결함이다.
    case notImplemented(String)

    /// 이 형상에서 닫힌 도구다. 광고 목록에 없었으므로 호출 자체가 유효하지 않다.
    case restricted(tool: String, error: ProviderError)

    /// 인자가 광고한 스키마와 어긋난다.
    case invalidArguments(ToolInputError)

    var toolName: String {
        switch self {
        case .notRegistered(let name), .notImplemented(let name):
            return name
        case .restricted(let tool, _):
            return tool
        case .invalidArguments(let error):
            return error.toolName
        }
    }

    /// 에이전트에게 돌려줄 문구.
    var message: String {
        switch self {
        case .notRegistered(let name):
            return "'\(name)' 도구가 없다"
        case .notImplemented(let name):
            return "'\(name)' 도구에 실행부가 연결되지 않았다"
        case .restricted(let tool, let error):
            return "'\(tool)' 는 이 버전에서 사용할 수 없다 (\(error.capability))"
        case .invalidArguments(let error):
            return error.message
        }
    }

    var diagnosticDescription: String { "[Tool] \(message)" }
}

// MARK: - ToolRuntime

/// 서술과 실행부를 묶어, **한 지점에서** 호출 규약을 강제한다.
///
/// # 왜 순서가 고정되어야 하는가
/// 도구 호출에는 네 개의 관문이 있다.
///
/// ```
/// 조회 → 형상 판정 → 인자 검증 → 사용자 확인 → 실행
/// ```
///
/// 이 순서가 뒤집히면 사고가 난다.
/// - 확인이 검증보다 앞서면, 잘못된 인자로도 확인 대화상자가 뜬다. 사용자는 무엇을
///   승인하는지 모른 채 승인하게 되고, 다음 호출에서 인자만 고쳐 다시 실행된다.
/// - 형상 판정이 실행보다 뒤면, 닫혀 있어야 하는 도구가 이미 실행된 뒤에 거부된다.
/// - 검증이 실행 안에 있으면 핸들러마다 다른 규칙이 생긴다.
///
/// 관문을 호출 지점에 두면 새 진입 경로(MCP·핫키·CLI)마다 다시 구현하게 되고,
/// 한 번이라도 빠뜨리면 그 경로만 규약 밖에서 동작한다. 그래서 여기 하나만 둔다.
///
/// # 왜 참조 타입인가
/// `ToolRegistry`와 같은 이유에 하나가 더 붙는다. `.oncePerSession` 승인 기억은
/// **변하는 상태**다. 값 타입이면 승인이 복사본에만 남고, 다음 호출은 다시 묻는다.
/// 사용자에게는 "기억한다고 했는데 또 묻는다"로 나타난다.
final class ToolRuntime: @unchecked Sendable {

    /// 광고 목록. 서술만 필요한 계층(`tools/list`, 설정 화면)은 이것을 본다.
    let registry: ToolRegistry

    private let gate: any ToolConfirmationGate
    private let lock = NSLock()
    private var handlersByName: [String: any ToolHandler] = [:]
    private var sessionApprovals: Set<String> = []

    init(
        registry: ToolRegistry = ToolRegistry(),
        confirmationGate: any ToolConfirmationGate = DenyingToolConfirmationGate()
    ) {
        self.registry = registry
        self.gate = confirmationGate
    }

    /// 핸들러를 미리 채운 실행부.
    convenience init(
        handlers: [any ToolHandler],
        confirmationGate: any ToolConfirmationGate = DenyingToolConfirmationGate()
    ) throws {
        self.init(registry: ToolRegistry(), confirmationGate: confirmationGate)
        try register(contentsOf: handlers)
    }

    // MARK: 등록

    /// 서술을 레지스트리에 넣고 실행부를 묶는다.
    func register(_ handler: any ToolHandler) throws {
        try registry.register(handler.descriptor)
        lock.lock()
        handlersByName[handler.descriptor.name] = handler
        lock.unlock()
    }

    /// 여러 개를 **함께** 등록한다. 하나라도 실패하면 아무것도 등록되지 않는다.
    ///
    /// 레지스트리의 묶음 등록이 원자적이므로, 실패 시 핸들러도 붙이지 않으면
    /// 두 표가 어긋나지 않는다.
    func register(contentsOf handlers: [any ToolHandler]) throws {
        try registry.register(contentsOf: handlers.map(\.descriptor))
        lock.lock()
        for handler in handlers {
            handlersByName[handler.descriptor.name] = handler
        }
        lock.unlock()
    }

    /// 서술과 실행부를 함께 뗀다. 세션 승인 기억도 지운다 —
    /// 같은 이름으로 다른 도구가 등록될 수 있고, 그때 이전 승인이 이어지면 안 된다.
    @discardableResult
    func unregister(_ name: String) -> (any ToolHandler)? {
        let normalized = ToolName.normalized(name)
        registry.unregister(normalized)
        lock.lock()
        defer { lock.unlock() }
        sessionApprovals.remove(normalized)
        return handlersByName.removeValue(forKey: normalized)
    }

    func handler(for name: String) -> (any ToolHandler)? {
        let normalized = ToolName.normalized(name)
        lock.lock()
        defer { lock.unlock() }
        return handlersByName[normalized]
    }

    /// 실행부가 붙지 않은 서술이 있는가. 등록 경로의 결함을 시작 시점에 잡는다.
    var descriptorsWithoutHandlers: [String] {
        let names = Set(registry.allTools().map(\.name))
        lock.lock()
        let bound = Set(handlersByName.keys)
        lock.unlock()
        return names.subtracting(bound).sorted()
    }

    // MARK: 조회

    func tools(availableIn capabilities: EditionCapabilities) -> [ToolDescriptor] {
        registry.tools(availableIn: capabilities)
    }

    var version: String { registry.version }

    var count: Int { registry.count }

    // MARK: 세션

    /// 이 도구가 이 세션에서 이미 승인됐는가.
    func hasSessionApproval(for name: String) -> Bool {
        let normalized = ToolName.normalized(name)
        lock.lock()
        defer { lock.unlock() }
        return sessionApprovals.contains(normalized)
    }

    /// 승인 기억을 비운다. 세션 종료·형상 변경·사용자 로그아웃 시 부른다.
    func resetSessionApprovals() {
        lock.lock()
        sessionApprovals.removeAll()
        lock.unlock()
    }

    // MARK: 실행

    /// 도구를 부른다.
    ///
    /// - Throws: `ToolInvocationFailure` — 호출이 성립하지 않은 경우.
    /// - Returns: 실행 결과. 실행 중 실패는 `isError == true`인 결과다.
    func invoke(
        _ name: String,
        arguments raw: [String: ToolValue] = [:],
        in context: AgentContext
    ) async throws -> ToolOutcome {
        // 1) 조회
        guard let descriptor = registry.lookup(name) else {
            throw ToolInvocationFailure.notRegistered(ToolName.normalized(name))
        }

        // 2) 형상 판정 — 광고되지 않은 도구는 실행되지 않는다.
        if let restriction = descriptor.restriction(in: context.capabilities) {
            throw ToolInvocationFailure.restricted(tool: descriptor.name, error: restriction)
        }

        // 3) 인자 검증 — 확인보다 **먼저**. 승인할 내용이 확정된 뒤에 물어야 한다.
        let arguments: ToolArguments
        do {
            arguments = try ToolArguments.validate(
                raw, against: descriptor.inputSchema, toolName: descriptor.name
            )
        } catch let error as ToolInputError {
            throw ToolInvocationFailure.invalidArguments(error)
        }

        guard let handler = handler(for: descriptor.name) else {
            throw ToolInvocationFailure.notImplemented(descriptor.name)
        }

        // 4) 사용자 확인
        if descriptor.confirmationPolicy.requiresConfirmation {
            let remembered = descriptor.confirmationPolicy.isRemembered
                && hasSessionApproval(for: descriptor.name)
            if !remembered {
                let decision = await gate.requestConfirmation(
                    for: descriptor, arguments: arguments
                )
                guard decision.isApproved else {
                    return .failure("사용자가 실행을 승인하지 않았다", kind: "confirmationDenied")
                }
                if decision == .approvedForSession, descriptor.confirmationPolicy.isRemembered {
                    lock.lock()
                    sessionApprovals.insert(descriptor.name)
                    lock.unlock()
                }
            }
        }

        // 5) 실행
        do {
            return ToolOutcome(value: try await handler.invoke(arguments, in: context))
        } catch let error as ProviderError {
            return .failure(error)
        } catch let error as HandoffArtifactStoreError {
            // 보관소 오류는 사유가 사용자에게 의미를 갖는다(없는 식별자 등).
            // 경로를 담지 않으므로 그대로 전달할 수 있다.
            return .failure(error.diagnosticDescription, kind: "storeFailure")
        } catch {
            // 분류되지 않은 실패. 내부 상세를 외부로 내보내지 않는다.
            return .failure("도구 실행이 실패했다", kind: "unknown")
        }
    }

    /// 로그용 요약.
    var diagnosticDescription: String {
        "[Tool] runtime version=\(version) tools=\(count) "
            + "unbound=\(descriptorsWithoutHandlers.count)"
    }
}

// MARK: - 클로저 핸들러

/// 클로저로 만드는 핸들러.
///
/// 도구마다 타입을 하나씩 만들면, 세 줄짜리 조회 도구에 스무 줄의 껍데기가 붙는다.
/// 표준 read 도구(Task 4)처럼 본문이 짧은 도구는 이것으로 만든다.
struct ClosureToolHandler: ToolHandler {

    let descriptor: ToolDescriptor
    private let body: @Sendable (ToolArguments, AgentContext) async throws -> ToolValue

    init(
        descriptor: ToolDescriptor,
        body: @escaping @Sendable (ToolArguments, AgentContext) async throws -> ToolValue
    ) {
        self.descriptor = descriptor
        self.body = body
    }

    func invoke(_ arguments: ToolArguments, in context: AgentContext) async throws -> ToolValue {
        try await body(arguments, context)
    }
}
