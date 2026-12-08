import Foundation
import Testing

// 텍스트 받음·보냄을 노치 테두리 빛으로 알린다(v0.1.3 B13 — 사용자 요청: 파일처럼 텍스트도). 본문은 쓰지 않는다.
@Suite("노치 Glow — 텍스트 받음·보냄")
struct NotchMessageActivityCoreTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(_ id: String, _ direction: BridgeMessageDirection, _ state: BridgeMessageState) -> BridgeMessageRecord {
        BridgeMessageRecord(id: id, direction: direction, peerFingerprint: "AA", peerAlias: "Windows PC", title: nil, body: "본문은 알림에 쓰지 않는다",
                            bytes: 10, sha256: "", createdAt: 1, sentAt: nil, ackedAt: nil, route: nil, state: state)
    }

    @Test("처음 들어온 목록은 기준만, 새로 받은 글·상대가 저장한 보낸 글·보내기 실패만 알린다")
    func eventsFollowRealTransitions() {
        let old = record("old", .incoming, .received)
        #expect(NotchMessageActivity.events([old], previous: nil, now: now).isEmpty, "앱을 켤 때의 기존 기록으로는 알리지 않는다")
        var states: [String: BridgeMessageState] = ["old": .received]

        let incoming = record("in-1", .incoming, .received)
        let received = NotchMessageActivity.events([old, incoming], previous: states, now: now)
        #expect(received.map(\.kind) == [.textReceived] && received.first?.detail == "Windows PC에서")
        #expect(!(received.first?.detail.contains("본문") ?? true))
        states["in-1"] = .received

        let sending = record("out-1", .outgoing, .sending)
        #expect(NotchMessageActivity.events([old, incoming, sending], previous: states, now: now).isEmpty, "보내는 중은 알리지 않는다")
        states["out-1"] = .sending
        let acked = record("out-1", .outgoing, .receivedAndPersisted)
        #expect(NotchMessageActivity.events([old, incoming, acked], previous: states, now: now).map(\.kind) == [.textSent])
        states["out-1"] = .receivedAndPersisted
        #expect(NotchMessageActivity.events([old, incoming, acked], previous: states, now: now).isEmpty, "같은 상태로는 되풀이하지 않는다")

        states["out-2"] = .connecting
        let failed = NotchMessageActivity.events([record("out-2", .outgoing, .failed)], previous: states, now: now)
        #expect(failed.map(\.kind) == [.failed] && failed.first?.detail == "텍스트 보내기 실패")
    }

    @Test("텍스트 빛은 8초 동안 보이고(앞 70% 밝게) 끝 무렵 사라진다 — 진행 중인 전송보다 잠깐 앞에 보인다")
    func textGlowIsShortAndVisibleOverTransfers() {
        #expect(NotchActivityResolver.expiry(for: .textReceived, from: now) == now.addingTimeInterval(8))
        #expect(NotchActivityKind.textReceived.priority > NotchActivityKind.fileReceiving.priority)
        #expect(NotchGlowMath.animates(kind: .textSent, mode: .steady))
        #expect(NotchGlowMath.level(kind: .textSent, mode: .orbit, elapsed: 0.5, period: 2) == 1)
        #expect(NotchGlowMath.level(kind: .textSent, mode: .orbit, elapsed: 5.5, period: 2) == 1, "앞 70%는 밝게")
        #expect(NotchGlowMath.level(kind: .textSent, mode: .orbit, elapsed: 7.9, period: 2) < 0.1)
        let transfer = NotchActivityEntry(id: "t", kind: .fileReceiving, startedAt: now, expiresAt: nil, progress: 0.5, detail: "")
        let text = NotchActivityEntry(id: "m", kind: .textReceived, startedAt: now, expiresAt: now.addingTimeInterval(3), progress: nil, detail: "")
        #expect(NotchActivityResolver.current([transfer, text], now: now.addingTimeInterval(1))?.kind == .textReceived)
        #expect(NotchActivityResolver.current([transfer, text], now: now.addingTimeInterval(3.1))?.kind == .fileReceiving, "이 항목은 3초 만료로 만든 것")
        #expect(NotchGlowSettings().profile(for: .textReceived).color == .violet)
    }

    @Test("은은한 빛(사용자: 단색이라 촌스럽다): 색마다 기본·이웃·반대쪽 이웃·밝은 색 네 가지 — 첫 색은 기본색 그대로라 뜻이 읽힌다")
    func everyGlowColorHasAFourStopPalette() {
        for color in NotchGlowColor.allCases {
            let p = color.palette
            #expect(p.count == 4, "\(color)")
            #expect(p[0] == color.rgb, "\(color): 첫 색은 기본색")
            let brightness = { (c: (Double, Double, Double)) in c.0 + c.1 + c.2 }
            #expect(brightness(p[3]) >= brightness(p[0]) - 0.01, "\(color): 마지막은 밝은 색(심·꼬리)")
        }
    }
}
