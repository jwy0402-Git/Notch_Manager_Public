import Foundation
import Combine
import AppKit
import SwiftUI
import UserNotifications

// MARK: - TimerPreset

struct TimerPreset: Codable, Identifiable, Equatable {
    var id       = UUID()
    var label    : String
    var duration : TimeInterval   // 초 단위

    var displayString: String {
        let h = Int(duration) / 3600
        let m = Int(duration) % 3600 / 60
        let s = Int(duration) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    static let defaultPresets: [TimerPreset] = [
        .init(label: "1분",               duration:   60),
        .init(label: "5분",               duration:  300),
        .init(label: "10분",              duration:  600),
        .init(label: "25분 (뽀모도로)",    duration: 1500),
        .init(label: "30분",              duration: 1800),
    ]
}

// MARK: - TimerInstance
//
// 실행 중인 타이머 한 개를 나타냄.
// lastTickDate 기반으로 실제 경과 시간을 계산 → 부동소수점 누적 오차 없음.

struct TimerInstance: Identifiable {
    let id             : UUID
    var preset         : TimerPreset
    var remaining      : TimeInterval
    var isLooping      : Bool
    var isPaused       : Bool
    var completionCount: Int
    /// 마지막 tick 시각 — 실제 경과 시간 계산에 사용
    var lastTickDate   : Date

    /// 0 → 1 진행률
    var progress: Double {
        guard preset.duration > 0 else { return 0 }
        return max(0, min(1, 1.0 - remaining / preset.duration))
    }

    var isActive: Bool { !isPaused && remaining > 0 }

    var displayHours  : Int { max(0, Int(ceil(remaining))) / 3600 }
    var displayMinutes: Int { max(0, Int(ceil(remaining))) % 3600 / 60 }
    var displaySeconds: Int { max(0, Int(ceil(remaining))) % 60 }
}

// MARK: - TimerNotifPrefs

struct TimerNotifPrefs: Codable {
    var soundEnabled : Bool = true   // NSSound.beep()
    var bannerEnabled: Bool = true   // UNNotification 배너
}

// MARK: - TimerStore

@MainActor
final class TimerStore: NSObject, ObservableObject {

    // MARK: - Published

    @Published var presets    : [TimerPreset]   = []
    @Published var instances  : [TimerInstance] = []
    @Published var notifPrefs : TimerNotifPrefs = TimerNotifPrefs()

    // MARK: - Private

    private var timerSink  : AnyCancellable?
    /// `instances` 변화를 감시해 20Hz 틱을 켜고 끄는 구독.
    private var instanceActivitySink: AnyCancellable?
    private let presetsKey = "timerPresets_v1"
    private let prefsKey   = "timerNotifPrefs_v1"

    // MARK: - Init

    override init() {
        super.init()
        loadPresets()
        loadPrefs()

        // 20Hz 틱은 **활성 타이머가 있을 때만** 구독한다.
        // 이전에는 init에서 무조건 구독해 활성 타이머가 0개여도 초당 20회
        // 메인 런루프를 깨웠다(유휴 전력 낭비). instances 변화에 반응해 켜고 끈다.
        instanceActivitySink = $instances
            .map { instances in instances.contains { !$0.isPaused && $0.remaining > 0 } }
            .removeDuplicates()
            .sink { [weak self] hasActive in
                self?.setTicking(hasActive)
            }

        // 포그라운드 배너 표시를 위한 대리자 등록
        UNUserNotificationCenter.current().delegate = self
        requestNotificationPermission()
    }

    /// 20Hz 틱 구독 중인지. 유휴 상태 검증 테스트가 관찰한다.
    var isTicking: Bool { timerSink != nil }

    /// 틱 구독을 켜거나 끈다. 반복 호출해도 구독이 중복되지 않는다.
    private func setTicking(_ active: Bool) {
        guard active != isTicking else { return }   // 중복 구독/해제 방지
        if active {
            // 0.05초 공통 틱 — .common 모드로 RunLoop 모달/스크롤 중에도 실행
            timerSink = Timer.publish(every: 0.05, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in self?.tick() }
        } else {
            timerSink?.cancel()
            timerSink = nil
        }
    }

    // MARK: - Tick
    //
    // lastTickDate 기준 실제 경과 시간을 차감 — 부동소수점 누적 오차 없음.
    // 일시정지 중에는 lastTickDate 를 갱신하지 않으므로 resume 시점에 별도 리셋 필요.

    private func tick() {
        var completedIndices: [Int] = []
        let now = Date()

        for i in instances.indices {
            guard !instances[i].isPaused, instances[i].remaining > 0 else { continue }
            let dt = now.timeIntervalSince(instances[i].lastTickDate)
            instances[i].lastTickDate = now
            instances[i].remaining    = max(0, instances[i].remaining - dt)
            if instances[i].remaining <= 0 {
                completedIndices.append(i)
            }
        }

        // 뒤에서 앞으로 처리 — 인덱스 이동 방지
        for i in completedIndices.reversed() {
            handleCompletion(at: i)
        }
    }

    private func handleCompletion(at idx: Int) {
        guard idx < instances.count else { return }

        // 완료 시점의 상태를 먼저 캡처 (비동기 사이드이펙트 이전에 확정)
        let isLooping = instances[idx].isLooping
        let label     = instances[idx].preset.label
        let duration  = instances[idx].preset.duration

        // ── 알림
        if notifPrefs.soundEnabled  { NSSound.beep() }
        if notifPrefs.bannerEnabled { postNotification(label: label) }

        // ── 반복 or 제거
        if isLooping {
            instances[idx].remaining       = duration
            instances[idx].lastTickDate    = Date()   // 새 사이클 시작 시각 리셋
            instances[idx].isPaused        = false
            instances[idx].completionCount += 1
        } else {
            instances.remove(at: idx)
        }
    }

