import Foundation
import Network
import Testing

// 비호스팅 타깃 — 실제 앱 설정·키체인을 쓰지 않는다. 신원은 메모리 비밀 저장소 + 임시 폴더를 쓴다.

// MARK: - 공용 헬퍼

enum BridgeFixtures {   // v0.1.3: 원격 시험 파일도 쓴다
    /// RSA 키 생성은 느리므로 테스트 프로세스에서 두 신원을 한 번만 만든다.
    static let identityA = makeIdentity("A")
    static let identityB = makeIdentity("B")

    static func makeIdentity(_ name: String) -> BridgeIdentity {
        let passphrase = "test-\(name)"
        let p12 = try! BridgeIdentityFactory.generatePKCS12(commonName: "NotchBridge Test \(name)", passphrase: passphrase)
        return try! BridgeIdentityFactory.importPKCS12(p12, passphrase: passphrase)
    }
}

struct FixedIdentity: BridgeIdentityProviding {
    let identity: BridgeIdentity
    func loadOrCreate(commonName: String) throws -> BridgeIdentity { identity }
}

private final class RecordingDelegate: BridgeServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var latest = BridgeSnapshot()
    private(set) var finalized: [URL] = []
    var autoDecision: BridgeIncomingDecision?
    weak var service: BridgeService?

    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
        lock.lock(); latest = snapshot; lock.unlock()
        if let request = snapshot.pendingIncoming, let decision = autoDecision {
            let service = self.service
            DispatchQueue.global().async { service?.resolveIncoming(id: request.id, decision: decision) }
        }
    }

    func bridgeDidFinalizeFile(at url: URL, from alias: String) {
        lock.lock(); finalized.append(url); lock.unlock()
    }

    var snapshot: BridgeSnapshot { lock.lock(); defer { lock.unlock() }; return latest }
    var files: [URL] { lock.lock(); defer { lock.unlock() }; return finalized }
}

private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

private func makeService(_ name: String, identity: BridgeIdentity, root: TemporaryDirectory,
                         decision: BridgeIncomingDecision? = nil, approvalTimeout: TimeInterval = 60) -> (BridgeService, RecordingDelegate) {
    let delegate = RecordingDelegate()
    delegate.autoDecision = decision
    let configuration = BridgeServiceConfiguration(
        alias: "Test \(name)", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
        dataDirectory: root.url.appendingPathComponent("\(name)-data", isDirectory: true),
        destinationRoot: root.url.appendingPathComponent("\(name)-tray", isDirectory: true),
        approvalTimeout: approvalTimeout)
    let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: identity), delegate: delegate)
    delegate.service = service
    return (service, delegate)
}

private func port(of service: BridgeService) -> Int {
    if case .running(let port, _) = service.snapshot.status { return Int(port) }
    return 0
}

// MARK: - 프로토콜 모델

@Suite("NotchBridge 프로토콜 모델 — LocalSend v2.2 필드")
struct BridgeProtocolModelTests {

    @Test("LocalSend 앱 형태의 announcement·prepare-upload JSON을 그대로 읽는다(null·모르는 deviceType 포함)")
    func decodesLocalSendShapedJSON() throws {
        let announcement = """
        {"alias":"Nice Orange","version":"2.2","deviceModel":null,"deviceType":"tv","fingerprint":"ABC","port":53317,"protocol":"https","download":false,"announce":true}
        """
        let decoded = try BridgeJSON.decoder().decode(BridgeAnnouncement.self, from: Data(announcement.utf8))
        #expect(decoded.alias == "Nice Orange")
        #expect(decoded.deviceType == .desktop)   // 모르는 값은 desktop
        #expect(decoded.announce)

        let prepare = """
        {"info":{"alias":"Galaxy","version":"2.2","deviceModel":"SM-S938N","deviceType":"mobile","fingerprint":"F","port":53317,"protocol":"https","download":false},
         "files":{"a":{"id":"a","fileName":"p.jpg","size":12,"fileType":"image/jpeg","sha256":null,"preview":null,"metadata":{"modified":"2026-10-31T12:34:56Z","accessed":null}}}}
        """
        let request = try BridgeJSON.decoder().decode(BridgePrepareUploadRequest.self, from: Data(prepare.utf8))
        #expect(request.files["a"]?.size == 12)
        #expect(request.files["a"]?.metadata?.modified == "2026-10-31T12:34:56Z")
        #expect(request.info.deviceType == .mobile)
    }

