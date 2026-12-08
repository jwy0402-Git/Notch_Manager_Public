import Foundation

// Phase 5A: Multi-signal display identity for topology matching.
// Matching priority: rawID > uuid > name+resolution+scale > bounds proximity > userAlias
struct DisplaySignature: Codable, Equatable {
    let rawID: UInt32?          // NSScreenNumber — reattachment-stable, highest priority
    let uuid: String?           // CGDisplay UUID — OS-persistent across reboots
    let name: String?           // NSScreen.localizedName
    let widthPts: Double?       // logical width (pts, not pixels)
    let heightPts: Double?      // logical height (pts)
    let scaleFactor: Double?    // NSScreen.backingScaleFactor
    let frameOriginX: Double?   // NSScreen.frame.origin.x in global coordinate space
    let frameOriginY: Double?   // NSScreen.frame.origin.y
    let userAlias: String?      // user-assigned display label
    let isPhysical: Bool?       // true=USB-C/HDMI; false=Sidecar/AirPlay; nil=구형 스냅샷

    init(
        rawID: UInt32? = nil,
        uuid: String? = nil,
        name: String? = nil,
        widthPts: Double? = nil,
        heightPts: Double? = nil,
        scaleFactor: Double? = nil,
        frameOriginX: Double? = nil,
        frameOriginY: Double? = nil,
        userAlias: String? = nil,
        isPhysical: Bool? = nil
    ) {
        self.rawID        = rawID
        self.uuid         = uuid
        self.name         = name
        self.widthPts     = widthPts
        self.heightPts    = heightPts
        self.scaleFactor  = scaleFactor
        self.frameOriginX = frameOriginX
        self.frameOriginY = frameOriginY
        self.userAlias    = userAlias
        self.isPhysical   = isPhysical
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rawID        = try c.decodeIfPresent(UInt32.self, forKey: .rawID)
        uuid         = try c.decodeIfPresent(String.self, forKey: .uuid)
        name         = try c.decodeIfPresent(String.self, forKey: .name)
        widthPts     = try c.decodeIfPresent(Double.self, forKey: .widthPts)
        heightPts    = try c.decodeIfPresent(Double.self, forKey: .heightPts)
        scaleFactor  = try c.decodeIfPresent(Double.self, forKey: .scaleFactor)
        frameOriginX = try c.decodeIfPresent(Double.self, forKey: .frameOriginX)
        frameOriginY = try c.decodeIfPresent(Double.self, forKey: .frameOriginY)
        userAlias    = try c.decodeIfPresent(String.self, forKey: .userAlias)
        isPhysical   = try c.decodeIfPresent(Bool.self,   forKey: .isPhysical)
    }
}

struct DisplayTopologySnapshot: Codable {
    let displays: [DisplaySignature]
    let primaryRawID: UInt32?   // rawID of primary screen (frame.minX == 0, frame.minY == 0)
    let capturedAt: Date

    init(displays: [DisplaySignature], primaryRawID: UInt32?, capturedAt: Date) {
        self.displays     = displays
        self.primaryRawID = primaryRawID
        self.capturedAt   = capturedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displays     = try c.decode([DisplaySignature].self, forKey: .displays)
        primaryRawID = try c.decodeIfPresent(UInt32.self,   forKey: .primaryRawID)
        capturedAt   = try c.decode(Date.self,               forKey: .capturedAt)
    }
}
