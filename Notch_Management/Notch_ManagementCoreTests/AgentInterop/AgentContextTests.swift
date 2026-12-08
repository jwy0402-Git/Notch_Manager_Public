import Foundation
import Testing

// MARK: - Phase 5 · AgentContext

@Suite("AgentContext — 게이팅은 생성 시점에 끝난다")
struct AgentContextGatingTests {

    @Test("Public 컨텍스트는 Accessibility·리포지터리가 닫힌 상태로 만들어진다")
    func publicContextIsGatedAtCreation() async throws {
        // 호출 측이 gated(...)를 부르지 않았는데도 닫혀 있어야 한다.
        // 게이팅을 잊는 것은 컴파일 오류가 아니므로, 생성자가 대신 책임진다.
        let context = AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed())

        #expect(try await context.clipboard.text() == "클립보드 내용")
        await #expect(throws: ProviderError.editionRestricted(capability: "selection", edition: .publicEdition)) {
            try await context.selection.selectedText()
        }
        await #expect(throws: ProviderError.editionRestricted(capability: "repository", edition: .publicEdition)) {
            try await context.repository.current()
        }
    }

    @Test("Personal 컨텍스트는 여섯 축 모두 값을 돌려준다")
    func personalContextPassesEverything() async throws {
        let context = AgentContext.personalEdition(providers: ProviderFixture.fullyStubbed())

        #expect(try await context.clipboard.text() == "클립보드 내용")
        #expect(try await context.selection.selectedText() == "선택된 텍스트")
        #expect(try await context.screenshot.latestCapture()?.id == "cap-1")
        #expect(try await context.repository.current()?.branch == "feat/agent-interop")
        #expect(try await context.workspace.displayTopology().displays.count == 2)
    }

    @Test("providers는 원본이 아니라 게이팅된 묶음이다")
    func storedProvidersAreGated() async throws {
        let context = AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed())
        // 컨테이너를 직접 꺼내도 닫힌 상태여야 한다. 우회 경로가 있으면 게이팅은 장식이다.
        await #expect(throws: ProviderError.self) {
            try await context.providers.selection.selectedText()
        }
    }

    @Test("replacingProviders는 게이팅을 다시 적용한다 — 닫힌 축을 되살릴 수 없다")
    func replacingReappliesGating() async throws {
        let context = AgentContext
            .publicEdition(providers: ProviderFixture.fullyStubbed())
            .replacingProviders(selection: MockSelectionProvider(text: "우회 시도"))

        await #expect(throws: ProviderError.editionRestricted(capability: "selection", edition: .publicEdition)) {
            try await context.selection.selectedText()
        }
    }

    @Test("replacingProviders는 허용된 축은 교체한다")
    func replacingWorksForAllowedAxis() async throws {
        let context = MockProviderFactory.publicContext()
            .replacingProviders(clipboard: MockClipboardProvider(text: "새 값"))

        #expect(try await context.clipboard.text() == "새 값")
    }

    @Test("형상을 넓혀도 이미 닫힌 Provider는 되살아나지 않는다")
    func wideningCapabilitiesDoesNotRevive() async throws {
        let context = MockProviderFactory.publicContext()
            .withCapabilities(.personalEdition)

        // 게이팅은 원본이 아니라 현재 묶음에 적용된다. 되살릴 수 있다면
        // Public 빌드에서 withCapabilities(.personalEdition) 한 줄로 정책이 무력화된다.
        await #expect(throws: ProviderError.self) {
            try await context.selection.selectedText()
        }
        #expect(context.edition == .personalEdition)
    }

    @Test("게이팅은 멱등이다 — 두 번 만들어도 결과가 같다")
    func gatingIsIdempotent() async throws {
        let once = AgentContext.publicEdition(providers: ProviderFixture.fullyStubbed())
        let twice = AgentContext.publicEdition(providers: once.providers)

        #expect(try await twice.clipboard.text() == "클립보드 내용")
        await #expect(throws: ProviderError.self) { try await twice.selection.selectedText() }
    }

    @Test("now는 주입된 DateProvider를 따른다 — 어떤 형상에서도 게이팅되지 않는다")
    func nowFollowsInjectedDate() {
        #expect(MockProviderFactory.publicContext().now == ProviderFixture.referenceDate)
        #expect(MockProviderFactory.personalContext().now == ProviderFixture.referenceDate)
    }

    @Test("current는 컴파일 조건과 일치하는 형상으로 만들어진다")
    func currentMatchesCompileFlag() {
        let context = MockProviderFactory.currentEditionContext()
        #if PERSONAL_EDITION
        #expect(context.edition == .personalEdition)
        #else
        #expect(context.edition == .publicEdition)
        #endif
    }
}

@Suite("AgentContext — 구현체 부재와 Edition 제한은 다른 사실이다")
struct AgentContextAbsenceTests {

