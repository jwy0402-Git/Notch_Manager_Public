import Foundation
import Testing

// MARK: - Task 1 · 파서

@Suite("PromptTemplateParser — 구조만 본다")
struct PromptTemplateParserTests {

    @Test("빈 문자열은 빈 AST다")
    func emptySource() {
        #expect(PromptTemplateParser.parse("") == .empty)
        #expect(PromptTemplateParser.parse("").isStatic)
    }

    @Test("토큰이 없으면 텍스트 노드 하나로 접힌다")
    func plainTextIsOneNode() {
        let ast = PromptTemplateParser.parse("이 코드를 리뷰해줘")
        #expect(ast.nodes == [.text("이 코드를 리뷰해줘")])
        #expect(ast.isStatic)
        #expect(ast.staticText == "이 코드를 리뷰해줘")
    }

    @Test("토큰과 텍스트가 순서대로 나뉜다")
    func tokenAndTextSplit() {
        let ast = PromptTemplateParser.parse("다음을 요약해줘:\n{clipboard}\n끝")
        #expect(ast.nodes == [
            .text("다음을 요약해줘:\n"),
            .token(name: "clipboard"),
            .text("\n끝")
        ])
        #expect(!ast.isStatic)
    }

    @Test("이름은 소문자로 정규화되고 앞뒤 공백은 무시된다")
    func nameIsNormalized() {
        // 사용자가 `{ Clipboard }`라고 써도 레지스트리의 `clipboard`를 찾아야 한다.
        // 정규화가 파서와 레지스트리 한쪽에만 있으면 조회가 실패한다.
        for source in ["{clipboard}", "{ clipboard }", "{CLIPBOARD}", "{  ClipBoard  }"] {
            #expect(PromptTemplateParser.parse(source).nodes == [.token(name: "clipboard")],
                    "정규화 실패: \(source)")
        }
    }

    @Test("점을 포함한 이름도 토큰이다")
    func dottedNamesAreTokens() {
        #expect(PromptTemplateParser.parse("{repo.path}").nodes == [.token(name: "repo.path")])
        #expect(PromptTemplateParser.parse("{capture.id}").tokenNames == ["capture.id"])
    }

    // MARK: 이스케이프

    @Test("중괄호 이스케이프가 리터럴로 풀린다")
    func escapesResolveToLiterals() {
        #expect(PromptTemplateParser.parse("{{clipboard}}").nodes == [.text("{clipboard}")])
        #expect(PromptTemplateParser.parse("{{}}").nodes == [.text("{}")])
        #expect(PromptTemplateParser.parse("a{{b}}c").staticText == "a{b}c")
    }

    @Test("이스케이프된 템플릿은 정적이다 — 토큰으로 오인되지 않는다")
    func escapedTemplateIsStatic() {
        #expect(PromptTemplateParser.parse("{{clipboard}}").isStatic)
    }

    // MARK: 리터럴로 남는 중괄호

    @Test("토큰 이름 규칙에 맞지 않는 중괄호는 리터럴이다")
    func nonTokenBracesStayLiteral() {
        // 프롬프트에 코드 조각을 넣는 것은 이 기능의 주된 사용례다.
        // 이것이 파싱 오류가 되면 사용자는 프롬프트를 쓰기 위해 이스케이프부터 배워야 한다.
        let json = #"이 JSON을 검토해줘: {"scale": 2}"#
        let ast = PromptTemplateParser.parse(json)
        #expect(ast.isStatic)
        #expect(ast.staticText == json)
    }

    @Test("공백이 섞인 이름은 토큰이 아니다")
    func namesWithSpacesAreLiteral() {
        let ast = PromptTemplateParser.parse("{clip board}")
        #expect(ast.isStatic)
        #expect(ast.staticText == "{clip board}")
    }

    @Test("빈 중괄호는 토큰이 아니다")
    func emptyBracesAreLiteral() {
        #expect(PromptTemplateParser.parse("{}").staticText == "{}")
        #expect(PromptTemplateParser.parse("{   }").staticText == "{   }")
    }

    @Test("닫히지 않은 중괄호는 리터럴이다")
    func unterminatedBraceIsLiteral() {
        let ast = PromptTemplateParser.parse("값: {clipboard")
        #expect(ast.isStatic)
        #expect(ast.staticText == "값: {clipboard")
    }

    @Test("줄바꿈을 건너뛰는 중괄호는 토큰이 아니다")
    func tokensDoNotSpanLines() {
        // 여러 줄에 걸친 중괄호는 코드 블록일 가능성이 압도적으로 높다.
        let source = "func f() {\n    return 1\n}"
        let ast = PromptTemplateParser.parse(source)
        #expect(ast.isStatic)
        #expect(ast.staticText == source)
    }

    @Test("중첩된 여는 중괄호는 바깥 토큰만 취소한다")
    func nestedOpenBraceCancelsOuterToken() {
        // `{a{b}` 에서 바깥 `{a` 는 닫히지 않았으므로 리터럴이고,
        // 안쪽 `{b}` 는 규칙에 맞으므로 토큰이다. 바깥 실패가 안쪽을 삼키면
        // `{"a": {branch}}` 같은 실제 사용례에서 토큰이 사라진다.
        let ast = PromptTemplateParser.parse("{a{b}")
        #expect(ast.nodes == [.text("{a"), .token(name: "b")])
        #expect(ast.tokenNames == ["b"])
    }

    @Test("홀로 있는 닫는 중괄호는 리터럴이다")
    func loneClosingBraceIsLiteral() {
        #expect(PromptTemplateParser.parse("a } b").staticText == "a } b")
    }

    @Test("리터럴 중괄호와 토큰이 한 줄에 섞여도 각각 해석된다")
    func mixedLiteralAndToken() {
        let ast = PromptTemplateParser.parse(#"{"k": 1} 을 {branch} 에서 확인"#)
        #expect(ast.tokenNames == ["branch"])
        #expect(ast.nodes == [
            .text(#"{"k": 1} 을 "#),
            .token(name: "branch"),
            .text(" 에서 확인")
        ])
    }

    // MARK: 토큰 목록

    @Test("같은 토큰이 여러 번 나와도 이름 목록에는 한 번만 남는다")
    func duplicateTokensCollapseInNameList() {
        // 이 성질이 곧 "렌더당 조회 1회"의 근거다.
        let ast = PromptTemplateParser.parse("{clipboard} 그리고 {clipboard} 또 {branch}")
        #expect(ast.tokenNames == ["clipboard", "branch"])
        // 노드에는 그대로 세 번 남아야 한다 — 출력에는 세 자리가 필요하다.
        #expect(ast.nodes.filter { $0 == .token(name: "clipboard") }.count == 2)
    }

    @Test("이름 목록은 등장 순서를 따른다")
    func nameListFollowsAppearanceOrder() {
        let ast = PromptTemplateParser.parse("{time}{date}{branch}{date}")
        #expect(ast.tokenNames == ["time", "date", "branch"])
    }

    // MARK: 조립

    @Test("치환 표로 최종 문자열을 만든다")
    func joinSubstitutes() {
        let ast = PromptTemplateParser.parse("{branch} 에서 {clipboard} 를 확인")
        let text = ast.joined(substituting: ["branch": "main", "clipboard": "코드"])
        #expect(text == "main 에서 코드 를 확인")
    }

    @Test("표에 없는 토큰은 원형으로 되살아난다 — 조용히 사라지지 않는다")
    func missingSubstitutionKeepsToken() {
        let ast = PromptTemplateParser.parse("{branch}/{unknown}")
        #expect(ast.joined(substituting: ["branch": "main"]) == "main/{unknown}")
    }

    @Test("중복 토큰은 같은 값으로 채워진다")
    func duplicatesGetSameValue() {
        let ast = PromptTemplateParser.parse("{date} … {date}")
        #expect(ast.joined(substituting: ["date": "2026-07-31"]) == "2026-07-31 … 2026-07-31")
    }

    // MARK: AST Cache 확장 가능성

    @Test("같은 원본은 같은 AST를 만든다 — 캐시 키로 쓸 수 있다")
    func identicalSourcesProduceEqualASTs() {
        let source = "{repo}/{branch} 에서 {clipboard}"
        let first = PromptTemplateParser.parse(source)
        let second = PromptTemplateParser.parse(source)

        #expect(first == second)
        #expect(first.hashValue == second.hashValue)
    }

    @Test("다른 원본은 다른 AST다")
    func differentSourcesDiffer() {
        #expect(PromptTemplateParser.parse("{date}") != PromptTemplateParser.parse("{time}"))
        #expect(PromptTemplateParser.parse("a{date}") != PromptTemplateParser.parse("{date}"))
    }

    @Test("파싱은 Provider를 만지지 않는다 — 캐시된 AST가 낡은 값을 품지 않는다")
    func parsingTouchesNoProvider() async {
        // 파서가 동기 함수라는 사실 자체가 이 성질의 증거다. Provider는 모두
        // async이므로 동기 함수에서는 호출할 수 없다. 여기서는 호출 기록으로 재확인한다.
        let log = ProviderCallLog()
        _ = MockProviderFactory.personalContext(log: log)
        _ = PromptTemplateParser.parse("{clipboard}{selection}{branch}{capture.path}")
        #expect(log.isEmpty)
    }

    @Test("AST는 레지스트리를 모른다 — 미지 토큰도 그대로 담긴다")
    func astIsRegistryAgnostic() {
        // 레지스트리에 토큰을 추가해도 캐시된 AST가 무효화되지 않아야 한다.
        // 그 전제는 AST가 "알려진 토큰"을 판단하지 않는 것이다.
        let ast = PromptTemplateParser.parse("{존재하지않는토큰}{clipboard}")
        #expect(ast.tokenNames.contains("clipboard"))
        #expect(ast.tokenNames.count == 2)
    }
}

