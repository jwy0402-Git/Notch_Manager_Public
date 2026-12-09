import Foundation
import Network
import Testing

// USB 직접 연결(v0.1.3 B12) — 케이블 대신 메모리 통로로 다중화 계층과 그 위의 실제 엔진 전송을 확인한다.
// 실제 USB·Galaxy는 쓰지 않는다(그건 실기). 여기서 보는 것: 틀이 계약과 같다, 여러 흐름이 섞이지 않는다,
// 큰 데이터가 손상 없이 간다(통로가 작은 조각으로 줘도), 통로가 끊기면 닫힌다, 엔진이 이 길로 파일·텍스트를 보내고 경로를 "usb"로 적는다.

private func waitUntil(_ timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

/// 받은 것을 그대로 돌려주는 TCP 서버(루프백).
private final class EchoServer: @unchecked Sendable {
    let listener: NWListener
    private let queue = DispatchQueue(label: "echo")
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            func loop() {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                    if let data, !data.isEmpty {
                        connection.send(content: data, completion: .contentProcessed { _ in if done || error != nil { connection.cancel() } else { loop() } })
                    } else if done || error != nil {
                        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
                    } else {
                        loop()
                    }
                }
            }
            loop()
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }
}

/// 문으로 접속해 보내고, 같은 양이 돌아올 때까지 읽는다.
private func roundTrip(port: Int, payload: Data) async -> Data {
    await withCheckedContinuation { continuation in
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        let queue = DispatchQueue(label: "client-\(UUID().uuidString)")
        var received = Data()
        var finished = false
        func finish() { if !finished { finished = true; connection.cancel(); continuation.resume(returning: received) } }
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                if let data { received.append(data) }
                if received.count >= payload.count || done || error != nil { finish() } else { read() }
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: payload, completion: .contentProcessed { _ in })
                read()
            case .failed, .cancelled: queue.async { finish() }
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 30) { finish() }
    }
}

private struct FrameVectors: Decodable {
    struct Frame: Decodable { let name: String; let type: UInt8; let stream: UInt32; let payloadHex: String; let hex: String }
    let preface: String
    let maxPayload: Int
    let initialWindow: Int
    let frames: [Frame]

    static func load() throws -> FrameVectors {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NotchBridge_Shared/contracts/usb_link_frames.json")
        return try JSONDecoder().decode(FrameVectors.self, from: Data(contentsOf: url))
    }
}

private func data(hex: String) -> Data {
    var out = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        out.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return out
}

private func hello(_ name: String, fingerprint: String = String(repeating: "AB", count: 32), port: Int) -> BridgeUSBHello {
    BridgeUSBHello(fingerprint: fingerprint, alias: name, platform: "macos", serverPort: port)
}

@Suite("NotchBridge — USB 직접 연결의 다중화 계층 (v0.1.3 B12)", .serialized)
struct NotchBridgeUSBLinkCoreTests {
    @Test("틀은 공통 계약과 바이트 단위로 같다(Kotlin·Rust와 같은 파일). 통로가 한 바이트씩 줘도 같은 프레임으로 읽힌다")
    func framesMatchTheSharedContract() throws {
        let vectors = try FrameVectors.load()
        #expect(data(hex: vectors.preface) == BridgeUSBFrame.preface)
        #expect(vectors.maxPayload == BridgeUSBFrame.maxPayload && vectors.initialWindow == BridgeUSBFrame.initialWindow)
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 1)
        try a.write(BridgeUSBFrame.preface)
        for vector in vectors.frames {
            let frame = BridgeUSBFrame(type: try #require(BridgeUSBFrameType(rawValue: vector.type)), stream: vector.stream, payload: data(hex: vector.payloadHex))
            #expect(frame.encoded == data(hex: vector.hex), "\(vector.name)")
            try a.write(frame.encoded)
        }
        let reader = BridgeUSBFrameReader(channel: b)
        try reader.readPreface()
        for vector in vectors.frames {
            let frame = try reader.next()
            #expect(frame.type.rawValue == vector.type && frame.stream == vector.stream && frame.payload == data(hex: vector.payloadHex), "\(vector.name)")
        }
        // 잘못된 서문·모르는 종류·너무 큰 길이는 거부한다.
        let (c, d) = BridgeUSBMemoryChannel.pair()
        try c.write(Data("HELLO!!".utf8))
        #expect(throws: BridgeUSBError.badPreface) { try BridgeUSBFrameReader(channel: d).readPreface() }
        let (e, f) = BridgeUSBMemoryChannel.pair()
        try e.write(Data([99, 0, 0, 0, 1, 0, 0, 0, 0]))
        #expect(throws: BridgeUSBError.badFrame) { try BridgeUSBFrameReader(channel: f).next() }
        let (g, h) = BridgeUSBMemoryChannel.pair()
        try g.write(Data([3, 0, 0, 0, 1, 0, 1, 0, 0]))
        #expect(throws: BridgeUSBError.badFrame) { try BridgeUSBFrameReader(channel: h).next() }
    }