    @Test("allUnavailable은 unavailable을 던진다 — editionRestricted가 아니다")
    func absenceIsNotRestriction() async throws {
        let context = AgentContext.allUnavailable(date: ProviderFixture.dateProvider)

        await #expect(throws: ProviderError.unavailable(capability: "clipboard")) {
            try await context.clipboard.text()
        }
        // 형상이 Personal이므로 Edition 제한이 섞이지 않는다. 섞이면 "구현체를 아직
        // 안 만들었다"와 "정책상 닫았다"가 같은 오류로 보고된다.
        #expect(context.edition == .personalEdition)
        #expect(context.now == ProviderFixture.referenceDate)
    }

    @Test("워크스페이스 하위 조회는 이름이 좁혀진 채 실패한다")
    func subCapabilityNameIsPreserved() async {
        let context = AgentContext.allUnavailable(date: ProviderFixture.dateProvider)
        await #expect(throws: ProviderError.unavailable(capability: "workspace.displayTopology")) {
            try await context.workspace.displayTopology()
        }
    }

    @Test("Null Object는 주입된 오류를 그대로 던진다")
    func nullObjectCarriesInjectedError() async {
        let provider = UnavailableClipboardProvider(
            error: .permissionDenied(capability: "clipboard")
        )
        await #expect(throws: ProviderError.permissionDenied(capability: "clipboard")) {
            try await provider.text()
        }
    }

    @Test("restricted(by:)는 형상을 담은 오류를 만든다")
    func restrictedFactoryCarriesEdition() async {
        await #expect(throws: ProviderError.editionRestricted(capability: "selection", edition: .publicEdition)) {
            try await UnavailableSelectionProvider.restricted(by: .publicEdition).selectedText()
        }
        await #expect(throws: ProviderError.editionRestricted(capability: "repository", edition: .personalEdition)) {
            try await UnavailableRepositoryProvider.restricted(by: .personalEdition).current()
        }
    }
}

// MARK: - Phase 5 · MockProviderFactory

@Suite("MockProviderFactory — 컨텍스트를 한 줄로 만든다")
struct MockProviderFactoryTests {

    @Test("세 가지 기본 형태가 서로 다른 사실을 표현한다")
    func threeShapesDiffer() async throws {
        // 값 있음
        #expect(try await MockProviderFactory.personalContext().clipboard.text() == "클립보드 내용")
        // 정상 결측
        #expect(try await MockProviderFactory.emptyContext().clipboard.text() == nil)
        // 구현체 부재
        await #expect(throws: ProviderError.unavailable(capability: "clipboard")) {
            try await MockProviderFactory.unavailableContext().clipboard.text()
        }
        // Edition 제한
        await #expect(throws: ProviderError.editionRestricted(capability: "selection", edition: .publicEdition)) {
            try await MockProviderFactory.publicContext().selection.selectedText()
        }
    }

    @Test("emptyContext는 조회 성공 + 값 없음이다 — 실패가 아니다")
    func emptyContextSucceedsWithoutValues() async throws {
        let context = MockProviderFactory.emptyContext()

        #expect(try await context.clipboard.text() == nil)
        #expect(try await context.selection.selectedText() == nil)
        #expect(try await context.screenshot.latestCapture() == nil)
        #expect(try await context.repository.current() == nil)
        #expect(try await context.workspace.latestSnapshot() == nil)
        #expect(try await context.workspace.displayTopology().displays.isEmpty)
    }

    @Test("failingContext는 Provider별로 capability 이름을 좁힌다")
    func failingContextNarrowsCapabilityNames() async {
        let context = MockProviderFactory.failingContext(
            .permissionDenied(capability: "무엇이든")
        )

        await #expect(throws: ProviderError.permissionDenied(capability: "clipboard")) {
            try await context.clipboard.text()
        }
        await #expect(throws: ProviderError.permissionDenied(capability: "selection")) {
            try await context.selection.selectedText()
        }
        await #expect(throws: ProviderError.permissionDenied(capability: "repository")) {
            try await context.repository.current()
        }
    }

    @Test("failingContext는 분류를 보존한다", arguments: [
        ProviderError.Kind.permissionDenied, .timeout, .invalidContext, .failed
    ])
    func failingContextPreservesKind(kind: ProviderError.Kind) async throws {
        let error: ProviderError
        switch kind {
        case .permissionDenied: error = .permissionDenied(capability: "x")
        case .timeout: error = .timeout(capability: "x", seconds: 2)
        case .invalidContext: error = .invalidContext(capability: "x", reason: "y")
        case .failed: error = .failed(capability: "x", detail: "y")
        case .unavailable: error = .unavailable(capability: "x")
        case .editionRestricted: error = .editionRestricted(capability: "x", edition: .publicEdition)
        }

        let context = MockProviderFactory.failingContext(error)
        do {
            _ = try await context.clipboard.text()
            Issue.record("실패해야 하는데 성공했다")
        } catch let thrown as ProviderError {
            #expect(thrown.kind == kind)
        }
    }

    @Test("형상을 값으로 골라 만들 수 있다", arguments: Edition.allCases)
    func contextByEdition(edition: Edition) async throws {
        let context = MockProviderFactory.context(edition: edition)
        #expect(context.edition == edition)
        // 클립보드는 두 형상 모두 허용된다.
        #expect(try await context.clipboard.text() == "클립보드 내용")
    }

    @Test("호출 기록을 주입할 수 있다 — lazy 조회를 관찰하기 위한 통로")
    func logCanBeInjected() async throws {
        let log = ProviderCallLog()
        let context = MockProviderFactory.personalContext(log: log)

        #expect(log.isEmpty)
        _ = try await context.clipboard.text()
        #expect(log.calls == ["clipboard.text"])
    }
}
