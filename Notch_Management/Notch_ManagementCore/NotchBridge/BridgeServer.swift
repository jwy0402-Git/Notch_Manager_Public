import Foundation
import Network
import Security

// MARK: - HTTPS 서버 (mTLS)
//
// 클라이언트 인증서를 요구한다(LocalSend 1.18 기본값과 같다). TLS 단계에서는 자체 서명도 통과시키고,
// 연결마다 상대 인증서 지문을 꺼내 애플리케이션이 신뢰를 판단한다.

nonisolated struct BridgePeer: Sendable, Equatable {
    let address: String
    let fingerprint: String?
}

nonisolated protocol BridgeUploadSink: AnyObject, Sendable {
    func write(_ data: Data) throws
    func finish() -> BridgeHTTPResponse
    func abort()
}

nonisolated struct BridgeUploadRejection: Error {
    let response: BridgeHTTPResponse
}

nonisolated protocol BridgeRequestHandling: AnyObject, Sendable {
    /// register·info·prepare-upload·cancel. `respond`는 한 번만 부른다(prepare-upload는 사용자 승인 뒤).
    func handle(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer,
                respond: @escaping @Sendable (BridgeHTTPResponse) -> Void)
    /// upload — 본문을 읽기 전에 세션·토큰·상대를 확인한다.
    func openUpload(_ request: BridgeHTTPRequest, peer: BridgePeer) -> Result<BridgeUploadSink, BridgeUploadRejection>
}

nonisolated final class BridgeServer: @unchecked Sendable {
    static let maxJSONBody: Int64 = 16 << 20

    private let identity: BridgeIdentity
    private weak var handler: BridgeRequestHandling?
    private let queue = DispatchQueue(label: "app.notchbridge.server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: BridgeServerConnection] = [:]
    private(set) var port: UInt16 = 0

    init(identity: BridgeIdentity, handler: BridgeRequestHandling) {
        self.identity = identity
        self.handler = handler
    }

    /// 앞에서부터 열리는 포트를 쓴다. 모두 실패하면 PORT_CONFLICT. 테스트는 `[0]`(임의 포트).
    func start(ports: [UInt16]) throws -> UInt16 {
        for candidate in ports {
            if let bound = try? open(port: candidate) { return bound }
        }
        throw BridgeError(.portConflict, detail: ports.map(String.init).joined(separator: ","))
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            connections.values.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func open(port candidate: UInt16) throws -> UInt16 {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        guard let localIdentity = sec_identity_create(identity.secIdentity) else {
            throw BridgeError(.tlsVerificationFailed, detail: "sec_identity_create")
        }
        sec_protocol_options_set_local_identity(options, localIdentity)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_peer_authentication_required(options, true)
        // 자체 서명 클라이언트 인증서를 받아들인다 — 신뢰는 지문으로 애플리케이션이 판단한다.
        sec_protocol_options_set_verify_block(options, { _, _, complete in complete(true) }, queue)

        // 화면 흐름(v0.1.4 B2)의 작은 입력·프레임이 묶여 늦지 않게 한다.
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: candidate == 0 ? .any : NWEndpoint.Port(rawValue: candidate)!)
        let ready = DispatchSemaphore(value: 0)
        let failure = BridgeListenerFailure()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error): failure.set(error); ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, failure.error == nil, let bound = listener.port?.rawValue else {
            listener.cancel()
            throw failure.error ?? BridgeError(.portConflict)
        }
        queue.sync { self.listener = listener }
        port = bound
        return bound
    }

    private func accept(_ connection: NWConnection) {
        guard let handler else { connection.cancel(); return }
        let session = BridgeServerConnection(connection: connection, queue: queue, handler: handler) { [weak self] key in
            self?.connections.removeValue(forKey: key)
        }
        connections[ObjectIdentifier(session)] = session
        session.start()
    }
}

/// 리스너 시작 실패를 상태 콜백에서 시작 함수로 넘긴다.
nonisolated private final class BridgeListenerFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Error?
    func set(_ error: Error) { lock.lock(); stored = error; lock.unlock() }
    var error: Error? { lock.lock(); defer { lock.unlock() }; return stored }
}

