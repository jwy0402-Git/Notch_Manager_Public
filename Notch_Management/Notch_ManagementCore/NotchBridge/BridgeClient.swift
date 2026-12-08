import Foundation
import Security

// MARK: - HTTPS 클라이언트
//
// 항상 자기 인증서를 제시하고(mTLS), 서버 인증서는 알려진 지문으로 고정한다. 지문을 모르는 첫 register만
// 고정 없이 보내고, 그때 본 인증서 지문을 돌려준다(사용자가 확인한 뒤 신뢰한다).

nonisolated final class BridgeClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let identity: BridgeIdentity
    private let lock = NSLock()
    private var pins: [String: String] = [:]
    private var observed: [String: String] = [:]
    private var pinFailures: Set<String> = []
    /// 클라이언트 인증서를 제시한 연결 — CFNetwork는 이런 연결의 HTTP 403을 -1206(클라이언트 인증서 필요)으로 바꾼다.
    private var presentedClientCertificate: Set<String> = []
    /// invalidate 뒤에는 새 작업을 만들지 않는다 — 무효화된 URLSession에 작업을 만들면 NSGenericException으로 프로세스가 끝난다
    /// (취소 직후 Bridge를 끄면 분리된 /cancel 작업이 늦게 도착하는 경쟁, v0.1.3 B4 시험에서 재현).
    private var invalidated = false
    private var session: URLSession!

    init(identity: BridgeIdentity) {
        self.identity = identity
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() {
        lock.lock(); invalidated = true; lock.unlock()
        session.invalidateAndCancel()
    }

    private var isInvalidated: Bool { lock.lock(); defer { lock.unlock() }; return invalidated }

    func pin(host: String, port: Int, fingerprint: String) {
        lock.lock(); pins[Self.key(host, port)] = fingerprint.uppercased(); lock.unlock()
    }

    func observedFingerprint(host: String, port: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return observed[Self.key(host, port)]
    }

    // MARK: API

    func register(host: String, port: Int, payload: BridgeRegisterDTO) async throws -> (info: BridgeInfoDTO, certificateFingerprint: String) {
        let data = try await send(host: host, port: port, path: "/register", body: BridgeJSON.encoder().encode(payload), timeout: 10)
        guard let info = try? BridgeJSON.decoder().decode(BridgeInfoDTO.self, from: data.body) else {
            throw BridgeError(.protocolIncompatible, detail: "register body")
        }
        guard BridgeProtocol.isCompatible(version: info.version) else { throw BridgeError(.protocolIncompatible, detail: info.version) }
        let fingerprint = observedFingerprint(host: host, port: port) ?? info.fingerprint
        return (info, fingerprint)
    }

    /// 고정 지문으로 살아 있는지 확인(경로 선택용). 지문이 다르면 TLS 단계에서 끊긴다.
    func info(host: String, port: Int, fingerprint: String, timeout: TimeInterval) async throws -> BridgeInfoDTO {
        pin(host: host, port: port, fingerprint: fingerprint)
        var request = URLRequest(url: Self.components(host: host, port: port, path: "/info").url!)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        let (data, response) = try await perform(host: host, port: port) { try await self.session.data(for: request) }
        try Self.check(response, body: data)
        guard let info = try? BridgeJSON.decoder().decode(BridgeInfoDTO.self, from: data) else {
            throw BridgeError(.protocolIncompatible, detail: "info body")
        }
        return info
    }

    /// 상대의 NotchBridge 기능(v0.1.3 B4) — 고정 지문, 짧은 시간 제한. 404·연결 실패·JSON 오류는 nil(폴더 구조 미지원).
    func capabilities(host: String, port: Int, fingerprint: String, timeout: TimeInterval) async -> BridgeCapabilitiesDTO? {
        pin(host: host, port: port, fingerprint: fingerprint)
        var components = Self.components(host: host, port: port, path: "")
        components.path = BridgeFolderLimits.capabilitiesPath
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        guard let (data, response) = try? await perform(host: host, port: port, { try await self.session.data(for: request) }),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? BridgeJSON.decoder().decode(BridgeCapabilitiesDTO.self, from: data)
    }

    /// LocalSend 접두사 밖의 NotchBridge 확장 경로에 JSON을 POST한다(텍스트 메시지 — v0.1.3 B11). 고정 지문.
    /// 상태 코드를 그대로 돌려준다(거부 코드를 호출한 쪽이 구분한다). 던지는 것은 전송 오류뿐이다.
    func postExtension(host: String, port: Int, fingerprint: String, path: String, body: Data, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
        pin(host: host, port: port, fingerprint: fingerprint)
        var components = Self.components(host: host, port: port, path: "")
        components.path = path
        guard let url = components.url else { throw BridgeError(.protocolIncompatible, detail: "url") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await perform(host: host, port: port) { try await self.session.data(for: request) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// NotchBridge 확장 경로 GET(텍스트 메시지 대기 목록). 고정 지문, 상태 코드를 그대로 돌려준다.
    func getExtension(host: String, port: Int, fingerprint: String, path: String, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
        pin(host: host, port: port, fingerprint: fingerprint)
        var components = Self.components(host: host, port: port, path: "")
        components.path = path
        guard let url = components.url else { throw BridgeError(.protocolIncompatible, detail: "url") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        let (data, response) = try await perform(host: host, port: port) { try await self.session.data(for: request) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// 200이면 토큰, 204면 nil(보낼 파일 없음).
    func prepareUpload(host: String, port: Int, request: BridgePrepareUploadRequest) async throws -> BridgePrepareUploadResponse? {
        let result = try await send(host: host, port: port, path: "/prepare-upload",
                                    body: BridgeJSON.encoder().encode(request), timeout: BridgeProtocol.prepareUploadTimeout)
        if result.status == 204 { return nil }
        guard let response = try? BridgeJSON.decoder().decode(BridgePrepareUploadResponse.self, from: result.body) else {
            throw BridgeError(.protocolIncompatible, detail: "prepare-upload body")
        }
        return response
    }

    /// `responseTimeout`: 폴더 반영을 기다릴 마지막 업로드만 준다(파일 크기 기준 시간보다 짧아지지는 않는다).
    func upload(host: String, port: Int, sessionId: String, fileId: String, token: String, fileURL: URL,
                responseTimeout: TimeInterval? = nil, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var components = Self.components(host: host, port: port, path: "/upload")
        components.queryItems = [
            URLQueryItem(name: "sessionId", value: sessionId),
            URLQueryItem(name: "fileId", value: fileId),
            URLQueryItem(name: "token", value: token),
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        request.timeoutInterval = max(responseTimeout ?? 0, Self.uploadResponseTimeout(bytes: size))
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = BridgeUploadProgress(onSent: progress)
        let (body, response) = try await perform(host: host, port: port) {
            try await self.session.upload(for: request, fromFile: fileURL, delegate: delegate)
        }
        try Self.check(response, body: body)
    }

    func cancel(host: String, port: Int, sessionId: String?) async {
        var components = Self.components(host: host, port: port, path: "/cancel")
        if let sessionId { components.queryItems = [URLQueryItem(name: "sessionId", value: sessionId)] }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        guard !isInvalidated else { return }
        _ = try? await session.data(for: request)
    }

    /// 본문을 다 보낸 뒤 수신기의 200을 기다리는 시간. Galaxy는 MediaStore 복사를 마친 뒤 응답하므로
    /// 큰 파일에서 고정 60초면 실제로는 저장됐는데 실패로 처리될 수 있다 — Android 송신기와 같은 규칙.
    static func uploadResponseTimeout(bytes: Int64) -> TimeInterval {
        max(120, Double(bytes) / 20_000_000)
    }

    /// 폴더를 보낸 세션의 마지막 업로드 응답 대기(계약 §4, v0.1.3 B4) — 받는 쪽이 폴더 전체를 반영한 뒤 200을 준다.
    /// `max(120초, 폴더 총 크기 / 20MB/s) + 항목당 50ms`.
    static func folderCommitTimeout(totalBytes: Int64, entries: Int) -> TimeInterval {
        max(120, Double(totalBytes) / 20_000_000) + 0.05 * Double(entries)
    }

    // MARK: 내부

    private func send(host: String, port: Int, path: String, body: Data, timeout: TimeInterval) async throws -> (status: Int, body: Data) {
        var request = URLRequest(url: Self.components(host: host, port: port, path: path).url!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await perform(host: host, port: port) { try await self.session.data(for: request) }
        try Self.check(response, body: data)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    /// URL 오류를 계약 코드로 바꾼다. 지문 고정 실패는 TLS_VERIFICATION_FAILED.
    private func perform(host: String, port: Int, _ operation: () async throws -> (Data, URLResponse)) async throws -> (Data, URLResponse) {
        guard !isInvalidated else { throw BridgeError(.transferCancelled, detail: "client invalidated") }
        do {
            return try await operation()
        } catch let error as URLError {
            let (pinned, presented) = connectionFlags(host: host, port: port)
            if pinned { throw BridgeError(.tlsVerificationFailed, detail: "fingerprint mismatch") }
            // 인증서를 냈는데 -1206이면 TLS 문제가 아니라 수신기의 HTTP 403(거부·토큰 오류)이다.
            // 실제 인증서 거부는 -1205 또는 TLS 경고(-1200)로 온다.
            if error.code == .clientCertificateRequired, presented {
                throw BridgeError(.connectionRejected, detail: "HTTP 403")
            }
            throw BridgeError.from(urlError: error)
        } catch is CancellationError {
            throw BridgeError(.transferCancelled)
        }
    }

    /// 지문 고정 실패(소비)와 클라이언트 인증서 제시 여부 — 비동기 함수에서 잠금을 직접 잡지 않도록 동기 함수로 둔다.
    private func connectionFlags(host: String, port: Int) -> (pinned: Bool, presented: Bool) {
        lock.lock(); defer { lock.unlock() }
        let key = Self.key(host, port)
        return (pinFailures.remove(key) != nil, presentedClientCertificate.contains(key))
    }

    private static func check(_ response: URLResponse, body: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let code = BridgeErrorCode.fromReceiverStatus(status) {
            let message = (try? BridgeJSON.decoder().decode(BridgeErrorBody.self, from: body))?.message
            throw BridgeError(code, detail: "HTTP \(status)" + (message.map { " \($0)" } ?? ""))
        }
    }

    private static func components(host: String, port: Int, path: String) -> URLComponents {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = port
        components.path = BridgeProtocol.apiPrefix + path
        return components
    }

    private static func key(_ host: String, _ port: Int) -> String { "\(host):\(port)" }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust, let fingerprint = BridgeIdentity.fingerprint(of: trust) else {
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            let key = Self.key(space.host, space.port)
            lock.lock()
            observed[key] = fingerprint
            let expected = pins[key]
            let accepted = expected.map { BridgeFingerprint.matches($0, fingerprint) } ?? true
            if !accepted { pinFailures.insert(key) }
            lock.unlock()
            accepted ? completionHandler(.useCredential, URLCredential(trust: trust)) : completionHandler(.cancelAuthenticationChallenge, nil)
        case NSURLAuthenticationMethodClientCertificate:
            lock.lock(); presentedClientCertificate.insert(Self.key(space.host, space.port)); lock.unlock()
            completionHandler(.useCredential, URLCredential(identity: identity.secIdentity, certificates: nil, persistence: .forSession))
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

/// 업로드 진행률(보낸 바이트 누적).
nonisolated final class BridgeUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onSent: @Sendable (Int64) -> Void
    init(onSent: @escaping @Sendable (Int64) -> Void) { self.onSent = onSent }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onSent(totalBytesSent)
    }
}
