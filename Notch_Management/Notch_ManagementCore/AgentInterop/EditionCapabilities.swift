import Foundation

// MARK: - Phase 5 · Edition Capability

/// Public / Personal Edition이 각각 무엇을 할 수 있는지를 **데이터로** 선언한다.
///
/// # 왜 필요한가
/// AGENTS.md는 두 Edition을 개념으로 규정하지만, 코드에는 그 경계가 존재하지 않는다.
/// 지금 상태에서 Personal 전용 기능(외부 CLI spawn 등)을 추가하면 `#if`가
/// 호출 지점마다 흩어지고, "이 기능이 Public에서 되는가"를 물을 지점이 사라진다.
///
/// 그래서 경계를 한 곳에 모으고, **왜 Public에서 안 되는지**를 capability 자체가
/// 설명하게 만든다. 나중에 "이건 왜 빠졌지"를 코드에서 답할 수 있어야 한다.
///
/// # 현재 빌드에 대한 정직한 기록
/// `Notch_Management.entitlements`는 `com.apple.security.app-sandbox = false`이고
/// 주석은 "직배포 유틸리티 앱 — 시스템 제어 기능과 양립 불가"라고 적혀 있다.
/// 즉 **현재 배포 형태는 Personal Edition에 해당**하며, Public Edition은 아직
/// 빌드 산출물이 아니라 목표 형상이다. 이 타입은 그 목표를 코드에 고정해두어
/// Personal 전용 코드가 Public 경로로 새어들지 않게 하는 역할을 한다.

// MARK: - Edition

enum Edition: String, CaseIterable, Codable, Sendable {
    /// App Store 배포를 목표로 하는 축소 형상. App Sandbox 안에서 동작해야 한다.
    case publicEdition = "public"
    /// 직배포 형상. 샌드박스 밖에서 동작하며 시스템 제어와 외부 CLI 연동을 허용한다.
    case personalEdition = "personal"
}

// MARK: - EditionCapability

/// Agent Interop 계층이 요구할 수 있는 능력의 최소 단위.
///
/// Provider·Tool·Token은 자기가 필요한 capability를 선언하고, Edition은 그것을
/// 허용하거나 거부한다. 능력의 목록이 한 곳에 있어야 새 도구를 추가할 때
/// "Public에서도 되는가"를 빠뜨리지 않는다.
enum EditionCapability: String, CaseIterable, Codable, Sendable {

    /// 클립보드 텍스트 읽기.
    case clipboardRead
    /// 최전면 앱의 선택 텍스트 읽기.
    case selectionRead
    /// 이미 저장된 캡처 아티팩트 조회.
    case captureRead
    /// 새 화면 캡처 수행.
    case screenCapture
    /// 리포지터리/브랜치/worktree 컨텍스트 조회.
    case repositoryContext
    /// 워크스페이스·스냅샷·디스플레이 상태 읽기.
    case workspaceRead
    /// 워크스페이스 스냅샷 저장(파일 쓰기).
    case workspaceWrite
    /// 에이전트 산출물(Handoff 아티팩트) 조회.
    case handoffRead
    /// 에이전트 산출물(Handoff 아티팩트) 저장.
    ///
    /// `workspaceWrite`와 나눈 이유: 쓰는 대상이 다르다. 워크스페이스 쓰기는
    /// 사용자가 만든 스냅샷을 고치고, 이쪽은 에이전트가 만든 산출물을 전용
    /// 디렉터리에 새로 쌓는다. 하나로 묶으면 "에이전트에게 산출물 저장만
    /// 허용하고 스냅샷은 못 건드리게" 하는 형상을 표현할 수 없다.
    case handoffWrite
    /// 다른 앱 실행/활성화.
    case appLaunching
    /// Accessibility로 다른 앱의 창 위치·크기 변경.
    case windowPositioning
    /// 로컬 MCP 서버 개설.
    case mcpServer
    /// 외부 Agent CLI 프로세스 실행.
    case agentCLI
    /// 사용자에게 알림 전달(노치/아바타).
    case userNotification

    /// App Sandbox 안에서 동작 가능한가.
    ///
    /// 이 판정이 Public Edition 매트릭스의 **유일한 근거**다. 별도 목록을 손으로
    /// 관리하면 두 목록이 갈라진다.
    var isSandboxCompatible: Bool {
        sandboxConstraint == nil
    }

    /// 샌드박스에서 불가능한 이유. 가능하면 `nil`.
    ///
    /// 문자열을 남기는 이유: 몇 달 뒤 "Public에서 왜 선택 텍스트가 안 되나"를
    /// 물을 때, 답이 코드 안에 있어야 한다.
    var sandboxConstraint: String? {
        switch self {
        case .clipboardRead, .captureRead, .workspaceRead, .workspaceWrite,
             .handoffRead, .handoffWrite, .userNotification:
            // 자기 컨테이너 안의 파일 IO와 클립보드 읽기는 샌드박스에서 허용된다.
            // Handoff 아티팩트도 앱 전용 디렉터리에만 쌓이므로 여기 속한다.
            return nil
        case .screenCapture:
            // ScreenCaptureKit은 사용자 동의(TCC) 기반이며 샌드박스와 양립한다.
            return nil
        case .appLaunching:
            // NSWorkspace로 다른 앱을 여는 것은 샌드박스에서 허용된다.
            return nil
        case .mcpServer:
            // com.apple.security.network.server 엔타이틀먼트로 루프백 서버 개설 가능.
            return nil
        case .selectionRead:
            return "다른 앱의 Accessibility 트리 읽기는 샌드박스에서 차단된다"
        case .windowPositioning:
            return "Accessibility로 다른 앱의 창을 조작하는 것은 샌드박스에서 차단된다"
        case .repositoryContext:
            return "임의 경로의 git 메타데이터 접근은 샌드박스 컨테이너를 벗어난다"
        case .agentCLI:
            return "임의 외부 실행 파일 spawn은 샌드박스에서 차단된다"
        }
    }
}

