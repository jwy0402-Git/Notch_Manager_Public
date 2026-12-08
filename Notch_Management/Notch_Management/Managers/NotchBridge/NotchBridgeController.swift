import AppKit
import Combine
import CryptoKit

// MARK: - NotchBridgeController
//
// File Tray와 NotchBridge 엔진(BridgeService, Core) 사이의 MainActor 어댑터.
// 기본 꺼짐 — 사용자가 켜기 전에는 포트·멀티캐스트를 열지 않아 로컬 네트워크·방화벽 프롬프트도 뜨지 않는다.
// 엔진이 실패해도 File Tray의 보관·드래그 기능에는 영향을 주지 않는다.

@MainActor
final class NotchBridgeController: ObservableObject {

    static let enabledKey = "notchBridge.enabled"
    /// 사용자 지정 기기 별칭 — 키는 기기 인증서 지문(IP·포트·표시 이름이 아니다). 값은 별칭.
    static let aliasesKey = "notchBridge.deviceAliases"
    nonisolated static let maxAliasLength = 32

    @Published private(set) var snapshot = BridgeSnapshot()
    @Published private(set) var isEnabled: Bool
    @Published private(set) var isStarting = false
    /// 켜져 있지만 시작하지 못했다(키체인·포트 등) — 상태 칩이 "연결 오류"로 보인다. 자세한 문구는 `lastError`.
    @Published private(set) var startFailed = false
    @Published var lastError: String?
    /// 수신 파일이 확정될 때마다 바뀐다 — File Tray가 다시 스캔한다.
    @Published private(set) var receivedFileCounter = 0
    /// 지문 → 사용자 지정 별칭. 신뢰한 기기에만 둔다. 지문이 바뀐 기기(인증서 변경)는 이어받지 않는다.
    @Published private(set) var deviceAliases: [String: String]

    /// 텍스트 메시지 기록(v0.1.3 B11, 최신이 먼저) — 파일 전송 기록과 따로다.
    @Published private(set) var messages: [BridgeMessageRecord] = []
    /// 아직 보지 않은 받은 텍스트 수 — 텍스트 창을 열면 0이 된다.
    @Published private(set) var unreadMessages = 0

    /// 수신 요청이 오면 패널을 File Tray로 연다(노치가 접혀 있어도 승인 카드를 보이게).
    var onIncomingRequest: (() -> Void)?

    private let defaults: UserDefaults
    private var service: BridgeService?
    private var relay: Relay?
    /// USB 직접 연결(v0.1.3 B12) — 케이블로 꽂힌 Android 휴대폰과의 통로.
    private var usbHost: BridgeUSBHost?
    /// 지금 케이블로 이어진 기기(지문 → 이름).
    @Published private(set) var usbConnected: [String: String] = [:]
    /// Connected Workspace(v0.1.4 B1) — Galaxy Tab을 확장 모니터로 쓰는 호스트와 그 상태.
    let workspaceDisplay = WorkspaceDisplayHost()
    /// Control Deck의 실행자(v0.1.4 B1).
    private let workspaceDeck = WorkspaceDeckHost()
    @Published private(set) var workspaceDisplayStatus: WorkspaceDisplayHost.Status?
    @Published private(set) var workspaceDisplayFailure: String?
    /// 작업 공간 허용을 기다리는 기기(지문 → 이름).
    @Published private(set) var workspaceAccessRequests: [String: String] = [:]
    private var destinationRoot: URL
    /// v0.1.3 — 다른 네트워크의 신뢰 기기(Windows PC 등)와의 원격 연결(helper 관리).
    let remote: NotchBridgeRemoteController

    init(defaults: UserDefaults = .standard, destinationRoot: URL? = nil, remote: NotchBridgeRemoteController? = nil) {
        self.defaults = defaults
        self.destinationRoot = destinationRoot ?? FileTrayStore.resolvedSaveFolderURL()
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        self.deviceAliases = (defaults.dictionary(forKey: Self.aliasesKey) as? [String: String]) ?? [:]
        let environment = ProcessInfo.processInfo.environment
        let secrets = BridgeKeychainSecretStore(service: Self.keychainService(bundleIdentifier: Bundle.main.bundleIdentifier, environment: environment))
        self.remote = remote ?? NotchBridgeRemoteController(
            defaults: defaults,
            secrets: secrets,
            launcher: ProcessRemoteHelperLauncher.bundled(),
            provisioning: BridgeProvisioningStore(directory: SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/NotchBridge"),
                                                  secrets: secrets))
        self.remote.onRevokedByPeer = { [weak self] fingerprint in self?.setAlias(nil, forFingerprint: fingerprint) }
    }

