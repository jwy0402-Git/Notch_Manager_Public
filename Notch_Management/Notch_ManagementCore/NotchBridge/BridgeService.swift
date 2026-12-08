import Foundation
import os
import UniformTypeIdentifiers

/// 케이블 연결 상태 기록 — 시스템 로그에 남는다(NSLog는 이 앱에서 시스템 로그에 남지 않는다). 실기 반응 시간을 같은 방법으로 잰다.
/// 보기: `log show --predicate 'subsystem == "app.notchbridge"' --last 10m`
nonisolated enum BridgeLog {
    static let presence = Logger(subsystem: "app.notchbridge", category: "presence")
}

// MARK: - NotchBridge 서비스 (탐색 · 신뢰 · 송신 큐 · 수신 세션)
//
// UI와 분리된 엔진이다. File Tray는 스냅샷만 받아 그리고, 수신 파일은 확정된 뒤 File Tray 폴더에 놓인다.
// 이 서비스가 실패해도 File Tray의 기존 기능(보관·드래그)은 영향을 받지 않는다.

nonisolated struct BridgeDevice: Equatable, Identifiable, Sendable {
    var fingerprint: String
    var alias: String
    var deviceModel: String?
    var deviceType: BridgeDeviceType?
    var address: String
    var port: Int
    var lastSeen: Date?
    var isTrusted: Bool
    /// 신뢰를 해제한 기기(v0.1.3) — 연결은 승인 창 없이 거부되고, 행에 "다시 신뢰"가 보인다.
    var isRevoked: Bool = false
    /// "macos" | "windows" | "android" — 원격 등록 때 알린 값. LAN 탐색만 된 기기는 nil.
    var platform: String? = nil
    /// 지금 케이블(USB 통로·Thunderbolt·USB4)로 이어져 있으면 그 길(v0.1.3 B13 실기 수리) — 서비스가 스냅샷을 만들 때 정한다.
    var link: BridgeDeviceLink? = nil
    var id: String { fingerprint.uppercased() }

    /// 케이블로 지금 이어져 있거나(응답한 연결만 — "확인 중"은 아니다), 5분 안에 같은 네트워크에서 탐색·연결된 기기를 온라인으로 본다.
    func isOnline(now: Date = Date()) -> Bool {
        if link?.isVerified == true { return true }
        guard let lastSeen else { return false }
        return now.timeIntervalSince(lastSeen) < 300
    }
}

nonisolated struct BridgeIncomingRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let senderAlias: String
    let senderModel: String?
    let senderFingerprint: String
    let senderAddress: String
    let isTrusted: Bool
    let files: [BridgeFileDTO]
    /// 폴더로 묶어 보일 항목(v0.1.3 B4) — "폴더 Project_Package · 파일 148개 · 2.3 GB".
    var folders: [BridgeTransferFolder] = []
    /// 폴더 안 파일의 ID — 나머지는 낱개 파일.
    var folderFileIDs: Set<String> = []
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    var looseFiles: [BridgeFileDTO] { files.filter { !folderFileIDs.contains($0.id) } }
}

nonisolated enum BridgeReceiveGate: Equatable, Sendable {
    /// 승인 창을 띄운다(신뢰 기기도 매번 묻는다).
    case prompt
    /// 승인 창 없이 403.
    case reject(String)
}

nonisolated enum BridgeIncomingDecision: Sendable {
    case reject, acceptOnce, trustAndAccept
}

nonisolated enum BridgeServiceStatus: Equatable, Sendable {
    case stopped
    case running(port: UInt16, discovery: Bool)
    case failed(BridgeErrorCode)
}

nonisolated struct BridgeSnapshot: Equatable, Sendable {
    var status: BridgeServiceStatus = .stopped
    var localAlias = ""
    var localFingerprint = ""
    var devices: [BridgeDevice] = []
    var transfers: [BridgeTransferRecord] = []
    var pendingIncoming: BridgeIncomingRequest?
}

nonisolated protocol BridgeServiceDelegate: AnyObject, Sendable {
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot)
    func bridgeDidFinalizeFile(at url: URL, from alias: String)
    /// 텍스트 메시지 기록이 바뀌었다(보냄·받음·상태·삭제) — v0.1.3 B11.
    func bridgeMessagesDidChange()
    /// 텍스트 메시지를 받아 저장했다.
    func bridgeDidReceiveMessage(_ record: BridgeMessageRecord)
}

extension BridgeServiceDelegate {
    nonisolated func bridgeMessagesDidChange() {}
    nonisolated func bridgeDidReceiveMessage(_ record: BridgeMessageRecord) {}
}

nonisolated struct BridgeServiceConfiguration: Sendable {
    var alias: String
    var deviceModel: String
    var ports: [UInt16] = [BridgeProtocol.defaultPort] + Array(BridgeProtocol.fallbackPorts)
    var discoveryEnabled = true
    /// 신원·신뢰 목록·전송 기록·스테이징.
    var dataDirectory: URL
    /// File Tray 폴더 — 수신 파일은 그 안의 날짜 폴더로 확정된다.
    var destinationRoot: URL
    var approvalTimeout: TimeInterval = BridgeProtocol.approvalTimeout
    /// QA 번들 전용(에뮬레이터는 호스트 루프백으로 들어온다): 루프백의 미신뢰 기기에도 승인 창을 띄운다. 실제 앱은 false.
    var allowsUntrustedLoopbackPrompt = false
    /// `GET /api/notchbridge/v1/capabilities`로 알릴 기능(v0.1.3 B4). nil이면 404(이전 NotchBridge처럼 보임)이고
    /// 받은 `nbFolder`도 무시한다 — 시험이 "구조를 지원하지 않는 상대"를 흉내 낼 때 쓴다.
    var capabilities: BridgeCapabilitiesDTO? = .mac
    /// 폴더를 받는 세션이 이 시간 동안 아무 요청이 없으면 끊긴 것으로 보고 임시 트리를 지운다.
    var folderSessionIdleTimeout: TimeInterval = 120
    /// 주소가 어느 길(케이블 "usb" · 같은 네트워크 "local")로 닿는가 — 시험은 실제 인터페이스 대신 정해진 답을 쓴다.
    var routeForHost: @Sendable (String) -> String = { BridgeRoute.route(forHost: $0) }
    /// 케이블 링크가 살아 있는가 — 시험은 케이블을 뽑고 꽂는 것을 흉내 낸다(2차 수리).
    var cableLinkActive: @Sendable () -> Bool = { BridgeLinkWatch.cableLinkActive() }
}

