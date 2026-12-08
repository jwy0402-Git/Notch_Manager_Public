import Foundation

// MARK: - Task 1 · 프롬프트 시각 표기

/// `{date}` · `{time}` · `{datetime}` · `{timestamp}` 의 문자열 형태를 정한다.
///
/// # 왜 DateFormatter를 쓰지 않는가
/// `DateFormatter`는 로케일에 따라 결과가 바뀐다. 같은 템플릿이 사용자 A에게는
/// `2026. 7. 31.`, B에게는 `7/31/26`으로 렌더된다. 프롬프트는 **에이전트가 파싱하는
/// 문자열**이므로 표기가 흔들리면 하위 도구가 흔들린다.
/// `en_US_POSIX`로 고정하는 우회도 가능하지만, 그렇게까지 하면 `DateFormatter`를 쓸 이유가 없다.
///
/// 대신 `Calendar`로 성분을 뽑아 직접 조립한다. 로케일이 개입할 여지가 없고,
/// 시간대만 주면 결과가 완전히 결정된다.
///
/// # 왜 시간대를 값으로 받는가
/// 프로덕션은 사용자의 현재 시간대를 써야 한다(`.localTime`). 테스트는 실행 기계의
/// 시간대에 결과가 좌우되면 안 된다(`.utc`). 둘을 코드 분기로 나누면 테스트가 검증하는
/// 경로와 프로덕션 경로가 달라진다. 값으로 받으면 같은 코드가 두 상황을 모두 통과한다.
struct PromptDateStyle: Sendable, Equatable {

    let timeZone: TimeZone

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    /// 사용자의 현재 시간대. 프로덕션 기본값.
    static let localTime = PromptDateStyle(timeZone: .current)

    /// UTC 고정. 결정론이 필요한 자리(테스트·로그 비교)에서 쓴다.
    static let utc = PromptDateStyle(timeZone: TimeZone(secondsFromGMT: 0) ?? .current)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// `2026-07-31`
    func date(_ instant: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return String(
            format: "%04d-%02d-%02d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0
        )
    }

    /// `14:05`
    func time(_ instant: Date) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: instant)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `2026-07-31 14:05`
    func dateTime(_ instant: Date) -> String {
        "\(date(instant)) \(time(instant))"
    }

    /// `2026-07-31T14:05:09+09:00` — 초와 UTC 오프셋을 포함한 기계 판독용 표기.
    ///
    /// 프롬프트에 시각을 남길 때 오프셋이 없으면 에이전트가 어느 시간대인지 알 수 없다.
    /// 도구 호출로 이어지는 값에는 오프셋을 반드시 붙인다.
    func iso8601(_ instant: Date) -> String {
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: instant
        )
        let offset = timeZone.secondsFromGMT(for: instant)
        let suffix: String
        if offset == 0 {
            suffix = "Z"
        } else {
            let sign = offset < 0 ? "-" : "+"
            let magnitude = abs(offset)
            suffix = String(format: "%@%02d:%02d", sign, magnitude / 3600, (magnitude % 3600) / 60)
        }
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d%@",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0,
            suffix
        )
    }
}
