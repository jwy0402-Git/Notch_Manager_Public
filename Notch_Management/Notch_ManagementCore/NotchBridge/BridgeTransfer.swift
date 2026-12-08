import Foundation

// MARK: - 파일 이름 정리 (경로 조작 방어)

nonisolated enum BridgeFileName {
    /// 상대가 보낸 `fileName`을 그대로 쓰지 않는다 — 경로 구분자·`..`·제어 문자를 지우고 255바이트로 자른다.
    static func sanitize(_ raw: String) -> String {
        var name = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:")).last ?? ""
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }    // 숨김 파일·`..` 방지
        if name.isEmpty { return "file" }
        return truncate(name, maxBytes: 255)
    }

    /// 확장자를 지키면서 UTF-8 바이트 기준으로 자른다.
    private static func truncate(_ name: String, maxBytes: Int) -> String {
        guard name.utf8.count > maxBytes else { return name }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        var base = (name as NSString).deletingPathExtension
        while (base + suffix).utf8.count > maxBytes, !base.isEmpty { base.removeLast() }
        return base.isEmpty ? String(name.prefix(64)) : base + suffix
    }
}

// MARK: - 전송 상태 머신 (계약 §6)

nonisolated enum BridgeTransferState: String, Codable, Sendable {
    case ready = "READY"
    case queued = "QUEUED"
    case waitingForDevice = "WAITING_FOR_DEVICE"
    case waitingForApproval = "WAITING_FOR_APPROVAL"
    case transferring = "TRANSFERRING"
    case verifying = "VERIFYING"
    case completed = "COMPLETED"
    case failed = "FAILED"
    case cancelled = "CANCELLED"

    var isTerminal: Bool { self == .completed || self == .cancelled }
    var isActive: Bool { !isTerminal && self != .failed && self != .ready }

    /// 허용 전이. 앞으로만 가고, 어느 단계에서든 실패·취소할 수 있으며, 실패만 다시 줄을 설 수 있다.
    func canTransition(to next: BridgeTransferState) -> Bool {
        if isTerminal { return false }
        switch next {
        case .failed, .cancelled:
            return self != .failed || next == .cancelled
        case .queued:
            return self == .ready || self == .failed
        case .ready, .completed:
            return next == .completed && self == .verifying
        default:
            guard let from = Self.order.firstIndex(of: self),
                  let to = Self.order.firstIndex(of: next) else { return false }
            return to > from
        }
    }

    private static let order: [BridgeTransferState] = [
        .ready, .queued, .waitingForDevice, .waitingForApproval, .transferring, .verifying,
    ]
}

nonisolated enum BridgeTransferDirection: String, Codable, Sendable {
    case outgoing, incoming
}

nonisolated struct BridgeTransferFile: Codable, Equatable, Sendable {
    var fileName: String
    var size: Int64
    var sha256: String?
    /// 송신: 원본 경로 / 수신: 확정된 위치(완료 후). 받은 폴더 안의 파일은 nil — 위치는 `BridgeTransferFolder.path` + 상대 경로.
    /// (Smart Archive가 받은 파일 경로마다 수신함 레코드를 만들므로, 폴더 안 파일이 낱개로 분류·이동되지 않게 비워 둔다.)
    var path: String?
    var mimeType: String
    /// 폴더 안의 파일이면 루트 이름을 포함한 NFC 상대 경로(v0.1.3 B4). 이전 기록·낱개 파일은 nil.
    var relativePath: String? = nil
}

