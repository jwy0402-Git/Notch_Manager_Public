import AppKit
import Darwin
import Foundation

final class DustCompanionProcessIO {
    let inputPipe = Pipe()
    let outputPipe = Pipe()

    func configure(_ process: Process) {
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
    }

    func stopReading() {
        outputPipe.fileHandleForReading.readabilityHandler = nil
    }
}

// MARK: - DustCompanionController

@MainActor
final class DustCompanionController {

    /// 아바타 Off 설정. 키 이름은 기존 영속값과의 호환을 위해 유지한다 (true = 아바타 Off).
    /// Off여도 프로세스는 메뉴바 Coding Quota의 사용량 수집기로 계속 실행된다.
    private static let disabledDefaultsKey = "dustCompanionDisabled_v1"
    /// Electron 쪽 `DustAvatarPresence`가 읽는 초기 아바타 상태 ("0" = Off).
    static let avatarEnabledEnvironmentKey = "DUST_AVATAR_ENABLED"
    private let defaults: UserDefaults
    private var process: Process?
    private var processIO: DustCompanionProcessIO?
    private var stdoutBuffer = ""

    /// 프로세스 조회·신호 경계. 테스트에서 Fake로 교체할 수 있다.
    private let signaling: CompanionProcessSignaling
    /// spawn한 프로세스 신원의 영속 저장소.
    private let identityStore: CompanionIdentityStore
    /// 정상 종료 → timeout → 강제 종료 순서를 담당한다.
    private let reaper: CompanionProcessReaper

    var onOpenPanel: ((String?) -> Void)?
    var onRetryOperation: ((String?) -> Void)?
    var onStatusChanged: (() -> Void)?
    /// 아바타 전용 이벤트(hover·메모리·워크스페이스 등)는 아바타가 켜져 있을 때만 보낸다.
    /// control 명령(avatarOn/avatarOff 등)은 이 게이트와 무관하게 전달된다.
    private(set) lazy var bridge = DustBridgeClient(
        processProvider: { [weak self] in self?.process },
        eventsEnabled: { [weak self] in self?.isAvatarEnabled ?? false }
    )

    init(
        signaling: CompanionProcessSignaling = DarwinProcessSignaling(),
        identityStore: CompanionIdentityStore = CompanionIdentityStore(fileURL: CompanionIdentityStore.defaultURL()),
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.signaling = signaling
        self.identityStore = identityStore
        self.reaper = CompanionProcessReaper(signaling: signaling)
    }

    var isRunning: Bool {
        process?.isRunning == true
    }

    var isUserDisabled: Bool {
        defaults.bool(forKey: Self.disabledDefaultsKey)
    }

    var isAvatarEnabled: Bool { !isUserDisabled }

    /// 아바타가 실제로 화면에 떠 있는 상태 — 아바타 전용 소비(메모리 폴링 등)의 기준.
    var isAvatarActive: Bool { isRunning && isAvatarEnabled }

