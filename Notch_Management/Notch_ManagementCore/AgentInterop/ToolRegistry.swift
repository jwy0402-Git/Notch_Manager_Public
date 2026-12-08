import Foundation

// MARK: - Task 2 · 도구 레지스트리 (Task 3 MCP의 토대)

enum ToolRegistryError: Error, Equatable {

    /// 이름 규칙에 맞지 않는다.
    case invalidName(String)

    /// 같은 이름이 이미 등록돼 있다.
    case duplicateName(String)

    /// 등록되지 않은 이름이다.
    case notRegistered(String)

    var diagnosticDescription: String {
        switch self {
        case .invalidName(let name):
            return "[Tool] '\(name)' 은(는) 도구 이름 규칙에 맞지 않는다"
        case .duplicateName(let name):
            return "[Tool] '\(name)' 이(가) 이미 등록돼 있다"
        case .notRegistered(let name):
            return "[Tool] '\(name)' 은(는) 등록되지 않았다"
        }
    }
}

// MARK: - ToolRegistry

/// 도구 서술의 보관소.
///
/// # 왜 PromptTokenRegistry와 달리 참조 타입인가
/// 토큰 레지스트리는 값이고 `registering(_:)`이 새 값을 돌려준다. 토큰은 앱 시작 시
/// 한 번 구성되고 그 뒤로 바뀌지 않기 때문이다.
///
/// 도구는 다르다. MCP 서버는 **수명 중에** 도구를 붙이고 뗀다 — Personal 형상에서만
/// 켜지는 도구, 사용자가 설정에서 끄는 도구, Task 8에서 나중에 붙는 push 도구가 있다.
/// 값 타입이면 서버·세션·설정 화면이 각자 다른 복사본을 들고 있게 되고, 어느 것이
/// 실제로 광고되는 목록인지 알 수 없다. 도구 목록은 **하나여야 한다.**
///
/// # 왜 actor가 아닌가
/// `tools/list` 응답을 만드는 경로와 설정 화면이 같은 목록을 본다. 액터로 만들면
/// 조회가 전부 `await`가 되고, 동기 맥락(광고 문자열 생성, 진단 출력)에서 쓸 수 없다.
/// 임계 구역은 사전 조회 한 번이므로 잠금이 액터 홉보다 싸고 호출 형태도 바꾸지 않는다.
///
/// # 왜 중복 등록을 오류로 만드는가
/// 토큰과 반대다. 토큰은 표준 위에 사용자 정의를 덮어쓰는 것이 자연스럽지만,
/// 도구 이름이 겹치는 것은 **둘 중 하나가 실수**다. 조용히 덮어쓰면 에이전트가
/// 어느 구현을 부르는지 아무도 모른다. 의도적 교체는 `unregister` 후 `register`로
/// 명시하게 한다.
final class ToolRegistry: @unchecked Sendable {

    private let lock = NSLock()
    private var toolsByName: [String: ToolDescriptor] = [:]

    init() {}

    /// 미리 채워진 레지스트리. 중복이나 잘못된 이름이 있으면 던진다.
    init(_ descriptors: [ToolDescriptor]) throws {
        try register(contentsOf: descriptors)
    }

    // MARK: 등록

    /// 등록한다. 이름이 잘못됐거나 이미 있으면 던진다.
    func register(_ descriptor: ToolDescriptor) throws {
        guard ToolName.isValid(descriptor.name) else {
            throw ToolRegistryError.invalidName(descriptor.name)
        }
        lock.lock()
        defer { lock.unlock() }
        guard toolsByName[descriptor.name] == nil else {
            throw ToolRegistryError.duplicateName(descriptor.name)
        }
        toolsByName[descriptor.name] = descriptor
    }

    /// 여러 개를 **함께** 등록한다. 하나라도 문제가 있으면 아무것도 등록하지 않는다.
    ///
    /// 부분 등록을 허용하면 실패한 뒤의 목록이 무엇인지 호출자가 알 수 없다.
    /// 도구 목록은 광고 대상이므로 "절반만 광고된 상태"가 존재하면 안 된다.
    func register(contentsOf descriptors: [ToolDescriptor]) throws {
        for descriptor in descriptors where !ToolName.isValid(descriptor.name) {
            throw ToolRegistryError.invalidName(descriptor.name)
        }
        var seen = Set<String>()
        for descriptor in descriptors {
            guard seen.insert(descriptor.name).inserted else {
                throw ToolRegistryError.duplicateName(descriptor.name)
            }
        }

        lock.lock()
        defer { lock.unlock() }
        for descriptor in descriptors where toolsByName[descriptor.name] != nil {
            throw ToolRegistryError.duplicateName(descriptor.name)
        }
        for descriptor in descriptors {
            toolsByName[descriptor.name] = descriptor
        }
    }

