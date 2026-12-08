import Foundation
import Testing

// MARK: - Task 1 · 레지스트리

@Suite("PromptTokenRegistry — 이름으로 토큰을 찾는다")
struct PromptTokenRegistryTests {

    @Test("표준 레지스트리에 여섯 Provider의 토큰이 모두 있다")
    func standardCoversEverySource() {
        let registry = PromptTokenRegistry.standard
        for source in PromptTokenSource.allCases {
            #expect(!registry.tokens(from: source).isEmpty,
                    "\(source.rawValue) 에서 값을 얻는 토큰이 없다")
        }
    }

    @Test("표준 토큰 이름 집합이 고정돼 있다")
    func standardNamesAreStable() {
        // 이름은 사용자 템플릿에 저장된다. 조용히 바꾸면 남의 템플릿이 깨진다.
        // 이 목록을 고치려면 마이그레이션을 함께 생각해야 한다.
        #expect(PromptTokenRegistry.standard.names == [
            "annotations", "branch", "capture.id", "capture.path", "clipboard",
            "date", "datetime", "displays", "repo", "repo.path", "selection",
            "snapshot", "time", "timestamp", "workspace", "worktree", "worktree.path"
        ])
    }

    @Test("조회는 대소문자와 앞뒤 공백을 무시한다")
    func lookupIsNormalized() {
        let registry = PromptTokenRegistry.standard
        #expect(registry.token(named: "CLIPBOARD")?.name == "clipboard")
        #expect(registry.token(named: " clipboard ")?.name == "clipboard")
        #expect(registry.contains("Repo.Path"))
    }

    @Test("없는 이름은 nil이다")
    func missingNameIsNil() {
        #expect(PromptTokenRegistry.standard.token(named: "clipbord") == nil)
        #expect(!PromptTokenRegistry.standard.contains(""))
    }

    @Test("빈 레지스트리는 아무것도 모른다")
    func emptyRegistryKnowsNothing() {
        #expect(PromptTokenRegistry.empty.names.isEmpty)
        #expect(!PromptTokenRegistry.empty.contains("clipboard"))
    }

    @Test("토큰을 추가할 수 있다")
    func canRegisterToken() {
        let registry = PromptTokenRegistry.empty.registering(
            PromptToken(name: "greeting", source: .date, summary: "인사") { _ in "안녕" }
        )
        #expect(registry.names == ["greeting"])
        #expect(PromptTokenRegistry.empty.names.isEmpty, "원본이 변경됐다 — 값 타입이 아니다")
    }

    @Test("같은 이름을 다시 등록하면 나중 것이 이긴다")
    func laterRegistrationWins() async throws {
        let registry = PromptTokenRegistry.empty
            .registering(PromptToken(name: "x", source: .date, summary: "첫") { _ in "첫" })
            .registering(PromptToken(name: "x", source: .clipboard, summary: "둘") { _ in "둘" })

        #expect(registry.names == ["x"])
        #expect(registry.token(named: "x")?.source == .clipboard)
    }

    @Test("이름은 생성 시점에 정규화된다")
    func tokenNameIsNormalizedOnInit() {
        let token = PromptToken(name: " MyToken ", source: .date, summary: "") { _ in nil }
        #expect(token.name == "mytoken")
    }

    @Test("모든 표준 토큰에 설명이 있다")
    func everyStandardTokenIsDocumented() {
        for token in PromptTokenRegistry.standard.tokens {
            #expect(!token.summary.isEmpty, "\(token.name) 에 설명이 없다")
        }
    }

    @Test("names는 정렬돼 있다 — 목록 UI와 테스트가 순서에 의존할 수 있다")
    func namesAreSorted() {
        let names = PromptTokenRegistry.standard.names
        #expect(names == names.sorted())
    }
}

// MARK: - Task 1 · 시각 표기

@Suite("PromptDateStyle — 로케일이 개입하지 않는다")
struct PromptDateStyleTests {

    /// 2026-07-31 09:00:00 UTC
    private let instant = ProviderFixture.referenceDate

    @Test("UTC 표기")
    func utcFormatting() {
        let style = PromptDateStyle.utc
        #expect(style.date(instant) == "2026-07-31")
        #expect(style.time(instant) == "09:00")
        #expect(style.dateTime(instant) == "2026-07-31 09:00")
        #expect(style.iso8601(instant) == "2026-07-31T09:00:00Z")
    }

