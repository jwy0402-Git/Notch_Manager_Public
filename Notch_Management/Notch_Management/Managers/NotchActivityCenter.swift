import AppKit
import Combine

// MARK: - Notch Activity Center — 실제 작업 이벤트를 모아 Glow로 보일 하나를 고른다 (v0.1.2 Build 4)
//
// 소스: NotchBridge 전송 스냅샷(보내기·받기·완료·실패) · SmartArchiveController 작업 시작/종료(보관·격리·복원·Auto-Review 진행률·검토 대기).
// 표시할 작업은 NotchActivityResolver(우선순위·만료). 만료 타이머는 다음 만료 시각에 한 번만 — 상시 폴링 없음.
// 설정(사용 여부·밝기·속도·작업별 색/효과)은 UserDefaults에 JSON으로(테스트는 격리 suite 주입).

@MainActor
final class NotchActivityCenter: ObservableObject {
    static let settingsKey = "notchGlowSettings_v1"

    @Published private(set) var entries: [NotchActivityEntry] = []
    @Published private(set) var current: NotchActivityEntry?
    @Published var settings: NotchGlowSettings {
        didSet {
            let fixed = settings.validated
            if fixed != settings { settings = fixed; return }
            defaults.set(fixed.encoded, forKey: Self.settingsKey)
        }
    }

    private let defaults: UserDefaults
    private let clock: () -> Date
    private var expiryTimer: Timer?
    private var bridgeCancellable: AnyCancellable?
    private var transferStates: [UUID: BridgeTransferState] = [:]
    /// 텍스트 메시지(v0.1.3 B13) — 처음 본 기록은 기준만(nil = 아직 안 봄).
    private var messageCancellable: AnyCancellable?
    private var messageStates: [String: BridgeMessageState]?

