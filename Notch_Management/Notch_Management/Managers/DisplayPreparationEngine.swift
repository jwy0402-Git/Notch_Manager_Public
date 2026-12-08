import CoreGraphics
import AppKit
import Foundation

// DisplayPreparationEngine: blocking gate between "복원 시작" and RestoreEngine.execute().
//
// Responsibilities:
//   1. Re-evaluate current display topology (DisplayPreparation.evaluate — pure, unchanged)
//   2. Classify each missing display: sleeping physical / absent physical / virtual
//   3. Attempt appropriate preparation action per classification and policy level
//   4. Wait for topology to stabilize
//   5. Return a DisplayReadinessResult that the caller maps to proceed / user-action / abort
//
// RestoreEngine is never modified by this layer.
// DisplayPreparation.evaluate() is never modified by this layer.

// MARK: - AutomationLevel

/// Controls which automation techniques DisplayPreparationEngine may use.
/// Each level is strictly additive; publicSafe is the default and is App-Store safe.
enum AutomationLevel: String, Codable, CaseIterable {
    /// Public APIs only (CGGetOnlineDisplayList, IOPMAssertion, CGEvent HID).
    case publicSafe
    /// Adds read-only access to com.apple.sidecar-settings.plist for paired-iPad detection.
    case personalAssisted
    /// Adds subprocess delegation: `shortcuts run <name>` for Sidecar activation.
    /// Requires the user to pre-build a macOS Shortcut that activates Sidecar.
    case personalBestEffort

    var displayName: String {
        switch self {
        case .publicSafe:         return "기본 (공개 API만)"
        case .personalAssisted:   return "보조 (Sidecar 감지 포함)"
        case .personalBestEffort: return "최대 (Shortcut 위임 포함)"
        }
    }

    var displayDescription: String {
        switch self {
        case .publicSafe:         return "수면 중 모니터 깨우기만 시도합니다."
        case .personalAssisted:   return "페어링된 iPad를 감지하고 메시지에 이름을 표시합니다."
        case .personalBestEffort: return "Sidecar 활성화 Shortcut을 자동으로 실행합니다. (Stage 4)"
        }
    }
}

// MARK: - DisplayPreparationPolicy

struct DisplayPreparationPolicy: Codable {
    let automationLevel: AutomationLevel
    /// Name of a macOS Shortcut to invoke for Sidecar activation.
    /// Only used when automationLevel == .personalBestEffort.
    let sidecarShortcutName: String?
    /// Seconds to wait for a sleeping physical display to activate after a wake signal.
    let physicalWakeTimeout: TimeInterval
    /// Seconds to poll for a Sidecar display after the shortcut runs.
    let sidecarActivationTimeout: TimeInterval
    /// Seconds to wait for NSScreen/CGDisplay topology to stop changing before restore.
    let topologyStabilizationTimeout: TimeInterval
    /// Number of consecutive identical topology samples required before restore.
    let requiredStableTopologySamples: Int

    static let `default` = DisplayPreparationPolicy(
        automationLevel: .publicSafe,
        sidecarShortcutName: nil,
        physicalWakeTimeout: 8.0,
        sidecarActivationTimeout: 15.0,
        topologyStabilizationTimeout: 6.0,
        requiredStableTopologySamples: 3
    )

    init(
        automationLevel: AutomationLevel = .publicSafe,
        sidecarShortcutName: String? = nil,
        physicalWakeTimeout: TimeInterval = 8.0,
        sidecarActivationTimeout: TimeInterval = 15.0,
        topologyStabilizationTimeout: TimeInterval = 6.0,
        requiredStableTopologySamples: Int = 3
    ) {
        self.automationLevel                   = automationLevel
        self.sidecarShortcutName               = sidecarShortcutName
        self.physicalWakeTimeout               = physicalWakeTimeout
        self.sidecarActivationTimeout          = sidecarActivationTimeout
        self.topologyStabilizationTimeout      = topologyStabilizationTimeout
        self.requiredStableTopologySamples     = max(1, requiredStableTopologySamples)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        automationLevel              = try c.decodeIfPresent(AutomationLevel.self, forKey: .automationLevel)          ?? .publicSafe
        sidecarShortcutName          = try c.decodeIfPresent(String.self,          forKey: .sidecarShortcutName)
        physicalWakeTimeout          = try c.decodeIfPresent(TimeInterval.self,    forKey: .physicalWakeTimeout)      ?? 8.0
        sidecarActivationTimeout     = try c.decodeIfPresent(TimeInterval.self,    forKey: .sidecarActivationTimeout) ?? 15.0
        topologyStabilizationTimeout = try c.decodeIfPresent(TimeInterval.self,    forKey: .topologyStabilizationTimeout) ?? 6.0
        let stableSamples = try c.decodeIfPresent(Int.self, forKey: .requiredStableTopologySamples) ?? 3
        requiredStableTopologySamples = max(1, stableSamples)
    }
}

