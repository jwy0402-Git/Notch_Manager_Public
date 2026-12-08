import Foundation
import Testing

// 텍스트 메시지(v0.1.3 B11) — Mac 엔진 두 개를 루프백 mTLS로 붙여 확인한다. 실제 앱 설정·키체인·기기는 쓰지 않는다.
// 원문 보존(공통 벡터 전부) · 저장 뒤 확인 응답 · 중복 방지 · 신뢰하지 않은 기기 거부 · 가져가기(대기 목록) · 기록 삭제.

private final class MessageDelegate: BridgeServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var arrived: [BridgeMessageRecord] = []
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {}
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {}
    func bridgeDidReceiveMessage(_ record: BridgeMessageRecord) { lock.lock(); arrived.append(record); lock.unlock() }
    var received: [BridgeMessageRecord] { lock.lock(); defer { lock.unlock() }; return arrived }
}

private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

private func makeService(_ name: String, model: String = "XCTest", identity: BridgeIdentity, root: TemporaryDirectory,
                         capabilities: BridgeCapabilitiesDTO? = .mac) -> (BridgeService, MessageDelegate) {
    let delegate = MessageDelegate()
    var configuration = BridgeServiceConfiguration(
        alias: "Test \(name)", deviceModel: model, ports: [0], discoveryEnabled: false,
        dataDirectory: root.url.appendingPathComponent("\(name)-data", isDirectory: true),
        destinationRoot: root.url.appendingPathComponent("\(name)-tray", isDirectory: true))
    configuration.capabilities = capabilities
    return (BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: identity), delegate: delegate), delegate)
}

private func port(of service: BridgeService) -> Int {
    if case .running(let port, _) = service.snapshot.status { return Int(port) }
    return 0
}

private func device(_ identity: BridgeIdentity, alias: String, model: String? = nil, port: Int) -> BridgeDevice {
    BridgeDevice(fingerprint: identity.fingerprint, alias: alias, deviceModel: model, address: "127.0.0.1", port: port, lastSeen: Date(), isTrusted: true)
}

private struct MessageVectors: Decodable {
    struct Vector: Decodable { let name: String; let body: String; let bytes: Int; let sha256: String }
    let maxTextBytes: Int
    let vectors: [Vector]

    static func load() throws -> MessageVectors {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NotchBridge_Shared/contracts/message_vectors.json")
        return try JSONDecoder().decode(MessageVectors.self, from: Data(contentsOf: url))
    }
}

@Suite("NotchBridge — 텍스트 메시지 (v0.1.3 B11)", .serialized)
struct NotchBridgeMessageCoreTests {
    @Test("공통 벡터: 바이트 수·SHA-256이 Rust·Kotlin과 같고, JSON을 거쳐도 본문이 바이트 단위로 같다")
    func sharedVectorsSurviveJSON() throws {
        let vectors = try MessageVectors.load()
        #expect(vectors.maxTextBytes == BridgeMessageConstants.maxTextBytes && vectors.vectors.count >= 12)
        for vector in vectors.vectors {
            #expect(vector.body.utf8.count == vector.bytes, "\(vector.name)")
            #expect(BridgeMessageConstants.sha256(vector.body) == vector.sha256, "\(vector.name)")
            let dto = BridgeMessageDTO(id: UUID().uuidString.lowercased(), body: vector.body, createdAt: 1, senderAlias: "a")
            let back = try BridgeJSON.decoder().decode(BridgeMessageDTO.self, from: BridgeJSON.encoder().encode(dto))
            #expect(Array(back.body.utf8) == Array(vector.body.utf8), "\(vector.name)")
            #expect(BridgeMessageRules.validate(back) == nil, "\(vector.name)")
        }
    }

