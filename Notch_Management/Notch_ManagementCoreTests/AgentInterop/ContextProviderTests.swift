import Foundation
import Testing

// MARK: - Phase 5 · Provider Layer

@Suite("Provider — 미구현 구현체는 unavailable을 던진다")
struct UnavailableProviderTests {

    @Test("각 Null Object가 자기 capability 이름으로 실패한다")
    func eachReportsItsCapability() async {
        await #expect(throws: ProviderError.unavailable(capability: "clipboard")) {
            try await UnavailableClipboardProvider().text()
        }
        await #expect(throws: ProviderError.unavailable(capability: "selection")) {
            try await UnavailableSelectionProvider().selectedText()
        }
        await #expect(throws: ProviderError.unavailable(capability: "screenshot")) {
            try await UnavailableScreenshotProvider().latestCapture()
        }
        await #expect(throws: ProviderError.unavailable(capability: "repository")) {
            try await UnavailableRepositoryProvider().current()
        }
        await #expect(throws: ProviderError.unavailable(capability: "workspace")) {
            try await UnavailableWorkspaceProvider().currentWorkspace()
        }
    }

    @Test("displayTopology는 빈 배열을 꾸며내지 않고 실패를 알린다")
    func topologyDoesNotFakeEmptyResult() async {
        // 빈 토폴로지를 돌려주면 "모니터가 없다"와 "조회할 수 없다"가 구별되지 않는다.
        // Dust observers.md의 '가짜 idle 금지'와 같은 원칙이다.
        await #expect(throws: ProviderError.unavailable(capability: "workspace.displayTopology")) {
            try await UnavailableWorkspaceProvider().displayTopology()
        }
    }

    @Test("스크린샷 capture(id:)도 unavailable을 던진다 — nil로 삼키지 않는다")
    func captureByIDAlsoThrows() async {
        await #expect(throws: ProviderError.unavailable(capability: "screenshot")) {
            try await UnavailableScreenshotProvider().capture(id: "cap-1")
        }
    }
}

@Suite("ContextProviders — 주입 컨테이너")
struct ContextProvidersTests {

    @Test("allUnavailable은 DateProvider만 동작한다")
    func onlyDateWorksByDefault() async throws {
        let providers = ContextProviders.allUnavailable(date: ProviderFixture.dateProvider)

        #expect(providers.date.now == ProviderFixture.referenceDate)

        await #expect(throws: ProviderError.self) { try await providers.clipboard.text() }
        await #expect(throws: ProviderError.self) { try await providers.selection.selectedText() }
        await #expect(throws: ProviderError.self) { try await providers.screenshot.latestCapture() }
        await #expect(throws: ProviderError.self) { try await providers.repository.current() }
        await #expect(throws: ProviderError.self) { try await providers.workspace.currentWorkspace() }
    }

    @Test("replacing은 지정한 Provider만 교체하고 나머지는 보존한다")
    func replacingIsSurgical() async throws {
        let base = ContextProviders.allUnavailable(date: ProviderFixture.dateProvider)
        let swapped = base.replacing(clipboard: MockClipboardProvider(text: "붙여넣을 값"))

        #expect(try await swapped.clipboard.text() == "붙여넣을 값")
        // 교체하지 않은 축은 그대로 unavailable이어야 한다.
        await #expect(throws: ProviderError.self) { try await swapped.selection.selectedText() }
        #expect(swapped.date.now == ProviderFixture.referenceDate)
    }

    @Test("fullyStubbed는 6종 모두 값을 돌려준다")
    func fullyStubbedResolvesEverything() async throws {
        let providers = ProviderFixture.fullyStubbed()

        #expect(try await providers.clipboard.text() == "클립보드 내용")
        #expect(try await providers.selection.selectedText() == "선택된 텍스트")
        #expect(try await providers.screenshot.latestCapture()?.id == "cap-1")
        #expect(try await providers.repository.current()?.branch == "feat/agent-interop")
        #expect(try await providers.workspace.savedWorkspaces().count == 2)
        #expect(try await providers.workspace.displayTopology().displays.count == 2)
    }
}

@Suite("Provider — 값 없음과 실패는 구별된다")
struct ProviderEmptyVersusFailureTests {

    @Test("빈 클립보드는 오류가 아니라 nil이다")
    func emptyClipboardIsNotAnError() async throws {
        let provider = MockClipboardProvider(text: nil)
        #expect(try await provider.text() == nil)
    }