    // MARK: 켜기 · 끄기

    /// 앱 시작 시 — 사용자가 켜 둔 경우에만 시작한다. 테스트 런타임은 포트를 열지 않는다.
    func startIfEnabled() {
        guard isEnabled else { return }
        start()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        enabled ? start() : stop()
    }

    func stop() {
        remote.detach()
        usbHost?.stop()
        usbHost = nil
        usbConnected = [:]
        workspaceDisplay.onChange = nil
        workspaceDisplay.onAccessRequest = nil
        workspaceDisplay.shutdown()
        workspaceDisplayStatus = nil
        workspaceAccessRequests = [:]
        let running = service
        service = nil
        relay = nil
        isStarting = false
        startFailed = false
        Task.detached { running?.stop() }
        snapshot = BridgeSnapshot()
        messages = []
    }

    private func start() {
        guard service == nil, !isStarting, LaunchPolicy.allowsLocalNetwork() else { return }
        let environment = ProcessInfo.processInfo.environment
        if let reason = Self.qaStartBlockReason(bundleIdentifier: Bundle.main.bundleIdentifier, environment: environment) {
            startFailed = true
            lastError = reason
            return
        }
        isStarting = true
        startFailed = false
        lastError = nil
        let relay = Relay(owner: self)
        let dataDirectory = SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/NotchBridge")
        var configuration = BridgeServiceConfiguration(
            alias: Host.current().localizedName ?? "Mac",
            deviceModel: Self.deviceModel(),
            dataDirectory: dataDirectory,
            destinationRoot: destinationRoot)
        // QA 번들 전용: 멀티캐스트를 끄면 로컬 네트워크 프롬프트 없이 루프백(에뮬레이터) 검증을 할 수 있다.
        if Self.isQABundle, ProcessInfo.processInfo.environment["NOTCHBRIDGE_QA_DISCOVERY"] == "off" {
            configuration.discoveryEnabled = false
        }
        // QA 번들 전용: 에뮬레이터(호스트 루프백)의 첫 연결에도 승인 창을 띄운다. 실제 앱은 루프백 미신뢰를 거부한다.
        if Self.isQABundle, ProcessInfo.processInfo.environment["NOTCHBRIDGE_QA_LOOPBACK_PROMPT"] == "1" {
            configuration.allowsUntrustedLoopbackPrompt = true
        }
        let identityStore = BridgeFileIdentityStore(
            directory: dataDirectory.appendingPathComponent("Identity", isDirectory: true),
            secrets: BridgeKeychainSecretStore(service: Self.keychainService(bundleIdentifier: Bundle.main.bundleIdentifier,
                                                                            environment: environment)))
        let service = BridgeService(configuration: configuration, identityProvider: identityStore, delegate: relay)
        let endpoints = remote.endpoints
        service.setRemoteResolver { fingerprint in endpoints.endpoint(fingerprint) }
        self.relay = relay
        self.service = service
        messages = service.messages.store.all
        let alias = configuration.alias, model = configuration.deviceModel
        // 첫 실행은 RSA 키 생성으로 1~2초 걸린다 — 메인 스레드 밖에서 시작한다.
        let qaPeers = Self.qaPeers()
        Task.detached {
            do {
                try service.start()
                await MainActor.run {
                    self.isStarting = false
                    if self.service === service {
                        self.remote.attach(to: service, alias: alias, model: model)
                        self.attachWorkspace(to: service)
                        let host = BridgeUSBHost(service: service, alias: alias)
                        // 호스트는 이 컨트롤러가 쥐고, 끌 때 `stop()`이 이 콜백을 지운다(서로 붙잡지 않는다).
                        host.onChange = { [weak host] in self.usbConnected = host?.connectedAliases ?? [:] }
                        host.start()
                        self.usbHost = host
                    }
                }
                // QA 번들 전용: 입력 없이 상대 주소를 등록한다(신뢰는 여전히 사용자가 누른다).
                for (host, port) in qaPeers { _ = try? await service.addDevice(host: host, port: port) }
            } catch {
                let message = Self.startErrorMessage(error)
                await MainActor.run {
                    self.isStarting = false
                    self.startFailed = true
                    self.lastError = message
                    if self.service === service { self.service = nil }
                }
            }
        }
    }

    /// 시작 실패 문구 — 신원(키체인) 오류를 포트 충돌로 보이지 않게 구분한다.
    nonisolated static func startErrorMessage(_ error: Error) -> String {
        if let identity = error as? BridgeIdentityError { return "\(identity.message) — \(identity.recovery)" }
        if let bridge = error as? BridgeError { return "\(bridge.code.message) — \(bridge.code.recovery)" }
        return "NotchBridge를 시작하지 못했습니다 — 잠시 후 다시 켜세요."
    }

