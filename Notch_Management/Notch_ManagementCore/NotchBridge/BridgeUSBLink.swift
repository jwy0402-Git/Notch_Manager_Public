import Foundation
import Network

// MARK: - USB 직접 연결(v0.1.3 B12) — 케이블 위의 바이트 통로에 기존 전송을 그대로 싣는다
//
// 테더링 없이 케이블만으로 잇는다: Mac이 Galaxy를 액세서리 모드(Android Open Accessory)로 바꾸면 양쪽에 바이트 통로 하나가 생긴다.
// 이 파일은 그 통로 위의 다중화 계층이다 — 통로가 무엇인지(USB·시험용 메모리 통로)는 모른다.
//
// - 양쪽은 자기 PC의 루프백에 "문"(TCP 리스너)을 하나 연다. 엔진이 그 문으로 접속하면 통로 건너편의 엔진 서버로 이어진다.
// - 그래서 엔진은 평소대로 mTLS로 말한다: 신뢰 기기 지문 고정 · 파일·폴더·텍스트 · SHA-256 확인이 모두 그대로다.
//   USB라서 인증을 건너뛰는 일은 없다. 이 계층은 바이트를 나를 뿐 내용을 보지 않는다.
// - HELLO의 지문·이름은 "누가 꽂혔는지"를 화면에 보이기 위한 힌트일 뿐이다 — 믿는 근거는 엔진의 mTLS다.
//
// 틀(계약 `NotchBridge_Shared/contracts/usb_link_frames.json`, Kotlin `core/usb/UsbLink.kt`와 같다):
//   서문 "NBUSB1\n" 한 번, 그 뒤 프레임 = 종류(1) + 흐름 번호(4, BE) + 길이(4, BE) + 본문(최대 16384).
//   흐름 번호: 호스트(Mac·PC)가 여는 흐름은 홀수, 액세서리(휴대폰)가 여는 흐름은 짝수.
//   흐름마다 받는 쪽이 허락한 만큼만 보낸다(WINDOW) — 한 흐름이 느려도 통로 전체를 막지 않고, 메모리에 쌓지 않는다.

/// 케이블 위의 바이트 통로(막는 읽기·쓰기). 끊기면 던진다.
nonisolated protocol BridgeUSBChannel: AnyObject, Sendable {
    /// 한 번에 최대 `maxLength`바이트. 최소 1바이트가 올 때까지 기다린다.
    func read(maxLength: Int) throws -> Data
    func write(_ data: Data) throws
    func close()
}

nonisolated enum BridgeUSBFrameType: UInt8, Sendable {
    case hello = 1, open, data, close, reset, ping, pong, window
}