    @Test("권한 거부는 nil이 아니라 오류다")
    func permissionDeniedThrows() async {
        let provider = MockSelectionProvider(
            error: .permissionDenied(capability: "selection")
        )
        await #expect(throws: ProviderError.permissionDenied(capability: "selection")) {
            try await provider.selectedText()
        }
    }

    @Test("진단 문자열은 실패 원인을 식별할 수 있다")
    func diagnosticsIdentifyCause() {
        #expect(ProviderError.unavailable(capability: "repository").diagnosticDescription
                == "[Provider] repository unavailable in this build")
        #expect(ProviderError.permissionDenied(capability: "screenshot").diagnosticDescription
                == "[Provider] screenshot permission denied")
        #expect(ProviderError.failed(capability: "workspace", detail: "디스크 없음").diagnosticDescription
                == "[Provider] workspace failed: 디스크 없음")
    }
}

// MARK: - Phase 5 · 실패 분류

@Suite("ProviderError — 다섯 갈래로 세분화된 실패")
struct ProviderErrorClassificationTests {

    /// 분류마다 하나씩. 새 케이스가 추가되면 이 배열이 컴파일되지 않는다.
    private static let samples: [(ProviderError, ProviderError.Kind)] = [
        (.unavailable(capability: "clipboard"), .unavailable),
        (.permissionDenied(capability: "selection"), .permissionDenied),
        (.editionRestricted(capability: "agentCLI", edition: .publicEdition), .editionRestricted),
        (.invalidContext(capability: "screenshot", reason: "없는 ID"), .invalidContext),
        (.timeout(capability: "selection", seconds: 1.5), .timeout),
        (.failed(capability: "workspace", detail: "디스크 없음"), .failed)
    ]

    @Test("모든 분류가 표본으로 덮여 있다")
    func everyKindHasASample() {
        let covered = Set(Self.samples.map(\.1))
        #expect(covered == Set(ProviderError.Kind.allCases))
    }

    @Test("kind는 연관값과 무관하게 분류를 돌려준다")
    func kindMatchesCase() {
        for (error, expected) in Self.samples {
            #expect(error.kind == expected)
        }
    }

    @Test("capability는 어떤 분류에서도 조회된다")
    func capabilityIsAlwaysAvailable() {
        for (error, _) in Self.samples {
            #expect(!error.capability.isEmpty)
        }
        #expect(ProviderError.timeout(capability: "selection", seconds: 1.5).capability == "selection")
    }

    @Test("withCapability는 분류를 유지하고 이름만 바꾼다")
    func withCapabilityPreservesKind() {
        for (error, kind) in Self.samples {
            let renamed = error.withCapability("workspace.displayTopology")
            #expect(renamed.kind == kind)
            #expect(renamed.capability == "workspace.displayTopology")
        }
        // 연관값도 보존되어야 한다 — 분류만 같고 내용이 사라지면 진단이 무의미해진다.
        let timeout = ProviderError.timeout(capability: "a", seconds: 2.5).withCapability("b")
        #expect(timeout == .timeout(capability: "b", seconds: 2.5))
        let restricted = ProviderError
            .editionRestricted(capability: "a", edition: .personalEdition)
            .withCapability("b")
        #expect(restricted == .editionRestricted(capability: "b", edition: .personalEdition))
    }

    @Test("구현체 부재와 Edition 제한만 영구적이다")
    func permanenceIsCorrectlyClassified() {
        #expect(ProviderError.unavailable(capability: "x").isPermanentInThisBuild)
        #expect(ProviderError.editionRestricted(capability: "x", edition: .publicEdition).isPermanentInThisBuild)
        #expect(!ProviderError.permissionDenied(capability: "x").isPermanentInThisBuild)
        #expect(!ProviderError.timeout(capability: "x", seconds: 1).isPermanentInThisBuild)
        #expect(!ProviderError.invalidContext(capability: "x", reason: "y").isPermanentInThisBuild)
        #expect(!ProviderError.failed(capability: "x", detail: "y").isPermanentInThisBuild)
    }

    @Test("사용자가 고칠 수 있는 실패는 권한 거부뿐이다")
    func onlyPermissionIsUserResolvable() {
        for (error, kind) in Self.samples {
            #expect(error.isResolvableByUser == (kind == .permissionDenied))
        }
    }

