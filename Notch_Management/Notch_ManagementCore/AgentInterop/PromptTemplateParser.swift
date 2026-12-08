import Foundation

// MARK: - Task 1 · 템플릿 파서와 AST

/// 템플릿을 이루는 조각.
///
/// 파서는 **구조만** 본다. `{clipboard}`가 알려진 토큰인지는 여기서 판단하지 않는다.
/// 그 판단은 레지스트리를 아는 렌더 시점의 질문이다.
enum PromptTemplateNode: Equatable, Hashable, Sendable {

    /// 그대로 출력되는 문자열. 이스케이프(`{{`·`}}`)는 이미 해제된 상태다.
    case text(String)

    /// 토큰 자리. `name`은 정규화된(소문자·트림) 이름이다.
    case token(name: String)
}

// MARK: - AST

/// 파싱 결과.
///
/// # 왜 별도 타입인가 — AST Cache 확장 지점
/// 렌더는 자주, 파싱은 드물게 일어난다. 노치 UI에서 프롬프트 미리보기를 갱신하면
/// 같은 템플릿이 타이핑마다 다시 파싱된다. 파싱 결과가 값 타입이고 `Hashable`이면
/// `[String: PromptTemplateAST]` 캐시를 **이 타입을 바꾸지 않고** 얹을 수 있다.
///
/// 그 확장이 성립하려면 두 조건이 필요하다.
/// 1. 파싱 결과가 레지스트리에 의존하지 않는다. 토큰이 추가돼도 캐시가 무효화되지 않는다.
/// 2. 파싱이 Provider를 만지지 않는다. 캐시된 AST가 오래된 값을 품지 않는다.
///
/// 둘 다 이 설계에서 성립한다. 파서는 순수 동기 함수이고, AST는 이름만 담는다.
struct PromptTemplateAST: Equatable, Hashable, Sendable {

    let nodes: [PromptTemplateNode]

    init(nodes: [PromptTemplateNode]) {
        self.nodes = nodes
    }

    static let empty = PromptTemplateAST(nodes: [])

    /// 등장 순서대로, 중복 없이 모은 토큰 이름.
    ///
    /// 렌더러는 이 순서로 토큰을 해석한다. **중복이 제거돼 있으므로**
    /// `{clipboard} … {clipboard}` 는 조회를 한 번만 유발한다.
    var tokenNames: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for node in nodes {
            guard case .token(let name) = node else { continue }
            if seen.insert(name).inserted { ordered.append(name) }
        }
        return ordered
    }

    /// 토큰이 없는가. `true`면 렌더가 Provider를 전혀 만지지 않는다.
    var isStatic: Bool {
        tokenNames.isEmpty
    }

    /// 토큰이 없을 때의 최종 문자열. 정적 템플릿의 빠른 경로.
    var staticText: String {
        nodes.reduce(into: "") { result, node in
            if case .text(let text) = node { result += text }
        }
    }

    /// 치환 표로 최종 문자열을 조립한다.
    ///
    /// 표에 없는 토큰은 `{name}` 형태로 되살린다. 조용히 사라지면 사용자는
    /// 자기 템플릿의 일부가 왜 없어졌는지 알 수 없다.
    func joined(substituting substitutions: [String: String]) -> String {
        nodes.reduce(into: "") { result, node in
            switch node {
            case .text(let text):
                result += text
            case .token(let name):
                result += substitutions[name] ?? "{\(name)}"
            }
        }
    }
}

// MARK: - Parser

/// 템플릿 문자열 → AST.
///
/// # 어휘 규칙
/// - `{{` → 리터럴 `{`, `}}` → 리터럴 `}`
/// - `{` 뒤의 내용이 **같은 줄에서 `}`로 닫히고** 토큰 이름 규칙(문자·숫자·`_`·`.`)에
///   맞으면 토큰이다. 앞뒤 공백은 허용된다: `{ clipboard }` == `{clipboard}`
/// - 그 밖의 중괄호는 **리터럴 텍스트**다.
///
/// # 왜 파서가 실패하지 않는가
/// 템플릿에는 코드 조각이 자주 들어간다.
///
/// ```
/// 이 JSON을 검토해줘: {"scale": 2}
/// ```
///
/// 여는 중괄호를 무조건 토큰 시작으로 보면 이런 입력이 파싱 오류가 되고, 사용자는
/// 프롬프트를 쓰기 위해 이스케이프 규칙부터 배워야 한다. 반대로 오류를 만들지 않으면
/// 잘못 쓴 토큰(`{clipbord}`·`{selection]`)이 조용히 사라지느냐가 문제인데,
/// 그것은 사라지지 않는다 — 각각 **미지 토큰**과 **리터럴**로 결과에 그대로 드러난다.
///
/// 즉 실패를 오류로 올리지 않아도 사용자는 결과에서 실수를 본다. 그래서 파서는 총 함수다.
/// 사전 검증이 필요한 자리(설정 UI 등)는 `PromptTemplate.unknownTokens(in:)`을 쓴다.
enum PromptTemplateParser {

    static func parse(_ source: String) -> PromptTemplateAST {
        guard !source.isEmpty else { return .empty }

        var nodes: [PromptTemplateNode] = []
        var pending = ""

        func flushText() {
            guard !pending.isEmpty else { return }
            nodes.append(.text(pending))
            pending.removeAll(keepingCapacity: true)
        }

        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)

            // 이스케이프 — 사용자가 중괄호 자체를 쓰려는 유일한 명시적 수단.
            if character == "{", next < source.endIndex, source[next] == "{" {
                pending.append("{")
                index = source.index(after: next)
                continue
            }
            if character == "}", next < source.endIndex, source[next] == "}" {
                pending.append("}")
                index = source.index(after: next)
                continue
            }

            if character == "{", let match = tokenMatch(in: source, openingAt: index) {
                flushText()
                nodes.append(.token(name: match.name))
                index = match.continuation
                continue
            }

            pending.append(character)
            index = next
        }
        flushText()

        return PromptTemplateAST(nodes: nodes)
    }

    /// `{`에서 시작하는 토큰을 인식한다. 토큰이 아니면 `nil`.
    ///
    /// 줄바꿈을 만나면 즉시 포기한다. 여러 줄에 걸친 중괄호는 토큰이 아니라
    /// 코드 블록일 가능성이 압도적으로 높다.
    private static func tokenMatch(
        in source: String,
        openingAt opening: String.Index
    ) -> (name: String, continuation: String.Index)? {
        var cursor = source.index(after: opening)
        var raw = ""

        while cursor < source.endIndex {
            let character = source[cursor]
            if character == "}" {
                let name = PromptTokenName.normalized(raw)
                guard PromptTokenName.isValid(name) else { return nil }
                return (name, source.index(after: cursor))
            }
            if character.isNewline || character == "{" { return nil }
            raw.append(character)
            cursor = source.index(after: cursor)
        }
        return nil   // 닫히지 않았다 → 리터럴
    }
}