    func startIfAvailable() {
        NSLog("[Dust] startIfAvailable entered")
        guard process == nil || process?.isRunning == false else {
            NSLog("[Dust] already running (pid %d) — skip", process?.processIdentifier ?? -1)
            return
        }
        // 아바타 Off여도 기동한다 — 메뉴바 Coding Quota의 사용량 수집기가 이 프로세스 안에 있다.
        // Off 상태는 환경 변수로 전달돼 아바타 창·관측을 만들지 않는다.
        // 부작용 기동 판단은 LaunchPolicy가 단일 소유자다.
        // 테스트/UI 테스트 런타임과 환경 변수 오버라이드를 함께 판정한다.
        // (오버라이드 키는 LaunchPolicy.disableCompanionEnvironmentKey 참조)
        guard LaunchPolicy.allowsCompanionProcess() else {
            NSLog("[Dust] companion spawn blocked by LaunchPolicy (mode: %@)",
                  LaunchPolicy.current.rawValue)
            return
        }
        guard let companionURL = Self.resolveCompanionDirectory() else {
            NSLog("[Dust] companion directory not found — aborting")
            return
        }
        NSLog("[Dust] resolved path: %@", companionURL.path)

        let electronModule = companionURL.appendingPathComponent("node_modules/electron")
        guard FileManager.default.fileExists(atPath: electronModule.path) else {
            NSLog("[Dust] electron dependency missing. Run `npm install` in %@", companionURL.path)
            return
        }

        // 비정상 종료(Xcode Stop, force quit 등)로 남은 이전 Electron 프로세스가
        // app.requestSingleInstanceLock()을 쥐고 있으면 새 프로세스가 즉시 자체 종료된다
        // (Dust가 "호출은 되는데 아바타가 안 뜨는" 것처럼 보이는 원인). spawn 직전에 정리한다.
        reapRecordedCompanion()

        let processIO = DustCompanionProcessIO()
        let next = Process()
        // GUI(Finder/LaunchServices)로 실행된 앱은 launchd 최소 PATH만 받아
        // `/usr/bin/env npm`이 npm을 못 찾는다(exit 127). 따라서 PATH에 의존하지 않도록
        // 로컬 node_modules의 Electron 바이너리를 직접 실행한다.
        if let electronBinary = Self.resolveElectronBinary(in: electronModule) {
            next.executableURL = electronBinary
            next.arguments = [companionURL.path]
            NSLog("[Dust] launching electron binary: %@ %@", electronBinary.path, companionURL.path)
        } else {
            // 폴백: Electron 바이너리를 못 찾으면 PATH를 보강해 npm start 시도
            next.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            next.arguments = ["npm", "start", "--silent"]
            NSLog("[Dust] electron binary not found — falling back to `npm start`")
        }
        // node/npm/electron 헬퍼가 필요로 할 수 있는 PATH를 보강(homebrew/usr-local 포함)
        next.environment = Self.augmentedEnvironment(avatarEnabled: isAvatarEnabled)
        NSLog("[Dust] avatar %@", isAvatarEnabled ? "on" : "off (quota collector only)")
        next.currentDirectoryURL = companionURL
        processIO.configure(next)
        next.terminationHandler = { [weak self] process in
            NSLog("[Dust] process terminated (status %d)", process.terminationStatus)
            DispatchQueue.main.async {
                self?.handleProcessTerminated()
            }
        }

        do {
            try next.run()
            self.process = next
            self.processIO = processIO
            // spawn한 신원을 즉시 남긴다 — 앱이 비정상 종료되어도 다음 실행에서
            // 이 프로세스만 정확히 정리할 수 있다.
            if let identity = signaling.identity(pid: next.processIdentifier) {
                identityStore.save(identity)
            }
            attachStdout(processIO.outputPipe)
            bridge.post(source: "notch", state: "Idle", message: "Notch_Manager connected", ttlMs: 2500)
            NSLog("[Dust] process spawned (pid %d)", next.processIdentifier)
            onStatusChanged?()
        } catch {
            NSLog("[Dust] spawn failed: %@", error.localizedDescription)
            onStatusChanged?()
        }
    }

    /// 이전 실행에서 우리가 spawn해 둔 컴패니언이 남아 있으면 정리한다.
    ///
    /// Electron의 `requestSingleInstanceLock()`을 쥔 잔존 프로세스가 있으면 새 프로세스가
    /// 즉시 자체 종료되므로(= "호출은 되는데 아바타가 안 뜬다"), spawn 직전에 반드시 정리해야 한다.
    ///
    /// 이전 구현은 `pgrep -f <companionPath>`로 커맨드라인에 해당 경로가 포함된 **모든**
    /// 프로세스를 죽였다. 같은 경로에서 작업 중인 셸·에디터·빌드 프로세스까지 매칭되는 위험이 있었다.
    /// 이제는 spawn 시점에 기록해 둔 PID + 시작 시각으로 **우리가 만든 그 프로세스만** 종료한다.
    private func reapRecordedCompanion() {
        guard let recorded = identityStore.load() else { return }
        // 현재 추적 중인 프로세스라면 정리 대상이 아니다.
        if let live = process, live.isRunning, live.processIdentifier == recorded.pid { return }

        let outcome = reaper.terminate(recorded: recorded)
        switch outcome {
        case .alreadyGone:
            identityStore.clear()
        case .identityMismatch:
            // PID가 재사용됐다 — 무관한 프로세스이므로 신호를 보내지 않았다.
            NSLog("[Dust] recorded pid %d was reused by another process — not signalling", recorded.pid)
            identityStore.clear()
        case .exitedGracefully(let seconds):
            NSLog("[Dust] orphan pid %d exited after SIGTERM (%.2fs)", recorded.pid, seconds)
            identityStore.clear()
        case .forced(let seconds):
            NSLog("[Dust] orphan pid %d did not exit after SIGTERM — SIGKILL (%.2fs)", recorded.pid, seconds)
            identityStore.clear()
        case .failed:
            NSLog("[Dust] orphan pid %d survived SIGKILL — leaving record for next attempt", recorded.pid)
        }
    }