nonisolated struct BridgeUSBFrame: Equatable, Sendable {
    var type: BridgeUSBFrameType
    var stream: UInt32
    var payload: Data = Data()

    static let preface = Data("NBUSB1\n".utf8)
    static let maxPayload = 16384
    static let initialWindow = 262_144
    static let headerLength = 9

    var encoded: Data {
        var out = Data(capacity: Self.headerLength + payload.count)
        out.append(type.rawValue)
        withUnsafeBytes(of: stream.bigEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

nonisolated enum BridgeUSBError: Error, Equatable, Sendable {
    case closed, badPreface, badFrame
}

/// 통로에서 프레임을 하나씩 읽는다(통로는 임의의 조각으로 줄 수 있다).
nonisolated final class BridgeUSBFrameReader: @unchecked Sendable {
    private let channel: BridgeUSBChannel
    private var buffer = Data()

    init(channel: BridgeUSBChannel) { self.channel = channel }

    private func fill(_ count: Int) throws {
        while buffer.count < count {
            let chunk = try channel.read(maxLength: 16384)
            if chunk.isEmpty { throw BridgeUSBError.closed }
            buffer.append(chunk)
        }
    }

    private func take(_ count: Int) throws -> Data {
        try fill(count)
        let head = buffer.prefix(count)
        buffer = Data(buffer.dropFirst(count))
        return Data(head)
    }

    func readPreface() throws {
        guard try take(BridgeUSBFrame.preface.count) == BridgeUSBFrame.preface else { throw BridgeUSBError.badPreface }
    }

    func next() throws -> BridgeUSBFrame {
        let header = try take(BridgeUSBFrame.headerLength)
        guard let type = BridgeUSBFrameType(rawValue: header[0]) else { throw BridgeUSBError.badFrame }
        let stream = header.subdata(in: 1..<5).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let length = Int(header.subdata(in: 5..<9).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard length <= BridgeUSBFrame.maxPayload else { throw BridgeUSBError.badFrame }
        return BridgeUSBFrame(type: type, stream: stream, payload: length > 0 ? try take(length) : Data())
    }
}

/// 건너편이 알린 자기소개(힌트 — 인증 근거가 아니다).
nonisolated struct BridgeUSBHello: Codable, Equatable, Sendable {
    var version: Int = 1
    var fingerprint: String
    var alias: String
    var platform: String
    /// 건너편 엔진 서버의 포트(자기 루프백 기준).
    var serverPort: Int
    /// 이 쪽이 아는 링크 확장(v0.1.4 B1). 없으면 v0.1.3 — 그 상대에게는 본문 있는 OPEN을 보내지 않는다(엔진 서버로 흘러가 버린다).
    var services: [String]? = nil

    /// 서비스 흐름(본문 있는 OPEN — 엔진 서버가 아닌 앱 안의 서비스로 바로 가는 흐름)을 안다.
    static let serviceStreams = "svc1"
    var supportsServiceStreams: Bool { services?.contains(Self.serviceStreams) == true }
}

/// 서비스 흐름을 여는 OPEN의 본문(v0.1.4 B1). 계약 `usb_link_frames.json`의 `serviceOpen`.
/// `token`은 엔진의 mTLS 요청으로 받은 일회용 값이다 — 서비스 흐름은 mTLS 밖이라, 이 값이 "이 흐름은 그 인증된 기기의 것"임을 잇는다.
nonisolated struct BridgeUSBServiceOpen: Codable, Equatable, Sendable {
    var service: String
    var token: String? = nil
}

/// 서비스 흐름 하나(v0.1.4 B1) — 화면·입력처럼 지연이 중요한 바이트를 엔진 서버를 거치지 않고 나른다.
/// 보내기는 막지 않는다: 건너편 허락(WINDOW)이 모자라면 `backlog`에 쌓이므로, 보내는 쪽이 `backlog`를 보고 덜 보내야 한다(화면은 프레임을 버린다).
nonisolated final class BridgeUSBServiceStream: BridgeDisplayStream, @unchecked Sendable {
    var overNetwork: Bool { false }
    let id: UInt32
    let request: BridgeUSBServiceOpen
    fileprivate weak var mux: BridgeUSBMux?
    /// 통로를 읽는 스레드에서 불린다 — 오래 붙잡지 않는다.
    var onData: (@Sendable (Data) -> Void)?
    var onClosed: (@Sendable () -> Void)?

    fileprivate init(id: UInt32, request: BridgeUSBServiceOpen, mux: BridgeUSBMux) {
        self.id = id; self.request = request; self.mux = mux
    }

    /// 아직 케이블에 쓰지 못한 바이트.
    var backlog: Int { mux?.backlog(of: id) ?? 0 }
    func send(_ data: Data) { mux?.sendService(id, data) }
    func close() { mux?.closeService(id) }
}

/// 다중화기 하나 = 케이블 하나. 루프백 문을 열고, 문으로 들어온 접속을 건너편 엔진 서버로 잇고,
/// 건너편이 연 흐름을 이쪽 엔진 서버(`localServerPort`)로 잇는다.
nonisolated final class BridgeUSBMux: @unchecked Sendable {
    enum Role: Sendable { case host, accessory }

    private let channel: BridgeUSBChannel
    private let role: Role
    private let localServerPort: () -> Int
    private let hello: BridgeUSBHello
    private let lock = NSLock()
    /// 쓰기 차선(v0.1.4 B1): 0 링크 제어(HELLO·OPEN·WINDOW·…) → 1 서비스 흐름(화면·입력) → 2 엔진 흐름(파일·텍스트).
    /// 파일을 보내는 중에도 화면·입력 프레임은 최대 프레임 하나(16KB) 뒤에 나간다.
    private let lanes = NSCondition()
    private var laneQueues: [[Outgoing]] = [[], [], []]
    private var writing = false
    /// 건너편이 연 서비스 흐름을 받을지 — 받으면 그 자리에서 `onData`·`onClosed`를 단다(바로 뒤에 데이터가 온다).
    var onService: (@Sendable (BridgeUSBServiceStream) -> Bool)?
    private let network = DispatchQueue(label: "notchbridge.usb.net")
    private var listener: NWListener?
    private var streams: [UInt32: Stream] = [:]
    private var nextStream: UInt32
    private var closed = false
    /// 건너편 소개가 오면(문이 준비된 뒤) 한 번, 끊기면 한 번 부른다.
    var onPeer: (@Sendable (BridgeUSBHello, _ doorPort: Int) -> Void)?
    var onClosed: (@Sendable () -> Void)?
    private(set) var doorPort = 0
    private(set) var peer: BridgeUSBHello?

    private struct Outgoing {
        var data: Data
        /// 서비스 흐름의 데이터면 그 흐름 — 쓰고 나서 `backlog`에서 뺀다.
        var service: UInt32 = 0
    }

    private final class Stream: @unchecked Sendable {
        let id: UInt32
        /// 엔진 흐름이면 이쪽 소켓, 서비스 흐름이면 nil.
        let connection: NWConnection?
        var service: BridgeUSBServiceStream?
        /// 서비스 흐름: 허락을 기다리는 바이트와, 차선에 올라 아직 쓰이지 않은 바이트.
        var pending = Data()
        var queued = 0
        /// 건너편이 허락한 남은 바이트.
        var credit = BridgeUSBFrame.initialWindow
        /// 건너편에 돌려줄 허락(이쪽 소켓에 써서 비운 만큼).
        var consumed = 0
        var reading = false
        var localClosed = false
        init(id: UInt32, connection: NWConnection) { self.id = id; self.connection = connection }
        init(id: UInt32, service: BridgeUSBServiceStream) { self.id = id; connection = nil; self.service = service }
    }

    init(channel: BridgeUSBChannel, role: Role, hello: BridgeUSBHello, localServerPort: @escaping () -> Int) {
        self.channel = channel
        self.role = role
        self.hello = hello
        self.localServerPort = localServerPort
        nextStream = role == .host ? 1 : 2
    }

    /// 문을 열고 통로를 읽기 시작한다.
    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: network)
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue, port > 0 else { listener.cancel(); throw BridgeUSBError.closed }
        locked { self.listener = listener; doorPort = Int(port) }
        send(raw: BridgeUSBFrame.preface)
        send(BridgeUSBFrame(type: .hello, stream: 0, payload: (try? BridgeJSON.encoder().encode(hello)) ?? Data()))
        Thread.detachNewThread { [self] in writeLoop() }
        Thread.detachNewThread { [weak self] in self?.readLoop() }
    }

    func close() {
        let (listener, open) = locked { () -> (NWListener?, [Stream]) in
            guard !closed else { return (nil, []) }
            closed = true
            let captured = (self.listener, Array(streams.values))
            self.listener = nil
            streams.removeAll()
            return captured
        }
        listener?.cancel()
        open.forEach { $0.connection?.cancel(); $0.service?.onClosed?() }
        lanes.lock(); laneQueues = [[], [], []]; lanes.broadcast(); lanes.unlock()
        channel.close()
        if listener != nil { onClosed?() }
    }

    var isClosed: Bool { locked { closed } }

    // MARK: 통로 쓰기

    private func enqueue(_ item: Outgoing, lane: Int) {
        lanes.lock(); laneQueues[lane].append(item); lanes.signal(); lanes.unlock()
    }

    private func send(raw data: Data) { enqueue(Outgoing(data: data), lane: 0) }

    /// 링크 제어는 0번 차선, 엔진 흐름의 데이터는 2번 차선. CLOSE는 같은 흐름의 데이터를 앞지르면 안 되므로 데이터와 같은 차선이다.
    private func send(_ frame: BridgeUSBFrame) {
        enqueue(Outgoing(data: frame.encoded), lane: frame.type == .data || frame.type == .close ? 2 : 0)
    }

    private func writeLoop() {
        while true {
            lanes.lock()
            while !isClosed, laneQueues.allSatisfy(\.isEmpty) { lanes.wait() }
            guard !isClosed, let lane = laneQueues.firstIndex(where: { !$0.isEmpty }) else { lanes.unlock(); return }
            let item = laneQueues[lane].removeFirst()
            lanes.unlock()
            do { try channel.write(item.data) } catch { close(); return }
            if item.service != 0 {
                locked { streams[item.service]?.queued -= item.data.count - BridgeUSBFrame.headerLength }
            }
        }
    }

    // MARK: 서비스 흐름(v0.1.4 B1)

    /// 건너편의 서비스로 흐름을 연다. 건너편이 서비스 흐름을 모르면(v0.1.3) nil — 본문 있는 OPEN을 보내지 않는다.
    func openService(_ request: BridgeUSBServiceOpen) -> BridgeUSBServiceStream? {
        guard let payload = try? BridgeJSON.encoder().encode(request), payload.count <= BridgeUSBFrame.maxPayload else { return nil }
        let service = locked { () -> BridgeUSBServiceStream? in
            guard !closed, peer?.supportsServiceStreams == true else { return nil }
            defer { nextStream += 2 }
            let service = BridgeUSBServiceStream(id: nextStream, request: request, mux: self)
            streams[nextStream] = Stream(id: nextStream, service: service)
            return service
        }
        if let service { send(BridgeUSBFrame(type: .open, stream: service.id, payload: payload)) }
        return service
    }

    fileprivate func backlog(of id: UInt32) -> Int {
        locked { streams[id].map { $0.pending.count + $0.queued } ?? 0 }
    }

    fileprivate func sendService(_ id: UInt32, _ data: Data) {
        guard !data.isEmpty else { return }
        locked { streams[id]?.pending.append(data) }
        flushService(id)
    }

    /// 허락받은 만큼만 1번 차선에 올린다.
    private func flushService(_ id: UInt32) {
        while true {
            let chunk = locked { () -> Data? in
                guard !closed, let stream = streams[id], stream.service != nil, stream.credit > 0, !stream.pending.isEmpty else { return nil }
                let count = min(stream.credit, BridgeUSBFrame.maxPayload, stream.pending.count)
                let head = Data(stream.pending.prefix(count))
                stream.pending = Data(stream.pending.dropFirst(count))
                stream.credit -= count
                stream.queued += count
                return head
            }
            guard let chunk else { return }
            enqueue(Outgoing(data: BridgeUSBFrame(type: .data, stream: id, payload: chunk).encoded, service: id), lane: 1)
        }
    }

    fileprivate func closeService(_ id: UInt32) {
        guard let stream = locked({ streams.removeValue(forKey: id) }), stream.service != nil else { return }
        send(BridgeUSBFrame(type: .reset, stream: id))
        stream.service?.onClosed?()
    }

    // MARK: 통로 읽기

    private func readLoop() {
        let reader = BridgeUSBFrameReader(channel: channel)
        do {
            try reader.readPreface()
            while !isClosed { try handle(reader.next()) }
        } catch {
            close()
        }
    }

    private func handle(_ frame: BridgeUSBFrame) throws {
        switch frame.type {
        case .hello:
            guard let hello = try? BridgeJSON.decoder().decode(BridgeUSBHello.self, from: frame.payload) else { throw BridgeUSBError.badFrame }
            let port = locked { () -> Int in peer = hello; return doorPort }
            onPeer?(hello, port)
        case .open:
            // 건너편이 연 흐름 → 이쪽 엔진 서버로. 번호의 홀짝이 건너편 역할과 맞아야 한다.
            let fromHost = frame.stream % 2 == 1
            guard frame.stream != 0, fromHost == (role == .accessory), locked({ streams[frame.stream] }) == nil else {
                send(BridgeUSBFrame(type: .reset, stream: frame.stream)); return
            }
            if !frame.payload.isEmpty {
                // 서비스 흐름 — 엔진 서버가 아니라 앱 안의 서비스로. 모르는 서비스면 끊는다.
                guard let request = try? BridgeJSON.decoder().decode(BridgeUSBServiceOpen.self, from: frame.payload) else {
                    send(BridgeUSBFrame(type: .reset, stream: frame.stream)); return
                }
                let service = BridgeUSBServiceStream(id: frame.stream, request: request, mux: self)
                locked { streams[frame.stream] = Stream(id: frame.stream, service: service) }
                if onService?(service) != true {
                    locked { _ = streams.removeValue(forKey: frame.stream) }
                    send(BridgeUSBFrame(type: .reset, stream: frame.stream))
                }
                return
            }
            let port = localServerPort()
            guard port > 0, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { send(BridgeUSBFrame(type: .reset, stream: frame.stream)); return }
            let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
            attach(Stream(id: frame.stream, connection: connection))
        case .data:
            guard let stream = locked({ streams[frame.stream] }) else { return }
            let count = frame.payload.count
            if let service = stream.service {
                // 서비스가 받아 갔다 — 곧바로 다시 허락한다(쌓지 않는 것은 서비스의 몫이다).
                service.onData?(frame.payload)
                let grant = locked { () -> Int in
                    stream.consumed += count
                    guard stream.consumed >= BridgeUSBFrame.initialWindow / 4 else { return 0 }
                    defer { stream.consumed = 0 }
                    return stream.consumed
                }
                if grant > 0 {
                    var payload = Data()
                    withUnsafeBytes(of: UInt32(grant).bigEndian) { payload.append(contentsOf: $0) }
                    send(BridgeUSBFrame(type: .window, stream: stream.id, payload: payload))
                }
                return
            }
            stream.connection?.send(content: frame.payload, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil { self.drop(stream.id, notify: true); return }
                // 이쪽 소켓이 받아 간 만큼 건너편에 다시 허락한다(모아서).
                let grant = self.locked { () -> Int in
                    stream.consumed += count
                    guard stream.consumed >= BridgeUSBFrame.initialWindow / 4 else { return 0 }
                    defer { stream.consumed = 0 }
                    return stream.consumed
                }
                if grant > 0 {
                    var payload = Data()
                    withUnsafeBytes(of: UInt32(grant).bigEndian) { payload.append(contentsOf: $0) }
                    self.send(BridgeUSBFrame(type: .window, stream: stream.id, payload: payload))
                }
            })
        case .window:
            guard frame.payload.count == 4, let stream = locked({ streams[frame.stream] }) else { return }
            let grant = Int(frame.payload.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            locked { stream.credit += grant }
            if stream.service != nil { flushService(stream.id) } else { pump(stream) }
        case .close:
            // 건너편이 더 보낼 것이 없다 — 이쪽 소켓의 쓰기를 닫는다. 이쪽도 이미 닫았으면 흐름을 지운다.
            guard let stream = locked({ streams[frame.stream] }) else { return }
            if stream.service != nil { drop(stream.id, notify: false); return }
            stream.connection?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                if self.locked({ stream.localClosed }) { self.drop(stream.id, notify: false) }
            })
            locked { stream.reading = stream.reading }   // 상태는 그대로 — 읽기는 계속된다
        case .reset:
            drop(frame.stream, notify: false)
        case .ping:
            send(BridgeUSBFrame(type: .pong, stream: 0, payload: frame.payload))
        case .pong:
            break
        }
    }

    // MARK: 루프백 문 → 건너편

    private func accept(_ connection: NWConnection) {
        let id = locked { () -> UInt32? in
            guard !closed else { return nil }
            defer { nextStream += 2 }
            return nextStream
        }
        guard let id else { connection.cancel(); return }
        send(BridgeUSBFrame(type: .open, stream: id))
        attach(Stream(id: id, connection: connection))
    }

    private func attach(_ stream: Stream) {
        locked { streams[stream.id] = stream }
        guard let connection = stream.connection else { return }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.pump(stream)
            case .failed, .cancelled: self?.drop(stream.id, notify: true)
            default: break
            }
        }
        connection.start(queue: network)
    }

    /// 이쪽 소켓에서 읽어 건너편으로 — 허락받은 만큼만.
    private func pump(_ stream: Stream) {
        let allowance = locked { () -> Int in
            guard !closed, streams[stream.id] != nil, stream.service == nil, !stream.reading, !stream.localClosed, stream.credit > 0 else { return 0 }
            stream.reading = true
            return min(stream.credit, BridgeUSBFrame.maxPayload)
        }
        guard allowance > 0, let connection = stream.connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: allowance) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.locked { stream.credit -= data.count }
                self.send(BridgeUSBFrame(type: .data, stream: stream.id, payload: data))
            }
            self.locked { stream.reading = false }
            if error != nil {
                self.drop(stream.id, notify: true)
            } else if isComplete {
                self.locked { stream.localClosed = true }
                self.send(BridgeUSBFrame(type: .close, stream: stream.id))
            } else {
                self.pump(stream)
            }
        }
    }

    private func drop(_ id: UInt32, notify: Bool) {
        guard let stream = locked({ streams.removeValue(forKey: id) }) else { return }
        stream.connection?.cancel()
        stream.service?.onClosed?()
        if notify { send(BridgeUSBFrame(type: .reset, stream: id)) }
    }

    @discardableResult
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}

