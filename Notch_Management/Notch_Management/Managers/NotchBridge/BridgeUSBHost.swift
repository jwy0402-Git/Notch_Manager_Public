import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

// MARK: - USB 직접 연결(v0.1.3 B12) — Mac 쪽 USB 호스트
//
// 케이블로 꽂힌 Android 휴대폰을 찾아 액세서리 모드로 바꾸고, 생긴 벌크 통로 위에 `BridgeUSBMux`를 올린다.
// 통로가 서면 엔진에 "이 기기는 USB 문으로 간다"고 알린다(`BridgeService.setUSBDoor`). 인증은 엔진의 mTLS가 그대로 한다.
// 테더링·개발자 옵션·드라이버가 필요 없다. 휴대폰에는 처음 한 번 "이 액세서리에 NotchBridge를 열까요?"가 뜬다.
//
// 말을 거는 대상은 Android 휴대폰으로 보이는 기기뿐이다(`BridgeUSBAccessory.shouldProbe`) — 저장 장치·키보드 등은 건드리지 않는다.
// 한 번 꽂을 때 한 번만 전환을 시도한다. 실패는 조용히 넘어간다(파일 트레이·LAN 전송과 무관).

/// 벌크 끝점 한 쌍 위의 통로.
nonisolated final class BridgeUSBPipeChannel: BridgeUSBChannel, @unchecked Sendable {
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private let maxPacket: Int
    private let lock = NSLock()
    private var closed = false
    /// 휴대폰에서 한 번이라도 받았다(휴대폰의 앱이 통로를 열었다).
    private var established = false

    init(interface: IOUSBHostInterface, endpoints: BridgeUSBAccessory.Endpoints) throws {
        self.interface = interface
        input = try interface.copyPipe(withAddress: Int(endpoints.input))
        output = try interface.copyPipe(withAddress: Int(endpoints.output))
        maxPacket = endpoints.maxPacket
    }

    func read(maxLength: Int) throws -> Data {
        // Android 액세서리 통로는 한 번에 최대 16384바이트를 준다 — 그만큼의 버퍼로 읽는다.
        guard let buffer = NSMutableData(length: 16384) else { throw BridgeUSBError.closed }
        while true {
            if isClosed { throw BridgeUSBError.closed }
            var transferred = 0
            do {
                try input.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: 0)
            } catch {
                throw BridgeUSBError.closed
            }
            if transferred > 0 {
                lock.lock(); established = true; lock.unlock()
                return Data(bytes: buffer.bytes, count: transferred)
            }
        }
    }

    func write(_ data: Data) throws {
        for chunk in BridgeUSBAccessory.writeChunks(data, maxPacket: maxPacket) {
            if isClosed { throw BridgeUSBError.closed }
            let buffer = NSMutableData(data: chunk)
            var transferred = 0
            do {
                // 휴대폰이 아직 통로를 열지 않았으면(처음의 "NotchBridge 열기" 확인 창) 읽을 때까지 기다린다 — 케이블을 뽑으면 오류로 끝난다.
                // 한 번 이어진 뒤에는 30초 안에 받아 가지 않으면 끊긴 것으로 본다.
                try output.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: isEstablished ? 30 : 0)
            } catch {
                throw BridgeUSBError.closed
            }
            guard transferred == chunk.count else { throw BridgeUSBError.closed }
        }
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }
    private var isEstablished: Bool { lock.lock(); defer { lock.unlock() }; return established }

    func close() {
        lock.lock()
        let already = closed
        closed = true
        lock.unlock()
        guard !already else { return }
        try? input.__abort(with: .synchronous)
        try? output.__abort(with: .synchronous)
        interface.destroy()
    }
}

/// 다른 스레드의 콜백에서 호스트를 약하게 가리킨다(메인 액터로 돌아와서만 쓴다).
nonisolated private final class BridgeUSBHostRef: @unchecked Sendable {
    weak var host: BridgeUSBHost?
    init(_ host: BridgeUSBHost) { self.host = host }
}

