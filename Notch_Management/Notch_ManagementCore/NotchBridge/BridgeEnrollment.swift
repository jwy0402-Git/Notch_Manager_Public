import Foundation
import Security

// MARK: - 개인용 Windows 설치의 사전 설정(Provisioning) · 자동 등록 중계
//
// - Mac이 1회용 등록 비밀 S(32바이트)와 이 Mac의 공개 신원(지문·이름·포트·LAN 힌트)을 담은 사전 설정을 만든다.
//   형식은 Rust `nb_remote::provision`(`notchbridge.provisioning/v1`)과 같다.
// - S는 키체인에만 두고, 빌드용 내보내기 파일(0600)은 설치 파일에 넣은 뒤 등록되면 지운다.
// - 등록 자체(SPAKE2·확인 코드·결정)는 helper(Rust `EnrollHost`)가 한다. 이 파일은 HTTPS로 받은 프레임을 helper로 넘기고
//   helper가 낸 프레임을 Windows의 다음 폴링 응답으로 돌려준다.
// - 서버 접근 키·페어링 키·Mac 개인키는 사전 설정에 넣지 않는다.

nonisolated enum BridgeEnrollmentConstants {
    static let path = "/api/notchbridge/v1/enroll"
    static let schema = "notchbridge.provisioning/v1"
    /// 기본 유효기간 72시간 — Mac 승인 필수 · 1회 사용 · Mac 시계가 판정 기준.
    static let defaultLifetime: TimeInterval = 72 * 3600
    static let protocolVersion = 1
    static let secretAccountPrefix = "notchbridge.provision."
}

/// helper에 넘기는 사전 설정 한 건(비밀 포함 — 로그에 쓰지 않는다).
nonisolated struct BridgeHostProvision: Equatable, Sendable {
    var id: String
    var secret: String
    var expiresAt: Int
    var usedBy: String?
    var rejected: Bool
}

/// 비밀을 뺀 기록(파일에 저장).
nonisolated struct BridgeProvisioningRecord: Codable, Equatable, Sendable {
    var id: String
    var createdAt: Int
    var expiresAt: Int
    var targetAlias: String
    var remoteURL: String?
    var usedBy: String?
    var usedAt: Int?
    var rejected: Bool

    func isExpired(at now: Date) -> Bool { Int(now.timeIntervalSince1970) >= expiresAt }
    func isActive(at now: Date) -> Bool { !rejected && !isExpired(at: now) }
}

nonisolated struct BridgeProvisioningTarget: Equatable, Sendable {
    var alias: String
    var fingerprint: String
    var port: Int
    var lanHosts: [String]
}

nonisolated enum BridgeProvisioningError: Error, Equatable {
    case invalidTarget
    case randomFailed
    case storeFailed(String)
}

nonisolated enum BridgeProvisioning {
    /// Windows 설치 파일에 넣는 JSON(키 순서 고정). 비밀 S가 들어 있다.
    static func json(record: BridgeProvisioningRecord, target: BridgeProvisioningTarget, remote: BridgeRemoteServer?, secret: String) -> Data {
        var object: [String: Any] = [
            "schema": BridgeEnrollmentConstants.schema,
            "config_version": 1,
            "created_at": record.createdAt,
            "expires_at": record.expiresAt,
            "target": [
                "device_id": target.fingerprint,
                "alias": target.alias,
                "fingerprint": target.fingerprint,
                "port": target.port,
                "lan_hosts": target.lanHosts,
                "protocol": BridgeEnrollmentConstants.protocolVersion,
            ] as [String: Any],
            "enrollment": ["id": record.id, "secret": secret],
            "policy": "single-target",
        ]
        if let remote {
            var r: [String: Any] = ["url": remote.url]
            if let pin = remote.certSHA256, !pin.isEmpty { r["cert_sha256"] = pin }
            object["remote"] = r
        } else {
            object["remote"] = NSNull()
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])) ?? Data()
    }

    static func randomBytes(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    /// 사전 설정에 넣을 LAN 힌트: `<로컬 호스트 이름>.local` + 사설 IPv4. 신뢰에는 쓰지 않는다.
    static func lanHints(localHostName: String?) -> [String] {
        var hints: [String] = []
        if let name = localHostName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            hints.append(name.hasSuffix(".local") ? name : name + ".local")
        }
        hints.append(contentsOf: privateIPv4Addresses())
        return Array(hints.prefix(16))
    }

    static func privateIPv4Addresses() -> [String] {
        var out: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return out }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if BridgeAddress.isPrivateLAN(text), !out.contains(text) { out.append(text) }
        }
        return out
    }
}