    /// 키체인 서비스 이름. 실제 앱은 `<bundle>.notchbridge`. QA 번들은 데이터 폴더마다 따로 둔다 —
    /// 서명이 다른 이전 QA 빌드가 만든 항목(읽기 불가)과 섞이지 않고, 같은 폴더로 다시 실행하면 같은 항목을 쓴다.
    nonisolated static func keychainService(bundleIdentifier: String?, environment: [String: String]) -> String {
        let base = (bundleIdentifier ?? "NTS.Notch-Management") + ".notchbridge"
        guard bundleIdentifier?.hasSuffix(".qa") == true, let root = environment[qaDataRootKey], !root.isEmpty else { return base }
        let digest = SHA256.hash(data: Data(root.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(base).\(digest)"
    }

    /// QA 번들이 `NOTCH_QA_DATA_ROOT` 없이 실행되면 실제 앱의 Application Support를 쓴다. 그 상태로 켜면 실제 앱의
    /// 신원 파일을 QA 키체인 항목으로 다루게 되므로(신원 손상 위험) 시작하지 않는다.
    nonisolated static func qaStartBlockReason(bundleIdentifier: String?, environment: [String: String]) -> String? {
        guard bundleIdentifier?.hasSuffix(".qa") == true, (environment[qaDataRootKey] ?? "").isEmpty else { return nil }
        return "QA 번들은 NOTCH_QA_DATA_ROOT 없이 NotchBridge를 시작하지 않습니다 — 실제 앱의 인증서를 보호합니다."
    }

    nonisolated private static let qaDataRootKey = "NOTCH_QA_DATA_ROOT"

    // MARK: 동작

    func updateDestinationRoot(_ url: URL) {
        destinationRoot = url
        service?.updateDestinationRoot(url)
    }

    /// 신뢰한 기기 — 온라인인 기기를 앞에 둔다.
    var trustedDevices: [BridgeDevice] { Self.orderedForSending(snapshot.devices, remoteOnline: remote.onlineFingerprints) }

    /// 신뢰 기기만, 온라인(LAN 또는 원격) 먼저, 그다음 최근에 본 순서 — 모두 오프라인이 돼도 지난 기기가 앞에 오지 않게 한다.
    nonisolated static func orderedForSending(_ devices: [BridgeDevice], remoteOnline: Set<String> = [], now: Date = Date()) -> [BridgeDevice] {
        devices.filter(\.isTrusted).sorted { lhs, rhs in
            let lhsOnline = lhs.isOnline(now: now) || remoteOnline.contains(lhs.id)
            let rhsOnline = rhs.isOnline(now: now) || remoteOnline.contains(rhs.id)
            if lhsOnline != rhsOnline { return lhsOnline }
            return (lhs.lastSeen ?? .distantPast) > (rhs.lastSeen ?? .distantPast)
        }
    }

    /// 파일·폴더를 보낸다(v0.1.3 B4) — 폴더는 엔진이 송신 작업 안에서(메인 밖) 펼치고, 상대가 폴더 구조를 지원하지 않으면
    /// "구조 없이 파일만" 보낸 것으로 기록한다. 건너뛴 링크·읽을 수 없는 항목은 전송 줄에 보인다.
    func send(_ urls: [URL], to device: BridgeDevice) {
        guard let service, !urls.isEmpty else { return }
        service.send(files: urls, to: device)
    }

    func cancel(_ id: UUID) { service?.cancel(transferID: id) }
    func retry(_ id: UUID) { service?.retry(transferID: id) }
    func refresh() { service?.announce() }
    func trust(_ device: BridgeDevice) {
        service?.trust(device)
        remote.refreshPeers()
    }
    /// 신뢰 해제는 별칭도 지운다 — 다시 신뢰할 때 지문을 다시 확인하고 이름도 새로 정한다.
    /// v0.1.3: 해제한 기기는 이후 연결이 승인 창 없이 거부되고(다시 신뢰로 풀림), 원격 등록 기기에는 폐기 통지를 보낸다.
    func untrust(_ device: BridgeDevice) {
        remote.revoke(device.fingerprint)
        service?.untrust(device.fingerprint)
        setAlias(nil, forFingerprint: device.fingerprint)
        remote.refreshPeers()
    }

    // MARK: Connected Workspace(v0.1.4 B1)

    private func attachWorkspace(to service: BridgeService) {
        let display = workspaceDisplay
        display.onChange = { [weak self, weak display] in
            let status = display?.status
            let failure = display?.lastFailure
            Task { @MainActor [weak self] in
                self?.workspaceDisplayStatus = status
                self?.workspaceDisplayFailure = failure
            }
        }
        display.onAccessRequest = { [weak self] fingerprint, alias in
            Task { @MainActor [weak self] in self?.workspaceAccessRequests[fingerprint.uppercased()] = alias }
        }
        service.workspace.host = display
        service.workspace.deck.host = workspaceDeck
    }

    /// 이 기기가 이 Mac의 확장 화면·제어·파일 선반을 쓸 수 있는가.
    func allowsWorkspace(_ fingerprint: String) -> Bool { service?.trustStore.allowsWorkspace(fingerprint) ?? false }

    /// 작업 공간 허용을 켜고 끈다 — 끄면 그 기기의 화면도 바로 끝난다.
    func setWorkspaceAccess(fingerprint: String, allowed: Bool) {
        service?.setWorkspaceAccess(fingerprint: fingerprint, allowed: allowed)
        workspaceAccessRequests[fingerprint.uppercased()] = nil
        objectWillChange.send()
    }

    /// 허용 요청을 거절한다(허용은 꺼진 채).
    func declineWorkspaceAccess(fingerprint: String) {
        service?.declineWorkspaceAccess(fingerprint: fingerprint)
        workspaceAccessRequests[fingerprint.uppercased()] = nil
    }

    /// 지금 보내고 있는 화면을 끈다(가상 디스플레이를 없앤다).
    func stopWorkspaceDisplay() {
        guard let fingerprint = workspaceDisplayStatus?.fingerprint else { return }
        workspaceDisplay.stopDisplay(for: fingerprint)
    }

    /// 원격 링크 상태(원격 등록 기기만).
    func remoteStatus(for device: BridgeDevice) -> BridgeRemotePeerStatus? { remote.status(for: device.fingerprint) }

    // MARK: 기기 별칭

    /// 보이는 이름 — 별칭이 있으면 별칭, 없으면 기기가 알린 이름(LocalSend 별칭). 원래 이름은 상세에 남긴다.
    func displayName(for device: BridgeDevice) -> String { displayName(fingerprint: device.fingerprint, original: device.alias) }

    func displayName(fingerprint: String, original: String) -> String { deviceAliases[fingerprint.uppercased()] ?? original }

    func alias(for device: BridgeDevice) -> String? { deviceAliases[device.fingerprint.uppercased()] }

    /// 트레이 행의 "~에서 받음" — 파일에는 보낸 기기가 알린 이름만 남는다(지문 없음). 신뢰한 기기 중 그 이름이
    /// 하나뿐일 때만 별칭으로 바꾼다(둘 이상이면 어느 기기인지 알 수 없으니 원래 이름).
    func displayName(forOrigin origin: String) -> String {
        Self.resolveOrigin(origin, devices: snapshot.devices, displayName: displayName(for:))
    }

    static func resolveOrigin(_ origin: String, devices: [BridgeDevice], displayName: (BridgeDevice) -> String) -> String {
        let matches = devices.filter { $0.isTrusted && $0.alias == origin }
        guard matches.count == 1 else { return origin }
        return displayName(matches[0])
    }

    /// 신뢰한 기기에만 별칭을 붙인다. 빈 값은 초기화.
    func setAlias(_ alias: String?, for device: BridgeDevice) {
        guard device.isTrusted || alias == nil else { return }
        setAlias(alias, forFingerprint: device.fingerprint)
    }

    private func setAlias(_ alias: String?, forFingerprint fingerprint: String) {
        var next = deviceAliases
        next[fingerprint.uppercased()] = alias.flatMap(Self.normalizedAlias)
        guard next != deviceAliases else { return }
        deviceAliases = next
        defaults.set(next, forKey: Self.aliasesKey)
    }

    /// 앞뒤 공백·제어 문자를 빼고 32자로 자른다. 비면 nil(초기화).
    nonisolated static func normalizedAlias(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxAliasLength)).trimmingCharacters(in: .whitespaces)
    }
    func dismiss(_ id: UUID) { service?.history.dismiss(id: id); refreshSnapshot() }