    @Test("문으로 들어온 접속이 건너편 서버로 이어진다: 양방향, 여러 흐름 동시에, 8MB도 손상 없이(통로가 작은 조각으로 줘도)")
    func streamsCrossTheLinkBothWaysWithoutMixing() async throws {
        let (hostEcho, accessoryEcho) = (try EchoServer(), try EchoServer())
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 1500)
        let host = BridgeUSBMux(channel: a, role: .host, hello: hello("Mac", port: hostEcho.port), localServerPort: { hostEcho.port })
        let accessory = BridgeUSBMux(channel: b, role: .accessory, hello: hello("Galaxy", port: accessoryEcho.port), localServerPort: { accessoryEcho.port })
        final class Seen: @unchecked Sendable { var peers: [String] = []; let lock = NSLock() }
        let seen = Seen()
        host.onPeer = { peer, door in seen.lock.lock(); seen.peers.append("host sees \(peer.alias) door \(door > 0)"); seen.lock.unlock() }
        accessory.onPeer = { peer, door in seen.lock.lock(); seen.peers.append("accessory sees \(peer.alias) door \(door > 0)"); seen.lock.unlock() }
        try host.start(); try accessory.start()
        defer { host.close(); accessory.close() }
        #expect(await waitUntil { seen.lock.lock(); defer { seen.lock.unlock() }; return seen.peers.count == 2 })
        #expect(Set(seen.peers) == ["host sees Galaxy door true", "accessory sees Mac door true"])
        #expect(host.peer?.serverPort == accessoryEcho.port)

