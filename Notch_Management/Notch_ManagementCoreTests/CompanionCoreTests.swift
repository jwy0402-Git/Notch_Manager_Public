import Foundation
import Testing

// 이 파일은 **비호스팅 타깃**(Notch_ManagementCoreTests)에 속한다.
// 검증 대상(`Notch_ManagementCore/`)이 테스트 번들에 직접 컴파일되므로
// `@testable import`도, 호스트 앱 실행도 필요하지 않다.

// MARK: - Phase 1-A · Release 경로 위생

@Suite("CompanionLocator — Release 경로 위생")
struct CompanionLocatorTests {

    private let bundle = URL(fileURLWithPath: "/Applications/Notch Manager.app/Contents/Resources")
    private let devRoot = URL(fileURLWithPath: "/Users/dev/Desktop/Notch_Manager")

    private func marker(_ root: URL) -> URL {
        CompanionLocator.companionPath(under: root)
            .appendingPathComponent(CompanionLocator.markerFileName)
    }

    @Test("Release(개발 루트 nil)에서는 번들 후보만 존재한다")
    func releaseHasOnlyBundleCandidate() {
        let candidates = CompanionLocator.candidates(bundleResourceURL: bundle, developmentRoot: nil)
        #expect(candidates.count == 1)
        #expect(candidates[0].path.hasPrefix(bundle.path))
    }

    @Test("Release에서 개발 경로 마커가 존재해도 절대 선택하지 않는다")
    func releaseNeverPicksDevelopmentPath() {
        // 개발 경로에는 마커가 있고 번들에는 없는 최악의 조건.
        let devMarker = marker(devRoot)
        let resolved = CompanionLocator.resolve(
            bundleResourceURL: bundle,
            developmentRoot: nil,                 // Release: #if DEBUG로 격리되어 nil
            markerExists: { $0 == devMarker }
        )
        #expect(resolved == nil, "Release는 번들 외 경로를 허용하지 않아야 한다")
    }

    @Test("번들이 개발 경로보다 우선한다 (둘 다 존재할 때)")
    func bundleWinsOverDevelopment() {
        let resolved = CompanionLocator.resolve(
            bundleResourceURL: bundle,
            developmentRoot: devRoot,
            markerExists: { _ in true }           // 양쪽 모두 존재
        )
        #expect(resolved == CompanionLocator.companionPath(under: bundle))
    }

    @Test("DEBUG에서 번들에 없으면 개발 경로로 폴백한다")
    func debugFallsBackToDevelopment() {
        let devMarker = marker(devRoot)
        let resolved = CompanionLocator.resolve(
            bundleResourceURL: bundle,
            developmentRoot: devRoot,
            markerExists: { $0 == devMarker }
        )
        #expect(resolved == CompanionLocator.companionPath(under: devRoot))
    }

    @Test("마커가 없으면 디렉터리가 있어도 nil — 임의 경로 실행 방지")
    func missingMarkerRejectsCandidate() {
        let resolved = CompanionLocator.resolve(
            bundleResourceURL: bundle,
            developmentRoot: devRoot,
            markerExists: { _ in false }
        )
        #expect(resolved == nil)
    }

    @Test("후보 경로는 항상 Dust_Desktop_Pet/dust-desktop-pet 구조를 따른다")
    func candidatePathShape() {
        let path = CompanionLocator.companionPath(under: bundle)
        #expect(path.path.hasSuffix("Dust_Desktop_Pet/dust-desktop-pet"))
    }
}

// MARK: - Phase 1-F · Companion 종료 (PID/신원 기반)

/// 프로세스 조회·신호를 시뮬레이션하는 Fake.
/// 호출 기록, 실패 주입, "N번째 폴링에서 사라짐" 시나리오를 표현한다.
final class FakeProcessSignaling: CompanionProcessSignaling, @unchecked Sendable {

    /// pid → 현재 신원. nil이면 프로세스 없음.
    var living: [Int32: CompanionProcessIdentity] = [:]
    /// 전송된 (signal, pid) 기록.
    private(set) var sentSignals: [(signal: Int32, pid: Int32)] = []
    /// SIGTERM 수신 후 이 횟수만큼 조회를 더 견딘 뒤 사라진다. nil이면 영구 생존.
    var disappearAfterTermPolls: Int?
    /// SIGKILL에도 사라지지 않게 한다.
    var survivesKill = false

