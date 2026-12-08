import Foundation
import Testing

// v0.1.3 Build 1 Addendum — 개인용 Windows 설치의 사전 설정·자동 등록(Mac Core 쪽).
// 사전 설정 발급·보관(키체인 비밀·0600 빌드 파일), HTTPS 등록 프레임 중계(세션-클라이언트 지문 고정·횟수 제한),
// BridgeService `enroll` 경로와 기존 받기 게이트가 서로 영향을 주지 않는지 확인한다. 등록 암호(SPAKE2)는 Rust 시험이 맡는다.

private final class NullEnrollDelegate: BridgeServiceDelegate, @unchecked Sendable {
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {}
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {}
}

private final class SentCommands: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [BridgeRemoteCommand] = []
    func append(_ c: BridgeRemoteCommand) { lock.lock(); list.append(c); lock.unlock() }
    var all: [BridgeRemoteCommand] { lock.lock(); defer { lock.unlock() }; return list }
}

private let enrollID = String(repeating: "ab", count: 16)
private let sessionA = String(repeating: "1", count: 32)
private let winFP = String(repeating: "C3", count: 32)
private let otherFP = String(repeating: "D4", count: 32)
private let macFP = String(repeating: "E5", count: 32)

private func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("nb-enroll-\(UUID().uuidString)", isDirectory: true)
}

@Suite("개인용 Windows 설치 — 사전 설정·등록 중계 (v0.1.3 B1 Addendum)")
struct NotchBridgeEnrollmentCoreTests {
    @Test("사전 설정 발급: Rust 스키마와 같은 키, 0600 파일, 비밀은 키체인, 접근 키 제외 · 사용·거부·만료 정리")
    func provisioningStoreLifecycle() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let secrets = BridgeMemorySecretStore()
        let store = BridgeProvisioningStore(directory: dir, secrets: secrets)
        let target = BridgeProvisioningTarget(alias: "MacBook Pro", fingerprint: macFP.lowercased(), port: 53317, lanHosts: ["MacBook-Pro.local"])
        let remote = BridgeRemoteServer(url: "wss://relay.example:8443", accessKey: "long-lived-secret", certSHA256: String(repeating: "a", count: 64))
        let now = Date(timeIntervalSince1970: 1_000_000)
        let (record, file) = try store.create(target: target, remote: remote, now: now)
        #expect(record.expiresAt - record.createdAt == 72 * 3600)
        let raw = try Data(contentsOf: file)
        let text = String(decoding: raw, as: UTF8.self)
        #expect(!text.contains("long-lived-secret"), "server access key never goes into the installer")
        let json = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(Set(json.keys) == ["schema", "config_version", "created_at", "expires_at", "target", "remote", "enrollment", "policy"])
        #expect(json["policy"] as? String == "single-target")
        let t = try #require(json["target"] as? [String: Any])
        #expect(t["fingerprint"] as? String == macFP, "normalized to upper-case hex")
        #expect(Set(t.keys) == ["device_id", "alias", "fingerprint", "port", "lan_hosts", "protocol"])
        let enrollment = try #require(json["enrollment"] as? [String: String])
        let secret = try #require(enrollment["secret"])
        #expect(Data(base64Encoded: secret)?.count == 32)
        #expect(secrets.secret(for: BridgeEnrollmentConstants.secretAccountPrefix + record.id) == secret)
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
        #expect(store.hostProvisions(now: now).map(\.id) == [record.id])

        store.markUsed(id: record.id, by: winFP.lowercased(), now: now)
        #expect(!FileManager.default.fileExists(atPath: file.path), "build export removed after enrollment")
        #expect(store.hostProvisions(now: now).first?.usedBy == winFP, "kept for the same PC's retry until expiry")

        let (second, file2) = try store.create(target: target, remote: nil, now: now)
        store.markRejected(id: second.id)
        #expect(!store.hostProvisions(now: now).contains { $0.id == second.id })
        #expect(secrets.secret(for: BridgeEnrollmentConstants.secretAccountPrefix + second.id) == "", "secret blanked (keychain items are not deleted)")
        #expect(!FileManager.default.fileExists(atPath: file2.path))

