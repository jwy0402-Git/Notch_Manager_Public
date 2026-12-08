import Foundation

// MARK: - Notch Activity Glow — 작업 상태 모델 (v0.1.2 Build 4)
//
// 실제 작업 이벤트만 쓴다(가짜 진행률 없음): 전송(NotchBridge 전송 상태) · 보관/격리/복원(컨트롤러 작업 시작·종료) ·
// Auto-Review(실행기 진행 콜백) · 사용자 확인 대기(분석 완료 후 검토할 유사 그룹이 있을 때, 만료 있음) · 완료·실패(짧게 표시 후 해제).
// 동시에 여러 작업이 있으면 우선순위가 가장 높은 하나를 보인다:
//   FAILED > AWAITING_USER_REVIEW > FILE_TRANSFER > ARCHIVE·QUARANTINE·RESTORE > AUTO_REVIEW > COMPLETED > IDLE
// 만료: 완료 2.5초 · 실패 10초 · 사용자 확인 대기 10분(또는 사용자가 검토를 열면 즉시) — 오류가 계속 남지 않게.

nonisolated enum NotchActivityKind: String, Codable, Sendable, CaseIterable {
    case idle, fileSending, fileReceiving, archiving, autoReviewAnalyzing, duplicateQuarantining, restoring, awaitingUserReview, completed, failed
    /// Smart Backup(v0.1.3 B7) — 백업(분석·복사·복구) · 저장소 검사·백업 검증.
    case backingUp, backupAnalyzing
    /// 텍스트를 받음·보냄(상대가 저장함) — 짧게 빛난다(v0.1.3 B13, 사용자 요청: 파일처럼 텍스트도 알린다).
    case textReceived, textSent

    var label: String {
        switch self {
        case .idle: return "대기"
        case .fileSending: return "파일 보내는 중"
        case .fileReceiving: return "파일 받는 중"
        case .archiving: return "보관 중"
        case .autoReviewAnalyzing: return "Auto-Review 분석 중"
        case .duplicateQuarantining: return "중복 정리 중"
        case .restoring: return "복원 중"
        case .awaitingUserReview: return "검토 대기"
        case .completed: return "완료"
        case .failed: return "실패"
        case .backingUp: return "백업 중"
        case .backupAnalyzing: return "백업 검사 중"
        case .textReceived: return "텍스트 받음"
        case .textSent: return "텍스트 보냄"
        }
    }

    /// 표시 우선순위(클수록 먼저).
    var priority: Int {
        switch self {
        case .failed: return 7
        // 짧은 알림이라 진행 중인 전송·검토 대기보다 잠깐 앞에 보인다(같으면 최근 것이 앞).
        case .awaitingUserReview, .textReceived, .textSent: return 6
        case .fileSending, .fileReceiving: return 5
        case .archiving, .duplicateQuarantining, .restoring, .backingUp: return 4
        case .autoReviewAnalyzing, .backupAnalyzing: return 3
        case .completed: return 2
        case .idle: return 0
        }
    }

    /// 설정 화면에서 바꿀 수 있는 작업(대기 제외).
    static var configurable: [NotchActivityKind] { allCases.filter { $0 != .idle } }
}

nonisolated enum NotchGlowMode: String, Codable, Sendable, CaseIterable {
    /// 테두리 전체가 동시에 켜짐.
    case steady
    /// 밝기가 부드럽게 오르내림.
    case pulse
    /// 밝은 부분이 둥근 테두리 경로를 따라 돈다.
    case orbit

    var label: String {
        switch self {
        case .steady: return "전체 점등"
        case .pulse: return "호흡"
        case .orbit: return "테두리 순환"
        }
    }
}

nonisolated enum NotchGlowSpeed: String, Codable, Sendable, CaseIterable {
    case slow, normal, fast
    var label: String { self == .slow ? "느리게" : self == .normal ? "보통" : "빠르게" }
    /// 한 주기(초).
    var period: Double { self == .slow ? 4.0 : self == .normal ? 2.4 : 1.4 }
}

