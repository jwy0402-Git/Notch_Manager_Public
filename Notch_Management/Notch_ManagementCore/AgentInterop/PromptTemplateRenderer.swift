import Foundation

// MARK: - Task 1 · 결측 정책

/// Provider가 값을 주지 못했을 때 무엇을 삽입할지 정한다.
///
/// # 왜 정책이 Renderer에 있는가
/// 같은 결측이 상황에 따라 다르게 처리되어야 한다.
///
/// - 에이전트에 보낼 최종 프롬프트: 비우는 편이 낫다. `[권한 없음]` 같은 문구가
///   프롬프트에 섞이면 에이전트가 그것을 지시로 읽는다.
/// - 사용자에게 보여주는 미리보기: 비우면 안 된다. 왜 비었는지 알려줘야 한다.
/// - 템플릿 저장 전 검증: 결측이면 저장을 막아야 한다.
///
/// 이 결정은 Provider의 사실이 아니라 **소비 맥락**의 결정이다. Provider가 정하면
/// 같은 값을 두 맥락에서 다르게 쓸 수 없고, 토큰이 정하면 토큰 수만큼 정책이 흩어진다.
struct PromptRenderPolicy: Sendable, Equatable {

    /// 결측 자리에 무엇을 넣을지.
    enum Fallback: Sendable, Equatable {

        /// 빈 문자열. 토큰이 있었다는 흔적도 남지 않는다.
        case blank

        /// 고정 문구. 사용자가 정한 대체 텍스트를 넣을 때 쓴다.
        case placeholder(String)

        /// `[clipboard: 권한 없음]` 처럼 토큰 이름과 사유를 남긴다.
        case diagnostic

        /// `{clipboard}` 를 그대로 남긴다. 오타를 삼키지 않기 위한 선택.
        case keepToken

        /// 렌더 전체를 실패시킨다. 결측을 허용할 수 없는 경로에서 쓴다.
        case fail
    }

    /// Provider가 `nil`을 돌려줬다 — 정상적 결측(빈 클립보드 등).
    var absent: Fallback
    /// 이 빌드에 구현체가 없다.
    var unavailable: Fallback
    /// OS 권한이 없다.
    var permissionDenied: Fallback
    /// Edition 정책이 닫았다.
    var editionRestricted: Fallback
    /// 요청이 성립하지 않는다.
    var invalidContext: Fallback
    /// 제한 시간 초과.
    var timeout: Fallback
    /// 그 밖의 실제 실패.
    var failed: Fallback
    /// 레지스트리에 없는 토큰.
    var unknownToken: Fallback

    init(
        absent: Fallback,
        unavailable: Fallback,
        permissionDenied: Fallback,
        editionRestricted: Fallback,
        invalidContext: Fallback,
        timeout: Fallback,
        failed: Fallback,
        unknownToken: Fallback
    ) {
        self.absent = absent
        self.unavailable = unavailable
        self.permissionDenied = permissionDenied
        self.editionRestricted = editionRestricted
        self.invalidContext = invalidContext
        self.timeout = timeout
        self.failed = failed
        self.unknownToken = unknownToken
    }

    /// 실패 분류에 대응하는 처리.
    func fallback(for kind: ProviderError.Kind) -> Fallback {
        switch kind {
        case .unavailable: return unavailable
        case .permissionDenied: return permissionDenied
        case .editionRestricted: return editionRestricted
        case .invalidContext: return invalidContext
        case .timeout: return timeout
        case .failed: return failed
        }
    }

    // MARK: 기본 정책들

    /// 프로덕션 기본값.
    ///
    /// 판단 기준은 **사용자가 그 결측에 대해 할 수 있는 일이 있는가**다.
    ///
    /// - 빈 클립보드·구현체 부재·Edition 제한 → 할 수 있는 일이 없다. 조용히 비운다.
    ///   특히 Edition 제한은 Public 빌드의 정상 동작이므로 문구를 남기면 소음이 된다.
    /// - 권한 없음·시간 초과·요청 오류·실패 → 사용자가 고칠 수 있거나, 최소한
    ///   알아야 한다. 사유를 남긴다. 조용히 비우면 "프롬프트가 왜 반쪽이지"로 끝난다.
    /// - 미지 토큰 → 토큰을 그대로 남긴다. 오타를 삼키면 사용자는 자기 템플릿이
    ///   왜 작동하지 않는지 영원히 모른다.
    static let `default` = PromptRenderPolicy(
        absent: .blank,
        unavailable: .blank,
        permissionDenied: .diagnostic,
        editionRestricted: .blank,
        invalidContext: .diagnostic,
        timeout: .diagnostic,
        failed: .diagnostic,
        unknownToken: .keepToken
    )