// MARK: - EditionCapabilities

/// 한 Edition이 허용하는 capability 집합.
struct EditionCapabilities: Sendable, Equatable {

    let edition: Edition
    let capabilities: Set<EditionCapability>

    init(edition: Edition, capabilities: Set<EditionCapability>) {
        self.edition = edition
        self.capabilities = capabilities
    }

    func supports(_ capability: EditionCapability) -> Bool {
        capabilities.contains(capability)
    }

    /// 지원하지 않으면 `ProviderError.editionRestricted`를 던진다.
    /// 호출 지점에서 `guard supports(...)` 를 반복하지 않기 위한 편의.
    ///
    /// `unavailable`이 아닌 이유: 구현체는 존재하고 Edition 정책이 닫은 것이다.
    /// 두 사실을 같은 오류로 보고하면 소비 측이 "권한을 요청해보라"는 잘못된 안내를 하게 된다.
    func require(_ capability: EditionCapability) throws {
        guard supports(capability) else {
            throw ProviderError.editionRestricted(capability: capability.rawValue, edition: edition)
        }
    }

    // MARK: 두 형상

    /// Public Edition — 샌드박스 호환 capability만.
    ///
    /// 손으로 열거하지 않고 `isSandboxCompatible`에서 유도한다. 그래야
    /// capability를 새로 추가할 때 샌드박스 판정을 반드시 적게 된다.
    static let publicEdition = EditionCapabilities(
        edition: .publicEdition,
        capabilities: Set(EditionCapability.allCases.filter(\.isSandboxCompatible))
    )

    /// Personal Edition — 전부 허용.
    static let personalEdition = EditionCapabilities(
        edition: .personalEdition,
        capabilities: Set(EditionCapability.allCases)
    )

    /// 이 빌드의 형상.
    ///
    /// `PERSONAL_EDITION` 컴파일 조건이 유일한 판정 근거다. 런타임 환경 변수나
    /// 사용자 설정으로 바꿀 수 없게 한 이유는, Personal 전용 코드가 Public 바이너리에
    /// **애초에 링크되지 않아야** 하기 때문이다. 런타임 스위치는 코드를 남긴다.
    static var current: EditionCapabilities {
        #if PERSONAL_EDITION
        return .personalEdition
        #else
        return .publicEdition
        #endif
    }
}

// MARK: - Provider 게이팅

extension EditionCapabilities {

    /// 이 Edition에서 허용되지 않는 Provider를 Null Object로 강제 교체한다.
    ///
    /// # 왜 여기서 하는가
    /// Platform Layer는 "만들 수 있는 것"을 만든다. 무엇을 **써도 되는지**는
    /// Edition의 판단이다. 두 관심사를 한 곳에서 처리하면 Platform 코드에
    /// `#if PERSONAL_EDITION`이 번져 나간다.
    ///
    /// 게이팅을 이 한 지점에 모으면, 새 Provider가 늘어날 때 빠뜨릴 곳이 하나뿐이다.
    /// `DateProvider`는 어떤 Edition에서도 제한되지 않으므로 항상 통과한다.
    ///
    /// # 왜 Edition 분기가 이 함수 안에서 끝나는가
    /// 상위 계층(PromptTemplate·ToolRegistry)은 Edition을 묻지 않는다. 게이팅된
    /// Provider가 `editionRestricted`를 던지는 것으로 정책이 이미 전달되기 때문이다.
    /// 상위 계층이 다시 `supports(...)`를 부르면 판정이 두 곳으로 갈라지고,
    /// 두 곳이 어긋나는 순간 어느 쪽이 진실인지 알 수 없게 된다.
    func gated(_ providers: ContextProviders) -> ContextProviders {
        ContextProviders(
            clipboard: supports(.clipboardRead)
                ? providers.clipboard
                : UnavailableClipboardProvider.restricted(by: edition),
            selection: supports(.selectionRead)
                ? providers.selection
                : UnavailableSelectionProvider.restricted(by: edition),
            screenshot: supports(.captureRead)
                ? providers.screenshot
                : UnavailableScreenshotProvider.restricted(by: edition),
            date: providers.date,
            repository: supports(.repositoryContext)
                ? providers.repository
                : UnavailableRepositoryProvider.restricted(by: edition),
            workspace: supports(.workspaceRead)
                ? providers.workspace
                : UnavailableWorkspaceProvider.restricted(by: edition)
        )
    }
}