    // 기기 연결·해제 섬광(v0.1.3 B13) — 작업 Glow와 따로 한 번 번쩍이고 사라진다.
    @Published private(set) var flash: NotchConnectionFlashState?
    private var presence = NotchPresenceTracker()
    private var presenceCancellable: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    private var flashTimer: Timer?
    private var dueTimer: Timer?
    private var latestPresence: [String: NotchPresencePath] = [:]
    private var remotePeerCount = 0

    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.clock = clock
        settings = NotchGlowSettings.load(defaults.data(forKey: Self.settingsKey))
    }

    // MARK: 작업 이벤트

    /// 작업 시작·갱신(같은 id면 진행률·설명만 바꾼다).
    func begin(_ kind: NotchActivityKind, id: String? = nil, detail: String = "", progress: Double? = nil) {
        let key = id ?? kind.rawValue
        let now = clock()
        if let index = entries.firstIndex(where: { $0.id == key }) {
            entries[index].kind = kind
            entries[index].detail = detail.isEmpty ? entries[index].detail : detail
            entries[index].progress = progress
            entries[index].expiresAt = NotchActivityResolver.expiry(for: kind, from: now)
        } else {
            entries.append(NotchActivityEntry(id: key, kind: kind, startedAt: now, expiresAt: NotchActivityResolver.expiry(for: kind, from: now),
                                              progress: progress, detail: detail))
        }
        recompute()
    }

    /// 작업 끝 — 항목을 지우고, 성공이면 짧은 완료, 실패면 실패(만료 있음)를 남긴다.
    func end(id: String, outcome: NotchActivityKind? = .completed, detail: String = "") {
        entries.removeAll { $0.id == id }
        if let outcome, outcome == .completed || outcome == .failed {
            begin(outcome, id: "\(id)-\(outcome.rawValue)-\(UUID().uuidString.prefix(6))", detail: detail)
        } else {
            recompute()
        }
    }

    /// 사용자가 확인함(검토를 엶 등) — 그 종류의 항목을 지운다.
    func acknowledge(_ kind: NotchActivityKind) {
        entries.removeAll { $0.kind == kind }
        recompute()
    }

    // MARK: 전송(NotchBridge)

    func follow(_ bridge: NotchBridgeController) {
        bridgeCancellable = bridge.$snapshot
            .map(\.transfers)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] transfers in self?.applyTransfers(transfers) }
        // 텍스트 받음·보냄(상대가 저장함) — 파일처럼 노치 테두리로 짧게 알린다(v0.1.3 B13).
        messageCancellable = bridge.$messages
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] messages in self?.applyMessages(messages) }
        // 기기 연결·해제: 앱을 켠 직후에는 지금 상태를 기준으로만 잡는다(이미 이어져 있던 기기로 섬광을 띄우지 않는다).
        presence.silence(until: clock().addingTimeInterval(8))
        presenceCancellable = Publishers.CombineLatest(bridge.$snapshot, bridge.remote.$peers)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak bridge] snapshot, peers in
                guard let self, let bridge else { return }
                self.applyPresence(snapshot: snapshot, peers: peers, displayName: { bridge.displayName(for: $0) })
            }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // 잠자기에서 깨면 같은 네트워크 기기들이 한꺼번에 다시 보인다 — 기준만 다시 잡는다.
            MainActor.assumeIsolated { self?.silencePresence(for: 10) }
        }
    }

    /// 지금 기기 상태를 넣는다(구독이 부른다 — 시험은 직접 부른다).
    func applyPresence(snapshot: BridgeSnapshot, peers: [String: BridgeRemotePeerStatus], displayName: (BridgeDevice) -> String) {
        let now = clock()
        guard case .running = snapshot.status else {
            silencePresence(for: 8)
            latestPresence = [:]
            return
        }
        // 원격 도우미가 다시 켜지면 원격 목록이 한꺼번에 비었다가 다시 찬다 — 해제로 보지 않는다.
        if peers.isEmpty && remotePeerCount > 0 { silencePresence(for: 10) }
        remotePeerCount = peers.count
        let inputs = NotchPresenceInputs.make(devices: snapshot.devices, peers: peers, now: now, name: displayName)
        latestPresence = inputs.presence
        if let event = presence.update(inputs.presence, names: inputs.names, now: now) {
            show(event)
        } else if flash?.event.kind == .detected, !presence.isChecking {
            // "확인 중"이 끝났는데 연결도 아니다(응답 전에 케이블을 뽑음) — 바로 거둔다.
            flash = nil
        }
        expireFlash()
        scheduleDue()
    }

    /// 표시 시간이 지난 섬광을 거둔다(타이머가 하는 일 — 시계를 주입한 시험에서도 같은 규칙).
    private func expireFlash() {
        if let flash, clock().timeIntervalSince(flash.startedAt) >= flash.duration { self.flash = nil }
    }

    private func silencePresence(for seconds: TimeInterval) {
        presence.silence(until: clock().addingTimeInterval(seconds))
        dueTimer?.invalidate()
        dueTimer = nil
    }

    private func show(_ event: NotchPresenceEvent) {
        guard settings.connectionFlash else { return }
        let state = NotchConnectionFlashState(event: event, startedAt: clock())
        flash = state
        flashTimer?.invalidate()
        let timer = Timer(timeInterval: state.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.flash?.id == state.id { self?.flash = nil } }
        }
        RunLoop.main.add(timer, forMode: .common)
        flashTimer = timer
    }

    /// 해제를 기다리는 기기가 있으면 그 시각에 다시 본다(상시 폴링 없음).
    private func scheduleDue() {
        dueTimer?.invalidate()
        dueTimer = nil
        guard let at = presence.nextDue() else { return }
        let timer = Timer(timeInterval: max(0.05, at.timeIntervalSince(clock())), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dueTimer = timer
    }

    /// 해제 대기가 끝난 기기를 알린다(타이머가 하는 일 — 시계를 주입한 시험에서 직접 부른다).
    func checkDue() {
        if let event = presence.due(latestPresence, now: clock()) { show(event) }
        expireFlash()
        scheduleDue()
    }

    func applyTransfers(_ transfers: [BridgeTransferRecord]) {
        let now = clock()
        entries.removeAll { $0.id == "transfer-send" || $0.id == "transfer-receive" }
        entries += NotchTransferActivity.active(transfers, now: now)
        entries += NotchTransferActivity.finished(transfers, previous: transferStates, now: now)
        transferStates = Dictionary(transfers.map { ($0.id, $0.state) }, uniquingKeysWith: { _, b in b })
        recompute()
    }

    /// 텍스트 기록을 넣는다(구독이 부른다 — 시험은 직접 부른다). 처음 들어온 목록은 기준만 잡는다.
    func applyMessages(_ messages: [BridgeMessageRecord]) {
        let now = clock()
        let fresh = NotchMessageActivity.events(messages, previous: messageStates, now: now)
        messageStates = Dictionary(messages.map { ($0.id, $0.state) }, uniquingKeysWith: { _, b in b })
        guard !fresh.isEmpty else { return }
        entries += fresh
        recompute()
    }

    /// 만료를 지금 다시 계산한다(타이머가 하는 일 — 시계를 주입한 테스트에서 쓴다).
    func refresh() { recompute() }

    // MARK: 내부

    private func recompute() {
        let now = clock()
        entries = NotchActivityResolver.live(entries, now: now)
        let next = NotchActivityResolver.current(entries, now: now)
        if next != current { current = next }
        expiryTimer?.invalidate()
        expiryTimer = nil
        if let at = NotchActivityResolver.nextExpiry(entries, now: now) {
            let timer = Timer(timeInterval: max(0.05, at.timeIntervalSince(now)), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.recompute() }
            }
            RunLoop.main.add(timer, forMode: .common)
            expiryTimer = timer
        }
    }

    /// 지금 보일 Glow — 꺼져 있거나 작업이 없으면 nil.
    var glow: (entry: NotchActivityEntry, profile: NotchGlowProfile)? {
        guard settings.enabled, let current else { return nil }
        return (current, settings.profile(for: current.kind))
    }
}

/// 지금 노치에 보이는 섬광 하나(v0.1.3 B13) — 연결·해제는 그라데이션으로 한 번, 감지("확인 중")는 연결될 때까지 이어진다.
struct NotchConnectionFlashState: Equatable, Identifiable {
    /// "확인 중"을 이어서 보이는 최대 시간 — 그 뒤에는 거둔다(기기 행에는 "케이블 감지 · 확인 중"이 남는다). 노치를 오래 가리지 않게.
    static let checkingCap: TimeInterval = 60

    let id = UUID()
    let event: NotchPresenceEvent
    let startedAt: Date

    /// 감지는 연결 섬광이 대신할 때까지(최대 60초), 나머지는 알림 빛과 같은 8초(v0.1.3 B13 수리 — 이전 2.4초).
    var duration: TimeInterval { event.kind == .detected ? Self.checkingCap : NotchActivityResolver.notificationDuration }
}