nonisolated enum NotchGlowColor: String, Codable, Sendable, CaseIterable {
    case cyan, violet, mint, amber, red, blue, pink, white
    var label: String {
        switch self {
        case .cyan: return "청록"; case .violet: return "보라"; case .mint: return "민트"; case .amber: return "호박"
        case .red: return "빨강"; case .blue: return "파랑"; case .pink: return "분홍"; case .white: return "흰색"
        }
    }
    /// sRGB(0…1).
    var rgb: (Double, Double, Double) {
        switch self {
        case .cyan: return (0.20, 0.85, 0.95)
        case .violet: return (0.62, 0.45, 1.00)
        case .mint: return (0.35, 0.95, 0.70)
        case .amber: return (1.00, 0.72, 0.20)
        case .red: return (1.00, 0.30, 0.30)
        case .blue: return (0.30, 0.55, 1.00)
        case .pink: return (1.00, 0.45, 0.75)
        case .white: return (0.95, 0.95, 0.95)
        }
    }

    /// 테두리를 따라 흐르는 그라데이션의 네 색(v0.1.3 B13 — 사용자: 단색이라 촌스럽다, 은은하게 빛나며 눈에 띄게).
    /// [기본 · 이웃 색 · 반대쪽 이웃 색 · 밝은 색] — 기본색에서 크게 벗어나지 않는 이웃 색만 써서 뜻(받음=보라 등)은 그대로 읽힌다.
    var palette: [(Double, Double, Double)] {
        switch self {
        case .cyan: return [rgb, (0.45, 0.98, 0.85), (0.40, 0.65, 1.00), (0.80, 0.97, 1.00)]
        case .violet: return [rgb, (0.90, 0.50, 0.95), (0.42, 0.50, 1.00), (0.86, 0.80, 1.00)]
        case .mint: return [rgb, (0.25, 0.85, 0.82), (0.72, 1.00, 0.60), (0.84, 1.00, 0.92)]
        case .amber: return [rgb, (1.00, 0.56, 0.40), (1.00, 0.88, 0.42), (1.00, 0.95, 0.82)]
        case .red: return [rgb, (1.00, 0.36, 0.62), (1.00, 0.56, 0.30), (1.00, 0.82, 0.82)]
        case .blue: return [rgb, (0.32, 0.80, 1.00), (0.56, 0.46, 1.00), (0.84, 0.91, 1.00)]
        case .pink: return [rgb, (0.80, 0.52, 1.00), (1.00, 0.66, 0.60), (1.00, 0.86, 0.93)]
        case .white: return [rgb, (0.80, 0.90, 1.00), (0.90, 0.85, 1.00), (1.00, 0.98, 0.94)]
        }
    }
}

nonisolated struct NotchGlowProfile: Codable, Equatable, Sendable {
    var color: NotchGlowColor
    var mode: NotchGlowMode
}