    private var pollsSinceTerm: Int?

    func identity(pid: Int32) -> CompanionProcessIdentity? {
        if var remaining = pollsSinceTerm {
            remaining -= 1
            pollsSinceTerm = remaining
            if remaining <= 0 { living[pid] = nil; pollsSinceTerm = nil }
        }
        return living[pid]
    }

    @discardableResult
    func send(signal: Int32, to pid: Int32) -> Bool {
        sentSignals.append((signal, pid))
        if signal == SIGTERM {
            if let n = disappearAfterTermPolls { pollsSinceTerm = max(1, n) }
        }
        if signal == SIGKILL, !survivesKill {
            living[pid] = nil
        }
        return true
    }

    var signalsSent: [Int32] { sentSignals.map(\.signal) }
}

@Suite("CompanionProcessReaper — 정상 종료 → timeout → 강제 종료")
struct CompanionProcessReaperTests {

    private func identity(pid: Int32, sec: Int64 = 1_000, usec: Int32 = 500) -> CompanionProcessIdentity {
        CompanionProcessIdentity(pid: pid, startTimeSeconds: sec,
                                 startTimeMicroseconds: usec, processGroupID: pid)
    }

    /// 가상 시계 — 실제 대기 없이 grace period 경과를 재현한다.
    private final class VirtualClock {
        var now: TimeInterval = 0
        func read() -> TimeInterval { now }
        func advance(_ dt: TimeInterval) { now += dt }
    }

    @Test("프로세스가 이미 없으면 신호를 전혀 보내지 않는다")
    func alreadyGoneSendsNoSignal() {
        let fake = FakeProcessSignaling()
        let reaper = CompanionProcessReaper(signaling: fake)
        let outcome = reaper.terminate(recorded: identity(pid: 4242))
        #expect(outcome == .alreadyGone)
        #expect(fake.signalsSent.isEmpty)
    }

    @Test("PID가 재사용되면 신호를 보내지 않는다 — 무관한 프로세스 보호")
    func pidReuseIsNotSignalled() {
        let fake = FakeProcessSignaling()
        let recorded = identity(pid: 900, sec: 1_000)
        // 같은 PID지만 시작 시각이 다른 = 다른 프로세스
        fake.living[900] = identity(pid: 900, sec: 9_999)

        let reaper = CompanionProcessReaper(signaling: fake)
        let outcome = reaper.terminate(recorded: recorded)

        #expect(outcome == .identityMismatch)
        #expect(fake.signalsSent.isEmpty, "PID 재사용 시 SIGTERM/SIGKILL 모두 금지")
    }

    @Test("SIGTERM으로 정상 종료되면 SIGKILL을 보내지 않는다")
    func gracefulExitSkipsKill() {
        let fake = FakeProcessSignaling()
        let recorded = identity(pid: 501)
        fake.living[501] = recorded
        fake.disappearAfterTermPolls = 1

        let clock = VirtualClock()
        let reaper = CompanionProcessReaper(signaling: fake)
        let outcome = reaper.terminate(
            recorded: recorded,
            now: clock.read,
            sleep: { clock.advance($0) }
        )

        guard case .exitedGracefully = outcome else {
            Issue.record("기대: exitedGracefully, 실제: \(outcome)")
            return
        }
        #expect(fake.signalsSent == [SIGTERM])
        #expect(!fake.signalsSent.contains(SIGKILL))
    }

    @Test("grace period를 넘기면 SIGTERM 다음에 SIGKILL을 보낸다")
    func timeoutEscalatesToKill() {
        let fake = FakeProcessSignaling()
        let recorded = identity(pid: 777)
        fake.living[777] = recorded          // SIGTERM에 반응하지 않음

        let clock = VirtualClock()
        var reaper = CompanionProcessReaper(signaling: fake)
        reaper.gracePeriod = 0.2
        reaper.pollInterval = 0.05

        let outcome = reaper.terminate(
            recorded: recorded,
            now: clock.read,
            sleep: { clock.advance($0) }
        )

        guard case .forced = outcome else {
            Issue.record("기대: forced, 실제: \(outcome)")
            return
        }
        #expect(fake.signalsSent == [SIGTERM, SIGKILL], "순서는 반드시 SIGTERM → SIGKILL")
    }