/// 전송 기록의 폴더 하나(v0.1.3 B4) — 화면에서 폴더를 한 항목으로 묶어 보인다. 파일 자체는 `files`에 파일 단위로 남는다.
nonisolated struct BridgeTransferFolder: Codable, Equatable, Sendable {
    /// 루트 이름(보내는 쪽 폴더 이름 — 여럿을 함께 보낼 때 겹치면 `이름 (1)`).
    var name: String
    /// 송신: 원본 폴더 위치 / 수신: 확정된 폴더 위치(완료 후, `이름 (1)`일 수 있다).
    var path: String?
    /// 송신 쪽은 펼치기 전 nil(대기 중).
    var fileCount: Int?
    var totalBytes: Int64?
    /// false = 상대가 폴더 구조를 지원하지 않아(또는 이름이 규칙에 맞지 않아) "구조 없이 파일만" 보냈다. nil = 아직 정하지 않음.
    var structureKept: Bool?
    /// 송신: 건너뛴 링크·별칭·특수 파일 / 읽을 수 없는 항목 / 계약 경로 규칙에 맞지 않는 이름.
    var skipped: Int? = nil
    var unreadable: Int? = nil
    var invalidNames: Int? = nil
    /// 송신: 안에 보낼 것이 없는 폴더(루트 기준 상대 경로) — 다시 시도 때도 같은 manifest를 만든다.
    var emptyDirectories: [String]? = nil

    var omittedCount: Int { (skipped ?? 0) + (unreadable ?? 0) + (invalidNames ?? 0) }
    var displayName: String { path.map { ($0 as NSString).lastPathComponent } ?? name }
    var summary: String { BridgeFolderText.summary(name: displayName, fileCount: fileCount, totalBytes: totalBytes) }
}

/// 전송 한 건(세션 하나). 파일 관리 데이터(File Tray 폴더)와 중복되지 않도록 전송 상태와 결과 경로만 둔다.
nonisolated struct BridgeTransferRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let direction: BridgeTransferDirection
    var peerFingerprint: String
    var peerAlias: String
    var files: [BridgeTransferFile]
    private(set) var state: BridgeTransferState
    private(set) var errorCode: BridgeErrorCode?
    private(set) var retryCount: Int
    var bytesTransferred: Int64
    /// 실제로 쓴 경로 — "local" | "remote-direct" | "remote-relay" | "remote"(v0.1.3) | "local-pull"(Windows가 가져감, v0.1.3 B2) | "usb-pull"(케이블로 가져감, v0.1.3 B13). 이전 기록에는 없다(nil).
    var route: String?
    /// 폴더(v0.1.3 B4). 이전 기록에는 없다(nil).
    var folders: [BridgeTransferFolder]? = nil
    /// 오류 코드만으로 설명되지 않는 안내(예: 파일 10,000개 초과). 이전 기록에는 없다.
    var notice: String? = nil
    let createdAt: Date
    private(set) var updatedAt: Date

    init(id: UUID = UUID(), direction: BridgeTransferDirection, peerFingerprint: String, peerAlias: String,
         files: [BridgeTransferFile], now: Date = Date()) {
        self.id = id
        self.direction = direction
        self.peerFingerprint = peerFingerprint
        self.peerAlias = peerAlias
        self.files = files
        self.state = .ready
        self.errorCode = nil
        self.retryCount = 0
        self.bytesTransferred = 0
        self.createdAt = now
        self.updatedAt = now
    }

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    var progress: Double { totalBytes > 0 ? min(Double(bytesTransferred) / Double(totalBytes), 1) : 0 }

    /// 허용되지 않은 전이는 무시하고 false를 돌려준다 — 중복 완료 이벤트가 상태를 두 번 바꾸지 않게.
    @discardableResult
    mutating func transition(to next: BridgeTransferState, error: BridgeErrorCode? = nil, now: Date = Date()) -> Bool {
        guard state.canTransition(to: next) else { return false }
        if next == .queued && state == .failed { retryCount += 1; bytesTransferred = 0 }
        state = next
        errorCode = next == .failed || next == .cancelled ? (error ?? (next == .cancelled ? .transferCancelled : .transferInterrupted)) : nil
        updatedAt = now
        return true
    }

    /// 폴더 묶음 표시 — 폴더가 없으면 nil. "폴더 Project_Package · 파일 148개 · 2.3 GB", 여럿이면 "폴더 2개 · 파일 N개".
    var folderTitle: String? {
        guard let folders, !folders.isEmpty else { return nil }
        let loose = files.filter { $0.relativePath == nil }.count
        if folders.count == 1, loose == 0 { return folders[0].summary }
        let suffix = loose > 0 ? " + 파일 \(loose)개" : ""
        return folders.count == 1 ? folders[0].summary + suffix : "폴더 \(folders.count)개 · 파일 \(files.count - loose)개" + suffix
    }

    /// 폴더 전송의 숨기지 않을 안내 — 구조 없이 보냄, 건너뛴 항목. 없으면 nil.
    var folderNote: String? {
        guard let folders, !folders.isEmpty else { return nil }
        var parts: [String] = []
        if folders.contains(where: { $0.structureKept == false }) { parts.append("구조 없이 파일만") }
        let skipped = folders.reduce(0) { $0 + ($1.skipped ?? 0) }
        let unreadable = folders.reduce(0) { $0 + ($1.unreadable ?? 0) }
        let invalid = folders.reduce(0) { $0 + ($1.invalidNames ?? 0) }
        if skipped > 0 { parts.append("링크·별칭 \(skipped)개 건너뜀") }
        if unreadable > 0 { parts.append("읽을 수 없는 항목 \(unreadable)개") }
        if invalid > 0 { parts.append("지원하지 않는 이름 \(invalid)개 건너뜀") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 앱 재시작 복원: 끝나지 않은 전송은 중단으로 본다.
    mutating func markInterruptedIfUnfinished(now: Date = Date()) {
        if state.isActive { transition(to: .failed, error: .transferInterrupted, now: now) }
    }
}

// MARK: - 전송 기록 저장소

nonisolated final class BridgeTransferHistory: @unchecked Sendable {
    private let fileURL: URL
    private let limit: Int
    private let lock = NSLock()
    private var records: [BridgeTransferRecord] = []

    init(fileURL: URL, limit: Int = 200) {
        self.fileURL = fileURL
        self.limit = limit
        load()
    }

    var all: [BridgeTransferRecord] {
        lock.lock(); defer { lock.unlock() }
        return records
    }

    func record(id: UUID) -> BridgeTransferRecord? {
        lock.lock(); defer { lock.unlock() }
        return records.first { $0.id == id }
    }

    /// `persist: false` — 진행률만 바뀐 갱신은 파일에 쓰지 않는다(파일 10,000개 기록을 진행 틱마다 다시 쓰지 않게).
    /// 다음 상태 전이(persist)가 최신 값을 함께 쓴다. 앱이 그 사이에 끝나도 끝나지 않은 전송은 어차피 중단으로 복원된다.
    func upsert(_ record: BridgeTransferRecord, persist: Bool = true) {
        lock.lock()
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.insert(record, at: 0)
            if records.count > limit { records.removeLast(records.count - limit) }
        }
        let snapshot = records
        lock.unlock()
        if persist { save(snapshot) }
    }

    /// 끝났거나 실패한 기록 하나만 지운다 — 진행 중인 전송은 지우지 않는다.
    @discardableResult
    func dismiss(id: UUID) -> Bool {
        lock.lock()
        guard let index = records.firstIndex(where: { $0.id == id }),
              records[index].state.isTerminal || records[index].state == .failed else {
            lock.unlock()
            return false
        }
        records.remove(at: index)
        let snapshot = records
        lock.unlock()
        save(snapshot)
        return true
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              var decoded = try? BridgeJSON.decoder().decode([BridgeTransferRecord].self, from: data) else { return }
        for index in decoded.indices { decoded[index].markInterruptedIfUnfinished() }
        records = decoded
        save(decoded)
    }

    private func save(_ snapshot: [BridgeTransferRecord]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BridgeJSON.encoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[NotchBridge] history save failed: %@", error.localizedDescription)
        }
    }
}

