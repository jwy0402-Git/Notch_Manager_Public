import Foundation

// Phase 5B: Restore strategy container — separates snapshot (raw capture) from restore policy.
// WorkspaceProfile은 WorkspaceSnapshot에서 파생되지만 독립적으로 저장/편집 가능.

enum FallbackPolicy: String, Codable {
    case exactOnly       // required display 불일치 시 abort
    case degradedAllowed // optional display 누락 → proportional remap 허용
    case anyDisplay      // display 무관, primary에 모두 복원
}

enum AccuracyRequirement: String, Codable {
    case exact       // displayRelativeFrame 기반 topology 검증 restore
    case best        // 가능한 최선, topology 불일치 허용
    case approximate // DisplayMapper fallback 허용
}

enum DisplayRole: String, Codable {
    case primary
    case leftOf
    case rightOf
    case above
    case below
    case extended  // 위치 불명확
}

struct DisplayPlacement: Codable {
    let displaySignature: DisplaySignature
    let role: DisplayRole

    init(displaySignature: DisplaySignature, role: DisplayRole) {
        self.displaySignature = displaySignature
        self.role = role
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displaySignature = try c.decode(DisplaySignature.self,       forKey: .displaySignature)
        role             = try c.decodeIfPresent(DisplayRole.self,   forKey: .role) ?? .extended
    }
}

struct TopologyDescriptor: Codable {
    let primaryRawID: UInt32?
    let arrangement: [DisplayPlacement]

    init(primaryRawID: UInt32?, arrangement: [DisplayPlacement]) {
        self.primaryRawID = primaryRawID
        self.arrangement  = arrangement
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primaryRawID = try c.decodeIfPresent(UInt32.self,             forKey: .primaryRawID)
        arrangement  = try c.decodeIfPresent([DisplayPlacement].self, forKey: .arrangement) ?? []
    }
}

struct WorkspaceProfile: Codable {
    let id: UUID
    let name: String
    let snapshotID: UUID          // linked WorkspaceSnapshot.id
    let createdAt: Date

    let requiredDisplays: [DisplaySignature]  // 없으면 abort
    let optionalDisplays: [DisplaySignature]  // 없어도 degraded 진행
    let displayAliases: [String: String]      // uuid → user label

    let preferredTopology: TopologyDescriptor?
    let fallbackPolicy: FallbackPolicy
    let restoreAccuracyRequirement: AccuracyRequirement

    let displayCount: Int   // 캡처 당시 연결된 display 수
    let schemaVersion: Int

    /// nil → .default (publicSafe). Stored so per-profile automation level is persistent.
    let preparationPolicy: DisplayPreparationPolicy?
    /// true when the snapshot included at least one Sidecar/AirPlay display (isPhysical == false).
    let sidecarRelevant: Bool?

    init(
        id: UUID = UUID(),
        name: String,
        snapshotID: UUID,
        createdAt: Date = Date(),
        requiredDisplays: [DisplaySignature],
        optionalDisplays: [DisplaySignature] = [],
        displayAliases: [String: String] = [:],
        preferredTopology: TopologyDescriptor? = nil,
        fallbackPolicy: FallbackPolicy = .degradedAllowed,
        restoreAccuracyRequirement: AccuracyRequirement = .best,
        displayCount: Int,
        schemaVersion: Int = 1,
        preparationPolicy: DisplayPreparationPolicy? = nil,
        sidecarRelevant: Bool? = nil
    ) {
        self.id                         = id
        self.name                       = name
        self.snapshotID                 = snapshotID
        self.createdAt                  = createdAt
        self.requiredDisplays           = requiredDisplays
        self.optionalDisplays           = optionalDisplays
        self.displayAliases             = displayAliases
        self.preferredTopology          = preferredTopology
        self.fallbackPolicy             = fallbackPolicy
        self.restoreAccuracyRequirement = restoreAccuracyRequirement
        self.displayCount               = displayCount
        self.schemaVersion              = schemaVersion
        self.preparationPolicy          = preparationPolicy
        self.sidecarRelevant            = sidecarRelevant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id                         = try c.decode(UUID.self,                  forKey: .id)
        name                       = try c.decode(String.self,                forKey: .name)
        snapshotID                 = try c.decode(UUID.self,                  forKey: .snapshotID)
        createdAt                  = try c.decode(Date.self,                  forKey: .createdAt)
        requiredDisplays           = try c.decode([DisplaySignature].self,    forKey: .requiredDisplays)
        optionalDisplays           = try c.decodeIfPresent([DisplaySignature].self,  forKey: .optionalDisplays) ?? []
        displayAliases             = try c.decodeIfPresent([String: String].self,    forKey: .displayAliases) ?? [:]
        preferredTopology          = try c.decodeIfPresent(TopologyDescriptor.self,  forKey: .preferredTopology)
        fallbackPolicy             = try c.decodeIfPresent(FallbackPolicy.self,      forKey: .fallbackPolicy) ?? .degradedAllowed
        restoreAccuracyRequirement = try c.decodeIfPresent(AccuracyRequirement.self, forKey: .restoreAccuracyRequirement) ?? .best
        displayCount               = try c.decodeIfPresent(Int.self,           forKey: .displayCount) ?? 0
        schemaVersion              = try c.decodeIfPresent(Int.self,           forKey: .schemaVersion) ?? 1
        preparationPolicy          = try c.decodeIfPresent(DisplayPreparationPolicy.self, forKey: .preparationPolicy)
        sidecarRelevant            = try c.decodeIfPresent(Bool.self,          forKey: .sidecarRelevant)
    }
}