        func bytes(_ count: Int, seed: UInt8) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }) }
        // 호스트 → 액세서리 서버, 액세서리 → 호스트 서버, 그리고 큰 것 하나를 동시에.
        async let small = roundTrip(port: host.doorPort, payload: bytes(70_000, seed: 1))
        async let reverse = roundTrip(port: accessory.doorPort, payload: bytes(90_000, seed: 2))
        async let large = roundTrip(port: host.doorPort, payload: bytes(8 << 20, seed: 3))
        async let another = roundTrip(port: host.doorPort, payload: bytes(1, seed: 4))
        let (s, r, l, o) = await (small, reverse, large, another)
        #expect(s == bytes(70_000, seed: 1))
        #expect(r == bytes(90_000, seed: 2))
        #expect(l == bytes(8 << 20, seed: 3))
        #expect(o == bytes(1, seed: 4))
    }

    @Test("케이블이 뽑히면(통로가 끊기면) 양쪽이 닫히고 문이 사라진다. 서버가 없는 쪽으로 여는 흐름은 바로 끊긴다")
    func aBrokenLinkClosesBothSides() async throws {
        let echo = try EchoServer()
        let (a, b) = BridgeUSBMemoryChannel.pair()
        let host = BridgeUSBMux(channel: a, role: .host, hello: hello("Mac", port: 0), localServerPort: { 0 })
        let accessory = BridgeUSBMux(channel: b, role: .accessory, hello: hello("Galaxy", port: echo.port), localServerPort: { echo.port })
        final class Flag: @unchecked Sendable { var closed = 0; let lock = NSLock() }
        let flag = Flag()
        host.onClosed = { flag.lock.lock(); flag.closed += 1; flag.lock.unlock() }
        accessory.onClosed = { flag.lock.lock(); flag.closed += 1; flag.lock.unlock() }
        try host.start(); try accessory.start()
        #expect(await waitUntil { host.peer != nil && accessory.peer != nil })
        // 호스트 쪽 엔진 서버가 없다(포트 0) — 액세서리가 여는 흐름은 데이터 없이 끝난다.
        #expect(await roundTrip(port: accessory.doorPort, payload: Data("x".utf8)).isEmpty)
        #expect(await roundTrip(port: host.doorPort, payload: Data("still works".utf8)) == Data("still works".utf8))
        a.close()   // 케이블 분리
        #expect(await waitUntil { host.isClosed && accessory.isClosed })
        #expect(await waitUntil { flag.lock.lock(); defer { flag.lock.unlock() }; return flag.closed == 2 })
        #expect(await roundTrip(port: host.doorPort, payload: Data("after".utf8)).isEmpty)
    }

    @Test("엔진이 USB 통로로 파일과 텍스트를 보낸다 — 같은 mTLS·같은 신뢰 확인, 기록의 경로는 usb. 신뢰하지 않은 기기는 이 길로도 거부된다")
    func enginesTransferOverTheLinkAndRecordTheRoute() async throws {
        let root = TemporaryDirectory("bridge-usb"); defer { root.remove() }
        final class Delegate: BridgeServiceDelegate, @unchecked Sendable {
            weak var service: BridgeService?
            let lock = NSLock(); var files: [URL] = []
            func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
                if let pending = snapshot.pendingIncoming { let s = service; DispatchQueue.global().async { s?.resolveIncoming(id: pending.id, decision: .acceptOnce) } }
            }
            func bridgeDidFinalizeFile(at url: URL, from alias: String) { lock.lock(); files.append(url); lock.unlock() }
            var received: [URL] { lock.lock(); defer { lock.unlock() }; return files }
        }
        func make(_ name: String, _ identity: BridgeIdentity) -> (BridgeService, Delegate) {
            let delegate = Delegate()
            let configuration = BridgeServiceConfiguration(alias: name, deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
                                                           dataDirectory: root.url.appendingPathComponent("\(name)-data", isDirectory: true),
                                                           destinationRoot: root.url.appendingPathComponent("\(name)-tray", isDirectory: true))
            let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: identity), delegate: delegate)
            delegate.service = service
            return (service, delegate)
        }
        let (mac, _) = make("Mac", BridgeFixtures.identityA)
        let (phone, phoneDelegate) = make("Galaxy", BridgeFixtures.identityB)
        try mac.start(); defer { mac.stop() }
        try phone.start(); defer { phone.stop() }
        // 케이블(메모리 통로)로 잇는다. 서로의 네트워크 주소는 모른다 — 이 길뿐이다.
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 8192)
        let host = BridgeUSBMux(channel: a, role: .host, hello: BridgeUSBHello(fingerprint: BridgeFixtures.identityA.fingerprint, alias: "Mac", platform: "macos", serverPort: Int(mac.listeningPort ?? 0)), localServerPort: { Int(mac.listeningPort ?? 0) })
        let accessory = BridgeUSBMux(channel: b, role: .accessory, hello: BridgeUSBHello(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "Galaxy", platform: "android", serverPort: Int(phone.listeningPort ?? 0)), localServerPort: { Int(phone.listeningPort ?? 0) })
        host.onPeer = { peer, door in mac.setUSBDoor(fingerprint: peer.fingerprint, port: door) }
        accessory.onPeer = { peer, door in phone.setUSBDoor(fingerprint: peer.fingerprint, port: door) }
        try host.start(); try accessory.start()
        defer { host.close(); accessory.close() }
        #expect(await waitUntil { mac.usbConnectedFingerprints == [BridgeFixtures.identityB.fingerprint.uppercased()] && !phone.usbConnectedFingerprints.isEmpty })

        let galaxy = BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "Galaxy", address: "", port: 0, isTrusted: true)
        mac.trust(galaxy)
        // Galaxy가 Mac을 신뢰하기 전: 이 길로도 거부된다(USB라고 인증을 건너뛰지 않는다).
        guard case .success(let refused) = mac.messages.send(body: "신뢰 전", to: galaxy.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { mac.messages.store.record(id: refused)?.state == .failed })
        #expect(mac.messages.store.record(id: refused)?.error == "UNTRUSTED_DEVICE" && phone.messages.store.all.isEmpty)

        phone.trust(BridgeDevice(fingerprint: BridgeFixtures.identityA.fingerprint, alias: "Mac", address: "", port: 0, isTrusted: true))
        let body = "케이블로 보낸 글\r\n\t탭  "
        guard case .success(let text) = mac.messages.send(body: body, to: galaxy.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { mac.messages.store.record(id: text)?.state == .receivedAndPersisted })
        #expect(mac.messages.store.record(id: text)?.route == "usb")
        #expect(phone.messages.store.record(id: text).map { Array($0.body.utf8) } == Array(body.utf8))

        let file = root.file("사진 원본.bin")
        try Data((0..<(3 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) }).write(to: file)
        let id = mac.send(files: [file], to: galaxy)
        #expect(await waitUntil(30) { mac.history.record(id: id)?.state == .completed })
        #expect(mac.history.record(id: id)?.route == "usb")
        #expect(await waitUntil { phoneDelegate.received.count == 1 })
        // 같은 이유(빈 배열 인덱싱으로 프로세스가 죽는 것)로 `#require`로 먼저 끊는다.
        let usbReceived = try #require(phoneDelegate.received.first, "USB로 받은 파일이 없다 — 시간 안에 오지 않음")
        #expect(try BridgeChecksum.sha256(of: usbReceived) == BridgeChecksum.sha256(of: file))
        // 반대 방향(Galaxy → Mac)도 같은 통로로.
        guard case .success(let back) = phone.messages.send(body: "답장", to: BridgeFixtures.identityA.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { phone.messages.store.record(id: back)?.state == .receivedAndPersisted })
        #expect(phone.messages.store.record(id: back)?.route == "usb" && mac.messages.store.record(id: back)?.body == "답장")
        // 받은 쪽 기록의 경로도 "usb"다(루프백으로 들어오지만 원격 터널이 아니다 — 실기에서 "원격"으로 적히던 것).
        #expect(mac.messages.store.record(id: back)?.route == "usb")
        // 케이블을 뽑으면 그 길이 사라진다 — 다른 길이 없으면 닿지 않음으로 끝난다.
        host.onClosed = { mac.setUSBDoor(fingerprint: BridgeFixtures.identityB.fingerprint, port: nil) }
        a.close()
        #expect(await waitUntil { mac.usbConnectedFingerprints.isEmpty })
        guard case .success(let after) = mac.messages.send(body: "분리 뒤", to: galaxy.fingerprint) else { Issue.record("시작 실패"); return }
        #expect(await waitUntil { mac.messages.store.record(id: after)?.state == .failed })
        #expect(mac.messages.store.record(id: after)?.error == "DEVICE_OFFLINE")
    }
}