    @Test("재시도가 의미 있는 실패는 시간 초과뿐이다")
    func onlyTimeoutIsRetryable() {
        for (error, kind) in Self.samples {
            #expect(error.isRetryable == (kind == .timeout))
        }
    }

    @Test("Edition 제한은 구현체 부재와 구별된다 — 같은 capability라도 다른 오류다")
    func restrictionIsNotAbsence() {
        // 이 구분이 무너지면 소비 측이 Public 빌드의 정상 동작을 '고장'으로 보고한다.
        #expect(ProviderError.unavailable(capability: "selection")
                != ProviderError.editionRestricted(capability: "selection", edition: .publicEdition))
    }

    @Test("진단 문자열이 분류마다 다르다")
    func diagnosticsAreDistinct() {
        let descriptions = Self.samples.map(\.0.diagnosticDescription)
        #expect(Set(descriptions).count == descriptions.count, "분류를 구별할 수 없는 진단 문구가 있다")
        #expect(ProviderError.editionRestricted(capability: "agentCLI", edition: .publicEdition)
                .diagnosticDescription == "[Provider] agentCLI restricted in public edition")
        #expect(ProviderError.invalidContext(capability: "screenshot", reason: "없는 ID")
                .diagnosticDescription == "[Provider] screenshot invalid context: 없는 ID")
    }

    @Test("사용자 노출 문구는 내부 detail을 흘리지 않는다")
    func userFacingReasonHidesInternals() {
        let error = ProviderError.failed(capability: "workspace", detail: "/Users/dev/secret/path")
        #expect(!error.userFacingReason.contains("/Users"))
        #expect(!error.userFacingReason.isEmpty)
        // 분류마다 문구가 있어야 한다.
        for (sample, _) in Self.samples {
            #expect(!sample.userFacingReason.isEmpty)
        }
    }
}

@Suite("Provider — 호출 기록으로 lazy 조회를 관찰할 수 있다")
struct ProviderCallLogTests {

    @Test("조회하지 않은 Provider는 기록에 남지 않는다")
    func untouchedProvidersAreNotRecorded() async throws {
        let log = ProviderCallLog()
        let providers = ProviderFixture.fullyStubbed(log: log)

        _ = try await providers.clipboard.text()

        #expect(log.calls == ["clipboard.text"])
        #expect(!log.contains("selection.selectedText"))
    }

    @Test("호출 순서와 횟수가 그대로 남는다")
    func orderAndCountPreserved() async throws {
        let log = ProviderCallLog()
        let providers = ProviderFixture.fullyStubbed(log: log)

        _ = try await providers.selection.selectedText()
        _ = try await providers.clipboard.text()
        _ = try await providers.clipboard.text()

        #expect(log.calls == ["selection.selectedText", "clipboard.text", "clipboard.text"])
        #expect(log.count(of: "clipboard.text") == 2)
    }
}

// MARK: - Phase 5 · 주석 정렬

@Suite("AnnotationOrdering — 읽기 순서 정렬")
struct AnnotationOrderingTests {

    @Test("빈 배열과 단일 원소는 그대로 통과한다")
    func trivialInputs() {
        #expect(AnnotationOrdering.sorted([]).isEmpty)
        let one = [ProviderFixture.annotation("하나", x: 0.5, y: 0.5)]
        #expect(AnnotationOrdering.sorted(one) == one)
    }

    @Test("Y가 허용오차보다 크게 벌어지면 위쪽이 먼저다")
    func distinctRowsSortByY() {
        let input = [
            ProviderFixture.annotation("아래", x: 0.1, y: 0.80),
            ProviderFixture.annotation("위",   x: 0.9, y: 0.10)
        ]
        #expect(AnnotationOrdering.sorted(input).map(\.text) == ["위", "아래"])
    }

    @Test("같은 행으로 묶이면 X 순서를 따른다 — 시각적으로 나란한 주석이 뒤집히지 않는다")
    func sameRowSortsByX() {
        // Y 차이 0.02 < rowTolerance 0.04 → 같은 행
        let input = [
            ProviderFixture.annotation("오른쪽", x: 0.80, y: 0.12),
            ProviderFixture.annotation("왼쪽",   x: 0.20, y: 0.10)
        ]
        #expect(AnnotationOrdering.sorted(input).map(\.text) == ["왼쪽", "오른쪽"])
    }

