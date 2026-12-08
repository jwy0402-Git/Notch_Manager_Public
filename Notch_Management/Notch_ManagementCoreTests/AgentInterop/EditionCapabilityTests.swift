import Foundation
import Testing

// MARK: - Phase 5 · Edition Capability

@Suite("EditionCapabilities — 두 형상의 매트릭스")
struct EditionCapabilityMatrixTests {

    @Test("Personal은 모든 capability를 허용한다")
    func personalAllowsEverything() {
        for capability in EditionCapability.allCases {
            #expect(EditionCapabilities.personalEdition.supports(capability),
                    "\(capability.rawValue) 가 Personal에서 누락됐다")
        }
    }

    @Test("Public은 샌드박스 호환 capability만 허용한다")
    func publicIsDerivedFromSandboxCompatibility() {
        for capability in EditionCapability.allCases {
            #expect(EditionCapabilities.publicEdition.supports(capability) == capability.isSandboxCompatible,
                    "\(capability.rawValue): Public 허용 여부가 샌드박스 판정과 어긋난다")
        }
    }

    @Test("Public은 Personal의 진부분집합이다")
    func publicIsStrictSubsetOfPersonal() {
        let pub = EditionCapabilities.publicEdition.capabilities
        let personal = EditionCapabilities.personalEdition.capabilities
        #expect(pub.isSubset(of: personal))
        #expect(pub != personal, "Public이 Personal과 같다면 Edition 분리의 의미가 없다")
    }

    @Test("Accessibility 의존 capability는 Public에서 빠진다")
    func accessibilityDependentCapabilitiesAreExcluded() {
        // 샌드박스는 다른 앱의 AX 트리 접근을 차단한다. 이 사실이 매트릭스에
        // 반영돼 있지 않으면 Public 빌드가 런타임에 조용히 실패한다.
        #expect(!EditionCapabilities.publicEdition.supports(.selectionRead))
        #expect(!EditionCapabilities.publicEdition.supports(.windowPositioning))
    }

    @Test("외부 CLI와 리포지터리 컨텍스트는 Public에서 빠진다")
    func personalOnlyIntegrationsAreExcluded() {
        #expect(!EditionCapabilities.publicEdition.supports(.agentCLI))
        #expect(!EditionCapabilities.publicEdition.supports(.repositoryContext))
    }

    @Test("파일 IO·클립보드·캡처·알림·MCP는 Public에서도 가능하다")
    func sandboxSafeCapabilitiesRemain() {
        let pub = EditionCapabilities.publicEdition
        #expect(pub.supports(.clipboardRead))
        #expect(pub.supports(.captureRead))
        #expect(pub.supports(.screenCapture))
        #expect(pub.supports(.workspaceRead))
        #expect(pub.supports(.workspaceWrite))
        #expect(pub.supports(.appLaunching))
        #expect(pub.supports(.mcpServer))
        #expect(pub.supports(.userNotification))
    }

    @Test("샌드박스 불가 capability는 이유를 반드시 남긴다")
    func everyExclusionIsExplained() {
        for capability in EditionCapability.allCases where !capability.isSandboxCompatible {
            let reason = capability.sandboxConstraint
            #expect(reason != nil && !(reason ?? "").isEmpty,
                    "\(capability.rawValue) 가 제외됐지만 이유가 없다")
        }
    }

    @Test("샌드박스 가능 capability는 제약 문구를 갖지 않는다 — 판정이 한 곳에서만 나온다")
    func compatibleCapabilitiesHaveNoConstraint() {
        for capability in EditionCapability.allCases where capability.isSandboxCompatible {
            #expect(capability.sandboxConstraint == nil)
        }
    }
}

@Suite("EditionCapabilities — 현재 빌드 형상")
struct CurrentEditionTests {

    @Test("current는 컴파일 조건과 일치한다")
    func currentMatchesCompileFlag() {
        #if PERSONAL_EDITION
        #expect(EditionCapabilities.current.edition == .personalEdition)
        #expect(EditionCapabilities.current == .personalEdition)
        #else
        #expect(EditionCapabilities.current.edition == .publicEdition)
        #expect(EditionCapabilities.current == .publicEdition)
        #endif
    }

