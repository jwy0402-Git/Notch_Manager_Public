import Foundation

// MARK: - 기기 연결·해제 섬광(v0.1.3 B13 실기 수리 2차)
//
// 사용자 요청(2026-11-26): 케이블·온라인으로 Notch Manager 생태계에 기기가 이어지면 노치에 그라데이션 섬광으로 알린다 — 지금은 아무 변화가 없다.
// 사용자 결정: 연결은 모든 길(케이블·USB·원격·같은 네트워크), 해제는 바로 알 수 있는 케이블·USB·원격만(같은 네트워크 해제는 5분 늦게 알 수 있어 제외).
//
// 이 파일은 판정만 한다(화면 없음). 원칙:
// - 케이블이 꽂힌 것만으로 "연결"이라고 하지 않는다 — 링크만 살아 있으면 약한 "감지" 신호, 상대가 실제로 응답하면 연결 섬광.
// - 앱 시작·잠자기 해제·원격 도우미 재시작 직후에는 지금 상태를 기준으로만 잡는다(섬광 없음).
// - 해제는 잠시(케이블·USB 1초, 원격 5초) 그대로인지 본 뒤에 알린다 — 짧게 끊겼다 이어지면 아무것도 띄우지 않는다.
// - 케이블이 꽂힌 채 PC가 조용해진 것("확인 중"으로 내려감)은 뽑은 것이 아니다 — "응답 없음"으로, 5초 더 그대로일 때만 알린다(4차 수리).
//   실기(2026-11-26): 케이블이 그대로인데 51초마다 "케이블 연결 해제"가 떴다 — 그 문구는 사실이 아니었다.
// - 같은 기기의 같은 알림은 짧은 간격 안에 되풀이하지 않는다. 동시에 바뀐 기기는 한 번에 알린다("Windows PC 외 1대").

/// 기기가 지금 닿는 길 — 섬광 판정용. `checking`은 케이블 링크만 살아 있고 상대 응답이 아직 없는 상태다.
nonisolated enum NotchPresencePath: String, Equatable, Sendable {
    case usb, cable, remote, lan, checking

    /// 실제로 응답한 연결인가.
    var isConnected: Bool { self != .checking }
    /// 끊기는 순간을 바로 알 수 있는 길(해제를 알린다).
    var hasHardEdge: Bool { self == .usb || self == .cable || self == .remote }
    /// 케이블 계열(USB·Thunderbolt).
    var isCable: Bool { self == .usb || self == .cable }
}

nonisolated struct NotchPresenceEvent: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        /// 케이블 링크가 살아났다 — 아직 응답 전(약한 신호, 연결될 때까지 이어진다).
        case detected
        case connected
        case disconnected
        /// 케이블은 꽂혀 있는데 상대가 응답하지 않는다(뽑은 것이 아니다).
        case silent
    }

    var kind: Kind
    var path: NotchPresencePath
    /// 표시 이름(정렬됨). 두 대 이상이면 "첫 이름 외 n대".
    var names: [String]

    /// 노치 아래 한 줄.
    var caption: String {
        let who = names.count > 1 ? "\(names[0]) 외 \(names.count - 1)대" : (names.first ?? "기기")
        switch kind {
        case .detected: return "케이블 감지 · 확인 중"
        case .connected:
            switch path {
            case .usb: return "\(who) · USB 케이블 연결됨"
            case .cable: return "\(who) · 케이블 연결됨"
            case .remote: return "\(who) · 원격 연결됨"
            case .lan, .checking: return "\(who) · 연결됨"
            }
        case .disconnected:
            switch path {
            case .usb, .cable: return "\(who) · 케이블 연결 해제"
            case .remote: return "\(who) · 원격 연결 해제"
            case .lan, .checking: return "\(who) · 연결 해제"
            }
        case .silent: return "\(who) · 응답 없음(케이블은 꽂혀 있음)"
        }
    }
}

