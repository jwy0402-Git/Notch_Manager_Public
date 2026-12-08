import Foundation
import Testing
@testable import Notch_Management

// LaunchPolicy·VoiceTriggerSettings 순수 판정 테스트는 비호스팅 타깃
// (Notch_ManagementCoreTests/LaunchPolicyCoreTests.swift)으로 이전했다.
// 이 파일에는 호스트 앱 타입(AudioTriggerService/TimerStore/MemoryMonitor)이
// 필요한 유휴 자원 테스트만 남긴다.

// MARK: - Phase 1-C · 유휴 자원 0

@Suite("유휴 자원 — 마이크 캡처 0", .serialized)
@MainActor
struct IdleMicrophoneTests {

    @Test("opt-in 없이 start()를 호출해도 마이크가 열리지 않는다")
    func startWithoutOptInDoesNotCapture() {
        let service = AudioTriggerService()
        service.start(permitted: false)
        #expect(service.isCapturing == false, "유휴 상태 마이크 캡처는 0이어야 한다")
        #expect(service.engineRunning == false)
    }

    @Test("start()를 반복 호출해도 캡처가 켜지지 않는다 — 중복 기동 없음")
    func repeatedStartStaysIdle() {
        let service = AudioTriggerService()
        for _ in 0..<10 { service.start(permitted: false) }
        #expect(service.isCapturing == false)
    }

    @Test("start/stop 반복 후에도 유휴 상태가 유지된다")
    func startStopCyclesLeaveNoResidue() {
        let service = AudioTriggerService()
        for _ in 0..<5 {
            service.start(permitted: false)
            service.stop()
        }
        #expect(service.isCapturing == false)
    }

    @Test("테스트 런타임에서는 기본 인자 start()도 캡처하지 않는다")
    func defaultStartIsInertUnderTests() {
        let service = AudioTriggerService()
        service.start()   // 기본 인자 = VoiceTriggerSettings.shouldStartCapture()
        #expect(service.isCapturing == false)
    }
}

@Suite("유휴 자원 — 20Hz 타이머 틱 0", .serialized)
@MainActor
struct IdleTimerTickTests {

    @Test("타이머 인스턴스가 없으면 20Hz 구독을 하지 않는다")
    func noInstancesMeansNoTicking() {
        let store = TimerStore()
        #expect(store.instances.isEmpty)
        #expect(store.isTicking == false, "유휴 상태 20Hz 틱은 0이어야 한다")
    }

    @Test("활성 인스턴스가 생기면 구독하고, 사라지면 해제한다")
    func tickingFollowsActiveInstances() async {
        let store = TimerStore()
        let preset = TimerPreset(label: "테스트", duration: 60)

        store.addInstance(preset)
        await Task.yield()
        #expect(store.isTicking, "활성 타이머가 있으면 틱이 돌아야 한다")

        guard let id = store.instances.first?.id else {
            Issue.record("인스턴스 생성 실패")
            return
        }
        store.stop(id: id)
        await Task.yield()
        #expect(store.instances.isEmpty)
        #expect(store.isTicking == false, "마지막 타이머가 사라지면 틱도 멈춰야 한다")
    }

    @Test("일시정지된 인스턴스만 남으면 틱을 멈춘다")
    func pausedOnlyStopsTicking() async {
        let store = TimerStore()
        store.addInstance(TimerPreset(label: "일시정지", duration: 60))
        await Task.yield()
        #expect(store.isTicking)

        guard let id = store.instances.first?.id else {
            Issue.record("인스턴스 생성 실패")
            return
        }
        store.pauseResume(id: id)
        await Task.yield()
        #expect(store.isTicking == false, "일시정지 중에는 20Hz 틱이 필요 없다")

        store.pauseResume(id: id)
        await Task.yield()
        #expect(store.isTicking, "재개하면 다시 틱을 돌린다")
    }

    @Test("add/stop을 반복해도 구독이 중복되지 않는다")
    func repeatedCyclesDoNotDuplicateSubscription() async {
        let store = TimerStore()
        let preset = TimerPreset(label: "반복", duration: 30)
        for _ in 0..<5 {
            store.addInstance(preset)
            await Task.yield()
            #expect(store.isTicking)
            if let id = store.instances.first?.id { store.stop(id: id) }
            await Task.yield()
        }
        #expect(store.instances.isEmpty)
        #expect(store.isTicking == false)
    }
}