    @Test("양의 오프셋 시간대")
    func positiveOffset() {
        let style = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: 9 * 3600)!)
        #expect(style.date(instant) == "2026-07-31")
        #expect(style.time(instant) == "18:00")
        #expect(style.iso8601(instant) == "2026-07-31T18:00:00+09:00")
    }

    @Test("음의 오프셋 시간대")
    func negativeOffset() {
        let style = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: -5 * 3600)!)
        #expect(style.time(instant) == "04:00")
        #expect(style.iso8601(instant) == "2026-07-31T04:00:00-05:00")
    }

    @Test("30분 단위 오프셋도 정확하다")
    func halfHourOffset() {
        let style = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: 5 * 3600 + 1800)!)
        #expect(style.time(instant) == "14:30")
        #expect(style.iso8601(instant) == "2026-07-31T14:30:00+05:30")
    }

    @Test("날짜 경계를 넘는 오프셋에서 날짜가 함께 움직인다")
    func dateMovesWithOffset() {
        // 09:00 UTC + 14:00 → 다음 날 23:00
        let style = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: 14 * 3600)!)
        #expect(style.dateTime(instant) == "2026-07-31 23:00")
        // 09:00 UTC - 10:00 → 전날 23:00
        let behind = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: -10 * 3600)!)
        #expect(behind.dateTime(instant) == "2026-07-30 23:00")
    }

    @Test("한 자리 값에 0이 채워진다")
    func zeroPadding() {
        // 2026-01-05 03:07:09 UTC
        let padded = Date(timeIntervalSince1970: 1_767_582_429)
        let style = PromptDateStyle.utc
        #expect(style.date(padded) == "2026-01-05")
        #expect(style.time(padded) == "03:07")
        #expect(style.iso8601(padded) == "2026-01-05T03:07:09Z")
    }
}

// MARK: - Task 1 · 표준 토큰 값

@Suite("표준 토큰 — Provider가 돌려준 값만 쓴다")
struct StandardPromptTokenTests {

    private let registry = PromptTokenRegistry.makeStandard(dateStyle: .utc)

    private func resolve(_ name: String, in context: AgentContext) async throws -> String? {
        let scope = PromptResolutionScope(context: context)
        let token = try #require(registry.token(named: name))
        return try await token.resolve(scope)
    }

    @Test("클립보드·선택 토큰은 Provider 값을 그대로 쓴다")
    func textTokens() async throws {
        let context = MockProviderFactory.personalContext()
        #expect(try await resolve("clipboard", in: context) == "클립보드 내용")
        #expect(try await resolve("selection", in: context) == "선택된 텍스트")
    }

    @Test("시각 토큰은 주입된 시각을 쓴다 — 실제 현재 시각이 아니다")
    func dateTokens() async throws {
        let context = MockProviderFactory.personalContext()
        #expect(try await resolve("date", in: context) == "2026-07-31")
        #expect(try await resolve("time", in: context) == "09:00")
        #expect(try await resolve("datetime", in: context) == "2026-07-31 09:00")
        #expect(try await resolve("timestamp", in: context) == "2026-07-31T09:00:00Z")
    }