nonisolated struct NotchGlowSettings: Codable, Equatable, Sendable {
    static let intensityRange: ClosedRange<Double> = 0.1...1.0

    var enabled = true
    /// 밝기·강도(10–100%).
    var intensity = 0.7
    var speed: NotchGlowSpeed = .normal
    /// 앱 안에서 움직임 줄이기(시스템 "동작 줄이기"와 별개로 켤 수 있음) — 켜면 순환·호흡 대신 전체 점등.
    var reduceMotion = false
    /// 작업별 사용자 지정(없으면 기본 프로필).
    var overrides: [NotchActivityKind: NotchGlowProfile] = [:]
    /// 기기 연결·해제 때 노치 섬광(v0.1.3 B13) — 작업 Glow와 따로 켜고 끈다.
    var connectionFlash = true

    init() {}

    private enum CodingKeys: String, CodingKey { case enabled, intensity, speed, reduceMotion, overrides, connectionFlash }

    /// 없는 키·모르는 값은 기본값으로(이후 빌드에서 항목이 늘어도 기존 설정을 버리지 않는다).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        intensity = (try? c.decodeIfPresent(Double.self, forKey: .intensity)) ?? 0.7
        speed = (try? c.decodeIfPresent(NotchGlowSpeed.self, forKey: .speed)) ?? .normal
        reduceMotion = (try? c.decodeIfPresent(Bool.self, forKey: .reduceMotion)) ?? false
        let raw = (try? c.decodeIfPresent([String: NotchGlowProfile].self, forKey: .overrides)) ?? [:]
        overrides = Dictionary(raw.compactMap { k, v in NotchActivityKind(rawValue: k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
        connectionFlash = (try? c.decodeIfPresent(Bool.self, forKey: .connectionFlash)) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(speed, forKey: .speed)
        try c.encode(reduceMotion, forKey: .reduceMotion)
        try c.encode(Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) }), forKey: .overrides)
        try c.encode(connectionFlash, forKey: .connectionFlash)
    }

    /// 실제로 그릴 효과 — 동작 줄이기(시스템 또는 앱)면 순환·호흡을 전체 점등으로.
    func effectiveMode(for kind: NotchActivityKind, systemReduceMotion: Bool) -> NotchGlowMode {
        let mode = profile(for: kind).mode
        return (systemReduceMotion || reduceMotion) ? .steady : mode
    }

    static let defaultProfiles: [NotchActivityKind: NotchGlowProfile] = [
        .fileSending: .init(color: .cyan, mode: .orbit),
        .fileReceiving: .init(color: .cyan, mode: .orbit),
        .autoReviewAnalyzing: .init(color: .violet, mode: .pulse),
        .archiving: .init(color: .mint, mode: .orbit),
        .duplicateQuarantining: .init(color: .mint, mode: .orbit),
        .restoring: .init(color: .mint, mode: .orbit),
        .backingUp: .init(color: .blue, mode: .orbit),
        .backupAnalyzing: .init(color: .blue, mode: .pulse),
        .awaitingUserReview: .init(color: .amber, mode: .steady),
        .completed: .init(color: .mint, mode: .steady),
        .failed: .init(color: .red, mode: .pulse),
        .textReceived: .init(color: .violet, mode: .orbit),
        .textSent: .init(color: .cyan, mode: .orbit),
    ]

    func profile(for kind: NotchActivityKind) -> NotchGlowProfile {
        overrides[kind] ?? Self.defaultProfiles[kind] ?? .init(color: .white, mode: .steady)
    }

    /// 범위를 벗어난 값은 고친다(저장값 손상·구버전 대비).
    var validated: NotchGlowSettings {
        var copy = self
        copy.intensity = intensity.isFinite ? min(max(intensity, Self.intensityRange.lowerBound), Self.intensityRange.upperBound) : 0.7
        copy.overrides.removeValue(forKey: .idle)
        return copy
    }

    static func load(_ data: Data?) -> NotchGlowSettings {
        guard let data, let decoded = try? JSONDecoder().decode(NotchGlowSettings.self, from: data) else { return NotchGlowSettings() }
        return decoded.validated
    }

    var encoded: Data? { try? JSONEncoder().encode(validated) }
}

nonisolated struct NotchActivityEntry: Equatable, Sendable, Identifiable {
    var id: String
    var kind: NotchActivityKind
    var startedAt: Date
    var expiresAt: Date?
    /// 실제 진행률(0…1) — 모르면 nil(불확정).
    var progress: Double?
    var detail: String

    var progressText: String? {
        guard let progress else { return nil }
        return "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
    }
}

nonisolated enum NotchActivityResolver {
    /// 알림 빛(완료·텍스트)의 표시 시간 — 사용자 요청(2026-11-27: 잘 안 띈다, 3배 정도 길게)으로 2.5·3초 → 8초.
    /// 9초 이상이면 그동안 진행 중인 전송 빛이 가려지고 잇단 알림이 겹친다 — 8초에 앞 70%는 밝게 둔다.
    static let notificationDuration: TimeInterval = 8
    static let completedDuration: TimeInterval = notificationDuration
    static let failedDuration: TimeInterval = 10
    /// 텍스트 받음·보냄 표시 시간.
    static let textDuration: TimeInterval = notificationDuration
    static let awaitingDuration: TimeInterval = 600

    /// 만료되지 않은 것 중 우선순위가 가장 높고, 같으면 가장 최근에 시작한 작업.
    static func current(_ entries: [NotchActivityEntry], now: Date) -> NotchActivityEntry? {
        live(entries, now: now).max { a, b in
            a.kind.priority != b.kind.priority ? a.kind.priority < b.kind.priority : a.startedAt < b.startedAt
        }
    }

    static func live(_ entries: [NotchActivityEntry], now: Date) -> [NotchActivityEntry] {
        entries.filter { $0.kind != .idle && ($0.expiresAt.map { $0 > now } ?? true) }
    }

    /// 다음 만료 시각(타이머용) — 없으면 nil.
    static func nextExpiry(_ entries: [NotchActivityEntry], now: Date) -> Date? {
        entries.compactMap(\.expiresAt).filter { $0 > now }.min()
    }

    static func expiry(for kind: NotchActivityKind, from now: Date) -> Date? {
        switch kind {
        case .completed: return now.addingTimeInterval(completedDuration)
        case .textReceived, .textSent: return now.addingTimeInterval(textDuration)
        case .failed: return now.addingTimeInterval(failedDuration)
        case .awaitingUserReview: return now.addingTimeInterval(awaitingDuration)
        default: return nil
        }
    }
}

