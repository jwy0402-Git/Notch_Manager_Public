// Phase A6 — RestoreDiagnostics: independent, always-live pipeline-stage checks.
// Never cached — evaluate() is a pure function of the values passed in, and
// run() re-reads every system API fresh each call. Surfaces exactly which
// stage failed instead of a single blanket "permission required" message.
import AppKit
import ApplicationServices

struct RestoreDiagnosticCheck: Identifiable, Equatable {
    enum Status: Equatable { case pass, fail, skipped }

    let id = UUID()
    let label: String
    let status: Status
    let detail: String?

    static func == (lhs: RestoreDiagnosticCheck, rhs: RestoreDiagnosticCheck) -> Bool {
        lhs.label == rhs.label && lhs.status == rhs.status && lhs.detail == rhs.detail
    }
}

struct RestoreDiagnosticsReport: Equatable {
    let checks: [RestoreDiagnosticCheck]

    var hasFailure: Bool { checks.contains { $0.status == .fail } }

    /// Console-friendly line dump, one line per check, ✓/✗/- prefixed.
    var consoleLines: [String] {
        checks.map { check in
            let mark = check.status == .pass ? "✓" : (check.status == .fail ? "✗" : "-")
            let suffix = check.detail.map { " (\($0))" } ?? ""
            return "\(mark) \(check.label)\(suffix)"
        }
    }
}

enum RestoreDiagnostics {

    /// Pure evaluation — takes already-read values so it's unit-testable without
    /// touching live AX/CG state. `windowCount` is nil when no plan exists yet.
    static func evaluate(
        accessibilityTrusted: Bool,
        screenRecordingGranted: Bool,
        snapshotLoaded: Bool,
        windowCount: Int?
    ) -> RestoreDiagnosticsReport {
        var checks: [RestoreDiagnosticCheck] = []

        checks.append(RestoreDiagnosticCheck(
            label: "Accessibility",
            status: accessibilityTrusted ? .pass : .fail,
            detail: "AXIsProcessTrusted=\(accessibilityTrusted)"
        ))

        // Not required by the current AX-based window restore pipeline — informational only.
        checks.append(RestoreDiagnosticCheck(
            label: "Screen Recording",
            status: screenRecordingGranted ? .pass : .skipped,
            detail: screenRecordingGranted ? nil : "not required for window restore"
        ))

        checks.append(RestoreDiagnosticCheck(
            label: "Display Snapshot Loaded",
            status: snapshotLoaded ? .pass : .skipped,
            detail: nil
        ))

        if let windowCount {
            checks.append(RestoreDiagnosticCheck(
                label: "Window Count",
                status: windowCount > 0 ? .pass : .fail,
                detail: "\(windowCount)"
            ))
        }

        return RestoreDiagnosticsReport(checks: checks)
    }

    /// Live wrapper — reads real system state fresh every call, then delegates to evaluate().
    static func run(plan: RestorePlan?, snapshotLoaded: Bool) -> RestoreDiagnosticsReport {
        let axTrusted = AXIsProcessTrusted()
        let screenOK: Bool = {
            guard #available(macOS 12.3, *) else { return false }
            return CGPreflightScreenCaptureAccess()
        }()
        return evaluate(
            accessibilityTrusted: axTrusted,
            screenRecordingGranted: screenOK,
            snapshotLoaded: snapshotLoaded,
            windowCount: plan?.intents.count
        )
    }

    /// Logs the report under the [Diagnostic] subsystem tag (see CLAUDE.md logging rules).
    static func log(_ report: RestoreDiagnosticsReport) {
        NSLog("[Diagnostic] ── Restore Diagnostic ──")
        for line in report.consoleLines {
            NSLog("[Diagnostic] %@", line)
        }
    }
}