    func resolveIncoming(_ decision: BridgeIncomingDecision) {
        guard let id = snapshot.pendingIncoming?.id, let service else { return }
        Task.detached { service.resolveIncoming(id: id, decision: decision) }
    }

    /// IP·포트 직접 입력. 성공하면 상대 인증서 지문이 담긴 기기를 돌려준다(신뢰는 사용자가 확인 후).
    func addDevice(host: String, port: Int) async -> BridgeDevice? {
        guard let service else { return nil }
        do {
            return try await service.addDevice(host: host.trimmingCharacters(in: .whitespaces), port: port)
        } catch {
            let code = (error as? BridgeError)?.code ?? .deviceNotFound
            lastError = "\(code.message) — \(code.recovery)"
            return nil
        }
    }

    private func refreshSnapshot() {
        if let service { snapshot = service.snapshot }
    }

    fileprivate func apply(_ next: BridgeSnapshot) {
        let newRequest = next.pendingIncoming != nil && snapshot.pendingIncoming?.id != next.pendingIncoming?.id
        snapshot = next
        if newRequest { onIncomingRequest?() }
    }

    // MARK: 텍스트 메시지(v0.1.3 B11)

    /// 글을 보낸다 — 본문은 그대로(다듬지 않는다). 보낼 수 없으면 이유를 돌려준다(화면이 보인다).
    @discardableResult
    func sendText(_ body: String, to device: BridgeDevice) -> String? {
        guard let service else { return "NotchBridge가 꺼져 있습니다." }
        switch service.messages.send(body: body, to: device.fingerprint) {
        case .success: return nil
        case .failure(.empty): return "보낼 내용이 없습니다."
        case .failure(.tooLarge): return "텍스트가 1 MB를 넘습니다 — 자르지 않고 보내려면 파일로 저장해 보내세요."
        case .failure(.untrusted): return "신뢰한 기기에만 보낼 수 있습니다."
        case .failure(.notRunning): return "NotchBridge가 꺼져 있습니다."
        }
    }