        store.purgeExpired(now: now.addingTimeInterval(72 * 3600 + 1))
        #expect(store.records().isEmpty)
        #expect(store.hostProvisions(now: now).isEmpty)
        #expect(throws: BridgeProvisioningError.self) {
            try store.create(target: BridgeProvisioningTarget(alias: "x", fingerprint: "bad", port: 1, lanHosts: []), remote: nil)
        }
    }

    @Test("중계: 대기 ID만·helper 준비 뒤에만, 세션은 첫 클라이언트 지문에 고정, 새 세션 분당 6회, 프레임은 다음 폴링에")
    func brokerRules() {
        let sent = SentCommands()
        let broker = BridgeEnrollmentBroker(send: { sent.append($0) })
        let now = Date()
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: ["p"], now: now) == .notFound)
        broker.update(accepting: [enrollID], helperReady: false)
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: ["p"], now: now) == .unavailable)
        broker.update(accepting: [enrollID.uppercased()], helperReady: true)
        #expect(broker.exchange(id: enrollID, session: "short", clientFingerprint: winFP, frames: [], now: now) == .badRequest)
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: Array(repeating: "f", count: 9), now: now) == .badRequest)
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: ["pake"], now: now) == .frames([], error: nil))
        #expect(sent.all == [.enrollFrames(session: sessionA, id: enrollID, peerFingerprint: winFP, frames: ["pake"])])
        broker.helperEvent(.enrollFrames(session: sessionA, frames: ["mac-pake", "mac-id"]))
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: [], now: now) == .frames(["mac-pake", "mac-id"], error: nil))
        #expect(sent.all.count == 1, "empty polls are not forwarded")
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: otherFP, frames: [], now: now) == .forbidden)
        broker.helperEvent(.enrollFailed(id: enrollID, session: sessionA, reason: "enrollment rejected"))
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: [], now: now) == .frames([], error: "enrollment rejected"))
        // 새 세션 횟수 제한(지문별)
        var replies: [BridgeEnrollmentReply] = []
        for i in 0..<7 {
            let s = String(format: "%032x", i + 100)
            replies.append(broker.exchange(id: enrollID, session: s, clientFingerprint: otherFP, frames: [], now: now))
        }
        #expect(replies.prefix(6).allSatisfy { $0 == .frames([], error: nil) }, "six new sessions per minute")
        #expect(replies.last == .rateLimited)
        #expect(broker.exchange(id: enrollID, session: String(format: "%032x", 200), clientFingerprint: otherFP, frames: [],
                                now: now.addingTimeInterval(61)) == .frames([], error: nil), "window slides after a minute")
        broker.update(accepting: [], helperReady: true)
        #expect(broker.exchange(id: enrollID, session: sessionA, clientFingerprint: winFP, frames: [], now: now) == .notFound)
    }

    @Test("BridgeService enroll 경로: 중계 없으면 404·클라이언트 인증서 필수, 받기 게이트는 그대로(미신뢰 루프백 403)")
    func serviceEndpointAndGateUnchanged() throws {
        let root = tempDir(); defer { try? FileManager.default.removeItem(at: root) }
        let configuration = BridgeServiceConfiguration(alias: "Mac", deviceModel: "Test", ports: [0], discoveryEnabled: false,
                                                       dataDirectory: root.appendingPathComponent("data"),
                                                       destinationRoot: root.appendingPathComponent("tray"))
        let delegate = NullEnrollDelegate()
        let service = BridgeService(configuration: configuration,
                                    identityProvider: BridgeFileIdentityStore(directory: root.appendingPathComponent("id"), secrets: BridgeMemorySecretStore()),
                                    delegate: delegate)
        try service.start(); defer { service.stop() }
        func call(_ path: String, body: Data, peer: BridgePeer) -> BridgeHTTPResponse {
            let request = BridgeHTTPRequest(method: "POST", path: path, query: [:], headers: [:], contentLength: Int64(body.count))
            let done = DispatchSemaphore(value: 0)
            let box = ResponseBox()
            service.handle(request, body: body, peer: peer) { box.set($0); done.signal() }
            _ = done.wait(timeout: .now() + 5)
            return box.value ?? .status(599)
        }
        let body = Data(#"{"id":"\#(enrollID)","session":"\#(sessionA)","frames":["pake"]}"#.utf8)
        let lan = BridgePeer(address: "192.168.0.20", fingerprint: winFP)
        #expect(call(BridgeEnrollmentConstants.path, body: body, peer: lan).status == 404, "disabled until a provisioning is pending")
        let sent = SentCommands()
        let broker = BridgeEnrollmentBroker(send: { sent.append($0) })
        broker.update(accepting: [enrollID], helperReady: true)
        service.setEnrollmentRelay(broker)
        #expect(call(BridgeEnrollmentConstants.path, body: body, peer: BridgePeer(address: "192.168.0.20", fingerprint: nil)).status == 403)
        let ok = call(BridgeEnrollmentConstants.path, body: body, peer: lan)
        #expect(ok.status == 200)
        let reply = try #require(try JSONSerialization.jsonObject(with: ok.body) as? [String: Any])
        #expect((reply["frames"] as? [String]) == [])
        #expect(sent.all.count == 1)
        #expect(call(BridgeEnrollmentConstants.path, body: Data("{".utf8), peer: lan).status == 400)
        // 등록 경로가 켜져 있어도 미신뢰 기기의 일반 전송 규칙은 그대로다.
        let prepare = Data(#"{"info":{"alias":"Other","version":"2.1","deviceModel":"x","deviceType":"desktop","fingerprint":"\#(otherFP)","port":53317,"protocol":"https","download":false},"files":{"f":{"id":"f","fileName":"a.txt","size":1,"fileType":"text/plain"}}}"#.utf8)
        let rejected = call(BridgeProtocol.apiPrefix + "/prepare-upload", body: prepare, peer: BridgePeer(address: "127.0.0.1", fingerprint: otherFP))
        #expect(rejected.status == 403)
        #expect(!service.trustStore.isTrusted(winFP), "enrollment traffic alone trusts nothing")
    }
}

private final class ResponseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: BridgeHTTPResponse?
    func set(_ r: BridgeHTTPResponse) { lock.lock(); stored = r; lock.unlock() }
    var value: BridgeHTTPResponse? { lock.lock(); defer { lock.unlock() }; return stored }
}