    @Test("인코딩 키는 계약과 같다")
    func encodesContractKeys() throws {
        let dto = BridgeRegisterDTO(alias: "Mac", version: BridgeProtocol.version, deviceModel: "MacBook Pro", deviceType: .desktop,
                                    fingerprint: "F", port: 53317, protocol: "https", download: false)
        let json = String(decoding: try BridgeJSON.encoder().encode(dto), as: UTF8.self)
        for key in ["\"alias\"", "\"version\":\"2.2\"", "\"deviceModel\"", "\"deviceType\":\"desktop\"", "\"fingerprint\"",
                    "\"port\":53317", "\"protocol\":\"https\"", "\"download\":false"] {
            #expect(json.contains(key), "\(key)")
        }
        let response = String(decoding: try BridgeJSON.encoder().encode(BridgePrepareUploadResponse(sessionId: "s", files: ["f": "t"])), as: UTF8.self)
        #expect(response == #"{"files":{"f":"t"},"sessionId":"s"}"#)
    }

    @Test("버전 호환은 메이저 2만")
    func versionCompatibility() {
        #expect(BridgeProtocol.isCompatible(version: "2.2"))
        #expect(BridgeProtocol.isCompatible(version: "2.0"))
        #expect(!BridgeProtocol.isCompatible(version: "1.0"))
        #expect(!BridgeProtocol.isCompatible(version: "3.0"))
    }

    @Test("지문은 대소문자를 무시해 비교하고 짧은 코드는 앞 8자")
    func fingerprintHelpers() {
        let upper = String(repeating: "AB", count: 32)
        #expect(BridgeFingerprint.matches(upper, upper.lowercased()))
        #expect(!BridgeFingerprint.matches(upper, "AB"))
        #expect(BridgeFingerprint.shortCode(upper.lowercased()) == "ABAB ABAB")
    }

    @Test("수신기 상태 코드 → 오류 코드")
    func receiverStatusMapping() {
        #expect(BridgeErrorCode.fromReceiverStatus(200) == nil)
        #expect(BridgeErrorCode.fromReceiverStatus(204) == nil)
        #expect(BridgeErrorCode.fromReceiverStatus(403) == .connectionRejected)
        #expect(BridgeErrorCode.fromReceiverStatus(422) == .checksumMismatch)
        #expect(BridgeErrorCode.fromReceiverStatus(404) == .protocolIncompatible)
        #expect(BridgeErrorCode.fromReceiverStatus(400) == .protocolIncompatible)
        #expect(BridgeErrorCode.fromReceiverStatus(405) == .protocolIncompatible)
    }

    @Test("업로드 응답 대기는 최소 120초, 큰 파일은 20MB/s 기준으로 늘어난다")
    func uploadResponseTimeoutScalesWithSize() {
        #expect(BridgeClient.uploadResponseTimeout(bytes: 0) == 120)
        #expect(BridgeClient.uploadResponseTimeout(bytes: 1 << 30) == 120)
        #expect(BridgeClient.uploadResponseTimeout(bytes: 10_000_000_000) == 500)
    }
}

// MARK: - 파일 이름 · 상태 머신 · 저장소

@Suite("NotchBridge 파일 이름·상태 머신·저장소")
struct BridgeStateAndStorageTests {

    @Test("경로 조작·제어 문자·빈 이름·긴 이름을 정리한다")
    func sanitizesFileNames() {
        #expect(BridgeFileName.sanitize("../../etc/passwd") == "passwd")
        #expect(BridgeFileName.sanitize("a/b\\c.txt") == "c.txt")
        #expect(BridgeFileName.sanitize("..") == "file")
        #expect(BridgeFileName.sanitize("  ") == "file")
        #expect(BridgeFileName.sanitize(".hidden") == "hidden")
        #expect(BridgeFileName.sanitize("re\u{0007}port\n.pdf") == "report.pdf")
        let long = String(repeating: "가", count: 200) + ".jpeg"
        let cut = BridgeFileName.sanitize(long)
        #expect(cut.utf8.count <= 255)
        #expect(cut.hasSuffix(".jpeg"))
    }

