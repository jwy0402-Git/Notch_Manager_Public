import CryptoKit
import Foundation

// MARK: - 텍스트 메시지(v0.1.3 B11) — 신뢰한 기기 사이에서 글(보고서·로그·코드)을 원문 그대로 주고받는다
//
// 계약: docs/release/v0.1.3_B11/MESSAGE_PROTOCOL_CONTRACT.md, 공통 벡터 NotchBridge_Shared/contracts/message_vectors.json
// (Rust `nb-localsend/src/message.rs`, Kotlin `core/message`와 같은 규칙).
// - 파일 전송(prepare-upload)과 다른 경로다: POST /api/notchbridge/v1/messages(밀어 넣기),
//   GET …/messages/outbox + POST …/messages/ack(들어오는 연결이 막힌 PC가 가져가기). 같은 포트·같은 mTLS·같은 신뢰 기록.
// - 본문은 손대지 않는다(다듬기·줄바꿈 변환·유니코드 정규화 없음). 받는 쪽이 UTF-8 바이트 수와 SHA-256을 확인하고
//   저장한 뒤에만 확인 응답을 준다. 같은 id는 한 번만 저장하고, 같은 id에 다른 본문은 거부한다.
// - 본문은 로그에 쓰지 않는다. 클립보드를 건드리지 않는다. 기록은 파일 전송 기록과 따로 둔다(messages.json).

nonisolated enum BridgeMessageConstants {
    static let path = "/api/notchbridge/v1/messages"
    static let outboxPath = "/api/notchbridge/v1/messages/outbox"
    static let ackPath = "/api/notchbridge/v1/messages/ack"
    static let protocolVersion = 1
    /// 본문 상한(UTF-8 바이트). 넘으면 자르지 않고 거부한다 — 화면이 파일로 보내기를 권한다.
    static let maxTextBytes = 1 << 20
    static let titleLimit = 200
    static let keep = 500
    /// 가져가기를 기다리는 메시지는 이만큼 지나면 실패로 둔다.
    static let outboxLifetime: TimeInterval = 24 * 60 * 60

    static func sha256(_ body: String) -> String {
        SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func nowMillis(_ date: Date = Date()) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

nonisolated struct BridgeMessageDTO: Codable, Equatable, Sendable {
    var version: Int = BridgeMessageConstants.protocolVersion
    var id: String
    var body: String
    var bytes: Int
    var sha256: String
    var title: String?
    var createdAt: Int64
    var senderAlias: String = ""

    init(id: String, body: String, title: String? = nil, createdAt: Int64, senderAlias: String) {
        self.id = id
        self.body = body
        bytes = body.utf8.count
        sha256 = BridgeMessageConstants.sha256(body)
        self.title = title
        self.createdAt = createdAt
        self.senderAlias = senderAlias
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        id = try c.decode(String.self, forKey: .id)
        body = try c.decode(String.self, forKey: .body)
        bytes = try c.decode(Int.self, forKey: .bytes)
        sha256 = try c.decode(String.self, forKey: .sha256)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        senderAlias = try c.decodeIfPresent(String.self, forKey: .senderAlias) ?? ""
    }
}

nonisolated struct BridgeMessageAckDTO: Codable, Equatable, Sendable {
    var id: String
    var sha256: String
    var persisted: Bool
    var duplicate: Bool = false

    init(id: String, sha256: String, persisted: Bool, duplicate: Bool = false) {
        self.id = id; self.sha256 = sha256; self.persisted = persisted; self.duplicate = duplicate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sha256 = try c.decode(String.self, forKey: .sha256)
        persisted = try c.decodeIfPresent(Bool.self, forKey: .persisted) ?? false
        duplicate = try c.decodeIfPresent(Bool.self, forKey: .duplicate) ?? false
    }
}

nonisolated struct BridgeMessageOutboxDTO: Codable, Equatable, Sendable {
    var messages: [BridgeMessageDTO]
}

nonisolated enum BridgeMessageDirection: String, Codable, Sendable {
    case outgoing, incoming
}

/// 보낸 메시지의 상태. 받은 메시지는 저장된 뒤에만 기록되므로 항상 `received`다.
nonisolated enum BridgeMessageState: String, Codable, Sendable {
    /// 상대가 가져가기를 기다린다(들어오는 연결이 막힌 PC).
    case queued = "QUEUED"
    case connecting = "CONNECTING"
    case sending = "SENDING"
    /// 상대가 저장하고 확인 응답을 보냈다.
    case receivedAndPersisted = "RECEIVED_AND_PERSISTED"
    case failed = "FAILED"
    case cancelled = "CANCELLED"
    /// 보냈지만 확인 응답을 받지 못했다 — 도착했는지 모른다. 같은 id로 다시 보내면 중복 없이 확인된다.
    case unknownDelivery = "UNKNOWN_DELIVERY"
    case received = "RECEIVED"

    var isActive: Bool { self == .queued || self == .connecting || self == .sending }
    var isInFlight: Bool { self == .connecting || self == .sending }
}

nonisolated struct BridgeMessageRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var direction: BridgeMessageDirection
    var peerFingerprint: String
    var peerAlias: String
    var title: String?
    var body: String
    var bytes: Int
    var sha256: String
    /// 보낸 쪽이 쓴 시각(ms).
    var createdAt: Int64
    var sentAt: Int64?
    /// 보낸 메시지: 상대의 확인 응답 시각. 받은 메시지: 저장한 시각.
    var ackedAt: Int64?
    /// 실제로 쓴 경로("local" · "remote-*" · "usb" · "local-pull" …).
    var route: String?
    var state: BridgeMessageState
    var retryCount: Int = 0
    var error: String?

    var created: Date { Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000) }
    /// 목록에 보일 날짜: 받은 것은 저장한 시각, 보낸 것은 쓴 시각.
    var listedAt: Date { Date(timeIntervalSince1970: TimeInterval(direction == .incoming ? (ackedAt ?? createdAt) : createdAt) / 1000) }

    func dto(senderAlias: String) -> BridgeMessageDTO {
        var dto = BridgeMessageDTO(id: id, body: body, title: title, createdAt: createdAt, senderAlias: senderAlias)
        dto.bytes = bytes
        dto.sha256 = sha256
        return dto
    }

    /// 목록의 한 줄 미리보기 — 첫 번째 비어 있지 않은 줄(본문은 그대로 둔다).
    var preview: String {
        let line = body.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return String((line ?? Substring(body)).trimmingCharacters(in: .whitespaces).prefix(120))
    }
}

