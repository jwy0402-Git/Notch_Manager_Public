import Foundation
import Network
import Security
import Testing

private final class FakeWorkspaceHost: BridgeWorkspaceHost, @unchecked Sendable {
    let lock = NSLock()
    var displayAvailable = true
    var active: String?
    var asked: [String] = []
    var prepared: [BridgeDisplayOffer] = []
    var attached: [(fingerprint: String, offer: BridgeDisplayOffer)] = []
    var stopped: [String] = []
    var prepareFails = false

    var activeDisplayFingerprint: String? { lock.lock(); defer { lock.unlock() }; return active }
    func workspaceAccessRequested(fingerprint: String, alias: String) { lock.lock(); asked.append("\(alias)|\(fingerprint)"); lock.unlock() }
    func prepareDisplay(for fingerprint: String, offer: BridgeDisplayOffer, completion: @escaping @Sendable (BridgeDisplayOffer?) -> Void) {
        lock.lock(); prepared.append(offer); let fails = prepareFails; lock.unlock()
        completion(fails ? nil : offer)
    }
    func attachDisplay(_ stream: BridgeDisplayStream, fingerprint: String, offer: BridgeDisplayOffer) -> Bool {
        lock.lock(); attached.append((fingerprint, offer)); active = fingerprint; lock.unlock()
        return true
    }
    func stopDisplay(for fingerprint: String) { lock.lock(); stopped.append(fingerprint); if active == fingerprint { active = nil }; lock.unlock() }
}

private final class FakeDeckHost: BridgeDeckHost, @unchecked Sendable {
    let lock = NSLock()
    var keys = true
    var ran: [BridgeDeckCommand] = []
    func deckApps() -> [BridgeDeckApp] { [BridgeDeckApp(id: "com.apple.Safari", name: "Safari", running: true), BridgeDeckApp(id: "com.apple.Notes", name: "메모")] }
    var deckKeysAvailable: Bool { lock.lock(); defer { lock.unlock() }; return keys }
    func deckStats() -> BridgeDeckStatsDTO { BridgeDeckStatsDTO(cpu: 0.25, memoryUsed: 8, memoryTotal: 16, battery: nil, frontApp: "Safari") }
    func deckIcon(appID: String) -> Data? { appID == "com.apple.Safari" ? Data([0x89, 0x50, 0x4E, 0x47]) : nil }
    func runDeck(_ command: BridgeDeckCommand, from fingerprint: String, completion: @escaping @Sendable (BridgeDeckRunResult) -> Void) {
        lock.lock(); ran.append(command); lock.unlock()
        completion(BridgeDeckRunResult(ok: true))
    }
}

private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var value: BridgeHTTPResponse?
    func set(_ response: BridgeHTTPResponse) { lock.lock(); value = response; lock.unlock() }
    var response: BridgeHTTPResponse? { lock.lock(); defer { lock.unlock() }; return value }
}

private let tab = String(repeating: "AB", count: 32)
private let phone = String(repeating: "CD", count: 32)

private struct Fixture {
    let root = TemporaryDirectory("bridge-workspace")
    let trust: BridgeTrustStore
    let center: BridgeWorkspaceCenter
    let host = FakeWorkspaceHost()
    let deckHost = FakeDeckHost()
    final class Links: @unchecked Sendable { var usb: Set<String> = [] }
    let links = Links()

    init() {
        let trust = BridgeTrustStore(fileURL: root.url.appendingPathComponent("trusted-devices.json"))
        self.trust = trust
        let links = self.links
        center = BridgeWorkspaceCenter(environment: BridgeWorkspaceEnvironment(
            localAlias: { "Test Mac" }, isTrusted: { trust.isTrusted($0) }, isRevoked: { trust.isRevoked($0) },
            alias: { trust.device($0)?.alias }, isGranted: { trust.allowsWorkspace($0) }, isUSBLinked: { links.usb.contains($0) }))
        center.host = host
        center.deck.host = deckHost
    }

    func trustDevice(_ fingerprint: String, alias: String) {
        trust.trust(BridgeTrustedDevice(fingerprint: fingerprint, alias: alias, trustedAt: Date()))
    }

