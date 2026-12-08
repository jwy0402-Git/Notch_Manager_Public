import Foundation

// MARK: - Smart Archive — 모델
//
// 송수신 이력(TransferSession/Item)은 실제 파일과 독립적으로 남는다. 파일 레코드(FileRecord)는 고정 ID를 갖고
// 경로는 바뀔 수 있는 속성이다 — 이동·이름 변경·아카이브 뒤에도 같은 레코드로 이어진다.

nonisolated enum ArchiveLifecycle: String, Codable, Sendable, CaseIterable {
    case received = "RECEIVED"
    case registered = "REGISTERED"
    case analyzing = "ANALYZING"
    case proposed = "CLASSIFICATION_PROPOSED"
    case approved = "USER_APPROVED"
    case moving = "MOVING"
    case verifying = "VERIFYING"
    case archived = "ARCHIVED"
    /// 사용자가 트레이 밖으로 끌어 옮겼거나 바깥에서 사라졌다(삭제로 단정하지 않는다).
    case leftTray = "LEFT_TRAY"
    /// 사용자가 트레이에서 직접 지웠다(✕·비우기).
    case removed = "REMOVED"
    /// 저장 폴더를 바꿔 이전 폴더에 남은 파일.
    case outsideInbox = "OUTSIDE_INBOX"
    case failed = "FAILED"
    /// 중복 정리 보관함으로 격리됨(실제 파일은 보관함 폴더에 있다 — 복원 가능).
    case quarantined = "QUARANTINED"
    /// 격리본을 사용자가 최종 삭제했다(이력만 남는다).
    case deleted = "DELETED"

    /// 현재 수신함(정리할 파일)에 속하는 상태.
    var isInInbox: Bool {
        switch self {
        case .received, .registered, .analyzing, .proposed, .approved, .failed: return true
        default: return false
        }
    }

    /// 아카이브 작업이 진행 중 — 수신함 동기화가 건드리지 않는다.
    var isMoving: Bool { self == .moving || self == .verifying }
}

nonisolated enum ArchiveLocationStatus: String, Codable, Sendable, CaseIterable {
    case verified = "LOCATION_VERIFIED"
    case updated = "LOCATION_UPDATED"
    case offline = "STORAGE_OFFLINE"
    case unknown = "LOCATION_UNKNOWN"
    case missing = "FILE_MISSING"
}

nonisolated enum ArchiveFileSource: String, Codable, Sendable {
    case received, dropped, sent, legacy
}

nonisolated enum ArchiveAnalysisState: String, Codable, Sendable {
    case pending, done, failed, skipped
}

/// 촬영 시각의 출처 — 신뢰도 순(Travel Atlas reliability 순서를 옮김). 수정일을 촬영일로 대신하지 않는다.
nonisolated enum ArchiveCaptureSource: String, Codable, Sendable {
    case exifWithOffset = "exif+offset"
    case exifLocal = "exif"
    case quickTime = "quicktime"
    case filename = "filename"
    case unknown = "unknown"
}

nonisolated struct ArchiveMetadata: Equatable, Sendable {
    var uti: String?
    var ext: String = ""
    var captureDate: Date?
    var captureOffset: String?
    var captureSource: ArchiveCaptureSource = .unknown
    var latitude: Double?
    var longitude: Double?
    var fsCreated: Date?
    var fsModified: Date?
    var width: Int?
    var height: Int?
    var duration: Double?

    var hasGPS: Bool { ArchiveGeo.isValid(latitude: latitude, longitude: longitude) }
}

