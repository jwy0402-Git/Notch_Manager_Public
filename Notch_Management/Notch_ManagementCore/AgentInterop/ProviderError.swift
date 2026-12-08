import Foundation

// MARK: - Phase 5 · Provider 실패 분류

/// Provider 조회가 실패하는 방식.
///
/// # 왜 하나의 `failed`로 끝내지 않는가
/// 소비 측(특히 `PromptTemplateRenderer`)은 실패를 **다르게 처리해야 한다.**
///
/// - 이 빌드에 구현체가 없다 → 조용히 비우는 것이 맞다. 사용자가 할 수 있는 일이 없다.
/// - 권한이 없다 → 사용자가 시스템 설정에서 고칠 수 있다. 조용히 비우면 왜 프롬프트가
///   비었는지 알 길이 없다.
/// - Edition 정책상 막혔다 → 기능이 존재하지만 이 형상에서 의도적으로 닫혀 있다.
///   권한 문제로 오인하면 사용자를 설정 화면으로 잘못 보낸다.
/// - 요청 자체가 성립하지 않는다(없는 캡처 ID 등) → 호출자의 실수다. 삼키면 디버깅이 불가능하다.
/// - 시간 내에 응답이 없다 → 재시도가 의미 있을 수 있는 유일한 경우다.
///
/// 한 케이스로 뭉치면 이 다섯 갈래가 모두 "값이 비었다"로 붕괴하고, 그 붕괴는
/// 렌더 결과만 봐서는 되돌릴 수 없다. 그래서 실패를 **분류로** 남긴다.
///
/// # 규약
/// - 조회 성공 + 내용 없음은 오류가 아니다. `nil`로 표현한다(빈 클립보드는 정상 상태다).
/// - 어떤 Provider도 사용자에게 대화상자를 띄우지 않는다. 권한 **요청**은 UI 계층의 책임이고,
///   Provider는 권한 **부재**를 오류로 보고할 뿐이다.
enum ProviderError: Error, Equatable {

    /// 이 플랫폼/빌드에 구현체 자체가 없다. Null Object가 던지는 기본 오류다.
    /// (예: Platform Layer가 아직 `RepositoryProvider`를 주입하지 않았다)
    case unavailable(capability: String)

    /// 구현체는 있지만 OS 권한이 없다. AGENTS.md 규칙상 크래시 대신 이 오류로 환원한다.
    /// 사용자 행동으로 해소될 수 있는 **유일한 영구 실패**다.
    case permissionDenied(capability: String)

    /// Edition 정책이 막았다. 구현체 부재(`unavailable`)와 구별되어야 한다.
    ///
    /// `unavailable`은 "만들 수 없었다", 이것은 "만들 수 있지만 이 형상에서는 쓰지 않는다"다.
    /// 후자는 Public 빌드의 **정상 동작**이므로 진단 로그에서 소음으로 취급해도 된다.
    case editionRestricted(capability: String, edition: Edition)

    /// 요청이 성립하지 않는다. 존재하지 않는 캡처 ID, 범위를 벗어난 인덱스 등.
    /// 호출자의 버그이므로 결측으로 삼키지 않는다.
    case invalidContext(capability: String, reason: String)

    /// 제한 시간 안에 응답이 없었다. Accessibility 왕복이나 외부 프로세스에서 발생한다.
    /// 재시도가 의미를 가질 수 있는 유일한 분류다.
    case timeout(capability: String, seconds: Double)

    /// 위 어디에도 속하지 않는 실제 실패(디스크 오류 등).
    ///
    /// 새 실패 유형이 반복해서 이 케이스로 들어오면 그때 분류를 하나 늘린다.
    /// 이 케이스를 없애면 구현체가 실패를 결측으로 위장하게 되므로 남겨 둔다.
    case failed(capability: String, detail: String)

    // MARK: 분류 키

    /// 연관값을 벗겨낸 분류. 정책 표의 키로 쓴다.
    ///
    /// 정책을 `switch`로 직접 쓰면 연관값 바인딩이 정책 정의마다 반복된다.
    /// 분류만 필요한 자리에서는 이 키를 쓴다.
    enum Kind: String, CaseIterable, Sendable, Codable {
        case unavailable
        case permissionDenied
        case editionRestricted
        case invalidContext
        case timeout
        case failed
    }