@MainActor
final class BridgeUSBHost {
    private weak var service: BridgeService?
    private let alias: String
    private let queue = DispatchQueue(label: "notchbridge.usb.host")
    private var notifyPort: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var muxes: [UInt64: BridgeUSBLinkRunner] = [:]
    /// 이미 전환을 시도한 기기(레지스트리 id) — 한 번 꽂을 때 한 번만.
    private var attempted: Set<UInt64> = []
    /// 지금 케이블로 이어진 상대의 이름(화면 표시용).
    private(set) var connectedAliases: [String: String] = [:]
    var onChange: (() -> Void)?

    init(service: BridgeService, alias: String) {
        self.service = service
        self.alias = alias
    }

    func start() {
        guard notifyPort == nil, LaunchPolicy.current == .app else { return }
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        notifyPort = port
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { context, iterator in
            guard let context else { return }
            let host = Unmanaged<BridgeUSBHost>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { host.drain(iterator) }
        }
        if IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching("IOUSBHostDevice"), callback, context, &iterator) == KERN_SUCCESS {
            drain(iterator)
        }
    }

    func stop() {
        if iterator != 0 { IOObjectRelease(iterator); iterator = 0 }
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        onChange = nil
        muxes.values.forEach { $0.close() }
        muxes.removeAll()
        attempted.removeAll()
        connectedAliases.removeAll()
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let device = IOIteratorNext(iterator), device != 0 {
            // 인터페이스가 레지스트리에 붙을 때까지 잠깐 기다린 뒤 본다.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.inspect(device)
                IOObjectRelease(device)
            }
        }
    }

    private static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    private static func interfaces(of device: io_service_t) -> [(service: io_service_t, interfaceClass: Int, number: Int)] {
        var list: [(io_service_t, Int, Int)] = []
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            if IOObjectConformsTo(child, "IOUSBHostInterface") != 0, let cls = number(child, "bInterfaceClass") {
                list.append((child, cls, number(child, "bInterfaceNumber") ?? 0))
            } else {
                IOObjectRelease(child)
            }
        }
        return list
    }

    private func inspect(_ device: io_service_t) {
        guard let service, let vendor = Self.number(device, "idVendor"), let product = Self.number(device, "idProduct") else { return }
        var entryID: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(device, &entryID)
        let interfaces = Self.interfaces(of: device)
        defer { interfaces.forEach { IOObjectRelease($0.service) } }
        if BridgeUSBAccessory.isAccessory(vendor: vendor, product: product) {
            open(device: device, entryID: entryID, interfaces: interfaces, service: service)
        } else if BridgeUSBAccessory.shouldProbe(vendor: vendor, product: product, interfaceClasses: interfaces.map(\.interfaceClass)), attempted.insert(entryID).inserted {
            IOObjectRetain(device)   // 전환 작업이 끝나면 놓는다
            queue.async { Self.switchToAccessory(device: device) }
        }
    }

    /// 액세서리 프로토콜을 묻고(51), 식별 문자열을 보낸 뒤(52), 액세서리 모드를 시작한다(53). 휴대폰이 다시 잡힌다.
    nonisolated private static func switchToAccessory(device: io_service_t) {
        defer { IOObjectRelease(device) }
        guard let host = try? IOUSBHostDevice(__ioService: device, options: [], queue: nil, interestHandler: nil) else {
            NSLog("[NotchBridge] usb: could not open the device")
            return
        }
        defer { host.destroy() }
        func control(_ type: UInt8, _ request: UInt8, index: UInt16 = 0, data: NSMutableData?) -> Int? {
            let setup = IOUSBDeviceRequest(bmRequestType: type, bRequest: request, wValue: 0, wIndex: index, wLength: UInt16(data?.length ?? 0))
            var transferred = 0
            do {
                try host.__send(setup, data: data, bytesTransferred: &transferred, completionTimeout: 2)
                return transferred
            } catch {
                return nil
            }
        }
        let version = NSMutableData(length: 2)!
        guard control(0xC0, BridgeUSBAccessory.requestGetProtocol, data: version) == 2 else { return }
        let protocolVersion = version.bytes.load(as: UInt16.self).littleEndian
        guard protocolVersion >= 1 else { return }
        for (index, text) in BridgeUSBAccessory.strings.enumerated() {
            let bytes = NSMutableData(data: Data(text.utf8) + Data([0]))
            guard control(0x40, BridgeUSBAccessory.requestSendString, index: UInt16(index), data: bytes) != nil else { return }
        }
        _ = control(0x40, BridgeUSBAccessory.requestStart, data: nil)
        NSLog("[NotchBridge] usb: asked an Android device (AOA %d) to enter accessory mode", Int(protocolVersion))
    }

    /// 액세서리 모드의 휴대폰: 벌크 통로를 열고 다중화기를 올린다.
    private func open(device: io_service_t, entryID: UInt64, interfaces: [(service: io_service_t, interfaceClass: Int, number: Int)], service: BridgeService) {
        guard muxes[entryID] == nil, let fingerprint = service.localFingerprint else { return }
        guard let configuration = Self.configurationDescriptor(device),
              let endpoints = BridgeUSBAccessory.bulkEndpoints(configuration: configuration),
              let target = interfaces.first(where: { $0.number == Int(endpoints.interfaceNumber) }) else {
            NSLog("[NotchBridge] usb: accessory interface not found")
            return
        }
        do {
            let interface = try IOUSBHostInterface(__ioService: target.service, options: [], queue: nil, interestHandler: nil)
            let channel = try BridgeUSBPipeChannel(interface: interface, endpoints: endpoints)
            let port: @Sendable () -> Int = { [weak service] in Int(service?.listeningPort ?? 0) }
            let alias = alias
            let runner = BridgeUSBLinkRunner(channel: channel, role: .host, hello: {
                BridgeUSBHello(fingerprint: fingerprint, alias: alias, platform: "macos", serverPort: port(), services: [BridgeUSBHello.serviceStreams])
            }, localServerPort: port)
            // 태블릿이 여는 화면 흐름(v0.1.4 B1) — 토큰·허용 확인은 엔진의 문지기가 한다.
            runner.onService = { [weak service] stream in service?.workspace.acceptService(stream) ?? false }
            let ref = BridgeUSBHostRef(self)
            runner.onPeer = { [weak service] peer, door in
                NSLog("[NotchBridge] usb: link up with %@ %@", peer.platform, BridgeFingerprint.shortCode(peer.fingerprint))
                service?.setUSBDoor(fingerprint: peer.fingerprint, port: door)
                // 아직 신뢰하지 않은 기기면 기기 목록에 보이게 한다(신뢰는 사용자가 지문을 확인하고 누른다).
                Task { _ = try? await service?.addDevice(host: "127.0.0.1", port: door) }
                Task { @MainActor in ref.host?.linkChanged(fingerprint: peer.fingerprint, alias: peer.alias) }
            }
            runner.onDown = { [weak service] peer in
                service?.setUSBDoor(fingerprint: peer.fingerprint, port: nil)
                NSLog("[NotchBridge] usb: link down")
                Task { @MainActor in ref.host?.linkChanged(fingerprint: peer.fingerprint, alias: nil) }
            }
            runner.onEnded = {
                NSLog("[NotchBridge] usb: channel closed")
                Task { @MainActor in ref.host?.muxes[entryID] = nil }
            }
            muxes[entryID] = runner
            runner.start()
            NSLog("[NotchBridge] usb: accessory channel open (in %02x, out %02x) — waiting for the phone's app", Int(endpoints.input), Int(endpoints.output))
        } catch {
            muxes[entryID] = nil
            NSLog("[NotchBridge] usb: could not open the accessory link: %@", error.localizedDescription)
        }
    }

    /// 연결이 섰다(alias 있음) · 끊겼다(alias 없음).
    private func linkChanged(fingerprint: String, alias: String?) {
        connectedAliases[fingerprint.uppercased()] = alias
        onChange?()
    }

    /// 기기의 구성 설명자 전체(인터페이스·끝점 포함).
    private static func configurationDescriptor(_ device: io_service_t) -> Data? {
        guard let host = try? IOUSBHostDevice(__ioService: device, options: [], queue: nil, interestHandler: nil) else { return nil }
        defer { host.destroy() }
        guard let pointer = host.configurationDescriptor else { return nil }
        let length = Int(pointer.pointee.wTotalLength)
        return Data(bytes: UnsafeRawPointer(pointer), count: length)
    }
}