@Suite("유휴 자원 — 전체 프로세스 스캔 0", .serialized)
@MainActor
struct IdleProcessScanTests {

    @Test("생성만으로는 폴링하지 않는다 — init에서 타이머를 걸지 않는다")
    func creationDoesNotPoll() {
        let monitor = MemoryMonitor(pollingAllowed: true)
        #expect(monitor.isMonitoring == false, "유휴 상태 전체 프로세스 스캔은 0이어야 한다")
        #expect(monitor.activeConsumers.isEmpty)
        #expect(monitor.effectiveInterval == nil)
        #expect(monitor.refreshCount == 0)
    }

    @Test("수요를 등록하면 폴링하고, 모두 해제하면 멈춘다")
    func pollingFollowsDemand() {
        let monitor = MemoryMonitor(pollingAllowed: true)

        monitor.addDemand(.systemInfoTab, interval: 2.0)
        #expect(monitor.isMonitoring)
        #expect(monitor.effectiveInterval == 2.0)

        monitor.removeDemand(.systemInfoTab)
        #expect(monitor.isMonitoring == false)
        #expect(monitor.effectiveInterval == nil)
    }

    @Test("소비자가 둘일 때 한쪽이 사라져도 다른 쪽 수요는 유지된다")
    func demandIsReferenceCounted() {
        let monitor = MemoryMonitor(pollingAllowed: true)
        monitor.addDemand(.dustCompanion, interval: 15.0)
        monitor.addDemand(.systemInfoTab, interval: 2.0)
        #expect(monitor.effectiveInterval == 2.0, "가장 촘촘한 요구를 따른다")

        monitor.removeDemand(.systemInfoTab)
        #expect(monitor.isMonitoring, "컴패니언 수요가 남아 있으면 계속 돈다")
        #expect(monitor.effectiveInterval == 15.0)

        monitor.removeDemand(.dustCompanion)
        #expect(monitor.isMonitoring == false, "마지막 소비자가 사라지면 완전히 멈춘다")
    }

    @Test("같은 소비자를 반복 등록해도 타이머가 중복되지 않는다")
    func repeatedDemandIsIdempotent() {
        let monitor = MemoryMonitor(pollingAllowed: true)
        for _ in 0..<10 { monitor.addDemand(.systemInfoTab, interval: 2.0) }
        #expect(monitor.activeConsumers == [.systemInfoTab])
        #expect(monitor.effectiveInterval == 2.0)

        for _ in 0..<10 { monitor.removeDemand(.systemInfoTab) }
        #expect(monitor.isMonitoring == false)
    }

    @Test("테스트 런타임에서는 수요가 있어도 폴링하지 않는다")
    func testRuntimeNeverPolls() {
        let monitor = MemoryMonitor(pollingAllowed: false)
        monitor.addDemand(.systemInfoTab, interval: 0.01)
        #expect(monitor.isMonitoring == false)
        #expect(monitor.refreshCount == 0)
    }

    @Test("setDemand는 addDemand/removeDemand와 동일하게 동작한다")
    func setDemandMatchesExplicitCalls() {
        let monitor = MemoryMonitor(pollingAllowed: true)
        monitor.setDemand(.systemInfoTab, active: true, interval: 3.0)
        #expect(monitor.effectiveInterval == 3.0)
        monitor.setDemand(.systemInfoTab, active: false)
        #expect(monitor.isMonitoring == false)
    }
}

@Suite("유휴 자원 — 종합", .serialized)
@MainActor
struct IdleResourceAggregateTests {

    /// 완료 조건: "유휴 timer·process scan·audio capture 0"을 한 번에 확인한다.
    @Test("기본 생성된 세 자원이 모두 유휴 0이다")
    func allThreeResourcesIdleByDefault() {
        let audio = AudioTriggerService()
        let timers = TimerStore()
        let memory = MemoryMonitor(pollingAllowed: true)

        #expect(audio.isCapturing == false, "audio capture must be 0")
        #expect(timers.isTicking == false, "20Hz tick must be 0")
        #expect(memory.isMonitoring == false, "process scan must be 0")
        #expect(memory.refreshCount == 0)
    }
}