@Suite("NotchBridge — USB 액세서리 규칙 (v0.1.3 B12)")
struct NotchBridgeUSBAccessoryCoreTests {
    @Test("휴대폰으로 보이는 기기에만 말을 건다 — 같은 회사의 외장 SSD·키보드·허브·이미 액세서리 모드인 기기에는 걸지 않는다")
    func probesOnlyPhones() {
        // Galaxy(파일 전송 + ADB): MTP(6) + 벤더 지정(255)
        #expect(BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x6860, interfaceClasses: [6, 255]))
        // Galaxy(USB 테더링 + ADB): RNDIS(224) + CDC 데이터(10) + 벤더 지정(255)
        #expect(BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x6864, interfaceClasses: [224, 10, 255]))
        // Samsung T7 외장 SSD: 저장 장치(8) — 벤더 ID는 휴대폰과 같다
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x4001, interfaceClasses: [8]))
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x1234, interfaceClasses: [3]))
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x1234, interfaceClasses: [6, 8]))
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x05AC, product: 0x12A8, interfaceClasses: [6, 255]), "모르는 회사(Apple)")
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x04E8, product: 0x6860, interfaceClasses: []), "인터페이스를 아직 모른다")
        #expect(!BridgeUSBAccessory.shouldProbe(vendor: 0x18D1, product: 0x2D01, interfaceClasses: [255, 255]), "이미 액세서리 모드")
        #expect(BridgeUSBAccessory.isAccessory(vendor: 0x18D1, product: 0x2D00) && BridgeUSBAccessory.isAccessory(vendor: 0x18D1, product: 0x2D01))
        #expect(!BridgeUSBAccessory.isAccessory(vendor: 0x18D1, product: 0x4EE7) && !BridgeUSBAccessory.isAccessory(vendor: 0x04E8, product: 0x2D00))
        #expect(BridgeUSBAccessory.strings.count == 6 && BridgeUSBAccessory.strings[0] == "NixusLab" && BridgeUSBAccessory.strings[1] == "NotchBridge" && BridgeUSBAccessory.strings[3] == "1")
    }

    @Test("구성 설명자에서 액세서리 인터페이스의 벌크 끝점을 찾는다(ADB 인터페이스는 건너뛴다)")
    func findsTheAccessoryEndpoints() {
        func interface(_ number: UInt8, _ cls: UInt8, _ sub: UInt8, _ proto: UInt8) -> [UInt8] { [9, 4, number, 0, 2, cls, sub, proto, 0] }
        func endpoint(_ address: UInt8, _ attributes: UInt8, _ packet: UInt16) -> [UInt8] { [7, 5, address, attributes, UInt8(packet & 0xFF), UInt8(packet >> 8), 0] }
        let header: [UInt8] = [9, 2, 55, 0, 2, 1, 0, 0x80, 250]
        // 액세서리(0x2D01): if0 = 액세서리(255/255/0), if1 = ADB(255/66/1)
        let both = Data(header + interface(0, 255, 255, 0) + endpoint(0x81, 2, 512) + endpoint(0x01, 2, 512) + interface(1, 255, 66, 1) + endpoint(0x82, 2, 512) + endpoint(0x02, 2, 512))
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: both) == .init(interfaceNumber: 0, input: 0x81, output: 0x01, maxPacket: 512))
        // 순서가 바뀌어도(ADB가 먼저) 액세서리 인터페이스를 고른다.
        let reversed = Data(header + interface(0, 255, 66, 1) + endpoint(0x81, 2, 512) + endpoint(0x01, 2, 512) + interface(1, 255, 255, 0) + endpoint(0x83, 2, 1024) + endpoint(0x02, 2, 1024))
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: reversed) == .init(interfaceNumber: 1, input: 0x83, output: 0x02, maxPacket: 1024))
        // 인터럽트 끝점(3)은 벌크가 아니다. 액세서리 인터페이스가 없으면 nil. 깨진 설명자에도 죽지 않는다.
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: Data(header + interface(0, 255, 255, 0) + endpoint(0x81, 3, 64) + endpoint(0x01, 2, 512))) == nil)
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: Data(header + interface(0, 6, 1, 1) + endpoint(0x81, 2, 512) + endpoint(0x01, 2, 512))) == nil)
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: Data([9, 2, 55, 0, 9, 4, 0])) == nil)
        #expect(BridgeUSBAccessory.bulkEndpoints(configuration: Data([0, 0, 0])) == nil)
    }

    @Test("패킷 크기의 배수 길이는 마지막 한 바이트를 따로 보낸다(휴대폰 쪽 읽기가 멈추지 않게) — 내용은 그대로")
    func writesAvoidExactPacketMultiples() {
        let exact = Data(repeating: 7, count: 1024)
        let chunks = BridgeUSBAccessory.writeChunks(exact, maxPacket: 512)
        #expect(chunks.map(\.count) == [1023, 1] && chunks.reduce(Data(), +) == exact)
        #expect(BridgeUSBAccessory.writeChunks(Data(repeating: 1, count: 1000), maxPacket: 512).map(\.count) == [1000])
        #expect(BridgeUSBAccessory.writeChunks(Data(), maxPacket: 512).isEmpty)
        #expect(BridgeUSBAccessory.writeChunks(Data([1]), maxPacket: 1).map(\.count) == [1])
    }
}