    @Test("완료는 검증 뒤에만, 중복 완료는 무시, 취소는 재개 불가, 실패만 재시도")
    func stateMachineRules() {
        var record = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "G",
                                          files: [BridgeTransferFile(fileName: "a", size: 10, sha256: nil, path: nil, mimeType: "x")])
        let steps: [(BridgeTransferState, Bool)] = [
            (.completed, false), (.queued, true), (.waitingForApproval, true), (.queued, false), (.transferring, true),
            (.completed, false),   // VERIFYING 전 완료 금지
            (.verifying, true), (.completed, true),
            (.completed, false),   // 중복 완료 이벤트
            (.failed, false),
        ]
        for (state, expected) in steps {
            let applied = record.transition(to: state)
            #expect(applied == expected, "\(state)")
        }

        var cancelled = BridgeTransferRecord(direction: .incoming, peerFingerprint: "F", peerAlias: "G", files: [])
        cancelled.transition(to: .cancelled)
        #expect(cancelled.errorCode == .transferCancelled)
        let resumed = cancelled.transition(to: .queued)
        #expect(!resumed)

        var failed = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "G", files: [])
        failed.transition(to: .queued)
        failed.transition(to: .transferring)
        failed.transition(to: .failed, error: .deviceOffline)
        #expect(failed.errorCode == .deviceOffline)
        let retried = failed.transition(to: .queued)
        #expect(retried)
        #expect(failed.retryCount == 1)
        #expect(failed.errorCode == nil)
    }

    @Test("재시작하면 끝나지 않은 전송은 중단으로 복원된다")
    func historyRecoversUnfinishedTransfers() {
        let root = TemporaryDirectory("bridge-history"); defer { root.remove() }
        let file = root.file("history.json")
        let history = BridgeTransferHistory(fileURL: file)
        var active = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "G", files: [])
        active.transition(to: .queued)
        active.transition(to: .transferring)
        var done = BridgeTransferRecord(direction: .incoming, peerFingerprint: "F", peerAlias: "G", files: [])
        done.transition(to: .transferring); done.transition(to: .verifying); done.transition(to: .completed)
        history.upsert(active)
        history.upsert(done)

        let reloaded = BridgeTransferHistory(fileURL: file)
        #expect(reloaded.record(id: active.id)?.state == .failed)
        #expect(reloaded.record(id: active.id)?.errorCode == .transferInterrupted)
        #expect(reloaded.record(id: done.id)?.state == .completed)
    }

    @Test("기록 닫기는 실패·완료 항목만 지우고 진행 중인 전송은 남긴다")
    func dismissRemovesOnlyFinishedRecords() {
        let root = TemporaryDirectory("bridge-dismiss"); defer { root.remove() }
        let history = BridgeTransferHistory(fileURL: root.file("history.json"))
        var active = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "G", files: [])
        active.transition(to: .queued)
        var failed = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "G", files: [])
        failed.transition(to: .queued); failed.transition(to: .failed, error: .deviceOffline)
        history.upsert(active)
        history.upsert(failed)

        let dismissedActive = history.dismiss(id: active.id)
        let dismissedFailed = history.dismiss(id: failed.id)
        #expect(!dismissedActive)
        #expect(dismissedFailed)
        let reloaded = BridgeTransferHistory(fileURL: root.file("history.json"))
        #expect(reloaded.record(id: active.id) != nil)
        #expect(reloaded.record(id: failed.id) == nil)
    }

    @Test("신뢰는 지문 기준으로 저장되고 주소만 갱신된다")
    func trustStorePersistsByFingerprint() {
        let root = TemporaryDirectory("bridge-trust"); defer { root.remove() }
        let store = BridgeTrustStore(fileURL: root.file("trust.json"))
        store.trust(BridgeTrustedDevice(fingerprint: "abcd", alias: "Galaxy", deviceModel: nil, deviceType: .mobile,
                                        lastAddress: "10.0.0.2", lastPort: 53317, trustedAt: Date()))
        #expect(store.isTrusted("ABCD"))
        store.updateAddress(fingerprint: "ABCD", address: "10.0.0.9", port: 53318)
        let reloaded = BridgeTrustStore(fileURL: root.file("trust.json"))
        #expect(reloaded.device("abcd")?.lastAddress == "10.0.0.9")
        reloaded.untrust("abcd")
        #expect(!reloaded.isTrusted("abcd"))
    }
}

// MARK: - 스테이징

@Suite("NotchBridge 스테이징 — 검증 후에만 확정")
struct BridgeStagingTests {