// MARK: - SidecarPairedDevice

/// Result of parsing com.apple.sidecar-settings.plist.
/// One value per iPad that has ever been paired with this Mac for Sidecar.
/// Used exclusively by classifyMissingDisplays when automationLevel >= .personalAssisted.
internal struct SidecarPairedDevice {
    let name: String?           // iPad display name, matches NSScreen.localizedName during Sidecar
    let deviceIdentifier: String? // hardware UUID from the plist; may differ from CGDisplay UUID
}

// MARK: - DisplayClassification

/// Intermediate result of classifyMissingDisplays().
/// One value is produced per missing display; it drives what action (if any) the engine takes.
///
/// The enum covers all four possible states across current and future stages:
///   - sleepingPhysical / absentPhysical: physical displays (Stage 2+)
///   - virtualSidecarPaired / virtualUnknown: Sidecar/AirPlay displays (Stage 3+ / Stage 4+)
enum DisplayClassification {
    /// rawID is in CGGetOnlineDisplayList but not CGGetActiveDisplayList.
    /// Cable is connected; display is sleeping. A wake attempt is appropriate.
    case sleepingPhysical(rawID: CGDirectDisplayID, signature: DisplaySignature)

    /// rawID is absent from CGGetOnlineDisplayList entirely.
    /// Cable is not connected — no software action is possible.
    case absentPhysical(signature: DisplaySignature)

    /// isPhysical == false and a matching entry was found in the Sidecar plist.
    /// Populated only when automationLevel >= .personalAssisted (Stage 3+).
    case virtualSidecarPaired(signature: DisplaySignature, iPadName: String?)

    /// isPhysical == false but plist was not read, not found, or no pairing entry matched.
    case virtualUnknown(signature: DisplaySignature)
}

// MARK: - DisplayReadinessResult

/// Outcome returned by DisplayPreparationEngine.prepare() to the caller (RestoreViewModel).
enum DisplayReadinessResult {
    /// All required displays are active. Caller may invoke RestoreEngine.execute().
    case ready

    /// Required displays are present; some optional displays are missing.
    /// profile.fallbackPolicy permits degraded restore, so execution may proceed.
    case degradedButProceed(summary: String)

    /// Engine attempted preparation but the display is still not active.
    /// Caller should surface the message and actionHint to the user; do NOT invoke RestoreEngine.
    case needsUserAction(message: String, actionHint: DisplayActionHint)

    /// A required display is missing and the policy does not allow degraded restore,
    /// OR the primary display is absent. RestoreEngine must NOT be invoked.
    case abort(message: String)
}

/// Concrete guidance for what the user should do to resolve a display readiness failure.
enum DisplayActionHint {
    case connectCable(displayName: String?)
    case enableSidecar
    case runShortcut(shortcutName: String)
    case none
}

// MARK: - DisplayPreparationProgress

/// Progress states published to the UI during DisplayPreparationEngine.prepare().
/// All cases are Equatable so SwiftUI animations can compare old vs. new state.
enum DisplayPreparationProgress: Equatable {
    case classifyingDisplays
    case wakingPhysical(displayName: String?, rawID: CGDirectDisplayID)
    case requestingSidecar(shortcutName: String)
    case waitingForDisplay(displayName: String?, secondsRemaining: Int)
    case stabilizingTopology(secondsRemaining: Int, stableSamples: Int, requiredSamples: Int)
    case revalidating
}

enum TopologyStabilizationResult {
    case stable(TopologyValidationResult)
    case timedOut(TopologyValidationResult)
}

internal struct ShortcutRunResult {
    let exitCode: Int32
    let stderr: String