    func call(_ method: String, _ path: String, body: Data = Data(), from fingerprint: String?, address: String = "127.0.0.1",
              query: [String: String] = [:], headers: [String: String] = [:]) -> BridgeHTTPResponse {
        let answer = Answer()
        center.handle(BridgeHTTPRequest(method: method, path: path, query: query, headers: headers, contentLength: Int64(body.count)), body: body, peer: BridgePeer(address: address, fingerprint: fingerprint)) { answer.set($0) }
        return answer.response ?? .status(599)
    }

    func status(_ response: BridgeHTTPResponse) throws -> BridgeWorkspaceStatusDTO { try BridgeJSON.decoder().decode(BridgeWorkspaceStatusDTO.self, from: response.body) }
}

private let tabRequest = Data(#"{"widthPixels":2800,"heightPixels":1752,"refreshRate":120,"densityDpi":266,"codecs":["hevc","h264"]}"#.utf8)

@Suite("NotchBridge — Connected Workspace의 문지기 (v0.1.4 B1)")
struct NotchBridgeWorkspaceCoreTests {
    @Test("신뢰만으로는 화면을 열 수 없다: 인증서 없음·미신뢰·해제된 기기는 403, 신뢰 기기도 작업 공간 허용이 없으면 403 — 허용 요청은 호스트에 한 번만 묻는다")
    func trustAloneDoesNotOpenTheWorkspace() throws {
        let f = Fixture(); defer { f.root.remove() }
        #expect(f.call("GET", BridgeWorkspaceConstants.path, from: nil).status == 403)
        #expect(f.call("GET", BridgeWorkspaceConstants.path, from: tab).status == 403, "not paired")
        f.trustDevice(tab, alias: "Galaxy Tab")
        f.links.usb = [tab]
        var status = try f.status(f.call("GET", BridgeWorkspaceConstants.path, from: tab))
        #expect(status == BridgeWorkspaceStatusDTO(hostAlias: "Test Mac", granted: false, pending: false, usb: true, displayNetwork: false, displayMirror: true, display: true, displayActive: false, deck: true))
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).status == 403)
        #expect(f.call("DELETE", BridgeWorkspaceConstants.displayPath, from: tab).status == 403)
        #expect(f.host.prepared.isEmpty && f.host.stopped.isEmpty)
        // 허용 요청 — 되풀이해도 한 번만 묻는다.
        status = try f.status(f.call("POST", BridgeWorkspaceConstants.accessPath, from: tab))
        _ = f.call("POST", BridgeWorkspaceConstants.accessPath, from: tab)
        #expect(status.pending && !status.granted)
        #expect(f.host.asked == ["Galaxy Tab|\(tab)"])
        // 거절하면 기다림이 끝나고, 다시 요청하면 다시 묻는다.
        f.center.accessResolved(tab)
        #expect(try f.status(f.call("GET", BridgeWorkspaceConstants.path, from: tab)).pending == false)
        _ = f.call("POST", BridgeWorkspaceConstants.accessPath, from: tab)
        #expect(f.host.asked.count == 2)
        // 해제된 기기는 요청조차 못 한다.
        f.trust.untrust(tab)
        #expect(f.call("POST", BridgeWorkspaceConstants.accessPath, from: tab).status == 403)
        #expect(f.host.asked.count == 2)
    }

    @Test("허용된 기기가 케이블로 요청하면 태블릿 화면에 맞춘 모드와 일회용 토큰을 받는다 — 원격 터널·공인 주소로는 열지 않는다")
    func aGrantedDeviceOnTheCableGetsADisplay() throws {
        let f = Fixture(); defer { f.root.remove() }
        f.trustDevice(tab, alias: "Galaxy Tab")
        #expect(f.trust.setWorkspace(tab, true))
        // 케이블도 같은 네트워크도 아니다: 공인 주소, 그리고 USB 통로 없이 루프백으로 온 요청(원격 터널).
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab, address: "8.8.8.8").status == 409)
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).status == 409)
        #expect(f.host.prepared.isEmpty)
        f.links.usb = [tab]
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: Data("{}".utf8), from: tab).status == 400)
        let response = f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab)
        #expect(response.status == 200)
        let offer = try BridgeJSON.decoder().decode(BridgeDisplayOffer.self, from: response.body)
        #expect(offer.width == 2800 && offer.height == 1752 && offer.fps == 60 && offer.codec == "hevc" && offer.scale == 2)
        #expect(f.host.prepared.count == 1)
        // 토큰은 그 기기·그 모드에 묶여 있고 한 번만 쓸 수 있다.
        let token = try #require(offer.token)
        var expected = offer; expected.token = nil
        #expect(f.center.displayTokens.redeem(token) == .init(fingerprint: tab, offer: expected))
        #expect(f.center.displayTokens.redeem(token) == nil)
        // 호스트가 만들지 못하면 503, 가상 디스플레이를 못 만드는 호스트도 503.
        f.host.prepareFails = true
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).status == 503)
        f.host.displayAvailable = false
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).status == 503)
        // 다른 기기가 쓰는 중이면 409.
        f.host.displayAvailable = true; f.host.prepareFails = false; f.host.active = phone
        #expect(f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).status == 409)
        // 끄기.
        #expect(f.call("DELETE", BridgeWorkspaceConstants.displayPath, from: tab).status == 200)
        #expect(f.host.stopped == [tab])
    }

    @Test("같은 네트워크(v0.1.4 B2): 사설 LAN 주소에서 온 요청도 화면을 준비하고, 화면 흐름은 토큰을 받은 그 기기가 같은 네트워크에서 Upgrade로 열 때만 넘긴다")
    func aGrantedDeviceOnTheSameNetworkGetsADisplay() throws {
        let f = Fixture(); defer { f.root.remove() }
        f.trustDevice(tab, alias: "Galaxy Tab"); f.trustDevice(phone, alias: "Galaxy S25")
        #expect(f.trust.setWorkspace(tab, true) && f.trust.setWorkspace(phone, true))
        let lan = "192.168.0.7"
        // 상태: 이 길로 화면을 열 수 있고(케이블은 아니다), 비추기를 안다. 원격 터널(루프백)로는 아니다.
        let seen = try f.status(f.call("GET", BridgeWorkspaceConstants.path, from: tab, address: lan))
        #expect(seen.displayNetwork == true && seen.displayMirror == true && !seen.usb)
        #expect(try f.status(f.call("GET", BridgeWorkspaceConstants.path, from: tab)).displayNetwork == false)
        func offer(mode: String? = nil) throws -> BridgeDisplayOffer {
            let body = mode.map { Data(#"{"widthPixels":2800,"heightPixels":1752,"refreshRate":120,"densityDpi":266,"codecs":["hevc"],"mode":"\#($0)"}"#.utf8) } ?? tabRequest
            let response = f.call("POST", BridgeWorkspaceConstants.displayPath, body: body, from: tab, address: lan)
            #expect(response.status == 200)
            return try BridgeJSON.decoder().decode(BridgeDisplayOffer.self, from: response.body)
        }
        func open(_ token: String?, from fingerprint: String = tab, address: String = lan, upgrade: String? = "nb-display") -> BridgeHTTPResponse {
            f.call("POST", BridgeWorkspaceConstants.displayStreamPath, from: fingerprint, address: address,
                   query: token.map { ["token": $0] } ?? [:], headers: upgrade.map { ["upgrade": $0] } ?? [:])
        }
        // 확장(기본)과 비추기 — 비추기는 배율 없이, 모드가 답에 실린다.
        let extended = try offer()
        #expect(extended.width == 2800 && extended.scale == 2 && extended.mode == nil && !extended.isMirror)
        let mirrored = try offer(mode: "mirror")
        #expect(mirrored.isMirror && mirrored.scale == 1 && f.host.prepared.last?.isMirror == true)
        // 흐름: Upgrade 없이·토큰 없이·원격 터널로·다른 기기가 가져온 토큰으로는 넘기지 않는다.
        #expect(open(try offer().token, upgrade: nil).status == 400)
        #expect(open(nil).status == 409)
        #expect(open(try offer().token, address: "127.0.0.1").status == 409)
        let stolen = try offer().token
        #expect(open(stolen, from: phone).status == 409)
        #expect(open(stolen).status == 409, "한 번 보인 토큰은 버린다")
        #expect(f.host.attached.isEmpty)
        // 맞는 요청: 101과 넘겨받을 쪽 — 넘겨받으면 호스트에 그 기기·그 모드로 붙는다.
        let token = try offer(mode: "mirror").token
        let accepted = open(token)
        let handoff = try #require(accepted.upgrade)
        #expect(accepted.status == 101 && handoff.protocolName == "nb-display")
        #expect(String(decoding: handoff.head, as: UTF8.self) == "HTTP/1.1 101 Switching Protocols\r\nUpgrade: nb-display\r\nConnection: Upgrade\r\n\r\n")
        final class Pipe: BridgeDisplayStream, @unchecked Sendable {
            var onData: (@Sendable (Data) -> Void)?
            var onClosed: (@Sendable () -> Void)?
            var backlog: Int { 0 }
            var overNetwork: Bool { true }
            func send(_ data: Data) {}
            func close() {}
        }
        #expect(handoff.accept(Pipe()))
        #expect(f.host.attached.count == 1 && f.host.attached.first?.fingerprint == tab && f.host.attached.first?.offer.isMirror == true)
        #expect(open(token).status == 409, "토큰은 한 번만")
        // 허용을 끄면 흐름도 열 수 없다.
        let late = try offer().token
        #expect(f.trust.setWorkspace(tab, false))
        #expect(open(late).status == 403)
    }

    @Test("작업 공간 허용은 신뢰를 다시 눌러도 남고, 신뢰를 해제하면 지워진다 — 다시 신뢰해도 사용자가 다시 켜야 한다. 이전 파일은 그대로 읽힌다")
    func theGrantSurvivesRetrustButNotRevocation() throws {
        let f = Fixture(); defer { f.root.remove() }
        #expect(!f.trust.setWorkspace(tab, true), "an unknown device cannot be granted")
        f.trustDevice(tab, alias: "Galaxy Tab")
        #expect(!f.trust.allowsWorkspace(tab))
        #expect(f.trust.setWorkspace(tab, true) && f.trust.allowsWorkspace(tab))
        // 파일을 받으며 "신뢰"를 다시 누르면 새 레코드로 덮인다 — 허용은 이어받는다.
        f.trustDevice(tab, alias: "Galaxy Tab S7+")
        #expect(f.trust.allowsWorkspace(tab) && f.trust.device(tab)?.alias == "Galaxy Tab S7+")
        // 파일에서 다시 읽어도 같다.
        #expect(BridgeTrustStore(fileURL: f.root.url.appendingPathComponent("trusted-devices.json")).allowsWorkspace(tab))
        f.trust.untrust(tab)
        #expect(!f.trust.allowsWorkspace(tab) && !f.trust.setWorkspace(tab, true), "a revoked device cannot be granted")
        f.trustDevice(tab, alias: "Galaxy Tab")
        #expect(f.trust.isTrusted(tab) && !f.trust.allowsWorkspace(tab))
        // v0.1.3의 파일(허용 필드 없음).
        // 허용 필드가 없는 레코드는 그 키 없이 저장된다 — v0.1.3이 쓰던 모양 그대로다.
        let old = try BridgeJSON.encoder().encode([BridgeTrustedDevice(fingerprint: phone, alias: "Galaxy S25", trustedAt: Date())])
        #expect(!String(decoding: old, as: UTF8.self).contains("workspace"))
        let url = f.root.url.appendingPathComponent("old.json")
        try old.write(to: url)
        let store = BridgeTrustStore(fileURL: url)
        #expect(store.isTrusted(phone) && !store.allowsWorkspace(phone))
    }

    @Test("화면 흐름은 맞는 토큰으로, 여전히 허용된 기기의 것일 때만 받는다 — 토큰 없이·틀린 서비스·허용을 끈 뒤에는 거부")
    func theDisplayStreamNeedsALiveGrant() async throws {
        let f = Fixture(); defer { f.root.remove() }
        f.trustDevice(tab, alias: "Galaxy Tab")
        f.trust.setWorkspace(tab, true)
        f.links.usb = [tab]
        let (a, b) = BridgeUSBMemoryChannel.pair()
        func hello(_ name: String) -> BridgeUSBHello { BridgeUSBHello(fingerprint: tab, alias: name, platform: "x", serverPort: 0, services: [BridgeUSBHello.serviceStreams]) }
        let mac = BridgeUSBMux(channel: a, role: .host, hello: hello("Mac"), localServerPort: { 0 })
        let tablet = BridgeUSBMux(channel: b, role: .accessory, hello: hello("Tab"), localServerPort: { 0 })
        let center = f.center
        mac.onService = { center.acceptService($0) }
        try mac.start(); try tablet.start()
        defer { mac.close(); tablet.close() }
        for _ in 0..<200 where mac.peer == nil || tablet.peer == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        final class Closed: @unchecked Sendable { let lock = NSLock(); var names: Set<String> = []
            func add(_ n: String) { lock.lock(); names.insert(n); lock.unlock() }
            var all: Set<String> { lock.lock(); defer { lock.unlock() }; return names } }
        let closed = Closed()
        func open(_ name: String, service: String, token: String?) throws {
            let stream = try #require(tablet.openService(BridgeUSBServiceOpen(service: service, token: token)))
            stream.onClosed = { closed.add(name) }
        }
        func offerToken() throws -> String {
            try #require(try BridgeJSON.decoder().decode(BridgeDisplayOffer.self, from: f.call("POST", BridgeWorkspaceConstants.displayPath, body: tabRequest, from: tab).body).token)
        }
        try open("no token", service: "display", token: nil)
        try open("wrong token", service: "display", token: "nope")
        try open("wrong service", service: "files", token: try offerToken())
        // 토큰을 받은 뒤 허용을 끄면 그 토큰으로도 열 수 없다.
        let stale = try offerToken()
        f.trust.setWorkspace(tab, false)
        try open("grant removed", service: "display", token: stale)
        for _ in 0..<300 where closed.all.count < 4 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(closed.all == ["no token", "wrong token", "wrong service", "grant removed"])
        #expect(f.host.attached.isEmpty)
        f.trust.setWorkspace(tab, true)
        try open("good", service: "display", token: try offerToken())
        for _ in 0..<300 where f.host.activeDisplayFingerprint == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(f.host.attached.map(\.fingerprint) == [tab] && f.host.attached.first?.offer.width == 2800)
        #expect(!closed.all.contains("good"))
    }
}

@Suite("NotchBridge — Control Deck (v0.1.4 B1)")
struct NotchBridgeDeckCoreTests {
    private func contract() throws -> [String: Any] {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.path != "/" {
            let file = dir.appendingPathComponent("NotchBridge_Shared/contracts/deck.json")
            if FileManager.default.fileExists(atPath: file.path) { return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]) }
            dir.deleteLastPathComponent()
        }
        throw CocoaError(.fileNoSuchFile)
    }

    @Test("동작은 다섯 종류뿐이다: 단축키 표기·주소·이름이 공용 계약과 같게 읽히고, 셸·파일 주소·모르는 이름은 읽히지 않는다")
    func actionsFollowTheSharedContract() throws {
        let c = try contract()
        let paths = try #require(c["paths"] as? [String: String])
        #expect(paths["catalog"] == BridgeDeckConstants.path && paths["stats"] == BridgeDeckConstants.statsPath && paths["run"] == BridgeDeckConstants.runPath && paths["icon"] == BridgeDeckConstants.iconPrefix)
        #expect(c["media"] as? [String] == BridgeDeckMediaKey.allCases.map(\.rawValue))
        #expect(c["system"] as? [String] == BridgeDeckSystemAction.allCases.map(\.rawValue))
        for chord in try #require(c["chords"] as? [[String: String]]) {
            #expect(BridgeDeckChord.parse(chord["input"]!)?.canonical == chord["canonical"], "\(chord)")
            #expect(BridgeDeckChord.parse(chord["canonical"]!)?.canonical == chord["canonical"])
        }
        for bad in try #require(c["invalidChords"] as? [String]) { #expect(BridgeDeckChord.parse(bad) == nil, "\(bad)") }
        for item in try #require(c["actions"] as? [[String: Any]]) {
            let json = try #require(item["json"] as? [String: String])
            let action = BridgeDeckAction(kind: json["kind"]!, target: json["target"]!)
            #expect((BridgeDeckCommand.parse(action) != nil) == (item["valid"] as? Bool), "\(json)")
        }
        #expect(BridgeDeckCommand.parse(BridgeDeckAction(kind: "app", target: "../../bin/sh")) == nil)
        #expect(BridgeDeckCommand.parse(BridgeDeckAction(kind: "keys", target: "cmd+shift+4")) == .keys(BridgeDeckChord(shift: true, meta: true, key: "4")))
    }

    @Test("Deck은 작업 공간 허용이 있는 기기만 쓴다: 허용 전에는 목록·상태·실행 모두 403, 허용 뒤에는 목록 안의 앱만 열고, 모르는 동작은 호스트에 닿지 않는다")
    func deckNeedsTheWorkspaceGrant() throws {
        let f = Fixture(); defer { f.root.remove() }
        f.trustDevice(tab, alias: "Tab")
        let run = { (json: String) in f.call("POST", BridgeDeckConstants.runPath, body: Data(json.utf8), from: tab, address: "192.168.0.9") }
        #expect(f.call("GET", BridgeDeckConstants.path, from: tab).status == 403)
        #expect(f.call("GET", BridgeDeckConstants.statsPath, from: tab).status == 403)
        #expect(run(#"{"kind":"app","target":"com.apple.Safari"}"#).status == 403)
        #expect(f.call("GET", BridgeDeckConstants.path, from: phone).status == 403)
        #expect(f.deckHost.ran.isEmpty)

        f.trust.setWorkspace(tab, true)
        // 케이블이 아니어도 된다(같은 네트워크).
        let catalog = try BridgeJSON.decoder().decode(BridgeDeckCatalogDTO.self, from: f.call("GET", BridgeDeckConstants.path, from: tab, address: "192.168.0.9").body)
        #expect(catalog.hostAlias == "Test Mac" && catalog.apps.map(\.id) == ["com.apple.Safari", "com.apple.Notes"] && catalog.keys && catalog.media.count == 6)
        #expect(try f.status(f.call("GET", BridgeWorkspaceConstants.path, from: tab)).deck == true)
        let stats = try BridgeJSON.decoder().decode(BridgeDeckStatsDTO.self, from: f.call("GET", BridgeDeckConstants.statsPath, from: tab).body)
        #expect(stats.cpu == 0.25 && stats.battery == nil && stats.frontApp == "Safari")
        #expect(!String(decoding: f.call("GET", BridgeDeckConstants.statsPath, from: tab).body, as: UTF8.self).contains("battery"))   // 모르는 값은 쓰지 않는다

        let ok = try BridgeJSON.decoder().decode(BridgeDeckRunResult.self, from: run(#"{"kind":"app","target":"com.apple.Safari"}"#).body)
        #expect(ok.ok)
        #expect(run(#"{"kind":"app","target":"com.evil.Tool"}"#).status == 404)
        #expect(run(#"{"kind":"shell","target":"rm -rf /"}"#).status == 400)
        #expect(run(#"{"kind":"url","target":"file:///etc/passwd"}"#).status == 400)
        #expect(run("not json").status == 400)
        #expect(run(#"{"kind":"media","target":"playPause"}"#).status == 200)
        #expect(f.deckHost.ran == [.app("com.apple.Safari"), .media(.playPause)])

        // 손쉬운 사용 권한이 없으면 단축키는 호스트에 넘기지 않고 이유를 알린다.
        f.deckHost.keys = false
        let denied = try BridgeJSON.decoder().decode(BridgeDeckRunResult.self, from: run(#"{"kind":"keys","target":"cmd+space"}"#).body)
        #expect(!denied.ok && denied.message?.isEmpty == false && f.deckHost.ran.count == 2)

        let icon = f.call("GET", BridgeDeckConstants.iconPrefix + "com.apple.Safari", from: tab)
        #expect(icon.status == 200 && icon.contentType == "image/png" && icon.body.count == 4)
        #expect(f.call("GET", BridgeDeckConstants.iconPrefix + "com.apple.Notes", from: tab).status == 404)
        #expect(f.call("GET", BridgeDeckConstants.iconPrefix + "..%2F..%2Fetc", from: tab).status == 404)

        // 허용을 끄면 바로 닫힌다.
        f.trust.setWorkspace(tab, false)
        #expect(run(#"{"kind":"media","target":"mute"}"#).status == 403 && f.deckHost.ran.count == 2)
    }
}

// MARK: - 네트워크 화면 흐름: 서버가 연결을 넘긴다(v0.1.4 B2)

private final class UpgradingHandler: BridgeRequestHandling, @unchecked Sendable {
    let lock = NSLock()
    var stream: BridgeDisplayStream?
    var received = Data()
    var closed = false
    var peer: BridgePeer?
    func handle(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard request.headers["upgrade"] == "nb-display" else { respond(.status(404)); return }
        var response = BridgeHTTPResponse.status(101)
        response.upgrade = BridgeUpgradeHandoff(protocolName: "nb-display") { [self] stream in
            stream.onData = { [self] data in lock.lock(); received.append(data); lock.unlock() }
            stream.onClosed = { [self] in lock.lock(); closed = true; lock.unlock() }
            lock.lock(); self.stream = stream; self.peer = peer; lock.unlock()
            return true
        }
        respond(response)
    }
    func openUpload(_ request: BridgeHTTPRequest, peer: BridgePeer) -> Result<BridgeUploadSink, BridgeUploadRejection> { .failure(BridgeUploadRejection(response: .status(404))) }
    var snapshot: (stream: BridgeDisplayStream?, received: Data, closed: Bool) { lock.lock(); defer { lock.unlock() }; return (stream, received, closed) }
}

/// 태블릿 흉내: mTLS로 붙어 받은 바이트를 모은다.
private final class RawClient: @unchecked Sendable {
    let connection: NWConnection
    let lock = NSLock()
    var bytes = Data()
    init(port: UInt16, identity: BridgeIdentity) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity.secIdentity)!)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: tls))
        connection.start(queue: .global())
        read()
    }
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { self.lock.lock(); self.bytes.append(data); self.lock.unlock() }
            if error == nil && !done { self.read() }
        }
    }
    func send(_ text: String) { send(Data(text.utf8)) }
    func send(_ data: Data) { connection.send(content: data, completion: .contentProcessed { _ in }) }
    var received: Data { lock.lock(); defer { lock.unlock() }; return bytes }
}