nonisolated enum BridgeMessageRejection: Error, Equatable, Sendable {
    case invalidID, empty, tooLarge, sizeMismatch, checksumMismatch, conflict, storage

    var status: Int {
        switch self {
        case .invalidID, .empty, .sizeMismatch: return 400
        case .tooLarge: return 413
        case .checksumMismatch: return 422
        case .conflict: return 409
        case .storage: return 507
        }
    }

    var message: String {
        switch self {
        case .invalidID: return "Invalid message id"
        case .empty: return "Empty message"
        case .tooLarge: return "Message too large"
        case .sizeMismatch: return "Size mismatch"
        case .checksumMismatch: return "Checksum mismatch"
        case .conflict: return "Message id conflict"
        case .storage: return "Could not store message"
        }
    }
}

nonisolated enum BridgeMessageRules {
    /// 받은 요청의 본문 검사 — 바이트 수·해시·상한. 본문 내용은 바꾸지 않는다.
    static func validate(_ dto: BridgeMessageDTO) -> BridgeMessageRejection? {
        let idOK = !dto.id.isEmpty && dto.id.utf8.count <= 64 && dto.id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" }
        guard idOK else { return .invalidID }
        let count = dto.body.utf8.count
        if count > BridgeMessageConstants.maxTextBytes { return .tooLarge }
        if count == 0 { return .empty }
        if count != dto.bytes { return .sizeMismatch }
        if BridgeMessageConstants.sha256(dto.body).caseInsensitiveCompare(dto.sha256) != .orderedSame { return .checksumMismatch }
        return nil
    }

    /// 보내기 전 검사(화면용): 비었거나 상한을 넘으면 보내지 않는다 — 자르지 않는다.
    static func sendProblem(_ body: String) -> BridgeMessageRejection? {
        let count = body.utf8.count
        if count == 0 { return .empty }
        return count > BridgeMessageConstants.maxTextBytes ? .tooLarge : nil
    }
}

// MARK: - 기록

nonisolated enum BridgeMessageStored: Equatable, Sendable {
    case new, duplicate, conflict
}

