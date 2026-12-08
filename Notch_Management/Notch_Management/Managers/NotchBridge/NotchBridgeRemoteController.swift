import Foundation
import Combine
import SystemConfiguration

// MARK: - NotchBridge Native Remote Connectivity — 앱 쪽 helper 관리 (v0.1.3 Build 1)
//
// 앱 번들의 `notchbridge-remote`(Rust)를 띄우고 stdin/stdout JSON 줄(Core `BridgeRemoteCommand`/`BridgeRemoteEvent`)로 주고받는다.
// - 원격 서버 주소가 없으면 helper를 띄우지 않는다(원격 꺼짐). LAN 전송에는 영향이 없다.
// - 페어링 키는 키체인에만 둔다(계정 `remote.key.<지문>`). helper에는 시작할 때 `peers`로 넘긴다. 로그에 키·코드를 쓰지 않는다.
// - helper가 비정상 종료하면 지수 백오프로 다시 띄운다. 앱이 끝나면 stdin이 닫혀 helper도 끝난다(고아 없음).
// - 키체인 항목은 지우지 않는다(서명 ACL 문제로 설계상 삭제 금지) — 해제하면 빈 값으로 덮어 "키 없음"으로 본다.
// - 개인용 Windows 설치(사전 설정): 대기 중인 사전 설정이 있으면 서버가 없어도 helper를 띄워 같은 LAN 자동 등록을 받는다.
//   Windows가 HTTPS로 보낸 등록 프레임은 Core `BridgeEnrollmentBroker`가 helper로 넘기고, 이 Mac의 승인은 기기 팝오버에서 한 번 받는다.

@MainActor
protocol RemoteHelperHandle: AnyObject {
    func write(_ line: String)
    func terminate()
}

@MainActor
protocol RemoteHelperLaunching {
    /// helper를 띄운다. 줄은 MainActor에서 `onLine`으로, 종료는 `onExit`로 온다.
    func launch(onLine: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor (Int32) -> Void) throws -> RemoteHelperHandle
}

/// 사전 설정으로 준비한 Windows PC의 등록 요청(Mac 사용자 승인 대기).
struct WindowsEnrollmentRequest: Equatable {
    var id: String
    var peer: BridgeRemotePeerIdentity
    var sas: String
    /// "lan" | "remote"
    var transport: String
}

enum RemotePairingState: Equatable {
    case idle
    case waiting
    case showCode(String, expiresAt: Date)
    case verify(peer: BridgeRemotePeerIdentity, sas: String)
    case done(String)
    case failed(String)
}

/// 중계기 콜백(다른 스레드)이 컨트롤러를 약하게 가리키는 상자 — 읽기·쓰기는 MainActor에서만 한다.
nonisolated final class WeakRemoteControllerBox: @unchecked Sendable {
    @MainActor weak var value: NotchBridgeRemoteController?
}

/// 서비스(다른 스레드)가 읽는 원격 후보 — 잠금으로 보호한다.
nonisolated final class RemoteEndpointBox: @unchecked Sendable {
    private let lock = NSLock()
    private var map: [String: BridgeRemoteEndpoint] = [:]
    func set(_ fingerprint: String, _ endpoint: BridgeRemoteEndpoint?) {
        lock.lock(); map[fingerprint.uppercased()] = endpoint; lock.unlock()
    }
    func clear() { lock.lock(); map.removeAll(); lock.unlock() }
    func endpoint(_ fingerprint: String) -> BridgeRemoteEndpoint? {
        lock.lock(); defer { lock.unlock() }
        return map[fingerprint.uppercased()]
    }
}

@MainActor
final class NotchBridgeRemoteController: ObservableObject {
    static let serverURLKey = "notchBridge.remote.serverURL"
    static let certPinKey = "notchBridge.remote.certSHA256"
    static let forceRelayKey = "notchBridge.remote.forceRelay"
    static let accessKeyAccount = "remote.accessKey"
    nonisolated static func keyAccount(_ fingerprint: String) -> String { "remote.key.\(fingerprint.uppercased())" }

