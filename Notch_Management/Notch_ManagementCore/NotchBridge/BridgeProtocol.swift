import Foundation

// MARK: - NotchBridge 프로토콜 모델
//
// LocalSend Protocol v2.2 송수신 부분집합. 필드 이름은 계약 문서(docs/notchbridge/NOTCHBRIDGE_PROTOCOL.md)와
// LocalSend 공식 앱이 보내는 JSON 그대로다 — 바꾸면 LocalSend 앱과의 호환이 깨진다.

nonisolated enum BridgeProtocol {
    /// 공식 LocalSend 앱 1.18.0이 보내는 버전(`packages/localsend_isolates/lib/constants.dart`).
    static let version = "2.2"
    static let defaultPort: UInt16 = 53317
    /// 53317이 사용 중이면 이 범위에서 빈 포트를 찾아 탐색 메시지에 알린다.
    static let fallbackPorts: ClosedRange<UInt16> = 53318...53327
    static let multicastGroup = "224.0.0.167"
    static let apiPrefix = "/api/localsend/v2"

    /// 수신기가 사용자 승인을 기다리는 최대 시간(초).
    static let approvalTimeout: TimeInterval = 60
    /// 송신기가 prepare-upload 응답을 기다리는 시간 — 수신기 승인 시간 + 여유.
    static let prepareUploadTimeout: TimeInterval = 70

    /// 메이저 버전이 2가 아니면 호환되지 않는다(1.x는 다른 경로·필드를 쓴다).
    static func isCompatible(version: String) -> Bool {
        version.split(separator: ".").first == "2"
    }
}

nonisolated enum BridgeDeviceType: String, Codable, Sendable {
    case mobile, desktop, web, headless, server

    /// 모르는 값은 공식 구현처럼 desktop으로 본다.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BridgeDeviceType(rawValue: raw) ?? .desktop
    }
}

/// UDP 탐색 메시지. `announce == true`이면 받은 쪽이 register로 응답한다.
nonisolated struct BridgeAnnouncement: Codable, Equatable, Sendable {
    var alias: String
    var version: String
    var deviceModel: String?
    var deviceType: BridgeDeviceType?
    var fingerprint: String
    var port: Int
    var `protocol`: String
    var download: Bool?
    var announce: Bool
}

/// `POST /register` 요청 본문, `prepare-upload`의 `info`.
nonisolated struct BridgeRegisterDTO: Codable, Equatable, Sendable {
    var alias: String
    var version: String
    var deviceModel: String?
    var deviceType: BridgeDeviceType?
    var fingerprint: String
    var port: Int
    var `protocol`: String
    var download: Bool?
}

/// `POST /register` 응답, `GET /info` 응답 — port·protocol이 없다.
nonisolated struct BridgeInfoDTO: Codable, Equatable, Sendable {
    var alias: String
    var version: String
    var deviceModel: String?
    var deviceType: BridgeDeviceType?
    var fingerprint: String
    var download: Bool?
}

nonisolated struct BridgeFileMetadata: Codable, Equatable, Sendable {
    var modified: String?
    var accessed: String?
}

nonisolated struct BridgeFileDTO: Codable, Equatable, Sendable {
    var id: String
    var fileName: String
    var size: Int64
    var fileType: String
    var sha256: String?
    var preview: String?
    var metadata: BridgeFileMetadata?
}

nonisolated struct BridgePrepareUploadRequest: Codable, Equatable, Sendable {
    var info: BridgeRegisterDTO
    var files: [String: BridgeFileDTO]
    /// NotchBridge 확장(v0.1.3 B4) — 기능 협상에서 폴더 구조를 지원한다고 답한 상대에게만 보낸다. nil이면 키를 쓰지 않는다
    /// (LocalSend 앱이 보는 본문은 이전과 같다).
    var nbFolder: BridgeFolderManifestDTO? = nil
}

nonisolated struct BridgePrepareUploadResponse: Codable, Equatable, Sendable {
    var sessionId: String
    var files: [String: String]
}

nonisolated struct BridgeErrorBody: Codable, Equatable, Sendable {
    var message: String
}

nonisolated enum BridgeJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder { JSONDecoder() }
}

// MARK: - 지문

nonisolated enum BridgeFingerprint {
    /// 대소문자를 무시하고 비교한다(LocalSend는 대문자 hex, 다른 구현은 소문자를 쓸 수 있다).
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame && lhs.count == 64
    }

    /// 대문자 hex 64자로 정규화(`:`·공백 무시). 형식이 아니면 nil.
    static func normalized(_ fingerprint: String) -> String? {
        let hex = fingerprint.filter { $0 != ":" && !$0.isWhitespace }.uppercased()
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }

    /// 화면에 보여 줄 짧은 확인 코드(앞 8자, 4자씩).
    static func shortCode(_ fingerprint: String) -> String {
        let head = fingerprint.uppercased().prefix(8)
        return "\(head.prefix(4)) \(head.suffix(4))"
    }
}
