import Foundation

// MARK: - USB 직접 연결(v0.1.3 B12) — 통로 동기화와 연결 유지
//
// 케이블 통로는 "연결"이 없는 바이트 길이다. 한쪽 앱이 꺼졌다 켜지면 건너편이 이전에 써 둔 바이트가 통로에 남아 있다가
// 새 연결의 첫머리에 섞여 들어온다(실기 확인 2026-11-23: 남은 HELLO를 새 연결의 것으로 읽고 곧 끊겼다).
// 그래서 다중화기를 올리기 전에 양쪽이 새 난수를 주고받아 "여기부터 새 연결"인 자리를 맞춘다.
//
//   SYNC = "NBSYNC1\n" + 내 난수(16)      ACK = "NBSACK1\n" + 건너편 난수(16)
//   · 시작하면 SYNC를 보낸다.
//   · 처음 보는 난수의 SYNC를 받으면 내 SYNC를 다시 보내고(건너편이 늦게 시작해 못 봤을 수 있다) 그 난수로 ACK를 보낸다.
//   · 내 난수의 ACK를 받으면 끝 — 그 뒤의 바이트부터가 새 연결이다. 그 전의 바이트는 모두 버린다.
// 다중화기가 프레임이 아닌 바이트(건너편이 다시 시작해 보낸 SYNC)를 만나면 끊기고, 같은 통로에서 다시 맞춘다.
// 계약: `NotchBridge_Shared/contracts/usb_link_frames.json`의 `sync`.

nonisolated enum BridgeUSBSync {
    static let syncMagic = Data("NBSYNC1\n".utf8)
    static let ackMagic = Data("NBSACK1\n".utf8)
    static let nonceLength = 16

    static func randomNonce() -> Data { Data((0..<nonceLength).map { _ in UInt8.random(in: 0...255) }) }

    /// 통로를 맞춘다. 돌려주는 값: ACK 바로 뒤에 이미 읽힌 새 연결의 바이트.
    static func perform(channel: BridgeUSBChannel, nonce: Data = randomNonce()) throws -> Data {
        var buffer = Data()
        var lastPeer: Data?
        try channel.write(syncMagic + nonce)
        while true {
            while true {
                let found = [buffer.range(of: syncMagic), buffer.range(of: ackMagic)].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
                guard let found else {
                    // 표식이 조각 경계에 걸쳤을 수 있다 — 끝의 몇 바이트만 남긴다.
                    if buffer.count >= syncMagic.count { buffer = Data(buffer.suffix(syncMagic.count - 1)) }
                    break
                }
                let end = found.upperBound + nonceLength
                guard buffer.count >= end else {
                    buffer = Data(buffer[found.lowerBound...])
                    break
                }
                let isSync = buffer[found] == syncMagic
                let value = Data(buffer[found.upperBound..<end])
                buffer = Data(buffer[end...])
                if isSync {
                    if value != lastPeer {
                        lastPeer = value
                        try channel.write(syncMagic + nonce)
                        try channel.write(ackMagic + value)
                    }
                } else if value == nonce {
                    return buffer
                }
            }
            buffer.append(try channel.read(maxLength: 16384))
        }
    }
}

/// 한 번의 연결이 쓰는 통로: 바탕 통로를 닫지 않고(다시 맞춰 쓸 수 있게) 이 연결만 끝낸다.
nonisolated final class BridgeUSBSessionChannel: BridgeUSBChannel, @unchecked Sendable {
    private let base: BridgeUSBChannel
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var pending: Data
    private var closed = false
    private var reading = false

    init(base: BridgeUSBChannel, prefetched: Data) {
        self.base = base
        pending = prefetched
    }

    func read(maxLength: Int) throws -> Data {
        lock.lock()
        if closed { lock.unlock(); throw BridgeUSBError.closed }
        if !pending.isEmpty {
            let head = Data(pending.prefix(maxLength))
            pending = Data(pending.dropFirst(head.count))
            lock.unlock()
            return head
        }
        reading = true
        lock.unlock()
        defer { lock.lock(); reading = false; lock.unlock() }
        return try base.read(maxLength: maxLength)
    }

    func write(_ data: Data) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        lock.lock(); let ended = closed; lock.unlock()
        if ended { throw BridgeUSBError.closed }
        try base.write(data)
    }

    func close() { lock.lock(); closed = true; lock.unlock() }

    /// 이 연결의 읽기가 아직 바탕 통로에 걸려 있다 — 같은 통로를 다시 읽으면 바이트가 갈린다.
    var isReading: Bool { lock.lock(); defer { lock.unlock() }; return reading }
    /// 진행 중인 쓰기가 끝날 때까지 기다린다.
    func drainWrites() { writeLock.lock(); writeLock.unlock() }
}

