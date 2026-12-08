// Phase 4D — DisplayMapper: display layout change detection and frame fallback resolution.
// All functions are pure static (no side effects, no AX calls, no state mutation).
//
// Coordinate systems:
//   windowFrame (SnapshotFrame): AX coordinates — primary screen top-left origin, y increases downward.
//   DisplayInfo.bounds (NSScreen.frame): Cocoa coordinates — primary screen bottom-left origin, y increases upward.
//   X axis is equivalent across both systems. Y requires conversion for containment checks.
//
// Fallback policy: safeZoneFallback only when frame center is not reachable on any current display.
// Negative coordinates alone are NOT treated as invalid (valid on monitors left of / above primary).
import AppKit

/// Thin, value-type proxy for NSScreen geometry. Enables pure-logic testing without real displays.
struct ScreenProxy {
    let frame: CGRect
    let visibleFrame: CGRect
    let rawID: UInt32?   // NSScreen deviceDescription "NSScreenNumber"; nil in tests without real displays

    init(frame: CGRect, visibleFrame: CGRect? = nil, rawID: UInt32? = nil) {
        self.frame       = frame
        self.visibleFrame = visibleFrame ?? frame
        self.rawID       = rawID
    }
}

extension NSScreen {
    var screenNumber: UInt32? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
    }
    var proxy: ScreenProxy { ScreenProxy(frame: frame, visibleFrame: visibleFrame, rawID: screenNumber) }

    /// NotchBridge 태블릿 확장 화면의 제조사 번호("NB") — `NBVirtualDisplay.vendorID`와 같다.
    static let tabletDisplayVendor: UInt32 = 0x4E42

    // Phase 5C: Full multi-signal display identity used by DisplayPreparation and SnapshotManager.
    var displaySignature: DisplaySignature {
        let rawID = screenNumber
        let uuid: String? = rawID.flatMap { id in
            guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return CFUUIDCreateString(nil, cfUUID) as String?
        }
        // Physical displays appear in CGGetOnlineDisplayList even when sleeping.
        // Sidecar/AirPlay displays do NOT appear when the session is inactive.
        let onlineIDs: Set<CGDirectDisplayID> = {
            var count: UInt32 = 0
            _ = CGGetOnlineDisplayList(0, nil, &count)
            guard count > 0 else { return [] }
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            _ = CGGetOnlineDisplayList(count, &ids, &count)
            return Set(ids.prefix(Int(count)))
        }()
        // 태블릿 확장 화면(v0.1.4 B1)은 케이블을 뽑으면 사라지는 가상 디스플레이다 — 실제 모니터로 기록하지 않는다(공개 API의 제조사 번호로 구분).
        let isPhysical: Bool? = rawID.map { onlineIDs.contains($0) && CGDisplayVendorNumber($0) != Self.tabletDisplayVendor }
        return DisplaySignature(
            rawID:        rawID,
            uuid:         uuid,
            name:         localizedName,
            widthPts:     Double(frame.width),
            heightPts:    Double(frame.height),
            scaleFactor:  Double(backingScaleFactor),
            frameOriginX: Double(frame.origin.x),
            frameOriginY: Double(frame.origin.y),
            isPhysical:   isPhysical
        )
    }
}

enum MappedFrame {
    case directUse(SnapshotFrame)
    case scaled(SnapshotFrame)
    case exactRestore(SnapshotFrame)       // Phase 5E: displayRelativeFrame × matched display bounds
    case proportionalRemap(SnapshotFrame)  // Phase 4E: display missing, remapped proportionally to primary
    case safeZoneFallback(SnapshotFrame)
}

struct DisplayMapper {
    private static let safeMarginX: Double = 20.0
    private static let safeMarginY: Double = 20.0
    private static let estimatedMenuBarH: Double = 38.0
    private static let screenMatchTolerance: Double = 100.0

    static func mapFrame(
        _ frame: SnapshotFrame,
        displayInfo: DisplayInfo?,
        displayRelativeFrame: SnapshotFrame? = nil,
        currentScreens: [ScreenProxy]
    ) -> MappedFrame {
        guard !currentScreens.isEmpty else {
            return .safeZoneFallback(safeZone(width: frame.width, height: frame.height, screens: []))
        }
        if let info = displayInfo {
            return mapWithDisplayInfo(frame, info: info,
                                      displayRelativeFrame: displayRelativeFrame,
                                      screens: currentScreens)
        }
        return isFrameAccessible(frame, screens: currentScreens)
            ? .directUse(frame)
            : .safeZoneFallback(safeZone(width: frame.width, height: frame.height, screens: currentScreens))
    }

    static func resolvedFrame(from mapped: MappedFrame) -> SnapshotFrame {
        switch mapped {
        case .directUse(let f), .scaled(let f),
             .exactRestore(let f),
             .proportionalRemap(let f), .safeZoneFallback(let f): return f
        }
    }

    // MARK: - Private