    var kind: Kind {
        switch self {
        case .unavailable: return .unavailable
        case .permissionDenied: return .permissionDenied
        case .editionRestricted: return .editionRestricted
        case .invalidContext: return .invalidContext
        case .timeout: return .timeout
        case .failed: return .failed
        }
    }

    /// 실패한 capability 이름. 분류와 무관하게 항상 존재한다.
    var capability: String {
        switch self {
        case .unavailable(let capability),
             .permissionDenied(let capability),
             .editionRestricted(let capability, _),
             .invalidContext(let capability, _),
             .timeout(let capability, _),
             .failed(let capability, _):
            return capability
        }
    }

    /// 같은 분류를 유지하면서 capability 이름만 바꾼 오류.
    ///
    /// 한 Provider가 여러 하위 조회를 갖는 경우(`workspace` → `workspace.displayTopology`)
    /// 분류는 같고 이름만 좁혀야 한다. 케이스별로 다시 만들면 분류가 어긋난다.
    func withCapability(_ capability: String) -> ProviderError {
        switch self {
        case .unavailable:
            return .unavailable(capability: capability)
        case .permissionDenied:
            return .permissionDenied(capability: capability)
        case .editionRestricted(_, let edition):
            return .editionRestricted(capability: capability, edition: edition)
        case .invalidContext(_, let reason):
            return .invalidContext(capability: capability, reason: reason)
        case .timeout(_, let seconds):
            return .timeout(capability: capability, seconds: seconds)
        case .failed(_, let detail):
            return .failed(capability: capability, detail: detail)
        }
    }

    // MARK: 성질

    /// 이 빌드에서 구조적으로 불가능한가.
    ///
    /// `true`면 재시도도, 사용자 행동도 상황을 바꾸지 못한다. 소비 측은 기능을 숨기거나
    /// 값을 비우는 쪽으로 가야 한다.
    var isPermanentInThisBuild: Bool {
        switch self {
        case .unavailable, .editionRestricted: return true
        case .permissionDenied, .invalidContext, .timeout, .failed: return false
        }
    }

    /// 사용자가 시스템 설정에서 해소할 수 있는가.
    var isResolvableByUser: Bool {
        kind == .permissionDenied
    }

    /// 재시도가 의미를 가질 수 있는가.
    var isRetryable: Bool {
        kind == .timeout
    }

    // MARK: 문구

    /// 진단 로그에 쓸 짧은 설명. `[Provider]` 접두사로 서브시스템을 식별한다.
    var diagnosticDescription: String {
        switch self {
        case .unavailable(let capability):
            return "[Provider] \(capability) unavailable in this build"
        case .permissionDenied(let capability):
            return "[Provider] \(capability) permission denied"
        case .editionRestricted(let capability, let edition):
            return "[Provider] \(capability) restricted in \(edition.rawValue) edition"
        case .invalidContext(let capability, let reason):
            return "[Provider] \(capability) invalid context: \(reason)"
        case .timeout(let capability, let seconds):
            return "[Provider] \(capability) timed out after \(seconds)s"
        case .failed(let capability, let detail):
            return "[Provider] \(capability) failed: \(detail)"
        }
    }

    /// 사용자에게 보여도 되는 짧은 사유.
    ///
    /// 경로·detail 문자열 같은 내부 정보를 담지 않는다. 프롬프트 안에 자리표시자로
    /// 삽입될 수 있으므로(→ `PromptRenderPolicy.Fallback.diagnostic`) 짧게 유지한다.
    var userFacingReason: String {
        switch self {
        case .unavailable:
            return "사용 불가"
        case .permissionDenied:
            return "권한 없음"
        case .editionRestricted:
            return "이 버전에서 제한됨"
        case .invalidContext:
            return "대상 없음"
        case .timeout:
            return "시간 초과"
        case .failed:
            return "조회 실패"
        }
    }
}
