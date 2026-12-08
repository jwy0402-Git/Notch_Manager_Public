import Foundation

// MARK: - Task 2 · 토큰 메타데이터

/// 토큰을 사용자에게 보여줄 때의 묶음 단위.
///
/// # 왜 Provider 라벨과 따로 두는가
/// `PromptTokenSource`는 "값이 어디서 오는가"다. 그것은 진단의 언어다.
/// 사용자에게 토큰 목록을 보여줄 때 필요한 것은 "이게 무슨 종류인가"이며,
/// 두 축은 일치하지 않는다. `{annotations}`와 `{capture.path}`는 같은 Provider에서
/// 오지만 하나는 사용자가 쓴 지시문이고 하나는 파일 경로다.
///
/// 두 축을 하나로 합치면, 목록 UI를 고칠 때마다 진단 라벨이 흔들린다.
enum PromptTokenCategory: String, Sendable, CaseIterable, Codable {

    /// 사용자가 지금 다루고 있는 텍스트. 클립보드·선택 영역.
    case content
    /// 시각. 렌더 시점 자체가 값이다.
    case moment
    /// 코드의 위치. 리포지터리·브랜치·worktree.
    case repository
    /// 화면 캡처와 그 위의 주석.
    case capture
    /// 창 배치와 디스플레이.
    case workspace
    /// 사용자 정의 토큰.
    case custom

    /// Provider 라벨로부터의 기본 분류. 명시하지 않은 토큰에 쓴다.
    init(providerDependency: PromptTokenSource) {
        switch providerDependency {
        case .clipboard, .selection: self = .content
        case .date: self = .moment
        case .repository: self = .repository
        case .screenshot: self = .capture
        case .workspace: self = .workspace
        }
    }
}

// MARK: - Provider 축이 요구하는 능력

extension PromptTokenSource {

    /// 이 Provider 축을 열기 위해 필요한 능력의 **라벨**.
    ///
    /// # 왜 EditionCapability 타입이 아닌가
    /// 이 계층이 그 타입을 들면 판정을 흉내낼 수 있게 된다. `capabilities.supports(...)`를
    /// 한 줄 쓰는 순간 Edition 판정이 Provider Layer와 Prompt Layer 두 곳에 생기고,
    /// 두 곳이 어긋나면 어느 쪽이 진실인지 알 수 없다. 아키텍처 가드가 그 타입 이름을
    /// 이 계층에서 금지하는 이유가 이것이다.
    ///
    /// 그래서 라벨(문자열)만 든다. 라벨은 **광고에만** 쓴다 — 설정 UI의 "이 토큰은
    /// 화면 기록 권한이 필요합니다" 안내, 그리고 Task 3의 도구 목록 생성이다.
    /// 판정은 게이팅된 Provider가 던지는 오류로만 이뤄진다.
    ///
    /// 라벨이 실제 능력 이름과 어긋나지 않는지는 테스트가 지킨다
    /// (`PromptTokenDescriptorTests` — 모든 라벨이 실제 능력의 rawValue와 일치하는지 확인).
    var capabilityHint: String? {
        switch self {
        case .clipboard: return "clipboardRead"
        case .selection: return "selectionRead"
        case .screenshot: return "captureRead"
        case .repository: return "repositoryContext"
        case .workspace: return "workspaceRead"
        case .date: return nil   // 시각은 어떤 형상에서도 닫히지 않는다
        }
    }
}

// MARK: - PromptTokenDescriptor

