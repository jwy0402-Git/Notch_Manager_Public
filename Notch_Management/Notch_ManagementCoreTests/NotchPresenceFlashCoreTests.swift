import Foundation
import Testing

// 기기 연결·해제 섬광 판정(v0.1.3 B13 실기 수리 2차) — 화면 없이 규칙만 확인한다(실제 노치에서 보이는지는 실기).
@Suite("노치 섬광 — 기기 연결·해제 판정")
struct NotchPresenceFlashCoreTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let names = ["PC": "Windows PC", "GX": "Galaxy", "MB": "MacBook"]

    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    @Test("앱 시작·잠자기 해제 직후에는 지금 상태를 기준으로만 잡는다(섬광 없음)")
    func quietBaseline() {
        var tracker = NotchPresenceTracker()
        tracker.silence(until: at(8))
        #expect(tracker.update(["PC": .cable, "GX": .lan], names: names, now: at(1)) == nil)
        #expect(tracker.update(["PC": .cable, "GX": .lan], names: names, now: at(9)) == nil, "바뀐 것이 없으면 조용하다")
        #expect(tracker.update(["PC": .cable, "GX": .lan, "MB": .remote], names: names, now: at(10))?.caption == "MacBook · 원격 연결됨")
    }

    @Test("꽂으면 바로 약한 '감지' 신호, PC가 응답하면 연결 섬광 — 케이블만으로 연결이라 하지 않는다")
    func replugDetectsThenConnects() {
        var tracker = NotchPresenceTracker()
        let detected = tracker.update(["PC": .checking], names: names, now: at(0))
        #expect(detected?.kind == .detected && detected?.caption == "케이블 감지 · 확인 중")
        let connected = tracker.update(["PC": .cable], names: names, now: at(20))
        #expect(connected?.kind == .connected && connected?.caption == "Windows PC · 케이블 연결됨")
        #expect(tracker.update(["PC": .cable], names: names, now: at(22)) == nil)
    }

    @Test("뽑으면 1초 그대로인지 본 뒤 해제 섬광, 그 사이 돌아오면 아무것도 없다")
    func unplugIsConfirmedAfterAShortHold() {
        var tracker = NotchPresenceTracker()
        _ = tracker.update(["PC": .cable], names: names, now: at(0))
        #expect(tracker.update([:], names: names, now: at(10)) == nil)
        #expect(tracker.nextDue() == at(11))
        #expect(tracker.due([:], now: at(10.5)) == nil)
        let lost = tracker.due([:], now: at(11.1))
        #expect(lost?.kind == .disconnected && lost?.caption == "Windows PC · 케이블 연결 해제")
        #expect(tracker.nextDue() == nil)

        // 짧게 끊겼다 이어짐: 알리지 않는다.
        _ = tracker.update(["PC": .cable], names: names, now: at(30))
        #expect(tracker.update([:], names: names, now: at(40)) == nil)
        #expect(tracker.update(["PC": .cable], names: names, now: at(40.5)) == nil)
        #expect(tracker.due(["PC": .cable], now: at(41.2)) == nil)
    }

    @Test("4차 수리: 케이블이 꽂힌 채 PC가 조용해지면 '케이블 연결 해제'가 아니라 5초 뒤 '응답 없음', 그 사이 돌아오면 아무것도 없다")
    func aQuietPCIsNotAnUnplug() {
        var tracker = NotchPresenceTracker()
        _ = tracker.update(["PC": .cable], names: names, now: at(0))
        #expect(tracker.update(["PC": .checking], names: names, now: at(40)) == nil)
        #expect(tracker.due(["PC": .checking], now: at(41.2)) == nil, "1초 만에 해제라고 하지 않는다")
        let quiet = tracker.due(["PC": .checking], now: at(45.1))
        #expect(quiet?.kind == .silent && quiet?.caption == "Windows PC · 응답 없음(케이블은 꽂혀 있음)")
        #expect(tracker.isChecking)
        #expect(tracker.update(["PC": .cable], names: names, now: at(60))?.caption == "Windows PC · 케이블 연결됨")

        // 5초 안에 다시 응답하면 아무것도 띄우지 않는다.
        #expect(tracker.update(["PC": .checking], names: names, now: at(100)) == nil)
        #expect(tracker.update(["PC": .cable], names: names, now: at(103)) == nil)
        #expect(tracker.due(["PC": .cable], now: at(106)) == nil)
        // 진짜로 뽑으면(링크가 빠져 목록에서 사라짐) 1초 뒤 케이블 해제.
        #expect(tracker.update([:], names: names, now: at(120)) == nil)
        #expect(tracker.due([:], now: at(121.1))?.caption == "Windows PC · 케이블 연결 해제")
    }

    @Test("케이블을 뽑았는데 같은 네트워크로는 닿으면 '케이블 해제', 원격이 끊겨도 같은 네트워크로 닿으면 알리지 않는다")
    func downgradesAreCableLossOnly() {
        var tracker = NotchPresenceTracker()
        _ = tracker.update(["PC": .cable, "MB": .remote], names: names, now: at(0))
        #expect(tracker.update(["PC": .lan, "MB": .lan], names: names, now: at(10)) == nil)
        let lost = tracker.due(["PC": .lan, "MB": .lan], now: at(11.1))
        #expect(lost?.caption == "Windows PC · 케이블 연결 해제", "케이블 해제만 알린다")
        #expect(tracker.due(["PC": .lan, "MB": .lan], now: at(15.1)) == nil, "원격이 끊겼지만 같은 네트워크로 닿는다")
    }

    @Test("같은 네트워크 해제는 알리지 않는다(사용자 결정), 원격 해제는 5초 그대로일 때 알린다")
    func lanLossIsSilentRemoteLossWaitsFiveSeconds() {
        var tracker = NotchPresenceTracker()
        #expect(tracker.update(["GX": .lan], names: names, now: at(0))?.caption == "Galaxy · 연결됨")
        #expect(tracker.update([:], names: names, now: at(5)) == nil)
        #expect(tracker.due([:], now: at(100)) == nil && tracker.nextDue() == nil)

        _ = tracker.update(["MB": .remote], names: names, now: at(200))
        _ = tracker.update([:], names: names, now: at(210))
        #expect(tracker.due([:], now: at(214)) == nil)
        #expect(tracker.due([:], now: at(215.1))?.caption == "MacBook · 원격 연결 해제")
    }

    @Test("동시에 이어진 기기는 한 번에('외 n대'), USB가 가장 먼저 — 같은 알림은 3초 안에 되풀이하지 않는다")
    func simultaneousChangesMergeAndRepeatsAreDamped() {
        var tracker = NotchPresenceTracker()
        let both = tracker.update(["PC": .cable, "GX": .usb], names: names, now: at(0))
        #expect(both?.kind == .connected && both?.path == .usb && both?.names == ["Galaxy", "Windows PC"])
        #expect(both?.caption == "Galaxy 외 1대 · USB 케이블 연결됨")
        _ = tracker.update(["GX": .usb], names: names, now: at(0.5))
        _ = tracker.due(["GX": .usb], now: at(1.6))
        #expect(tracker.update(["PC": .cable, "GX": .usb], names: names, now: at(2)) == nil, "3초 안의 같은 연결 알림은 되풀이하지 않는다")
        _ = tracker.update(["GX": .usb], names: names, now: at(10))
        _ = tracker.due(["GX": .usb], now: at(11.1))
        #expect(tracker.update(["PC": .cable, "GX": .usb], names: names, now: at(12))?.caption == "Windows PC · 케이블 연결됨")
    }
}
