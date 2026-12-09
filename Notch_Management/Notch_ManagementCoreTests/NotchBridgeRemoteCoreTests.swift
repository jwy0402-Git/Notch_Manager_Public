import Foundation
import Testing

// v0.1.3 Build 1 — NotchBridge for Windows · Native Remote Connectivity의 Mac Core 쪽.
// 신뢰 게이트(해제·원격·공인 주소), 신뢰 기록 호환, helper JSON 줄 계약, 원격 경로 선택을 확인한다.
// 네트워크는 루프백만 쓴다(Windows·실제 NAT는 여기서 증명하지 않는다).

private final class RemoteRecorder: BridgeServiceDelegate, @unchecked Sendable {
    let lock = NSLock()
    private var latest = BridgeSnapshot()
    var autoAccept = false
    weak var service: BridgeService?
    private(set) var prompts = 0
    private var finalized: [URL] = []

    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
        lock.lock()
        let fresh = snapshot.pendingIncoming != nil && latest.pendingIncoming?.id != snapshot.pendingIncoming?.id
        latest = snapshot
        if fresh { prompts += 1 }
        lock.unlock()
        if fresh, autoAccept, let id = snapshot.pendingIncoming?.id {
            let service = self.service
            DispatchQueue.global().async { service?.resolveIncoming(id: id, decision: .acceptOnce) }
        }
    }

    func bridgeDidFinalizeFile(at url: URL, from alias: String) { lock.lock(); finalized.append(url); lock.unlock() }

    var snapshot: BridgeSnapshot { lock.lock(); defer { lock.unlock() }; return latest }
    var promptCount: Int { lock.lock(); defer { lock.unlock() }; return prompts }
    var files: [URL] { lock.lock(); defer { lock.unlock() }; return finalized }
}

private func waitFor(_ timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

private func service(_ name: String, _ identity: BridgeIdentity, _ root: TemporaryDirectory, autoAccept: Bool = false,
                     loopbackPrompt: Bool = false) -> (BridgeService, RemoteRecorder) {
    let recorder = RemoteRecorder()
    recorder.autoAccept = autoAccept
    var configuration = BridgeServiceConfiguration(
        alias: "Remote \(name)", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
        dataDirectory: root.url.appendingPathComponent("\(name)-data", isDirectory: true),
        destinationRoot: root.url.appendingPathComponent("\(name)-tray", isDirectory: true), approvalTimeout: 30)
    configuration.allowsUntrustedLoopbackPrompt = loopbackPrompt
    let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: identity), delegate: recorder)
    recorder.service = service
    return (service, recorder)
}

private func portOf(_ service: BridgeService) -> Int { Int(service.listeningPort ?? 0) }