/// 최근 500건을 JSON 파일에 둔다(파일 전송 기록과 따로). 원자적으로 쓴다.
nonisolated final class BridgeMessageStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var records: [BridgeMessageRecord] = []

    init(fileURL: URL) {
        self.fileURL = fileURL
        guard let data = try? Data(contentsOf: fileURL), var decoded = try? BridgeJSON.decoder().decode([BridgeMessageRecord].self, from: data) else { return }
        var changed = false
        for index in decoded.indices where decoded[index].state.isInFlight {
            // 보내던 중에 앱이 끝났다 — 도착했는지 모른다.
            decoded[index].state = .unknownDelivery
            decoded[index].error = "INTERRUPTED"
            changed = true
        }
        records = decoded
        if changed { try? save(decoded) }
    }

    var all: [BridgeMessageRecord] {
        lock.lock(); defer { lock.unlock() }
        return records
    }

    func record(id: String) -> BridgeMessageRecord? {
        lock.lock(); defer { lock.unlock() }
        return records.first { $0.id == id }
    }

    /// 받은 메시지를 저장한다. 같은 id·같은 해시·같은 기기는 중복(다시 저장하지 않음), 그 밖의 같은 id는 충돌.
    /// 디스크에 쓰지 못하면 던진다 — 확인 응답을 보내면 안 된다.
    func storeIncoming(_ record: BridgeMessageRecord) throws -> BridgeMessageStored {
        lock.lock()
        if let existing = records.first(where: { $0.id == record.id }) {
            lock.unlock()
            let same = existing.direction == .incoming && existing.sha256.caseInsensitiveCompare(record.sha256) == .orderedSame
                && existing.peerFingerprint.caseInsensitiveCompare(record.peerFingerprint) == .orderedSame
            return same ? .duplicate : .conflict
        }
        records.insert(record, at: 0)
        Self.trim(&records)
        let snapshot = records
        lock.unlock()
        do {
            try save(snapshot)
        } catch {
            lock.lock(); records.removeAll { $0.id == record.id }; lock.unlock()
            throw error
        }
        return .new
    }

    func upsert(_ record: BridgeMessageRecord) {
        lock.lock()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
            Self.trim(&records)
        }
        let snapshot = records
        lock.unlock()
        saveLogged(snapshot)
    }

    @discardableResult
    func update(id: String, _ change: (inout BridgeMessageRecord) -> Void) -> BridgeMessageRecord? {
        lock.lock()
        guard let index = records.firstIndex(where: { $0.id == id }) else { lock.unlock(); return nil }
        change(&records[index])
        let updated = records[index]
        let snapshot = records
        lock.unlock()
        saveLogged(snapshot)
        return updated
    }

    /// 기록을 지운다(보내는 중인 것은 지우지 않는다). 지운 id를 돌려준다.
    @discardableResult
    func remove(ids: Set<String>) -> [String] {
        lock.lock()
        let gone = records.filter { ids.contains($0.id) && !$0.state.isInFlight }.map(\.id)
        records.removeAll { gone.contains($0.id) }
        let snapshot = records
        lock.unlock()
        if !gone.isEmpty { saveLogged(snapshot) }
        return gone
    }

    /// 오래된 것부터 버린다 — 단, 아직 끝나지 않은 보내기는 남긴다.
    private static func trim(_ list: inout [BridgeMessageRecord]) {
        while list.count > BridgeMessageConstants.keep, let index = list.lastIndex(where: { !$0.state.isActive }) {
            list.remove(at: index)
        }
    }

    private func save(_ snapshot: [BridgeMessageRecord]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try BridgeJSON.encoder().encode(snapshot).write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func saveLogged(_ snapshot: [BridgeMessageRecord]) {
        do { try save(snapshot) } catch { NSLog("[NotchBridge] message store not saved: %@", error.localizedDescription) }
    }
}

// MARK: - 보내기·받기

