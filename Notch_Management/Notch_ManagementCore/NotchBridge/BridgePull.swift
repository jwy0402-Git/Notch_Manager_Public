import Foundation

// MARK: - 가져가기(Pull) — 들어오는 연결이 막힌 Windows(회사 보안 프로그램의 방화벽 등)로 보내기 (v0.1.3 Build 2)
//
// Mac → Windows를 Mac이 밀어 넣지 않는다. 최근에 이 Mac을 확인해 간(폴링한) Windows에게 보낼 때는 "보낼 목록"에 올리고,
// Windows가 지정 Mac 지문을 고정한 mTLS로 먼저 접속해 목록을 확인 → 승인 → 내려받기 → 결과를 알린다.
// Windows에서 밖으로 나가는 연결만 쓰므로 Windows에 들어오는 포트가 필요 없다(방화벽을 끄거나 우회하지 않는다).
// 신뢰한(해제되지 않은) 기기만, 그 기기 앞으로 온 것만 보고 받는다. 원본 경로는 알리지 않고 파일 id로만 고른다.

nonisolated enum BridgePullConstants {
    static let prefix = "/api/notchbridge/v1/inbox"
    /// 이 시간 안에 목록을 확인해 간 기기는 가져가기 방식으로 보낸다.
    static let clientFreshness: TimeInterval = 20
    /// 승인한 뒤 이 시간 동안 아무 요청이 없으면 끊긴 것으로 본다.
    static let activityTimeout: TimeInterval = 90
}

nonisolated struct BridgePullFileDTO: Codable, Equatable, Sendable {
    var id: String
    var fileName: String
    var size: Int64
    var fileType: String
    var sha256: String
}

nonisolated struct BridgePullOfferDTO: Codable, Equatable, Sendable {
    var id: String
    var senderAlias: String
    var senderFingerprint: String
    var files: [BridgePullFileDTO]
    /// "offered"(승인 대기) | "accepted"(내려받는 중)
    var state: String
    /// 폴더 구조(v0.1.3 B4) — 이 기기가 마지막 목록 확인에서 `caps=folder1`을 보냈을 때만 넣는다. 없으면 키를 쓰지 않는다.
    var folder: BridgeFolderManifestDTO? = nil
}

nonisolated struct BridgePullInboxDTO: Codable, Equatable, Sendable {
    var offers: [BridgePullOfferDTO]
}

nonisolated struct BridgePullDecisionDTO: Codable, Equatable, Sendable {
    var id: String
    var accept: Bool
}

nonisolated struct BridgePullDoneDTO: Codable, Equatable, Sendable {
    var id: String
    var file: String
    var ok: Bool
    var error: String?
}

/// 보낼 목록의 한 건(BridgeService 잠금 안에서만 다룬다).
nonisolated struct BridgePullOffer: Sendable {
    let recordID: UUID
    let fingerprint: String
    let senderAlias: String
    let senderFingerprint: String
    var files: [BridgePullFileDTO]
    var paths: [String: String]
    var decision: Bool?
    var done: Set<String> = []
    var failure: BridgeErrorCode?
    var served: [String: Int64] = [:]
    var folder: BridgeFolderManifestDTO? = nil

    var dto: BridgePullOfferDTO {
        BridgePullOfferDTO(id: recordID.uuidString, senderAlias: senderAlias, senderFingerprint: senderFingerprint, files: files,
                           state: decision == true ? "accepted" : "offered", folder: folder)
    }

    var isOpen: Bool { failure == nil && decision != false && done.count < files.count }
    var servedBytes: Int64 { files.reduce(0) { $0 + min(served[$1.id] ?? 0, $1.size) } }
}