    /// 어떤 결측도 허용하지 않는다. 저장 전 검증이나 자동화 경로에서 쓴다.
    static let strict = PromptRenderPolicy(
        absent: .fail,
        unavailable: .fail,
        permissionDenied: .fail,
        editionRestricted: .fail,
        invalidContext: .fail,
        timeout: .fail,
        failed: .fail,
        unknownToken: .fail
    )

    /// 모든 결측에 사유를 남긴다. 사용자 미리보기·디버깅용.
    static let diagnostic = PromptRenderPolicy(
        absent: .diagnostic,
        unavailable: .diagnostic,
        permissionDenied: .diagnostic,
        editionRestricted: .diagnostic,
        invalidContext: .diagnostic,
        timeout: .diagnostic,
        failed: .diagnostic,
        unknownToken: .diagnostic
    )

    /// 모든 결측을 조용히 비운다. 에이전트에 그대로 보낼 최종 프롬프트용.
    static let blanking = PromptRenderPolicy(
        absent: .blank,
        unavailable: .blank,
        permissionDenied: .blank,
        editionRestricted: .blank,
        invalidContext: .blank,
        timeout: .blank,
        failed: .blank,
        unknownToken: .blank
    )
}

// MARK: - 진단

/// 토큰 하나가 어떻게 해석됐는지.
///
/// 렌더 결과 문자열만 보면 `""`이 "값이 비어 있었다"인지 "권한이 없었다"인지 알 수 없다.
/// 그 구별을 잃으면 사용자 문의에 답할 수 없다.
struct PromptTokenDiagnostic: Equatable, Sendable {

    enum Outcome: Equatable, Sendable {
        /// 값을 얻었다.
        case resolved
        /// Provider가 `nil`을 돌려줬다.
        case absent
        /// 조회가 실패했다.
        case providerFailure(ProviderError)
        /// 레지스트리에 없는 이름이다.
        case unknownToken
    }

    /// 정규화된 토큰 이름.
    let token: String
    let outcome: Outcome
    /// 실제로 삽입된 문자열.
    let substitution: String

    var isResolved: Bool { outcome == .resolved }
}

/// 렌더 결과.
struct PromptRenderResult: Equatable, Sendable {

    /// 최종 문자열.
    let text: String

    /// 토큰별 해석 기록. 등장 순서이며 토큰당 한 항목이다(중복 토큰은 한 번만).
    let diagnostics: [PromptTokenDiagnostic]

    init(text: String, diagnostics: [PromptTokenDiagnostic]) {
        self.text = text
        self.diagnostics = diagnostics
    }

    /// 모든 토큰이 값을 얻었는가.
    var isComplete: Bool {
        diagnostics.allSatisfy(\.isResolved)
    }

    /// 값을 얻지 못한 토큰 이름.
    var unresolvedTokens: [String] {
        diagnostics.filter { !$0.isResolved }.map(\.token)
    }

    /// 레지스트리에 없던 토큰 이름.
    var unknownTokens: [String] {
        diagnostics.filter { $0.outcome == .unknownToken }.map(\.token)
    }

    /// 발생한 Provider 실패. `(토큰, 오류)` 순서쌍.
    var failures: [(token: String, error: ProviderError)] {
        diagnostics.compactMap { diagnostic in
            guard case .providerFailure(let error) = diagnostic.outcome else { return nil }
            return (diagnostic.token, error)
        }
    }