/// 메시지 센터가 엔진에서 빌려 쓰는 것들(엔진의 잠금·상태를 직접 만지지 않는다).
nonisolated struct BridgeMessageEnvironment: Sendable {
    var localAlias: @Sendable () -> String
    var isTrusted: @Sendable (String) -> Bool
    var isRevoked: @Sendable (String) -> Bool
    var alias: @Sendable (String) -> String?
    /// 보낼 주소 후보(LAN → 원격 터널 → 마지막 주소).
    var endpoints: @Sendable (String) -> [BridgeRemoteEndpoint]
    /// 닿지 않을 때 실패 대신 대기 목록에 둘 기기인가(가져가기를 쓰는 Windows).
    var prefersOutbox: @Sendable (String) -> Bool
    var client: @Sendable () -> BridgeClient?
    var changed: @Sendable () -> Void
    var received: @Sendable (BridgeMessageRecord) -> Void
    /// 그 기기가 지금 USB 통로로 이어져 있는가(v0.1.3 B12) — 루프백으로 들어온 요청의 경로를 "usb"로 적는다.
    var isUSBLinked: @Sendable (String) -> Bool = { _ in false }
    /// 주소가 어느 길로 닿는가("usb" · "local") — 서비스의 설정과 같은 판정(시험은 정해진 답).
    var routeForHost: @Sendable (String) -> String = { BridgeRoute.route(forHost: $0) }
}

nonisolated enum BridgeMessageSendError: Error, Equatable, Sendable {
    case empty, tooLarge, untrusted, notRunning
}

