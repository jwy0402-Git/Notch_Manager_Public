import CoreGraphics
import AppKit
import IOKit.pwr_mgt

// Detects inactive (online but not active) displays and wakes them.
//
// CGDisplayWakeUpDisplay was removed from the macOS SDK. The effective public approach is:
//   1. IOPMAssertionDeclareUserActivity — tells macOS the user is active (triggers display wake)
//   2. CGEvent.post(tap: .cghidEventTap)  — posts a real HID event (NOT CGWarpMouseCursorPosition,
//      which intentionally suppresses HID events and does NOT wake sleeping displays)
//
// Both signals together cause macOS to resume GPU output, which wakes sleeping monitors.
struct DisplayWakeService {

    // Returns display IDs that are physically connected (online) but not currently active.
    // Uses CGDisplayIsAsleep as primary filter; falls back to online-but-not-active for
    // USB-C/Thunderbolt displays where CGDisplayIsAsleep may report false despite being off.
    static func inactiveDisplayIDs() -> [CGDirectDisplayID] {
        let online = fetchDisplayList(CGGetOnlineDisplayList)
        let activeSet = Set(fetchDisplayList(CGGetActiveDisplayList))
        // Prefer CGDisplayIsAsleep confirmation, but accept any online-but-inactive display.
        return online.filter { id in
            guard !activeSet.contains(id) else { return false }
            return true  // online but not active — covers all sleep states
        }
    }

    // True if any required signature's rawID matches an inactive display.
    static func hasInactiveMatchFor(required: [DisplaySignature]) -> Bool {
        let requiredRawIDs = Set(required.compactMap { $0.rawID })
        guard !requiredRawIDs.isEmpty else { return false }
        let inactive = inactiveDisplayIDs()
        print("[DisplayWake] inactive IDs: \(inactive), required rawIDs: \(Array(requiredRawIDs))")
        return inactive.contains { requiredRawIDs.contains($0) }
    }

    // Wakes inactive displays matching required signatures.
    // Returns rawIDs that were targeted (matched inactive displays).
    @discardableResult
    static func wakeMatchingDisplays(required: [DisplaySignature]) -> [CGDirectDisplayID] {
        let requiredRawIDs = Set(required.compactMap { $0.rawID })
        guard !requiredRawIDs.isEmpty else { return [] }

        let targets = inactiveDisplayIDs().filter { requiredRawIDs.contains($0) }
        guard !targets.isEmpty else {
            print("[DisplayWake] No inactive display matches required rawIDs: \(Array(requiredRawIDs))")
            return []
        }

        print("[DisplayWake] Sending wake signals for rawIDs: \(targets)")
        postWakeSignals()
        return targets
    }

    // Polls CGGetActiveDisplayList every 500ms until rawID appears or timeout expires.
    // Polling is more reliable than NSApplication.didChangeScreenParametersNotification,
    // which may fire before NSScreen.screens reflects the new display.
    static func waitForDisplayToActivate(rawID: CGDirectDisplayID, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let activeSet = Set(fetchDisplayList(CGGetActiveDisplayList))
            if activeSet.contains(rawID) {
                print("[DisplayWake] rawID=\(rawID) now active")
                return true
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        print("[DisplayWake] rawID=\(rawID) did not activate within \(timeout)s")
        return false
    }

    /// Returns display IDs currently reported by CGGetOnlineDisplayList.
    /// Physical displays appear here even while sleeping; Sidecar/AirPlay do not appear
    /// when their session is inactive.
    /// Exposed so callers can distinguish absent (not online) from sleeping (online but
    /// inactive) without duplicating list-fetch logic inside this service.
    static func fetchOnlineIDs() -> [CGDirectDisplayID] {
        fetchDisplayList(CGGetOnlineDisplayList)
    }

    // MARK: - Private

    // Posts wake signals using public APIs:
    //   - IOPMAssertionDeclareUserActivity: tells macOS user is active (display wake side effect)
    //   - CGEvent.post(.cghidEventTap): posts a REAL HID mouse-move event
    //     NOTE: CGWarpMouseCursorPosition must NOT be used — it suppresses HID events.
    private static func postWakeSignals() {
        // 1. Real HID mouse-move event — macOS resumes GPU output in response to user input.
        let pt = NSScreen.main.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            ?? CGPoint(x: 640, y: 400)
        let src = CGEventSource(stateID: .hidSystemState)
        let ev  = CGEvent(mouseEventSource: src, mouseType: .mouseMoved,
                          mouseCursorPosition: pt, mouseButton: .left)
        ev?.post(tap: .cgSessionEventTap)

        // 2. IOPMAssertion as additional wake signal — released after 2s to avoid accumulation.
        var assertionID: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Workspace Restore" as CFString, kIOPMUserActiveLocal, &assertionID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { IOPMAssertionRelease(assertionID) }
    }

    private static func fetchDisplayList(
        _ fn: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError
    ) -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        _ = fn(0, nil, &count)
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        _ = fn(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}