    @Test("SHA-256이 맞으면 확정되고, 수신 표시 확장 속성이 남으며 같은 이름은 (1)로")
    func verifiedFileIsFinalizedWithOrigin() throws {
        let root = TemporaryDirectory("bridge-staging"); defer { root.remove() }
        let staging = BridgeStaging(stagingDirectory: root.url.appendingPathComponent("staging"))
        let tray = root.url.appendingPathComponent("tray")
        let payload = Data("hello notchbridge".utf8)
        let source = root.file("source.txt")
        try payload.write(to: source)
        let sha = try BridgeChecksum.sha256(of: source)

        for _ in 0..<2 {
            let writer = try staging.makeWriter(sessionID: "s", fileID: "f", size: Int64(payload.count), sha256: sha.uppercased())
            try writer.append(payload)
            #expect(try writer.verify() == sha)
            _ = try staging.finalize(writer, fileName: "note.txt", into: tray, sourceAlias: "Galaxy S25 Ultra")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: tray.path).sorted()
        #expect(names == ["note (1).txt", "note.txt"])   // 숨김 임시 파일이 남지 않는다
        #expect(BridgeStaging.origin(of: tray.appendingPathComponent("note.txt")) == "Galaxy S25 Ultra")
    }

    @Test("SHA-256 불일치·크기 초과·크기 부족은 실패하고 .partial을 지운다")
    func corruptedFilesNeverFinalize() throws {
        let root = TemporaryDirectory("bridge-staging-bad"); defer { root.remove() }
        let staging = BridgeStaging(stagingDirectory: root.url.appendingPathComponent("staging"))

        let mismatch = try staging.makeWriter(sessionID: "s", fileID: "1", size: 3, sha256: String(repeating: "0", count: 64))
        try mismatch.append(Data("abc".utf8))
        #expect(throws: BridgeError(.checksumMismatch)) { try mismatch.verify() }
        #expect(!FileManager.default.fileExists(atPath: mismatch.partialURL.path))

        let overflow = try staging.makeWriter(sessionID: "s", fileID: "2", size: 2, sha256: nil)
        #expect(throws: BridgeError.self) { try overflow.append(Data("abc".utf8)) }

        let short = try staging.makeWriter(sessionID: "s", fileID: "3", size: 5, sha256: nil)
        try short.append(Data("ab".utf8))
        #expect(throws: BridgeError.self) { try short.verify() }
        #expect(!FileManager.default.fileExists(atPath: short.partialURL.path))
    }

    @Test("재시작 시 남은 .partial을 지운다")
    func cleansLeftoverPartials() throws {
        let root = TemporaryDirectory("bridge-staging-left"); defer { root.remove() }
        let staging = BridgeStaging(stagingDirectory: root.url)
        _ = try staging.makeWriter(sessionID: "s", fileID: "x", size: 10, sha256: nil)
        staging.cleanupLeftovers()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.url.path).filter { $0.hasSuffix(".partial") }.isEmpty)
    }
}

// MARK: - HTTP 파서

/// `3\r\nabc\r\n` 형식의 chunked 본문(첫 청크에 확장, 끝에 트레일러).
private func chunkedEncoded(_ parts: [Data], trailer: String = "") -> Data {
    var body = Data()
    for (index, part) in parts.enumerated() {
        body += Data((String(part.count, radix: 16) + (index == 0 ? ";name=\"v\"" : "") + "\r\n").utf8) + part + Data("\r\n".utf8)
    }
    return body + Data("0\r\n\(trailer)\r\n".utf8)
}

@Suite("NotchBridge HTTP 파서")
struct BridgeHTTPParserTests {

    @Test("요청 줄·쿼리·헤더·본문 길이를 읽고, 헤더가 덜 오면 nil")
    func parsesHead() throws {
        let raw = "POST /api/localsend/v2/upload?sessionId=s1&fileId=f%201&token=t HTTP/1.1\r\nHost: x\r\nContent-Length: 12\r\n\r\nBODY"
        let (request, length) = try #require(try BridgeHTTPParser.parseHead(Data(raw.utf8)))
        #expect(request.method == "POST")
        #expect(request.path == "/api/localsend/v2/upload")
        #expect(request.query["fileId"] == "f 1")
        #expect(request.contentLength == 12)
        #expect(length == raw.utf8.count - 4)
        #expect(try BridgeHTTPParser.parseHead(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) == nil)
    }