    /// 로그 한 줄. 실패가 없으면 `nil`.
    var diagnosticDescription: String? {
        guard !isComplete else { return nil }
        let details = diagnostics.filter { !$0.isResolved }.map { diagnostic -> String in
            switch diagnostic.outcome {
            case .resolved: return diagnostic.token
            case .absent: return "\(diagnostic.token)=absent"
            case .unknownToken: return "\(diagnostic.token)=unknown"
            case .providerFailure(let error): return "\(diagnostic.token)=\(error.kind.rawValue)"
            }
        }
        return "[Prompt] unresolved: \(details.joined(separator: ", "))"
    }
}

// MARK: - 렌더 실패

/// `Fallback.fail` 정책이 선택됐을 때 던지는 오류.
enum PromptRenderError: Error, Equatable {

    /// Provider가 값을 주지 못했다(정상 결측이지만 정책이 허용하지 않았다).
    case tokenValueMissing(token: String)

    /// 조회가 실패했다.
    case tokenResolutionFailed(token: String, underlying: ProviderError)

    /// 레지스트리에 없는 토큰이다.
    case unknownToken(name: String)

    var diagnosticDescription: String {
        switch self {
        case .tokenValueMissing(let token):
            return "[Prompt] {\(token)} 값이 없다"
        case .tokenResolutionFailed(let token, let underlying):
            return "[Prompt] {\(token)} 해석 실패 — \(underlying.diagnosticDescription)"
        case .unknownToken(let name):
            return "[Prompt] {\(name)} 은(는) 등록되지 않은 토큰이다"
        }
    }
}

// MARK: - Renderer

/// AST + 컨텍스트 → 문자열.
///
/// # 왜 파서와 분리하는가
/// 두 단계의 수명이 다르다. 파싱 결과는 템플릿이 바뀔 때까지 유효하지만,
/// 렌더 결과는 클립보드가 바뀌는 순간 낡는다. 한 타입에 넣으면 캐시할 수 있는 것과
/// 캐시하면 안 되는 것이 같은 객체에 섞인다.
///
/// # 해석 순서와 횟수
/// - 토큰은 **등장 순서대로, 각각 한 번만** 해석된다(`AST.tokenNames`가 중복을 제거한다).
/// - 서로 다른 토큰이 같은 Provider를 공유하면 Provider 호출도 한 번이다
///   (`PromptResolutionScope`가 묶는다).
/// - 템플릿에 없는 토큰의 Provider는 **전혀 호출되지 않는다.** `{date}`만 있는
///   템플릿이 Accessibility 왕복을 유발하면 안 된다.
struct PromptTemplateRenderer: Sendable {

    /// 렌더러 동작 버전. `HandoffArtifact`가 이 값을 적어 둔다.
    static let version = PromptEngineVersion.renderer

    let registry: PromptTokenRegistry
    let policy: PromptRenderPolicy

    init(registry: PromptTokenRegistry = .standard, policy: PromptRenderPolicy = .default) {
        self.registry = registry
        self.policy = policy
    }

    /// 정책만 바꾼 렌더러. 같은 레지스트리를 두 맥락에서 쓸 때.
    func with(policy: PromptRenderPolicy) -> PromptTemplateRenderer {
        PromptTemplateRenderer(registry: registry, policy: policy)
    }

    /// 레지스트리만 바꾼 렌더러.
    ///
    /// `HandoffArtifact`가 자기 캡처에 묶인 토큰을 얹을 때 쓴다. 정책은 유지된다 —
    /// 오버레이를 얹는 것과 결측을 어떻게 다룰지는 별개의 결정이다.
    func with(registry: PromptTokenRegistry) -> PromptTemplateRenderer {
        PromptTemplateRenderer(registry: registry, policy: policy)
    }

    // MARK: 렌더

    func render(_ ast: PromptTemplateAST, in context: AgentContext) async throws -> PromptRenderResult {
        // 정적 템플릿은 Provider를 만들지도, 만지지도 않는다.
        guard !ast.isStatic else {
            return PromptRenderResult(text: ast.staticText, diagnostics: [])
        }

        let scope = PromptResolutionScope(context: context)
        var substitutions: [String: String] = [:]
        var diagnostics: [PromptTokenDiagnostic] = []

        for name in ast.tokenNames {
            let resolution = await resolve(named: name, in: scope)
            let substitution = try substitution(for: resolution, token: name)
            substitutions[name] = substitution
            diagnostics.append(
                PromptTokenDiagnostic(
                    token: name, outcome: resolution.outcome, substitution: substitution
                )
            )
        }

        return PromptRenderResult(
            text: ast.joined(substituting: substitutions),
            diagnostics: diagnostics
        )
    }

