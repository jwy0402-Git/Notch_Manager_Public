import CoreGraphics
import Foundation

struct ScreenshotCaptureDiagnostics: Equatable {
    let timestamp: Date
    let scope: WindowCaptureScope
    let ownerPID: pid_t
    let focusedWindowID: CGWindowID?
    let focusedRole: String?
    let focusedSubrole: String?
    let windowIDs: [CGWindowID]
    let layers: [Int]
    let bounds: CGRect
    let accessibilityTrusted: Bool
    let failureReason: String?

    var summary: String {
        let ids = windowIDs.map(String.init).joined(separator: ", ")
        let layerText = layers.map(String.init).joined(separator: ", ")
        let role = [focusedRole, focusedSubrole].compactMap { $0 }.joined(separator: " / ")
        let frame = NSStringFromRect(bounds)
        if let failureReason {
            return "PID \(ownerPID) · 실패: \(failureReason)"
        }
        return "PID \(ownerPID) · ID [\(ids)] · Layer [\(layerText)]\n\(role) · \(frame)"
    }

    static func failure(
        scope: WindowCaptureScope,
        pid: pid_t,
        reason: String,
        accessibilityTrusted: Bool
    ) -> ScreenshotCaptureDiagnostics {
        ScreenshotCaptureDiagnostics(
            timestamp: Date(),
            scope: scope,
            ownerPID: pid,
            focusedWindowID: nil,
            focusedRole: nil,
            focusedSubrole: nil,
            windowIDs: [],
            layers: [],
            bounds: .zero,
            accessibilityTrusted: accessibilityTrusted,
            failureReason: reason
        )
    }
}
