import Foundation

// MARK: - Task 2 · 진단 심각도

/// 진단의 심각도.
///
/// # 왜 문자열 한 줄로 끝내지 않는가
/// 기존 진단은 `"[Prompt] unresolved: clipboard=absent, selection=permissionDenied"`
/// 한 줄이었다. 이 줄에는 두 가지가 섞여 있다 — **정상 동작**(빈 클립보드)과
/// **사용자가 조치해야 하는 일**(권한 없음)이다.
///
/// 섞여 있으면 소비 측이 셋 중 하나를 하게 된다.
/// 1. 전부 무시한다 → 권한 문제를 사용자가 영원히 모른다.
/// 2. 전부 보여준다 → 빈 클립보드마다 경고가 뜨고, 사용자는 곧 전부 무시한다.
/// 3. 문자열을 파싱해 분류한다 → 문구를 다듬으면 분류가 깨진다.
///
/// 심각도를 값으로 만들면 소비 측이 **한 줄로 걸러낼 수 있다.**
/// 노치 배너는 `.warning` 이상만, 로그는 전부, 저장 전 검증은 `.error`만 본다.
///
/// # 왜 Comparable인가
/// "가장 심각한 것 하나"가 UI가 실제로 묻는 질문이다. `max()`가 되지 않으면
/// 호출 지점마다 우선순위 표를 손으로 쓴다.
enum PromptDiagnosticSeverity: String, Comparable, CaseIterable, Codable, Sendable {

    /// 기록해 둘 사실. 사용자에게 보여줄 이유는 없다.
    /// 빈 클립보드, Public 형상에서 닫힌 축, 값을 정상적으로 얻은 토큰.
    case info

    /// 프롬프트는 나갔지만 사용자가 알아야 한다. 대개 사용자가 고칠 수 있다.
    /// 권한 없음, 시간 초과, 오타로 보이는 미지 토큰.
    case warning

    /// 요청 자체가 성립하지 않았다. 코드나 설정이 잘못됐다는 신호다.
    case error

    private var rank: Int {
        switch self {
        case .info: return 0
        case .warning: return 1
        case .error: return 2
        }
    }