    // MARK: - Instance Controls

    /// 항상 새 인스턴스를 추가 — 동일 프리셋도 여러 개 생성 가능
    func addInstance(_ preset: TimerPreset, looping: Bool = false) {
        instances.append(TimerInstance(
            id:              UUID(),
            preset:          preset,
            remaining:       preset.duration,
            isLooping:       looping,
            isPaused:        false,
            completionCount: 0,
            lastTickDate:    Date()
        ))
    }

    func instanceCount(presetID: UUID) -> Int {
        instances.filter { $0.preset.id == presetID }.count
    }

    /// 동일 프리셋 인스턴스가 여럿일 때 순번을 붙인 레이블 반환
    func displayLabel(for instance: TimerInstance) -> String {
        let siblings = instances.filter { $0.preset.id == instance.preset.id }
        guard siblings.count > 1,
              let rank = siblings.firstIndex(where: { $0.id == instance.id })
        else { return instance.preset.label }
        let n = rank + 1
        return instance.preset.label.isEmpty ? "(\(n))" : "\(instance.preset.label) (\(n))"
    }

    func pauseResume(id: UUID) {
        guard let idx = instances.firstIndex(where: { $0.id == id }) else { return }
        if instances[idx].isPaused {
            // 재개: lastTickDate 를 현재 시각으로 리셋 — 일시정지 시간이 카운트되지 않도록
            instances[idx].lastTickDate = Date()
        }
        instances[idx].isPaused.toggle()
    }

    func stop(id: UUID) {
        instances.removeAll { $0.id == id }
    }

    func reset(id: UUID) {
        guard let idx = instances.firstIndex(where: { $0.id == id }) else { return }
        instances[idx].remaining       = instances[idx].preset.duration
        instances[idx].isPaused        = false
        instances[idx].completionCount = 0
        instances[idx].lastTickDate    = Date()
    }

    func toggleLoop(id: UUID) {
        guard let idx = instances.firstIndex(where: { $0.id == id }) else { return }
        instances[idx].isLooping.toggle()
    }

    func isRunning(presetID: UUID) -> Bool {
        instances.contains { $0.preset.id == presetID }
    }

    func updatePreset(id: UUID, label: String, hours: Int, minutes: Int, seconds: Int) {
        let dur = TimeInterval(hours * 3600 + minutes * 60 + seconds)
        guard dur > 0, let idx = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[idx].label    = label.isEmpty ? autoLabel(h: hours, m: minutes, s: seconds) : label
        presets[idx].duration = dur
        let updated = presets[idx]
        for i in instances.indices where instances[i].preset.id == id {
            instances[i].preset = updated
        }
        savePresets()
    }

    // MARK: - Presets CRUD

    func addPreset(label: String, hours: Int, minutes: Int, seconds: Int) {
        let dur = TimeInterval(hours * 3600 + minutes * 60 + seconds)
        guard dur > 0 else { return }
        presets.append(TimerPreset(
            label:    label.isEmpty ? autoLabel(h: hours, m: minutes, s: seconds) : label,
            duration: dur
        ))
        savePresets()
    }

    func removePreset(id: UUID) {
        instances.removeAll { $0.preset.id == id }
        presets.removeAll { $0.id == id }
        savePresets()
    }

    func movePresets(from src: IndexSet, to dst: Int) {
        presets.move(fromOffsets: src, toOffset: dst)
        savePresets()
    }

    // MARK: - Notification

    private func requestNotificationPermission() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private func postNotification(label: String) {
        let content       = UNMutableNotificationContent()
        content.title     = "⏱ 타이머 완료"
        content.body      = "\(label) 타이머가 완료되었습니다."
        content.sound     = nil   // 소리는 NSSound.beep() 로 별도 처리
        let req = UNNotificationRequest(
            identifier: UUID().uuidString,
            content:    content,
            trigger:    nil        // 즉시 게시
        )
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Persistence

    func saveNotifPrefs() {
        guard let data = try? JSONEncoder().encode(notifPrefs) else { return }
        UserDefaults.standard.set(data, forKey: prefsKey)
    }

    private func loadPrefs() {
        guard let data = UserDefaults.standard.data(forKey: prefsKey),
              let p    = try? JSONDecoder().decode(TimerNotifPrefs.self, from: data)
        else { return }
        notifPrefs = p
    }

    private func savePresets() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        UserDefaults.standard.set(data, forKey: presetsKey)
    }

    private func loadPresets() {
        if let data  = UserDefaults.standard.data(forKey: presetsKey),
           let saved = try? JSONDecoder().decode([TimerPreset].self, from: data) {
            presets = saved
        } else {
            presets = TimerPreset.defaultPresets
        }
    }

    private func autoLabel(h: Int, m: Int, s: Int) -> String {
        var parts: [String] = []
        if h > 0 { parts.append("\(h)시간") }
        if m > 0 { parts.append("\(m)분") }
        if s > 0 { parts.append("\(s)초") }
        return parts.joined(separator: " ")
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension TimerStore: UNUserNotificationCenterDelegate {
    /// 앱이 포그라운드 상태일 때도 배너를 표시합니다
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        handler([.banner])
    }
}