    @Test("잘못된 요청, chunked 외 전송 인코딩, Content-Length와 chunked를 함께 쓴 요청은 거부한다")
    func rejectsMalformed() {
        #expect(throws: BridgeHTTPParseError.malformed) { try BridgeHTTPParser.parseHead(Data("BROKEN\r\n\r\n".utf8)) }
        #expect(throws: BridgeHTTPParseError.unsupportedTransferEncoding) {
            try BridgeHTTPParser.parseHead(Data("POST / HTTP/1.1\r\nTransfer-Encoding: gzip, chunked\r\n\r\n".utf8))
        }
        #expect(throws: BridgeHTTPParseError.malformed) {
            try BridgeHTTPParser.parseHead(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n".utf8))
        }
        #expect(throws: BridgeHTTPParseError.malformed) {
            try BridgeHTTPParser.parseHead(Data("POST / HTTP/1.1\r\nContent-Length: -5\r\n\r\n".utf8))
        }
    }

    @Test("Transfer-Encoding: chunked는 길이 미상 본문으로 표시한다 — 본문 없음(0)과 구분")
    func marksChunkedRequests() throws {
        let raw = "POST /api/localsend/v2/upload?sessionId=s HTTP/1.1\r\nTransfer-Encoding: Chunked\r\n\r\n"
        let (chunked, _) = try #require(try BridgeHTTPParser.parseHead(Data(raw.utf8)))
        #expect(chunked.isChunked)
        let (plain, _) = try #require(try BridgeHTTPParser.parseHead(Data("POST / HTTP/1.1\r\n\r\n".utf8)))
        #expect(!plain.isChunked)
        #expect(plain.contentLength == 0)
    }

    @Test("청크 디코더: 한 번에, 1바이트씩, 임의 경계로 나눠 넣어도 같은 본문 — 확장·트레일러 처리, 끝 뒤 바이트 무시")
    func chunkedDecoderReassemblesAcrossSplits() throws {
        var generator = SystemRandomNumberGenerator()
        let parts = [Data((0..<5000).map { _ in UInt8.random(in: 0...255, using: &generator) }), Data("x".utf8),
                     Data(repeating: 0x0D, count: 300)]
        let expected = parts.reduce(Data(), +)
        let encoded = chunkedEncoded(parts, trailer: "X-Checksum: abc\r\n") + Data("GARBAGE".utf8)

        var whole = BridgeChunkedDecoder()
        #expect(try whole.feed(encoded) == expected)
        #expect(whole.isComplete)

        var single = BridgeChunkedDecoder()
        var bytewise = Data()
        for byte in encoded { bytewise += try single.feed(Data([byte])) }
        #expect(bytewise == expected)
        #expect(single.isComplete)

        for _ in 0..<20 {
            var decoder = BridgeChunkedDecoder()
            var output = Data(), index = 0
            while index < encoded.count {
                let next = min(encoded.count, index + Int.random(in: 1...700, using: &generator))
                output += try decoder.feed(encoded.subdata(in: index..<next))
                index = next
            }
            #expect(output == expected)
            #expect(decoder.isComplete)
        }
    }

    @Test("청크 디코더: 끝 청크 전에는 완료가 아니고, 잘못된 크기·CRLF 누락·과도한 줄·넘침은 거부한다")
    func chunkedDecoderRejectsMalformed() throws {
        var partial = BridgeChunkedDecoder()
        #expect(try partial.feed(Data("3\r\nabc\r\n".utf8)) == Data("abc".utf8))
        #expect(!partial.isComplete)

        let invalid = ["zz\r\nab\r\n", "3\r\nabcX\r\n", "3\nabc\r\n", "-1\r\n", "\r\n", "1000000000000000\r\n",
                       String(repeating: "0", count: BridgeChunkedDecoder.maxLineBytes + 8) + "1\r\n"]
        for raw in invalid {
            var decoder = BridgeChunkedDecoder()
            #expect(throws: BridgeChunkedDecoder.Failure.malformed, "\(raw.prefix(20).debugDescription)") {
                _ = try decoder.feed(Data(raw.utf8))
            }
        }
        var trailer = BridgeChunkedDecoder()
        #expect(throws: BridgeChunkedDecoder.Failure.malformed) {
            _ = try trailer.feed(Data(("0\r\n" + String(repeating: "X-A: b\r\n", count: 9_000)).utf8))
        }
    }

    @Test("응답 직렬화")
    func serializesResponse() {
        let text = String(decoding: BridgeHTTPResponse.status(403, message: "Rejected").serialized(), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 403 Forbidden\r\n"))
        #expect(text.contains("Connection: close"))
        #expect(text.hasSuffix(#"{"message":"Rejected"}"#))
    }
}

// MARK: - 신원 · 통합