@Suite("NotchBridge — 같은 네트워크의 화면 흐름: 서버가 연결을 넘긴다 (v0.1.4 B2)")
struct NotchBridgeNetworkDisplayStreamTests {
    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return condition()
    }

    @Test("Upgrade 요청에 101로 답한 뒤 그 연결로 양쪽 바이트가 그대로 오간다 — 2초마다 PING, 태블릿이 끊으면 닫힘을 알린다. 다른 요청은 이전처럼 답하고 닫는다")
    func theServerHandsTheConnectionOver() async throws {
        let handler = UpgradingHandler()
        let server = BridgeServer(identity: BridgeFixtures.identityA, handler: handler)
        let port = try server.start(ports: [0])
        defer { server.stop() }

        let tablet = RawClient(port: port, identity: BridgeFixtures.identityB)
        tablet.send("POST /api/notchbridge/v1/workspace/display/stream?token=x HTTP/1.1\r\nHost: mac\r\nConnection: Upgrade\r\nUpgrade: nb-display\r\nContent-Length: 0\r\n\r\n")
        let head = Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: nb-display\r\nConnection: Upgrade\r\n\r\n".utf8)
        #expect(await waitUntil { tablet.received.count >= head.count && handler.snapshot.stream != nil })
        #expect(tablet.received.prefix(head.count) == head)
        let stream = try #require(handler.snapshot.stream)
        #expect(stream.overNetwork && handler.peer?.fingerprint == BridgeFixtures.identityB.fingerprint.uppercased())

        // 호스트 → 태블릿: 메시지가 그대로 간다. 다 나가면 밀린 것이 없다.
        let config = BridgeDisplayMessage(type: BridgeDisplayMessageType.config, payload: Data("{}".utf8)).encoded
        stream.send(config)
        #expect(await waitUntil { tablet.received.count >= head.count + config.count })
        #expect(tablet.received.dropFirst(head.count).prefix(config.count) == config)
        #expect(await waitUntil { stream.backlog == 0 })
        // 태블릿 → 호스트: 입력이 흐름으로 온다(HTTP로 읽지 않는다).
        let keyframe = BridgeDisplayMessage(type: BridgeDisplayMessageType.keyframe, payload: Data()).encoded
        tablet.send(keyframe); tablet.send(keyframe)
        #expect(await waitUntil { handler.snapshot.received == keyframe + keyframe })
        // 화면이 멈춰 있어도 살아 있음을 알린다.
        let ping = Data([BridgeDisplayMessageType.ping, 0, 0, 0, 0])
        #expect(await waitUntil(6) { tablet.received.dropFirst(head.count + config.count).starts(with: ping) })
        // 태블릿이 끊으면 호스트가 안다 — 그 뒤의 쓰기는 버린다.
        tablet.connection.cancel()
        #expect(await waitUntil { handler.snapshot.closed })
        stream.send(config)
        #expect(stream.backlog == 0)

        // Upgrade가 아닌 요청은 이전처럼 한 번 답하고 닫는다.
        let plain = RawClient(port: port, identity: BridgeFixtures.identityB)
        plain.send("GET /nothing HTTP/1.1\r\nHost: mac\r\nContent-Length: 0\r\n\r\n")
        #expect(await waitUntil { String(decoding: plain.received, as: UTF8.self).hasPrefix("HTTP/1.1 404") })
    }
}