    /// 제거하고 제거된 서술을 돌려준다. 없었으면 `nil`.
    ///
    /// 없는 이름을 지우는 것을 오류로 만들지 않는 이유: 정리 경로(세션 종료·형상 변경)는
    /// 무엇이 남아 있는지 모른 채 호출된다. 그때마다 `try?`를 쓰게 만들면
    /// 진짜 오류도 같이 삼켜진다.
    @discardableResult
    func unregister(_ name: String) -> ToolDescriptor? {
        let normalized = ToolName.normalized(name)
        lock.lock()
        defer { lock.unlock() }
        return toolsByName.removeValue(forKey: normalized)
    }

    /// 등록돼 있어야 제거한다. 없으면 던진다. 명시적 해제 경로용.
    func requireUnregister(_ name: String) throws {
        guard unregister(name) != nil else {
            throw ToolRegistryError.notRegistered(ToolName.normalized(name))
        }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        toolsByName.removeAll()
    }

    // MARK: 조회

    /// 이름으로 찾는다. 대소문자·앞뒤 공백은 무시된다.
    func lookup(_ name: String) -> ToolDescriptor? {
        let normalized = ToolName.normalized(name)
        lock.lock()
        defer { lock.unlock() }
        return toolsByName[normalized]
    }

    func contains(_ name: String) -> Bool {
        lookup(name) != nil
    }

    /// 등록된 모든 도구. **이름 사전순.**
    ///
    /// 광고 목록의 순서가 실행마다 달라지면, 에이전트의 도구 선택이 재현되지 않는다.
    /// 같은 질문에 같은 답을 얻지 못하는 상태에서는 회귀를 판정할 수 없다.
    func allTools() -> [ToolDescriptor] {
        lock.lock()
        let values = toolsByName
        lock.unlock()
        return values.keys.sorted().compactMap { values[$0] }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return toolsByName.count
    }

    var isEmpty: Bool { count == 0 }

    /// 이 형상에서 광고해도 되는 도구들.
    ///
    /// 닫힌 도구를 광고한 뒤 거부하면 에이전트는 같은 도구를 계속 다시 시도한다.
    /// 목록 단계에서 빼는 것이 유일하게 정직한 처리다.
    func tools(availableIn capabilities: EditionCapabilities) -> [ToolDescriptor] {
        allTools().filter { $0.isAvailable(in: capabilities) }
    }

    /// 분류별 목록.
    func tools(in category: ToolCategory) -> [ToolDescriptor] {
        allTools().filter { $0.category == category }
    }

    /// 사용자 확인이 필요한 도구들.
    func toolsRequiringConfirmation() -> [ToolDescriptor] {
        allTools().filter(\.confirmationPolicy.requiresConfirmation)
    }

    /// 현재 목록의 결정적 버전.
    ///
    /// 도구 목록이 바뀌면 MCP 클라이언트에 `tools/list_changed`를 보내야 한다.
    /// 그 판단의 근거가 될 값이다. 이름 사전순으로 계산하므로 등록 순서에는 반응하지 않는다.
    var version: String {
        let tools = allTools()
        guard !tools.isEmpty else { return "t1-empty" }
        let canonical = tools.map { descriptor in
            [
                descriptor.name,
                descriptor.category.rawValue,
                descriptor.requiredCapability.rawValue,
                descriptor.confirmationPolicy.rawValue,
                descriptor.inputSchema.jsonSchemaText,
                descriptor.outputSchema.jsonSchemaText
            ].joined(separator: "|")
        }.joined(separator: "\n")
        return "t1-\(PromptDigest.hex(canonical))"
    }

    /// 로그용 요약.
    var diagnosticDescription: String {
        "[Tool] registry version=\(version) count=\(count)"
    }
}