/// 통로 하나(= 꽂힌 케이블 하나)를 맡아, 맞추고 → 다중화기를 올리고 → 끊기면 다시 맞춘다. 통로 자체가 죽으면 끝난다.
nonisolated final class BridgeUSBLinkRunner: @unchecked Sendable {
    private let channel: BridgeUSBChannel
    private let role: BridgeUSBMux.Role
    private let hello: @Sendable () -> BridgeUSBHello?
    private let localServerPort: @Sendable () -> Int
    private let lock = NSLock()
    private var stopped = false
    private var mux: BridgeUSBMux?
    /// 건너편과 이어졌다(지문·이름은 힌트, 문 포트).
    var onPeer: (@Sendable (BridgeUSBHello, _ doorPort: Int) -> Void)?
    /// 이어졌던 연결이 끊겼다(통로는 살아 있을 수 있다).
    var onDown: (@Sendable (BridgeUSBHello) -> Void)?
    /// 건너편이 서비스 흐름을 열었다(v0.1.4 B1) — 받으면 true.
    var onService: (@Sendable (BridgeUSBServiceStream) -> Bool)?
    /// 통로가 끝났다(케이블이 뽑혔거나 `close()`).
    var onEnded: (@Sendable () -> Void)?
    /// 건너편과 이어지지 못한 채 연달아 끊긴 횟수가 이만큼이면 그만둔다.
    static let maxBarrenSessions = 8

    init(channel: BridgeUSBChannel, role: BridgeUSBMux.Role, hello: @escaping @Sendable () -> BridgeUSBHello?, localServerPort: @escaping @Sendable () -> Int) {
        self.channel = channel
        self.role = role
        self.hello = hello
        self.localServerPort = localServerPort
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "notchbridge.usb.link"
        thread.start()
    }

    func close() {
        lock.lock()
        let already = stopped
        stopped = true
        let current = mux
        lock.unlock()
        guard !already else { return }
        current?.close()
        channel.close()
    }

    /// 지금 이어진 연결에서 건너편 서비스로 흐름을 연다(v0.1.4 B1). 이어져 있지 않거나 건너편이 모르면 nil.
    func openService(_ request: BridgeUSBServiceOpen) -> BridgeUSBServiceStream? {
        lock.lock(); let current = mux; lock.unlock()
        return current?.openService(request)
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func run() {
        var barren = 0
        while !isStopped, barren < Self.maxBarrenSessions {
            guard let leftover = try? BridgeUSBSync.perform(channel: channel), let hello = hello() else { break }
            let session = BridgeUSBSessionChannel(base: channel, prefetched: leftover)
            let mux = BridgeUSBMux(channel: session, role: role, hello: hello, localServerPort: localServerPort)
            let done = DispatchSemaphore(value: 0)
            mux.onPeer = { [weak self] peer, door in self?.onPeer?(peer, door) }
            mux.onService = { [weak self] stream in self?.onService?(stream) ?? false }
            mux.onClosed = { done.signal() }
            lock.lock(); self.mux = mux; lock.unlock()
            do { try mux.start() } catch { break }
            done.wait()
            lock.lock(); self.mux = nil; lock.unlock()
            if let peer = mux.peer {
                barren = 0
                onDown?(peer)
            } else {
                barren += 1
            }
            session.drainWrites()
            if session.isReading { break }
        }
        lock.lock(); stopped = true; lock.unlock()
        channel.close()
        onEnded?()
    }
}
