import Darwin
import Foundation

// MARK: - 프로세스 신원

/// 우리가 직접 spawn한 프로세스를 **PID 재사용과 무관하게** 다시 식별하기 위한 신원.
///
/// PID만으로는 안전하지 않다. 앱이 비정상 종료된 뒤 커널이 같은 PID를 다른 프로세스에
/// 재할당하면, 기록된 PID로 신호를 보내는 순간 무관한 프로세스를 죽인다.
/// 커널이 보고하는 프로세스 시작 시각을 함께 저장해 동일성을 확인한다.
struct CompanionProcessIdentity: Codable, Equatable {
    /// 프로세스 ID.
    let pid: Int32
    /// 커널 기준 프로세스 시작 시각(초). PID 재사용 판별용.
    let startTimeSeconds: Int64
    /// 프로세스 시작 시각(마이크로초). 같은 초에 재사용된 PID까지 구분한다.
    let startTimeMicroseconds: Int32
    /// 프로세스 그룹 ID. 자식까지 함께 정리해야 할 때 사용한다.
    let processGroupID: Int32

    /// 같은 프로세스인지 판단한다. PID가 같아도 시작 시각이 다르면 다른 프로세스다.
    func matches(_ other: CompanionProcessIdentity) -> Bool {
        pid == other.pid
            && startTimeSeconds == other.startTimeSeconds
            && startTimeMicroseconds == other.startTimeMicroseconds
    }
}

// MARK: - 시스템 경계

/// 프로세스 조회·신호 전송 경계. 테스트에서 Fake로 대체한다.
protocol CompanionProcessSignaling {
    /// 해당 PID의 현재 신원을 조회한다. 프로세스가 없으면 `nil`.
    func identity(pid: Int32) -> CompanionProcessIdentity?
    /// 신호를 보낸다. 성공 여부를 반환한다.
    @discardableResult
    func send(signal: Int32, to pid: Int32) -> Bool
}

/// 실제 Darwin syscall 어댑터.
struct DarwinProcessSignaling: CompanionProcessSignaling {

    func identity(pid: Int32) -> CompanionProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let status = mib.withUnsafeMutableBufferPointer { buffer -> Int32 in
            sysctl(buffer.baseAddress, u_int(buffer.count), &info, &size, nil, 0)
        }
        // size == 0 은 "해당 PID 없음"을 뜻한다 (sysctl 자체는 0을 반환할 수 있다).
        guard status == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return CompanionProcessIdentity(
            pid: pid,
            startTimeSeconds: Int64(started.tv_sec),
            startTimeMicroseconds: Int32(started.tv_usec),
            processGroupID: info.kp_eproc.e_pgid
        )
    }

    @discardableResult
    func send(signal: Int32, to pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return Darwin.kill(pid, signal) == 0
    }
}

// MARK: - 종료 결과

enum CompanionTerminationOutcome: Equatable {
    /// 프로세스가 이미 없었다.
    case alreadyGone
    /// PID는 살아 있지만 신원이 달랐다 — **PID 재사용**이므로 신호를 보내지 않았다.
    case identityMismatch
    /// SIGTERM으로 정상 종료됐다.
    case exitedGracefully(afterSeconds: TimeInterval)
    /// grace period 초과로 SIGKILL을 보냈다.
    case forced(afterSeconds: TimeInterval)
    /// SIGKILL 이후에도 사라지지 않았다.
    case failed
}

// MARK: - Reaper

/// 기록된 신원을 근거로 컴패니언 프로세스를 종료한다.
///
/// 순서는 **정상 종료(SIGTERM) → grace period 대기 → 강제 종료(SIGKILL)** 로 고정한다.
/// 시각·대기를 주입받으므로 실제 시간 경과 없이 전 구간을 테스트할 수 있다.
struct CompanionProcessReaper {

    let signaling: CompanionProcessSignaling
    /// SIGTERM 이후 정상 종료를 기다리는 최대 시간.
    var gracePeriod: TimeInterval = 1.0
    /// 종료 확인 폴링 간격.
    var pollInterval: TimeInterval = 0.05
    /// SIGKILL 이후 소멸을 기다리는 최대 시간.
    var forceGracePeriod: TimeInterval = 0.5

    func terminate(
        recorded: CompanionProcessIdentity,
        now: () -> TimeInterval = { Date().timeIntervalSinceReferenceDate },
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> CompanionTerminationOutcome {

        guard let live = signaling.identity(pid: recorded.pid) else { return .alreadyGone }
        // PID 재사용 방어 — 무관한 프로세스를 죽이지 않는다.
        guard live.matches(recorded) else { return .identityMismatch }

        let start = now()
        signaling.send(signal: SIGTERM, to: recorded.pid)

        if let elapsed = waitUntilGone(recorded, deadline: gracePeriod, start: start, now: now, sleep: sleep) {
            return .exitedGracefully(afterSeconds: elapsed)
        }

        signaling.send(signal: SIGKILL, to: recorded.pid)
        if let elapsed = waitUntilGone(recorded, deadline: gracePeriod + forceGracePeriod,
                                       start: start, now: now, sleep: sleep) {
            return .forced(afterSeconds: elapsed)
        }
        return .failed
    }

    /// 프로세스가 사라지면 경과 시간을, deadline까지 남아 있으면 `nil`을 반환한다.
    private func waitUntilGone(
        _ recorded: CompanionProcessIdentity,
        deadline: TimeInterval,
        start: TimeInterval,
        now: () -> TimeInterval,
        sleep: (TimeInterval) -> Void
    ) -> TimeInterval? {
        while true {
            if isGone(recorded) { return now() - start }
            let elapsed = now() - start
            if elapsed >= deadline { return nil }
            sleep(min(pollInterval, deadline - elapsed))
        }
    }

    /// 사라졌거나 다른 프로세스로 대체된 경우 모두 "사라짐"으로 취급한다.
    private func isGone(_ recorded: CompanionProcessIdentity) -> Bool {
        guard let live = signaling.identity(pid: recorded.pid) else { return true }
        return !live.matches(recorded)
    }
}

// MARK: - 신원 영속화

/// spawn한 컴패니언 신원을 디스크에 남겨, 앱이 비정상 종료된 뒤에도
/// 다음 실행에서 **정확히 그 프로세스만** 정리할 수 있게 한다.
///
/// `pgrep -f <path>` 는 커맨드라인에 해당 경로 문자열이 포함된 모든 프로세스를 매칭하므로,
/// 같은 경로에서 작업 중인 셸·에디터·빌드 프로세스까지 죽일 수 있었다. 그 방식을 대체한다.
struct CompanionIdentityStore {

    let fileURL: URL

    static func defaultURL(
        fileManager: FileManager = .default,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        let base = fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent(bundleIdentifier ?? "NTS.Notch-Management", isDirectory: true)
            .appendingPathComponent("dust-companion-process.json")
    }

    func save(_ identity: CompanionProcessIdentity) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(identity) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func load() -> CompanionProcessIdentity? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(CompanionProcessIdentity.self, from: data)
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