nonisolated final class BridgeService: BridgeRequestHandling, @unchecked Sendable {
    private let lock = NSLock()
    private var configuration: BridgeServiceConfiguration
    private let identityProvider: BridgeIdentityProviding
    private weak var delegate: BridgeServiceDelegate?
    let trustStore: BridgeTrustStore
    let history: BridgeTransferHistory
    /// 텍스트 메시지(v0.1.3 B11) — 기록은 파일 전송 기록과 따로다.
    private(set) var messages: BridgeMessageCenter!
    /// Connected Workspace(v0.1.4 B1) — 태블릿의 화면·제어 요청을 받는 문지기.
    private(set) var workspace: BridgeWorkspaceCenter!
    private let staging: BridgeStaging

    private var identity: BridgeIdentity?
    private var server: BridgeServer?
    private var client: BridgeClient?
    private var discovery: BridgeDiscovery?
    private var status: BridgeServiceStatus = .stopped
    private var discovered: [String: BridgeDevice] = [:]
    /// 개인용 Windows 설치의 자동 등록 중계(대기 중인 사전 설정이 있을 때만 앱이 넣는다). nil이면 엔드포인트는 404.
    private var enrollmentRelay: BridgeEnrollmentRelaying?

    // 수신
    private var pending: PendingApproval?
    private var session: IncomingSession?
    private var prepareLog: [String: [Date]] = [:]

    // 송신
    private var sendQueue: [UUID] = []
    /// 가져가기: 보낼 목록(키 = 전송 기록 id)과 기기별 마지막 요청 시각(목록 확인·내려받기).
    private var pullOffers: [String: BridgePullOffer] = [:]
    private var pullActivity: [String: Date] = [:]
    /// 기기별 마지막 목록 확인이 `caps=folder1`을 보냈는지(v0.1.3 B4) — 확인할 때마다 덮어쓴다.
    private var pullFolderCapable: [String: Bool] = [:]
    private var activeSend: (id: UUID, task: Task<Void, Never>, sessionID: String?, device: BridgeDevice)?
    private var lastProgressPublish = Date.distantPast
    /// 원격 경로 후보(앱의 helper 상태에서) — v0.1.3 Native Remote Connectivity.
    private var remoteResolver: (@Sendable (String) -> BridgeRemoteEndpoint?)?
    /// USB 직접 연결(v0.1.3 B12): 지문 → 이 Mac 루프백의 "문" 포트. 케이블이 꽂혀 통로가 선 동안만 있다.
    private var usbDoors: [String: Int] = [:]
    /// 케이블(Thunderbolt Bridge·USB4·테더링)로 닿는 주소(v0.1.3 B12) — 같은 기기가 사내망으로도 보이면 주소가 번갈아 바뀌므로 따로 기억해 먼저 쓴다.
    private var cableAddresses: [String: (host: String, port: Int, seen: Date)] = [:]
    /// 케이블 인터페이스가 새로 생기면 바로 알린다.
    private var cableWatch: DispatchSourceTimer?
    private var knownCableAddresses: Set<UInt32> = []
    /// 목록을 확인해 간 기기의 마지막 주소와 그 주소가 케이블 길인가(v0.1.3 B13 수리) — 주소가 같으면 다시 가르지 않는다.
    private var pullSources: [String: (address: String, overCable: Bool)] = [:]
    /// 마지막으로 본 길이 케이블(또는 USB 문 루프백)인 기기 — 그 시각은 같은 네트워크(LAN)에 있다는 근거가 아니다.
    private var sightedOverCable: Set<String> = []
    /// 마지막으로 알린 스냅샷의 케이블 연결 — 바뀌었을 때만 다시 알린다.
    private var publishedLinks: [String: BridgeDeviceLink] = [:]
    /// 케이블 링크가 살아 있는가(2차 수리 — 링크 알림으로 바로 바뀐다).
    private var cableLinkUp = false
    /// 케이블로 이어졌던 기기 — 링크가 다시 살아나면 응답 전까지 "확인 중"으로 보인다.
    private var cableKnown: Set<String> = []
    /// 케이블 링크·주소가 바뀌는 순간 알림(2차 수리).
    private var linkWatch: BridgeLinkWatch?

    init(configuration: BridgeServiceConfiguration, identityProvider: BridgeIdentityProviding,
         delegate: BridgeServiceDelegate?) {
        self.configuration = configuration
        self.identityProvider = identityProvider
        self.delegate = delegate
        trustStore = BridgeTrustStore(fileURL: configuration.dataDirectory.appendingPathComponent("trusted-devices.json"))
        history = BridgeTransferHistory(fileURL: configuration.dataDirectory.appendingPathComponent("transfer-history.json"))
        staging = BridgeStaging(stagingDirectory: configuration.dataDirectory.appendingPathComponent("Staging", isDirectory: true))
        let trust = trustStore
        messages = BridgeMessageCenter(
            store: BridgeMessageStore(fileURL: configuration.dataDirectory.appendingPathComponent("messages.json")),
            environment: BridgeMessageEnvironment(
                localAlias: { [weak self] in self?.locked { self?.configuration.alias ?? "" } ?? "" },
                isTrusted: { trust.isTrusted($0) },
                isRevoked: { trust.isRevoked($0) },
                alias: { trust.device($0)?.alias },
                endpoints: { [weak self] in self?.messageEndpoints($0) ?? [] },
                prefersOutbox: { [weak self] in self?.prefersMessageOutbox($0) ?? false },
                client: { [weak self] in self?.locked { self?.client } },
                changed: { [weak self] in self?.delegate?.bridgeMessagesDidChange() },
                received: { [weak self] in self?.delegate?.bridgeDidReceiveMessage($0) },
                isUSBLinked: { [weak self] in self?.usbConnectedFingerprints.contains($0.uppercased()) ?? false },
                routeForHost: configuration.routeForHost))
        workspace = BridgeWorkspaceCenter(environment: BridgeWorkspaceEnvironment(
            localAlias: { [weak self] in self?.locked { self?.configuration.alias ?? "" } ?? "" },
            isTrusted: { trust.isTrusted($0) },
            isRevoked: { trust.isRevoked($0) },
            alias: { trust.device($0)?.alias },
            isGranted: { trust.allowsWorkspace($0) },
            isUSBLinked: { [weak self] in self?.usbConnectedFingerprints.contains($0.uppercased()) ?? false }))
    }

    /// 작업 공간 허용을 켜고 끈다(v0.1.4 B1) — 끄면 그 기기의 화면도 끝난다.
    func setWorkspaceAccess(fingerprint: String, allowed: Bool) {
        guard trustStore.setWorkspace(fingerprint, allowed) else { return }
        workspace.accessResolved(fingerprint)
        if !allowed { workspace.host?.stopDisplay(for: fingerprint.uppercased()) }
        publish()
    }

    /// 허용 요청을 거절했다(허용은 그대로 꺼져 있다).
    func declineWorkspaceAccess(fingerprint: String) { workspace.accessResolved(fingerprint) }

    /// USB 통로가 섰다(끊겼다) — 그 기기로 가는 첫 번째 후보가 된다(사라진다). 인증은 그대로 mTLS 지문 고정이다.
    func setUSBDoor(fingerprint: String, port: Int?) {
        locked { usbDoors[fingerprint.uppercased()] = port }
        publish()
    }

    /// 상대가 이 주소로 보였다 — 케이블(USB 계열) 길이면 따로 기억한다(v0.1.3 B12).
    /// 루프백(USB 문)·케이블로 본 기기는 "같은 네트워크에서 봤다"로 세지 않는다(v0.1.3 B13 수리).
    private func noteAddress(_ fingerprint: String, host: String, port: Int) {
        let key = fingerprint.uppercased()
        let loopback = BridgeAddress.isLoopback(host)
        let cable = !loopback && locked({ configuration.routeForHost })(host) == BridgeRoute.usb
        locked {
            if loopback || cable { sightedOverCable.insert(key) } else { sightedOverCable.remove(key) }
            if cable, port > 0 { cableAddresses[key] = (host, port, Date()) }
            if cable { cableKnown.insert(key) }
        }
    }

    /// 신뢰 기기가 이 Mac의 보낼 목록(파일·메시지)을 확인했다 — 확인 시각과, 그 요청이 케이블 주소에서 왔는지 남긴다.
    /// 2초마다 오는 확인마다 화면을 다시 그리지 않는다: 케이블 연결 상태가 바뀌었을 때만 알린다(v0.1.3 B13 수리).
    private func notePull(_ fingerprint: String, address: String) {
        let key = fingerprint.uppercased()
        let known = locked { pullSources[key] }
        let overCable: Bool
        if let known, known.address == address {
            overCable = known.overCable
        } else {
            overCable = !BridgeAddress.isLoopback(address) && locked({ configuration.routeForHost })(address) == BridgeRoute.usb
        }
        locked {
            pullActivity[key] = Date()
            pullSources[key] = (address, overCable)
            if overCable { cableKnown.insert(key) }
        }
        refreshLinks()
    }

    /// 가져가기 기록의 경로 — 그 기기가 마지막으로 목록을 케이블로 확인했으면 "usb-pull"(v0.1.3 B13 수리, 이전에는 늘 "local-pull").
    private func pullRoute(_ fingerprint: String) -> String {
        locked({ pullSources[fingerprint.uppercased()]?.overCable }) == true ? "usb-pull" : "local-pull"
    }

    /// 지금 케이블로 이어진 기기(잠금 안에서 부른다).
    private func currentLinks(now: Date) -> [String: BridgeDeviceLink] {
        var pulls: [String: (at: Date, overCable: Bool)] = [:]
        for (key, source) in pullSources {
            if let at = pullActivity[key] { pulls[key] = (at, source.overCable) }
        }
        return BridgePresence.links(now: now, usbDoors: Set(usbDoors.keys), pulls: pulls, cableSightings: cableAddresses.mapValues(\.seen),
                                    checking: cableLinkUp ? cableKnown : [])
    }

    /// 케이블 연결이 생기거나 끊겼으면 스냅샷을 다시 알린다.
    func refreshLinks(now: Date = Date()) {
        if locked({ currentLinks(now: now) != publishedLinks }) { publish() }
    }

    /// 케이블로 닿는 주소(최근 5분 안에 본 것).
    private func freshCableAddress(_ fingerprint: String) -> (host: String, port: Int)? {
        guard let entry = locked({ cableAddresses[fingerprint.uppercased()] }), Date().timeIntervalSince(entry.seen) < 300 else { return nil }
        return (entry.host, entry.port)
    }

    /// 지금 USB 통로로 이어진 기기(지문).
    var usbConnectedFingerprints: Set<String> { locked { Set(usbDoors.keys) } }

    /// 메시지를 보낼 주소 후보 — 파일 보내기와 같은 순서(USB → LAN → 원격 터널 → 마지막 주소).
    private func messageEndpoints(_ fingerprint: String) -> [BridgeRemoteEndpoint] {
        let device = locked({ resolveDevice(fingerprint) })
            ?? BridgeDevice(fingerprint: fingerprint, alias: "", address: "", port: 0, isTrusted: true)
        // 같은 네트워크 후보는 실제 경로("local" · "usb")로 적는다.
        return sendCandidates(for: device).map { endpoint in
            guard endpoint.route == "local" else { return endpoint }
            return BridgeRemoteEndpoint(host: endpoint.host, port: endpoint.port, route: BridgeRoute.route(forHost: endpoint.host))
        }
    }

    /// 닿지 않을 때 대기 목록에 둘 기기: 최근에 목록을 확인해 간 기기이거나 Windows(가져가기를 쓴다).
    private func prefersMessageOutbox(_ fingerprint: String) -> Bool {
        if isPullClient(fingerprint) { return true }
        let trusted = trustStore.device(fingerprint)
        return trusted?.platform == "windows" || (trusted?.deviceModel?.localizedCaseInsensitiveContains("windows") ?? false)
    }

    // MARK: 수명

    func start() throws {
        let identity = try identityProvider.loadOrCreate(commonName: "NotchBridge \(configuration.alias)")
        let server = BridgeServer(identity: identity, handler: self)
        let port: UInt16
        do {
            port = try server.start(ports: configuration.ports)
        } catch let error as BridgeError {
            locked { status = .failed(error.code) }
            publish()
            throw error
        }
        staging.cleanupLeftovers()
        BridgeFolderReceiver.cleanupLeftovers(in: locked { configuration.destinationRoot })
        var discoveryRunning = false
        if configuration.discoveryEnabled {
            let discovery = BridgeDiscovery { [weak self] announcement, host in self?.handleAnnouncement(announcement, from: host) }
            do {
                try discovery.start()
                locked { self.discovery = discovery }
                discoveryRunning = true
            } catch {
                NSLog("[NotchBridge] discovery unavailable: %@", "\(error)")
            }
        }
        locked {
            self.identity = identity
            self.server = server
            self.client = BridgeClient(identity: identity)
            status = .running(port: port, discovery: discoveryRunning)
        }
        announce()
        startCableWatch()
        publish()
    }

    /// 케이블 인터페이스(Thunderbolt Bridge 등)에 새 주소가 생기면 그 자리에서 알린다(v0.1.3 B12) — 새로고침을 누르지 않아도 된다.
    /// 케이블 링크·주소가 바뀌면 시스템 알림으로 바로 다시 판정한다(v0.1.3 B13 2차 수리). 3초 점검은 알림을 놓쳤을 때를 위한 것이다.
    private func startCableWatch() {
        guard locked({ cableWatch == nil }) else { return }
        let queue = DispatchQueue(label: "app.notchbridge.cable-watch")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak self] in self?.checkCable() }
        let watch = BridgeLinkWatch { [weak self] in queue.async { self?.checkCable() } }
        locked {
            cableWatch = timer
            linkWatch = watch
            cableKnown.formUnion(trustStore.all.filter { Self.isLinkLocal($0.lastAddress) }.map(\.id))
        }
        if !watch.start() { NSLog("[NotchBridge] link notifications unavailable — checking every 3 s") }
        timer.resume()
        queue.async { [weak self] in self?.checkCable() }
    }

    /// 케이블 링크·주소를 다시 본다. 링크가 빠졌으면 케이블로 본 근거(목록 확인·알림 주소)를 그 자리에서 지운다.
    func checkCable() {
        let now = BridgeRoute.cableAddresses()
        let linkUp = locked({ configuration.cableLinkActive })()
        let appeared = locked { () -> Bool in
            defer { self.knownCableAddresses = now }
            // 케이블 인터페이스가 하나도 없으면 케이블 주소로는 닿지 않는다 — 기억을 비운다(보낼 후보에서도 빠진다).
            if now.isEmpty { self.cableAddresses.removeAll() }
            if !linkUp {
                // 케이블을 뽑았다 — 케이블 주소에서 온 확인은 더 이상 근거가 아니다(다음 확인 때 길을 다시 가른다).
                self.cableAddresses.removeAll()
                for (key, source) in self.pullSources where source.overCable { self.pullSources[key] = nil }
            }
            if linkUp != self.cableLinkUp { BridgeLog.presence.notice("cable link \(linkUp ? "active" : "inactive", privacy: .public)") }
            self.cableLinkUp = linkUp
            return self.configuration.discoveryEnabled && !now.subtracting(self.knownCableAddresses).isEmpty
        }
        if appeared {
            NSLog("[NotchBridge] cable link up — announcing")
            announce()
        }
        refreshLinks()
    }

    /// 169.254.0.0/16(링크 로컬) — 케이블로 이어졌던 기기의 마지막 주소인지 가른다.
    private static func isLinkLocal(_ address: String?) -> Bool {
        guard let address, let value = BridgeRoute.ipv4(address) else { return false }
        return value & 0xFFFF_0000 == 0xA9FE_0000
    }

    func stop() {
        let (server, discovery, client, pending, session, active) = locked {
            let captured = (self.server, self.discovery, self.client, self.pending, self.session, self.activeSend)
            self.server = nil; self.discovery = nil; self.client = nil; self.pending = nil; self.session = nil
            status = .stopped
            return captured
        }
        locked({ () -> DispatchSourceTimer? in defer { cableWatch = nil; knownCableAddresses = [] }; return cableWatch })?.cancel()
        locked({ () -> BridgeLinkWatch? in defer { linkWatch = nil; cableLinkUp = false }; return linkWatch })?.stop()
        pending?.timeout.cancel()
        pending?.respond(.status(403, message: "Receiver stopped"))
        session?.abortAll()
        if let session { finishIncoming(session, state: .failed, error: .transferInterrupted) }
        active?.task.cancel()
        discovery?.stop()
        server?.stop()
        client?.invalidate()
        publish()
    }

    var snapshot: BridgeSnapshot {
        locked { makeSnapshot(links: currentLinks(now: Date())) }
    }

    func updateDestinationRoot(_ url: URL) {
        locked { configuration.destinationRoot = url }
    }

    /// 원격 후보를 알려 줄 함수. 보낼 때 LAN 주소가 응답하지 않으면 이 주소(루프백 터널)를 쓴다.
    func setRemoteResolver(_ resolver: (@Sendable (String) -> BridgeRemoteEndpoint?)?) {
        locked { remoteResolver = resolver }
    }

    /// helper가 연결할 수신 포트.
    var listeningPort: UInt16? {
        locked { if case .running(let port, _) = status { return port } else { return nil } }
    }

    var localFingerprint: String? { locked { identity?.fingerprint } }

    // MARK: 탐색 · 기기

    /// 멀티캐스트로 자기를 알린다(새로고침).
    func announce() {
        guard let (dto, discovery) = locked({ () -> (BridgeAnnouncement, BridgeDiscovery)? in
            guard let discovery, let register = localRegister() else { return nil }
            return (BridgeAnnouncement(alias: register.alias, version: register.version, deviceModel: register.deviceModel,
                                       deviceType: register.deviceType, fingerprint: register.fingerprint, port: register.port,
                                       protocol: register.protocol, download: false, announce: true), discovery)
        }) else { return }
        discovery.send(dto)
    }

    /// IP·포트 직접 입력 — 멀티캐스트가 막힌 망과 에뮬레이터용. 인증서 지문을 돌려주며, 신뢰는 사용자가 확인 후 정한다.
    func addDevice(host: String, port: Int) async throws -> BridgeDevice {
        guard let (client, register) = locked({ () -> (BridgeClient, BridgeRegisterDTO)? in
            guard let client, let register = localRegister() else { return nil }
            return (client, register)
        }) else { throw BridgeError(.deviceNotFound, detail: "bridge not running") }
        let (info, fingerprint) = try await client.register(host: host, port: port, payload: register)
        let device = BridgeDevice(fingerprint: fingerprint, alias: info.alias, deviceModel: info.deviceModel,
                                  deviceType: info.deviceType, address: host, port: port, lastSeen: Date(),
                                  isTrusted: trustStore.isTrusted(fingerprint))
        locked { discovered[device.id] = device }
        if device.isTrusted { trustStore.updateAddress(fingerprint: fingerprint, address: host, port: port) }
        noteAddress(fingerprint, host: host, port: port)
        publish()
        return device
    }

    func trust(_ device: BridgeDevice) {
        let noAddress = device.address.isEmpty || device.port <= 0
        trustStore.trust(BridgeTrustedDevice(fingerprint: device.fingerprint, alias: device.alias, deviceModel: device.deviceModel,
                                             deviceType: device.deviceType, lastAddress: noAddress ? nil : device.address,
                                             lastPort: noAddress ? nil : device.port, trustedAt: Date(), platform: device.platform))
        publish()
    }

    /// 원격 등록(양쪽 승인) 완료 — TLS 지문을 신뢰하고 원격 등록으로 표시한다.
    func trustRemote(fingerprint: String, alias: String, deviceModel: String?, platform: String) {
        let existing = trustStore.device(fingerprint)
        trustStore.trust(BridgeTrustedDevice(fingerprint: fingerprint, alias: alias, deviceModel: deviceModel,
                                             deviceType: existing?.deviceType ?? .desktop,
                                             lastAddress: existing?.isRevoked == false ? existing?.lastAddress : nil,
                                             lastPort: existing?.isRevoked == false ? existing?.lastPort : nil,
                                             trustedAt: Date(), platform: platform, remoteEnrolled: true))
        publish()
    }

    func untrust(_ fingerprint: String) {
        trustStore.untrust(fingerprint)
        // 신뢰가 끝나면 작업 공간도 끝난다(v0.1.4 B1) — 보내던 화면을 바로 끈다.
        workspace.accessResolved(fingerprint)
        workspace.host?.stopDisplay(for: fingerprint.uppercased())
        publish()
    }

    private func handleAnnouncement(_ announcement: BridgeAnnouncement, from host: String) {
        guard let local = locked({ identity?.fingerprint }), !BridgeFingerprint.matches(local, announcement.fingerprint),
              BridgeProtocol.isCompatible(version: announcement.version), announcement.protocol == "https" else { return }
        let device = BridgeDevice(fingerprint: announcement.fingerprint, alias: announcement.alias,
                                  deviceModel: announcement.deviceModel, deviceType: announcement.deviceType,
                                  address: host, port: announcement.port, lastSeen: Date(),
                                  isTrusted: trustStore.isTrusted(announcement.fingerprint))
        locked { discovered[device.id] = device }
        if device.isTrusted { trustStore.updateAddress(fingerprint: device.fingerprint, address: host, port: device.port) }
        noteAddress(device.fingerprint, host: host, port: device.port)
        publish()
        guard announcement.announce,
              let (client, register, discovery) = locked({ () -> (BridgeClient, BridgeRegisterDTO, BridgeDiscovery?)? in
                  guard let client, let register = localRegister() else { return nil }
                  return (client, register, self.discovery)
              }) else { return }
        // 먼저 UDP로 그 상대에게 직접 답한다(v0.1.3 B12) — 들어오는 연결을 막는 PC도 자기 알림에 대한 유니캐스트 답은 받는다.
        // (그 PC는 이 답으로 이 Mac의 주소를 알고, 밖으로 나가는 연결로 register·가져가기를 한다.)
        discovery?.sendUnicast(BridgeAnnouncement(alias: register.alias, version: register.version, deviceModel: register.deviceModel,
                                                  deviceType: register.deviceType, fingerprint: register.fingerprint,
                                                  port: register.port, protocol: register.protocol, download: false, announce: false), to: host)
        // 알린 지문으로 고정한 채 register로 응답하고, 실패하면 UDP(announce: false)로 응답한다.
        client.pin(host: host, port: announcement.port, fingerprint: announcement.fingerprint)
        Task.detached {
            do {
                _ = try await client.register(host: host, port: announcement.port, payload: register)
            } catch {
                discovery?.send(BridgeAnnouncement(alias: register.alias, version: register.version, deviceModel: register.deviceModel,
                                                   deviceType: register.deviceType, fingerprint: register.fingerprint,
                                                   port: register.port, protocol: register.protocol, download: false, announce: false))
            }
        }
    }

    // MARK: 송신

    /// 파일·폴더를 보낸다. 폴더는 여기서 펼치지 않는다(메인 스레드를 막지 않게) — 차례가 오면 송신 작업이 펼친다.
    @discardableResult
    func send(files urls: [URL], to device: BridgeDevice) -> UUID {
        var files: [BridgeTransferFile] = []
        var folders: [BridgeTransferFolder] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true, values?.isSymbolicLink != true {
                folders.append(BridgeTransferFolder(name: url.lastPathComponent, path: url.path, fileCount: nil, totalBytes: nil, structureKept: nil))
                continue
            }
            let size = values?.fileSize.map(Int64.init) ?? 0
            files.append(BridgeTransferFile(fileName: url.lastPathComponent, size: size, sha256: nil, path: url.path,
                                            mimeType: BridgeFolderSend.mimeType(for: url)))
        }
        var record = BridgeTransferRecord(direction: .outgoing, peerFingerprint: device.fingerprint, peerAlias: device.alias, files: files)
        if !folders.isEmpty { record.folders = folders }
        record.transition(to: .queued)
        history.upsert(record)
        locked { sendQueue.append(record.id) }
        publish()
        pumpSendQueue()
        return record.id
    }

    func cancel(transferID: UUID) {
        locked { pullOffers[transferID.uuidString] = nil }   // 가져가기 대기 중이면 목록에서 내린다(Windows는 다음 확인 때 사라진 것을 본다)
        let (active, queuedRemoved) = locked { () -> ((id: UUID, task: Task<Void, Never>, sessionID: String?, device: BridgeDevice)?, Bool) in
            if let index = sendQueue.firstIndex(of: transferID) { sendQueue.remove(at: index); return (nil, true) }
            return (activeSend?.id == transferID ? activeSend : nil, false)
        }
        if queuedRemoved { updateRecord(transferID) { $0.transition(to: .cancelled) } }
        if let active {
            let current = history.record(id: transferID)
            let waitingForApproval = current?.state == .waitingForApproval
            active.task.cancel()
            // 전송 중이면 sessionId로, 승인 대기 중이면 sessionId 없이 알린다(상대의 승인 창을 닫게 한다).
            // 가져가기는 밀어 넣은 세션이 없다 — 목록에서 내린 것으로 Windows가 안다(주소가 없을 수도 있다).
            if current?.route?.hasSuffix("-pull") != true, active.sessionID != nil || waitingForApproval, let client = locked({ client }) {
                Task.detached { await client.cancel(host: active.device.address, port: active.device.port, sessionId: active.sessionID) }
            }
        }
        if let session = locked({ session }), session.recordID == transferID {
            session.abortAll()
            finishIncoming(session, state: .cancelled, error: .transferCancelled)
        }
        publish()
    }

    /// 실패한 전송을 같은 항목으로 다시 줄 세운다 — 수신기에는 새 세션으로 보낸다.
    func retry(transferID: UUID) {
        guard let record = history.record(id: transferID), record.direction == .outgoing, record.state == .failed else { return }
        updateRecord(transferID) { $0.transition(to: .queued) }
        locked { sendQueue.append(transferID) }
        publish()
        pumpSendQueue()
    }

    /// 한 번에 하나씩 보낸다. 작업 생성과 `activeSend` 등록을 같은 잠금 안에서 해 작업이 먼저 끝나는 경쟁을 막는다.
    private func pumpSendQueue() {
        locked {
            guard activeSend == nil, !sendQueue.isEmpty else { return }
            let id = sendQueue.removeFirst()
            guard let record = history.record(id: id) else { return }
            let device = resolveDevice(record.peerFingerprint)
                ?? BridgeDevice(fingerprint: record.peerFingerprint, alias: record.peerAlias, address: "", port: 0, isTrusted: false)
            let task = Task.detached { [weak self] in
                await self?.runSend(id: id, device: device)
                self?.finishActiveSend(id)
            }
            activeSend = (id, task, nil, device)
        }
    }

    private func finishActiveSend(_ id: UUID) {
        locked { if activeSend?.id == id { activeSend = nil } }
        pumpSendQueue()
    }

    private func runSend(id: UUID, device original: BridgeDevice) async {
        var device = original
        guard var record = history.record(id: id), let (client, register) = locked({ () -> (BridgeClient, BridgeRegisterDTO)? in
            guard let client, let register = localRegister() else { return nil }
            return (client, register)
        }) else { return }
        func move(_ state: BridgeTransferState, _ error: BridgeErrorCode? = nil) {
            record.transition(to: state, error: error)
            history.upsert(record)
            publish()
        }
        record.notice = nil
        move(.waitingForDevice)
        guard trustStore.isTrusted(device.fingerprint) else { move(.failed, .tlsVerificationFailed); return }
        // 케이블로 이어져 있으면 가져가기를 기다리지 않고 그 길로 바로 보낸다.
        let pull = isPullClient(device.fingerprint) && locked({ usbDoors[device.fingerprint.uppercased()] }) == nil
        let candidates = sendCandidates(for: device)
        guard pull || !candidates.isEmpty else { move(.failed, .deviceNotFound); return }

        // 폴더 펼치기(처음 한 번 — 다시 시도는 펼친 목록을 그대로 쓴다). 취소는 펼치는 중에도 듣는다.
        if record.folders?.contains(where: { $0.fileCount == nil }) == true {
            do {
                try Self.expandFolders(&record)
            } catch BridgeFolderScanError.cancelled {
                move(.cancelled); return
            } catch BridgeFolderScanError.tooManyFiles {
                record.notice = "폴더의 파일이 \(BridgeFolderLimits.maxFiles)개를 넘어 보내지 않았습니다 — 나눠서 보내세요"
                move(.failed, .protocolIncompatible); return
            } catch {
                record.notice = "폴더를 읽을 수 없습니다 — 접근 권한을 확인하세요"
                move(.failed, .fileAccessRevoked); return
            }
            history.upsert(record)
            publish()
        }
        Self.resetStructure(&record)   // 다시 시도하면 구조 지원 여부를 다시 묻는다
        guard !record.files.isEmpty || record.folders == nil else {
            // 받는 쪽은 파일이 없는 prepare-upload에 204로 답한다 — 빈 폴더만으로는 아무것도 만들어지지 않으므로 보내지 않는다.
            record.notice = "보낼 파일이 없습니다 — 빈 폴더이거나 모든 항목을 건너뛰었습니다"
            move(.failed, .fileNotFound); return
        }

        // 원본 확인 · SHA-256 (원본은 읽기만 한다)
        var dtos: [String: BridgeFileDTO] = [:]
        for (index, file) in record.files.enumerated() {
            guard let path = file.path, FileManager.default.isReadableFile(atPath: path) else { move(.failed, .fileNotFound); return }
            guard let hash = try? BridgeChecksum.sha256(of: URL(fileURLWithPath: path)) else { move(.failed, .fileAccessRevoked); return }
            if Task.isCancelled { move(.cancelled); return }
            record.files[index].sha256 = hash
            let id = "f\(index)"
            dtos[id] = BridgeFileDTO(id: id, fileName: file.fileName, size: file.size, fileType: file.mimeType,
                                     sha256: hash, preview: nil, metadata: nil)
        }
        // 들어오는 연결이 막힌 Windows(최근에 목록을 확인해 간 기기) — 밀어 넣지 않고 가져가게 한다.
        if pull {
            // 폴더 구조는 이 기기가 마지막 확인에서 caps=folder1을 보냈을 때만 — 아니면 펼쳐서 제안한다.
            let folder = pullClientSupportsFolders(device.fingerprint)
                ? Self.checkedManifest(for: record, includeDirectories: true, files: dtos) : nil
            Self.markStructure(&record, manifest: folder)
            await runPull(id: id, record: &record, device: device, alias: register.alias, folder: folder) { rec, state, error in
                rec.transition(to: state, error: error)
                history.upsert(rec)
                publish()
            }
            return
        }
        // 경로 선택: 후보가 하나면 그대로(이전 동작), 여럿이면 고정 지문 GET /info로 처음 응답한 곳.
        var target = candidates[0]
        if candidates.count > 1 {
            var found: BridgeRemoteEndpoint?
            for candidate in candidates {
                let timeout: TimeInterval = candidate.route == "local" ? 3 : 45
                if (try? await client.info(host: candidate.host, port: candidate.port, fingerprint: device.fingerprint, timeout: timeout)) != nil {
                    found = candidate
                    break
                }
                if Task.isCancelled { move(.cancelled); return }
            }
            guard let found else { move(.failed, .deviceOffline); return }
            target = found
        }
        let fingerprint = original.fingerprint
        let routeLabel = { [weak self] () -> String in
            // 같은 네트워크 주소는 실제로 나가는 길(USB 테더링·Thunderbolt면 "usb")을 적는다 — v0.1.3 B11.
            guard target.route != "local" else { return BridgeRoute.route(forHost: target.host) }
            return self?.currentRemoteRoute(fingerprint, port: target.port) ?? target.route
        }
        record.route = routeLabel()
        device = BridgeDevice(fingerprint: original.fingerprint, alias: original.alias, deviceModel: original.deviceModel,
                              deviceType: original.deviceType, address: target.host, port: target.port,
                              lastSeen: original.lastSeen, isTrusted: true)
        let routed = device
        locked { if activeSend?.id == id { activeSend?.device = routed } }
        client.pin(host: device.address, port: device.port, fingerprint: device.fingerprint)
        // 폴더 구조는 기능 협상 뒤에만(계약 §1). 404·실패 = 미지원 → "구조 없이 파일만"으로 펼쳐 보내고 그렇게 기록한다.
        var manifest: BridgeFolderManifestDTO?
        if record.folders?.contains(where: { $0.structureKept != false }) == true {
            let timeout: TimeInterval = target.route == "local" ? 5 : 20
            if let capabilities = await client.capabilities(host: device.address, port: device.port, fingerprint: device.fingerprint,
                                                            timeout: timeout), capabilities.supportsFolders {
                manifest = Self.checkedManifest(for: record, includeDirectories: capabilities.emptyDirectories, files: dtos)
            }
            if Task.isCancelled { move(.cancelled); return }
        }
        if record.folders != nil { Self.markStructure(&record, manifest: manifest) }
        move(.waitingForApproval)
        do {
            guard let accepted = try await client.prepareUpload(host: device.address, port: device.port,
                                                                request: BridgePrepareUploadRequest(info: register, files: dtos,
                                                                                                    nbFolder: manifest)) else {
                move(.transferring); move(.verifying); move(.completed)   // 204: 보낼 것이 없음
                return
            }
            locked { if activeSend?.id == id { activeSend?.sessionID = accepted.sessionId } }
            move(.transferring)
            var completedBytes: Int64 = 0
            // 폴더를 보냈으면 마지막 업로드의 200은 받는 쪽이 폴더 전체를 반영한 뒤에 온다(Android는 MediaStore 복사) — 그 응답만 더 기다린다(계약 §4).
            let lastUpload = record.files.indices.last { accepted.files["f\($0)"] != nil && record.files[$0].path != nil }
            let commitWait = manifest.map { BridgeClient.folderCommitTimeout(totalBytes: $0.totalBytes, entries: $0.entries.count) }
            for (index, file) in record.files.enumerated() {
                let fileID = "f\(index)"
                guard let token = accepted.files[fileID], let path = file.path else { continue }
                let base = completedBytes
                try await client.upload(host: device.address, port: device.port, sessionId: accepted.sessionId, fileId: fileID,
                                        token: token, fileURL: URL(fileURLWithPath: path),
                                        responseTimeout: index == lastUpload ? commitWait : nil) { [weak self] sent in
                    self?.reportProgress(id, bytes: base + sent)
                }
                completedBytes += file.size
                record.bytesTransferred = completedBytes
                history.upsert(record, persist: false)   // 파일마다 기록 파일을 다시 쓰지 않는다(다음 상태 전이가 쓴다)
            }
            record.route = routeLabel()   // 첫 확인이 링크를 연다 — 끝난 뒤의 실제 경로로 다시 적는다
            move(.verifying)   // 수신기가 SHA-256 확인 후 200을 줬다
            move(.completed)
        } catch let error as BridgeError {
            if Task.isCancelled || error.code == .transferCancelled { move(.cancelled) } else { move(.failed, error.code) }
        } catch {
            move(Task.isCancelled ? .cancelled : .failed, .transferInterrupted)
        }
    }

    // MARK: 폴더 보내기 (v0.1.3 B4)

    /// 대기 중인 폴더를 펼쳐 기록의 파일 목록에 붙인다(루트 이름은 대소문자 무시로 겹치지 않게). 송신 작업(메인 밖)에서만 부른다.
    static func expandFolders(_ record: inout BridgeTransferRecord, isCancelled: () -> Bool = { Task.isCancelled }) throws {
        guard var folders = record.folders else { return }
        var taken = Set(folders.filter { $0.fileCount != nil }.map { $0.name.lowercased() })
        var budget = BridgeFolderLimits.maxFiles - record.files.filter { $0.relativePath != nil }.count
        for index in folders.indices where folders[index].fileCount == nil {
            guard let path = folders[index].path else { continue }
            let root = BridgeFolderSend.uniqueRootName(BridgeFolderPath.nfc(folders[index].name), taken: taken)
            taken.insert(root.lowercased())
            let scan = try BridgeFolderScan.scan(folder: URL(fileURLWithPath: path, isDirectory: true), rootName: root,
                                                 budget: budget, isCancelled: isCancelled)
            budget -= scan.files.count
            for file in scan.files {
                // 이름은 NFC(manifest 경로의 마지막 구성 요소와 같게) — 디스크 이름은 NFD일 수 있다.
                let name = BridgeFolderPath.components(file.relativePath).last ?? file.url.lastPathComponent
                record.files.append(BridgeTransferFile(fileName: name, size: file.size, sha256: nil, path: file.url.path,
                                                       mimeType: BridgeFolderSend.mimeType(for: file.url), relativePath: file.relativePath))
            }
            folders[index].name = root
            folders[index].fileCount = scan.files.count
            folders[index].totalBytes = scan.totalBytes
            folders[index].structureKept = scan.rootIsValid ? nil : false   // 이름이 규칙에 맞지 않는 루트는 파일만
            folders[index].skipped = scan.skipped
            folders[index].unreadable = scan.unreadable
            folders[index].invalidNames = scan.invalidNames
            folders[index].emptyDirectories = scan.emptyDirectories
        }
        record.folders = folders
    }

    /// manifest를 만들고 받는 쪽과 같은 규칙으로 먼저 검사한다 — 통과하지 못하면(있어서는 안 되지만) 펼쳐 보낸다.
    static func checkedManifest(for record: BridgeTransferRecord, includeDirectories: Bool,
                                files: [String: BridgeFileDTO]) -> BridgeFolderManifestDTO? {
        guard let manifest = BridgeFolderSend.manifest(for: record, includeDirectories: includeDirectories) else { return nil }
        do {
            _ = try manifest.validate(files: files)
            return manifest
        } catch {
            NSLog("[NotchBridge] folder manifest rejected locally: %@", "\(error)")
            return nil
        }
    }

    /// 협상 전 상태 — 이름이 규칙에 맞는 루트는 nil(협상 대상), 맞지 않는 루트는 false(파일만).
    static func resetStructure(_ record: inout BridgeTransferRecord) {
        guard var folders = record.folders else { return }
        for index in folders.indices where folders[index].fileCount != nil {
            let valid = BridgeFolderPath.violation(of: folders[index].name) == nil && BridgeFolderPath.components(folders[index].name).count == 1
            folders[index].structureKept = valid ? nil : false
        }
        record.folders = folders
    }

    /// 실제로 구조를 지켜 보내는 폴더만 structureKept = true, 나머지는 false("구조 없이 파일만").
    static func markStructure(_ record: inout BridgeTransferRecord, manifest: BridgeFolderManifestDTO?) {
        guard var folders = record.folders else { return }
        let roots = Set(manifest?.roots ?? [])
        for index in folders.indices { folders[index].structureKept = roots.contains(folders[index].name) }
        record.folders = folders
    }

    private func reportProgress(_ id: UUID, bytes: Int64) {
        updateRecord(id, publishNow: false, persist: false) { $0.bytesTransferred = max($0.bytesTransferred, bytes) }
        let shouldPublish = locked { () -> Bool in
            guard Date().timeIntervalSince(lastProgressPublish) > 0.15 else { return false }
            lastProgressPublish = Date()
            return true
        }
        if shouldPublish { publish() }
    }

    // MARK: 수신 — BridgeRequestHandling

    func setEnrollmentRelay(_ relay: BridgeEnrollmentRelaying?) {
        locked { enrollmentRelay = relay }
    }

    func handle(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        if request.path == BridgeEnrollmentConstants.path {
            respond(handleEnroll(method: request.method, body: body, peer: peer))
            return
        }
        if request.path.hasPrefix(BridgePullConstants.prefix) {
            respond(handlePull(request, body: body, peer: peer))
            return
        }
        if request.path.hasPrefix(BridgeMessageConstants.path) {
            // 대기 목록 확인도 "최근에 확인해 간 기기"로 센다(가져가기를 쓰는 PC).
            if request.path == BridgeMessageConstants.outboxPath, let fingerprint = peer.fingerprint?.uppercased(), trustStore.isTrusted(fingerprint) {
                notePull(fingerprint, address: peer.address)
            }
            guard locked({ configuration.capabilities?.supportsMessages }) == true else { respond(.status(404)); return }
            respond(messages.handle(request, body: body, peer: peer))
            return
        }
        if request.path.hasPrefix(BridgeWorkspaceConstants.path) {
            guard locked({ configuration.capabilities?.supportsWorkspace }) == true else { respond(.status(404)); return }
            workspace.handle(request, body: body, peer: peer, respond: respond)
            return
        }
        if request.path == BridgeFolderLimits.capabilitiesPath {
            respond(handleCapabilities(method: request.method, peer: peer))
            return
        }
        let route = request.path.hasPrefix(BridgeProtocol.apiPrefix) ? String(request.path.dropFirst(BridgeProtocol.apiPrefix.count)) : ""
        switch (request.method, route) {
        case ("POST", "/register"):
            respond(handleRegister(body: body, peer: peer))
        case ("GET", "/info"):
            respond(localInfo().map { .json($0) } ?? .status(500))
        case ("POST", "/prepare-upload"):
            handlePrepareUpload(body: body, peer: peer, respond: respond)
        case ("POST", "/cancel"):
            respond(handleCancel(sessionID: request.query["sessionId"], peer: peer))
        default:
            respond(.status(404))
        }
    }

    /// 사전 설정 등록 프레임 교환. 이 경로는 신뢰 여부와 무관하게 받지만, 대기 중인 등록 ID·TLS 클라이언트 지문에 묶인
    /// 프레임만 helper로 넘길 뿐 다른 LocalSend 경로·받기 게이트에는 영향이 없다.
    private func handleEnroll(method: String, body: Data, peer: BridgePeer) -> BridgeHTTPResponse {
        guard method == "POST", let relay = locked({ enrollmentRelay }) else { return .status(404) }
        guard let fingerprint = peer.fingerprint else { return .status(403, message: "Client certificate required") }
        guard let request = try? BridgeJSON.decoder().decode(BridgeEnrollRequestBody.self, from: body) else {
            return .status(400, message: "Invalid body")
        }
        switch relay.exchange(id: request.id, session: request.session, clientFingerprint: fingerprint, frames: request.frames, now: Date()) {
        case .frames(let frames, let error): return .json(BridgeEnrollReplyBody(frames: frames, error: error))
        case .notFound: return .status(404)
        case .unavailable: return .status(503, message: "Enrollment service unavailable")
        case .forbidden: return .status(403, message: "Session bound to another client")
        case .rateLimited: return .status(429, message: "Too many requests")
        case .badRequest: return .status(400, message: "Invalid body")
        }
    }

    /// 기능 협상(v0.1.3 B4) — mTLS 클라이언트 인증서만 요구하고 신뢰 여부와 무관하게 답한다(비밀 없음).
    private func handleCapabilities(method: String, peer: BridgePeer) -> BridgeHTTPResponse {
        guard method == "GET", let capabilities = locked({ configuration.capabilities }) else { return .status(404) }
        guard peer.fingerprint != nil else { return .status(403, message: "Client certificate required") }
        return .json(capabilities)
    }

    // MARK: 가져가기(Windows가 먼저 접속해 받아 간다)

    /// 이 기기가 최근에 목록을 확인해 갔는지 — 그렇다면 밀어 넣지 않고 보낼 목록에 올린다.
    func isPullClient(_ fingerprint: String, now: Date = Date()) -> Bool {
        locked { pullActivity[fingerprint.uppercased()] }.map { now.timeIntervalSince($0) < BridgePullConstants.clientFreshness } ?? false
    }

    /// 이 기기의 마지막 목록 확인이 `caps=folder1`을 보냈는지.
    func pullClientSupportsFolders(_ fingerprint: String) -> Bool {
        locked { pullFolderCapable[fingerprint.uppercased()] } ?? false
    }

    private func handlePull(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer) -> BridgeHTTPResponse {
        guard let fingerprint = peer.fingerprint?.uppercased(), trustStore.isTrusted(fingerprint), !trustStore.isRevoked(fingerprint) else {
            return .status(403, message: "Paired device required")
        }
        notePull(fingerprint, address: peer.address)
        let route = String(request.path.dropFirst(BridgePullConstants.prefix.count))
        switch (request.method, route) {
        case ("GET", ""), ("GET", "/"):
            let caps = (request.query["caps"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            locked { pullFolderCapable[fingerprint] = caps.contains(BridgeFolderLimits.pullFolderCapability) }
            let offers = locked { pullOffers.values.filter { $0.fingerprint == fingerprint && $0.isOpen }.map(\.dto) }
            return .json(BridgePullInboxDTO(offers: offers.sorted { $0.id < $1.id }))
        case ("POST", "/decision"):
            guard let decision = try? BridgeJSON.decoder().decode(BridgePullDecisionDTO.self, from: body) else { return .status(400, message: "Invalid body") }
            let ok = locked { () -> Bool in
                guard var offer = pullOffers[decision.id], offer.fingerprint == fingerprint, offer.decision == nil else { return false }
                offer.decision = decision.accept
                pullOffers[decision.id] = offer
                return true
            }
            return ok ? .status(204) : .status(404)
        case ("GET", "/file"):
            guard let id = request.query["id"], let fileID = request.query["file"] else { return .status(400, message: "Invalid query") }
            let target = locked { () -> (String, Int64)? in
                guard let offer = pullOffers[id], offer.fingerprint == fingerprint, offer.decision == true, offer.isOpen,
                      let file = offer.files.first(where: { $0.id == fileID }), !offer.done.contains(fileID),
                      let path = offer.paths[fileID] else { return nil }
                return (path, file.size)
            }
            guard let (path, size) = target, FileManager.default.isReadableFile(atPath: path) else { return .status(404) }
            let stream = BridgeFileStream(url: URL(fileURLWithPath: path), length: size, onProgress: { [weak self] sent in
                self?.locked {
                    self?.pullActivity[fingerprint] = Date()
                    self?.pullOffers[id]?.served[fileID] = sent
                }
            }, onFinish: { _ in })
            return BridgeHTTPResponse(status: 200, body: Data(), contentType: "application/octet-stream", stream: stream)
        case ("POST", "/done"):
            guard let report = try? BridgeJSON.decoder().decode(BridgePullDoneDTO.self, from: body) else { return .status(400, message: "Invalid body") }
            let ok = locked { () -> Bool in
                guard var offer = pullOffers[report.id], offer.fingerprint == fingerprint, offer.decision == true,
                      offer.files.contains(where: { $0.id == report.file }) else { return false }
                if report.ok {
                    offer.done.insert(report.file)
                } else {
                    offer.failure = report.error.flatMap(BridgeErrorCode.init(rawValue:)) ?? .transferInterrupted
                }
                pullOffers[report.id] = offer
                return true
            }
            return ok ? .status(204) : .status(404)
        default:
            return .status(404)
        }
    }

    /// 보낼 목록에 올리고 Windows의 승인·내려받기·결과를 기다린다(runSend에서 SHA-256 계산 뒤).
    private func runPull(id: UUID, record: inout BridgeTransferRecord, device: BridgeDevice, alias: String,
                         folder: BridgeFolderManifestDTO?,
                         move: (inout BridgeTransferRecord, BridgeTransferState, BridgeErrorCode?) -> Void) async {
        let key = id.uuidString
        let fingerprint = device.fingerprint.uppercased()
        var files: [BridgePullFileDTO] = []
        var paths: [String: String] = [:]
        for (index, file) in record.files.enumerated() {
            guard let path = file.path, let sha = file.sha256 else { continue }
            let fileID = "f\(index)"
            files.append(BridgePullFileDTO(id: fileID, fileName: file.fileName, size: file.size, fileType: file.mimeType, sha256: sha))
            paths[fileID] = path
        }
        let local = locked { identity?.fingerprint } ?? ""
        locked {
            pullOffers[key] = BridgePullOffer(recordID: id, fingerprint: fingerprint, senderAlias: alias, senderFingerprint: local,
                                              files: files, paths: paths, decision: nil, folder: folder)
        }
        defer { locked { pullOffers[key] = nil } }
        record.route = pullRoute(fingerprint)
        move(&record, .waitingForApproval, nil)
        let approvalTimeout = max(locked { configuration.approvalTimeout }, 120)
        let started = Date()
        while true {
            if Task.isCancelled { move(&record, .cancelled, nil); return }
            guard let offer = locked({ pullOffers[key] }) else { move(&record, .cancelled, nil); return }
            let lastSeen = locked { pullActivity[fingerprint] } ?? started
            if let failure = offer.failure { move(&record, .failed, failure); return }
            switch offer.decision {
            case false?:
                move(&record, .failed, .connectionRejected)
                return
            case nil:
                if Date().timeIntervalSince(started) > approvalTimeout || Date().timeIntervalSince(lastSeen) > BridgePullConstants.activityTimeout {
                    move(&record, .failed, .deviceOffline)
                    return
                }
            case true?:
                if record.state == .waitingForApproval { move(&record, .transferring, nil) }
                reportProgress(id, bytes: offer.servedBytes)
                if offer.done.count == offer.files.count {
                    record.bytesTransferred = record.totalBytes
                    move(&record, .verifying, nil)   // Windows가 크기·SHA-256을 확인하고 확정했다고 알렸다
                    move(&record, .completed, nil)
                    return
                }
                if Date().timeIntervalSince(lastSeen) > BridgePullConstants.activityTimeout {
                    move(&record, .failed, .transferInterrupted)
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    private func handleRegister(body: Data, peer: BridgePeer) -> BridgeHTTPResponse {
        guard let dto = try? BridgeJSON.decoder().decode(BridgeRegisterDTO.self, from: body), let info = localInfo() else {
            return .status(400, message: "Invalid body")
        }
        // HTTPS에서는 본문 지문 대신 TLS 클라이언트 인증서 지문이 기준이다.
        let fingerprint = peer.fingerprint ?? dto.fingerprint
        // 원격 터널(루프백)로 온 register는 기기 주소로 기록하지 않는다 — LAN 주소를 127.0.0.1로 덮어쓰지 않게.
        if !BridgeAddress.isLoopback(peer.address),
           let local = locked({ identity?.fingerprint }), !BridgeFingerprint.matches(local, fingerprint),
           BridgeProtocol.isCompatible(version: dto.version) {
            let device = BridgeDevice(fingerprint: fingerprint, alias: dto.alias, deviceModel: dto.deviceModel, deviceType: dto.deviceType,
                                      address: peer.address, port: dto.port, lastSeen: Date(), isTrusted: trustStore.isTrusted(fingerprint))
            locked { discovered[device.id] = device }
            if device.isTrusted { trustStore.updateAddress(fingerprint: fingerprint, address: peer.address, port: dto.port) }
            noteAddress(fingerprint, host: peer.address, port: dto.port)
            publish()
        }
        return .json(info)
    }

    private func handlePrepareUpload(body: Data, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard let fingerprint = peer.fingerprint else { respond(.status(403, message: "Client certificate required")); return }
        guard let request = try? BridgeJSON.decoder().decode(BridgePrepareUploadRequest.self, from: body) else {
            let hasFolder = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["nbFolder"] != nil
            respond(.status(400, message: hasFolder ? "invalid folder manifest: malformed" : "Invalid body")); return
        }
        guard request.files.values.allSatisfy({ $0.size >= 0 && !$0.fileName.isEmpty }) else {
            respond(.status(400, message: "Invalid body")); return
        }
        guard BridgeProtocol.isCompatible(version: request.info.version) else { respond(.status(400, message: "Unsupported version")); return }
        // v0.1.3 신뢰 게이트: 해제한 기기는 승인 창 없이 거부. 원격 터널(루프백)·공인 주소의 미신뢰 기기도 거부 —
        // 같은 LAN의 처음 보는 기기(Galaxy·LocalSend 앱)는 지금처럼 승인 창으로 받는다.
        let gate = Self.receiveGate(trusted: trustStore.isTrusted(fingerprint), revoked: trustStore.isRevoked(fingerprint),
                                    address: peer.address, allowLoopbackPrompt: locked { configuration.allowsUntrustedLoopbackPrompt })
        if case .reject(let reason) = gate { respond(.status(403, message: reason)); return }
        // 폴더 manifest(v0.1.3 B4) — 승인 창을 띄우기 전에 전체를 검사하고, 하나라도 어기면 400(일부만 받지 않는다).
        // 이름 정리 전의 `files`로 검사한다. 기능을 알리지 않는 설정이면 이전처럼 무시한다(낱개 파일).
        var folderPlan: BridgeFolderPlan?
        if let manifest = request.nbFolder, locked({ configuration.capabilities?.supportsFolders == true }) {
            do {
                folderPlan = try manifest.validate(files: request.files)
            } catch {
                let reason = (error as? BridgeFolderViolation)?.reason ?? "invalid"
                respond(.status(400, message: "invalid folder manifest: \(reason)")); return
            }
        }
        if request.files.isEmpty { respond(.status(204)); return }
        let total = request.files.values.reduce(Int64(0)) { $0 + $1.size }

        let decision: BridgeHTTPResponse? = locked {
            let now = Date()
            var recent = (prepareLog[peer.address] ?? []).filter { now.timeIntervalSince($0) < 10 }
            recent.append(now)
            prepareLog[peer.address] = recent
            if recent.count > 5 { return .status(429, message: "Too many requests") }
            if let session, now.timeIntervalSince(session.lastActivity) < 120 { return .status(409, message: "Blocked by another session") }
            if pending != nil { return .status(409, message: "Blocked by another session") }
            if !BridgeStaging.hasCapacity(for: total, at: configuration.destinationRoot) {
                return .status(500, message: "Storage insufficient")
            }
            return nil
        }
        if let decision { respond(decision); return }
        if let stale = locked({ session }) {
            stale.abortAll()
            finishIncoming(stale, state: .failed, error: .transferInterrupted)
        }

        // 폴더 안 파일은 검사를 통과한 manifest 경로(NFC)의 이름을 쓴다 — 정리(sanitize)는 앞 점을 지우므로(`Root/.hidden`) 쓰지 않는다.
        let files = request.files.values.sorted { $0.id < $1.id }.map { dto -> BridgeFileDTO in
            var copy = dto
            copy.fileName = folderPlan?.files[dto.id].flatMap { BridgeFolderPath.components($0).last } ?? BridgeFileName.sanitize(dto.fileName)
            return copy
        }
        let folders = folderPlan?.summaries(sizes: Dictionary(files.map { ($0.id, $0.size) }, uniquingKeysWith: { $1 })) ?? []
        var incoming = BridgeIncomingRequest(id: UUID(), senderAlias: request.info.alias, senderModel: request.info.deviceModel,
                                             senderFingerprint: fingerprint, senderAddress: peer.address,
                                             isTrusted: trustStore.isTrusted(fingerprint), files: files)
        incoming.folders = folders
        incoming.folderFileIDs = Set(folderPlan?.files.keys.map { $0 } ?? [])
        var record = BridgeTransferRecord(id: incoming.id, direction: .incoming, peerFingerprint: fingerprint,
                                          peerAlias: request.info.alias,
                                          files: files.map { BridgeTransferFile(fileName: $0.fileName, size: $0.size, sha256: $0.sha256,
                                                                                 path: nil, mimeType: $0.fileType,
                                                                                 relativePath: folderPlan?.files[$0.id]) })
        if !folders.isEmpty { record.folders = folders }
        record.transition(to: .waitingForApproval)
        history.upsert(record)
        let timeout = DispatchWorkItem { [weak self] in self?.resolveIncoming(id: incoming.id, decision: .reject, timedOut: true) }
        let approval = PendingApproval(request: incoming, info: request.info, files: Dictionary(files.map { ($0.id, $0) }, uniquingKeysWith: { $1 }),
                                       folder: folderPlan, respond: respond, timeout: timeout)
        locked { pending = approval }
        DispatchQueue.global().asyncAfter(deadline: .now() + configuration.approvalTimeout, execute: timeout)
        publish()
    }

    /// 사용자가 수신 요청을 수락·거부한다. 신뢰한 기기도 매번 묻는다.
    func resolveIncoming(id: UUID, decision: BridgeIncomingDecision, timedOut: Bool = false) {
        guard let approval = locked({ () -> PendingApproval? in
            guard let pending, pending.request.id == id else { return nil }
            self.pending = nil
            return pending
        }) else { return }
        approval.timeout.cancel()
        let request = approval.request
        guard decision != .reject else {
            approval.respond(.status(403, message: "Rejected"))
            updateRecord(id) { $0.transition(to: .cancelled, error: timedOut ? .transferInterrupted : .connectionRejected) }
            publish()
            return
        }
        if decision == .trustAndAccept {
            trustStore.trust(BridgeTrustedDevice(fingerprint: request.senderFingerprint, alias: request.senderAlias,
                                                 deviceModel: request.senderModel, deviceType: approval.info.deviceType,
                                                 lastAddress: request.senderAddress, lastPort: approval.info.port, trustedAt: Date()))
        }
        let sessionID = UUID().uuidString
        let tokens = Dictionary(uniqueKeysWithValues: request.files.map { ($0.id, UUID().uuidString) })
        // 폴더: 받는 폴더(낱개 파일과 같은 날짜 폴더) 안에 이 세션 ID로 임시 트리를 만든다(보낸 쪽 batchId는 경로에 쓰지 않는다).
        var folder: BridgeFolderReceiver?
        if let plan = approval.folder {
            let receiver = BridgeFolderReceiver(plan: plan, receivingDirectory: destinationDirectory(), sessionID: sessionID)
            do {
                try receiver.prepare()
                folder = receiver
            } catch {
                receiver.discard()
                approval.respond(.status(500, message: "Storage insufficient"))
                updateRecord(id) { $0.transition(to: .failed, error: .storageInsufficient) }
                publish()
                return
            }
        }
        let session = IncomingSession(id: sessionID, recordID: id, peerAddress: request.senderAddress,
                                      peerFingerprint: request.senderFingerprint, senderAlias: request.senderAlias,
                                      files: approval.files, tokens: tokens, folder: folder)
        locked { self.session = session }
        if folder != nil { watchFolderSession(session) }
        updateRecord(id) { $0.transition(to: .transferring) }
        approval.respond(.json(BridgePrepareUploadResponse(sessionId: sessionID, files: tokens)))
        publish()
    }

    func openUpload(_ request: BridgeHTTPRequest, peer: BridgePeer) -> Result<BridgeUploadSink, BridgeUploadRejection> {
        guard let sessionID = request.query["sessionId"], let fileID = request.query["fileId"], let token = request.query["token"] else {
            return .failure(BridgeUploadRejection(response: .status(400, message: "Missing parameters")))
        }
        guard let session = locked({ self.session }) else {
            return .failure(BridgeUploadRejection(response: .status(409, message: "Blocked by another session")))
        }
        guard session.id == sessionID else {
            return .failure(BridgeUploadRejection(response: .status(409, message: "Blocked by another session")))
        }
        // 토큰은 prepare-upload를 보낸 IP·클라이언트 인증서에 묶인다.
        guard session.tokens[fileID] == token, session.peerAddress == peer.address,
              let fingerprint = peer.fingerprint, BridgeFingerprint.matches(fingerprint, session.peerFingerprint),
              let file = session.files[fileID], !session.isDone(fileID) else {
            return .failure(BridgeUploadRejection(response: .status(403, message: "Invalid token or IP address")))
        }
        // 청크 본문은 길이를 미리 밝히지 않는다 — 선언한 크기는 writer가 바이트마다·확정 때 확인한다.
        guard request.isChunked || request.contentLength == file.size else {
            return .failure(BridgeUploadRejection(response: .status(400, message: "Content-Length does not match size")))
        }
        do {
            let writer = try staging.makeWriter(sessionID: sessionID, fileID: fileID, size: file.size, sha256: file.sha256)
            session.attach(writer, for: fileID)
            return .success(IncomingUploadSink(service: self, session: session, fileID: fileID, writer: writer))
        } catch {
            return .failure(BridgeUploadRejection(response: .status(500, message: "Staging failed")))
        }
    }

    private func handleCancel(sessionID: String?, peer: BridgePeer) -> BridgeHTTPResponse {
        if let session = locked({ self.session }), session.id == sessionID, session.peerAddress == peer.address,
           peer.fingerprint.map({ BridgeFingerprint.matches($0, session.peerFingerprint) }) ?? false {
            session.abortAll()
            finishIncoming(session, state: .cancelled, error: .transferCancelled)
            publish()
        } else if sessionID == nil {
            // 승인 대기 중에는 송신자에게 sessionId가 없다 — 같은 송신자(IP·TLS 지문)의 대기 요청을 닫는다.
            cancelPendingApproval(from: peer)
        }
        return .status(200)
    }

    private func cancelPendingApproval(from peer: BridgePeer) {
        guard let fingerprint = peer.fingerprint, let approval = locked({ () -> PendingApproval? in
            guard let pending, pending.request.senderAddress == peer.address,
                  BridgeFingerprint.matches(pending.request.senderFingerprint, fingerprint) else { return nil }
            self.pending = nil
            return pending
        }) else { return }
        approval.timeout.cancel()
        approval.respond(.status(403, message: "Cancelled by sender"))
        updateRecord(approval.request.id) { $0.transition(to: .cancelled, error: .transferCancelled) }
        publish()
    }

    fileprivate func uploadProgressed(_ session: IncomingSession, bytes: Int64) {
        session.touch()
        reportProgress(session.recordID, bytes: session.receivedBytes(adding: bytes))
    }

    /// 파일 하나가 끝났다 — 검증·확정. 모두 끝나면 VERIFYING → COMPLETED.
    fileprivate func uploadFinished(_ session: IncomingSession, fileID: String, writer: BridgeIncomingWriter) -> BridgeHTTPResponse {
        guard let file = session.files[fileID] else { return .status(403) }
        do {
            let sha = try writer.verify()
            if let folder = session.folder, folder.contains(fileID) {
                return try folderFileFinished(session, folder: folder, fileID: fileID, writer: writer)
            }
            let directory = destinationDirectory()
            let url = try staging.finalize(writer, fileName: file.fileName, into: directory, sourceAlias: session.senderAlias)
            let allDone = session.markDone(fileID)
            // 폴더 파일이 하나도 없는 manifest(빈 폴더만 + 낱개 파일)는 세션이 끝날 때 반영한다.
            if allDone, let folder = session.folder, !folder.isFinished { try commitFolder(session, folder: folder) }
            let index = session.order.firstIndex(of: fileID)
            updateRecord(session.recordID) { record in
                guard let index, record.files.indices.contains(index) else { return }
                record.files[index].path = url.path
                record.files[index].sha256 = sha
            }
            delegate?.bridgeDidFinalizeFile(at: url, from: session.senderAlias)
            if allDone {
                updateRecord(session.recordID) { $0.transition(to: .verifying) }
                finishIncoming(session, state: .completed, error: nil)
            }
            publish()
            return .status(200)
        } catch let error as BridgeError {
            session.abortAll()
            finishIncoming(session, state: .failed, error: error.code)
            publish()
            return .status(error.code == .checksumMismatch ? 422 : 400)
        } catch {
            session.abortAll()
            finishIncoming(session, state: .failed, error: .storageInsufficient)
            publish()
            return .status(500)
        }
    }

    /// 폴더 안 파일 — 임시 트리의 자기 자리로 옮기고, 폴더 파일이 모두 모이면 루트를 한 번에 반영한다(마지막 파일의 200 전에).
    /// 기록의 파일 경로는 비워 둔다(BridgeTransferFile.path 설명). File Tray에는 폴더마다 한 번만 알린다.
    private func folderFileFinished(_ session: IncomingSession, folder: BridgeFolderReceiver, fileID: String,
                                    writer: BridgeIncomingWriter) throws -> BridgeHTTPResponse {
        if try folder.place(writer, fileID: fileID, staging: staging, sourceAlias: session.senderAlias) {
            try commitFolder(session, folder: folder)
        }
        if session.markDone(fileID) {
            updateRecord(session.recordID) { $0.transition(to: .verifying) }
            finishIncoming(session, state: .completed, error: nil)
        }
        publish()
        return .status(200)
    }

    /// 루트를 최종 이름으로 반영하고 기록에 위치를 남긴 뒤 File Tray에 폴더마다 한 번 알린다.
    private func commitFolder(_ session: IncomingSession, folder: BridgeFolderReceiver) throws {
        let committed = try folder.commit(sourceAlias: session.senderAlias)
        updateRecord(session.recordID) { record in
            for (root, url) in committed {
                guard let index = record.folders?.firstIndex(where: { BridgeFolderPath.sameScalars($0.name, root) }) else { continue }
                record.folders?[index].path = url.path
            }
        }
        committed.forEach { delegate?.bridgeDidFinalizeFile(at: $0.url, from: session.senderAlias) }
    }

    /// 폴더를 받는 세션이 멈추면(보낸 쪽이 사라짐) 임시 트리를 오래 두지 않는다.
    private func watchFolderSession(_ session: IncomingSession) {
        let idle = locked { configuration.folderSessionIdleTimeout }
        DispatchQueue.global().asyncAfter(deadline: .now() + min(idle, 30)) { [weak self] in
            guard let self, self.locked({ self.session === session }) else { return }
            if Date().timeIntervalSince(session.lastActivityDate) > idle {
                session.abortAll()
                self.finishIncoming(session, state: .failed, error: .transferInterrupted)
                self.publish()
            } else {
                self.watchFolderSession(session)
            }
        }
    }

    private func finishIncoming(_ session: IncomingSession, state: BridgeTransferState, error: BridgeErrorCode?) {
        locked { if self.session === session { self.session = nil } }
        session.folder?.discard()   // 반영을 마친 폴더면 아무것도 하지 않는다 — 끝나지 않은 폴더는 임시 트리를 지운다
        updateRecord(session.recordID) { $0.transition(to: state, error: error) }
    }

    // MARK: 공통

    /// 받기 전 신뢰 게이트(v0.1.3). 신뢰 기기는 승인 창으로, 해제한 기기는 거부, 미신뢰는 같은 LAN에서만 승인 창.
    static func receiveGate(trusted: Bool, revoked: Bool, address: String, allowLoopbackPrompt: Bool) -> BridgeReceiveGate {
        if revoked { return .reject("Device revoked") }
        if trusted || BridgeAddress.isPrivateLAN(address) { return .prompt }
        if allowLoopbackPrompt && BridgeAddress.isLoopback(address) { return .prompt }
        return .reject("Pairing required")
    }

    /// 받은 파일은 선반(직접 올린 파일)과 따로 `<저장 폴더>/받은 파일/<날짜>/`에 둔다(v0.1.3 B6, `TrayLayout`).
    private func destinationDirectory() -> URL {
        TrayLayout.receivedDirectory(root: locked { configuration.destinationRoot })
    }

    private func localRegister() -> BridgeRegisterDTO? {
        guard let identity, case .running(let port, _) = status else { return nil }
        return BridgeRegisterDTO(alias: configuration.alias, version: BridgeProtocol.version, deviceModel: configuration.deviceModel,
                                 deviceType: .desktop, fingerprint: identity.fingerprint, port: Int(port), protocol: "https", download: false)
    }

    private func localInfo() -> BridgeInfoDTO? {
        locked {
            guard let identity else { return nil }
            return BridgeInfoDTO(alias: configuration.alias, version: BridgeProtocol.version, deviceModel: configuration.deviceModel,
                                 deviceType: .desktop, fingerprint: identity.fingerprint, download: false)
        }
    }

    /// 탐색된 기기 우선, 없으면 신뢰 목록의 마지막 주소.
    private func resolveDevice(_ fingerprint: String) -> BridgeDevice? {
        if let device = discovered[fingerprint.uppercased()], device.isOnline() { return device }
        guard let trusted = trustStore.device(fingerprint), let address = trusted.lastAddress, let port = trusted.lastPort else { return nil }
        return BridgeDevice(fingerprint: trusted.fingerprint, alias: trusted.alias, deviceModel: trusted.deviceModel,
                            deviceType: trusted.deviceType, address: address, port: port, lastSeen: nil, isTrusted: true)
    }

    /// ① 최근(5분) LAN에서 본 주소 → ② 원격 터널 → ③ 신뢰 목록의 마지막 주소. 같은 주소는 한 번만.
    /// (터널 주소는 기기 주소로 저장되지 않는다 — 루프백 register는 기록하지 않고, 원격 등록은 주소 없이 신뢰한다.)
    private func sendCandidates(for device: BridgeDevice) -> [BridgeRemoteEndpoint] {
        var list: [BridgeRemoteEndpoint] = []
        // 케이블로 이어져 있으면 그 길이 먼저다(v0.1.3 B12) — 닿지 않으면 다음 후보로 넘어간다.
        if let door = locked({ usbDoors[device.fingerprint.uppercased()] }) {
            list.append(BridgeRemoteEndpoint(host: "127.0.0.1", port: door, route: BridgeRoute.usb))
        }
        // Thunderbolt·USB4 케이블 링크로 보인 주소가 있으면 사내망 주소보다 먼저다(v0.1.3 B12).
        if let cable = freshCableAddress(device.fingerprint) {
            list.append(BridgeRemoteEndpoint(host: cable.host, port: cable.port, route: "local"))
        }
        if device.isOnline(), !device.address.isEmpty, device.port > 0 {
            list.append(BridgeRemoteEndpoint(host: device.address, port: device.port, route: "local"))
        }
        if let remote = locked({ remoteResolver })?(device.fingerprint) { list.append(remote) }
        if let trusted = trustStore.device(device.fingerprint), let address = trusted.lastAddress, let port = trusted.lastPort {
            list.append(BridgeRemoteEndpoint(host: address, port: port, route: "local"))
        }
        if list.isEmpty, !device.address.isEmpty, device.port > 0 {
            list.append(BridgeRemoteEndpoint(host: device.address, port: device.port, route: "local"))
        }
        var seen = Set<String>()
        return list.filter { seen.insert("\($0.host):\($0.port)").inserted }
    }

    private func currentRemoteRoute(_ fingerprint: String, port: Int) -> String? {
        guard let remote = locked({ remoteResolver })?(fingerprint), remote.port == port else { return nil }
        return remote.route
    }

    private func updateRecord(_ id: UUID, publishNow: Bool = false, persist: Bool = true, _ change: (inout BridgeTransferRecord) -> Void) {
        guard var record = history.record(id: id) else { return }
        change(&record)
        history.upsert(record, persist: persist)
        if publishNow { publish() }
    }

    private func makeSnapshot(links: [String: BridgeDeviceLink]) -> BridgeSnapshot {
        var devices = discovered
        for trusted in trustStore.all where devices[trusted.id] == nil {
            devices[trusted.id] = BridgeDevice(fingerprint: trusted.fingerprint, alias: trusted.alias, deviceModel: trusted.deviceModel,
                                               deviceType: trusted.deviceType, address: trusted.lastAddress ?? "",
                                               port: trusted.lastPort ?? 0, lastSeen: nil, isTrusted: true)
        }
        for key in devices.keys {
            devices[key]?.isTrusted = trustStore.isTrusted(key)
            devices[key]?.isRevoked = trustStore.isRevoked(key)
            if let platform = trustStore.device(key)?.platform { devices[key]?.platform = platform }
            devices[key]?.link = trustStore.isRevoked(key) ? nil : links[key]
            // 케이블로 마지막에 본 기기가 지금 케이블로 이어져 있지 않으면, 그 시각을 "같은 네트워크에서 봤다"로 보이지 않는다(화면용 사본만).
            if links[key] == nil, sightedOverCable.contains(key) { devices[key]?.lastSeen = nil }
        }
        return BridgeSnapshot(status: status, localAlias: configuration.alias, localFingerprint: identity?.fingerprint ?? "",
                              devices: devices.values.sorted { ($0.isTrusted ? 0 : 1, $0.alias) < ($1.isTrusted ? 0 : 1, $1.alias) },
                              transfers: history.all, pendingIncoming: pending?.request)
    }

    private func publish() {
        let (snapshot, changes) = locked { () -> (BridgeSnapshot, [String]) in
            let links = currentLinks(now: Date())
            // 연결 상태가 바뀐 기기를 한 줄씩 남긴다(지문 앞 8자리만) — 실기에서 반응 시간을 같은 방법으로 잰다.
            let changes = Set(links.keys).union(publishedLinks.keys).sorted().compactMap { key -> String? in
                let old = publishedLinks[key]?.rawValue ?? "none"
                let new = links[key]?.rawValue ?? "none"
                return old == new ? nil : "\(key.prefix(8)) \(old)→\(new)"
            }
            publishedLinks = links
            return (makeSnapshot(links: links), changes)
        }
        for change in changes { BridgeLog.presence.notice("presence \(change, privacy: .public)") }
        delegate?.bridgeDidUpdate(snapshot)
    }

    @discardableResult
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

// MARK: - 수신 내부 상태

/// 서비스 잠금 안에서만 다룬다.
nonisolated private struct PendingApproval {
    let request: BridgeIncomingRequest
    let info: BridgeRegisterDTO
    let files: [String: BridgeFileDTO]
    let folder: BridgeFolderPlan?
    let respond: @Sendable (BridgeHTTPResponse) -> Void
    let timeout: DispatchWorkItem
}

nonisolated private final class IncomingSession: @unchecked Sendable {
    let id: String
    let recordID: UUID
    let peerAddress: String
    let peerFingerprint: String
    let senderAlias: String
    let files: [String: BridgeFileDTO]
    let tokens: [String: String]
    /// 폴더를 함께 받으면 임시 트리·반영 담당(v0.1.3 B4).
    let folder: BridgeFolderReceiver?
    /// 전송 기록의 파일 순서(파일 ID 정렬) — 같은 이름의 파일이 있어도 기록 항목을 정확히 찾는다.
    let order: [String]
    private let lock = NSLock()
    private var done: Set<String> = []
    private var writers: [String: BridgeIncomingWriter] = [:]
    private var progress: [String: Int64] = [:]
    private(set) var lastActivity = Date()

    init(id: String, recordID: UUID, peerAddress: String, peerFingerprint: String, senderAlias: String,
         files: [String: BridgeFileDTO], tokens: [String: String], folder: BridgeFolderReceiver? = nil) {
        self.folder = folder
        self.id = id
        self.recordID = recordID
        self.peerAddress = peerAddress
        self.peerFingerprint = peerFingerprint
        self.senderAlias = senderAlias
        self.files = files
        self.tokens = tokens
        self.order = files.keys.sorted()
    }

    func isDone(_ fileID: String) -> Bool { lock.lock(); defer { lock.unlock() }; return done.contains(fileID) }
    var lastActivityDate: Date { lock.lock(); defer { lock.unlock() }; return lastActivity }
    func touch() { lock.lock(); lastActivity = Date(); lock.unlock() }

    func attach(_ writer: BridgeIncomingWriter, for fileID: String) {
        lock.lock(); writers[fileID] = writer; lastActivity = Date(); lock.unlock()
    }

    /// 모든 파일이 끝났으면 true.
    func markDone(_ fileID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        done.insert(fileID)
        writers.removeValue(forKey: fileID)
        return done.count == files.count
    }

    func receivedBytes(adding bytes: Int64) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        return files.keys.reduce(0) { total, key in
            total + (done.contains(key) ? (files[key]?.size ?? 0) : (writers[key]?.written ?? 0))
        }
    }

    func abortAll() {
        lock.lock()
        let open = Array(writers.values)
        writers.removeAll()
        lock.unlock()
        open.forEach { $0.discard() }
    }
}

nonisolated private final class IncomingUploadSink: BridgeUploadSink, @unchecked Sendable {
    private weak var service: BridgeService?
    private let session: IncomingSession
    private let fileID: String
    private let writer: BridgeIncomingWriter

    init(service: BridgeService, session: IncomingSession, fileID: String, writer: BridgeIncomingWriter) {
        self.service = service
        self.session = session
        self.fileID = fileID
        self.writer = writer
    }

    func write(_ data: Data) throws {
        try writer.append(data)
        service?.uploadProgressed(session, bytes: Int64(data.count))
    }

    func finish() -> BridgeHTTPResponse {
        service?.uploadFinished(session, fileID: fileID, writer: writer) ?? .status(500)
    }

    func abort() {
        writer.discard()
    }
}
