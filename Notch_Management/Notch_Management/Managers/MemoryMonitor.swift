import Foundation
import Combine
import Darwin
import AppKit

// MARK: - ProcessMemInfo

struct ProcessMemInfo: Identifiable {
    let id    = UUID()
    let name:      String
    let icon:      NSImage
    let usedBytes: UInt64
    var usedMB:    Double { Double(usedBytes) / 1_048_576 }
}

// MARK: - MemoryMonitor
// vm_statistics64 로 2초마다 실제 메모리 사용량을 읽습니다.
// used = active + wired + compressor
//
// Phase C2: host_statistics64 + 프로세스별 proc_pidinfo는 블로킹 syscall이므로
// 백그라운드에서 수행하고, @Published 게시만 메인 스레드에서 한다.
// (이전: 메인 스레드에서 2초마다 실행 → 패널 애니메이션 끊김 원인)

@MainActor
final class MemoryMonitor: ObservableObject {

    // MARK: - 집계 수치

    @Published private(set) var usedGB  : Double = 0
    @Published private(set) var totalGB : Double = 0
    @Published private(set) var usedFrac: Double = 0

    // MARK: - 세부 분류

    @Published private(set) var activeGB    : Double = 0
    @Published private(set) var wiredGB     : Double = 0
    @Published private(set) var compressedGB: Double = 0
    @Published private(set) var freeGB      : Double = 0

    // MARK: - 히스토리 (최근 60 샘플, 2초 간격 → 2분 분량)

    private(set) var usageHistory: [Double] = Array(repeating: 0, count: 60)

    // MARK: - 프로세스별 메모리 Top 5

    @Published private(set) var topProcesses: [ProcessMemInfo] = []

    private var timerSink: AnyCancellable?
    private var isRefreshing = false   // 백그라운드 수집이 2초보다 느릴 때 중복 실행 방지

    /// 이 인스턴스가 폴링을 켜도 되는 런타임인지. 테스트에서는 false.
    private let pollingAllowed: Bool

    /// 지금까지 수행한 스캔 횟수. 유휴 상태 검증 테스트가 관찰한다.
    private(set) var refreshCount = 0

    /// 폴링 중인지. 유휴 상태 검증 테스트가 관찰한다.
    var isMonitoring: Bool { timerSink != nil }

    // MARK: - 수요 기반 폴링
    //
    // 이전에는 `init`에서 무조건 2초 타이머를 걸어, System Info 탭을 한 번도 열지 않아도
    // 전체 실행 프로세스를 계속 열거했다. 이제 **요구하는 소비자가 있을 때만** 돈다.
    //
    // 단순 on/off가 아니라 참조 계수를 쓰는 이유: 화면(System Info 탭)과
    // Dust 컴패니언이 서로 다른 주기로 같은 데이터를 필요로 한다. 한쪽이 사라져도
    // 다른 쪽 수요가 남아 있으면 폴링이 유지되어야 기능 회귀가 없다.

    /// 메모리 데이터를 요구하는 주체.
    enum Consumer: String, CaseIterable {
        /// System Info 탭이 화면에 있을 때. 사용자가 직접 보는 값이라 촘촘히 갱신한다.
        case systemInfoTab
        /// Dust 아바타의 메모리 압력 반응. 화면에 없어도 동작해야 하나 갱신은 느려도 된다.
        case dustCompanion
    }

    /// 소비자별 요구 주기. 비어 있으면 폴링하지 않는다.
    private var demands: [Consumer: TimeInterval] = [:]

    /// 현재 유효 주기 — 가장 촘촘한 요구를 따른다. 수요가 없으면 `nil`.
    var effectiveInterval: TimeInterval? { demands.values.min() }

    /// 현재 등록된 소비자 집합.
    var activeConsumers: Set<Consumer> { Set(demands.keys) }

    init(pollingAllowed: Bool = LaunchPolicy.allowsBackgroundPolling()) {
        self.pollingAllowed = pollingAllowed
    }

    /// 폴링 수요를 등록한다. 같은 소비자를 반복 등록해도 타이머가 중복되지 않는다.
    func addDemand(_ consumer: Consumer, interval: TimeInterval) {
        guard demands[consumer] != interval else { return }
        demands[consumer] = interval
        resyncTimer()
    }