nonisolated struct NotchPresenceTracker: Sendable {
    /// 같은 기기의 같은 알림을 되풀이하지 않는 간격.
    static let cooldown: TimeInterval = 3
    /// 해제를 알리기 전에 그대로인지 보는 시간.
    static func hold(for path: NotchPresencePath) -> TimeInterval { path == .remote ? 5 : 1 }

    /// 화면에 알린(확정된) 상태 — 지문 → 길.
    private(set) var committed: [String: NotchPresencePath] = [:]
    private var quietUntil: Date?
    /// 기기·알림 종류마다 마지막으로 알린 시각.
    private var lastEvent: [String: Date] = [:]
    /// 해제를 기다리는 기기 — 지문 → (잃은 길, 언제부터, 얼마나 기다릴지, 케이블이 꽂힌 채 조용해진 것인지).
    private var pendingLoss: [String: (path: NotchPresencePath, since: Date, hold: TimeInterval, quiet: Bool)] = [:]
    /// 케이블이 꽂힌 채 조용해진 기기를 알리기 전에 기다리는 시간(판정 창 30초가 이미 지난 뒤다).
    static let quietHold: TimeInterval = 5

    /// 케이블이 살아 있지만 아직 응답 전인 기기가 있는가 — 노치의 "확인 중" 표시가 이어지는 조건.
    var isChecking: Bool { committed.values.contains(.checking) }
    private var names: [String: String] = [:]

    init() {}

    /// 이때까지는 기준만 잡고 알리지 않는다(앱 시작·잠자기 해제·원격 도우미 재시작).
    mutating func silence(until date: Date) {
        quietUntil = max(quietUntil ?? date, date)
        pendingLoss.removeAll()
    }

    /// 지금 상태(지문 → 길, 닿지 않는 기기는 빠진다)를 넣는다. 알릴 것이 있으면 돌려준다(해제는 `due`에서).
    mutating func update(_ current: [String: NotchPresencePath], names newNames: [String: String], now: Date) -> NotchPresenceEvent? {
        names.merge(newNames) { _, new in new }
        if let quietUntil, now < quietUntil {
            committed = current
            pendingLoss.removeAll()
            return nil
        }
        quietUntil = nil
        var connected: [(String, NotchPresencePath)] = []
        var detected: [String] = []
        for (fp, path) in current {
            let before = committed[fp]
            if before == path {
                pendingLoss[fp] = nil   // 그대로이거나 돌아왔다
                continue
            }
            if path.isConnected {
                if let before, before.isCable, !path.isCable {
                    // 케이블에서 같은 네트워크·원격으로 내려갔다 — 케이블 해제 후보(확정 상태는 기다리는 동안 그대로).
                    if pendingLoss[fp] == nil { pendingLoss[fp] = (before, now, Self.hold(for: before), false) }
                    continue
                }
                pendingLoss[fp] = nil
                // 새로 닿았거나, 감지 상태에서 응답했거나, 케이블로 올라갔다(케이블을 꽂은 것) — 연결 섬광.
                let isNew = before == nil || before == .checking || (path.isCable && before?.isCable != true) || (before == .lan && path == .remote)
                if isNew { connected.append((fp, path)) }
                committed[fp] = path
            } else if before == nil {
                // 케이블 링크만 살아났다(응답 전) — 약한 감지 신호.
                detected.append(fp)
                committed[fp] = path
            } else if let before, before.hasHardEdge {
                // 케이블이 꽂힌 채 상대가 조용해졌다("확인 중") — 뽑은 것이 아니다. 조금 더 기다린 뒤 "응답 없음"으로 알린다.
                if pendingLoss[fp] == nil { pendingLoss[fp] = (before, now, Self.quietHold, true) }
            } else {
                committed[fp] = path
            }
        }
        for (fp, before) in committed where current[fp] == nil {
            if before.hasHardEdge {
                if pendingLoss[fp] == nil { pendingLoss[fp] = (before, now, Self.hold(for: before), false) }
            } else {
                // 같은 네트워크·감지 상태가 사라진 것은 알리지 않는다(사용자 결정).
                committed[fp] = nil
            }
        }
        if !connected.isEmpty {
            let fresh = connected.filter { allowed($0.0, .connected, now: now) }
            for (fp, _) in fresh { lastEvent[Self.key(fp, .connected)] = now }
            if !fresh.isEmpty {
                return event(.connected, path: Self.best(fresh.map(\.1)), fingerprints: fresh.map(\.0))
            }
        }
        let freshDetected = detected.filter { allowed($0, .detected, now: now) }
        if !freshDetected.isEmpty {
            for fp in freshDetected { lastEvent[Self.key(fp, .detected)] = now }
            return event(.detected, path: .checking, fingerprints: freshDetected)
        }
        return nil
    }

    /// 해제를 기다린 시간이 지난 기기 — 알릴 해제(있으면). `current`는 지금 상태.
    mutating func due(_ current: [String: NotchPresencePath], now: Date) -> NotchPresenceEvent? {
        var lost: [(String, NotchPresencePath)] = []
        var quiet: [String] = []
        for (fp, pending) in pendingLoss where now.timeIntervalSince(pending.since) >= pending.hold {
            pendingLoss[fp] = nil
            let path = current[fp]
            // 기다리는 동안 같은 길로 돌아왔다 — 알리지 않는다.
            if path == pending.path { continue }
            // 케이블이 꽂힌 채 여전히 조용하다 — "응답 없음"(케이블 해제가 아니다).
            if pending.quiet && path == .checking {
                committed[fp] = .checking
                quiet.append(fp)
                continue
            }
            // 원격이 끊겼지만 같은 네트워크로는 닿는다 — 연결은 이어져 있다(알리지 않는다).
            if let path, path.isConnected, !pending.path.isCable {
                committed[fp] = path
                continue
            }
            committed[fp] = path
            lost.append((fp, pending.path))
        }
        let fresh = lost.filter { allowed($0.0, .disconnected, now: now) }
        for (fp, _) in fresh { lastEvent[Self.key(fp, .disconnected)] = now }
        if !fresh.isEmpty {
            return event(.disconnected, path: Self.best(fresh.map(\.1)), fingerprints: fresh.map(\.0))
        }
        let freshQuiet = quiet.filter { allowed($0, .silent, now: now) }
        for fp in freshQuiet { lastEvent[Self.key(fp, .silent)] = now }
        guard !freshQuiet.isEmpty else { return nil }
        return event(.silent, path: .checking, fingerprints: freshQuiet)
    }

    /// 다음에 해제를 확인할 시각(없으면 nil) — 화면 쪽이 이때 `due`를 부른다.
    func nextDue() -> Date? {
        pendingLoss.values.map { $0.since.addingTimeInterval($0.hold) }.min()
    }

    private func allowed(_ fp: String, _ kind: NotchPresenceEvent.Kind, now: Date) -> Bool {
        guard let last = lastEvent[Self.key(fp, kind)] else { return true }
        return now.timeIntervalSince(last) >= Self.cooldown
    }

    private static func key(_ fp: String, _ kind: NotchPresenceEvent.Kind) -> String { "\(fp)|\(kind.rawValue)" }

    private func event(_ kind: NotchPresenceEvent.Kind, path: NotchPresencePath, fingerprints: [String]) -> NotchPresenceEvent {
        NotchPresenceEvent(kind: kind, path: path, names: fingerprints.map { names[$0] ?? "기기" }.sorted())
    }

    private static func best(_ paths: [NotchPresencePath]) -> NotchPresencePath {
        for candidate in [NotchPresencePath.usb, .cable, .remote, .lan, .checking] where paths.contains(candidate) { return candidate }
        return .lan
    }
}

/// 노치 섬광 판정에 넣을 지금 상태 — 신뢰한(해제되지 않은) 기기만, 가장 좋은 길 하나씩.
/// 순서: USB 통로 > 케이블 > 원격(온라인·링크) > 같은 네트워크(최근 5분) > 케이블 감지(응답 전).
nonisolated enum NotchPresenceInputs {
    static func make(devices: [BridgeDevice], peers: [String: BridgeRemotePeerStatus], now: Date,
                     name: (BridgeDevice) -> String) -> (presence: [String: NotchPresencePath], names: [String: String]) {
        var presence: [String: NotchPresencePath] = [:]
        var names: [String: String] = [:]
        for device in devices where device.isTrusted && !device.isRevoked {
            let key = device.id
            let remote = peers[key].map { $0.online || $0.link == .connected } ?? false
            let path: NotchPresencePath?
            switch device.link {
            case .usb?: path = .usb
            case .cable?: path = .cable
            default:
                if remote { path = .remote }
                else if device.isOnline(now: now) { path = .lan }
                else if device.link == .checking { path = .checking }
                else { path = nil }
            }
            if let path { presence[key] = path }
            names[key] = name(device)
        }
        return (presence, names)
    }
}