/// 연결 하나 — 요청 하나를 처리하고 닫는다(`Connection: close`).
nonisolated final class BridgeServerConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var handler: BridgeRequestHandling?
    private let onClose: (ObjectIdentifier) -> Void
    private var buffer = Data()
    private var request: BridgeHTTPRequest?
    private var peer = BridgePeer(address: "", fingerprint: nil)
    private var remaining: Int64 = 0
    private var chunked: BridgeChunkedDecoder?
    private var body = Data()
    private var sink: BridgeUploadSink?
    private var responded = false
    /// 파일 응답을 다 보내고 상대가 닫기를 기다리는 중.
    private var closingAfterStream = false
    /// 화면 흐름으로 넘긴 연결(v0.1.4 B2) — 받은 바이트를 그대로 넘긴다.
    private var upgraded: BridgeSocketDisplayStream?

    init(connection: NWConnection, queue: DispatchQueue, handler: BridgeRequestHandling,
         onClose: @escaping (ObjectIdentifier) -> Void) {
        self.connection = connection
        self.queue = queue
        self.handler = handler
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.peer = BridgePeer(address: Self.address(of: self.connection), fingerprint: Self.peerFingerprint(of: self.connection))
                self.receive()
            case .failed, .cancelled:
                self.sink?.abort()
                self.sink = nil
                self.onClose(ObjectIdentifier(self))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func cancel() {
        sink?.abort()
        sink = nil
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let upgraded = self.upgraded {
                if let data, !data.isEmpty { upgraded.deliver(data) }
                if error != nil || isComplete { upgraded.close() } else { self.receive() }
                return
            }
            if self.closingAfterStream {
                // 파일 응답을 다 보낸 뒤: 받는 쪽이 끝까지 읽고 닫으면 정리한다.
                if error != nil || isComplete { self.connection.cancel() } else { self.receive() }
                return
            }
            if let data, !data.isEmpty { self.consume(data) }
            if self.responded { return }
            if error != nil || isComplete {
                self.sink?.abort()
                self.sink = nil
                self.connection.cancel()
                return
            }
            self.receive()
        }
    }

    private func consume(_ data: Data) {
        guard let request else {
            buffer.append(data)
            do {
                guard let (parsed, headerLength) = try BridgeHTTPParser.parseHead(buffer) else { return }
                let rest = buffer.subdata(in: (buffer.startIndex + headerLength)..<buffer.endIndex)
                buffer = Data()
                begin(parsed, leftover: rest)
            } catch {
                respond(.status(400, message: "Invalid request"))
            }
            return
        }
        feedBody(data, for: request)
    }

    private func begin(_ parsed: BridgeHTTPRequest, leftover: Data) {
        request = parsed
        remaining = parsed.contentLength
        guard let handler else { respond(.status(500)); return }
        let isUpload = parsed.path == BridgeProtocol.apiPrefix + "/upload"
        if parsed.isChunked {
            // 청크 본문은 업로드만 받는다(JSON 요청은 길이가 있다). 길이 미상을 "본문 없음"으로 다루지 않는다.
            guard isUpload else { respond(.status(411)); return }
            chunked = BridgeChunkedDecoder()
        }
        if isUpload {
            switch handler.openUpload(parsed, peer: peer) {
            case .success(let opened): sink = opened
            case .failure(let rejection): respond(rejection.response); return
            }
        } else if parsed.contentLength > BridgeServer.maxJSONBody {
            respond(.status(413))
            return
        }
        if !leftover.isEmpty || remaining == 0 { feedBody(leftover, for: parsed) }
    }

    private func feedBody(_ data: Data, for request: BridgeHTTPRequest) {
        if chunked != nil {
            feedChunkedUpload(data)
            return
        }
        let chunk = Int64(data.count) > remaining ? data.prefix(Int(remaining)) : data
        remaining -= Int64(chunk.count)
        if let sink {
            do {
                if !chunk.isEmpty { try sink.write(chunk) }
            } catch {
                sink.abort()
                self.sink = nil
                let code = (error as? BridgeError)?.code
                respond(.status(code == .checksumMismatch ? 422 : 500))
                return
            }
            if remaining == 0 {
                self.sink = nil
                respond(sink.finish())
            }
            return
        }
        body.append(chunk)
        guard remaining == 0, let handler else { return }
        handler.handle(request, body: body, peer: peer) { [weak self] response in
            guard let self else { return }
            self.queue.async { self.respond(response) }
        }
    }

    /// 청크 업로드: 푼 바이트를 sink에 쓰고, 끝 청크를 읽으면 확정한다. 크기·SHA-256은 sink가 확인한다.
    private func feedChunkedUpload(_ data: Data) {
        guard var decoder = chunked, let sink else { return }
        do {
            let decoded = try decoder.feed(data)
            chunked = decoder
            if !decoded.isEmpty { try sink.write(decoded) }
        } catch {
            sink.abort()
            self.sink = nil
            let code = (error as? BridgeError)?.code
            respond(.status(error is BridgeChunkedDecoder.Failure ? 400 : code == .checksumMismatch ? 422 : 500))
            return
        }
        guard decoder.isComplete else { return }
        self.sink = nil
        respond(sink.finish())
    }

    private func respond(_ response: BridgeHTTPResponse) {
        guard !responded else { return }
        responded = true
        if let upgrade = response.upgrade {
            handOff(upgrade)
            return
        }
        guard let stream = response.stream else {
            connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] _ in
                self?.connection.cancel()
            })
            return
        }
        guard let handle = try? FileHandle(forReadingFrom: stream.url) else {
            stream.onFinish(false)
            connection.send(content: BridgeHTTPResponse.status(500, message: "File unavailable").serialized(), completion: .contentProcessed { [weak self] _ in
                self?.connection.cancel()
            })
            return
        }
        connection.send(content: response.serialized(), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                stream.onFinish(false); try? handle.close(); self?.connection.cancel(); return
            }
            self.pump(stream, handle: handle, sent: 0)
        })
    }

    /// 101을 보내고 이 연결을 화면 흐름으로 넘긴다. 그 뒤의 읽기·쓰기는 흐름이 한다(이 객체는 연결이 닫힐 때까지 남아 정리만 한다).
    private func handOff(_ upgrade: BridgeUpgradeHandoff) {
        // 읽기는 이 객체가 계속한다(이미 걸어 둔 receive가 있다) — 받은 것은 흐름으로 넘긴다.
        let stream = BridgeSocketDisplayStream(connection: connection, queue: queue)
        upgraded = stream
        connection.send(content: upgrade.head, completion: .contentProcessed { error in
            guard error == nil, upgrade.accept(stream) else { stream.close(); return }
            stream.start()
        })
    }

    /// 파일을 256KB씩 보낸다 — 앞 조각이 처리된 뒤에 다음 조각을 읽는다(메모리 일정). 선언한 길이를 넘겨 보내지 않는다.
    private func pump(_ stream: BridgeFileStream, handle: FileHandle, sent: Int64) {
        let want = Int(min(Int64(256 * 1024), stream.length - sent))
        let chunk = want > 0 ? ((try? handle.read(upToCount: want)) ?? nil) : nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            stream.onFinish(sent == stream.length)
            // 바로 cancel하면 아직 상대에게 닿지 않은 끝 조각이 버려질 수 있다(가져가기 시험에서 3MB 중 끝 50~110KB 유실 재현).
            // 쓰기 쪽만 닫고, 받는 쪽이 선언한 길이까지 읽고 연결을 닫을 때까지 기다린다(대기 중인 receive가 정리한다). 30초 안전 한도.
            closingAfterStream = true
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            queue.asyncAfter(deadline: .now() + 30) { [weak self] in self?.connection.cancel() }
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                stream.onFinish(false); try? handle.close(); self?.connection.cancel(); return
            }
            let total = sent + Int64(chunk.count)
            stream.onProgress(total)
            self.pump(stream, handle: handle, sent: total)
        })
    }

    private static func address(of connection: NWConnection) -> String {
        guard case .hostPort(let host, _) = connection.endpoint else { return "" }
        var text: String
        switch host {
        case .ipv4(let v4): text = "\(v4)"
        case .ipv6(let v6): text = "\(v6)"
        case .name(let name, _): text = name
        @unknown default: text = "\(host)"
        }
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        if text.hasPrefix("::ffff:") { text.removeFirst(7) }
        return text
    }

    private static func peerFingerprint(of connection: NWConnection) -> String? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var fingerprint: String?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            guard fingerprint == nil else { return }
            let leaf = sec_certificate_copy_ref(certificate).takeRetainedValue()
            fingerprint = BridgeIdentity.fingerprint(ofDER: SecCertificateCopyData(leaf) as Data)
        }
        return fingerprint
    }
}