    func retryMessage(_ id: String) { service?.messages.retry(id: id) }
    func cancelMessage(_ id: String) { service?.messages.cancel(id: id) }
    func removeMessages(_ ids: Set<String>) { service?.messages.remove(ids: ids) }

    /// "전체 복사" — 사용자가 누를 때만 클립보드에 쓴다(받았다고 자동으로 쓰지 않는다).
    func copyMessage(_ id: String) {
        guard let body = messages.first(where: { $0.id == id })?.body else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .string)
    }

    /// 텍스트 창을 열었다 — 읽지 않은 수를 지운다.
    func markMessagesSeen() { unreadMessages = 0 }

    /// 엔진의 메시지 기록이 바뀌었다(Relay가 부른다).
    func messagesChanged() {
        messages = service?.messages.store.all ?? []
    }

    /// 텍스트를 받았다 — 읽지 않은 수를 올리고 알린다(내용은 알림에 싣지 않는다).
    func messageReceived(_ record: BridgeMessageRecord) {
        unreadMessages += 1
        BridgeMessageNotifier.notify(from: displayName(fingerprint: record.peerFingerprint, original: record.peerAlias), bytes: record.bytes)
    }

    /// 수신 파일 확정 — 엔진 이벤트(Relay)가 부른다. 테스트도 이 경로로 수신 완료를 흉내 낸다.
    func fileReceived() {
        receivedFileCounter += 1
    }

    private static var isQABundle: Bool { Bundle.main.bundleIdentifier?.hasSuffix(".qa") == true }

    /// `NOTCHBRIDGE_QA_PEERS="127.0.0.1:53400,10.0.2.2:53317"` — Bundle ID가 `.qa`로 끝날 때만 따른다(실제 앱은 무시).
    static func qaPeers(environment: [String: String] = ProcessInfo.processInfo.environment,
                        bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> [(String, Int)] {
        guard bundleIdentifier?.hasSuffix(".qa") == true, let raw = environment["NOTCHBRIDGE_QA_PEERS"] else { return [] }
        return raw.split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let port = Int(parts[1]) else { return nil }
            return (String(parts[0]), port)
        }
    }

    private static func deviceModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buffer, &size, nil, 0)
        let model = String(cString: buffer)
        return model.isEmpty ? "Mac" : model
    }

    // MARK: 엔진 이벤트 → MainActor

    nonisolated private final class Relay: BridgeServiceDelegate, @unchecked Sendable {
        private weak var owner: NotchBridgeController?
        init(owner: NotchBridgeController) { self.owner = owner }

        nonisolated func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
            Task { @MainActor [weak owner] in owner?.apply(snapshot) }
        }

        nonisolated func bridgeDidFinalizeFile(at url: URL, from alias: String) {
            Task { @MainActor [weak owner] in owner?.fileReceived() }
        }

        nonisolated func bridgeMessagesDidChange() {
            Task { @MainActor [weak owner] in owner?.messagesChanged() }
        }

        nonisolated func bridgeDidReceiveMessage(_ record: BridgeMessageRecord) {
            Task { @MainActor [weak owner] in owner?.messageReceived(record) }
        }
    }
}