@Suite("NotchBridge — USB 통로 동기화 (v0.1.3 B12)")
struct NotchBridgeUSBSyncCoreTests {
    private final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

    private func sync(_ channel: BridgeUSBChannel) -> (DispatchSemaphore, Box<Data?>) {
        let done = DispatchSemaphore(value: 0), out = Box<Data?>(nil)
        Thread.detachNewThread { out.value = try? BridgeUSBSync.perform(channel: channel); done.signal() }
        return (done, out)
    }

    @Test("이전 연결이 남긴 바이트(서문·HELLO·옛 SYNC/ACK)를 버리고, 새 연결의 첫 바이트부터 받는다")
    func discardsStaleBytes() throws {
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 7)
        // b가 꺼지기 전에 써 둔 것들이 a 쪽에 남아 있다.
        try b.write(BridgeUSBFrame.preface + BridgeUSBFrame(type: .hello, stream: 0, payload: Data("{\"stale\":true}".utf8)).encoded)
        try b.write(BridgeUSBSync.syncMagic + Data(repeating: 9, count: 16) + BridgeUSBSync.ackMagic + Data(repeating: 8, count: 16))
        try a.write(Data(repeating: 0xEE, count: 300))   // a의 옛 바이트도 b 쪽에 남아 있다
        let (doneA, leftA) = sync(a), (doneB, leftB) = sync(b)
        #expect(doneA.wait(timeout: .now() + 10) == .success && doneB.wait(timeout: .now() + 10) == .success)
        #expect(leftA.value == Data() && leftB.value == Data())
        try a.write(Data("fresh-a".utf8)); try b.write(Data("fresh-b".utf8))
        #expect(try b.read(maxLength: 100) == Data("fresh-a".utf8) && a.read(maxLength: 100) == Data("fresh-b".utf8))
    }

    @Test("연결이 깨지면(프레임이 아닌 바이트) 같은 통로에서 다시 맞추고 다시 이어진다 — 통로가 닫히면 끝난다")
    func relinksOnTheSameChannel() throws {
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 4096)
        let hostUps = Box(0), hostDowns = Box(0), phoneUps = Box(0)
        let hostUp = DispatchSemaphore(value: 0), phoneUp = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        let host = BridgeUSBLinkRunner(channel: a, role: .host, hello: { BridgeUSBHello(fingerprint: "AA", alias: "mac", platform: "macos", serverPort: 0) }, localServerPort: { 0 })
        host.onPeer = { peer, door in #expect(door > 0 && peer.alias == "phone"); hostUps.value += 1; hostUp.signal() }
        host.onDown = { _ in hostDowns.value += 1 }
        host.onEnded = { ended.signal() }
        let phone = BridgeUSBLinkRunner(channel: b, role: .accessory, hello: { BridgeUSBHello(fingerprint: "BB", alias: "phone", platform: "android", serverPort: 0) }, localServerPort: { 0 })
        phone.onPeer = { _, _ in phoneUps.value += 1; phoneUp.signal() }
        host.start(); phone.start()
        #expect(hostUp.wait(timeout: .now() + 10) == .success && phoneUp.wait(timeout: .now() + 10) == .success)
        // 통로에 프레임이 아닌 바이트가 끼어든다(건너편 앱이 다시 시작해 보낸 것과 같은 상황).
        try b.write(Data(repeating: 0xFF, count: 9))
        #expect(hostUp.wait(timeout: .now() + 10) == .success && phoneUp.wait(timeout: .now() + 10) == .success)
        #expect(hostUps.value == 2 && phoneUps.value == 2 && hostDowns.value == 1)
        phone.close()
        #expect(ended.wait(timeout: .now() + 10) == .success)
        #expect(hostDowns.value == 2)
        host.close()
    }
}