    private static func mapWithDisplayInfo(
        _ frame: SnapshotFrame, info: DisplayInfo,
        displayRelativeFrame: SnapshotFrame?, screens: [ScreenProxy]
    ) -> MappedFrame {
        guard let matched = findScreen(matching: info, in: screens) else {
            if let relFrame = displayRelativeFrame,
               let remapped = remapProportionally(relFrame, onto: screens) {
                return .proportionalRemap(remapped)
            }
            return isFrameAccessible(frame, screens: screens)
                ? .directUse(frame)
                : .safeZoneFallback(safeZone(width: frame.width, height: frame.height, screens: screens))
        }

        // Phase 5E: exact restore — displayRelativeFrame × matched display bounds.
        // Takes priority over directUse/scaled because it correctly handles display origin changes.
        if let relFrame = displayRelativeFrame,
           let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 }) ?? screens.first {
            let restored = restoreExact(relFrame, onto: matched, primaryHeight: Double(primary.frame.height))
            if isFrameAccessible(restored, screens: screens) {
                return .exactRestore(restored)
            }
        }

        let boundsUnchanged = abs(matched.frame.width - info.bounds.width) < 1 &&
                              abs(matched.frame.height - info.bounds.height) < 1
        if boundsUnchanged { return .directUse(frame) }
        if let s = scaleX(frame, from: info.bounds, to: matched.frame),
           isFrameAccessible(s, screens: screens) {
            return .scaled(s)
        }
        return .safeZoneFallback(safeZone(width: frame.width, height: frame.height, screens: screens))
    }

    // Phase 5E: AX 좌표 역산 — computeDisplayRelativeFrame의 정확한 역변환.
    // displayAXOriginY = primaryHeight - screen.minY - screen.height (AX y-down, Cocoa y-up 변환)
    static func restoreExact(
        _ relFrame: SnapshotFrame,
        onto screen: ScreenProxy,
        primaryHeight: Double
    ) -> SnapshotFrame {
        let sx = Double(screen.frame.minX)
        let sy = Double(screen.frame.minY)
        let sw = Double(screen.frame.width)
        let sh = Double(screen.frame.height)
        let displayAXOriginY = primaryHeight - sy - sh
        return SnapshotFrame(
            x:      sx + relFrame.x * sw,
            y:      displayAXOriginY + relFrame.y * sh,
            width:  relFrame.width  * sw,
            height: relFrame.height * sh
        )
    }

    // rawID 우선 (재연결 후에도 동일 물리 display 식별), 실패 시 bounds-position fallback.
    private static func findScreen(matching info: DisplayInfo, in screens: [ScreenProxy]) -> ScreenProxy? {
        if let matched = screens.first(where: { $0.rawID == info.rawID }) {
            return matched
        }
        return screens.first {
            abs($0.frame.minX - info.bounds.x) < screenMatchTolerance &&
            abs($0.frame.minY - info.bounds.y) < screenMatchTolerance
        }
    }

    // Converts AX frame center to Cocoa screen space and checks reachability on any current display.
    // AX y (from primary top) → Cocoa y: primaryHeight - axY
    private static func isFrameAccessible(_ frame: SnapshotFrame, screens: [ScreenProxy]) -> Bool {
        guard let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
                         ?? screens.first else { return false }
        let centerX  = frame.x + frame.width / 2
        let centerNSY = Double(primary.frame.height) - (frame.y + frame.height / 2)
        let nsCenter = CGPoint(x: centerX, y: centerNSY)
        return screens.contains { $0.frame.contains(nsCenter) }
    }

    // Scales x proportionally to new screen width. Y is preserved (not affected by horizontal resolution change).
    private static func scaleX(_ frame: SnapshotFrame, from old: SnapshotFrame, to new: CGRect) -> SnapshotFrame? {
        guard old.width > 0 else { return nil }
        let relX = (frame.x - old.x) / old.width
        let newX = Double(new.minX) + relX * Double(new.width)
        return SnapshotFrame(x: newX, y: frame.y, width: frame.width, height: frame.height)
    }

    // displayRelativeFrame(normalized [0,1])을 주 화면 AX 좌표로 비례 변환.
    // 주 화면 AX origin = (0, 0) (primary: minX=0, minY=0).
    static func remapProportionally(_ relFrame: SnapshotFrame, onto screens: [ScreenProxy]) -> SnapshotFrame? {
        guard let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
                         ?? screens.first else { return nil }
        let sw = Double(primary.frame.width), sh = Double(primary.frame.height)
        guard sw > 0, sh > 0 else { return nil }
        let clampedX = max(0.0, min(relFrame.x, 1.0 - max(relFrame.width,  0)))
        let clampedY = max(0.0, min(relFrame.y, 1.0 - max(relFrame.height, 0)))
        let candidate = SnapshotFrame(
            x:      clampedX * sw,
            y:      clampedY * sh,
            width:  relFrame.width  * sw,
            height: relFrame.height * sh
        )
        return isFrameAccessible(candidate, screens: screens) ? candidate : nil
    }

    private static func safeZone(width: Double, height: Double, screens: [ScreenProxy]) -> SnapshotFrame {
        let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 }) ?? screens.first
        let menuBarH = primary.map { Double($0.frame.maxY - $0.visibleFrame.maxY) } ?? estimatedMenuBarH
        let safeY = max(menuBarH, estimatedMenuBarH) + safeMarginY
        return SnapshotFrame(x: safeMarginX, y: safeY, width: width, height: height)
    }
}