    /// 로컬 node_modules의 Electron 실행 바이너리 경로를 해석한다.
    /// path.txt(있으면) → 알려진 dist 경로 순으로 시도한다.
    private static func resolveElectronBinary(in electronModule: URL) -> URL? {
        let fm = FileManager.default
        let distURL = electronModule.appendingPathComponent("dist")
        // 1) path.txt 기반 (electron 패키지 표준): dist 기준 상대 경로가 들어있다
        let pathTxt = electronModule.appendingPathComponent("path.txt")
        if let rel = try? String(contentsOf: pathTxt, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !rel.isEmpty {
            let candidate = distURL.appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        // 2) 알려진 고정 경로
        let known = distURL.appendingPathComponent("Electron.app/Contents/MacOS/Electron")
        if fm.isExecutableFile(atPath: known.path) { return known }
        return nil
    }

    /// 현재 환경의 PATH에 homebrew/usr-local을 보강한 환경 사전을 반환한다.
    private static func augmentedEnvironment(avatarEnabled: Bool) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env[avatarEnabledEnvironmentKey] = avatarEnabled ? "1" : "0"
        let extras = ["/opt/homebrew/bin", "/usr/local/bin"]
        let current = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let missing = extras.filter { !current.split(separator: ":").contains(Substring($0)) }
        env["PATH"] = (missing + [current]).joined(separator: ":")
        return env
    }

    func stop() {
        guard let process else { return }
        if process.isRunning {
            // 정상 종료(SIGTERM) → grace period → 강제 종료(SIGKILL).
            // Process.terminate()는 SIGTERM만 보내고 끝나므로, 응답하지 않는 Electron이
            // 남아 다음 실행의 single-instance lock을 막는 것을 방지한다.
            if let identity = signaling.identity(pid: process.processIdentifier) {
                let outcome = reaper.terminate(recorded: identity)
                if case .failed = outcome {
                    NSLog("[Dust] pid %d survived SIGKILL", identity.pid)
                }
            } else {
                process.terminate()
            }
            identityStore.clear()
            return
        }
        identityStore.clear()
        handleProcessTerminated()
    }

    private func handleProcessTerminated() {
        processIO?.stopReading()
        // 자연 종료된 프로세스의 신원 기록은 더 이상 유효하지 않다.
        identityStore.clear()
        process = nil
        processIO = nil
        stdoutBuffer = ""
        onStatusChanged?()
    }

    /// 아바타 On. 실행 중이면 프로세스를 유지한 채 아바타만 다시 띄운다.
    func enable() {
        defaults.set(false, forKey: Self.disabledDefaultsKey)
        applyAvatarSetting()
    }

    /// 아바타 Off. 프로세스를 종료하지 않는다 — 종료하면 메뉴바 Coding Quota 수집까지 멈춘다.
    /// 아바타 창·렌더러·관측 폴링만 Electron 쪽에서 내려간다.
    func disable() {
        defaults.set(true, forKey: Self.disabledDefaultsKey)
        applyAvatarSetting()
    }

    private func applyAvatarSetting() {
        guard isRunning else {
            // 수집기가 내려가 있으면 현재 설정(On/Off)으로 기동한다.
            startIfAvailable()
            return
        }
        bridge.control(isAvatarEnabled ? "avatarOn" : "avatarOff")
        NSLog("[Dust] avatar %@ requested", isAvatarEnabled ? "on" : "off")
    }

    func restart() {
        defaults.set(false, forKey: Self.disabledDefaultsKey)
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            Task { @MainActor in self?.startIfAvailable() }
        }
    }