// MARK: - 서비스 흐름과 쓰기 차선(v0.1.4 B1)

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var closedCount = 0
    private var stamps: [Date] = []
    func append(_ data: Data) { lock.lock(); bytes.append(data); stamps.append(Date()); lock.unlock() }
    func markClosed() { lock.lock(); closedCount += 1; lock.unlock() }
    var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
    var closed: Int { lock.lock(); defer { lock.unlock() }; return closedCount }
    var firstArrival: Date? { lock.lock(); defer { lock.unlock() }; return stamps.first }
}

/// 느린 통로(쓰기마다 잠깐 쉰다) — 차선 순서를 관찰할 수 있게 한다.
private final class SlowChannel: BridgeUSBChannel, @unchecked Sendable {
    private let base: BridgeUSBChannel
    private let delay: TimeInterval
    init(_ base: BridgeUSBChannel, delay: TimeInterval) { self.base = base; self.delay = delay }
    func read(maxLength: Int) throws -> Data { try base.read(maxLength: maxLength) }
    func write(_ data: Data) throws { Thread.sleep(forTimeInterval: delay); try base.write(data) }
    func close() { base.close() }
}

private func serviceHello(_ name: String, port: Int = 0, services: [String]? = [BridgeUSBHello.serviceStreams]) -> BridgeUSBHello {
    BridgeUSBHello(fingerprint: String(repeating: "AB", count: 32), alias: name, platform: "macos", serverPort: port, services: services)
}

