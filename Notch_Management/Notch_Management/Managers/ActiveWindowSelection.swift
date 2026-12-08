import CoreGraphics
import Foundation

enum WindowCaptureScope: String, CaseIterable, Identifiable {
    case activeWindow
    case focusedDialog
    case entireApplication
    case entireDisplay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .activeWindow:      return "Active Window"
        case .focusedDialog:     return "Focused Dialog"
        case .entireApplication: return "Entire Application"
        case .entireDisplay:     return "Entire Display"
        }
    }

    static func stored(_ rawValue: String) -> WindowCaptureScope {
        WindowCaptureScope(rawValue: rawValue) ?? .activeWindow
    }
}

struct AXWindowSnapshot: Equatable {
    let frame: CGRect
    let title: String?
    let role: String?
    let subrole: String?
    let isModal: Bool

    var isDialogLike: Bool {
        isModal || [role, subrole].compactMap { $0?.lowercased() }.contains { value in
            value.contains("dialog") || value.contains("sheet") ||
            value.contains("popover") || value.contains("floating") || value.contains("panel")
        }
    }
}

struct CGWindowSnapshot: Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let bounds: CGRect
    let layer: Int
    let zOrder: Int
    let alpha: Double
    let title: String?
    let isOnScreen: Bool

    var isCapturable: Bool {
        isOnScreen && alpha > 0 && layer >= 0 && bounds.width > 8 && bounds.height > 8
    }
}

struct WindowCapturePlan: Equatable {
    let scope: WindowCaptureScope
    let ownerPID: pid_t
    let windowIDs: [CGWindowID]
    let bounds: CGRect
    let focusedWindowID: CGWindowID?
    let focusedWindow: AXWindowSnapshot?
}

enum ActiveWindowSelection {
    static func capturePlan(
        scope: WindowCaptureScope,
        ownerPID: pid_t,
        windows: [CGWindowSnapshot],
        focused: AXWindowSnapshot?,
        main: AXWindowSnapshot?,
        relatedAXWindows: [AXWindowSnapshot] = []
    ) -> WindowCapturePlan? {
        let candidates = windows.filter { $0.ownerPID == ownerPID && $0.isCapturable }
        guard !candidates.isEmpty else { return nil }

        let focusedID = matchingWindowID(for: focused, in: candidates)
        let mainID = matchingWindowID(for: main, in: candidates)
        let relatedIDs = Set(relatedAXWindows.filter(\.isDialogLike).compactMap {
            matchingWindowID(for: $0, in: candidates)
        })
        let selected = selectedWindows(
            scope: scope,
            candidates: candidates,
            focusedID: focusedID,
            mainID: mainID,
            relatedIDs: relatedIDs,
            focusedIsDialog: focused?.isDialogLike == true
        )
        guard !selected.isEmpty else { return nil }

        return WindowCapturePlan(
            scope: scope,
            ownerPID: ownerPID,
            windowIDs: selected.map(\.id),
            bounds: captureBounds(
                scope: scope, selected: selected, focused: focused,
                focusedID: focusedID, mainID: mainID
            ),
            focusedWindowID: focusedID,
            focusedWindow: focused
        )
    }

    private static func captureBounds(
        scope: WindowCaptureScope,
        selected: [CGWindowSnapshot],
        focused: AXWindowSnapshot?,
        focusedID: CGWindowID?,
        mainID: CGWindowID?
    ) -> CGRect {
        if scope == .focusedDialog, let focused, focused.isDialogLike,
           focusedID == nil || focusedID == mainID {
            return focused.frame
        }
        return selected.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
    }

    static func preferredWindowID(
        orderedWindowIDs: [CGWindowID],
        candidateWindowIDs: Set<CGWindowID>
    ) -> CGWindowID? {
        orderedWindowIDs.first(where: candidateWindowIDs.contains)
    }