nonisolated struct ArchiveFileRecord: Equatable, Sendable, Identifiable {
    var id: String
    var fileName: String
    var currentPath: String?
    var originalPath: String
    var lastKnownPath: String
    var archivePath: String?
    var size: Int64
    var isDirectory: Bool
    var sha256: String?
    var quickHash: String?
    var source: ArchiveFileSource
    var sourceDevice: String?
    var sessionID: String?
    var receivedAt: Date
    var lifecycle: ArchiveLifecycle
    var locationStatus: ArchiveLocationStatus
    var bookmark: Data?
    var volumeUUID: String?
    var lastVerified: Date?
    var metadata: ArchiveMetadata
    var analysisState: ArchiveAnalysisState
    var analysisAttempts: Int
    var analysisError: String?
    var category: String?
    var tags: [String]
    /// File Tray 수신함에 처음 들어온 시각과 그 근거(v2) — 보관 기간의 기준. 한 번 기록하면 바꾸지 않는다.
    /// `receivedAt`(B1: 파일 생성일 또는 전송 시각)은 이력·분류 호환을 위해 그대로 둔다.
    var inboxEnteredAt: Date? = nil
    var inboxEnteredSource: ArchiveInboxEntrySource? = nil

    /// 지금 열 수 있는 경로(현재 경로가 없으면 마지막으로 알려진 경로).
    var bestPath: String { currentPath ?? lastKnownPath }
}

/// 수신함 유입 시각의 근거. 파일 생성일은 근거로 쓰지 않는다(Finder 이동·날짜 보존 복사는 생성일을 그대로 둔다).
nonisolated enum ArchiveInboxEntrySource: String, Codable, Sendable, CaseIterable {
    /// NotchBridge 전송 수신 완료 시각.
    case transfer
    /// 트레이 폴더에 들어온 시각(파일 시스템의 addedToDirectoryDate).
    case directoryAdded
    /// 날짜 폴더 이름(yyyy-MM-dd) — 하루 단위.
    case folderDate
    /// 이 앱이 처음 본 시각(폴더 시각을 주지 않는 볼륨).
    case observed
    /// 이전 버전에서 넘어와 근거가 없다 — 값은 이 버전이 처음 확인한 시각(실제 유입 시각이 아니다).
    case unknown

    var label: String {
        switch self {
        case .transfer: return "전송 받은 시각"
        case .directoryAdded: return "트레이에 들어온 시각"
        case .folderDate: return "날짜 폴더 기준(하루 단위)"
        case .observed: return "처음 확인한 시각"
        case .unknown: return "확인 안 됨 · 이 버전에서 처음 확인한 시각"
        }
    }
}