    @Published private(set) var signal: BridgeRemoteSignalState = .disabled
    @Published private(set) var signalDetail: String?
    @Published private(set) var turnAvailable = false
    @Published private(set) var peers: [String: BridgeRemotePeerStatus] = [:]
    @Published private(set) var pairing: RemotePairingState = .idle
    @Published private(set) var serverURL: String
    @Published private(set) var helperAvailable: Bool
    @Published private(set) var provisioningRecords: [BridgeProvisioningRecord] = []
    @Published private(set) var enrollmentRequest: WindowsEnrollmentRequest?
    @Published private(set) var enrollmentNotice: String?

    let endpoints = RemoteEndpointBox()
    /// 상대가 신뢰를 해제했을 때(앱이 별칭을 지운다).
    var onRevokedByPeer: ((String) -> Void)?

    private let defaults: UserDefaults
    private let secrets: BridgeSecretStoring
    private let launcher: RemoteHelperLaunching?
    private weak var service: BridgeService?
    private var identity: BridgeRemotePeerIdentity?
    private var helper: RemoteHelperHandle?
    private var stopping = false
    private var restartAttempts = 0
    private var restartTask: Task<Void, Never>?
    private var helperReady = false
    private let provisioningStore: BridgeProvisioningStore?
    /// HTTPS 등록 프레임 중계. `send`는 서비스 스레드에서 불린다 — helper 쓰기는 MainActor로 넘긴다.
    let enrollmentBroker: BridgeEnrollmentBroker

    init(defaults: UserDefaults, secrets: BridgeSecretStoring, launcher: RemoteHelperLaunching?,
         provisioning: BridgeProvisioningStore? = nil) {
        self.defaults = defaults
        self.secrets = secrets
        self.launcher = launcher
        self.provisioningStore = provisioning
        let owner = WeakRemoteControllerBox()
        self.enrollmentBroker = BridgeEnrollmentBroker(send: { command in
            Task { @MainActor in owner.value?.send(command) }
        })
        self.serverURL = defaults.string(forKey: Self.serverURLKey) ?? ""
        self.helperAvailable = launcher != nil
        owner.value = self
    }

    var isConfigured: Bool { !serverURL.trimmingCharacters(in: .whitespaces).isEmpty }
    var onlineFingerprints: Set<String> { Set(peers.values.filter { $0.online || $0.link == .connected }.map(\.fingerprint)) }
    func status(for fingerprint: String) -> BridgeRemotePeerStatus? { peers[fingerprint.uppercased()] }

    // MARK: 수명

    /// 수신 엔진이 켜진 뒤 — 서버가 설정돼 있으면 helper를 띄운다.
    func attach(to service: BridgeService, alias: String, model: String) {
        self.service = service
        guard let fingerprint = service.localFingerprint else { return }
        identity = BridgeRemotePeerIdentity(alias: alias, model: model, platform: "macos", fingerprint: fingerprint)
        startHelper()
    }

    func detach() {
        stopHelper()
        service = nil
        identity = nil
    }