// MARK: - 전송 상태 → Activity (NotchBridge 엔진은 바꾸지 않고 스냅샷만 읽는다)

nonisolated enum NotchTransferActivity {
    /// 진행 중인 전송을 보내기·받기 두 항목으로 묶는다(진행률 = 바이트 합 / 전체 바이트 합, 전체 크기를 모르면 nil).
    static func active(_ transfers: [BridgeTransferRecord], now: Date) -> [NotchActivityEntry] {
        var result: [NotchActivityEntry] = []
        for (direction, kind, id) in [(BridgeTransferDirection.outgoing, NotchActivityKind.fileSending, "transfer-send"),
                                      (.incoming, .fileReceiving, "transfer-receive")] {
            let running = transfers.filter { $0.direction == direction && $0.state.isActive }
            guard !running.isEmpty else { continue }
            let total = running.reduce(Int64(0)) { $0 + $1.totalBytes }
            let done = running.reduce(Int64(0)) { $0 + min($1.bytesTransferred, $1.totalBytes) }
            let files = running.reduce(0) { $0 + $1.files.count }
            result.append(NotchActivityEntry(id: id, kind: kind, startedAt: running.map(\.createdAt).min() ?? now, expiresAt: nil,
                                             progress: total > 0 ? Double(done) / Double(total) : nil,
                                             detail: "\(running.count)건 · 파일 \(files)개"))
        }
        return result
    }

    /// 이전 상태에서 끝난 전송(완료·실패)을 짧은 완료·실패 항목으로.
    static func finished(_ transfers: [BridgeTransferRecord], previous: [UUID: BridgeTransferState], now: Date) -> [NotchActivityEntry] {
        transfers.compactMap { t in
            guard let before = previous[t.id], before.isActive, before != t.state else { return nil }
            switch t.state {
            case .completed:
                return NotchActivityEntry(id: "transfer-done-\(t.id)", kind: .completed, startedAt: now,
                                          expiresAt: NotchActivityResolver.expiry(for: .completed, from: now), progress: nil,
                                          detail: t.direction == .incoming ? "파일 받기 완료" : "파일 보내기 완료")
            case .failed:
                return NotchActivityEntry(id: "transfer-failed-\(t.id)", kind: .failed, startedAt: now,
                                          expiresAt: NotchActivityResolver.expiry(for: .failed, from: now), progress: nil,
                                          detail: t.direction == .incoming ? "파일 받기 실패" : "파일 보내기 실패")
            default:
                return nil
            }
        }
    }
}

// MARK: - Glow 계산(그리기와 분리 — 테스트 가능)

