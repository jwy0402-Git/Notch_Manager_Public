import Foundation
import Testing
@testable import Notch_Management

// 텍스트 메시지(v0.1.3 B11) — 화면용 규칙: 상태 문구, 방향 문장, 알림 문구(본문을 싣지 않는다).
// 엔진의 송수신·원문 보존은 Core 시험(NotchBridgeMessageCoreTests)이 맡는다.

@MainActor
@Suite("NotchBridge 텍스트 — 화면 규칙 (v0.1.3 B11)")
struct NotchBridgeMessageAppTests {
    private func record(_ direction: BridgeMessageDirection, _ state: BridgeMessageState, error: String? = nil, body: String = "첫 줄\n둘째 줄") -> BridgeMessageRecord {
        BridgeMessageRecord(id: UUID().uuidString.lowercased(), direction: direction, peerFingerprint: "AA", peerAlias: "Galaxy", title: nil, body: body,
                            bytes: body.utf8.count, sha256: BridgeMessageConstants.sha256(body), createdAt: 1_795_374_304_000, sentAt: nil,
                            ackedAt: 1_795_374_305_000, route: "local", state: state, retryCount: 0, error: error)
    }

    @Test("상태 문구: 받음·상대가 받음은 평상시, 가져가기 대기는 행동 필요, 실패·도착 확인 안 됨은 문제 — 원인을 말한다")
    func statePresentation() {
        #expect(BridgeMessagePresentation.state(record(.incoming, .received)).text == "받음")
        let delivered = BridgeMessagePresentation.state(record(.outgoing, .receivedAndPersisted))
        #expect(delivered.text == "상대가 받음" && !delivered.isProblem && !delivered.needsAction)
        let queued = BridgeMessagePresentation.state(record(.outgoing, .queued))
        #expect(queued.needsAction && !queued.isProblem)
        let unknown = BridgeMessagePresentation.state(record(.outgoing, .unknownDelivery))
        #expect(unknown.isProblem && unknown.text.contains("중복되지 않습니다"))
        let failed = BridgeMessagePresentation.state(record(.outgoing, .failed, error: "MESSAGE_UNSUPPORTED"))
        #expect(failed.isProblem && failed.text.contains("업데이트"))
        #expect(BridgeMessagePresentation.failure("DEVICE_OFFLINE").contains("닿지 않습니다"))
        #expect(BridgeMessagePresentation.failure(nil) == "실패")
    }

    @Test("방향은 문장에 들어간다. 미리보기는 첫 번째 비어 있지 않은 줄이고 본문은 그대로다")
    func sentenceAndPreview() {
        #expect(BridgeMessagePresentation.sentence(record(.outgoing, .receivedAndPersisted), peer: "Windows PC") == "Windows PC(으)로 보냄")
        #expect(BridgeMessagePresentation.sentence(record(.incoming, .received), peer: "Galaxy") == "Galaxy에서 받음")
        let padded = record(.incoming, .received, body: "\n   \n\t  들여쓴 첫 줄  \n둘째")
        #expect(padded.preview == "들여쓴 첫 줄")
        #expect(padded.body == "\n   \n\t  들여쓴 첫 줄  \n둘째")
        #expect(padded.listedAt == Date(timeIntervalSince1970: 1_795_374_305))
    }

    @Test("알림에는 보낸 기기와 크기만 — 본문을 싣지 않는다")
    func notificationCarriesNoBody() {
        let text = BridgeMessageNotifier.content(from: "Windows PC", bytes: 22_872)
        #expect(text.title == "텍스트를 받았습니다")
        #expect(text.body.contains("Windows PC") && text.body.contains("KB"))
        #expect(!text.body.contains("감사 보고서"))
    }

    @Test("꺼져 있으면 보내지 않고 이유를 말한다. 기록은 비어 있다")
    func sendingWhileOffExplains() {
        let defaults = UserDefaults(suiteName: "b11-msg-\(UUID().uuidString)")!
        let bridge = NotchBridgeController(defaults: defaults)
        let device = BridgeDevice(fingerprint: "AA", alias: "Galaxy", address: "10.0.0.2", port: 53317, isTrusted: true)
        #expect(bridge.sendText("본문", to: device) == "NotchBridge가 꺼져 있습니다.")
        #expect(bridge.messages.isEmpty && bridge.unreadMessages == 0)
    }
}