    var succeeded: Bool { exitCode == 0 }
}

internal enum ShortcutListResult {
    case success([String])
    case failure(String)
}

// MARK: - DisplayPreparationEngine

struct DisplayPreparationEngine {

    // MARK: - Public entry point

    /// Blocking async gate: evaluates display topology, attempts preparation, re-evaluates,
    /// and returns a result that tells the caller whether to proceed with RestoreEngine.
    ///
    /// `progressHandler` is called on the MainActor for each UI-significant step so the
    /// caller can update its published phase without a separate DispatchQueue hop.
    static func prepare(
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> DisplayReadinessResult {

        // Step A: initial topology evaluation — pure, no side effects
        print("[DisplayPrep] prepare() — automationLevel=\(policy.automationLevel.rawValue) shortcut='\(policy.sidecarShortcutName ?? "nil")' sidecarRelevant=\(profile.sidecarRelevant.map(String.init) ?? "nil") stableSamples=\(policy.requiredStableTopologySamples) stableTimeout=\(policy.topologyStabilizationTimeout)s")
        await progressHandler(.classifyingDisplays)
        let initialResult = DisplayPreparation.evaluate(profile: profile)

        switch initialResult {
        case .exactMatch:
            return await resultAfterTopologyStabilization(
                profile: profile,
                policy: policy,
                classifications: [],
                progressHandler: progressHandler
            )

        case .degradedMatch where profile.fallbackPolicy != .exactOnly:
            // Optional displays missing but policy allows it — no preparation needed
            return await resultAfterTopologyStabilization(
                profile: profile,
                policy: policy,
                classifications: [],
                progressHandler: progressHandler
            )

        case .degradedMatch:
            // exactOnly policy treats any topology mismatch as a blocker
            return .abort(message: "디스플레이 토폴로지가 일치하지 않습니다 (exactOnly 정책).")

        case .abort(.primaryDisplayMissing):
            // Primary display absent — no software recovery is possible
            return .abort(message: "메인 모니터가 연결되지 않았습니다.")

        case .abort(.userCancelled):
            return .needsUserAction(message: "복원이 취소되었습니다.", actionHint: .none)

        case .abort(.requiredDisplayMissing):
            break  // → Steps B–E
        }

        // Step B: classify each missing required display
        // Inject live API results so unit tests can supply synthetic data instead.
        let onlineIDs   = Set(DisplayWakeService.fetchOnlineIDs())
        let inactiveIDs = Set(DisplayWakeService.inactiveDisplayIDs())

        // Stage 3: read paired Sidecar devices from plist when personalAssisted+.
        // Empty array is safe and falls back to .virtualUnknown for all virtual displays.
        let pairedSidecarDevices: [SidecarPairedDevice] = policy.automationLevel != .publicSafe
            ? readPairedSidecarDevices()
            : []

        let missingDisplays: [DisplaySignature]
        if case .abort(.requiredDisplayMissing(let sig)) = initialResult {
            // Current enum carries one sig; structured as array for future multi-display support
            missingDisplays = [sig]
        } else {
            missingDisplays = []
        }

        let classifications = classifyMissingDisplays(
            missingDisplays, policy: policy,
            onlineIDs: onlineIDs, inactiveIDs: inactiveIDs,
            pairedSidecarDevices: pairedSidecarDevices
        )

        for c in classifications {
            switch c {
            case .sleepingPhysical(let id, let sig):
                print("[DisplayPrep] classify: sleepingPhysical '\(sig.name ?? "?")' rawID=\(id)")
            case .absentPhysical(let sig):
                print("[DisplayPrep] classify: absentPhysical '\(sig.name ?? "?")' isPhysical=\(sig.isPhysical.map(String.init) ?? "nil")")
            case .virtualSidecarPaired(let sig, let iPad):
                print("[DisplayPrep] classify: virtualSidecarPaired '\(sig.name ?? "?")' iPad='\(iPad ?? "?")'")
            case .virtualUnknown(let sig):
                print("[DisplayPrep] classify: virtualUnknown '\(sig.name ?? "?")' isPhysical=\(sig.isPhysical.map(String.init) ?? "nil")")
            }
        }

        // Step C: act on sleeping physical displays
        let sleeping: [(rawID: CGDirectDisplayID, sig: DisplaySignature)] = classifications.compactMap {
            if case .sleepingPhysical(let id, let sig) = $0 { return (id, sig) }
            return nil
        }

        var wokenIDs: [CGDirectDisplayID] = []
        if !sleeping.isEmpty {
            await progressHandler(.wakingPhysical(
                displayName: sleeping[0].sig.name,
                rawID: sleeping[0].rawID
            ))
            wokenIDs = DisplayWakeService.wakeMatchingDisplays(required: sleeping.map { $0.sig })
        }

        // Stage 4: run Sidecar shortcut (personalBestEffort + shortcutName set).
        // Gate covers three cases:
        //   .virtualSidecarPaired — plist match (personalAssisted+)
        //   .virtualUnknown       — plist absent/unmatched; may still be Sidecar
        //   .absentPhysical where sidecarRelevant==true — isPhysical misdetection:
        //       Sidecar was active at snapshot time → stored as isPhysical==true
        //       → classified as absentPhysical at restore, even though no cable exists
        let sidecarCandidates: [DisplaySignature] = classifications.compactMap {
            switch $0 {
            case .virtualSidecarPaired(let sig, _):                          return sig
            case .virtualUnknown(let sig):                                   return sig
            case .absentPhysical(let sig) where profile.sidecarRelevant == true: return sig
            default:                                                          return nil
            }
        }
        if !sidecarCandidates.isEmpty,
           policy.automationLevel == .personalBestEffort,
           let shortcutName = policy.sidecarShortcutName, !shortcutName.isEmpty {
            print("[DisplayPrep] Stage 4: shortcut='\(shortcutName)' candidates=\(sidecarCandidates.count)")
            await progressHandler(.requestingSidecar(shortcutName: shortcutName))
            guard shortcutExists(shortcutName: shortcutName) else {
                print("[DisplayPrep] shortcut missing: '\(shortcutName)'")
                return .needsUserAction(
                    message: "AirPlay 미러링용 단축어가 설정되어 있지 않습니다.",
                    actionHint: .runShortcut(shortcutName: shortcutName)
                )
            }
            let runResult = runSidecarShortcut(shortcutName: shortcutName)
            guard runResult.succeeded else {
                return .needsUserAction(
                    message: shortcutFailureMessage(shortcutName: shortcutName, result: runResult),
                    actionHint: .runShortcut(shortcutName: shortcutName)
                )
            }
            let appeared = await waitForSidecarActivation(
                profile: profile,
                displayName: sidecarCandidates[0].name,
                timeout: policy.sidecarActivationTimeout,
                progressHandler: progressHandler
            )
            guard appeared else {
                return .needsUserAction(
                    message: "AirPlay 미러링 단축어는 실행됐지만 디스플레이가 감지되지 않았습니다.",
                    actionHint: .enableSidecar
                )
            }
        } else {
            if sidecarCandidates.isEmpty {
                print("[DisplayPrep] Stage 4 skip: no virtual/sidecar candidates (sidecarRelevant=\(profile.sidecarRelevant.map(String.init) ?? "nil"))")
            } else if policy.automationLevel != .personalBestEffort {
                print("[DisplayPrep] Stage 4 skip: automationLevel=\(policy.automationLevel.rawValue) (need personalBestEffort)")
            } else {
                print("[DisplayPrep] Stage 4 skip: sidecarShortcutName is nil/empty")
            }
        }

        // Step D: wait for each woken display to appear in CGGetActiveDisplayList
        for id in wokenIDs {
            let name = sleeping.first { $0.rawID == id }?.sig.name
            await progressHandler(.waitingForDisplay(
                displayName: name,
                secondsRemaining: Int(policy.physicalWakeTimeout)
            ))
            _ = await DisplayWakeService.waitForDisplayToActivate(rawID: id, timeout: policy.physicalWakeTimeout)
        }

        // Step E: re-evaluate only after topology has stopped changing.
        return await resultAfterTopologyStabilization(
            profile: profile,
            policy: policy,
            classifications: classifications,
            progressHandler: progressHandler
        )
    }

    private static func resultAfterTopologyStabilization(
        profile: WorkspaceProfile,
        policy: DisplayPreparationPolicy,
        classifications: [DisplayClassification],
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> DisplayReadinessResult {
        await progressHandler(.revalidating)
        let stabilization = await waitForTopologyStabilization(
            profile: profile,
            timeout: policy.topologyStabilizationTimeout,
            requiredStableSamples: policy.requiredStableTopologySamples,
            progressHandler: progressHandler
        )
        switch stabilization {
        case .stable(let result):
            return finalResult(from: result, profile: profile, classifications: classifications)
        case .timedOut:
            return .abort(message: "디스플레이 토폴로지가 안정화되지 않았습니다. 잠시 후 다시 시도해 주세요.")
        }
    }

    // MARK: - Step B: classify missing displays

    /// Classifies each missing display as sleeping / absent / virtual-paired / virtual-unknown.
    ///
    /// `onlineIDs`, `inactiveIDs`, and `pairedSidecarDevices` are explicit parameters (not read
    /// from live APIs inside) so unit tests can inject synthetic data without real hardware.
    ///
    /// Classification logic:
    ///   isPhysical == false + plist match   → virtualSidecarPaired (Stage 3+)
    ///   isPhysical == false + no plist      → virtualUnknown
    ///   rawID in inactiveIDs                → sleepingPhysical (online + not active)
    ///   rawID in onlineIDs only             → sleepingPhysical (online; edge-case for USB-C)
    ///   rawID absent from onlineIDs         → absentPhysical (cable not connected)
    ///   rawID == nil                        → absentPhysical (conservative; cannot verify)
    internal static func classifyMissingDisplays(
        _ missing: [DisplaySignature],
        policy: DisplayPreparationPolicy,
        onlineIDs: Set<CGDirectDisplayID>,
        inactiveIDs: Set<CGDirectDisplayID>,
        pairedSidecarDevices: [SidecarPairedDevice] = []
    ) -> [DisplayClassification] {
        missing.map { sig in
            if sig.isPhysical == false {
                // Stage 3: match against paired iPad devices from plist (personalAssisted+)
                if !pairedSidecarDevices.isEmpty {
                    if let match = pairedSidecarDevices.first(where: { sidecarDeviceMatches(sig, device: $0) }) {
                        return .virtualSidecarPaired(signature: sig, iPadName: match.name)
                    }
                }
                return .virtualUnknown(signature: sig)
            }
            // Physical display (isPhysical == true or nil for legacy snapshots)
            guard let id = sig.rawID else {
                return .absentPhysical(signature: sig)
            }
            if inactiveIDs.contains(id) || onlineIDs.contains(id) {
                return .sleepingPhysical(rawID: id, signature: sig)
            }
            return .absentPhysical(signature: sig)
        }
    }

    /// Returns true when a SidecarPairedDevice entry plausibly corresponds to a DisplaySignature.
    ///
    /// Matching strategy (in priority order):
    ///   1. Exact case-insensitive name match — most reliable; iPad name == display name in Sidecar
    ///   2. Contains check (either direction) — handles "(iPad)" suffix variations
    ///   3. deviceIdentifier vs sig.uuid — Sidecar CGDisplay UUID is not the hardware UUID,
    ///      so this rarely fires but covers edge cases where macOS surfaces the hardware ID
    private static func sidecarDeviceMatches(_ sig: DisplaySignature, device: SidecarPairedDevice) -> Bool {
        if let deviceName = device.name, let sigName = sig.name {
            if deviceName.caseInsensitiveCompare(sigName) == .orderedSame { return true }
            if deviceName.localizedCaseInsensitiveContains(sigName) ||
               sigName.localizedCaseInsensitiveContains(deviceName) { return true }
        }
        if let deviceID = device.deviceIdentifier, let sigUUID = sig.uuid,
           deviceID.caseInsensitiveCompare(sigUUID) == .orderedSame { return true }
        return false
    }

    // MARK: - Step E: map topology result to DisplayReadinessResult

    /// Pure mapping from a fresh TopologyValidationResult to a DisplayReadinessResult.
    /// `classifications` provides context about what was attempted for each missing display,
    /// which informs the user-facing message and action hint.
    internal static func finalResult(
        from result: TopologyValidationResult,
        profile: WorkspaceProfile,
        classifications: [DisplayClassification]
    ) -> DisplayReadinessResult {
        switch result {
        case .exactMatch:
            return .ready

        case .degradedMatch(_, let missing):
            guard profile.fallbackPolicy != .exactOnly else {
                return .abort(message: "디스플레이 토폴로지가 일치하지 않습니다 (exactOnly 정책).")
            }
            return .degradedButProceed(summary: missingDisplaysSummary(missing))

        case .abort(.primaryDisplayMissing):
            return .abort(message: "메인 모니터가 연결되지 않았습니다.")

        case .abort(.requiredDisplayMissing(let sig)):
            return .needsUserAction(
                message: userActionMessage(for: sig, classifications: classifications),
                actionHint: actionHint(for: sig, classifications: classifications)
            )

        case .abort(.userCancelled):
            return .needsUserAction(message: "복원이 취소되었습니다.", actionHint: .none)
        }
    }

    // MARK: - Stage 3: plist reader

    /// Reads ~/Library/Preferences/com.apple.sidecar-settings.plist and returns all
    /// paired iPad entries. Returns [] on any read/parse failure — callers treat [] as
    /// "no pairing data available" and fall back to .virtualUnknown.
    ///
    /// Structure varies across macOS versions; parser tries three known layouts:
    ///   1. { "devices": [{ "deviceName": "...", "deviceIdentifier": "..." }] }
    ///   2. { "recentDevices": [{ ... }] }
    ///   3. Flat dict (single device): { "deviceName": "...", "deviceIdentifier": "..." }
    internal static func readPairedSidecarDevices() -> [SidecarPairedDevice] {
        let url = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Preferences/com.apple.sidecar-settings.plist")
        guard let data = try? Data(contentsOf: url),
              let raw  = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = raw as? [String: Any] else {
            print("[DisplayPrep] Sidecar plist not found or unparseable: \(url.path)")
            return []
        }

        func device(from entry: [String: Any]) -> SidecarPairedDevice {
            let name = entry["deviceName"] as? String ?? entry["name"] as? String
            let id   = entry["deviceIdentifier"] as? String ?? entry["identifier"] as? String
            return SidecarPairedDevice(name: name, deviceIdentifier: id)
        }

        // Layout 1 / 2: array under a known key
        for key in ["devices", "recentDevices", "pairedDevices"] {
            if let entries = dict[key] as? [[String: Any]] {
                let result = entries.map(device(from:))
                print("[DisplayPrep] Sidecar plist '\(key)': \(result.compactMap(\.name))")
                return result
            }
        }

        // Layout 3: flat single-device dict
        if let name = dict["deviceName"] as? String ?? dict["name"] as? String {
            let result = [SidecarPairedDevice(
                name: name,
                deviceIdentifier: dict["deviceIdentifier"] as? String
            )]
            print("[DisplayPrep] Sidecar plist flat entry: \(result.compactMap(\.name))")
            return result
        }

        print("[DisplayPrep] Sidecar plist found but no device entries recognised (keys: \(dict.keys.sorted()))")
        return []
    }

    // MARK: - Stage 4: Shortcut delegation

    /// Launches `shortcuts run <name>` and waits for its exit status.
    /// Uses the same Process pattern as SystemControlManager.
    /// stderr is captured so caller can distinguish execution failure from display timeout.
    @discardableResult
    internal static func runSidecarShortcut(shortcutName: String) -> ShortcutRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", shortcutName]
        process.standardOutput = FileHandle.nullDevice

        let stderrPipe = Pipe()
        process.standardError = stderrPipe

        do {
            try process.run()
            print("[DisplayPrep] shortcuts run '\(shortcutName)' launched (pid=\(process.processIdentifier))")
            process.waitUntilExit()
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let stderr = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let code = process.terminationStatus
            if code == 0 {
                print("[DisplayPrep] shortcuts '\(shortcutName)' exited 0 (success)")
            } else {
                print("[DisplayPrep] shortcuts '\(shortcutName)' exited \(code) stderr='\(stderr)'")
            }
            return ShortcutRunResult(exitCode: code, stderr: stderr)
        } catch {
            print("[DisplayPrep] shortcuts run '\(shortcutName)' failed to launch: \(error)")
            return ShortcutRunResult(exitCode: -1, stderr: String(describing: error))
        }
    }

    internal static func shortcutExists(shortcutName: String) -> Bool {
        switch availableShortcutNames() {
        case .success(let names):
            let exists = shortcutNames(names, contain: shortcutName)
            print("[DisplayPrep] shortcuts list count=\(names.count) contains='\(shortcutName)' -> \(exists)")
            return exists
        case .failure(let error):
            print("[DisplayPrep] shortcuts list failed: \(error)")
            return false
        }
    }

    internal static func availableShortcutNames() -> ShortcutListResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["list"]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
            let output = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            guard process.terminationStatus == 0 else {
                return .failure(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return .success(parseShortcutList(output))
        } catch {
            return .failure(String(describing: error))
        }
    }

    internal static func parseShortcutList(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    internal static func shortcutNames(_ names: [String], contain shortcutName: String) -> Bool {
        let target = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        return names.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == target }
    }

    /// Polls DisplayPreparation.evaluate() every second until the Sidecar display appears
    /// (topology resolves to exactMatch or degradedMatch) or `timeout` expires.
    /// Updates the UI with a live countdown via `progressHandler`.
    internal static func waitForSidecarActivation(
        profile: WorkspaceProfile,
        displayName: String?,
        timeout: TimeInterval,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let secsRemaining = max(0, Int(deadline.timeIntervalSinceNow))
            await progressHandler(.waitingForDisplay(
                displayName: displayName,
                secondsRemaining: secsRemaining
            ))
            let result = DisplayPreparation.evaluate(profile: profile)
            let resolved: Bool
            switch result {
            case .exactMatch, .degradedMatch: resolved = true
            default:                          resolved = false
            }
            print("[DisplayPrep] Sidecar poll '\(displayName ?? "?")' \(secsRemaining)s left — resolved=\(resolved)")
            if resolved {
                print("[DisplayPrep] Sidecar '\(displayName ?? "?")' appeared — topology resolved")
                return true
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        print("[DisplayPrep] Sidecar activation timed out after \(timeout)s")
        return false
    }

    /// Waits until the sampled display topology has the same fingerprint for N consecutive polls.
    /// Uses NSScreen-derived signatures only; no private APIs or GUI automation are involved.
    internal static func waitForTopologyStabilization(
        profile: WorkspaceProfile,
        timeout: TimeInterval,
        requiredStableSamples: Int,
        progressHandler: @MainActor @escaping (DisplayPreparationProgress) -> Void
    ) async -> TopologyStabilizationResult {
        let requiredSamples = max(1, requiredStableSamples)
        let deadline = Date().addingTimeInterval(timeout)
        var previousFingerprint: String?
        var stableSamples = 0
        var sampleIndex = 0
        var lastResult = DisplayPreparation.evaluate(profile: profile)

        while Date() < deadline {
            sampleIndex += 1
            let displays = NSScreen.screens.map(\.displaySignature)
            let fingerprint = topologyFingerprint(for: displays)
            lastResult = DisplayPreparation.evaluate(profile: profile, against: displays)

            if fingerprint == previousFingerprint {
                stableSamples += 1
            } else {
                stableSamples = 1
                logTopologyChange(
                    sampleIndex: sampleIndex,
                    fingerprint: fingerprint,
                    displays: displays
                )
            }

            let secondsRemaining = max(0, Int(deadline.timeIntervalSinceNow.rounded(.up)))
            await progressHandler(.stabilizingTopology(
                secondsRemaining: secondsRemaining,
                stableSamples: stableSamples,
                requiredSamples: requiredSamples
            ))
            print("[DisplayPrep] topology stable sample \(stableSamples)/\(requiredSamples) result=\(describe(lastResult))")

            if stableSamples >= requiredSamples {
                print("[DisplayPrep] topology stabilized after \(sampleIndex) sample(s)")
                return .stable(lastResult)
            }

            previousFingerprint = fingerprint
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        print("[DisplayPrep] topology stabilization timed out after \(timeout)s")
        return .timedOut(lastResult)
    }

    nonisolated internal static func topologyFingerprint(for displays: [DisplaySignature]) -> String {
        displays.map(displayFingerprint).sorted().joined(separator: "|")
    }

    nonisolated internal static func displayFingerprint(_ sig: DisplaySignature) -> String {
        [
            sig.rawID.map(String.init) ?? "raw:nil",
            sig.uuid ?? "uuid:nil",
            sig.name ?? "name:nil",
            format(sig.widthPts),
            format(sig.heightPts),
            format(sig.scaleFactor),
            format(sig.frameOriginX),
            format(sig.frameOriginY),
            sig.isPhysical.map(String.init) ?? "physical:nil"
        ].joined(separator: ",")
    }

    // MARK: - Private helpers

    private static func logTopologyChange(
        sampleIndex: Int,
        fingerprint: String,
        displays: [DisplaySignature]
    ) {
        let summary = displays.map { sig in
            "\(sig.name ?? "?")[raw=\(sig.rawID.map(String.init) ?? "nil"), \(format(sig.widthPts))x\(format(sig.heightPts)), origin=\(format(sig.frameOriginX)),\(format(sig.frameOriginY))]"
        }.joined(separator: "; ")
        print("[DisplayPrep] topology sample \(sampleIndex) changed fp=\(fingerprint.hashValue) displays=\(summary)")
    }

    private static func describe(_ result: TopologyValidationResult) -> String {
        switch result {
        case .exactMatch(let matched):
            return "exactMatch(\(matched.count))"
        case .degradedMatch(let matched, let missing):
            return "degradedMatch(matched=\(matched.count), missing=\(missing.count))"
        case .abort(let reason):
            return "abort(\(describe(reason)))"
        }
    }

    private static func describe(_ reason: TopologyAbortReason) -> String {
        switch reason {
        case .primaryDisplayMissing:
            return "primaryDisplayMissing"
        case .requiredDisplayMissing(let sig):
            return "requiredDisplayMissing(\(sig.name ?? sig.rawID.map(String.init) ?? "?"))"
        case .userCancelled:
            return "userCancelled"
        }
    }

    nonisolated private static func format(_ value: Double?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.2f", value)
    }

    private static func missingDisplaysSummary(_ missing: [DisplaySignature]) -> String {
        let virtualCount  = missing.filter { $0.isPhysical == false }.count
        let physicalCount = missing.count - virtualCount
        var parts: [String] = []
        if physicalCount > 0 { parts.append("외부 모니터 \(physicalCount)개") }
        if virtualCount  > 0 { parts.append("Sidecar/AirPlay \(virtualCount)개") }
        let detail = parts.isEmpty ? "디스플레이 \(missing.count)개" : parts.joined(separator: " + ")
        return "\(detail) 미연결 상태로 복원됩니다."
    }

    private static func shortcutFailureMessage(
        shortcutName: String,
        result: ShortcutRunResult
    ) -> String {
        let detail = result.stderr.isEmpty ? "종료 코드 \(result.exitCode)" : result.stderr
        return "AirPlay 미러링 단축어 '\(shortcutName)' 실행에 실패했습니다. \(detail)"
    }

    private static func actionHint(
        for sig: DisplaySignature,
        classifications: [DisplayClassification]
    ) -> DisplayActionHint {
        for c in classifications {
            switch c {
            case .sleepingPhysical(_, let s) where s == sig:
                // Wake was attempted but display still didn't appear — cable may be loose
                return .connectCable(displayName: sig.name)
            case .absentPhysical(let s) where s == sig:
                return .connectCable(displayName: sig.name)
            case .virtualSidecarPaired(let s, _) where s == sig:
                return .enableSidecar
            case .virtualUnknown(let s) where s == sig:
                return .enableSidecar
            default:
                continue
            }
        }
        return .none
    }

    private static func userActionMessage(
        for sig: DisplaySignature,
        classifications: [DisplayClassification]
    ) -> String {
        let name = sig.name ?? "알 수 없는 모니터"
        for c in classifications {
            switch c {
            case .sleepingPhysical(_, let s) where s == sig:
                return "'\(name)'이 깨어나지 않았습니다. 모니터 전원 상태를 확인해 주세요."
            case .absentPhysical(let s) where s == sig:
                return "'\(name)' 케이블이 연결되지 않았습니다. 연결 후 다시 시도해 주세요."
            case .virtualSidecarPaired(let s, let iPadName) where s == sig:
                return "\(iPadName ?? "iPad")를 Sidecar로 연결한 후 다시 시도해 주세요."
            case .virtualUnknown(let s) where s == sig:
                return "'\(name)'을 Sidecar 또는 AirPlay로 연결한 후 다시 시도해 주세요."
            default:
                continue
            }
        }
        return "'\(name)' 연결 후 다시 시도해 주세요."
    }
}