/// 사전 설정 기록(파일)·비밀(키체인)·빌드용 내보내기 파일 관리. 스레드 안전.
nonisolated final class BridgeProvisioningStore: @unchecked Sendable {
    private let directory: URL
    private let secrets: BridgeSecretStoring
    private let lock = NSLock()

    /// `directory` = NotchBridge 데이터 폴더. 기록은 `provisioning-records.json`, 내보내기는 `Provisioning/<id>.json`.
    init(directory: URL, secrets: BridgeSecretStoring) {
        self.directory = directory
        self.secrets = secrets
    }

    var exportDirectory: URL { directory.appendingPathComponent("Provisioning", isDirectory: true) }
    private var recordsURL: URL { directory.appendingPathComponent("provisioning-records.json") }

    func records() -> [BridgeProvisioningRecord] {
        lock.lock(); defer { lock.unlock() }
        return load()
    }

    /// 새 사전 설정을 만들고 빌드용 파일을 쓴다. 기존 대기 건은 그대로 둔다.
    func create(target: BridgeProvisioningTarget, remote: BridgeRemoteServer?, now: Date = Date(),
                lifetime: TimeInterval = BridgeEnrollmentConstants.defaultLifetime) throws -> (BridgeProvisioningRecord, URL) {
        guard BridgeFingerprint.normalized(target.fingerprint) != nil, !target.alias.isEmpty, target.port > 0 else {
            throw BridgeProvisioningError.invalidTarget
        }
        guard let idBytes = BridgeProvisioning.randomBytes(16), let secretBytes = BridgeProvisioning.randomBytes(32) else {
            throw BridgeProvisioningError.randomFailed
        }
        let id = idBytes.map { String(format: "%02x", $0) }.joined()
        let secret = secretBytes.base64EncodedString()
        let created = Int(now.timeIntervalSince1970)
        // 원격은 서버 주소·고정값만 넣는다(접근 키 제외).
        let publicRemote = remote.map { BridgeRemoteServer(url: $0.url, accessKey: nil, certSHA256: $0.certSHA256) }
        let record = BridgeProvisioningRecord(id: id, createdAt: created, expiresAt: created + Int(lifetime), targetAlias: target.alias,
                                              remoteURL: publicRemote?.url, usedBy: nil, usedAt: nil, rejected: false)
        do {
            try secrets.setSecret(secret, for: BridgeEnrollmentConstants.secretAccountPrefix + id)
        } catch {
            throw BridgeProvisioningError.storeFailed("키체인")
        }
        let target = BridgeProvisioningTarget(alias: target.alias, fingerprint: BridgeFingerprint.normalized(target.fingerprint)!,
                                              port: target.port, lanHosts: target.lanHosts)
        let data = BridgeProvisioning.json(record: record, target: target, remote: publicRemote, secret: secret)
        let url = exportDirectory.appendingPathComponent("\(id).json")
        do {
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            try? secrets.setSecret("", for: BridgeEnrollmentConstants.secretAccountPrefix + id)
            throw BridgeProvisioningError.storeFailed("내보내기 파일")
        }
        lock.lock(); defer { lock.unlock() }
        var all = load()
        all.append(record)
        save(all)
        return (record, url)
    }

    /// helper에 넘길 목록(만료·거부·비밀 없는 건 제외).
    func hostProvisions(now: Date = Date()) -> [BridgeHostProvision] {
        records().filter { $0.isActive(at: now) }.compactMap { r in
            guard let secret = secrets.secret(for: BridgeEnrollmentConstants.secretAccountPrefix + r.id), !secret.isEmpty else { return nil }
            return BridgeHostProvision(id: r.id, secret: secret, expiresAt: r.expiresAt, usedBy: r.usedBy, rejected: r.rejected)
        }
    }

    /// 등록 완료 — 사용한 Windows 지문을 기록하고 빌드용 파일을 지운다(같은 PC의 재시도를 위해 만료까지 비밀은 둔다).
    func markUsed(id: String, by fingerprint: String, now: Date = Date()) {
        update(id) { $0.usedBy = fingerprint.uppercased(); $0.usedAt = Int(now.timeIntervalSince1970) }
        removeExport(id)
    }

    /// Mac 사용자가 거부 — 그 사전 설정은 무효.
    func markRejected(id: String) {
        update(id) { $0.rejected = true }
        invalidate(id)
    }

    /// 사용자가 취소.
    func withdraw(id: String) {
        lock.lock()
        var all = load()
        all.removeAll { $0.id == id }
        save(all)
        lock.unlock()
        invalidate(id)
    }

    /// 만료된 건의 비밀·파일·기록을 정리한다.
    func purgeExpired(now: Date = Date()) {
        lock.lock()
        var all = load()
        let expired = all.filter { $0.isExpired(at: now) || $0.rejected }
        all.removeAll { $0.isExpired(at: now) || $0.rejected }
        save(all)
        lock.unlock()
        expired.forEach { invalidate($0.id) }
    }

    private func invalidate(_ id: String) {
        // 키체인 항목은 지우지 않는다(서명 ACL) — 빈 값으로 덮어 "없음"으로 본다.
        try? secrets.setSecret("", for: BridgeEnrollmentConstants.secretAccountPrefix + id)
        removeExport(id)
    }

    private func removeExport(_ id: String) {
        try? FileManager.default.removeItem(at: exportDirectory.appendingPathComponent("\(id).json"))
    }

    private func update(_ id: String, _ change: (inout BridgeProvisioningRecord) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var all = load()
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[i])
        save(all)
    }

    private func load() -> [BridgeProvisioningRecord] {
        guard let data = try? Data(contentsOf: recordsURL) else { return [] }
        return (try? BridgeJSON.decoder().decode([BridgeProvisioningRecord].self, from: data)) ?? []
    }

    private func save(_ records: [BridgeProvisioningRecord]) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? BridgeJSON.encoder().encode(records) else { return }
        try? data.write(to: recordsURL, options: [.atomic])
    }
}

