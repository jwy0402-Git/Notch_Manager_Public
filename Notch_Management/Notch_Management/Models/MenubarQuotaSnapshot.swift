import Foundation

// MARK: - MenubarQuotaSnapshot
// Dust(Electron) 쪽 MenubarQuotaSnapshotWriter가 ~/.dust/usage/menubar-quota.json에
// 매 스냅샷마다 기록하는 통합 쿼터 파일의 디코딩 모델. 알 수 없는 추가 JSON 필드는
// Codable 기본 동작상 자동 무시된다.

struct MenubarQuotaWindow: Codable, Equatable {
    let usedPercent: Double?
    let remainingPercent: Double?
    let resetsAt: Double?
    let windowMinutes: Double?
    let stale: Bool?
    let source: String?
    /// Provider에서 이 값을 실제로 관측한 시각(epoch ms). carry-forward 되어도 원본 관측 시각이 유지된다.
    let observedAt: Double?

    init(usedPercent: Double?, remainingPercent: Double?, resetsAt: Double?,
         windowMinutes: Double?, stale: Bool?, source: String? = nil,
         observedAt: Double? = nil) {
        self.usedPercent = usedPercent
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.windowMinutes = windowMinutes
        self.stale = stale
        self.source = source
        self.observedAt = observedAt
    }

    /// 리셋 경계 통과 후 Dust가 "used 0/remaining 100"으로 만들어 넣는 자리표시자.
    /// 실측이 아니므로 수치로 표시하면 안 된다.
    var isResetInferredPlaceholder: Bool {
        source == "claude-statusline-reset-inferred"
    }

    var canonicalUsedPercent: Double? {
        guard !isResetInferredPlaceholder else { return nil }
        if let usedPercent { return Self.clamp(usedPercent) }
        if let remainingPercent { return 100 - Self.clamp(remainingPercent) }
        return nil
    }

    var canonicalRemainingPercent: Double? {
        canonicalUsedPercent.map { 100 - $0 }
    }

    var observedDate: Date? {
        guard let observedAt else { return nil }
        let seconds = observedAt > 10_000_000_000 ? observedAt / 1000 : observedAt
        return Date(timeIntervalSince1970: seconds)
    }

    func windowProgressPercent(now: Date = Date()) -> Double? {
        guard let resetsAt, let windowMinutes, windowMinutes > 0 else { return nil }
        let resetSeconds = resetsAt > 10_000_000_000 ? resetsAt / 1000 : resetsAt
        let resetDate = Date(timeIntervalSince1970: resetSeconds)
        let totalSeconds = windowMinutes * 60
        let remainingSeconds = resetDate.timeIntervalSince(now)
        let elapsedSeconds = max(0, min(totalSeconds, totalSeconds - remainingSeconds))
        return elapsedSeconds / totalSeconds * 100
    }

    func windowProgressText(now: Date = Date()) -> String? {
        guard let percent = windowProgressPercent(now: now),
              let windowMinutes else { return nil }
        let elapsedMinutes = Int((windowMinutes * percent / 100).rounded())
        if windowMinutes >= 24 * 60 {
            let totalDays = Int((windowMinutes / (24 * 60)).rounded())
            let limit = totalDays.isMultiple(of: 7) ? "\(totalDays / 7)주" : "\(totalDays)일"
            let elapsedDays = elapsedMinutes / (24 * 60)
            let elapsedHours = elapsedMinutes % (24 * 60) / 60
            return "\(limit) 제한 중 \(elapsedDays)일 \(elapsedHours)시간째"
        }
        let totalHours = Int((windowMinutes / 60).rounded())
        let elapsedHours = elapsedMinutes / 60
        let minutePart = elapsedMinutes % 60
        return "\(totalHours)시간 제한 중 \(elapsedHours)시간 \(minutePart)분째"
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0), 100)
    }
}

struct MenubarQuotaNamedWindow: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let window: MenubarQuotaWindow
}

struct MenubarToolQuota: Codable, Equatable {
    let fiveHour: MenubarQuotaWindow?
    let sevenDay: MenubarQuotaWindow?
    let additionalWindows: [MenubarQuotaNamedWindow]

    init(fiveHour: MenubarQuotaWindow?, sevenDay: MenubarQuotaWindow?,
         additionalWindows: [MenubarQuotaNamedWindow] = []) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.additionalWindows = additionalWindows
    }

    private enum CodingKeys: String, CodingKey {
        case fiveHour, sevenDay, additionalWindows
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour = try values.decodeIfPresent(MenubarQuotaWindow.self, forKey: .fiveHour)
        sevenDay = try values.decodeIfPresent(MenubarQuotaWindow.self, forKey: .sevenDay)
        additionalWindows = try values.decodeIfPresent(
            [MenubarQuotaNamedWindow].self,
            forKey: .additionalWindows
        ) ?? []
    }

    var allWindows: [MenubarQuotaWindow] {
        [fiveHour, sevenDay].compactMap { $0 } + additionalWindows.map(\.window)
    }

    var minimumFreshRemaining: Double? {
        allWindows
            .filter { $0.stale != true }
            .compactMap(\.canonicalRemainingPercent)
            .min()
    }

    /// 수치로 표시 가능한(자리표시자가 아닌) 데이터가 하나라도 있는지.
    var hasDisplayableData: Bool {
        allWindows.contains { $0.canonicalRemainingPercent != nil }
    }

    /// Provider 데이터가 마지막으로 실제 관측된 시각 — 각 window observedAt의 최댓값.
    var lastObservedDate: Date? {
        allWindows.compactMap(\.observedDate).max()
    }
}

struct MenubarQuotaSnapshot: Codable, Equatable {
    let updatedAt: Double
    let claude: MenubarToolQuota
    let codex: MenubarToolQuota
}