// MARK: - Task 1 · PromptTemplate 파사드

@Suite("PromptTemplate — 렌더 없이 답할 수 있는 질문들")
struct PromptTemplateStaticInspectionTests {

    @Test("원본은 보존된다 — 다시 편집할 수 있어야 한다")
    func sourceIsPreserved() {
        let source = "{ Clipboard } 확인"
        #expect(PromptTemplate(source).source == source)
        // 토큰 이름은 정규화되지만 원본 표기는 남는다.
        #expect(PromptTemplate(source).tokenNames == ["clipboard"])
    }

    @Test("미지 토큰을 Provider 없이 찾아낸다")
    func unknownTokensWithoutProviders() {
        let template = PromptTemplate("{clipboard} {clipbord} {branch}")
        #expect(template.unknownTokens() == ["clipbord"])
    }

    @Test("표준 토큰만 쓰면 미지 토큰이 없다")
    func standardTemplateHasNoUnknowns() {
        let template = PromptTemplate("{date} {time} {branch} {repo} {annotations} {displays}")
        #expect(template.unknownTokens().isEmpty)
    }

    @Test("필요한 Provider 목록을 미리 알 수 있다")
    func requiredSourcesAreKnownUpFront() {
        // 이 정보가 있으면 UI가 "이 템플릿은 화면 캡처 권한을 씁니다"를 미리 알릴 수 있다.
        let template = PromptTemplate("{date} {branch} {annotations}")
        #expect(template.requiredSources() == [.screenshot, .date, .repository])
    }

    @Test("미지 토큰은 어떤 Provider도 요구하지 않는다")
    func unknownTokensRequireNothing() {
        #expect(PromptTemplate("{없는토큰}").requiredSources().isEmpty)
    }

    @Test("정적 템플릿은 아무 Provider도 요구하지 않는다")
    func staticTemplateRequiresNothing() {
        let template = PromptTemplate("고정된 지시문")
        #expect(template.isStatic)
        #expect(template.requiredSources().isEmpty)
    }

    @Test("같은 원본으로 만든 템플릿은 같다 — 캐시 키로 쓸 수 있다")
    func templatesAreValueEqual() {
        #expect(PromptTemplate("{date}") == PromptTemplate("{date}"))
        #expect(PromptTemplate("{date}").hashValue == PromptTemplate("{date}").hashValue)
    }

    @Test("이미 파싱된 AST로 만들 수 있다 — 캐시 도입 지점")
    func canBeBuiltFromCachedAST() {
        let source = "{branch} 확인"
        let ast = PromptTemplateParser.parse(source)
        let fromCache = PromptTemplate(source: source, ast: ast)
        #expect(fromCache == PromptTemplate(source))
    }
}
