import Foundation

// MARK: - Smart Archive — 수신함 보관 기간 알림 · 관리 정보 초기화
//
// 보관 기간은 아카이브하지 않은 수신함 파일이 수신함에 처음 들어온 시각(inbox_entered_at, v2)으로 정한다(송수신 이력과 무관 — 이력을 지워도 파일이 남아 있으면 알림은 남는다).
// 알림은 파일마다가 아니라 묶음 하나로 보인다. Snooze는 기한까지 숨기되, 그 사이 더 높은 단계가 되면 다시 보인다.

nonisolated enum ArchiveRetentionTier: Int, Sendable, Comparable, CaseIterable {
    case normal = 0, advisory, warning, longTerm

    static func of(ageDays: Int) -> ArchiveRetentionTier {
        switch ageDays {
        case ..<7: return .normal
        case 7..<14: return .advisory
        case 14..<30: return .warning
        default: return .longTerm
        }
    }

    var label: String {
        switch self {
        case .normal: return "보통"
        case .advisory: return "정리 권장"
        case .warning: return "정리 필요"
        case .longTerm: return "장기 미정리"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

nonisolated struct ArchiveRetentionSummary: Equatable, Sendable {
    var tier: ArchiveRetentionTier
    /// 7일 이상 된(알림 대상) 파일 수·용량.
    var pendingCount: Int
    var pendingBytes: Int64
    var oldestDays: Int
    var oldestFileName: String?
    var countsByTier: [ArchiveRetentionTier: Int]
    var visible: Bool
}

nonisolated enum ArchiveRetention {
    static let snoozeUntilKey = "retention.snoozeUntil"
    static let snoozeTierKey = "retention.snoozeTier"

    static func summarize(_ inbox: [ArchiveFileRecord], now: Date = Date(), snoozedUntil: Date? = nil,
                          snoozedTier: ArchiveRetentionTier? = nil, calendar: Calendar = .current) -> ArchiveRetentionSummary {
        var counts: [ArchiveRetentionTier: Int] = [:]
        var pendingCount = 0
        var pendingBytes: Int64 = 0
        var oldest: (days: Int, name: String)?
        for file in inbox where file.lifecycle.isInInbox {
            // 기준은 수신함에 처음 들어온 시각(v2). 아직 정해지지 않았으면 0일로 본다(생성일로 대신하지 않는다 — 거짓 경보 방지).
            let days = max(0, calendar.dateComponents([.day], from: file.inboxEnteredAt ?? now, to: now).day ?? 0)
            let tier = ArchiveRetentionTier.of(ageDays: days)
            counts[tier, default: 0] += 1
            if tier > .normal { pendingCount += 1; pendingBytes += file.size }
            if oldest == nil || days > oldest!.days { oldest = (days, file.fileName) }
        }
        let tier = counts.keys.max() ?? .normal
        let snoozed = snoozedUntil.map { now < $0 } ?? false
        let escalated = snoozedTier.map { tier > $0 } ?? true
        return ArchiveRetentionSummary(tier: tier, pendingCount: pendingCount, pendingBytes: pendingBytes,
                                       oldestDays: oldest?.days ?? 0, oldestFileName: oldest?.name, countsByTier: counts,
                                       visible: tier > .normal && (!snoozed || escalated))
    }
}

nonisolated extension ArchiveStore {
    func retentionSummary(now: Date = Date()) throws -> ArchiveRetentionSummary {
        let until = try setting(ArchiveRetention.snoozeUntilKey).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        let tier = try setting(ArchiveRetention.snoozeTierKey).flatMap(Int.init).flatMap(ArchiveRetentionTier.init(rawValue:))
        return ArchiveRetention.summarize(try inboxFiles(), now: now, snoozedUntil: until, snoozedTier: tier)
    }

    func snoozeRetention(until: Date, tier: ArchiveRetentionTier) throws {
        try setSetting(ArchiveRetention.snoozeUntilKey, String(until.timeIntervalSince1970))
        try setSetting(ArchiveRetention.snoozeTierKey, String(tier.rawValue))
    }

    // MARK: 관리 정보 전체 초기화 (Mode B)

    /// 이력·분류 결정·모음·규칙·아카이브 색인(수신함 밖 파일 레코드)·완료된 작업 저널·분석 캐시를 지운다.
    /// 실제 파일과 수신함 파일 레코드(정리할 파일 목록)는 남긴다. 진행 중인 아카이브 작업이 있으면 거부한다.
    func resetAllManagementMetadata(now: Date = Date()) throws -> ArchiveDeletionImpact {
        guard try !hasActiveOperations() else { throw ArchiveMoveError.interrupted("아카이브 작업이 진행 중입니다") }
        let impact = try deleteHistory(.all, now: now)
        let inboxStates = ArchiveLifecycle.allCases.filter(\.isInInbox).map { "'\($0.rawValue)'" }.joined(separator: ",")
        try db.transaction { db in
            try db.execute("DELETE FROM classification_decisions")
            try db.execute("DELETE FROM collection_exclusions")
            try db.execute("DELETE FROM collection_members")
            try db.execute("DELETE FROM collections")
            try db.execute("DELETE FROM archive_rules")
            try db.execute("DELETE FROM archive_operations")
            try db.execute("UPDATE transfer_items SET file_id = NULL")
            try db.execute("DELETE FROM file_records WHERE lifecycle NOT IN (\(inboxStates))")
            try db.execute("""
                UPDATE file_records SET analysis_state = CASE WHEN is_directory = 1 THEN 'skipped' ELSE 'pending' END,
                    analysis_attempts = 0, analysis_error = NULL, quick_hash = NULL, uti = NULL, capture_date = NULL,
                    capture_offset = NULL, capture_source = 'unknown', gps_lat = NULL, gps_lon = NULL, width = NULL, height = NULL,
                    duration = NULL, category = NULL, tags = '', lifecycle = 'REGISTERED'
                """)
            try db.execute("DELETE FROM settings WHERE key LIKE 'retention.%'")
        }
        return impact
    }
}