    static func < (lhs: PromptDiagnosticSeverity, rhs: PromptDiagnosticSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

// MARK: - 진단 코드

/// 진단의 기계 판독용 식별자.
///
/// # 왜 메시지와 따로 두는가
/// 메시지는 사용자에게 보여주는 문장이므로 다듬어진다. 번역될 수도 있다.
/// 로그 검색과 테스트가 문장에 의존하면, 문구를 고치는 순간 둘 다 깨진다.
/// 코드는 고정하고 문장은 자유롭게 둔다.
enum PromptDiagnosticCode: String, CaseIterable, Codable, Sendable {

    /// 값을 얻었다.
    case tokenResolved = "prompt.token.resolved"
    /// Provider가 `nil`을 돌려줬다 — 정상적 결측.
    case tokenAbsent = "prompt.token.absent"
    /// 레지스트리에 없는 이름이다.
    case unknownToken = "prompt.token.unknown"

    /// 이 빌드에 구현체가 없다.
    case providerUnavailable = "prompt.provider.unavailable"
    /// OS 권한이 없다.
    case permissionDenied = "prompt.provider.permissionDenied"
    /// Edition 정책이 닫았다.
    case editionRestricted = "prompt.provider.editionRestricted"
    /// 요청이 성립하지 않는다.
    case invalidContext = "prompt.provider.invalidContext"
    /// 제한 시간 초과.
    case timeout = "prompt.provider.timeout"
    /// 그 밖의 실제 실패.
    case providerFailed = "prompt.provider.failed"

    /// 토큰이 하나도 없는 템플릿이다.
    case emptyTemplate = "prompt.template.empty"

    /// 조회 실패 분류에 대응하는 코드.
    init(providerErrorKind kind: ProviderError.Kind) {
        switch kind {
        case .unavailable: self = .providerUnavailable
        case .permissionDenied: self = .permissionDenied
        case .editionRestricted: self = .editionRestricted
        case .invalidContext: self = .invalidContext
        case .timeout: self = .timeout
        case .failed: self = .providerFailed
        }
    }

    /// 이 코드의 심각도.
    ///
    /// 판단 기준은 기존 결측 정책과 같다 — **사용자가 그것에 대해 할 수 있는 일이
    /// 있는가.** 정책과 심각도가 다른 기준을 쓰면, 조용히 비워진 결측에 경고가 뜨거나
    /// 반대로 문구가 삽입된 결측이 로그에 안 남는 일이 생긴다.
    var severity: PromptDiagnosticSeverity {
        switch self {
        case .tokenResolved, .tokenAbsent, .emptyTemplate:
            // 정상 동작이다. 빈 클립보드는 사건이 아니다.
            return .info
        case .providerUnavailable, .editionRestricted:
            // 이 빌드/형상의 정상 동작이다. 사용자가 할 수 있는 일이 없다.
            return .info
        case .unknownToken:
            // 오타일 가능성이 압도적이다. 프롬프트는 나가지만 알려야 한다.
            return .warning
        case .permissionDenied, .timeout:
            // 사용자가 고칠 수 있거나, 다시 시도하면 될 수 있다.
            return .warning
        case .invalidContext, .providerFailed:
            // 요청이 성립하지 않았다. 사용자의 문제가 아닐 가능성이 높다.
            return .error
        }
    }
}

// MARK: - PromptDiagnostic

/// 심각도를 가진 진단 한 건.
///
/// # 왜 값을 담지 않는가
/// 진단은 로그와 UI로 흘러간다. 여기에 토큰의 **값**을 담으면 클립보드 내용이
/// 로그 파일에 남는다. 사용자가 지운 줄 아는 텍스트가 디스크에 남는 경로를
/// 만들지 않는다. 담는 것은 분류와 이름뿐이다.
struct PromptDiagnostic: Equatable, Sendable {

    /// 기계 판독용 식별자.
    let code: PromptDiagnosticCode

    /// 심각도. 코드에서 유도되므로 둘이 어긋날 수 없다.
    let severity: PromptDiagnosticSeverity

    /// 사람이 읽을 한 문장. **값을 포함하지 않는다.**
    let message: String

    /// 관련 토큰 이름. 템플릿 전체에 대한 진단이면 `nil`.
    let token: String?

    init(code: PromptDiagnosticCode, message: String, token: String? = nil) {
        self.code = code
        self.severity = code.severity
        self.message = message
        self.token = token
    }

    /// 로그 한 줄. `[Prompt] warning prompt.provider.permissionDenied {selection} 권한이 없다`
    var diagnosticDescription: String {
        let subject = token.map { " {\($0)}" } ?? ""
        return "[Prompt] \(severity.rawValue) \(code.rawValue)\(subject) \(message)"
    }
}

// MARK: - 토큰 진단 → 심각도 있는 진단

extension PromptTokenDiagnostic {

    /// 이 결과의 코드.
    var code: PromptDiagnosticCode {
        switch outcome {
        case .resolved: return .tokenResolved
        case .absent: return .tokenAbsent
        case .unknownToken: return .unknownToken
        case .providerFailure(let error): return PromptDiagnosticCode(providerErrorKind: error.kind)
        }
    }

    /// 이 결과의 심각도.
    var severity: PromptDiagnosticSeverity { code.severity }

    /// 심각도를 가진 진단으로 승격한다.
    ///
    /// 메시지에 삽입된 문자열(`substitution`)을 넣지 않는다 — 그것이 곧 값이다.
    var record: PromptDiagnostic {
        PromptDiagnostic(code: code, message: Self.message(for: outcome), token: token)
    }

    private static func message(for outcome: Outcome) -> String {
        switch outcome {
        case .resolved:
            return "값을 얻었다"
        case .absent:
            return "값이 없다"
        case .unknownToken:
            return "등록되지 않은 토큰이다"
        case .providerFailure(let error):
            return error.userFacingReason
        }
    }
}

// MARK: - 렌더 결과 조회

extension PromptRenderResult {

    /// 심각도를 가진 진단 목록. 토큰 등장 순서를 유지한다.
    ///
    /// 기존 `diagnostics`를 대체하지 않는다. 그쪽은 삽입된 문자열까지 들고 있는
    /// 상세 기록이고, 이쪽은 밖으로 내보낼 수 있는 요약이다.
    var records: [PromptDiagnostic] {
        diagnostics.map(\.record)
    }

    /// 특정 심각도 이상만.
    func records(atLeast severity: PromptDiagnosticSeverity) -> [PromptDiagnostic] {
        records.filter { $0.severity >= severity }
    }

    /// 가장 심각한 등급. 토큰이 없었다면 `nil`.
    var highestSeverity: PromptDiagnosticSeverity? {
        records.map(\.severity).max()
    }

    /// `.error`가 하나라도 있는가.
    var hasErrors: Bool {
        records.contains { $0.severity == .error }
    }

    /// 사용자에게 보여줄 만한 것이 있는가.
    var hasUserVisibleIssues: Bool {
        records.contains { $0.severity >= .warning }
    }

    /// 심각도별 개수. 로그 요약과 테스트용.
    var severityCounts: [PromptDiagnosticSeverity: Int] {
        records.reduce(into: [:]) { counts, record in
            counts[record.severity, default: 0] += 1
        }
    }

    /// 경고 이상만 모은 로그. 보여줄 것이 없으면 `nil`.
    ///
    /// `.info`를 뺀 이유: 빈 클립보드마다 한 줄이 남으면 로그가 정상 동작으로 가득 찬다.
    var severitySummary: String? {
        let notable = records(atLeast: .warning)
        guard !notable.isEmpty else { return nil }
        return notable.map(\.diagnosticDescription).joined(separator: "\n")
    }
}

// MARK: - 렌더 없는 정적 진단

extension PromptTemplate {

    /// Provider를 만지지 않고 낼 수 있는 진단.
    ///
    /// # 왜 필요한가
    /// 설정 화면에서 템플릿을 저장할 때 오타를 잡아야 한다. 그 시점에 클립보드를 읽거나
    /// 권한을 물을 이유는 없다. `unknownTokens(in:)`이 이미 이름 목록을 주지만,
    /// 소비 측은 그것을 다시 문장으로 바꿔야 했다. 문장 만들기가 호출 지점마다
    /// 흩어지면 같은 오류가 화면마다 다르게 표현된다.
    func staticDiagnostics(in registry: PromptTokenRegistry = .standard) -> [PromptDiagnostic] {
        var records: [PromptDiagnostic] = []
        if isStatic {
            records.append(
                PromptDiagnostic(code: .emptyTemplate, message: "토큰이 없는 고정 문구다")
            )
        }
        for name in unknownTokens(in: registry) {
            records.append(
                PromptDiagnostic(
                    code: .unknownToken, message: "등록되지 않은 토큰이다", token: name
                )
            )
        }
        return records
    }
}