// MARK: - HTTPS 등록 프레임 중계

nonisolated enum BridgeEnrollmentReply: Equatable, Sendable {
    case frames([String], error: String?)
    /// 대기 중인 사전 설정이 아님(또는 기능 꺼짐) → 404.
    case notFound
    /// helper가 없음 → 503.
    case unavailable
    /// 세션이 다른 클라이언트 인증서에 묶여 있음 → 403.
    case forbidden
    case rateLimited
    case badRequest
}

nonisolated protocol BridgeEnrollmentRelaying: AnyObject, Sendable {
    func exchange(id: String, session: String, clientFingerprint: String, frames: [String], now: Date) -> BridgeEnrollmentReply
}

/// HTTPS ↔ helper 중계. helper 명령은 `send`로 보내고, helper 이벤트는 `helperEvent`로 넣는다.
nonisolated final class BridgeEnrollmentBroker: BridgeEnrollmentRelaying, @unchecked Sendable {
    private struct Queue {
        var fingerprint: String
        var frames: [String] = []
        var error: String?
        var touched: Date
    }

    static let maxFrames = 8
    static let maxFrameBytes = 16 * 1024
    static let newSessionsPerMinute = 6
    static let sessionTTL: TimeInterval = 20 * 60

    private let lock = NSLock()
    private var accepting: Set<String> = []
    private var helperReady = false
    private var queues: [String: Queue] = [:]
    private var starts: [String: [Date]] = [:]
    private let send: @Sendable (BridgeRemoteCommand) -> Void

    init(send: @escaping @Sendable (BridgeRemoteCommand) -> Void) {
        self.send = send
    }

    /// 받을 등록 ID(대기 중·만료 전)와 helper 준비 여부.
    func update(accepting ids: Set<String>, helperReady: Bool) {
        lock.lock(); defer { lock.unlock() }
        accepting = Set(ids.map { $0.lowercased() })
        self.helperReady = helperReady
    }

    var isAcceptingAny: Bool {
        lock.lock(); defer { lock.unlock() }
        return !accepting.isEmpty
    }

    func exchange(id: String, session: String, clientFingerprint: String, frames: [String], now: Date = Date()) -> BridgeEnrollmentReply {
        let id = id.lowercased()
        guard Self.isHex(session, length: 32), Self.isHex(id, length: 32), frames.count <= Self.maxFrames,
              frames.allSatisfy({ $0.utf8.count <= Self.maxFrameBytes }) else { return .badRequest }
        let fp = clientFingerprint.uppercased()
        lock.lock()
        defer { lock.unlock() }
        guard accepting.contains(id) else { return .notFound }
        guard helperReady else { return .unavailable }
        queues = queues.filter { now.timeIntervalSince($0.value.touched) < Self.sessionTTL }
        if let existing = queues[session] {
            guard existing.fingerprint == fp else { return .forbidden }
        } else {
            var recent = (starts[fp] ?? []).filter { now.timeIntervalSince($0) < 60 }
            guard recent.count < Self.newSessionsPerMinute else { return .rateLimited }
            recent.append(now)
            starts[fp] = recent
            queues[session] = Queue(fingerprint: fp, touched: now)
        }
        if !frames.isEmpty {
            send(.enrollFrames(session: session, id: id, peerFingerprint: fp, frames: frames))
        }
        var q = queues[session]!
        let out = q.frames
        let error = q.error
        q.frames = []
        q.touched = now
        queues[session] = q
        return .frames(out, error: error)
    }

    /// helper 이벤트 중 LAN 세션 것(프레임·실패)을 큐에 넣는다. 다른 이벤트는 무시.
    func helperEvent(_ event: BridgeRemoteEvent) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .enrollFrames(let session, let frames):
            guard var q = queues[session] else { return }
            q.frames.append(contentsOf: frames)
            queues[session] = q
        case .enrollFailed(_, let session, let reason):
            guard var q = queues[session] else { return }
            q.error = reason
            queues[session] = q
        default:
            break
        }
    }

    private static func isHex(_ s: String, length: Int) -> Bool {
        s.utf8.count == length && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) || ($0 >= 65 && $0 <= 70) }
    }
}

nonisolated struct BridgeEnrollRequestBody: Decodable {
    var id: String
    var session: String
    var frames: [String]
}

nonisolated struct BridgeEnrollReplyBody: Encodable {
    var frames: [String]
    var error: String?
}