    @Test("검사: 크기·해시가 맞지 않거나 상한을 넘으면 거부한다(자르지 않는다). 딱 상한은 받는다")
    func validation() {
        var dto = BridgeMessageDTO(id: "m-1", body: "hello\n", createdAt: 1, senderAlias: "a")
        #expect(BridgeMessageRules.validate(dto) == nil)
        dto.body += " "
        #expect(BridgeMessageRules.validate(dto) == .sizeMismatch)
        dto.bytes += 1
        #expect(BridgeMessageRules.validate(dto) == .checksumMismatch)
        #expect(BridgeMessageRules.validate(BridgeMessageDTO(id: "m", body: String(repeating: "가", count: BridgeMessageConstants.maxTextBytes / 3 + 1), createdAt: 1, senderAlias: "")) == .tooLarge)
        #expect(BridgeMessageRules.validate(BridgeMessageDTO(id: "m", body: String(repeating: "a", count: BridgeMessageConstants.maxTextBytes), createdAt: 1, senderAlias: "")) == nil)
        #expect(BridgeMessageRules.validate(BridgeMessageDTO(id: "m", body: "", createdAt: 1, senderAlias: "")) == .empty)
        #expect(BridgeMessageRules.validate(BridgeMessageDTO(id: "../etc", body: "x", createdAt: 1, senderAlias: "")) == .invalidID)
        #expect(BridgeMessageRules.sendProblem("  ") == nil)   // 공백뿐인 글도 그대로 보낸다
        #expect(BridgeMessageRules.sendProblem("") == .empty)
    }

    @Test("Mac ↔ Mac: 모든 벡터가 바이트 단위로 같게 도착하고, 받는 쪽이 저장한 뒤에만 '받음'이 된다")
    func roundTripKeepsEveryVector() async throws {
        let root = TemporaryDirectory("bridge-msg"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root)
        let (sender, _) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trust(device(BridgeFixtures.identityB, alias: "보내는 Mac", port: port(of: sender)))
        sender.trust(device(BridgeFixtures.identityA, alias: "받는 Mac", port: port(of: receiver)))

        let vectors = try MessageVectors.load().vectors
        for vector in vectors {
            guard case .success(let id) = sender.messages.send(body: vector.body, title: vector.name, to: BridgeFixtures.identityA.fingerprint) else {
                Issue.record("보내기 시작 실패: \(vector.name)"); continue
            }
            #expect(await waitUntil { sender.messages.store.record(id: id)?.state.isInFlight == false }, "\(vector.name)")
            let sent = try #require(sender.messages.store.record(id: id))
            #expect(sent.state == .receivedAndPersisted && sent.route == "local" && sent.ackedAt != nil, "\(vector.name): \(sent.error ?? "")")
            let got = try #require(receiver.messages.store.record(id: id), "\(vector.name)")
            #expect(Array(got.body.utf8) == Array(vector.body.utf8), "\(vector.name)")
            #expect(got.sha256 == vector.sha256 && got.bytes == vector.bytes && got.direction == .incoming && got.state == .received)
            #expect(got.peerAlias == "보내는 Mac" && got.title == vector.name)
        }
        #expect(receiverDelegate.received.count == vectors.count)
        // 파일로 다시 읽어도 원문 그대로다(기록은 전송 기록과 다른 파일).
        let reopened = BridgeMessageStore(fileURL: root.url.appendingPathComponent("receiver-data/messages.json"))
        #expect(reopened.all.count == vectors.count)
        #expect(reopened.all.allSatisfy { record in vectors.contains { $0.sha256 == record.sha256 && Array($0.body.utf8) == Array(record.body.utf8) } })
        #expect(receiver.history.all.isEmpty && sender.history.all.isEmpty)
    }

    @Test("재시도는 중복 저장하지 않고, 신뢰하지 않거나 해제된 기기·같은 id의 다른 본문은 거부한다")
    func retryDeduplicatesAndUntrustedIsRefused() async throws {
        let root = TemporaryDirectory("bridge-msg-retry"); defer { root.remove() }
        let (receiver, _) = makeService("receiver", identity: BridgeFixtures.identityA, root: root)
        let (sender, _) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        sender.trust(device(BridgeFixtures.identityA, alias: "받는 Mac", port: port(of: receiver)))
        let to = BridgeFixtures.identityA.fingerprint

        guard case .success(let id) = sender.messages.send(body: "신뢰 전", to: to) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { sender.messages.store.record(id: id)?.state == .failed })
        #expect(sender.messages.store.record(id: id)?.error == "UNTRUSTED_DEVICE" && receiver.messages.store.all.isEmpty)

        receiver.trust(device(BridgeFixtures.identityB, alias: "보내는 Mac", port: port(of: sender)))
        #expect(sender.messages.retry(id: id))
        #expect(await waitUntil { sender.messages.store.record(id: id)?.state == .receivedAndPersisted })
        #expect(sender.messages.store.record(id: id)?.retryCount == 1 && receiver.messages.store.all.count == 1)