    func openDashboard() {
        if !isAvatarActive {
            enable()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                Task { @MainActor in self?.bridge.control("openDashboard") }
            }
            return
        }
        bridge.control("openDashboard")
    }

    func beginScreenshotCapture(mode: ScreenshotCaptureMode) {
        guard isAvatarActive else { return }
        bridge.control("beginScreenshotCapture", mode: mode.rawValue)
    }

    func endScreenshotCapture(mode: ScreenshotCaptureMode) {
        guard isAvatarActive else { return }
        bridge.control("endScreenshotCapture", mode: mode.rawValue)
    }

    func status() -> DustCompanionStatus {
        DustCompanionStatus(
            isEnabled: !isUserDisabled,
            isRunning: isRunning,
            pid: process?.isRunning == true ? process?.processIdentifier : nil
        )
    }

    private func attachStdout(_ pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let controller = self else { return }
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                controller.handleStdout(text)
            }
        }
    }

    private func handleStdout(_ text: String) {
        stdoutBuffer.append(text)
        while let newlineRange = stdoutBuffer.range(of: "\n") {
            let line = String(stdoutBuffer[..<newlineRange.lowerBound])
            stdoutBuffer.removeSubrange(...newlineRange.lowerBound)
            handleStdoutLine(line)
        }
    }

    private func handleStdoutLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let data = trimmed.data(using: .utf8),
              let command = try? JSONDecoder().decode(DustActionCommand.self, from: data),
              command.type == "dust.action" else {
            NSLog("[DustCompanion:stdout] %@", trimmed)
            return
        }
        route(action: command.action)
    }

    private func route(action: DustActionPayload) {
        switch action.type {
        case "focusWindow":
            focusWindow(action)
        case "openApp":
            openApp(bundleId: action.bundleId ?? action.target)
        case "openPanel":
            onOpenPanel?(action.panel)
        case "retryOperation":
            onRetryOperation?(action.operation)
        case "revealSource":
            revealSource(action)
        default:
            NSLog("[DustCompanion] Unknown action: %@", action.type)
        }
    }

    private func focusWindow(_ action: DustActionPayload) {
        if let bundleId = action.bundleId ?? mappedBundleID(for: action.target),
           openApp(bundleId: bundleId) {
            return
        }
        onOpenPanel?(panelForTarget(action.target))
    }

    @discardableResult
    private func openApp(bundleId: String?) -> Bool {
        guard let bundleId, !bundleId.isEmpty else { return false }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) {
            return app.activate()
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            NSLog("[DustCompanion] App not found for bundle id %@", bundleId)
            return false
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                NSLog("[DustCompanion] Open app failed: %@", error.localizedDescription)
            }
        }
        return true
    }

    private func revealSource(_ action: DustActionPayload) {
        guard let sourcePath = action.sourcePath, !sourcePath.isEmpty else {
            onOpenPanel?(panelForTarget(action.target))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: sourcePath)])
    }

    private func mappedBundleID(for target: String?) -> String? {
        switch target?.lowercased() {
        case "terminal": return "com.apple.Terminal"
        case "ghostty": return "com.mitchellh.ghostty"
        default: return nil
        }
    }

    private func panelForTarget(_ target: String?) -> String {
        switch target?.lowercased() {
        case "claude", "codex": return "assistant"
        case "workspace", "restore": return "workspaceRestore"
        case "display", "sidecar": return "settings"
        default: return "systemInfo"
        }
    }

    private static func resolveCompanionDirectory() -> URL? {
        CompanionLocator.resolve(
            bundleResourceURL: Bundle.main.resourceURL,
            developmentRoot: developmentRepoRoot,
            markerExists: { FileManager.default.fileExists(atPath: $0.path) }
        )
    }

    /// 개발 소스 트리의 저장소 루트.
    ///
    /// Release 빌드에서는 `#if DEBUG` 분기가 컴파일되지 않으므로 `#filePath`가
    /// 문자열 리터럴로 승격되지 않는다 → 빌드 머신의 절대 경로가 배포 바이너리에 남지 않는다.
    /// (`scripts/inspect-release-bundle.sh`가 이를 검사한다.)
    private static var developmentRepoRoot: URL? {
        #if DEBUG
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Managers/
            .deletingLastPathComponent()   // Notch_Management/  (소스)
            .deletingLastPathComponent()   // Notch_Management/  (프로젝트)
            .deletingLastPathComponent()   // 저장소 루트
        #else
        nil
        #endif
    }
}

struct DustCompanionStatus: Equatable {
    let isEnabled: Bool
    let isRunning: Bool
    let pid: Int32?

    var summary: String {
        if !isEnabled { return isRunning ? "Avatar Off · Quota Collector" : "Disabled" }
        if isRunning, let pid { return "Running · PID \(pid)" }
        if isRunning { return "Running" }
        return "Stopped"
    }
}

private struct DustActionCommand: Decodable {
    let type: String
    let action: DustActionPayload
}

private struct DustActionPayload: Decodable {
    let id: String?
    let type: String
    let label: String?
    let target: String?
    let bundleId: String?
    let panel: String?
    let operation: String?
    let sourcePath: String?
    let sessionId: String?
    let taskId: String?
    let workspaceId: String?
    let itemId: String?
    let windowTitle: String?
    let appName: String?
}

extension Notification.Name {
    static let dustRetryWorkspaceRestore = Notification.Name("dustRetryWorkspaceRestore")
    static let dustRetryDisplayPreparation = Notification.Name("dustRetryDisplayPreparation")
}
