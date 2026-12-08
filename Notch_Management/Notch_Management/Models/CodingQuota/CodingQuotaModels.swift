import Foundation

enum CodingProvider: String, CaseIterable, Codable {
    case claude
    case codex

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

enum CodingQuotaTone: Equatable {
    case healthy
    case watch
    case warning
    case critical

    init(remainingPercent: Double) {
        switch remainingPercent {
        case 80...: self = .healthy
        case 60..<80: self = .watch
        case 30..<60: self = .warning
        default: self = .critical
        }
    }
}

enum CodingQuotaPredictionKind: Equatable {
    case expectedDepletion
    case availableUntilReset
}

struct CodingQuotaPrediction: Equatable {
    let kind: CodingQuotaPredictionKind
    let date: Date
    let duration: TimeInterval
}

enum CodingQuotaPredictor {
    static func predict(window: MenubarQuotaWindow, now: Date = Date()) -> CodingQuotaPrediction? {
        guard window.stale != true,
              let used = window.canonicalUsedPercent,
              let remaining = window.canonicalRemainingPercent,
              let resetDate = window.resetDate,
              let windowMinutes = window.windowMinutes else { return nil }
        let timeUntilReset = resetDate.timeIntervalSince(now)
        let elapsed = windowMinutes * 60 - timeUntilReset
        guard used > 0, elapsed >= 10 * 60, timeUntilReset > 0 else { return nil }
        let depletionDuration = elapsed * remaining / used
        if depletionDuration <= timeUntilReset {
            return CodingQuotaPrediction(
                kind: .expectedDepletion,
                date: now.addingTimeInterval(depletionDuration),
                duration: depletionDuration
            )
        }
        return CodingQuotaPrediction(
            kind: .availableUntilReset,
            date: resetDate,
            duration: timeUntilReset
        )
    }
}

extension MenubarQuotaWindow {
    var resetDate: Date? {
        guard let resetsAt else { return nil }
        let seconds = resetsAt > 10_000_000_000 ? resetsAt / 1000 : resetsAt
        return Date(timeIntervalSince1970: seconds)
    }

    func resetCountdown(now: Date = Date()) -> TimeInterval? {
        resetDate.map { max(0, $0.timeIntervalSince(now)) }
    }
}

extension MenubarQuotaSnapshot {
    func quota(for provider: CodingProvider) -> MenubarToolQuota {
        provider == .claude ? claude : codex
    }
}