nonisolated enum NotchGlowMath {
    /// 순환 효과의 밝은 구간 길이(경로 전체 대비).
    static let orbitLength = 0.28
    /// 실패 경고는 이 횟수만 호흡한 뒤 낮은 밝기로 고정한다(계속 깜빡이지 않게).
    static let failedPulseCycles = 3.0
    /// 완료·텍스트 표시가 사라지기 시작하는 시점(전체 표시 시간 대비) — 앞 70%는 밝게, 끝 30%에 사라진다(v0.1.3 B13 수리: 눈에 잘 띄게).
    static let completedFadeStart = 0.7

    /// 0…1 위상.
    static func phase(elapsed: Double, period: Double) -> Double {
        guard period > 0, elapsed.isFinite else { return 0 }
        let p = elapsed.truncatingRemainder(dividingBy: period) / period
        return p < 0 ? p + 1 : p
    }

    /// 순환 구간 — 경로 끝(1.0)을 넘으면 두 조각으로 나눈다(trim은 from ≤ to만 받는다).
    static func orbitSegments(phase: Double, length: Double = orbitLength) -> [(from: Double, to: Double)] {
        let start = min(max(phase, 0), 1)
        let len = min(max(length, 0), 1)
        let end = start + len
        if end <= 1 { return [(start, end)] }
        return [(start, 1), (0, end - 1)]
    }

    /// 호흡 밝기(0.35…1.0) — 사인 곡선.
    static func pulseLevel(phase: Double) -> Double {
        0.35 + 0.65 * (0.5 - 0.5 * cos(2 * Double.pi * phase))
    }

    /// 이 순간의 밝기 배율(0…1, 설정 밝기는 따로 곱한다).
    static func level(kind: NotchActivityKind, mode: NotchGlowMode, elapsed: Double, period: Double) -> Double {
        switch kind {
        case .completed:
            let total = NotchActivityResolver.completedDuration
            let fadeFrom = total * completedFadeStart
            guard elapsed > fadeFrom else { return 1 }
            return max(0, 1 - (elapsed - fadeFrom) / (total - fadeFrom))
        case .textReceived, .textSent:
            // 텍스트: 효과(순환·호흡)는 그대로 두고 끝 무렵 사라진다.
            let total = NotchActivityResolver.textDuration
            let fadeFrom = total * completedFadeStart
            let base = mode == .pulse ? pulseLevel(phase: phase(elapsed: elapsed, period: period)) : 1
            guard elapsed > fadeFrom else { return base }
            return base * max(0, 1 - (elapsed - fadeFrom) / (total - fadeFrom))
        case .failed where mode == .pulse:
            return elapsed < failedPulseCycles * period ? pulseLevel(phase: phase(elapsed: elapsed, period: period)) : 0.55
        default:
            return mode == .pulse ? pulseLevel(phase: phase(elapsed: elapsed, period: period)) : 1
        }
    }

    /// 시간에 따라 다시 그려야 하는가(정적인 전체 점등은 타임라인을 돌리지 않는다).
    static func animates(kind: NotchActivityKind, mode: NotchGlowMode) -> Bool {
        kind == .completed || kind == .textReceived || kind == .textSent || mode != .steady
    }
}

// MARK: - 텍스트 메시지 → Activity(v0.1.3 B13) — 받은 글·상대가 저장한 글·보내기 실패를 짧게 알린다(본문은 쓰지 않는다)

nonisolated enum NotchMessageActivity {
    /// `previous`: 지난번 본 기록의 상태(nil이면 처음 — 기존 기록으로는 알리지 않는다).
    static func events(_ messages: [BridgeMessageRecord], previous: [String: BridgeMessageState]?, now: Date) -> [NotchActivityEntry] {
        guard let previous else { return [] }
        return messages.compactMap { m in
            let before = previous[m.id]
            switch (m.direction, m.state) {
            case (.incoming, _) where before == nil:
                return entry(.textReceived, id: m.id, detail: "\(m.peerAlias)에서", now: now)
            case (.outgoing, .receivedAndPersisted) where before != .receivedAndPersisted:
                return entry(.textSent, id: m.id, detail: "\(m.peerAlias) · 상대가 받음", now: now)
            case (.outgoing, .failed) where before != nil && before != .failed:
                return entry(.failed, id: m.id, detail: "텍스트 보내기 실패", now: now)
            default:
                return nil
            }
        }
    }

    private static func entry(_ kind: NotchActivityKind, id: String, detail: String, now: Date) -> NotchActivityEntry {
        NotchActivityEntry(id: "text-\(kind.rawValue)-\(id)", kind: kind, startedAt: now,
                           expiresAt: NotchActivityResolver.expiry(for: kind, from: now), progress: nil, detail: detail)
    }
}