    @Test("리포지터리 토큰들이 한 컨텍스트에서 갈라진다")
    func repositoryTokens() async throws {
        let context = MockProviderFactory.personalContext()
        #expect(try await resolve("branch", in: context) == "feat/agent-interop")
        #expect(try await resolve("repo", in: context) == "Notch_Manager")
        #expect(try await resolve("repo.path", in: context) == "/Users/dev/Projects/Notch_Manager")
        #expect(try await resolve("worktree", in: context) == "wt-42")
        #expect(try await resolve("worktree.path", in: context)
                == "/Users/dev/Projects/.worktrees/agent-interop")
    }

    @Test("캡처 토큰은 경로와 ID를 준다")
    func captureTokens() async throws {
        let context = MockProviderFactory.personalContext()
        #expect(try await resolve("capture.path", in: context) == "/tmp/notch-test/cap-1.png")
        #expect(try await resolve("capture.id", in: context) == "cap-1")
    }

    @Test("주석 토큰은 읽기 순서로 번호를 매긴다")
    func annotationsAreOrderedAndNumbered() async throws {
        // 입력 순서가 아니라 화면 위치 순서로 나와야 한다.
        let capture = ProviderFixture.capture(annotations: [
            ProviderFixture.annotation("아래쪽 지시", x: 0.1, y: 0.80),
            ProviderFixture.annotation("위 오른쪽", x: 0.9, y: 0.10),
            ProviderFixture.annotation("위 왼쪽", x: 0.1, y: 0.11)
        ])
        let context = MockProviderFactory.personalContext()
            .replacingProviders(screenshot: MockScreenshotProvider(latest: capture))

        #expect(try await resolve("annotations", in: context) == """
            1. 위 왼쪽
            2. 위 오른쪽
            3. 아래쪽 지시
            """)
    }

    @Test("주석이 없으면 결측이다 — 빈 목록을 꾸며내지 않는다")
    func noAnnotationsIsAbsent() async throws {
        let context = MockProviderFactory.personalContext()   // 주석 없는 캡처
        #expect(try await resolve("annotations", in: context) == nil)
    }

    @Test("워크스페이스 토큰은 제목을, 없으면 ID를 쓴다")
    func workspaceTokens() async throws {
        let titled = MockProviderFactory.personalContext()
        #expect(try await resolve("workspace", in: titled) == "테스트 워크스페이스")

        let untitled = titled.replacingProviders(
            workspace: MockWorkspaceProvider(
                current: ProviderFixture.workspace(id: "ws-9", title: nil),
                latest: ProviderFixture.workspace(id: "ws-8", title: "   ")
            )
        )
        #expect(try await resolve("workspace", in: untitled) == "ws-9")
        // 공백만 있는 제목도 결측으로 보고 ID로 대체한다.
        #expect(try await resolve("snapshot", in: untitled) == "ws-8")
    }

    @Test("디스플레이 요약은 배율과 주 디스플레이를 표기한다")
    func displaySummary() async throws {
        let context = MockProviderFactory.personalContext()
        #expect(try await resolve("displays", in: context)
                == "built-in 1512x982@2x (main), external-1 2560x1440")
    }

    @Test("화면이 하나도 없으면 결측이다")
    func emptyTopologyIsAbsent() async throws {
        #expect(try await resolve("displays", in: MockProviderFactory.emptyContext()) == nil)
    }

    @Test("공백만 있는 값은 결측으로 환원된다")
    func blankValuesBecomeAbsent() async throws {
        let context = MockProviderFactory.personalContext()
            .replacingProviders(clipboard: MockClipboardProvider(text: "  \n  "))
        #expect(try await resolve("clipboard", in: context) == nil)
    }

    @Test("의미 있는 들여쓰기는 보존된다 — 판정에만 트리밍을 쓴다")
    func meaningfulWhitespaceIsPreserved() async throws {
        let code = "    let x = 1\n    return x\n"
        let context = MockProviderFactory.personalContext()
            .replacingProviders(clipboard: MockClipboardProvider(text: code))
        #expect(try await resolve("clipboard", in: context) == code)
    }

    @Test("Provider가 실패하면 토큰도 실패한다 — 결측으로 위장하지 않는다")
    func failureIsNotDisguisedAsAbsence() async {
        let context = MockProviderFactory.failingContext(.permissionDenied(capability: "x"))
        await #expect(throws: ProviderError.permissionDenied(capability: "clipboard")) {
            try await resolve("clipboard", in: context)
        }
    }

    @Test("표준 레지스트리의 기본 시간대는 사용자 현재 시간대다")
    func defaultStyleUsesLocalTime() async throws {
        // .utc 고정 레지스트리와 기본 레지스트리는 오프셋이 다를 때 결과가 달라야 한다.
        let context = MockProviderFactory.personalContext()
        let scope = PromptResolutionScope(context: context)
        let local = try #require(PromptTokenRegistry.standard.token(named: "timestamp"))
        let rendered = try await local.resolve(scope)

        let expected = PromptDateStyle.localTime.iso8601(ProviderFixture.referenceDate)
        #expect(rendered == expected)
    }
}

// MARK: - Task 1 · 조회 범위

@Suite("PromptResolutionScope — 렌더 1회 = 사실 1개")
struct PromptResolutionScopeTests {

    @Test("같은 Provider를 여러 번 물어도 조회는 한 번이다")
    func repeatedQueriesHitCacheOnce() async throws {
        let log = ProviderCallLog()
        let scope = PromptResolutionScope(context: MockProviderFactory.personalContext(log: log))

        _ = try await scope.repositoryContext()
        _ = try await scope.repositoryContext()
        _ = try await scope.repositoryContext()

        #expect(log.count(of: "repository.current") == 1)
    }

    @Test("실패도 캐시된다 — 실패 경로가 성공 경로보다 비싸지지 않는다")
    func failuresAreCachedToo() async throws {
        let log = ProviderCallLog()
        let context = MockProviderFactory
            .failingContext(.permissionDenied(capability: "x"), log: log)
        let scope = PromptResolutionScope(context: context)

        for _ in 0..<3 {
            await #expect(throws: ProviderError.self) { try await scope.selectedText() }
        }
        #expect(log.count(of: "selection.selectedText") == 1)
    }

    @Test("묻지 않은 Provider는 조회되지 않는다")
    func untouchedProvidersAreNotQueried() async throws {
        let log = ProviderCallLog()
        let scope = PromptResolutionScope(context: MockProviderFactory.personalContext(log: log))

        _ = try await scope.clipboardText()

        #expect(log.calls == ["clipboard.text"])
    }

    @Test("워크스페이스의 하위 조회는 서로 독립적으로 캐시된다")
    func workspaceSubQueriesCacheSeparately() async throws {
        let log = ProviderCallLog()
        let scope = PromptResolutionScope(context: MockProviderFactory.personalContext(log: log))

        _ = try await scope.currentWorkspace()
        _ = try await scope.latestSnapshot()
        _ = try await scope.displayTopology()
        _ = try await scope.currentWorkspace()

        #expect(log.calls == [
            "workspace.currentWorkspace", "workspace.latestSnapshot",
            "workspace.displayTopology"
        ])
    }

    @Test("시각은 생성 시점에 고정된다")
    func nowIsFixedAtCreation() async {
        let scope = PromptResolutionScope(context: MockProviderFactory.personalContext())
        let first = scope.now
        try? await Task.sleep(nanoseconds: 1_000_000)
        #expect(scope.now == first)
        #expect(scope.now == ProviderFixture.referenceDate)
    }
}