@Suite("NotchBridge 신원·HTTPS 통합(루프백)", .serialized)
struct BridgeIntegrationTests {

    @Test("신원: 지문은 인증서 DER의 SHA-256 대문자 hex, 저장소는 같은 신원을 다시 쓴다")
    func identityFingerprintAndReuse() throws {
        let identity = BridgeFixtures.identityA
        #expect(identity.fingerprint.count == 64)
        #expect(identity.fingerprint == identity.fingerprint.uppercased())

        let root = TemporaryDirectory("bridge-identity"); defer { root.remove() }
        let store = BridgeFileIdentityStore(directory: root.url, secrets: BridgeMemorySecretStore())
        let first = try store.loadOrCreate(commonName: "NotchBridge Store")
        let second = try store.loadOrCreate(commonName: "NotchBridge Store")
        #expect(first.fingerprint == second.fingerprint)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.file("identity.p12").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test("Mac ↔ Mac 루프백: 기기 추가 → 신뢰 → 승인 → SHA-256 검증 → File Tray 날짜 폴더로 확정")
    func endToEndTransferOverMutualTLS() async throws {
        let root = TemporaryDirectory("bridge-e2e"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        let (sender, senderDelegate) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))   // v0.1.3: 루프백은 신뢰 기기만

        let device = try await sender.addDevice(host: "127.0.0.1", port: port(of: receiver))
        #expect(device.fingerprint == BridgeFixtures.identityA.fingerprint)   // TLS로 본 인증서 지문
        #expect(!device.isTrusted)
        sender.trust(device)

        let small = root.file("photo.jpg")
        try Data((0..<4096).map { UInt8($0 % 251) }).write(to: small)
        let large = root.file("video.mov")
        try Data(count: 6 << 20).write(to: large)
        let id = sender.send(files: [small, large], to: device)

        #expect(await waitUntil { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(await waitUntil { receiverDelegate.files.count == 2 })
        let received = receiverDelegate.files.sorted { $0.lastPathComponent < $1.lastPathComponent }
        // Swift Testing의 `#expect`는 비치명적이라, 실패한 뒤 배열을 인덱싱하면 프로세스가 통째로 죽는다
        // (`Fatal error: Index out of range` → 러너 재시작 → 뒤이은 테스트까지 오탐). 여기서 이 테스트만 끝낸다.
        try #require(received.count == 2, "수신 파일 \(received.count)개 — 2개를 기다렸지만 시간 안에 오지 않음")
        #expect(try BridgeChecksum.sha256(of: received[0]) == BridgeChecksum.sha256(of: small))
        #expect(try BridgeChecksum.sha256(of: received[1]) == BridgeChecksum.sha256(of: large))
        // 받은 파일은 선반과 따로 `<저장 폴더>/받은 파일/<오늘>/`(v0.1.3 B6).
        #expect(received.allSatisfy { $0.deletingLastPathComponent().lastPathComponent == TrayLayout.dateFolderName() })
        #expect(received.allSatisfy { $0.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == TrayLayout.receivedFolderName })
        #expect(received.allSatisfy { $0.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "receiver-tray" })
        #expect(BridgeStaging.origin(of: received[0]) == "Test sender")
        #expect(receiverDelegate.snapshot.transfers.first?.state == .completed)
        #expect(FileManager.default.fileExists(atPath: small.path))   // 원본은 그대로(복사)
    }