    /// 원본 문자열을 파싱해 바로 렌더한다. 캐시가 필요 없는 일회성 호출용.
    func render(_ source: String, in context: AgentContext) async throws -> PromptRenderResult {
        try await render(PromptTemplateParser.parse(source), in: context)
    }

    /// 컴파일 캐시를 거쳐 렌더한다. 같은 원본을 반복해서 렌더하는 경로용.
    ///
    /// **결과는 `render(_ source:in:)`과 동일하다.** 캐시는 파싱을 건너뛸 뿐이며
    /// 값 조회는 매번 새로 한다.
    func render(
        _ source: String,
        in context: AgentContext,
        cache: PromptTemplateCache
    ) async throws -> PromptRenderResult {
        try await render(cache.ast(for: source), in: context)
    }

    // MARK: 해석

    /// 토큰 한 개의 해석 결과. 공개 진단(`Outcome`)과 달리 **값을 품는다.**
    ///
    /// 값을 공개 타입에 넣으면 진단 로그에 클립보드 내용이 그대로 흘러들어간다.
    /// 내부에서만 값을 나르고, 밖으로는 분류만 내보낸다.
    private enum Resolution {
        case value(String)
        case absent
        case unknownToken
        case failure(ProviderError)

        var outcome: PromptTokenDiagnostic.Outcome {
            switch self {
            case .value: return .resolved
            case .absent: return .absent
            case .unknownToken: return .unknownToken
            case .failure(let error): return .providerFailure(error)
            }
        }
    }

    /// 토큰 하나를 해석한다. 이 함수는 던지지 않는다 — 던질지는 정책이 정한다.
    private func resolve(
        named name: String,
        in scope: PromptResolutionScope
    ) async -> Resolution {
        guard let token = registry.token(named: name) else {
            return .unknownToken
        }
        do {
            guard let value = try await token.resolve(scope) else { return .absent }
            return .value(value)
        } catch let error as ProviderError {
            return .failure(error)
        } catch is CancellationError {
            // 취소를 결측으로 흡수하면 취소가 무시된 것처럼 보인다. 실패로 분류한다.
            return .failure(.timeout(capability: token.source.rawValue, seconds: 0))
        } catch {
            return .failure(
                .failed(capability: token.source.rawValue, detail: String(describing: error))
            )
        }
    }

    /// 결측 자리에 넣을 문자열. `.fail` 정책이면 던진다.
    private func substitution(for resolution: Resolution, token: String) throws -> String {
        if case .value(let value) = resolution { return value }

        switch fallback(for: resolution) {
        case .blank:
            return ""
        case .placeholder(let text):
            return text
        case .diagnostic:
            return "[\(token): \(Self.reason(for: resolution))]"
        case .keepToken:
            return "{\(token)}"
        case .fail:
            throw Self.error(for: resolution, token: token)
        }
    }

    private func fallback(for resolution: Resolution) -> PromptRenderPolicy.Fallback {
        switch resolution {
        case .value: return .blank   // 쓰이지 않는다. 값이 이미 있다.
        case .absent: return policy.absent
        case .unknownToken: return policy.unknownToken
        case .failure(let error): return policy.fallback(for: error.kind)
        }
    }

    private static func reason(for resolution: Resolution) -> String {
        switch resolution {
        case .value: return ""
        case .absent: return "값 없음"
        case .unknownToken: return "알 수 없는 토큰"
        case .failure(let error): return error.userFacingReason
        }
    }

    private static func error(for resolution: Resolution, token: String) -> PromptRenderError {
        switch resolution {
        case .value, .absent:
            return .tokenValueMissing(token: token)
        case .unknownToken:
            return .unknownToken(name: token)
        case .failure(let error):
            return .tokenResolutionFailed(token: token, underlying: error)
        }
    }
}