nonisolated final class BridgeMessageCenter: @unchecked Sendable {
    let store: BridgeMessageStore
    private let environment: BridgeMessageEnvironment

    init(store: BridgeMessageStore, environment: BridgeMessageEnvironment) {
        self.store = store
        self.environment = environment
    }

    // MARK: 받기(서버)

    func handle(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer) -> BridgeHTTPResponse {
        guard let fingerprint = peer.fingerprint?.uppercased() else { return .status(403, message: "Client certificate required") }
        if environment.isRevoked(fingerprint) { return .status(403, message: "Device revoked") }
        guard environment.isTrusted(fingerprint) else { return .status(403, message: "Pairing required") }
        switch (request.method, request.path) {
        case ("POST", BridgeMessageConstants.path):
            guard let dto = try? BridgeJSON.decoder().decode(BridgeMessageDTO.self, from: body) else { return .status(400, message: "Invalid body") }
            switch accept(dto, from: fingerprint, route: route(of: peer, fingerprint: fingerprint)) {
            case .success(let ack): return .json(ack)
            case .failure(let rejection): return .status(rejection.status, message: rejection.message)
            }
        case ("GET", BridgeMessageConstants.outboxPath):
            return .json(BridgeMessageOutboxDTO(messages: outbox(for: fingerprint)))
        case ("POST", BridgeMessageConstants.ackPath):
            guard let ack = try? BridgeJSON.decoder().decode(BridgeMessageAckDTO.self, from: body) else { return .status(400, message: "Invalid body") }
            // 케이블로 가져가면 "usb-pull"로 적는다(v0.1.3 B13 수리, 이전에는 늘 "local-pull"). 그 밖의 길은 이전과 같다.
            let pulled = route(of: peer, fingerprint: fingerprint) == BridgeRoute.usb ? "usb-pull" : "local-pull"
            return acknowledge(ack, from: fingerprint, route: pulled) ? .status(200) : .status(404, message: "Unknown message")
        default:
            return .status(404)
        }
    }

    /// 요청이 들어온 길: 루프백은 USB 통로로 이어진 기기면 "usb", 아니면 원격 터널. 그 밖에는 주소의 인터페이스로("usb" · "local").
    private func route(of peer: BridgePeer, fingerprint: String) -> String {
        let loopback = peer.address == "127.0.0.1" || peer.address == "::1"
        return loopback ? (environment.isUSBLinked(fingerprint) ? BridgeRoute.usb : "remote") : environment.routeForHost(peer.address)
    }

    /// 받은 메시지 하나를 검사·저장한다. 저장에 성공했을 때만 확인 응답.
    func accept(_ dto: BridgeMessageDTO, from fingerprint: String, route: String?) -> Result<BridgeMessageAckDTO, BridgeMessageRejection> {
        if let rejection = BridgeMessageRules.validate(dto) { return .failure(rejection) }
        let alias = environment.alias(fingerprint).flatMap { $0.isEmpty ? nil : $0 } ?? dto.senderAlias
        let record = BridgeMessageRecord(id: dto.id, direction: .incoming, peerFingerprint: fingerprint.uppercased(), peerAlias: alias,
                                         title: dto.title.map { String($0.prefix(BridgeMessageConstants.titleLimit)) }, body: dto.body, bytes: dto.bytes,
                                         sha256: dto.sha256.lowercased(), createdAt: dto.createdAt, sentAt: nil,
                                         ackedAt: BridgeMessageConstants.nowMillis(), route: route, state: .received)
        do {
            switch try store.storeIncoming(record) {
            case .new:
                NSLog("[NotchBridge] message received: %d bytes from %@", record.bytes, BridgeFingerprint.shortCode(fingerprint))
                environment.received(record)
                environment.changed()
                return .success(BridgeMessageAckDTO(id: record.id, sha256: record.sha256, persisted: true))
            case .duplicate:
                return .success(BridgeMessageAckDTO(id: record.id, sha256: record.sha256, persisted: true, duplicate: true))
            case .conflict:
                return .failure(.conflict)
            }
        } catch {
            NSLog("[NotchBridge] message not stored: %@", error.localizedDescription)
            return .failure(.storage)
        }
    }

    /// 이 기기 앞으로 대기 중인 메시지(가져가기). 오래된 것은 실패로 바꾼다.
    private func outbox(for fingerprint: String) -> [BridgeMessageDTO] {
        let alias = environment.localAlias()
        let now = BridgeMessageConstants.nowMillis()
        var live: [BridgeMessageDTO] = []
        var expired = false
        for record in store.all where record.direction == .outgoing && record.state == .queued && record.peerFingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame {
            if Double(now - (record.sentAt ?? record.createdAt)) / 1000 < BridgeMessageConstants.outboxLifetime {
                live.append(record.dto(senderAlias: alias))
            } else {
                store.update(id: record.id) { $0.state = .failed; $0.error = BridgeErrorCode.deviceOffline.rawValue }
                expired = true
            }
        }
        if expired { environment.changed() }
        return live.sorted { $0.createdAt < $1.createdAt }
    }

    private func acknowledge(_ ack: BridgeMessageAckDTO, from fingerprint: String, route: String) -> Bool {
        guard ack.persisted, let record = store.record(id: ack.id), record.direction == .outgoing,
              record.peerFingerprint.caseInsensitiveCompare(fingerprint) == .orderedSame,
              record.sha256.caseInsensitiveCompare(ack.sha256) == .orderedSame else { return false }
        store.update(id: ack.id) {
            $0.state = .receivedAndPersisted
            $0.ackedAt = BridgeMessageConstants.nowMillis()
            $0.route = route
            $0.error = nil
        }
        environment.changed()
        return true
    }

    // MARK: 보내기

    /// 글을 보낸다. 본문은 그대로 보낸다(다듬지 않는다). 돌려주는 값은 메시지 id.
    @discardableResult
    func send(body: String, title: String? = nil, to fingerprint: String) -> Result<String, BridgeMessageSendError> {
        switch BridgeMessageRules.sendProblem(body) {
        case .empty: return .failure(.empty)
        case .tooLarge: return .failure(.tooLarge)
        default: break
        }
        guard environment.isTrusted(fingerprint), !environment.isRevoked(fingerprint) else { return .failure(.untrusted) }
        let id = UUID().uuidString.lowercased()
        let record = BridgeMessageRecord(id: id, direction: .outgoing, peerFingerprint: fingerprint.uppercased(),
                                         peerAlias: environment.alias(fingerprint) ?? "", title: title.map { String($0.prefix(BridgeMessageConstants.titleLimit)) },
                                         body: body, bytes: body.utf8.count, sha256: BridgeMessageConstants.sha256(body),
                                         createdAt: BridgeMessageConstants.nowMillis(), sentAt: nil, ackedAt: nil, route: nil, state: .connecting)
        store.upsert(record)
        environment.changed()
        Task.detached { [self] in await deliver(id) }
        return .success(id)
    }

    /// 실패했거나 도착을 모르는 메시지를 같은 id로 다시 보낸다(받는 쪽이 이미 받았으면 중복 없이 확인만 온다).
    @discardableResult
    func retry(id: String) -> Bool {
        guard let record = store.record(id: id), record.direction == .outgoing,
              [.failed, .unknownDelivery, .cancelled, .queued].contains(record.state) else { return false }
        store.update(id: id) { $0.state = .connecting; $0.retryCount += 1; $0.error = nil }
        environment.changed()
        Task.detached { [self] in await deliver(id) }
        return true
    }

    /// 가져가기를 기다리는 메시지를 취소한다.
    @discardableResult
    func cancel(id: String) -> Bool {
        let updated = store.update(id: id) { if $0.direction == .outgoing, $0.state == .queued { $0.state = .cancelled } }
        environment.changed()
        return updated?.state == .cancelled
    }

    @discardableResult
    func remove(ids: Set<String>) -> [String] {
        let removed = store.remove(ids: ids)
        if !removed.isEmpty { environment.changed() }
        return removed
    }

    private enum Outcome {
        case acked(route: String)
        case unknown(route: String)
        case failed(String)
        case offline
    }

    func deliver(_ id: String) async {
        guard let record = store.record(id: id) else { return }
        let outcome = await push(record)
        store.update(id: id) { record in
            record.sentAt = BridgeMessageConstants.nowMillis()
            switch outcome {
            case .acked(let route):
                record.state = .receivedAndPersisted
                record.ackedAt = BridgeMessageConstants.nowMillis()
                record.route = route
                record.error = nil
            case .unknown(let route):
                record.state = .unknownDelivery
                record.route = route
                record.error = "NO_ACK"
            case .failed(let code):
                record.state = .failed
                record.error = code
            case .offline:
                // 닿지 않는 상대가 가져가기를 쓰는 기기면 대기 목록에 둔다(상대가 확인하러 올 때 가져간다).
                if environment.prefersOutbox(record.peerFingerprint) {
                    record.state = .queued
                    record.error = nil
                } else {
                    record.state = .failed
                    record.error = BridgeErrorCode.deviceOffline.rawValue
                }
            }
        }
        if case .acked = outcome {
            NSLog("[NotchBridge] message delivered: %d bytes to %@", record.bytes, BridgeFingerprint.shortCode(record.peerFingerprint))
        }
        environment.changed()
    }

    private func push(_ record: BridgeMessageRecord) async -> Outcome {
        guard let client = environment.client() else { return .failed(BridgeErrorCode.deviceOffline.rawValue) }
        guard let body = try? BridgeJSON.encoder().encode(record.dto(senderAlias: environment.localAlias())) else { return .failed("ENCODING") }
        for endpoint in environment.endpoints(record.peerFingerprint) {
            let local = endpoint.route == "local" || endpoint.route == BridgeRoute.usb
            // 먼저 닿는지 확인한다 — 여기서 실패하면 요청이 나가지 않았다(도착 여부가 분명하다).
            guard (try? await client.info(host: endpoint.host, port: endpoint.port, fingerprint: record.peerFingerprint, timeout: local ? 3 : 20)) != nil else { continue }
            store.update(id: record.id) { $0.state = .sending }
            do {
                let reply = try await client.postExtension(host: endpoint.host, port: endpoint.port, fingerprint: record.peerFingerprint,
                                                           path: BridgeMessageConstants.path, body: body, timeout: local ? 15 : 60)
                switch reply.status {
                case 200:
                    if let ack = try? BridgeJSON.decoder().decode(BridgeMessageAckDTO.self, from: reply.body), ack.persisted, ack.id == record.id,
                       ack.sha256.caseInsensitiveCompare(record.sha256) == .orderedSame {
                        return .acked(route: endpoint.route)
                    }
                    return .unknown(route: endpoint.route)
                case 403: return .failed("UNTRUSTED_DEVICE")
                case 404: return .failed("MESSAGE_UNSUPPORTED")
                case 409: return .failed("MESSAGE_ID_CONFLICT")
                case 413: return .failed("MESSAGE_TOO_LARGE")
                case 422: return .failed("CHECKSUM_MISMATCH")
                case 507: return .failed("RECEIVER_STORAGE")
                default: return .failed("REJECTED")
                }
            } catch let error as BridgeError where error.code == .connectionRejected {
                // 클라이언트 인증서를 낸 연결의 HTTP 403은 URLSession이 오류(-1206)로 돌려준다 — 받는 쪽이 거부했다(저장하지 않음).
                return .failed("UNTRUSTED_DEVICE")
            } catch {
                // 닿는 것을 확인한 뒤의 실패 — 요청이 나갔을 수 있다.
                return .unknown(route: endpoint.route)
            }
        }
        return .offline
    }
}