// MARK: - 신뢰 기기

nonisolated struct BridgeTrustedDevice: Codable, Equatable, Identifiable, Sendable {
    var fingerprint: String
    var alias: String
    var deviceModel: String?
    var deviceType: BridgeDeviceType?
    var lastAddress: String?
    var lastPort: Int?
    var trustedAt: Date
    // v0.1.3 — 모두 선택 필드(이전 파일·Galaxy 항목이 그대로 읽힌다).
    /// "macos" | "windows" | "android" — 원격 등록(페어링) 때 상대가 알린 값.
    var platform: String? = nil
    /// 원격(Native Remote Connectivity) 페어링 키가 키체인에 있다.
    var remoteEnrolled: Bool? = nil
    /// 신뢰 해제 시각. 있으면 이 지문의 연결은 승인 창 없이 거부된다(다시 신뢰하면 지워진다).
    var revokedAt: Date? = nil
    /// 작업 공간 허용(v0.1.4 B1) — 이 기기가 이 Mac의 확장 화면·제어·파일 선반을 쓸 수 있다. 신뢰와 별개로 사용자가 켠다.
    var workspace: Bool? = nil
    var id: String { fingerprint.uppercased() }
    var allowsWorkspace: Bool { workspace == true && revokedAt == nil }
    var isRevoked: Bool { revokedAt != nil }
    var isRemoteEnrolled: Bool { remoteEnrolled == true && revokedAt == nil }
}

