import Foundation

// MARK: - Smart Archive — 이력 기간 필터 · 날짜 묶음
//
// 정렬과 묶음은 실제 송수신 시각 기준이다(촬영일·아카이브 날짜와 별개).

nonisolated enum ArchiveHistoryPeriod: Hashable, Sendable {
    case all, today, yesterday, last7Days, last30Days
    case custom(from: Date, to: Date)

    static let presets: [ArchiveHistoryPeriod] = [.all, .today, .yesterday, .last7Days, .last30Days]

    var label: String {
        switch self {
        case .all: return "전체"
        case .today: return "오늘"
        case .yesterday: return "어제"
        case .last7Days: return "지난 7일"
        case .last30Days: return "지난 30일"
        case .custom: return "직접 지정"
        }
    }

    /// [from, to) — 전체면 nil.
    func range(now: Date = Date(), calendar: Calendar = .current) -> (from: Date, to: Date)? {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        switch self {
        case .all: return nil
        case .today: return (today, tomorrow)
        case .yesterday: return (calendar.date(byAdding: .day, value: -1, to: today) ?? today, today)
        case .last7Days: return (calendar.date(byAdding: .day, value: -6, to: today) ?? today, tomorrow)
        case .last30Days: return (calendar.date(byAdding: .day, value: -29, to: today) ?? today, tomorrow)
        case .custom(let from, let to):
            let start = calendar.startOfDay(for: min(from, to))
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) ?? max(from, to)
            return (start, end)
        }
    }
}

nonisolated struct ArchiveDateSection: Hashable, Sendable, Comparable {
    /// 작을수록 위(최근).
    let order: Int
    let title: String

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.order < rhs.order }

    static func of(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> ArchiveDateSection {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        switch days {
        case ..<1: return ArchiveDateSection(order: 0, title: "오늘")
        case 1: return ArchiveDateSection(order: 1, title: "어제")
        case 2..<7: return ArchiveDateSection(order: 2, title: "지난 7일")
        case 7..<30: return ArchiveDateSection(order: 3, title: "지난 30일")
        default:
            let parts = calendar.dateComponents([.year, .month], from: date)
            let year = parts.year ?? 0, month = parts.month ?? 0
            return ArchiveDateSection(order: 100_000 - (year * 12 + month), title: "\(year)년 \(month)월")
        }
    }

    /// 최신순으로 정렬된 이력을 묶음으로 나눈다(순서 유지).
    static func group(_ entries: [ArchiveHistoryEntry], now: Date = Date(), calendar: Calendar = .current)
        -> [(section: ArchiveDateSection, entries: [ArchiveHistoryEntry])] {
        var result: [(section: ArchiveDateSection, entries: [ArchiveHistoryEntry])] = []
        for entry in entries {
            let section = of(entry.item.transferredAt, now: now, calendar: calendar)
            if result.last?.section == section {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append((section, [entry]))
            }
        }
        return result
    }
}