@Suite("NotchBridge — USB 서비스 흐름과 쓰기 차선 (v0.1.4 B1)", .serialized)
struct NotchBridgeUSBServiceCoreTests {
    @Test("서비스 흐름은 엔진 서버를 거치지 않고 양방향으로 바이트를 나른다 — 허락(WINDOW)보다 큰 것도 손상 없이, 끝나면 양쪽에 알린다")
    func serviceStreamsCarryBytesBothWays() async throws {
        let (a, b) = BridgeUSBMemoryChannel.pair(chunk: 1500)
        let host = BridgeUSBMux(channel: a, role: .host, hello: serviceHello("Mac"), localServerPort: { 0 })
        let tablet = BridgeUSBMux(channel: b, role: .accessory, hello: serviceHello("Tab"), localServerPort: { 0 })
        let (atHost, atTablet) = (Collected(), Collected())
        final class Box: @unchecked Sendable { var stream: BridgeUSBServiceStream?; var request: BridgeUSBServiceOpen? }
        let box = Box()
        host.onService = { stream in
            guard stream.request.service == "display" else { return false }
            box.stream = stream; box.request = stream.request
            stream.onData = { atHost.append($0) }
            stream.onClosed = { atHost.markClosed() }
            return true
        }
        try host.start(); try tablet.start()
        defer { host.close(); tablet.close() }
        #expect(await waitUntil { host.peer != nil && tablet.peer != nil })
        let opened = try #require(tablet.openService(BridgeUSBServiceOpen(service: "display", token: "t-1")))
        opened.onData = { atTablet.append($0) }
        opened.onClosed = { atTablet.markClosed() }
        #expect(opened.id % 2 == 0, "the accessory opens even streams")
        let up = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        opened.send(up)
        #expect(await waitUntil { atHost.data.count == up.count })
        #expect(atHost.data == up && box.request == BridgeUSBServiceOpen(service: "display", token: "t-1"))
        // 1MB는 처음 허락(256KB)의 네 배다 — 받는 쪽이 허락을 돌려줘야 끝까지 간다.
        let down = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let reply = try #require(box.stream)
        reply.send(down)
        #expect(reply.backlog > 0)
        #expect(await waitUntil { atTablet.data.count == down.count })
        #expect(atTablet.data == down)
        #expect(await waitUntil { reply.backlog == 0 })
        // 모르는 서비스는 바로 끊긴다.
        let refused = try #require(tablet.openService(BridgeUSBServiceOpen(service: "nope")))
        let refusedSeen = Collected()
        refused.onClosed = { refusedSeen.markClosed() }
        #expect(await waitUntil { refusedSeen.closed == 1 })
        opened.close()
        #expect(await waitUntil { atHost.closed == 1 && atTablet.closed == 1 })
    }