/// 신뢰는 지문(인증서 SHA-256)으로만 판단한다 — 이름·IP로 신뢰하지 않는다.
/// 해제는 항목을 지우지 않고 `revokedAt`을 남긴다(지시서 v0.1.3 §5.5 — 해제 후 새 연결은 인증 실패, 자동 재연결 차단).
nonisolated final class BridgeTrustStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var devices: [String: BridgeTrustedDevice] = [:]

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let list = try? BridgeJSON.decoder().decode([BridgeTrustedDevice].self, from: data) {
            devices = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        }
    }

    var all: [BridgeTrustedDevice] {
        lock.lock(); defer { lock.unlock() }
        return devices.values.sorted { $0.trustedAt > $1.trustedAt }
    }

    func isTrusted(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return devices[fingerprint.uppercased()].map { !$0.isRevoked } ?? false
    }

    func isRevoked(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return devices[fingerprint.uppercased()]?.isRevoked ?? false
    }

    func device(_ fingerprint: String) -> BridgeTrustedDevice? {
        lock.lock(); defer { lock.unlock() }
        return devices[fingerprint.uppercased()]
    }

    /// 신뢰(다시 신뢰하면 해제 표시가 지워진다). 기존 항목의 원격 등록 여부·플랫폼은 새 값이 없으면 이어받는다.
    func trust(_ device: BridgeTrustedDevice) {
        lock.lock()
        var next = device
        next.revokedAt = nil
        if let old = devices[device.id], !old.isRevoked {
            next.platform = next.platform ?? old.platform
            next.remoteEnrolled = next.remoteEnrolled ?? old.remoteEnrolled
            // 파일을 받으며 "신뢰"를 다시 눌러도 작업 공간 허용이 지워지지 않는다.
            next.workspace = next.workspace ?? old.workspace
        }
        devices[device.id] = next
        let snapshot = Array(devices.values)
        lock.unlock()
        save(snapshot)
    }

    /// 마지막 주소만 갱신한다 — IP가 바뀌어도 신뢰는 지문으로 유지된다.
    func updateAddress(fingerprint: String, address: String, port: Int) {
        lock.lock()
        guard var device = devices[fingerprint.uppercased()], !device.isRevoked else { lock.unlock(); return }
        device.lastAddress = address
        device.lastPort = port
        devices[device.id] = device
        let snapshot = Array(devices.values)
        lock.unlock()
        save(snapshot)
    }

    /// 신뢰 해제 = 폐기 표시(항목은 남긴다). 원격 등록도 끝난다.
    func untrust(_ fingerprint: String) {
        lock.lock()
        guard var device = devices[fingerprint.uppercased()] else { lock.unlock(); return }
        device.revokedAt = Date()
        device.remoteEnrolled = false
        // 해제하면 제어 권한도 끝난다 — 다시 신뢰해도 사용자가 다시 켜야 한다.
        device.workspace = nil
        devices[device.id] = device
        let snapshot = Array(devices.values)
        lock.unlock()
        save(snapshot)
    }

    /// 작업 공간 허용을 켜고 끈다(신뢰 중인 기기만).
    @discardableResult
    func setWorkspace(_ fingerprint: String, _ allowed: Bool) -> Bool {
        lock.lock()
        guard var device = devices[fingerprint.uppercased()], !device.isRevoked else { lock.unlock(); return false }
        device.workspace = allowed ? true : nil
        devices[device.id] = device
        let snapshot = Array(devices.values)
        lock.unlock()
        save(snapshot)
        return true
    }

    func allowsWorkspace(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return devices[fingerprint.uppercased()]?.allowsWorkspace ?? false
    }

    func setRemoteEnrolled(_ fingerprint: String, _ enrolled: Bool) {
        lock.lock()
        guard var device = devices[fingerprint.uppercased()] else { lock.unlock(); return }
        device.remoteEnrolled = enrolled
        devices[device.id] = device
        let snapshot = Array(devices.values)
        lock.unlock()
        save(snapshot)
    }

    private func save(_ snapshot: [BridgeTrustedDevice]) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BridgeJSON.encoder().encode(snapshot).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[NotchBridge] trust store save failed: %@", error.localizedDescription)
        }
    }
}
