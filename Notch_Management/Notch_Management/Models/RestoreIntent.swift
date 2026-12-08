// Phase 4D — RestoreIntent: single window restore unit (value type, no execution logic)
import Foundation

// Typed failure reasons for failed restore intents.
// TODO: expand cases as RestoreEngine implementation progresses (Phase 4D Step 4+).
enum RestoreFailureReason: Equatable {
    case positioningFailed
    case unminimizeFailed
    case axPermissionDenied
    case appLaunchFailed       // NSWorkspace.openApplication returned error
}

enum RestoreIntentStatus: Equatable {
    case pending
    case skipped
    case succeeded
    case appNotInstalled
    case launchTimeout
    case windowNotCreated
    case windowNotFound
    case minimizedUnresolvable
    case accessibilityDenied
    case schemaUnsupported
    case userInterrupted
    case failed(RestoreFailureReason)
}

// Deterministic match reasons only. No heuristic distance ranking.
enum RestoreMatchReason: Equatable {
    case exactTitleNonMinimized  // Priority 1: bundleID + title, non-minimized
    case exactTitle              // Priority 2: bundleID + title, any state
    case frameFallback           // Priority 3: bundleID match without deterministic title match
    case firstWindow             // Priority 4: bundleID only, first available window
}

struct RestoreIntent {
    let bundleID: String
    let appName: String
    let targetFrame: SnapshotFrame        // original frame from snapshot
    let windowTitle: String?
    let isMinimized: Bool
    let windowIndex: Int                  // Phase 4E: index in kAXWindowsAttribute at snapshot time
    var displayFallbackApplied: Bool      // true when DisplayMapper applied a fallback
    var resolvedFrame: SnapshotFrame      // actual frame to use (may differ after fallback)
    var status: RestoreIntentStatus
    var matchReason: RestoreMatchReason?
    var windowFound: Bool                 // Phase 4E: true when a runtime AX window was matched

    init(bundleID: String, appName: String, targetFrame: SnapshotFrame,
         windowTitle: String?, isMinimized: Bool, windowIndex: Int = 0) {
        self.bundleID               = bundleID
        self.appName                = appName
        self.targetFrame            = targetFrame
        self.windowTitle            = windowTitle
        self.isMinimized            = isMinimized
        self.windowIndex            = windowIndex
        self.displayFallbackApplied = false
        self.resolvedFrame          = targetFrame
        self.status                 = .pending
        self.matchReason            = nil
        self.windowFound            = false
    }
}
