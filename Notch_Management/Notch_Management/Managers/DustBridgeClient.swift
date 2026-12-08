import Foundation

// MARK: - DustBridgeClient

@MainActor
final class DustBridgeClient {

    private let processProvider: () -> Process?
    /// false면 `dust.event` 게시를 건너뛴다(아바타 Off). `control`은 항상 전달된다.
    private let eventsEnabled: () -> Bool

    init(
        processProvider: @escaping () -> Process?,
        eventsEnabled: @escaping () -> Bool = { true }
    ) {
        self.processProvider = processProvider
        self.eventsEnabled = eventsEnabled
    }

    func post(
        source: String,
        state: String,
        message: String = "",
        severity: String = "info",
        ttlMs: Int? = nil,
        sessionId: String? = nil,
        workspaceId: String? = nil,
        displayId: String? = nil,
        taskId: String? = nil,
        blocking: Bool = false,
        completed: Bool = false,
        workspaceContext: [String: Any]? = nil,
        actions: [[String: Any]] = []
    ) {
        guard eventsEnabled() else { return }
        guard let process = processProvider(), process.isRunning else { return }
        var payload: [String: Any] = [
            "type": "dust.event",
            "source": source,
            "state": state,
            "message": message,
            "severity": severity,
            "timestamp": Int(Date().timeIntervalSince1970 * 1000)
        ]
        if let ttlMs { payload["ttlMs"] = ttlMs }
        if let sessionId { payload["sessionId"] = sessionId }
        if let workspaceId { payload["workspaceId"] = workspaceId }
        if let displayId { payload["displayId"] = displayId }
        if let taskId { payload["taskId"] = taskId }
        if blocking { payload["blocking"] = true }
        if completed { payload["completed"] = true }
        if let workspaceContext, !workspaceContext.isEmpty { payload["workspaceContext"] = workspaceContext }
        if !actions.isEmpty { payload["actions"] = actions }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: data, encoding: .utf8) else {
            NSLog("[DustBridge] Failed to encode event: %@", state)
            return
        }
        line.append("\n")
        write(line)
    }

    func post(event: DustEvent) {
        let mapped = Self.map(event: event)
        post(
            source: "notch",
            state: mapped.state,
            message: mapped.message,
            severity: mapped.severity,
            ttlMs: mapped.ttlMs,
            blocking: mapped.blocking,
            completed: mapped.completed,
            actions: mapped.actions
        )
    }

    func postMemoryState(_ state: DustState) {
        let mapped = Self.map(memoryState: state)
        post(
            source: "notch",
            state: mapped.state,
            message: mapped.message,
            severity: mapped.severity,
            ttlMs: mapped.ttlMs
        )
    }

    func control(_ command: String, mode: String? = nil) {
        var payload: [String: Any] = [
            "type": "dust.control",
            "command": command
        ]
        if let mode, !mode.isEmpty { payload["mode"] = mode }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              var line = String(data: data, encoding: .utf8) else {
            NSLog("[DustBridge] Failed to encode control command: %@", command)
            return
        }
        line.append("\n")
        write(line)
    }

    private func write(_ line: String) {
        guard let input = processProvider()?.standardInput as? Pipe,
              let data = line.data(using: .utf8) else { return }
        do {
            try input.fileHandleForWriting.write(contentsOf: data)
        } catch {
            NSLog("[DustBridge] Write failed: %@", error.localizedDescription)
        }
    }

    private static func map(event: DustEvent) -> (
        state: String,
        message: String,
        severity: String,
        ttlMs: Int?,
        blocking: Bool,
        completed: Bool,
        actions: [[String: Any]]
    ) {
        switch event {
        case .hover:
            return ("Monitoring", "Dust hover interaction", "info", 1800, false, false, [])
        case .clapDetected:
            return ("Listening", "Clap detected", "info", 3000, false, false, [])
        case .listeningActive:
            return ("Listening", "Voice command listening", "info", 4000, false, false, [])
        case .commandExecuting:
            return ("Executing", "Automation command executing", "info", nil, false, false, [])
        case .commandSuccess:
            return ("Success", "Automation command completed", "success", 2500, false, true, [
                ["type": "openPanel", "label": "Open Notch", "panel": "systemInfo"]
            ])
        case .commandFailure:
            return ("Error", "Automation command failed", "error", 6000, true, false, [
                ["type": "openPanel", "label": "Open Notch", "panel": "systemInfo"],
                ["type": "retryOperation", "label": "Retry", "operation": "notchCommand"]
            ])
        case .restoreAvailable:
            return ("Idle", "Restore panel available", "info", 6000, false, false, [
                ["type": "openPanel", "label": "Open Restore Panel", "panel": "workspaceRestore"]
            ])
        case .restoring:
            return ("Restoring", "Restoring workspace", "info", nil, false, false, [])
        case .restoreCompleted:
            return ("Success", "Workspace restored", "success", 2500, false, true, [
                ["type": "openPanel", "label": "Open Restore Panel", "panel": "workspaceRestore"]
            ])
        }
    }

    private static func map(memoryState: DustState) -> (state: String, message: String, severity: String, ttlMs: Int?) {
        switch memoryState {
        case .serene, .idle:
            return ("Monitoring", memoryState.sublabel, "info", 4000)
        case .busy:
            return ("Monitoring", memoryState.sublabel, "info", 4000)
        case .stressed:
            return ("Warning", memoryState.sublabel, "warning", 6000)
        case .panic:
            return ("Error", memoryState.sublabel, "error", 6000)
        }
    }
}
