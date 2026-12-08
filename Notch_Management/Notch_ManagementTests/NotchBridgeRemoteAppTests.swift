import Foundation
import Testing
@testable import Notch_Management

// v0.1.3 Build 1 — 원격 연결 helper 관리(NotchBridgeRemoteController).
// 가짜 helper(프로세스·네트워크 없음)와 실제 BridgeService(루프백, 메모리 비밀 저장소)로 JSON 줄 계약을 확인한다.

@MainActor
private final class FakeHelper: RemoteHelperHandle {
    var lines: [String] = []
    var terminated = false
    func write(_ line: String) { lines.append(line) }
    func terminate() { terminated = true }
    func commands(_ name: String) -> [[String: Any]] {
        lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.filter { $0["cmd"] as? String == name }
    }
}

@MainActor
private final class FakeLauncher: RemoteHelperLaunching {
    var launches = 0
    var helper = FakeHelper()
    var emit: (@MainActor (String) -> Void)?
    var exit: (@MainActor (Int32) -> Void)?
    func launch(onLine: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor (Int32) -> Void) throws -> RemoteHelperHandle {
        launches += 1
        helper = FakeHelper()
        emit = onLine
        exit = onExit
        return helper
    }
}

private final class NullDelegate: BridgeServiceDelegate, @unchecked Sendable {
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {}
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {}
}

@MainActor
private struct Harness {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let secrets = BridgeMemorySecretStore()
    let launcher = FakeLauncher()
    let remote: NotchBridgeRemoteController
    let service: BridgeService
    let delegate = NullDelegate()

    init(configured: Bool, provisioning: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("nb-remote-app-\(UUID().uuidString)", isDirectory: true)
        suite = "nb-remote-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        if configured { defaults.set("wss://relay.example.org/v1/signal", forKey: NotchBridgeRemoteController.serverURLKey) }
        let store = provisioning ? BridgeProvisioningStore(directory: root.appendingPathComponent("nb"), secrets: secrets) : nil
        remote = NotchBridgeRemoteController(defaults: defaults, secrets: secrets, launcher: launcher, provisioning: store)
        let configuration = BridgeServiceConfiguration(alias: "Mac Test", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
                                                       dataDirectory: root.appendingPathComponent("data"),
                                                       destinationRoot: root.appendingPathComponent("tray"))
        let identity = BridgeFileIdentityStore(directory: root.appendingPathComponent("id"), secrets: BridgeMemorySecretStore())
        service = BridgeService(configuration: configuration, identityProvider: identity, delegate: delegate)
        try service.start()
    }