    @Test("수신 거부 → 송신 측 CONNECTION_REJECTED, 수신 파일 없음")
    func rejectedTransferFails() async throws {
        let root = TemporaryDirectory("bridge-reject"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .reject)
        let (sender, senderDelegate) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))   // v0.1.3: 루프백은 신뢰 기기만
        let device = try await sender.addDevice(host: "127.0.0.1", port: port(of: receiver))
        sender.trust(device)
        let file = root.file("a.txt")
        try Data("x".utf8).write(to: file)
        let id = sender.send(files: [file], to: device)
        #expect(await waitUntil { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .failed })
        #expect(senderDelegate.snapshot.transfers.first { $0.id == id }?.errorCode == .connectionRejected)
        #expect(receiverDelegate.files.isEmpty)
        #expect(receiverDelegate.snapshot.transfers.first?.state == .cancelled)
    }

    @Test("승인 대기 중 송신자 취소 — sessionId 없는 /cancel은 같은 송신자(TLS 지문)의 대기 요청만 닫는다")
    func senderCancelWhileWaitingClosesReceiverPrompt() async throws {
        let root = TemporaryDirectory("bridge-cancel-pending"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root)
        let (sender, senderDelegate) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))   // v0.1.3: 루프백은 신뢰 기기만
        let receiverPort = port(of: receiver)
        let device = try await sender.addDevice(host: "127.0.0.1", port: receiverPort)
        sender.trust(device)
        let file = root.file("a.txt")
        try Data("x".utf8).write(to: file)
        let id = sender.send(files: [file], to: device)
        #expect(await waitUntil { receiverDelegate.snapshot.pendingIncoming != nil })
        #expect(await waitUntil { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .waitingForApproval })

        // 다른 인증서로 보낸 sessionId 없는 취소는 무시된다(같은 IP여도).
        let stranger = BridgeClient(identity: BridgeFixtures.identityA); defer { stranger.invalidate() }
        stranger.pin(host: "127.0.0.1", port: receiverPort, fingerprint: BridgeFixtures.identityA.fingerprint)
        await stranger.cancel(host: "127.0.0.1", port: receiverPort, sessionId: nil)
        #expect(receiverDelegate.snapshot.pendingIncoming != nil)

        sender.cancel(transferID: id)
        #expect(await waitUntil { receiverDelegate.snapshot.pendingIncoming == nil })
        #expect(await waitUntil { receiverDelegate.snapshot.transfers.first?.state == .cancelled })
        #expect(receiverDelegate.snapshot.transfers.first?.errorCode == .transferCancelled)
        #expect(senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .cancelled)
        #expect(receiverDelegate.files.isEmpty)
    }

    @Test("지문이 다르면 핸드셰이크에서 끊긴다 — TLS_VERIFICATION_FAILED")
    func pinningRejectsWrongCertificate() async throws {
        let root = TemporaryDirectory("bridge-pin"); defer { root.remove() }
        let (receiver, _) = makeService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        let (sender, senderDelegate) = makeService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start(); defer { receiver.stop() }
        try sender.start(); defer { sender.stop() }
        let impostor = BridgeDevice(fingerprint: String(repeating: "0", count: 64), alias: "Impostor", address: "127.0.0.1",
                                    port: port(of: receiver), lastSeen: Date(), isTrusted: false)
        sender.trust(impostor)
        let file = root.file("a.txt")
        try Data("x".utf8).write(to: file)
        let id = sender.send(files: [file], to: impostor)
        #expect(await waitUntil { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .failed })
        #expect(senderDelegate.snapshot.transfers.first { $0.id == id }?.errorCode == .tlsVerificationFailed)
    }

    @Test("SHA-256이 틀린 업로드는 422, 틀린 토큰은 403 — 직접 클라이언트로 확인")
    func receiverValidatesTokenAndChecksum() async throws {
        let root = TemporaryDirectory("bridge-422"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        try receiver.start(); defer { receiver.stop() }
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))   // v0.1.3: 루프백은 신뢰 기기만
        let host = "127.0.0.1", receiverPort = port(of: receiver)
        client.pin(host: host, port: receiverPort, fingerprint: BridgeFixtures.identityA.fingerprint)
        let info = BridgeRegisterDTO(alias: "Raw", version: "2.2", deviceModel: nil, deviceType: .mobile,
                                     fingerprint: BridgeFixtures.identityB.fingerprint, port: 1, protocol: "https", download: false)
        let file = root.file("bad.bin")
        try Data("payload".utf8).write(to: file)
        let dto = BridgeFileDTO(id: "x", fileName: "bad.bin", size: 7, fileType: "application/octet-stream",
                                sha256: String(repeating: "a", count: 64), preview: nil, metadata: nil)
        let accepted = try #require(try await client.prepareUpload(host: host, port: receiverPort,
                                                                    request: BridgePrepareUploadRequest(info: info, files: ["x": dto])))
        await #expect(throws: BridgeError.self) {
            try await client.upload(host: host, port: receiverPort, sessionId: accepted.sessionId, fileId: "x", token: "wrong",
                                    fileURL: file) { _ in }
        }
        do {
            try await client.upload(host: host, port: receiverPort, sessionId: accepted.sessionId, fileId: "x",
                                    token: accepted.files["x"]!, fileURL: file) { _ in }
            Issue.record("checksum mismatch must fail")
        } catch let error as BridgeError {
            #expect(error.code == .checksumMismatch)
        }
        #expect(receiverDelegate.files.isEmpty)
        #expect(receiverDelegate.snapshot.transfers.first?.errorCode == .checksumMismatch)
    }

    @Test("LocalSend 1.18처럼 Content-Length 없는 chunked 업로드를 받는다 — SHA-256 확인 후 확정, 모자란 본문은 확정 안 함")
    func acceptsChunkedUploadLikeLocalSend() async throws {
        let root = TemporaryDirectory("bridge-chunked"); defer { root.remove() }
        let (receiver, receiverDelegate) = makeService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        try receiver.start(); defer { receiver.stop() }
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))   // v0.1.3: 루프백은 신뢰 기기만
        let host = "127.0.0.1", receiverPort = port(of: receiver)
        client.pin(host: host, port: receiverPort, fingerprint: BridgeFixtures.identityA.fingerprint)

        let payload = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let source = root.file("source.bin")
        try payload.write(to: source)
        let sha = try BridgeChecksum.sha256(of: source)
        let info = BridgeRegisterDTO(alias: "LocalSend", version: "2.2", deviceModel: nil, deviceType: .mobile,
                                     fingerprint: BridgeFixtures.identityB.fingerprint, port: 1, protocol: "https", download: false)
        let files = ["full": BridgeFileDTO(id: "full", fileName: "chunked.bin", size: Int64(payload.count),
                                           fileType: "application/octet-stream", sha256: sha, preview: nil, metadata: nil),
                     "short": BridgeFileDTO(id: "short", fileName: "short.bin", size: Int64(payload.count),
                                            fileType: "application/octet-stream", sha256: sha, preview: nil, metadata: nil)]
        let accepted = try #require(try await client.prepareUpload(host: host, port: receiverPort,
                                                                    request: BridgePrepareUploadRequest(info: info, files: files)))
        func upload(_ fileID: String, _ body: Data) async throws -> Int {
            let token = accepted.files[fileID]!.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            let head = "POST /api/localsend/v2/upload?sessionId=\(accepted.sessionId)&fileId=\(fileID)&token=\(token) HTTP/1.1\r\n"
                + "Host: \(host)\r\nContent-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\n\r\n"
            return try await rawMutualTLSRequest(port: receiverPort, identity: BridgeFixtures.identityB, request: Data(head.utf8) + body)
        }
        // 청크 경계를 일부러 고르지 않게 나눈다(1바이트·64KB·7바이트·나머지).
        let parts = [payload.prefix(1), payload.dropFirst(1).prefix(65_536), payload.dropFirst(65_537).prefix(7),
                     payload.dropFirst(65_544)].map { Data($0) }
        #expect(try await upload("full", chunkedEncoded(parts, trailer: "X-Trailer: ignored\r\n")) == 200)
        #expect(try await upload("short", chunkedEncoded([payload.prefix(1_000)].map { Data($0) })) != 200)

        #expect(await waitUntil { receiverDelegate.files.count == 1 })
        let received = try #require(receiverDelegate.files.first)
        #expect(received.lastPathComponent == "chunked.bin")
        #expect(try BridgeChecksum.sha256(of: received) == sha)
    }
}

