import AppKit

// Phase 5C: Pre-restore topology gate.
// Pure evaluation only — no display connection, no system modifications.
// Caller applies WorkspaceProfile.fallbackPolicy to decide what to do with the result.

enum DisplayMatchReason: String {
    case rawID
    case uuid
    case nameResolutionScale
    case nameResolution
    case boundsProximity
}

struct DisplayMatch {
    let required: DisplaySignature   // profile signature
    let current: DisplaySignature    // matched current display
    let reason: DisplayMatchReason
}

enum TopologyAbortReason {
    case primaryDisplayMissing
    case requiredDisplayMissing(DisplaySignature)
    case userCancelled
}

enum TopologyValidationResult {
    case exactMatch(matched: [DisplayMatch])
    case degradedMatch(matched: [DisplayMatch], missing: [DisplaySignature])
    case abort(reason: TopologyAbortReason)
}

struct DisplayPreparation {

    // Live evaluation using current NSScreen.screens.
    static func evaluate(profile: WorkspaceProfile) -> TopologyValidationResult {
        evaluate(profile: profile, against: NSScreen.screens.map(\.displaySignature))
    }

    // Pure evaluation — testable without real displays.
    static func evaluate(
        profile: WorkspaceProfile,
        against currentDisplays: [DisplaySignature]
    ) -> TopologyValidationResult {
        var matchedRequired: [DisplayMatch] = []
        var matchedOptional: [DisplayMatch] = []
        var missingOptional: [DisplaySignature] = []

        for required in profile.requiredDisplays {
            guard let (current, reason) = findMatch(for: required, in: currentDisplays) else {
                let isPrimary = required.rawID != nil &&
                    required.rawID == profile.preferredTopology?.primaryRawID
                return .abort(reason: isPrimary ? .primaryDisplayMissing : .requiredDisplayMissing(required))
            }
            matchedRequired.append(DisplayMatch(required: required, current: current, reason: reason))
        }

        for optional in profile.optionalDisplays {
            if let (current, reason) = findMatch(for: optional, in: currentDisplays) {
                matchedOptional.append(DisplayMatch(required: optional, current: current, reason: reason))
            } else {
                missingOptional.append(optional)
            }
        }

        let allMatched = matchedRequired + matchedOptional
        return missingOptional.isEmpty
            ? .exactMatch(matched: allMatched)
            : .degradedMatch(matched: allMatched, missing: missingOptional)
    }

    // Returns an observer token; caller must store it and remove when done to avoid leaks.
    static func observeDisplayChanges(handler: @escaping () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main,
            using: { _ in handler() }
        )
    }

    // MARK: - Private

    // Multi-signal matching: rawID > UUID > name+res+scale > name+res > bounds proximity
    private static func findMatch(
        for target: DisplaySignature,
        in currentDisplays: [DisplaySignature]
    ) -> (DisplaySignature, DisplayMatchReason)? {
        // 1. rawID
        if let targetRaw = target.rawID,
           let current = currentDisplays.first(where: { $0.rawID == targetRaw }) {
            return (current, .rawID)
        }

        // 2. UUID
        if let targetUUID = target.uuid, !targetUUID.isEmpty,
           let current = currentDisplays.first(where: { $0.uuid == targetUUID }) {
            return (current, .uuid)
        }

        // 3. name + resolution + scale (3중)
        if let targetName = target.name,
           let current = currentDisplays.first(where: { c in
               c.name == targetName &&
               doublesMatch(c.widthPts, target.widthPts) &&
               doublesMatch(c.heightPts, target.heightPts) &&
               doublesMatch(c.scaleFactor, target.scaleFactor, tolerance: 0.01)
           }) {
            return (current, .nameResolutionScale)
        }

        // 4. name + resolution (2중)
        if let targetName = target.name,
           let current = currentDisplays.first(where: { c in
               c.name == targetName &&
               doublesMatch(c.widthPts, target.widthPts) &&
               doublesMatch(c.heightPts, target.heightPts)
           }) {
            return (current, .nameResolution)
        }

        // 5. bounds proximity (100pt tolerance)
        if let targetX = target.frameOriginX, let targetY = target.frameOriginY,
           let current = currentDisplays.first(where: { c in
               guard let cx = c.frameOriginX, let cy = c.frameOriginY else { return false }
               return abs(cx - targetX) < 100 && abs(cy - targetY) < 100
           }) {
            return (current, .boundsProximity)
        }

        return nil
    }

    private static func doublesMatch(_ a: Double?, _ b: Double?, tolerance: Double = 1.0) -> Bool {
        guard let a, let b else { return false }
        return abs(a - b) < tolerance
    }
}