/// 유입 시각 판단 — 등록·마이그레이션 채우기가 같은 규칙을 쓴다.
nonisolated enum ArchiveInboxEntry {
    /// 시계 오차 허용(파일 시스템 시각이 조금 앞설 수 있다).
    static let clockSkew: TimeInterval = 300

    static func resolve(addedToDirectory: Date?, path: String?, root: String?, now: Date, calendar: Calendar,
                        fallback: ArchiveInboxEntrySource) -> (date: Date, source: ArchiveInboxEntrySource) {
        if let added = addedToDirectory, added <= now.addingTimeInterval(clockSkew) { return (added, .directoryAdded) }
        if let path, let root, let day = folderDate(of: path, root: root, calendar: calendar), day <= now { return (day, .folderDate) }
        return (now, fallback)
    }

    /// `<root>/yyyy-MM-dd/<파일>` 또는 `<root>/받은 파일/yyyy-MM-dd/<파일>`(v0.1.3 B6)이면 그 날짜의 0시(달력 시간대).
    static func folderDate(of path: String, root: String, calendar: Calendar) -> Date? {
        guard ArchiveStore.isPath(path, inside: root) else { return nil }
        var relative = path.dropFirst(root.hasSuffix("/") ? root.count : root.count + 1).split(separator: "/")
        if relative.count == 3, TrayLayout.isReceivedFolderName(String(relative[0])) { relative.removeFirst() }
        guard relative.count == 2 else { return nil }
        let parts = relative[0].split(separator: "-").compactMap { Int($0) }
        guard relative[0].count == 10, parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

// MARK: 송수신 이력

nonisolated enum ArchiveDirection: String, Codable, Sendable {
    case sent, received

    init(_ direction: BridgeTransferDirection) { self = direction == .outgoing ? .sent : .received }
}

nonisolated enum ArchiveTransferResult: String, Codable, Sendable {
    case completed, failed, cancelled
}

nonisolated struct ArchiveTransferSession: Equatable, Sendable, Identifiable {
    var id: String
    var direction: ArchiveDirection
    var peerAlias: String
    var peerFingerprint: String
    var localDevice: String
    var startedAt: Date
    var completedAt: Date?
    var fileCount: Int
    var totalBytes: Int64
    var result: ArchiveTransferResult
    var errorCode: String?
}

nonisolated struct ArchiveTransferItem: Equatable, Sendable, Identifiable {
    var id: String
    var sessionID: String
    var fileID: String?
    var fileName: String
    var size: Int64
    var mime: String
    var ext: String
    var transferredAt: Date
    var sourcePath: String?
    var destinationPath: String?
    var status: ArchiveTransferResult
    var errorCode: String?
    var sha256: String?
}

/// 이력 화면 한 줄 — 전송 항목 + 세션 + 연결된 파일의 현재 상태.
nonisolated struct ArchiveHistoryEntry: Equatable, Sendable, Identifiable {
    var item: ArchiveTransferItem
    var direction: ArchiveDirection
    var peerAlias: String
    var currentPath: String?
    var archivePath: String?
    var lastKnownPath: String?
    var lifecycle: ArchiveLifecycle?
    var locationStatus: ArchiveLocationStatus?
    var category: String?
    /// 상대 기기 인증서 지문 — 화면은 이것으로 사용자 별칭을 찾는다(기록의 `peerAlias`는 그때 기기가 알린 이름).
    var peerFingerprint: String = ""

    var id: String { item.id }
    var isArchived: Bool { lifecycle == .archived }
    /// 최종 위치 — 아카이브 경로 > 현재 경로 > 전송 시 경로.
    var finalLocation: String? { archivePath ?? currentPath ?? lastKnownPath ?? item.destinationPath ?? item.sourcePath }
}

nonisolated enum ArchiveHistoryFilter: String, CaseIterable, Sendable {
    case all, sent, received, archived, failed
}

nonisolated struct ArchiveHistoryQuery: Equatable, Sendable {
    var text: String = ""
    var filter: ArchiveHistoryFilter = .all
    var from: Date?
    var to: Date?
    var minSize: Int64?
    var maxSize: Int64?
    var limit: Int = 100
    var offset: Int = 0
}

/// 수신함 동기화 입력 — File Tray 스캔 결과 한 항목.
nonisolated struct ArchiveInboxFile: Equatable, Sendable {
    var path: String
    var name: String
    var size: Int64
    var addedAt: Date
    var origin: String?
    var isDirectory: Bool
    /// 트레이 폴더에 들어온 시각(addedToDirectoryDate) — 없으면 nil(볼륨이 주지 않음).
    var addedToDirectoryAt: Date? = nil
}

nonisolated struct ArchiveInboxSyncResult: Equatable, Sendable {
    var inserted = 0
    var updated = 0
    var departed = 0
}

// MARK: 지리

nonisolated enum ArchiveGeo {
    /// 쓸 수 있는 좌표인지 — 범위 안이고 편집 도구가 남기는 (0,0) "null island"가 아니다(Travel Atlas validGps).
    static func isValid(latitude: Double?, longitude: Double?) -> Bool {
        guard let latitude, let longitude, latitude.isFinite, longitude.isFinite,
              abs(latitude) <= 90, abs(longitude) <= 180 else { return false }
        return !(abs(latitude) < 1e-4 && abs(longitude) < 1e-4)
    }

    /// 두 좌표 사이 거리(m, haversine).
    static func distance(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
        let radius = 6_371_000.0
        let toRad = { (deg: Double) in deg * .pi / 180 }
        let dLat = toRad(b.lat - a.lat)
        let dLon = toRad(b.lon - a.lon)
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(toRad(a.lat)) * cos(toRad(b.lat)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * asin(min(1, h.squareRoot()))
    }
}