    static func orderedWindowIDs(for ownerPID: pid_t) -> [CGWindowID] {
        snapshots().filter { $0.ownerPID == ownerPID && $0.isCapturable }.map(\.id)
    }

    static func snapshots() -> [CGWindowSnapshot] {
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[CFString: Any]] else { return [] }

        return info.enumerated().compactMap { index, value in
            snapshot(from: value, zOrder: index)
        }
    }

    private static func selectedWindows(
        scope: WindowCaptureScope,
        candidates: [CGWindowSnapshot],
        focusedID: CGWindowID?,
        mainID: CGWindowID?,
        relatedIDs: Set<CGWindowID>,
        focusedIsDialog: Bool
    ) -> [CGWindowSnapshot] {
        if scope == .entireApplication { return candidates.sorted { $0.zOrder < $1.zOrder } }
        if scope == .entireDisplay { return [] }

        let fallbackID = candidates.min { $0.zOrder < $1.zOrder }?.id
        let focusID = focusedID ?? fallbackID
        var baseIDs = Set([focusID].compactMap { $0 })
        if scope == .activeWindow, focusedIsDialog, let mainID { baseIDs.insert(mainID) }

        let base = candidates.filter { baseIDs.contains($0.id) }
        guard let backmostZ = base.map(\.zOrder).max() else { return [] }
        let baseBounds = base.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
        let overlays = candidates.filter {
            $0.layer != 0 && $0.zOrder < backmostZ && $0.bounds.intersects(baseBounds)
        }
        let axChildren = candidates.filter {
            relatedIDs.contains($0.id) && $0.zOrder < backmostZ && $0.bounds.intersects(baseBounds)
        }
        return unique(base + overlays + axChildren).sorted { $0.zOrder < $1.zOrder }
    }

    private static func matchingWindowID(
        for axWindow: AXWindowSnapshot?,
        in candidates: [CGWindowSnapshot]
    ) -> CGWindowID? {
        guard let axWindow else { return nil }
        guard let best = candidates.max(by: { matchScore($0, axWindow) < matchScore($1, axWindow) }),
              matchScore(best, axWindow) >= 0.35
        else { return nil }
        return best.id
    }

    private static func matchScore(_ window: CGWindowSnapshot, _ ax: AXWindowSnapshot) -> Double {
        let intersection = window.bounds.intersection(ax.frame)
        let union = window.bounds.union(ax.frame)
        let overlap = intersection.isNull || union.width * union.height == 0
            ? 0 : Double(intersection.width * intersection.height / (union.width * union.height))
        let titleMatch = overlap > 0.05 && !((ax.title ?? "").isEmpty) && ax.title == window.title
            ? 2.0 : 0.0
        let sizePenalty = Double(abs(window.bounds.width - ax.frame.width) +
                                 abs(window.bounds.height - ax.frame.height)) / 10_000
        return titleMatch + overlap - sizePenalty
    }

    private static func snapshot(
        from value: [CFString: Any],
        zOrder: Int
    ) -> CGWindowSnapshot? {
        guard let id = (value[kCGWindowNumber] as? NSNumber)?.uint32Value,
              let pid = (value[kCGWindowOwnerPID] as? NSNumber)?.int32Value,
              let dictionary = value[kCGWindowBounds] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        else { return nil }

        return CGWindowSnapshot(
            id: id,
            ownerPID: pid,
            bounds: bounds,
            layer: (value[kCGWindowLayer] as? NSNumber)?.intValue ?? 0,
            zOrder: zOrder,
            alpha: (value[kCGWindowAlpha] as? NSNumber)?.doubleValue ?? 1,
            title: value[kCGWindowName] as? String,
            isOnScreen: (value[kCGWindowIsOnscreen] as? NSNumber)?.boolValue ?? true
        )
    }

    private static func unique(_ windows: [CGWindowSnapshot]) -> [CGWindowSnapshot] {
        var seen = Set<CGWindowID>()
        return windows.filter { seen.insert($0.id).inserted }
    }
}
