import Foundation
import Testing

// 가져가기(v0.1.3 B2) — 들어오는 연결이 막힌 Windows로 보내기. 요청 처리기를 직접 불러 계약을 확인한다
// (실제 TLS 스트리밍·Rust 엔진과의 왕복은 nb-localsend `swift_interop` 시험이 맡는다).

private final class PullDelegate: BridgeServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest = BridgeSnapshot()
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) { lock.lock(); latest = snapshot; lock.unlock() }
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {}
    var snapshot: BridgeSnapshot { lock.lock(); defer { lock.unlock() }; return latest }
}

private func eventually(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

private func call(_ service: BridgeService, _ method: String, _ route: String, query: [String: String] = [:],
                  body: Data = Data(), from fingerprint: String?) async -> BridgeHTTPResponse {
    let request = BridgeHTTPRequest(method: method, path: BridgePullConstants.prefix + route, query: query, headers: [:],
                                    contentLength: Int64(body.count))
    return await withCheckedContinuation { continuation in
        service.handle(request, body: body, peer: BridgePeer(address: "127.0.0.1", fingerprint: fingerprint)) { continuation.resume(returning: $0) }
    }
}

private func inbox(_ service: BridgeService, from fingerprint: String) async throws -> [BridgePullOfferDTO] {
    let response = await call(service, "GET", "", from: fingerprint)
    #expect(response.status == 200)
    return try JSONDecoder().decode(BridgePullInboxDTO.self, from: response.body).offers
}

private func json<T: Encodable>(_ value: T) -> Data { try! JSONEncoder().encode(value) }

@Suite("NotchBridge 가져가기 — 들어오는 연결이 막힌 Windows로 보내기", .serialized)
struct BridgePullTests {
    static let windows = BridgeFixtures.identityB.fingerprint
    static let other = String(repeating: "C", count: 64)

    private func started(_ root: TemporaryDirectory) throws -> (BridgeService, PullDelegate) {
        let delegate = PullDelegate()
        let configuration = BridgeServiceConfiguration(
            alias: "Mac Pull", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
            dataDirectory: root.url.appendingPathComponent("data", isDirectory: true),
            destinationRoot: root.url.appendingPathComponent("tray", isDirectory: true), approvalTimeout: 60)
        let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: BridgeFixtures.identityA),
                                    delegate: delegate)
        try service.start()
        return (service, delegate)
    }

    @Test("목록은 신뢰한(해제되지 않은) 기기만 — 확인하면 가져가기 대상이 되고 20초가 지나면 풀린다")
    func inboxRequiresTrustAndMarksPullClient() async throws {
        let root = TemporaryDirectory("bridge-pull-trust"); defer { root.remove() }
        let (service, _) = try started(root); defer { service.stop() }
        #expect(await call(service, "GET", "", from: Self.windows).status == 403)
        #expect(await call(service, "GET", "", from: nil).status == 403)
        #expect(!service.isPullClient(Self.windows), "거부된 요청은 가져가기 대상으로 만들지 않는다")

        service.trust(BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true))
        #expect(try await inbox(service, from: Self.windows.lowercased()).isEmpty)
        #expect(service.isPullClient(Self.windows))
        #expect(!service.isPullClient(Self.windows, now: Date().addingTimeInterval(BridgePullConstants.clientFreshness + 1)))
        #expect(!service.isPullClient(Self.other))

        service.untrust(Self.windows)
        #expect(await call(service, "GET", "", from: Self.windows).status == 403)
    }

    @Test("Windows가 목록을 확인해 간 뒤 보내면 밀어 넣지 않고 목록에 올린다 → 승인 → 내려받기 → 완료(다른 기기는 못 본다)")
    func sendGoesThroughInboxAndCompletes() async throws {
        let root = TemporaryDirectory("bridge-pull-flow"); defer { root.remove() }
        let (service, delegate) = try started(root); defer { service.stop() }
        let windows = BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true)
        service.trust(windows)
        service.trust(BridgeDevice(fingerprint: Self.other, alias: "Other", address: "", port: 0, isTrusted: true))
        _ = try await inbox(service, from: Self.windows)

        let payload = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let file = root.file("보고서.bin")
        try payload.write(to: file)
        let sha = try BridgeChecksum.sha256(of: file)
        // 주소가 없어도(들어오는 연결 불가) 가져가기면 보낸다.
        let id = service.send(files: [file], to: windows)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == id }?.state == .waitingForApproval })
        let offers = try await inbox(service, from: Self.windows)
        let offer = try #require(offers.first)
        #expect(offers.count == 1 && offer.id == id.uuidString && offer.state == "offered")
        #expect(offer.senderFingerprint == BridgeFixtures.identityA.fingerprint)
        #expect(offer.files.map(\.sha256) == [sha] && offer.files.first?.size == Int64(payload.count))
        #expect(try await inbox(service, from: Self.other).isEmpty, "다른 신뢰 기기는 남의 목록을 보지 못한다")
        #expect(delegate.snapshot.transfers.first { $0.id == id }?.route == "local-pull")
        let fileID = try #require(offer.files.first?.id)

        // 승인 전 내려받기 불가, 다른 기기의 결정 불가
        #expect(await call(service, "GET", "/file", query: ["id": offer.id, "file": fileID], from: Self.windows).status == 404)
        #expect(await call(service, "POST", "/decision", body: json(BridgePullDecisionDTO(id: offer.id, accept: true)), from: Self.other).status == 404)
        #expect(await call(service, "POST", "/decision", body: json(BridgePullDecisionDTO(id: offer.id, accept: true)), from: Self.windows).status == 204)
        #expect(await call(service, "POST", "/decision", body: json(BridgePullDecisionDTO(id: offer.id, accept: false)), from: Self.windows).status == 404,
                "결정은 한 번만")
        #expect(try await inbox(service, from: Self.windows).first?.state == "accepted")

        let response = await call(service, "GET", "/file", query: ["id": offer.id, "file": fileID], from: Self.windows)
        #expect(response.status == 200)
        let stream = try #require(response.stream)
        #expect(stream.length == Int64(payload.count))
        let head = String(decoding: response.serialized(), as: UTF8.self)
        #expect(head.contains("Content-Length: \(payload.count)\r\n") && head.hasSuffix("\r\n\r\n"), "머리만 직렬화하고 본문은 스트림으로")
        #expect(try Data(contentsOf: stream.url) == payload, "원본을 그대로 내보낸다")
        #expect(await call(service, "GET", "/file", query: ["id": offer.id, "file": "../etc"], from: Self.windows).status == 404)
        stream.onProgress(Int64(payload.count))
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == id }?.state == .transferring })

        #expect(await call(service, "POST", "/done", body: json(BridgePullDoneDTO(id: offer.id, file: fileID, ok: true, error: nil)), from: Self.windows).status == 204)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(try await inbox(service, from: Self.windows).isEmpty, "끝난 건은 목록에서 빠진다")
        #expect(FileManager.default.fileExists(atPath: file.path), "COPY: 원본 유지")
    }

    @Test("Windows가 거절하면 CONNECTION_REJECTED, 받는 쪽 실패 보고는 그 오류 코드로 끝난다")
    func rejectionAndReportedFailure() async throws {
        let root = TemporaryDirectory("bridge-pull-reject"); defer { root.remove() }
        let (service, delegate) = try started(root); defer { service.stop() }
        let windows = BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true)
        service.trust(windows)
        let file = root.file("a.txt")
        try Data("hello".utf8).write(to: file)

        _ = try await inbox(service, from: Self.windows)
        let rejected = service.send(files: [file], to: windows)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == rejected }?.state == .waitingForApproval })
        #expect(await call(service, "POST", "/decision", body: json(BridgePullDecisionDTO(id: rejected.uuidString, accept: false)), from: Self.windows).status == 204)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == rejected }?.state == .failed })
        #expect(delegate.snapshot.transfers.first { $0.id == rejected }?.errorCode == .connectionRejected)

        _ = try await inbox(service, from: Self.windows)
        let broken = service.send(files: [file], to: windows)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == broken }?.state == .waitingForApproval })
        #expect(await call(service, "POST", "/decision", body: json(BridgePullDecisionDTO(id: broken.uuidString, accept: true)), from: Self.windows).status == 204)
        #expect(await call(service, "POST", "/done", body: json(BridgePullDoneDTO(id: broken.uuidString, file: "f0", ok: false, error: "CHECKSUM_MISMATCH")), from: Self.windows).status == 204)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == broken }?.state == .failed })
        #expect(delegate.snapshot.transfers.first { $0.id == broken }?.errorCode == .checksumMismatch)
    }

    @Test("목록을 확인한 적 없는 기기는 이전처럼 밀어 넣기 — 주소가 없으면 DEVICE_NOT_FOUND")
    func nonPullClientKeepsPushBehavior() async throws {
        let root = TemporaryDirectory("bridge-pull-push"); defer { root.remove() }
        let (service, delegate) = try started(root); defer { service.stop() }
        let windows = BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true)
        service.trust(windows)
        let file = root.file("b.txt")
        try Data("hi".utf8).write(to: file)
        let id = service.send(files: [file], to: windows)
        #expect(await eventually { delegate.snapshot.transfers.first { $0.id == id }?.state == .failed })
        #expect(delegate.snapshot.transfers.first { $0.id == id }?.errorCode == .deviceNotFound)
    }
}
