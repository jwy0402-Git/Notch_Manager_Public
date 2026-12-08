import Foundation

struct SnapshotFrame: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

// Composite display descriptor — stored alongside rawID for future restore matching foundation.
// Not yet used for restore logic.
struct DisplayInfo: Codable {
    let rawID: UInt32
    let name: String?
    let bounds: SnapshotFrame
}

struct AppWindowSnapshot: Codable {
    let bundleID: String
    let appName: String
    let windowFrame: SnapshotFrame
    let displayIdentifier: String?   // 기존 호환 유지
    let windowTitle: String?
    let windowRole: String?
    let isMinimized: Bool
    let displayInfo: DisplayInfo?
    // Phase 4E
    let subrole: String?
    let windowIndex: Int             // kAXWindowsAttribute 배열 내 0-base 인덱스
    let displayRelativeFrame: SnapshotFrame?  // 디스플레이 내 정규화 좌표 [0,1]

    init(bundleID: String, appName: String, windowFrame: SnapshotFrame,
         displayIdentifier: String?, windowTitle: String? = nil,
         windowRole: String? = nil, isMinimized: Bool = false,
         displayInfo: DisplayInfo? = nil,
         subrole: String? = nil, windowIndex: Int = 0,
         displayRelativeFrame: SnapshotFrame? = nil) {
        self.bundleID             = bundleID
        self.appName              = appName
        self.windowFrame          = windowFrame
        self.displayIdentifier    = displayIdentifier
        self.windowTitle          = windowTitle
        self.windowRole           = windowRole
        self.isMinimized          = isMinimized
        self.displayInfo          = displayInfo
        self.subrole              = subrole
        self.windowIndex          = windowIndex
        self.displayRelativeFrame = displayRelativeFrame
    }

    // 구 JSON(신규 필드 없음) 로드 시 decode 실패 방지
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleID             = try c.decode(String.self,        forKey: .bundleID)
        appName              = try c.decode(String.self,        forKey: .appName)
        windowFrame          = try c.decode(SnapshotFrame.self, forKey: .windowFrame)
        displayIdentifier    = try c.decodeIfPresent(String.self,       forKey: .displayIdentifier)
        windowTitle          = try c.decodeIfPresent(String.self,       forKey: .windowTitle)
        windowRole           = try c.decodeIfPresent(String.self,       forKey: .windowRole)
        isMinimized          = try c.decodeIfPresent(Bool.self,         forKey: .isMinimized) ?? false
        displayInfo          = try c.decodeIfPresent(DisplayInfo.self,  forKey: .displayInfo)
        subrole              = try c.decodeIfPresent(String.self,       forKey: .subrole)
        windowIndex          = try c.decodeIfPresent(Int.self,          forKey: .windowIndex) ?? 0
        displayRelativeFrame = try c.decodeIfPresent(SnapshotFrame.self, forKey: .displayRelativeFrame)
    }
}

struct WorkspaceSnapshot: Codable {
    let id: UUID
    let timestamp: Date
    let apps: [AppWindowSnapshot]
    let displayTopology: DisplayTopologySnapshot?  // Phase 5A, nil for older snapshots
    let schemaVersion: Int
    let title: String?
    let tags: [String]

    init(id: UUID, timestamp: Date, apps: [AppWindowSnapshot],
         displayTopology: DisplayTopologySnapshot? = nil,
         schemaVersion: Int = 1,
         title: String? = nil,
         tags: [String] = []) {
        self.id              = id
        self.timestamp       = timestamp
        self.apps            = apps
        self.displayTopology = displayTopology
        self.schemaVersion   = schemaVersion
        self.title           = title
        self.tags            = tags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id              = try c.decode(UUID.self,                forKey: .id)
        timestamp       = try c.decode(Date.self,                forKey: .timestamp)
        apps            = try c.decode([AppWindowSnapshot].self, forKey: .apps)
        displayTopology = try c.decodeIfPresent(DisplayTopologySnapshot.self, forKey: .displayTopology)
        schemaVersion   = try c.decodeIfPresent(Int.self,        forKey: .schemaVersion) ?? 1
        title           = try c.decodeIfPresent(String.self,     forKey: .title)
        tags            = try c.decodeIfPresent([String].self,   forKey: .tags) ?? []
    }
}