        // 같은 id를 한 번 더(확인 응답을 못 받은 경우의 재시도) → 중복 표시만, 저장은 한 번.
        let again = receiver.messages.accept(BridgeMessageDTO(id: id, body: "신뢰 전", createdAt: 1, senderAlias: "x"), from: BridgeFixtures.identityB.fingerprint, route: "local")
        #expect((try? again.get())?.duplicate == true && receiver.messages.store.all.count == 1)
        // 같은 id에 다른 본문 → 거부, 기존 본문은 그대로.
        let forged = receiver.messages.accept(BridgeMessageDTO(id: id, body: "바뀐 본문", createdAt: 1, senderAlias: "x"), from: BridgeFixtures.identityB.fingerprint, route: "local")
        #expect(forged == .failure(.conflict) && receiver.messages.store.record(id: id)?.body == "신뢰 전")
        // 상한 초과는 보내지 않는다.
        #expect(sender.messages.send(body: String(repeating: "a", count: BridgeMessageConstants.maxTextBytes + 1), to: to) == .failure(.tooLarge))
        #expect(sender.messages.send(body: "", to: to) == .failure(.empty))
        #expect(sender.messages.send(body: "x", to: String(repeating: "AB", count: 32)) == .failure(.untrusted))

        receiver.untrust(BridgeFixtures.identityB.fingerprint)
        guard case .success(let after) = sender.messages.send(body: "해제 뒤", to: to) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { sender.messages.store.record(id: after)?.state == .failed })
        #expect(sender.messages.store.record(id: after)?.error == "UNTRUSTED_DEVICE" && receiver.messages.store.all.count == 1)
        // 기록 지우기는 메시지 기록만 지운다.
        #expect(sender.messages.remove(ids: [after, "없는 id"]) == [after])
    }

    @Test("닿지 않는 Windows에는 대기 목록에 두고, 가져가서 확인하면 '받음'이 된다. 그 밖의 기기는 실패로 둔다")
    func unreachableWindowsPeerPullsFromTheOutbox() async throws {
        let root = TemporaryDirectory("bridge-msg-pull"); defer { root.remove() }
        let (mac, _) = makeService("mac", identity: BridgeFixtures.identityA, root: root)
        let (pc, _) = makeService("pc", identity: BridgeFixtures.identityB, root: root)
        try mac.start(); defer { mac.stop() }
        try pc.start(); defer { pc.stop() }
        // Mac이 아는 PC 주소는 닫힌 포트다(들어오는 연결이 막힌 PC).
        mac.trust(device(BridgeFixtures.identityB, alias: "회사 PC", model: "Windows PC", port: 1))
        pc.trust(device(BridgeFixtures.identityA, alias: "MacBook", port: port(of: mac)))
        let body = "가져가기로 받는 글\n\t둘째 줄 "
        guard case .success(let id) = mac.messages.send(body: body, to: BridgeFixtures.identityB.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { mac.messages.store.record(id: id)?.state == .queued })

        // PC 역할: Mac의 대기 목록을 읽고(신뢰한 기기의 mTLS) 저장한 뒤 확인을 보낸다 — Rust 엔진의 `pull_messages`와 같은 순서.
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        let outbox = try await client.getExtension(host: "127.0.0.1", port: port(of: mac), fingerprint: BridgeFixtures.identityA.fingerprint, path: BridgeMessageConstants.outboxPath, timeout: 10)
        let offered = try BridgeJSON.decoder().decode(BridgeMessageOutboxDTO.self, from: outbox.body).messages
        #expect(outbox.status == 200 && offered.map(\.id) == [id] && Array(offered[0].body.utf8) == Array(body.utf8))
        let ack = try pc.messages.accept(offered[0], from: BridgeFixtures.identityA.fingerprint, route: "local-pull").get()
        let reply = try await client.postExtension(host: "127.0.0.1", port: port(of: mac), fingerprint: BridgeFixtures.identityA.fingerprint,
                                                   path: BridgeMessageConstants.ackPath, body: BridgeJSON.encoder().encode(ack), timeout: 10)
        #expect(reply.status == 200)
        #expect(mac.messages.store.record(id: id)?.state == .receivedAndPersisted && mac.messages.store.record(id: id)?.route == "local-pull")
        #expect(pc.messages.store.record(id: id)?.body == body)
        // 확인된 것은 목록에서 빠진다. 대기 중인 것은 취소할 수 있다.
        guard case .success(let second) = mac.messages.send(body: "취소할 글", to: BridgeFixtures.identityB.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { mac.messages.store.record(id: second)?.state == .queued })
        #expect(mac.messages.cancel(id: second))
        let empty = try await client.getExtension(host: "127.0.0.1", port: port(of: mac), fingerprint: BridgeFixtures.identityA.fingerprint, path: BridgeMessageConstants.outboxPath, timeout: 10)
        #expect(try BridgeJSON.decoder().decode(BridgeMessageOutboxDTO.self, from: empty.body).messages.isEmpty)
    }

    @Test("이전 버전 상대(기능 없음)는 404 — 보낸 쪽은 '상대가 지원하지 않음'으로 남긴다. 능력 광고에 메시지 계약이 있다")
    func olderPeerIsReportedAsUnsupported() async throws {
        let root = TemporaryDirectory("bridge-msg-old"); defer { root.remove() }
        let (old, _) = makeService("old", identity: BridgeFixtures.identityA, root: root, capabilities: nil)
        let (sender, _) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try old.start(); defer { old.stop() }
        try sender.start(); defer { sender.stop() }
        old.trust(device(BridgeFixtures.identityB, alias: "보내는 Mac", port: port(of: sender)))
        sender.trust(device(BridgeFixtures.identityA, alias: "옛 기기", port: port(of: old)))
        guard case .success(let id) = sender.messages.send(body: "x", to: BridgeFixtures.identityA.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { sender.messages.store.record(id: id)?.state == .failed })
        #expect(sender.messages.store.record(id: id)?.error == "MESSAGE_UNSUPPORTED")
        #expect(BridgeCapabilitiesDTO.mac.supportsMessages && BridgeCapabilitiesDTO.mac.maxTextBytes == 1 << 20 && BridgeCapabilitiesDTO.mac.messageAck)
        let legacy = try BridgeJSON.decoder().decode(BridgeCapabilitiesDTO.self, from: Data(#"{"protocol":"notchbridge","version":1,"folderManifest":1}"#.utf8))
        #expect(!legacy.supportsMessages && legacy.supportsFolders)
    }

    @Test("경로 이름: 같은 서브넷의 인터페이스가 USB 테더링·Thunderbolt면 usb, Wi-Fi·유선 랜은 local. 케이블만으로는 USB가 아니다")
    func routeNamesFollowTheInterface() {
        func ip(_ text: String) -> UInt32 { BridgeRoute.ipv4(text)! }
        let interfaces = [
            BridgeInterface(name: "en0", displayName: "Wi-Fi", address: ip("172.30.1.97"), netmask: ip("255.255.255.0")),
            BridgeInterface(name: "bridge0", displayName: "Thunderbolt Bridge", address: ip("169.254.10.2"), netmask: ip("255.255.0.0")),
            BridgeInterface(name: "en7", displayName: "Galaxy S25 Ultra", address: ip("192.168.42.50"), netmask: ip("255.255.255.0")),
            BridgeInterface(name: "en8", displayName: "USB 10/100/1000 LAN", address: ip("10.0.0.5"), netmask: ip("255.255.255.0")),
        ]
        #expect(BridgeRoute.route(forHost: "172.30.1.38", interfaces: interfaces) == "local")
        #expect(BridgeRoute.route(forHost: "169.254.77.1", interfaces: interfaces) == "usb")
        #expect(BridgeRoute.route(forHost: "192.168.42.129", interfaces: interfaces) == "usb")
        #expect(BridgeRoute.route(forHost: "10.0.0.9", interfaces: interfaces) == "local")   // USB로 꽂은 유선 랜 어댑터는 같은 네트워크다
        #expect(BridgeRoute.route(forHost: "8.8.8.8", interfaces: interfaces) == "local")
        #expect(BridgeRoute.route(forHost: "이름", interfaces: interfaces) == "local")
        #expect(BridgeRoute.transport(name: "en9", displayName: "RNDIS/Ethernet Gadget") == "usb")
        #expect(BridgeRoute.label("usb") == "USB" && BridgeRoute.label("local-pull") == "같은 네트워크" && BridgeRoute.label(nil).isEmpty)
        // 실제 시스템 조회는 죽지 않고 목록을 돌려준다(값은 이 Mac의 구성에 따른다).
        #expect(BridgeRoute.route(forHost: "127.0.0.1") == "local")
    }
}
