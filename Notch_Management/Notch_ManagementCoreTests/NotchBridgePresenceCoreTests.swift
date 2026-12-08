import Foundation
import Testing

// 케이블 연결 표시(v0.1.3 B13 실기 수리) — PC ↔ Mac Thunderbolt 케이블로 주고받는 동안 Mac이 그 PC를 "오프라인"으로 보였다.
// 들어오는 연결을 막는 PC는 Mac에 탐색 알림이 닿지 않을 수 있지만, 케이블로 2초마다 Mac의 보낼 목록을 확인한다.
// 실제 케이블·인터페이스 없이: 주소의 길(케이블/같은 네트워크)은 시험이 정한 답을 쓴다. 실기는 사용자 확인으로 한다.

private final class PresenceDelegate: BridgeServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest = BridgeSnapshot()
    private(set) var count = 0
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) { lock.lock(); latest = snapshot; count += 1; lock.unlock() }
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {}
    var snapshot: BridgeSnapshot { lock.lock(); defer { lock.unlock() }; return latest }
    var updates: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite("NotchBridge — 케이블 연결 표시 (v0.1.3 B13 수리)", .serialized)
struct NotchBridgePresenceCoreTests {
    static let windows = BridgeFixtures.identityB.fingerprint

    @Test("케이블 주소에서 온 목록 확인은 20초, 케이블 주소의 알림은 90초 동안 연결로 센다 — 같은 네트워크 확인은 세지 않는다, USB 통로가 먼저")
    func linksExpireAndUSBDoorWins() {
        let now = Date()
        let fresh = now.addingTimeInterval(-5)
        var links = BridgePresence.links(now: now, usbDoors: [], pulls: ["aa": (fresh, true), "BB": (fresh, false)], cableSightings: [:])
        #expect(links == ["AA": .cable], "같은 네트워크에서 온 확인은 케이블 연결이 아니다")
        // 마지막 확인(5초 전) 뒤 30초가 지나면 풀린다(4차 수리 — 케이블을 뽑은 것은 링크 알림이 맡는다).
        #expect(BridgePresence.links(now: now.addingTimeInterval(24), usbDoors: [], pulls: ["AA": (fresh, true)], cableSightings: [:]) == ["AA": .cable])
        #expect(BridgePresence.links(now: now.addingTimeInterval(26), usbDoors: [], pulls: ["AA": (fresh, true)], cableSightings: [:]).isEmpty)
        // 실기 재현(이전 PC 빌드): 2초 확인이 29초 이어지다 22~23초 멈춘다 — 케이블이 꽂힌 동안 표시가 뒤집히지 않는다.
        var last = now
        for second in stride(from: 0.0, through: 300.0, by: 1.0) {
            let t = now.addingTimeInterval(second)
            let phase = second.truncatingRemainder(dividingBy: 51)
            if phase < 29, phase.truncatingRemainder(dividingBy: 2) == 0 { last = t }
            #expect(BridgePresence.links(now: t, usbDoors: [], pulls: ["AA": (last, true)], cableSightings: [:]) == ["AA": .cable], "t+\(second)")
        }
        // 케이블 링크만 살아 있고 응답이 없으면 "확인 중" — 응답한 길이 먼저다.
        #expect(BridgePresence.links(now: now, usbDoors: [], pulls: [:], cableSightings: [:], checking: ["ee"]) == ["EE": .checking])
        #expect(BridgePresence.links(now: now, usbDoors: [], pulls: ["EE": (fresh, true)], cableSightings: [:], checking: ["EE"]) == ["EE": .cable])
        #expect(BridgePresence.links(now: now, usbDoors: [], pulls: [:], cableSightings: ["CC": now.addingTimeInterval(-80)]) == ["CC": .cable])
        #expect(BridgePresence.links(now: now, usbDoors: [], pulls: [:], cableSightings: ["CC": now.addingTimeInterval(-91)]).isEmpty)
        #expect(BridgePresence.links(now: now, usbDoors: ["dd"], pulls: ["DD": (fresh, true)], cableSightings: ["DD": now]) == ["DD": .usb])

        var device = BridgeDevice(fingerprint: "AA", alias: "PC", address: "", port: 0, lastSeen: nil, isTrusted: true)
        #expect(!device.isOnline())
        device.link = .cable
        #expect(device.isOnline(), "케이블로 이어진 기기는 탐색 알림이 없어도 온라인")
        device.link = .checking
        #expect(!device.isOnline(), "케이블이 꽂혔다는 것만으로는 온라인이 아니다")
    }

    private final class CableSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        var active: Bool { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
    }