@Suite("v0.1.3 — 신뢰 게이트·신뢰 기록")
struct BridgeTrustGateTests {
    @Test("받기 게이트: 해제 → 거부, 신뢰 → 승인 창, 같은 LAN 미신뢰(Galaxy·LocalSend) → 승인 창, 원격 터널·공인 주소 미신뢰 → 거부")
    func receiveGateRules() {
        #expect(BridgeService.receiveGate(trusted: false, revoked: true, address: "192.168.0.5", allowLoopbackPrompt: true) == .reject("Device revoked"))
        #expect(BridgeService.receiveGate(trusted: true, revoked: false, address: "127.0.0.1", allowLoopbackPrompt: false) == .prompt)
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "192.168.0.23", allowLoopbackPrompt: false) == .prompt)
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "172.20.10.2", allowLoopbackPrompt: false) == .prompt)
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "fe80::1c2b", allowLoopbackPrompt: false) == .prompt)
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "127.0.0.1", allowLoopbackPrompt: false) == .reject("Pairing required"))
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "203.0.113.9", allowLoopbackPrompt: false) == .reject("Pairing required"))
        #expect(BridgeService.receiveGate(trusted: false, revoked: false, address: "127.0.0.1", allowLoopbackPrompt: true) == .prompt, "QA emulator only")
    }

    @Test("주소 분류: 사설 LAN만 true(루프백·CGNAT·공인은 false)")
    func privateLANClassification() {
        for lan in ["10.0.0.2", "192.168.43.1", "172.16.0.1", "172.31.255.1", "169.254.3.4", "fd7a:115c::1", "fe80::1"] {
            #expect(BridgeAddress.isPrivateLAN(lan), "\(lan)")
        }
        for other in ["127.0.0.1", "::1", "100.64.1.2", "8.8.8.8", "172.32.0.1", "2001:db8::1", "not-an-ip"] {
            #expect(!BridgeAddress.isPrivateLAN(other), "\(other)")
        }
    }

    @Test("이전 trusted-devices.json(Galaxy 항목, 새 필드 없음)이 그대로 신뢰로 읽힌다")
    func legacyTrustFileDecodes() throws {
        let root = TemporaryDirectory("trust-legacy"); defer { root.remove() }
        let legacy = #"[{"alias":"Galaxy S25 Ultra","deviceModel":"SM-S938N","deviceType":"mobile","fingerprint":"AB12","lastAddress":"192.168.0.23","lastPort":53317,"trustedAt":784000000}]"#
        try Data(legacy.utf8).write(to: root.file("trusted-devices.json"))
        let store = BridgeTrustStore(fileURL: root.file("trusted-devices.json"))
        #expect(store.isTrusted("ab12"))
        #expect(!store.isRevoked("AB12"))
        #expect(store.device("AB12")?.isRemoteEnrolled == false)
        #expect(store.device("AB12")?.lastAddress == "192.168.0.23")
    }

    @Test("신뢰 해제 = 폐기 표시(항목 유지, 저장됨, 주소 갱신 안 함) → 다시 신뢰하면 풀린다")
    func revokeKeepsRecordAndBlocks() {
        let root = TemporaryDirectory("trust-revoke"); defer { root.remove() }
        let store = BridgeTrustStore(fileURL: root.file("t.json"))
        store.trust(BridgeTrustedDevice(fingerprint: "CAFE", alias: "Windows PC", deviceModel: "Windows PC", deviceType: .desktop,
                                        lastAddress: "192.168.0.9", lastPort: 53317, trustedAt: Date(), platform: "windows", remoteEnrolled: true))
        store.untrust("cafe")
        let reloaded = BridgeTrustStore(fileURL: root.file("t.json"))
        #expect(!reloaded.isTrusted("CAFE") && reloaded.isRevoked("CAFE"))
        #expect(reloaded.device("CAFE")?.isRemoteEnrolled == false)
        reloaded.updateAddress(fingerprint: "CAFE", address: "10.9.9.9", port: 1)
        #expect(reloaded.device("CAFE")?.lastAddress == "192.168.0.9", "a revoked device's address is not refreshed")
        reloaded.trust(BridgeTrustedDevice(fingerprint: "CAFE", alias: "Windows PC", deviceModel: nil, deviceType: .desktop,
                                           lastAddress: nil, lastPort: nil, trustedAt: Date()))
        #expect(reloaded.isTrusted("CAFE") && !reloaded.isRevoked("CAFE"))
    }
}