// MARK: - 네트워크 화면 흐름(v0.1.4 B2)

/// 태블릿이 이 Mac의 서버에 연 연결 위의 화면 흐름. USB 서비스 흐름과 같은 메시지가 오간다.
/// 2초마다 PING을 보낸다(태블릿은 8초 동안 아무것도 오지 않으면 끊긴 것으로 본다 — 화면이 멈춰 있어도 살아 있음을 알린다).
nonisolated final class BridgeSocketDisplayStream: BridgeDisplayStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending = 0
    private var closed = false
    private var dataHandler: (@Sendable (Data) -> Void)?
    /// 받는 쪽이 걸리기 전에 온 바이트.
    private var early: [Data] = []
    private var closedHandler: (@Sendable () -> Void)?
    private var keepAlive: DispatchSourceTimer?
    static let pingInterval: TimeInterval = 2

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    var overNetwork: Bool { true }
    var onData: (@Sendable (Data) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return dataHandler }
        set {
            lock.lock(); dataHandler = newValue
            let waiting = newValue == nil ? [] : early
            if newValue != nil { early = [] }
            lock.unlock()
            waiting.forEach { newValue?($0) }
        }
    }
    var onClosed: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return closedHandler }
        set { lock.lock(); closedHandler = newValue; lock.unlock() }
    }
    var backlog: Int { lock.lock(); defer { lock.unlock() }; return pending }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.pingInterval, repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in self?.send(BridgeDisplayMessage(type: BridgeDisplayMessageType.ping, payload: Data()).encoded) }
        lock.lock(); keepAlive = timer; lock.unlock()
        timer.resume()
    }

    /// 연결에서 읽은 바이트(서버 연결이 넘긴다).
    func deliver(_ data: Data) {
        lock.lock()
        let handler = dataHandler
        if handler == nil, !closed { early.append(data) }
        lock.unlock()
        handler?(data)
    }

    func send(_ data: Data) {
        lock.lock()
        if closed { lock.unlock(); return }
        pending += data.count
        lock.unlock()
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.lock(); self.pending -= data.count; self.lock.unlock()
            if error != nil { self.finish() }
        })
    }

    func close() { finish() }

    private func finish() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let timer = keepAlive; keepAlive = nil
        let handler = closedHandler
        lock.unlock()
        timer?.cancel()
        connection.cancel()
        handler?()
    }
}