/// LocalSend(reqwest)처럼 클라이언트 인증서를 내는 원시 TLS 연결로 요청 바이트를 그대로 보내고 응답 상태 코드를 읽는다.
private func rawMutualTLSRequest(port: Int, identity: BridgeIdentity, request: Data) async throws -> Int {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity.secIdentity)!)
    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
    let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: NWParameters(tls: tls))
    let queue = DispatchQueue(label: "raw-mtls")
    let once = ResumeOnce()
    defer { connection.cancel() }
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
        once.set(continuation)
        var response = Data()
        func readStatus() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data { response.append(data) }
                if let line = String(data: response, encoding: .utf8)?.components(separatedBy: "\r\n").first,
                   response.contains(0x0A), let code = Int(line.split(separator: " ").dropFirst().first ?? "") {
                    once.resume(.success(code))
                } else if let error {
                    once.resume(.failure(error))
                } else if isComplete {
                    once.resume(.failure(CocoaError(.fileReadCorruptFile)))
                } else {
                    readStatus()
                }
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: request, completion: .contentProcessed { _ in })
                readStatus()
            case .failed(let error):
                once.resume(.failure(error))
            default:
                break
            }
        }
        connection.start(queue: queue)
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    func set(_ continuation: CheckedContinuation<Int, Error>) { lock.lock(); self.continuation = continuation; lock.unlock() }
    func resume(_ result: Result<Int, Error>) {
        lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
        pending?.resume(with: result)
    }
}