    @Test("SIGKILL에도 살아남으면 failed로 보고한다")
    func survivesKillReportsFailure() {
        let fake = FakeProcessSignaling()
        let recorded = identity(pid: 888)
        fake.living[888] = recorded
        fake.survivesKill = true

        let clock = VirtualClock()
        var reaper = CompanionProcessReaper(signaling: fake)
        reaper.gracePeriod = 0.1
        reaper.forceGracePeriod = 0.1
        reaper.pollInterval = 0.05

        let outcome = reaper.terminate(
            recorded: recorded,
            now: clock.read,
            sleep: { clock.advance($0) }
        )
        #expect(outcome == .failed)
        #expect(fake.signalsSent == [SIGTERM, SIGKILL])
    }

    @Test("신원 비교는 PID·초·마이크로초를 모두 요구한다")
    func identityMatchingIsStrict() {
        let base = identity(pid: 10, sec: 5, usec: 5)
        #expect(base.matches(identity(pid: 10, sec: 5, usec: 5)))
        #expect(!base.matches(identity(pid: 11, sec: 5, usec: 5)))
        #expect(!base.matches(identity(pid: 10, sec: 6, usec: 5)))
        #expect(!base.matches(identity(pid: 10, sec: 5, usec: 6)))
    }
}

@Suite("CompanionIdentityStore — 신원 영속화")
struct CompanionIdentityStoreTests {

    private func temporaryStore() -> CompanionIdentityStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-identity-tests", isDirectory: true)
            .appendingPathComponent("\(UUID().uuidString).json")
        return CompanionIdentityStore(fileURL: url)
    }

    @Test("저장한 신원을 그대로 복원한다")
    func roundTrip() {
        let store = temporaryStore()
        defer { store.clear() }

        let identity = CompanionProcessIdentity(
            pid: 1234, startTimeSeconds: 1_700_000_000,
            startTimeMicroseconds: 123_456, processGroupID: 1234
        )
        store.save(identity)
        #expect(store.load() == identity)
    }

    @Test("기록이 없으면 nil을 반환한다")
    func missingRecordReturnsNil() {
        #expect(temporaryStore().load() == nil)
    }

    @Test("clear 후에는 기록이 사라진다")
    func clearRemovesRecord() {
        let store = temporaryStore()
        store.save(CompanionProcessIdentity(pid: 9, startTimeSeconds: 1,
                                           startTimeMicroseconds: 2, processGroupID: 9))
        #expect(store.load() != nil)
        store.clear()
        #expect(store.load() == nil)
    }

    @Test("손상된 JSON은 크래시 없이 nil로 처리한다")
    func corruptedRecordIsTolerated() throws {
        let store = temporaryStore()
        defer { store.clear() }
        try FileManager.default.createDirectory(
            at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)
        #expect(store.load() == nil)
    }
}

// MARK: - Phase 1-F · 실제 Darwin 어댑터 (자기 프로세스로 검증)

@Suite("DarwinProcessSignaling — 실제 커널 조회")
struct DarwinProcessSignalingTests {

    @Test("자기 자신의 신원을 조회할 수 있다")
    func resolvesOwnIdentity() {
        let signaling = DarwinProcessSignaling()
        let me = ProcessInfo.processInfo.processIdentifier
        let identity = signaling.identity(pid: me)
        #expect(identity != nil)
        #expect(identity?.pid == me)
        #expect((identity?.startTimeSeconds ?? 0) > 0, "시작 시각이 채워져야 PID 재사용을 구분할 수 있다")
    }

    @Test("두 번 조회해도 같은 신원이 나온다 — 안정적 식별자")
    func identityIsStable() {
        let signaling = DarwinProcessSignaling()
        let me = ProcessInfo.processInfo.processIdentifier
        #expect(signaling.identity(pid: me) == signaling.identity(pid: me))
    }

    @Test("존재하지 않는 PID는 nil")
    func unknownPidReturnsNil() {
        // PID_MAX(99999)를 넘는 값은 절대 존재하지 않는다.
        #expect(DarwinProcessSignaling().identity(pid: 999_999) == nil)
    }

    @Test("유효하지 않은 PID에는 신호를 보내지 않는다")
    func invalidPidRejected() {
        let signaling = DarwinProcessSignaling()
        #expect(signaling.identity(pid: 0) == nil)
        #expect(signaling.send(signal: SIGTERM, to: 0) == false)
        #expect(signaling.send(signal: SIGTERM, to: -1) == false)
    }
}