    /// 폴링 수요를 해제한다. 마지막 소비자가 사라지면 폴링이 완전히 멈춘다.
    func removeDemand(_ consumer: Consumer) {
        guard demands.removeValue(forKey: consumer) != nil else { return }
        resyncTimer()
    }

    /// 소비자 등록/해제를 한 번에 표현한다.
    func setDemand(_ consumer: Consumer, active: Bool, interval: TimeInterval = 2.0) {
        active ? addDemand(consumer, interval: interval) : removeDemand(consumer)
    }

    /// 유효 주기에 맞춰 타이머를 다시 맞춘다. 항상 기존 타이머를 취소하므로 중복이 생기지 않는다.
    private func resyncTimer() {
        timerSink?.cancel()
        timerSink = nil

        guard pollingAllowed, let interval = effectiveInterval else { return }

        Task { await refresh() }
        timerSink = Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { await self?.refresh() }
            }
    }

    deinit {
        timerSink?.cancel()
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        refreshCount += 1

        // 1) 메인: 앱 메타데이터(이름/아이콘)만 수집 — NSWorkspace는 메인 스레드 친화적이고 가벼움
        let selfID = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy != .prohibited
            && $0.bundleIdentifier != selfID
            && !$0.isTerminated
        }
        let pids = apps.map(\.processIdentifier)

        // 2) 백그라운드: 블로킹 syscall 전부 (host_statistics64 + pid별 proc_pidinfo)
        let snapshot = await Task.detached(priority: .utility) {
            MemorySnapshot.capture(pids: pids)
        }.value
        guard let snapshot else { return }

        // 3) 메인: 게시
        totalGB      = snapshot.totalGB
        usedGB       = snapshot.usedGB
        activeGB     = snapshot.activeGB
        wiredGB      = snapshot.wiredGB
        compressedGB = snapshot.compressedGB
        freeGB       = snapshot.freeGB
        usedFrac     = snapshot.usedFrac

        usageHistory.removeFirst()
        usageHistory.append(snapshot.usedFrac)

        topProcesses = apps.compactMap { app -> ProcessMemInfo? in
            guard let bytes = snapshot.residentBytesByPID[app.processIdentifier], bytes > 0 else { return nil }
            return ProcessMemInfo(
                name:      app.localizedName ?? app.bundleIdentifier ?? "Unknown",
                icon:      app.icon ?? NSImage(),
                usedBytes: bytes
            )
        }
        .sorted { $0.usedBytes > $1.usedBytes }
        .prefix(5)
        .map { $0 }
    }
}

// MARK: - MemorySnapshot (백그라운드 수집 결과, Sendable 값 타입)

private struct MemorySnapshot: Sendable {
    let totalGB, usedGB, activeGB, wiredGB, compressedGB, freeGB, usedFrac: Double
    let residentBytesByPID: [pid_t: UInt64]

    /// 블로킹 syscall 일괄 수행. 백그라운드 스레드 전용.
    nonisolated static func capture(pids: [pid_t]) -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let kern = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kern == KERN_SUCCESS else { return nil }

        let page  = UInt64(vm_page_size)
        let total = ProcessInfo.processInfo.physicalMemory

        let active     = UInt64(stats.active_count)           * page
        let wire       = UInt64(stats.wire_count)             * page
        let compressed = UInt64(stats.compressor_page_count)  * page
        let inactive   = UInt64(stats.inactive_count)         * page
        let free       = UInt64(stats.free_count)             * page
        let used       = active + wire + compressed

        var residents: [pid_t: UInt64] = [:]
        for pid in pids {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            let ret  = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
            if ret == size { residents[pid] = info.pti_resident_size }
        }

        let gb = 1_073_741_824.0
        let totalGB = Double(total) / gb
        let usedGB  = Double(used)  / gb
        return MemorySnapshot(
            totalGB:      totalGB,
            usedGB:       usedGB,
            activeGB:     Double(active)     / gb,
            wiredGB:      Double(wire)       / gb,
            compressedGB: Double(compressed) / gb,
            freeGB:       Double(free + inactive) / gb,
            usedFrac:     totalGB > 0 ? min(1.0, usedGB / totalGB) : 0,
            residentBytesByPID: residents
        )
    }
}