/// 토큰 하나의 **값 생성을 제외한 모든 것.**
///
/// # 왜 토큰에서 메타데이터를 떼어내는가
/// `PromptToken`은 클로저를 들고 있어 `Equatable`도 `Hashable`도 될 수 없다.
/// 그래서 토큰 자체로는 비교할 수도, 정렬 키로 쓸 수도, 레지스트리의 내용을 해시해
/// 버전을 만들 수도 없다.
///
/// 메타데이터만 값 타입으로 분리하면 세 가지가 가능해진다.
/// 1. 레지스트리 내용에서 **결정적 버전**을 유도한다(`PromptTokenRegistry.version`).
///    `HandoffArtifact`가 그 값을 적어 두면 "그때의 토큰 집합과 같은가"를 물을 수 있다.
/// 2. 템플릿이 렌더 없이 "무엇이 필요한가"를 답한다. 필요한 Provider만 초기화하면
///    `{date}` 하나짜리 템플릿이 Accessibility 왕복을 유발하지 않는다.
/// 3. 설정 UI가 토큰 목록을 종류별로 묶어 보여준다.
///
/// # 무엇을 하지 않는가
/// 값을 만들지 않는다. 권한을 판정하지 않는다. 값을 캐시하지 않는다 —
/// `supportsCaching`은 **캐시해도 되는지에 대한 사실**이며, 캐시 자체는 소비 측의 일이다.
struct PromptTokenDescriptor: Equatable, Hashable, Sendable {

    /// 정규화된 토큰 이름. 소문자이며 중괄호를 포함하지 않는다.
    let tokenName: String

    /// 사람이 읽을 한 줄 설명. 설정 UI의 토큰 목록과 문서에 쓴다.
    let summary: String

    /// 값을 얻기 위해 호출해야 하는 Provider 축.
    let providerDependency: PromptTokenSource

    /// 이 토큰을 쓰기 위해 필요한 능력의 라벨. 어떤 형상에서도 열려 있으면 `nil`.
    let capabilityHint: String?

    /// 값을 **렌더 범위를 넘어** 재사용해도 되는가.
    ///
    /// # 무엇을 묻는 값인가
    /// 한 번의 렌더 안에서의 중복 제거는 이미 `PromptResolutionScope`가 한다.
    /// 이 값이 묻는 것은 그 다음 질문이다 — 조금 전 렌더에서 얻은 값을 지금 다시 써도
    /// 사용자가 손해를 보지 않는가.
    ///
    /// - `false`: 시각처럼 정의상 매번 달라지는 값, 또는 클립보드·창 배치처럼
    ///   외부에서 언제든 바뀌는데 **변경 통지가 없는** 값.
    /// - `true`: 캡처 한 장처럼 식별자가 같으면 내용도 같은 값, 또는 리포지터리 경로처럼
    ///   세션 동안 고정된 값.
    ///
    /// 기본값이 `false`인 이유: 틀렸을 때의 대가가 비대칭이다. 캐시하지 않아도 되는 것을
    /// 캐시하지 않으면 조회가 한 번 더 일어나는 것으로 끝나지만, 캐시해선 안 되는 것을
    /// 캐시하면 사용자는 **낡은 값이 든 프롬프트**를 받고 그 원인을 알 수 없다.
    let supportsCaching: Bool

    /// 사용자에게 보여줄 때의 분류.
    let category: PromptTokenCategory

    init(
        tokenName: String,
        summary: String,
        providerDependency: PromptTokenSource,
        capabilityHint: String? = nil,
        supportsCaching: Bool = false,
        category: PromptTokenCategory? = nil
    ) {
        self.tokenName = PromptTokenName.normalized(tokenName)
        self.summary = summary
        self.providerDependency = providerDependency
        self.capabilityHint = capabilityHint ?? providerDependency.capabilityHint
        self.supportsCaching = supportsCaching
        self.category = category ?? PromptTokenCategory(providerDependency: providerDependency)
    }

    /// 템플릿에서의 표기. `{clipboard}`
    var placeholder: String { "{\(tokenName)}" }

    /// 버전 계산에 쓰는 정규 표현.
    ///
    /// # 왜 summary를 포함하지 않는가
    /// 설명 문구를 다듬는 것은 토큰 집합의 변경이 아니다. 문구를 고쳤다고 기존
    /// 아티팩트가 전부 "다른 레지스트리에서 만들어졌다"고 표시되면, 그 표시는
    /// 곧 무시된다. 버전은 **의미가 바뀔 때만** 바뀌어야 신뢰받는다.
    var canonicalDescription: String {
        [
            tokenName,
            providerDependency.rawValue,
            category.rawValue,
            capabilityHint ?? "-",
            supportsCaching ? "cacheable" : "volatile"
        ].joined(separator: "|")
    }
}