/// 시험용 메모리 통로 한 쌍(막는 읽기, 조각 크기 지정).
nonisolated final class BridgeUSBMemoryChannel: BridgeUSBChannel, @unchecked Sendable {
    private final class Pipe: @unchecked Sendable {
        let condition = NSCondition()
        var buffer = Data()
        var closed = false
    }

    private let incoming: Pipe
    private let outgoing: Pipe
    private let chunk: Int

    private init(incoming: Pipe, outgoing: Pipe, chunk: Int) { self.incoming = incoming; self.outgoing = outgoing; self.chunk = chunk }

    static func pair(chunk: Int = 4096) -> (BridgeUSBMemoryChannel, BridgeUSBMemoryChannel) {
        let (a, b) = (Pipe(), Pipe())
        return (BridgeUSBMemoryChannel(incoming: a, outgoing: b, chunk: chunk), BridgeUSBMemoryChannel(incoming: b, outgoing: a, chunk: chunk))
    }

    func read(maxLength: Int) throws -> Data {
        incoming.condition.lock(); defer { incoming.condition.unlock() }
        while incoming.buffer.isEmpty && !incoming.closed { incoming.condition.wait() }
        guard !incoming.buffer.isEmpty else { throw BridgeUSBError.closed }
        let count = min(maxLength, chunk, incoming.buffer.count)
        let head = Data(incoming.buffer.prefix(count))
        incoming.buffer = Data(incoming.buffer.dropFirst(count))
        return head
    }

    func write(_ data: Data) throws {
        outgoing.condition.lock(); defer { outgoing.condition.unlock() }
        guard !outgoing.closed else { throw BridgeUSBError.closed }
        outgoing.buffer.append(data)
        outgoing.condition.broadcast()
    }

    func close() {
        for pipe in [incoming, outgoing] {
            pipe.condition.lock(); pipe.closed = true; pipe.condition.broadcast(); pipe.condition.unlock()
        }
    }
}