    private func started(_ root: TemporaryDirectory, delegate: PresenceDelegate, cable: CableSwitch = CableSwitch()) throws -> BridgeService {
        var configuration = BridgeServiceConfiguration(
            alias: "Mac Presence", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
            dataDirectory: root.url.appendingPathComponent("data", isDirectory: true),
            destinationRoot: root.url.appendingPathComponent("tray", isDirectory: true), approvalTimeout: 60)
        configuration.routeForHost = { $0.hasPrefix("169.254.") ? BridgeRoute.usb : BridgeRoute.local }
        configuration.cableLinkActive = { cable.active }
        let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: BridgeFixtures.identityA),
                                    delegate: delegate)
        try service.start()
        // 시작 때의 첫 링크 확인은 비동기다 — 시험은 기다리지 않고 지금 한 번 확인해 둔다(부하가 걸린 전체 실행에서 순서가 갈리지 않게).
        service.checkCable()
        return service
    }

    private func poll(_ service: BridgeService, from address: String, path: String = BridgePullConstants.prefix) async -> Int {
        let request = BridgeHTTPRequest(method: "GET", path: path, query: [:], headers: [:], contentLength: 0)
        return await withCheckedContinuation { continuation in
            service.handle(request, body: Data(), peer: BridgePeer(address: address, fingerprint: Self.windows)) { continuation.resume(returning: $0.status) }
        }
    }

    private func pc(_ delegate: PresenceDelegate) -> BridgeDevice? { delegate.snapshot.devices.first { $0.id == Self.windows.uppercased() } }

    @Test("PC가 케이블 주소에서 보낼 목록을 확인하면 '케이블 연결' — 보낼 주소는 바꾸지 않고, 2초마다 다시 그리지도 않는다")
    func pullOverTheCableShowsACableLink() async throws {
        let root = TemporaryDirectory("bridge-presence-pull"); defer { root.remove() }
        let delegate = PresenceDelegate()
        let service = try started(root, delegate: delegate); defer { service.stop() }
        service.trust(BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "10.0.0.7", port: 53317, isTrusted: true))
        #expect(pc(delegate)?.isOnline() == false)

        #expect(await poll(service, from: "10.0.0.7") == 200)
        #expect(pc(delegate)?.link == nil, "같은 네트워크에서 온 확인은 케이블 연결이 아니다")

        #expect(await poll(service, from: "169.254.113.125") == 200)
        let linked = try #require(pc(delegate))
        #expect(linked.link == .cable && linked.isOnline())
        #expect(linked.address == "10.0.0.7", "표시만 바뀐다 — 보낼 주소(신뢰 기록의 마지막 주소)는 그대로")
        let updates = delegate.updates
        for _ in 0..<5 { #expect(await poll(service, from: "169.254.113.125") == 200) }
        #expect(delegate.updates == updates, "연결 상태가 그대로면 다시 알리지 않는다")

        // 메시지 대기 목록 확인도 같은 근거다.
        #expect(await poll(service, from: "169.254.113.125", path: BridgeMessageConstants.outboxPath) == 200)
        #expect(pc(delegate)?.link == .cable)

        // 루프백(원격 터널)으로 온 확인은 케이블 연결이 아니다 — 케이블 링크는 살아 있으니 "확인 중"(온라인 아님)으로 돌아간다.
        #expect(await poll(service, from: "127.0.0.1") == 200)
        #expect(pc(delegate)?.link == .checking)
        #expect(pc(delegate)?.isOnline() == false)

        // 신뢰를 풀면 케이블로 확인해 갔더라도 연결로 보이지 않는다.
        #expect(await poll(service, from: "169.254.113.125") == 200)
        service.untrust(Self.windows)
        #expect(pc(delegate)?.link == nil)
        #expect(await poll(service, from: "169.254.113.125") == 403)
    }

    private func request(_ service: BridgeService, _ method: String, _ path: String, body: Data = Data(), from address: String) async -> BridgeHTTPResponse {
        let request = BridgeHTTPRequest(method: method, path: path, query: [:], headers: [:], contentLength: Int64(body.count))
        return await withCheckedContinuation { continuation in
            service.handle(request, body: body, peer: BridgePeer(address: address, fingerprint: Self.windows)) { continuation.resume(returning: $0) }
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    @Test("케이블로 목록을 확인해 가는 PC에 보낸 파일·텍스트는 기록 경로가 'usb-pull'(같은 네트워크로 가져가면 이전처럼 'local-pull')")
    func pullsOverTheCableAreRecordedAsUSB() async throws {
        let root = TemporaryDirectory("bridge-presence-route"); defer { root.remove() }
        let delegate = PresenceDelegate()
        let service = try started(root, delegate: delegate); defer { service.stop() }
        let windows = BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true)
        service.trust(windows)
        #expect(await poll(service, from: "169.254.113.125") == 200)

        let file = root.file("보고서.bin")
        try Data(repeating: 7, count: 1024).write(to: file)
        let id = service.send(files: [file], to: windows)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == id }?.route == "usb-pull" })

        guard case .success(let message) = service.messages.send(body: "케이블로 가져갈 글", to: Self.windows) else { Issue.record("시작 실패"); return }
        #expect(await eventually { service.messages.store.record(id: message)?.state == .queued })
        let outbox = await request(service, "GET", BridgeMessageConstants.outboxPath, from: "169.254.113.125")
        let offered = try BridgeJSON.decoder().decode(BridgeMessageOutboxDTO.self, from: outbox.body).messages
        let dto = try #require(offered.first { $0.id == message })
        let ack = try BridgeJSON.encoder().encode(BridgeMessageAckDTO(id: dto.id, sha256: dto.sha256, persisted: true))
        #expect(await request(service, "POST", BridgeMessageConstants.ackPath, body: ack, from: "169.254.113.125").status == 200)
        let record = service.messages.store.record(id: message)
        #expect(record?.state == .receivedAndPersisted && record?.route == "usb-pull")
        #expect(BridgeRoute.label("usb-pull") == "USB")

        // 같은 네트워크로 가져가면 이전과 같다.
        guard case .success(let lan) = service.messages.send(body: "같은 네트워크로 가져갈 글", to: Self.windows) else { Issue.record("시작 실패"); return }
        #expect(await eventually { service.messages.store.record(id: lan)?.state == .queued })
        let lanOutbox = await request(service, "GET", BridgeMessageConstants.outboxPath, from: "10.0.0.7")
        let lanDTO = try #require(try BridgeJSON.decoder().decode(BridgeMessageOutboxDTO.self, from: lanOutbox.body).messages.first { $0.id == lan })
        let lanAck = try BridgeJSON.encoder().encode(BridgeMessageAckDTO(id: lanDTO.id, sha256: lanDTO.sha256, persisted: true))
        #expect(await request(service, "POST", BridgeMessageConstants.ackPath, body: lanAck, from: "10.0.0.7").status == 200)
        #expect(service.messages.store.record(id: lan)?.route == "local-pull")
    }

    @Test("2차 수리: 케이블을 뽑으면 그 자리에서 해제, 다시 꽂으면 응답 전까지 '확인 중'(온라인 아님), PC가 응답하면 '케이블 연결'")
    func unplugClearsAtOnceAndReplugShowsCheckingUntilThePCAnswers() async throws {
        let root = TemporaryDirectory("bridge-presence-unplug"); defer { root.remove() }
        let delegate = PresenceDelegate()
        let cable = CableSwitch()
        let service = try started(root, delegate: delegate, cable: cable); defer { service.stop() }
        service.trust(BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true))
        #expect(await poll(service, from: "169.254.113.125") == 200)
        #expect(pc(delegate)?.link == .cable)

        cable.active = false
        service.checkCable()
        #expect(pc(delegate)?.link == nil, "링크 알림을 받으면 기다리지 않고 해제한다")
        #expect(pc(delegate)?.isOnline() == false)

        cable.active = true
        service.checkCable()
        #expect(pc(delegate)?.link == .checking, "전에 케이블로 이어졌던 기기는 '확인 중'")
        #expect(pc(delegate)?.isOnline() == false, "응답 전에는 온라인이 아니다")

        #expect(await poll(service, from: "169.254.113.125") == 200)
        #expect(pc(delegate)?.link == .cable)
    }

    @Test("Galaxy USB 통로가 열린 동안 'USB 케이블 직접 연결', 닫히면 바로 사라진다")
    func usbDoorShowsAUSBLinkUntilClosed() async throws {
        let root = TemporaryDirectory("bridge-presence-usb"); defer { root.remove() }
        let delegate = PresenceDelegate()
        let service = try started(root, delegate: delegate); defer { service.stop() }
        service.trust(BridgeDevice(fingerprint: Self.windows, alias: "Galaxy", address: "", port: 0, isTrusted: true))
        service.setUSBDoor(fingerprint: Self.windows, port: 45555)
        #expect(pc(delegate)?.link == .usb)
        #expect(pc(delegate)?.isOnline() == true)
        service.setUSBDoor(fingerprint: Self.windows, port: nil)
        #expect(pc(delegate)?.link == nil)
        #expect(pc(delegate)?.isOnline() == false)
    }
}