    /// 서버 설정 저장 후 다시 시작. 빈 URL은 원격 끄기.
    func configure(serverURL url: String, accessKey: String?, certSHA256: String?) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        serverURL = trimmed
        defaults.set(trimmed, forKey: Self.serverURLKey)
        defaults.set(certSHA256?.trimmingCharacters(in: .whitespaces), forKey: Self.certPinKey)
        if let accessKey { try? secrets.setSecret(accessKey, for: Self.accessKeyAccount) }
        stopHelper()
        if service != nil { startHelper() }
    }

    /// 대기 중(만료 전·거부 안 됨)인 사전 설정이 있는지.
    var hasPendingProvisioning: Bool { !(provisioningStore?.hostProvisions().isEmpty ?? true) }

    private func startHelper() {
        guard helper == nil, let launcher, identity != nil else { return }
        refreshProvisioning()
        guard isConfigured || hasPendingProvisioning else {
            signal = .disabled
            signalDetail = "원격 서버 미설정"
            return
        }
        stopping = false
        do {
            helper = try launcher.launch(onLine: { [weak self] line in self?.handle(line: line) },
                                         onExit: { [weak self] code in self?.helperExited(code) })
            signal = .connecting
            signalDetail = nil
        } catch {
            helperAvailable = false
            signal = .offline
            signalDetail = "원격 연결 구성요소를 시작하지 못했습니다"
            NSLog("[NotchBridge] remote helper launch failed: %@", "\(error)")
        }
    }

    private func stopHelper() {
        stopping = true
        helperReady = false
        enrollmentBroker.update(accepting: [], helperReady: false)
        service?.setEnrollmentRelay(nil)
        restartTask?.cancel()
        restartTask = nil
        if let helper {
            helper.write(BridgeRemoteCommand.shutdown.jsonLine())
            helper.terminate()
        }
        helper = nil
        peers = [:]
        endpoints.clear()
        signal = .disabled
        if case .idle = pairing {} else { pairing = .idle }
    }

    private func helperExited(_ code: Int32) {
        helper = nil
        helperReady = false
        enrollmentBroker.update(accepting: [], helperReady: false)
        enrollmentRequest = nil
        peers = [:]
        endpoints.clear()
        guard !stopping, service != nil else { return }
        signal = .offline
        signalDetail = "원격 연결 구성요소가 종료됨(\(code)) — 다시 시작합니다"
        let delay = min(60, 2 << min(restartAttempts, 5))
        restartAttempts += 1
        restartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.startHelper()
        }
    }

    // MARK: 명령

    func pairStart() { pairing = .waiting; send(.pairStart) }
    func pairJoin(_ code: String) { pairing = .waiting; send(.pairJoin(code)) }
    func pairDecide(_ accept: Bool) { send(.pairDecide(accept)) }
    func pairCancel() { send(.pairCancel); pairing = .idle }
    func dismissPairing() { pairing = .idle }

    /// 신뢰 해제 — 상대에게 봉인된 폐기 통지를 보내고 키를 비운다(LAN 신뢰 해제는 호출자가 한다).
    func revoke(_ fingerprint: String) {
        send(.revoke(fingerprint.uppercased()))
        try? secrets.setSecret("", for: Self.keyAccount(fingerprint))
        peers[fingerprint.uppercased()] = nil
        endpoints.set(fingerprint, nil)
    }

    /// 신뢰 목록 ∩ 키체인 키 → helper 원격 작업 목록.
    func refreshPeers() {
        guard let service else { return }
        let list = service.trustStore.all.filter { !$0.isRevoked }.compactMap { device -> (fingerprint: String, alias: String, key: String)? in
            guard let key = secrets.secret(for: Self.keyAccount(device.fingerprint)), !key.isEmpty else { return nil }
            return (device.fingerprint.uppercased(), device.alias, key)
        }
        send(.peers(list))
    }

    private func send(_ command: BridgeRemoteCommand) {
        guard let helper else {
            if case .pairStart = command { pairing = .failed(isConfigured ? "원격 서버에 연결되지 않았습니다" : "원격 서버가 설정되지 않았습니다") }
            if case .pairJoin = command { pairing = .failed(isConfigured ? "원격 서버에 연결되지 않았습니다" : "원격 서버가 설정되지 않았습니다") }
            return
        }
        helper.write(command.jsonLine())
    }

    // MARK: 이벤트

    func handle(line: String) {
        guard let event = BridgeRemoteEvent.parse(line) else { return }
        switch event {
        case .ready:
            restartAttempts = 0
            guard let identity, let service, let port = service.listeningPort else { return }
            let pin = defaults.string(forKey: Self.certPinKey)
            // 서버가 없으면(사전 설정 LAN 등록만) 원격은 끈 채로 시작한다.
            let server = isConfigured ? BridgeRemoteServer(url: serverURL, accessKey: secrets.secret(for: Self.accessKeyAccount), certSHA256: pin) : nil
            send(.start(server: server, identity: identity, localPort: Int(port), forceRelay: defaults.bool(forKey: Self.forceRelayKey)))
            refreshPeers()
            helperReady = true
            pushProvisions()
        case .signal(let state, let detail, let turn):
            signal = state
            signalDetail = detail
            turnAvailable = turn
        case .peer(let status):
            peers[status.fingerprint] = status
            endpoints.set(status.fingerprint, status.endpoint)
        case .pairCode(let code, let expiresIn):
            pairing = .showCode(code, expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
        case .pairVerify(let peer, let sas):
            pairing = .verify(peer: peer, sas: sas)
        case .paired(let peer, let key):
            do {
                try secrets.setSecret(key, for: Self.keyAccount(peer.fingerprint))
            } catch {
                pairing = .failed("키를 키체인에 저장하지 못했습니다")
                return
            }
            service?.trustRemote(fingerprint: peer.fingerprint, alias: peer.alias, deviceModel: peer.model, platform: peer.platform)
            refreshPeers()
            pairing = .done(peer.alias)
        case .pairFailed(let reason):
            pairing = .failed(Self.pairFailureText(reason))
        case .revokedByPeer(let fingerprint):
            service?.untrust(fingerprint)
            try? secrets.setSecret("", for: Self.keyAccount(fingerprint))
            peers[fingerprint] = nil
            endpoints.set(fingerprint, nil)
            onRevokedByPeer?(fingerprint)
            refreshPeers()
        case .enrollFrames:
            enrollmentBroker.helperEvent(event)
        case .enrollFailed(let id, _, let reason):
            enrollmentBroker.helperEvent(event)
            if enrollmentRequest?.id == id {
                enrollmentRequest = nil
                enrollmentNotice = Self.enrollFailureText(reason)
            }
        case .enrollVerify(let id, _, let peer, let sas, let transport):
            enrollmentRequest = WindowsEnrollmentRequest(id: id, peer: peer, sas: sas, transport: transport)
        case .enrolled(let id, _, let peer, let key, let renewal):
            do {
                try secrets.setSecret(key, for: Self.keyAccount(peer.fingerprint))
            } catch {
                enrollmentNotice = "키를 키체인에 저장하지 못했습니다"
                return
            }
            service?.trustRemote(fingerprint: peer.fingerprint, alias: peer.alias, deviceModel: peer.model, platform: peer.platform)
            provisioningStore?.markUsed(id: id, by: peer.fingerprint)
            refreshPeers()
            if enrollmentRequest?.id == id { enrollmentRequest = nil }
            if !renewal { enrollmentNotice = "\(peer.alias) 등록됨 — 이제 이 Windows PC와 파일을 주고받을 수 있습니다" }
            pushProvisions()
        case .error:
            break
        }
        NSLog("[NotchBridge] remote %@", event.logName)
    }

    // MARK: Windows PC 연결 파일(사전 설정 — v0.1.3 B13 개선, 이전 "개인용 Windows 설치")

    /// 연결 파일을 만들어 `destination`에 저장한다 — PC의 NotchBridge가 "연결 파일 열기"로 불러오면 입력 없이 이 Mac에 등록을 요청한다.
    /// 72시간 · PC 한 대 · 1회용 비밀이 들어 있다(소유자만 읽기 0600). 앱 안의 사본은 기존처럼 사전 설정 폴더에 남는다(취소·만료 관리).
    func saveConnectionFile(to destination: URL) throws {
        let source = try prepareWindowsInstaller()
        let data = try Data(contentsOf: source)
        try data.write(to: destination, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// 새 사전 설정을 만들고 그 파일 경로를 돌려준다(연결 파일의 원본 — 개발용 `./make_app.sh --windows-personal`도 이 파일을 쓴다).
    func prepareWindowsInstaller() throws -> URL {
        guard let store = provisioningStore else { throw BridgeProvisioningError.storeFailed("저장소") }
        guard let identity, let service, let port = service.listeningPort else { throw BridgeProvisioningError.invalidTarget }
        let pin = defaults.string(forKey: Self.certPinKey)
        let server = isConfigured ? BridgeRemoteServer(url: serverURL, accessKey: nil, certSHA256: pin) : nil
        let target = BridgeProvisioningTarget(alias: identity.alias, fingerprint: identity.fingerprint, port: Int(port),
                                              lanHosts: BridgeProvisioning.lanHints(localHostName: Self.localHostName()))
        let (_, url) = try store.create(target: target, remote: server)
        if helper == nil { stopping = false; startHelper() } else { pushProvisions() }
        return url
    }

    /// 기기 팝오버의 승인·거부. 거부하면 그 사전 설정은 무효가 된다.
    func decideEnrollment(_ accept: Bool) {
        guard let request = enrollmentRequest else { return }
        send(.enrollDecide(id: request.id, accept: accept))
        if !accept {
            provisioningStore?.markRejected(id: request.id)
            enrollmentRequest = nil
            enrollmentNotice = "등록 요청을 거부했습니다 — 이 설치 파일은 더 쓸 수 없습니다"
            pushProvisions()
        }
    }

    func withdrawProvisioning(_ id: String) {
        provisioningStore?.withdraw(id: id)
        pushProvisions()
    }

    func dismissEnrollmentNotice() { enrollmentNotice = nil }

    private func refreshProvisioning() {
        provisioningStore?.purgeExpired()
        provisioningRecords = provisioningStore?.records() ?? []
    }

    /// helper에 사전 설정 목록을 넘기고, 받을 등록 ID가 있을 때만 BridgeService에 중계를 붙인다.
    private func pushProvisions() {
        guard let store = provisioningStore else { return }
        refreshProvisioning()
        let list = store.hostProvisions()
        if helper != nil, helperReady { send(.provisions(list)) }
        enrollmentBroker.update(accepting: Set(list.map(\.id)), helperReady: helper != nil && helperReady)
        service?.setEnrollmentRelay(list.isEmpty ? nil : enrollmentBroker)
    }

    nonisolated static func localHostName() -> String? {
        SCDynamicStoreCopyLocalHostName(nil) as String?
    }

    nonisolated static func enrollFailureText(_ reason: String) -> String {
        switch reason {
        case "provisioning expired": return "연결 파일의 등록 기간이 지났습니다 — 새로 만드세요"
        case "rejected on this device": return "이 Mac에서 거부했습니다"
        case "identity does not match TLS certificate": return "Windows PC 신원이 맞지 않아 등록하지 않았습니다"
        case let r where r.contains("another device"): return "이 연결 파일은 이미 다른 PC가 사용했습니다"
        default: return reason.isEmpty ? "Windows PC 등록에 실패했습니다" : "Windows PC 등록 실패: \(reason)"
        }
    }

    nonisolated static func pairFailureText(_ reason: String) -> String {
        switch reason {
        case "code mismatch": return "코드가 맞지 않습니다 — 새 코드를 만들어 다시 입력하세요"
        case "rejected on this device": return "이 Mac에서 거부했습니다"
        case "rejected on the other device": return "상대 기기에서 거부했습니다"
        case "code already used": return "이미 쓴 코드입니다 — 새 코드를 만드세요"
        case "code unknown or expired": return "코드가 없거나 만료됐습니다"
        case "invalid code": return "코드 형식이 올바르지 않습니다(예: 37-1234-5678)"
        default: return reason.isEmpty ? "등록에 실패했습니다" : "등록 실패: \(reason)"
        }
    }
}

// MARK: - 실제 helper 프로세스

@MainActor
final class ProcessRemoteHelperLauncher: RemoteHelperLaunching {
    let executable: URL

    init(executable: URL) { self.executable = executable }

    /// 앱 번들(Contents/MacOS/notchbridge-remote). QA 번들만 `NOTCHBRIDGE_REMOTE_HELPER`로 바꿀 수 있다.
    static func bundled(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> ProcessRemoteHelperLauncher? {
        if bundle.bundleIdentifier?.hasSuffix(".qa") == true, let override = environment["NOTCHBRIDGE_REMOTE_HELPER"], !override.isEmpty {
            return ProcessRemoteHelperLauncher(executable: URL(fileURLWithPath: override))
        }
        guard let url = bundle.url(forAuxiliaryExecutable: "notchbridge-remote"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return ProcessRemoteHelperLauncher(executable: url)
    }

    func launch(onLine: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor (Int32) -> Void) throws -> RemoteHelperHandle {
        let process = Process()
        process.executableURL = executable
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let reader = LineReader { line in Task { @MainActor in onLine(line) } }
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { reader.feed(data) }
        }
        process.terminationHandler = { p in
            let status = p.terminationStatus
            Task { @MainActor in onExit(status) }
        }
        try process.run()
        return ProcessHandle(process: process, stdin: stdin.fileHandleForWriting)
    }

    private final class ProcessHandle: RemoteHelperHandle {
        let process: Process
        let stdin: FileHandle
        init(process: Process, stdin: FileHandle) { self.process = process; self.stdin = stdin }
        func write(_ line: String) {
            guard process.isRunning else { return }
            try? stdin.write(contentsOf: Data(line.utf8))
        }
        func terminate() {
            try? stdin.close()   // helper는 stdin이 닫히면 스스로 끝난다
            let p = process
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
        }
    }
}

/// 바이트 → 줄. 줄 하나는 64KB까지(넘으면 버린다).
nonisolated final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let onLine: @Sendable (String) -> Void
    init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8) { lines.append(line) }
        }
        if buffer.count > 64 * 1024 { buffer.removeAll() }
        lock.unlock()
        lines.forEach(onLine)
    }
}
