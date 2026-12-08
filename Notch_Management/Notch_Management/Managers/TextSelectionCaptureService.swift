import AppKit
import CoreGraphics
import Foundation

enum TextSelectionCaptureError: LocalizedError, Equatable {
    case accessibilityPermissionRequired
    case targetApplicationUnavailable
    case modifierKeysStillPressed
    case noSelectedText

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionRequired:
            return "선택 텍스트를 가져오려면 손쉬운 사용 권한이 필요합니다."
        case .targetApplicationUnavailable:
            return "텍스트를 선택한 앱을 찾지 못했습니다."
        case .modifierKeysStillPressed:
            return "단축키에서 손을 뗀 뒤 다시 시도해 주세요."
        case .noSelectedText:
            return "선택된 텍스트를 찾지 못했습니다."
        }
    }
}

struct TextCaptureTarget: Equatable {
    let pid: pid_t
    let appName: String
    let bundleID: String?
}

struct TextAccessibilityMatch: Equatable {
    let text: String
    let method: TextCaptureMethod
}

struct CapturedSelection: Equatable {
    let text: String
    let method: TextCaptureMethod
    let sourceApp: String
    let sourceBundleID: String?
    let capturedAt: Date
}

@MainActor
protocol TextAccessibilityProviding {
    func selectedText(for target: TextCaptureTarget) -> TextAccessibilityMatch?
}

@MainActor
protocol TextClipboardCapturing {
    func captureSelectedText(
        from target: TextCaptureTarget,
        timeout: TimeInterval,
        triggerKeyCode: CGKeyCode?
    ) async throws -> String
}

@MainActor
final class TextSelectionCaptureService {
    private let permissionCheck: () -> Bool
    private let targetProvider: () -> TextCaptureTarget?
    private let accessibilityProvider: TextAccessibilityProviding
    private let clipboardProvider: TextClipboardCapturing
    private let now: () -> Date

    init(
        permissionCheck: @escaping () -> Bool = { AXIsProcessTrusted() },
        targetProvider: (() -> TextCaptureTarget?)? = nil,
        accessibilityProvider: TextAccessibilityProviding? = nil,
        clipboardProvider: TextClipboardCapturing? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.permissionCheck = permissionCheck
        self.targetProvider = targetProvider ?? { Self.frontmostTarget() }
        self.accessibilityProvider = accessibilityProvider ?? SystemTextAccessibilityProvider()
        self.clipboardProvider = clipboardProvider ?? ClipboardTextCaptureProvider()
        self.now = now
    }

    func captureSelectedText(
        timeout: TimeInterval = 1.1,
        triggerKeyCode: CGKeyCode? = nil
    ) async throws -> CapturedSelection {
        guard permissionCheck() else {
            NSLog("[TextCapture] blocked reason=accessibilityPermission")
            throw TextSelectionCaptureError.accessibilityPermissionRequired
        }
        guard let target = targetProvider() else {
            NSLog("[TextCapture] blocked reason=noTarget")
            throw TextSelectionCaptureError.targetApplicationUnavailable
        }

        NSLog("[TextCapture] started app=%@ pid=%d", target.appName, target.pid)
        if let match = accessibilityProvider.selectedText(for: target), isUsable(match.text) {
            NSLog("[TextCapture] success method=%@ length=%d", match.method.rawValue, match.text.count)
            return captured(match.text, method: match.method, target: target)
        }

        NSLog("[TextCapture] AX unavailable; starting clipboard fallback")
        let text = try await clipboardProvider.captureSelectedText(
            from: target,
            timeout: timeout,
            triggerKeyCode: triggerKeyCode
        )
        guard isUsable(text) else { throw TextSelectionCaptureError.noSelectedText }
        NSLog("[TextCapture] success method=%@ length=%d", TextCaptureMethod.clipboardFallback.rawValue, text.count)
        return captured(text, method: .clipboardFallback, target: target)
    }

    private func captured(
        _ text: String,
        method: TextCaptureMethod,
        target: TextCaptureTarget
    ) -> CapturedSelection {
        CapturedSelection(
            text: text,
            method: method,
            sourceApp: target.appName,
            sourceBundleID: target.bundleID,
            capturedAt: now()
        )
    }

    private func isUsable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func frontmostTarget() -> TextCaptureTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return TextCaptureTarget(
            pid: app.processIdentifier,
            appName: app.localizedName ?? app.bundleIdentifier ?? "알 수 없는 앱",
            bundleID: app.bundleIdentifier
        )
    }
}