    @Test("완전 동률은 입력 순서를 유지한다")
    func identicalPositionsKeepInputOrder() {
        let input = [
            ProviderFixture.annotation("먼저", x: 0.5, y: 0.5),
            ProviderFixture.annotation("나중", x: 0.5, y: 0.5)
        ]
        #expect(AnnotationOrdering.sorted(input).map(\.text) == ["먼저", "나중"])
    }

    @Test("추이성이 깨지는 Y 사슬에서도 결과가 결정론적이다")
    func toleranceChainIsDeterministic() {
        // y = 0.00 / 0.03 / 0.06 — 인접 쌍은 허용오차 안이지만 양 끝은 벗어난다.
        // 허용오차를 비교자에 직접 넣었다면 입력 순서에 따라 결과가 달라진다.
        let a = ProviderFixture.annotation("A", x: 0.9, y: 0.00)
        let b = ProviderFixture.annotation("B", x: 0.5, y: 0.03)
        let c = ProviderFixture.annotation("C", x: 0.1, y: 0.06)

        let permutations = [[a, b, c], [c, b, a], [b, a, c], [c, a, b], [a, c, b], [b, c, a]]
        let results = permutations.map { AnnotationOrdering.sorted($0).map(\.text) }

        // 어떤 입력 순서로 넣어도 같은 결과가 나와야 한다.
        #expect(Set(results).count == 1, "입력 순서에 따라 결과가 달라졌다: \(results)")
        // 0.00~0.06은 시작 Y 0.00에서 허용오차 0.04를 넘는 C가 두 번째 행이 된다.
        #expect(results[0] == ["B", "A", "C"])
    }

    @Test("3행 이상에서도 행 경계가 유지된다")
    func multipleRows() {
        let input = [
            ProviderFixture.annotation("3-b", x: 0.7, y: 0.90),
            ProviderFixture.annotation("1-b", x: 0.7, y: 0.10),
            ProviderFixture.annotation("2-a", x: 0.2, y: 0.50),
            ProviderFixture.annotation("1-a", x: 0.2, y: 0.11),
            ProviderFixture.annotation("3-a", x: 0.2, y: 0.91),
            ProviderFixture.annotation("2-b", x: 0.7, y: 0.52)
        ]
        #expect(AnnotationOrdering.sorted(input).map(\.text)
                == ["1-a", "1-b", "2-a", "2-b", "3-a", "3-b"])
    }
}

// MARK: - Phase 5 · DTO 버전 안전성

@Suite("Provider 값 타입 — Codable 왕복과 미지 필드 관용")
struct ProviderValueCodingTests {

    @Test("CaptureReference 왕복")
    func captureRoundTrip() throws {
        let original = ProviderFixture.capture(annotations: [
            ProviderFixture.annotation("여기 정렬 깨짐", x: 0.3, y: 0.2)
        ])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CaptureReference.self, from: data)
        #expect(decoded == original)
    }

    @Test("RepositoryContext 왕복 — 옵셔널 필드 누락 허용")
    func repositoryRoundTripWithMissingOptionals() throws {
        let minimal = #"{"repoPath":"/tmp/repo"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(RepositoryContext.self, from: minimal)
        #expect(decoded.repoPath == "/tmp/repo")
        #expect(decoded.branch == nil)
        #expect(decoded.worktreeID == nil)
    }

    @Test("미지 필드가 있어도 디코딩된다 — Task 9 스키마 확장 대비")
    func unknownFieldsAreTolerated() throws {
        // Snapshot 스키마의 version-safe 정책을 DTO 경계에서도 지킨다.
        let future = #"""
        {"repoPath":"/tmp/repo","branch":"main","futureField":123,"nested":{"a":1}}
        """#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(RepositoryContext.self, from: future)
        #expect(decoded.branch == "main")
    }

    @Test("DisplayTopologySummary 왕복")
    func topologyRoundTrip() throws {
        let data = try JSONEncoder().encode(ProviderFixture.topology)
        let decoded = try JSONDecoder().decode(DisplayTopologySummary.self, from: data)
        #expect(decoded == ProviderFixture.topology)
        #expect(decoded.displays.filter(\.isMain).count == 1)
    }

    @Test("WorkspaceReference 왕복 — title 없음 허용")
    func workspaceRoundTrip() throws {
        let original = ProviderFixture.workspace(title: nil)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkspaceReference.self, from: data)
        #expect(decoded == original)
        #expect(decoded.title == nil)
    }
}