    @Test("서비스 흐름을 모르는 상대(v0.1.3)에게는 열지 않는다 — 본문 있는 OPEN이 엔진 서버로 흘러가지 않게")
    func serviceStreamsAreNotOpenedTowardOldPeers() async throws {
        let echo = try EchoServer()
        let (a, b) = BridgeUSBMemoryChannel.pair()
        let host = BridgeUSBMux(channel: a, role: .host, hello: serviceHello("Mac", port: echo.port, services: nil), localServerPort: { echo.port })
        let tablet = BridgeUSBMux(channel: b, role: .accessory, hello: serviceHello("Tab"), localServerPort: { 0 })
        try host.start(); try tablet.start()
        defer { host.close(); tablet.close() }
        #expect(await waitUntil { host.peer != nil && tablet.peer != nil })
        #expect(tablet.peer?.supportsServiceStreams == false && host.peer?.supportsServiceStreams == true)
        #expect(tablet.openService(BridgeUSBServiceOpen(service: "display")) == nil)
        // 엔진 흐름은 그대로 된다.
        #expect(await roundTrip(port: tablet.doorPort, payload: Data("old path".utf8)) == Data("old path".utf8))
        // 옛 소개(서비스 목록 없음)는 그대로 읽힌다.
        let old = try BridgeJSON.decoder().decode(BridgeUSBHello.self, from: Data(#"{"version":1,"fingerprint":"AA","alias":"x","platform":"android","serverPort":1}"#.utf8))
        #expect(old.services == nil && !old.supportsServiceStreams)
    }

    @Test("파일이 케이블을 채우는 중에도 서비스 흐름(화면·입력)은 먼저 나간다 — 대용량 전송이 끝나기 전에 도착한다")
    func serviceFramesOvertakeBulkTransfers() async throws {
        let sink = try EchoServer()
        let (a, b) = BridgeUSBMemoryChannel.pair()
        // 쓰기마다 2ms: 4MB(16KB 프레임 약 256개)를 메아리까지 돌리면 1초를 넘긴다.
        let host = BridgeUSBMux(channel: SlowChannel(a, delay: 0.002), role: .host, hello: serviceHello("Mac"), localServerPort: { 0 })
        let tablet = BridgeUSBMux(channel: SlowChannel(b, delay: 0.002), role: .accessory, hello: serviceHello("Tab", port: sink.port), localServerPort: { sink.port })
        let atTablet = Collected()
        tablet.onService = { stream in
            stream.onData = { atTablet.append($0) }
            return true
        }
        try host.start(); try tablet.start()
        defer { host.close(); tablet.close() }
        #expect(await waitUntil { host.peer != nil && tablet.peer != nil })
        let stream = try #require(host.openService(BridgeUSBServiceOpen(service: "display")))
        let payload = Data((0..<(4 << 20)).map { UInt8(truncatingIfNeeded: $0) })
        let started = Date()
        async let bulk = roundTrip(port: host.doorPort, payload: payload)
        try await Task.sleep(nanoseconds: 150_000_000)   // 파일이 차선을 채운 뒤에
        let sent = Date()
        stream.send(Data("frame".utf8))
        #expect(await waitUntil { atTablet.data == Data("frame".utf8) })
        let arrival = try #require(atTablet.firstArrival)
        let echoed = await bulk
        let bulkDone = Date()
        #expect(echoed == payload)
        #expect(arrival.timeIntervalSince(sent) < 0.25, "the frame waited \(arrival.timeIntervalSince(sent))s behind bulk data")
        #expect(bulkDone.timeIntervalSince(started) > arrival.timeIntervalSince(started) + 0.3, "bulk was still running when the frame arrived")
    }
}