@Suite("v0.1.3 — helper JSON 줄 계약", .serialized)
struct BridgeRemoteProtocolTests {
    @Test("helper 이벤트를 읽는다 — peer·paired·pair_verify·revoked_by_peer, 모르는 줄은 무시")
    func parsesEvents() {
        #expect(BridgeRemoteEvent.parse(#"{"event":"ready","version":"0.1.3","protocol":1}"#) == .ready(version: "0.1.3"))
        #expect(BridgeRemoteEvent.parse(#"{"event":"signal","state":"connected","detail":null,"turn":true}"#) == .signal(.connected, detail: nil, turn: true))
        let peer = BridgeRemoteEvent.parse(#"{"event":"peer","fingerprint":"ab","online":true,"link":"connected","route":"relay","tunnel_port":51234,"detail":null}"#)
        #expect(peer == .peer(BridgeRemotePeerStatus(fingerprint: "AB", online: true, link: .connected, route: "relay", tunnelPort: 51234, detail: nil)))
        let paired = BridgeRemoteEvent.parse(#"{"event":"paired","peer":{"alias":"Windows PC","model":"Windows PC","platform":"windows","fingerprint":"CD"},"key":"S0VZ"}"#)
        #expect(paired == .paired(peer: BridgeRemotePeerIdentity(alias: "Windows PC", model: "Windows PC", platform: "windows", fingerprint: "CD"), key: "S0VZ"))
        #expect(paired?.logName.contains("S0VZ") == false, "keys never reach logs")
        #expect(BridgeRemoteEvent.parse(#"{"event":"pair_verify","peer":{"alias":"W","model":"m","platform":"windows","fingerprint":"CD"},"sas":"1234 5678"}"#) != nil)
        #expect(BridgeRemoteEvent.parse(#"{"event":"revoked_by_peer","fingerprint":"cd"}"#) == .revokedByPeer("CD"))
        #expect(BridgeRemoteEvent.parse(#"{"event":"exec","cmd":"x"}"#) == nil)
        #expect(BridgeRemoteEvent.parse("not json") == nil)
    }

    @Test("명령 줄 — start(서버 없음은 null, 빈 접근 키는 넣지 않음)·peers·revoke")
    func encodesCommands() throws {
        let identity = BridgeRemotePeerIdentity(alias: "MacBook Pro", model: "Mac15,3", platform: "macos", fingerprint: "AA")
        let start = BridgeRemoteCommand.start(server: BridgeRemoteServer(url: "wss://relay.example/v1", accessKey: "", certSHA256: nil),
                                              identity: identity, localPort: 53317, forceRelay: false).jsonLine()
        #expect(start.hasSuffix("\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(start.utf8)) as? [String: Any])
        #expect(object["cmd"] as? String == "start" && object["local_port"] as? Int == 53317)
        #expect((object["server"] as? [String: Any])?["access_key"] == nil)
        let disabled = BridgeRemoteCommand.start(server: nil, identity: identity, localPort: 1, forceRelay: false).jsonLine()
        #expect(disabled.contains(#""server":null"#))
        #expect(BridgeRemoteCommand.peers([(fingerprint: "AA", alias: "W", key: "K")]).jsonLine().contains(#""key":"K""#))
        #expect(BridgeRemoteCommand.revoke("AA").jsonLine() == #"{"cmd":"revoke","fingerprint":"AA"}"# + "\n")
    }

    @Test("원격 후보: 온라인이거나 링크가 살아 있을 때만, 경로 라벨은 실제 경로")
    func endpointFromStatus() {
        var s = BridgeRemotePeerStatus(fingerprint: "AA", online: false, link: .idle, route: nil, tunnelPort: 5000, detail: nil)
        #expect(s.endpoint == nil)
        s.online = true
        #expect(s.endpoint == BridgeRemoteEndpoint(host: "127.0.0.1", port: 5000, route: "remote"))
        s.link = .connected; s.route = "direct"
        #expect(s.endpoint?.route == "remote-direct")
        s.route = "relay"; s.online = false
        #expect(s.endpoint?.route == "remote-relay")
        s.tunnelPort = 0
        #expect(s.endpoint == nil)
    }
}

@Suite("v0.1.3 — 루프백 통합(원격 터널 자리)", .serialized)
struct BridgeRemoteLoopbackTests {
    @Test("미신뢰 기기가 루프백(원격 터널)으로 보내면 승인 창 없이 거부 — CONNECTION_REJECTED, 기록·파일 없음")
    func untrustedLoopbackIsRejectedWithoutPrompt() async throws {
        let root = TemporaryDirectory("remote-gate"); defer { root.remove() }
        let (receiver, receiverLog) = service("receiver", BridgeFixtures.identityA, root, autoAccept: true)
        let (sender, senderLog) = service("sender", BridgeFixtures.identityB, root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        let device = try await sender.addDevice(host: "127.0.0.1", port: portOf(receiver))
        sender.trust(device)
        // 루프백 register는 수신 측 기기 목록에 주소로 남지 않는다
        #expect(!receiverLog.snapshot.devices.contains { $0.fingerprint == BridgeFixtures.identityB.fingerprint })
        let file = root.file("x.bin"); try Data("hello".utf8).write(to: file)
        let id = sender.send(files: [file], to: device)
        #expect(await waitFor { senderLog.snapshot.transfers.first { $0.id == id }?.state == .failed })
        #expect(senderLog.snapshot.transfers.first { $0.id == id }?.errorCode == .connectionRejected)
        #expect(receiverLog.promptCount == 0 && receiverLog.files.isEmpty)
        #expect(receiverLog.snapshot.transfers.isEmpty)
    }

    @Test("신뢰를 해제한 기기는 다시 보내도 승인 창 없이 거부된다")
    func revokedSenderIsRejected() async throws {
        let root = TemporaryDirectory("remote-revoke"); defer { root.remove() }
        let (receiver, receiverLog) = service("receiver", BridgeFixtures.identityA, root, autoAccept: true, loopbackPrompt: true)
        let (sender, senderLog) = service("sender", BridgeFixtures.identityB, root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))
        receiver.untrust(BridgeFixtures.identityB.fingerprint)
        let device = try await sender.addDevice(host: "127.0.0.1", port: portOf(receiver))
        sender.trust(device)
        let file = root.file("y.bin"); try Data("again".utf8).write(to: file)
        let id = sender.send(files: [file], to: device)
        #expect(await waitFor { senderLog.snapshot.transfers.first { $0.id == id }?.state == .failed })
        #expect(receiverLog.promptCount == 0, "even with the QA loopback prompt on, a revoked device never prompts")
        #expect(receiverLog.snapshot.devices.first { $0.fingerprint == BridgeFixtures.identityB.fingerprint }?.isRevoked != false)
    }

    @Test("LAN 주소가 없어도 원격 후보(루프백 터널)로 보내고 실제 경로를 기록한다 — 원격 등록 기기")
    func sendsThroughRemoteEndpoint() async throws {
        let root = TemporaryDirectory("remote-route"); defer { root.remove() }
        let (receiver, receiverLog) = service("receiver", BridgeFixtures.identityA, root, autoAccept: true)
        let (sender, senderLog) = service("sender", BridgeFixtures.identityB, root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trustRemote(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "MacBook", deviceModel: nil, platform: "macos")
        sender.trustRemote(fingerprint: BridgeFixtures.identityA.fingerprint, alias: "Windows PC", deviceModel: "Windows PC", platform: "windows")
        let receiverPort: Int = portOf(receiver)
        let receiverFP: String = BridgeFixtures.identityA.fingerprint
        let endpoint = BridgeRemoteEndpoint(host: "127.0.0.1", port: receiverPort, route: "remote-direct")
        sender.setRemoteResolver { (fp: String) -> BridgeRemoteEndpoint? in
            BridgeFingerprint.matches(fp, receiverFP) ? endpoint : nil
        }
        let windows = try #require(senderLog.snapshot.devices.first { $0.fingerprint == receiverFP })
        #expect(windows.isTrusted && windows.platform == "windows" && windows.address.isEmpty)
        let file = root.file("photo.heic"); try Data((0..<200_000).map { UInt8($0 % 241) }).write(to: file)
        let id = sender.send(files: [file], to: windows)
        #expect(await waitFor { senderLog.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(senderLog.snapshot.transfers.first { $0.id == id }?.route == "remote-direct")
        #expect(await waitFor { receiverLog.files.count == 1 })
        // 빈 배열을 인덱싱하면 프로세스가 죽어 테스트 전체가 무더기로 실패로 남는다 — `#require`로 먼저 끊는다.
        let received = try #require(receiverLog.files.first, "수신 로그에 파일이 없다 — 시간 안에 오지 않음")
        #expect(try BridgeChecksum.sha256(of: received) == BridgeChecksum.sha256(of: file))
        #expect(FileManager.default.fileExists(atPath: file.path), "COPY")
    }
}