    @Test("require는 미지원 capability에서 editionRestricted를 던진다")
    func requireThrowsForUnsupported() throws {
        let pub = EditionCapabilities.publicEdition

        // 지원되는 것은 통과해야 한다.
        try pub.require(.clipboardRead)

        // unavailable(구현체 부재)이 아니라 editionRestricted(정책상 차단)여야 한다.
        // 두 사실을 섞으면 소비 측이 사용자를 권한 설정으로 잘못 안내한다.
        #expect(throws: ProviderError.editionRestricted(capability: "agentCLI", edition: .publicEdition)) {
            try pub.require(.agentCLI)
        }
        #expect(throws: ProviderError.editionRestricted(capability: "selectionRead", edition: .publicEdition)) {
            try pub.require(.selectionRead)
        }
    }

    @Test("Personal에서는 require가 아무것도 막지 않는다")
    func personalRequireNeverThrows() throws {
        for capability in EditionCapability.allCases {
            try EditionCapabilities.personalEdition.require(capability)
        }
    }
}

@Suite("EditionCapabilities — Provider 게이팅")
struct EditionProviderGatingTests {

    @Test("Public 게이팅은 미허용 Provider를 Null Object로 바꾼다")
    func publicGatingStripsDisallowedProviders() async throws {
        let full = ProviderFixture.fullyStubbed()
        let gated = EditionCapabilities.publicEdition.gated(full)

        // 허용된 축은 실제 값이 남는다.
        #expect(try await gated.clipboard.text() == "클립보드 내용")
        #expect(try await gated.screenshot.latestCapture()?.id == "cap-1")
        #expect(try await gated.workspace.savedWorkspaces().count == 2)

        // 미허용 축은 editionRestricted로 막힌다 — "구현체가 없다"가 아니라
        // "이 형상에서는 쓰지 않는다"가 정확한 사실이다.
        await #expect(throws: ProviderError.editionRestricted(capability: "selection", edition: .publicEdition)) {
            try await gated.selection.selectedText()
        }
        await #expect(throws: ProviderError.editionRestricted(capability: "repository", edition: .publicEdition)) {
            try await gated.repository.current()
        }
    }

    @Test("게이팅된 워크스페이스는 하위 조회 이름을 유지한다")
    func gatingPreservesSubCapabilityNames() async throws {
        // workspaceRead를 닫은 형상을 만든다. Public은 workspaceRead를 허용하므로
        // 매트릭스를 직접 좁혀야 이 경로를 관찰할 수 있다.
        let narrowed = EditionCapabilities(edition: .publicEdition, capabilities: [])
        let gated = narrowed.gated(ProviderFixture.fullyStubbed())

        await #expect(throws: ProviderError.editionRestricted(
            capability: "workspace.displayTopology", edition: .publicEdition
        )) {
            try await gated.workspace.displayTopology()
        }
    }

    @Test("Personal 게이팅은 아무것도 제거하지 않는다")
    func personalGatingPassesEverythingThrough() async throws {
        let full = ProviderFixture.fullyStubbed()
        let gated = EditionCapabilities.personalEdition.gated(full)

        #expect(try await gated.clipboard.text() == "클립보드 내용")
        #expect(try await gated.selection.selectedText() == "선택된 텍스트")
        #expect(try await gated.repository.current()?.branch == "feat/agent-interop")
        #expect(try await gated.workspace.displayTopology().displays.count == 2)
    }

    @Test("DateProvider는 어떤 Edition에서도 게이팅되지 않는다")
    func dateProviderIsNeverGated() {
        let full = ProviderFixture.fullyStubbed()
        #expect(EditionCapabilities.publicEdition.gated(full).date.now == ProviderFixture.referenceDate)
        #expect(EditionCapabilities.personalEdition.gated(full).date.now == ProviderFixture.referenceDate)
    }

    @Test("게이팅은 멱등이다 — 두 번 적용해도 결과가 같다")
    func gatingIsIdempotent() async throws {
        let full = ProviderFixture.fullyStubbed()
        let once = EditionCapabilities.publicEdition.gated(full)
        let twice = EditionCapabilities.publicEdition.gated(once)

        #expect(try await twice.clipboard.text() == "클립보드 내용")
        await #expect(throws: ProviderError.self) { try await twice.selection.selectedText() }
    }
}
