import Foundation

// MARK: - Phase 5 · 시스템 시각 Provider

/// 실제 시스템 시각을 돌려주는 유일한 구현체.
///
/// # 왜 이것만 Core에 두는가
/// `Date()`는 권한도, UI 프로세스도, 외부 프로세스도 요구하지 않는다.
/// 호스트 프리 테스트 타깃에서 그대로 동작하므로 Platform Layer로 밀어낼 이유가 없다.
///
/// 대신 **`AgentInterop/` 안에서 `Date()`를 직접 부르는 것은 이 파일에서만 허용**한다.
/// `AgentInteropArchitectureGuardTests`가 그 규약을 소스 수준에서 강제한다.
/// 다른 곳에서 `Date()`를 부르면 그 코드는 시간에 대해 테스트할 수 없게 된다.
struct SystemDateProvider: DateProvider {
    var now: Date { Date() }
}

/// 고정된 시각을 돌려주는 Provider.
///
/// 테스트 전용이 아니라 Core에 둔다. 프리뷰·드라이런·프롬프트 미리보기처럼
/// "시간을 멈춰야 하는" 프로덕션 경로가 이후 Task에서 생긴다.
struct FixedDateProvider: DateProvider {
    let now: Date

    init(_ now: Date) {
        self.now = now
    }
}