    func cleanup() {
        service.stop()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

private let windowsFP = String(repeating: "B7", count: 32)

@MainActor
@Suite("원격 연결 helper 관리 (v0.1.3 Build 1)", .serialized)
struct NotchBridgeRemoteAppTests {
    @Test("서버 미설정이면 helper를 띄우지 않는다 — 원격 꺼짐, 등록 시도는 이유와 함께 실패")
    func unconfiguredDoesNotLaunch() throws {
        let h = try Harness(configured: false); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        #expect(h.launcher.launches == 0)
        #expect(h.remote.signal == .disabled)
        h.remote.pairStart()
        #expect(h.remote.pairing == .failed("원격 서버가 설정되지 않았습니다"))
    }

    @Test("개인용 Windows 설치 준비 — 서버 없이도 helper 시작, ready → start(server 없음)+provisions, 빌드용 파일 0600·접근 키 없음")
    func provisioningStartsHelperWithoutServer() throws {
        let h = try Harness(configured: false, provisioning: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        #expect(h.launcher.launches == 0, "nothing pending yet")
        let file = try h.remote.prepareWindowsInstaller()
        #expect(h.launcher.launches == 1)
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        let start = try #require(h.launcher.helper.commands("start").first)
        #expect(start["server"] is NSNull, "remote stays off without a server")
        let list = try #require(h.launcher.helper.commands("provisions").last?["list"] as? [[String: Any]])
        #expect(list.count == 1 && !(list[0]["secret"] as? String ?? "").isEmpty)
        #expect(h.remote.enrollmentBroker.isAcceptingAny)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json["schema"] as? String == "notchbridge.provisioning/v1")
        #expect((json["target"] as? [String: Any])?["fingerprint"] as? String == h.service.localFingerprint)
        #expect(json["remote"] is NSNull)
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("access_key"))
        #expect(h.remote.provisioningRecords.count == 1)
    }

    @Test("v0.1.3 B13 개선: '연결 파일 만들기' — 고른 곳에 같은 내용(0600)으로 저장, 파일 이름에서 쓸 수 없는 글자는 뺀다")
    func connectionFileIsSavedWhereTheUserChose() throws {
        let h = try Harness(configured: false, provisioning: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nb-connect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("Mac Test 연결.nbconnect")
        try h.remote.saveConnectionFile(to: destination)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        #expect(json["schema"] as? String == "notchbridge.provisioning/v1")
        #expect((json["target"] as? [String: Any])?["fingerprint"] as? String == h.service.localFingerprint)
        #expect(!String(decoding: try Data(contentsOf: destination), as: UTF8.self).contains("access_key"))
        #expect(h.remote.provisioningRecords.count == 1, "앱 안의 기록으로 취소·만료를 관리한다")
        #expect(BridgeWindowsConnectSection.safeName("Mac/Pro: \"A\"") == "MacPro A")
        #expect(BridgeWindowsConnectSection.safeName("  ") == "Mac")
    }

    @Test("Windows 등록 요청 → 승인 → enrolled: 키체인·신뢰(windows)·사용됨 기록·빌드용 파일 삭제")
    func enrollmentApprovalFlow() throws {
        let h = try Harness(configured: false, provisioning: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        let file = try h.remote.prepareWindowsInstaller()
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        let id = try #require(h.remote.provisioningRecords.first?.id)
        let peer = #"{"alias":"Windows PC","model":"PC","platform":"windows","fingerprint":"\#(windowsFP)"}"#
        h.launcher.emit?(#"{"event":"enroll_verify","id":"\#(id)","session":"s","peer":\#(peer),"sas":"1234 5678","transport":"lan"}"#)
        #expect(h.remote.enrollmentRequest?.sas == "1234 5678")
        #expect(h.remote.enrollmentRequest?.transport == "lan")
        h.remote.decideEnrollment(true)
        let decide = try #require(h.launcher.helper.commands("enroll_decide").first)
        #expect(decide["id"] as? String == id && decide["accept"] as? Bool == true)
        h.launcher.emit?(#"{"event":"enrolled","id":"\#(id)","session":"s","peer":\#(peer),"key":"S0VZ","renewal":false}"#)
        #expect(h.remote.enrollmentRequest == nil)
        #expect(h.service.trustStore.isTrusted(windowsFP))
        #expect(h.service.trustStore.device(windowsFP)?.isRemoteEnrolled == true)
        #expect(h.secrets.secret(for: NotchBridgeRemoteController.keyAccount(windowsFP)) == "S0VZ")
        #expect(h.remote.provisioningRecords.first?.usedBy == windowsFP)
        #expect(!FileManager.default.fileExists(atPath: file.path), "build export removed after use")
        #expect(h.remote.enrollmentNotice?.contains("Windows PC 등록됨") == true)
        let list = try #require(h.launcher.helper.commands("provisions").last?["list"] as? [[String: Any]])
        #expect(list.first?["used_by"] as? String == windowsFP, "helper keeps it for the same PC's retry")
    }

    @Test("Mac에서 거부 → 그 사전 설정은 무효(목록·helper에서 빠짐), 실패 이벤트는 요청을 닫는다")
    func enrollmentRejectInvalidates() throws {
        let h = try Harness(configured: false, provisioning: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        _ = try h.remote.prepareWindowsInstaller()
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        let id = try #require(h.remote.provisioningRecords.first?.id)
        let peer = #"{"alias":"Windows PC","model":"PC","platform":"windows","fingerprint":"\#(windowsFP)"}"#
        h.launcher.emit?(#"{"event":"enroll_verify","id":"\#(id)","session":"s","peer":\#(peer),"sas":"1234 5678","transport":"remote"}"#)
        h.remote.decideEnrollment(false)
        #expect(h.launcher.helper.commands("enroll_decide").first?["accept"] as? Bool == false)
        #expect(h.remote.enrollmentRequest == nil)
        #expect(h.remote.provisioningRecords.filter { $0.isActive(at: Date()) }.isEmpty)
        #expect((h.launcher.helper.commands("provisions").last?["list"] as? [[String: Any]])?.isEmpty == true)
        #expect(!h.service.trustStore.isTrusted(windowsFP))
        // 다른 요청이 실패로 끝나면 요청 카드를 닫고 이유를 보여 준다
        _ = try h.remote.prepareWindowsInstaller()
        let second = try #require(h.remote.provisioningRecords.first(where: { $0.isActive(at: Date()) })?.id)
        h.launcher.emit?(#"{"event":"enroll_verify","id":"\#(second)","session":"t","peer":\#(peer),"sas":"9999 0000","transport":"lan"}"#)
        h.launcher.emit?(#"{"event":"enroll_failed","id":"\#(second)","session":"t","reason":"provisioning expired"}"#)
        #expect(h.remote.enrollmentRequest == nil)
        #expect(h.remote.enrollmentNotice == "연결 파일의 등록 기간이 지났습니다 — 새로 만드세요")
    }

    @Test("ready → start(수신 포트·이 Mac 지문) + peers, paired → 신뢰(windows)·키체인 키·peers 갱신")
    func readyStartAndPairing() throws {
        let h = try Harness(configured: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        #expect(h.launcher.launches == 1)
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        let start = try #require(h.launcher.helper.commands("start").first)
        #expect(start["local_port"] as? Int == Int(h.service.listeningPort ?? 0))
        #expect((start["identity"] as? [String: Any])?["fingerprint"] as? String == h.service.localFingerprint)
        #expect((start["server"] as? [String: Any])?["url"] as? String == "wss://relay.example.org/v1/signal")
        #expect(h.launcher.helper.commands("peers").count == 1)

        h.launcher.emit?(#"{"event":"signal","state":"connected","detail":null,"turn":true}"#)
        #expect(h.remote.signal == .connected && h.remote.turnAvailable)
        h.remote.pairStart()
        #expect(h.launcher.helper.commands("pair_start").count == 1)
        h.launcher.emit?(#"{"event":"pair_code","code":"37-1234-5678","expires_in":600}"#)
        guard case .showCode("37-1234-5678", _) = h.remote.pairing else { Issue.record("code shown"); return }
        h.launcher.emit?(#"{"event":"pair_verify","peer":{"alias":"Windows PC","model":"Windows PC","platform":"windows","fingerprint":"\#(windowsFP)"},"sas":"1234 5678"}"#)
        guard case .verify(_, "1234 5678") = h.remote.pairing else { Issue.record("verify shown"); return }
        h.remote.pairDecide(true)
        #expect(h.launcher.helper.commands("pair_decide").first?["accept"] as? Bool == true)
        h.launcher.emit?(#"{"event":"paired","peer":{"alias":"Windows PC","model":"Windows PC","platform":"windows","fingerprint":"\#(windowsFP)"},"key":"S0VZLUZPUi1URVNU"}"#)
        #expect(h.remote.pairing == .done("Windows PC"))
        #expect(h.service.trustStore.isTrusted(windowsFP))
        #expect(h.service.trustStore.device(windowsFP)?.platform == "windows")
        #expect(h.service.trustStore.device(windowsFP)?.isRemoteEnrolled == true)
        #expect(h.secrets.secret(for: NotchBridgeRemoteController.keyAccount(windowsFP)) == "S0VZLUZPUi1URVNU")
        let peers = try #require(h.launcher.helper.commands("peers").last?["peers"] as? [[String: Any]])
        #expect(peers.count == 1 && peers[0]["key"] as? String == "S0VZLUZPUi1URVNU")
    }

    @Test("peer 이벤트 → 서비스가 쓸 원격 후보(루프백 터널), 상대 폐기 → 신뢰 해제·키 비움·후보 제거·콜백")
    func peerEndpointAndRevokedByPeer() throws {
        let h = try Harness(configured: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        h.launcher.emit?(#"{"event":"paired","peer":{"alias":"Windows PC","model":"Windows PC","platform":"windows","fingerprint":"\#(windowsFP)"},"key":"Sw=="}"#)
        h.launcher.emit?(#"{"event":"peer","fingerprint":"\#(windowsFP)","online":true,"link":"connected","route":"direct","tunnel_port":52001,"detail":null}"#)
        #expect(h.remote.endpoints.endpoint(windowsFP) == BridgeRemoteEndpoint(host: "127.0.0.1", port: 52001, route: "remote-direct"))
        #expect(h.remote.onlineFingerprints.contains(windowsFP))
        var revokedCallback: String?
        h.remote.onRevokedByPeer = { revokedCallback = $0 }
        h.launcher.emit?(#"{"event":"revoked_by_peer","fingerprint":"\#(windowsFP)"}"#)
        #expect(h.service.trustStore.isRevoked(windowsFP))
        #expect(h.secrets.secret(for: NotchBridgeRemoteController.keyAccount(windowsFP)) == "")
        #expect(h.remote.endpoints.endpoint(windowsFP) == nil)
        #expect(revokedCallback == windowsFP)
        let peers = try #require(h.launcher.helper.commands("peers").last?["peers"] as? [[String: Any]])
        #expect(peers.isEmpty, "a revoked device is no longer given to the helper")
    }

    @Test("이 Mac에서 신뢰 해제 → helper에 revoke(봉인 통지) + 키 비움")
    func localRevoke() throws {
        let h = try Harness(configured: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        h.launcher.emit?(#"{"event":"ready","version":"0.1.3","protocol":1}"#)
        h.launcher.emit?(#"{"event":"paired","peer":{"alias":"Windows PC","model":"m","platform":"windows","fingerprint":"\#(windowsFP)"},"key":"Sw=="}"#)
        h.remote.revoke(windowsFP)
        #expect(h.launcher.helper.commands("revoke").first?["fingerprint"] as? String == windowsFP)
        #expect(h.secrets.secret(for: NotchBridgeRemoteController.keyAccount(windowsFP)) == "")
    }

    @Test("helper가 비정상 종료하면 다시 띄운다(백오프), detach 뒤에는 다시 띄우지 않는다")
    func restartsAfterCrash() async throws {
        let h = try Harness(configured: true); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        #expect(h.launcher.launches == 1)
        h.launcher.exit?(9)
        #expect(h.remote.signal == .offline)
        let deadline = Date().addingTimeInterval(6)
        while h.launcher.launches < 2, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(h.launcher.launches == 2)
        h.remote.detach()
        #expect(h.launcher.helper.terminated)
        h.launcher.exit?(0)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        #expect(h.launcher.launches == 2)
    }

    @Test("서버 설정 저장·끄기는 helper를 다시 시작/중지하고 접근 키는 키체인(주입된 저장소)에만")
    func configureRestarts() throws {
        let h = try Harness(configured: false); defer { h.cleanup() }
        h.remote.attach(to: h.service, alias: "Mac Test", model: "XCTest")
        h.remote.configure(serverURL: " wss://relay.example.org/v1/signal ", accessKey: "k-123", certSHA256: nil)
        #expect(h.launcher.launches == 1)
        #expect(h.defaults.string(forKey: NotchBridgeRemoteController.serverURLKey) == "wss://relay.example.org/v1/signal")
        #expect(h.secrets.secret(for: NotchBridgeRemoteController.accessKeyAccount) == "k-123")
        #expect(h.defaults.dictionaryRepresentation().values.compactMap { $0 as? String }.allSatisfy { $0 != "k-123" })
        h.remote.configure(serverURL: "", accessKey: nil, certSHA256: nil)
        #expect(h.remote.signal == .disabled && h.launcher.launches == 1)
    }

    @Test("등록 실패 문구·줄 읽기(조각난 출력)")
    func failureTextAndLineReader() async {
        #expect(NotchBridgeRemoteController.pairFailureText("code mismatch").contains("코드가 맞지 않습니다"))
        #expect(NotchBridgeRemoteController.pairFailureText("invalid code").contains("37-1234-5678"))
        let box = LineBox()
        let reader = LineReader { box.add($0) }
        reader.feed(Data(#"{"event":"rea"#.utf8))
        reader.feed(Data("dy\"}\n{\"event\":\"signal\"".utf8))
        reader.feed(Data(",\"state\":\"offline\"}\n".utf8))
        #expect(box.lines == [#"{"event":"ready"}"#, #"{"event":"signal","state":"offline"}"#])
    }

    @Test("기기 행: Windows 아이콘, 경로 문구는 실제 경로만(LAN·P2P 직접·암호화 중계·대기·해제)")
    func devicePresentation() {
        let now = Date()
        var windows = BridgeDevice(fingerprint: windowsFP, alias: "Windows PC", deviceModel: "Windows PC", deviceType: .desktop,
                                   address: "", port: 0, lastSeen: nil, isTrusted: true, platform: "windows")
        #expect(BridgeDevicePresentation.symbol(for: windows) == "pc")
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: nil, now: now) == "오프라인")
        #expect(BridgeDeviceRow.stateLine(device: windows, reachable: true, now: now).contains("· 온라인 ·"), "remote reachability counts as online")
        var status = BridgeRemotePeerStatus(fingerprint: windowsFP, online: true, link: .idle, route: nil, tunnelPort: 1, detail: nil)
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "원격 · 온라인(대기)")
        status.link = .connected; status.route = "relay"
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "원격 · 암호화 중계")
        status.route = "direct"
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "원격 · P2P 직접 연결")
        windows.lastSeen = now
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "같은 네트워크(LAN)")
        // v0.1.3 B13 실기 수리: 케이블로 지금 이어진 기기는 무선(온라인)과 구분해 "케이블 연결됨"으로 보인다.
        windows.lastSeen = nil
        windows.link = .cable
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: nil, now: now) == "케이블 연결(Thunderbolt·USB)")
        #expect(BridgeDevicePresentation.isReachable(device: windows, remote: nil, now: now))
        #expect(BridgeDeviceRow.stateLine(device: windows, now: now).contains("· 케이블 연결됨 ·"))
        windows.link = .usb
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "USB 케이블 직접 연결", "케이블이 원격보다 먼저")
        windows.link = .checking
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: nil, now: now) == "케이블 감지 · 확인 중")
        #expect(!BridgeDevicePresentation.isReachable(device: windows, remote: nil, now: now), "꽂힌 것만으로는 도달 가능이 아니다")
        #expect(BridgeDeviceRow.stateLine(device: windows, now: now).contains("· 케이블 확인 중 ·"))
        windows.link = nil
        #expect(BridgeDeviceRow.stateLine(device: windows, now: now).contains("· 오프라인 ·"))
        windows.lastSeen = now
        windows.isRevoked = true
        #expect(BridgeDevicePresentation.pathLine(device: windows, remote: status, now: now) == "연결 차단 — 다시 신뢰하기 전까지")
        #expect(BridgeDeviceRow.stateLine(device: windows, reachable: false, now: now).hasSuffix("· 신뢰함"))
        var revokedGalaxy = BridgeDevice(fingerprint: "CC", alias: "G", address: "", port: 0, isTrusted: false)
        revokedGalaxy.isRevoked = true
        #expect(BridgeDeviceRow.stateLine(device: revokedGalaxy, now: now).hasSuffix("· 신뢰 해제됨"))
        #expect(!BridgeDevicePresentation.isReachable(device: windows, remote: status, now: now))
        let galaxy = BridgeDevice(fingerprint: "AA", alias: "Galaxy", deviceModel: "SM-S938N", deviceType: .mobile, address: "192.168.0.3",
                                  port: 53317, lastSeen: now, isTrusted: true)
        #expect(BridgeDevicePresentation.symbol(for: galaxy) == "iphone")
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ l: String) { lock.lock(); stored.append(l); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}
