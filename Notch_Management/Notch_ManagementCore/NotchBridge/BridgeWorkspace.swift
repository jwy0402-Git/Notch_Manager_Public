import Foundation

// MARK: - Connected Workspace(v0.1.4 B1) — 태블릿이 이 Mac의 화면·제어·파일 선반을 쓰는 길
//
// 지금까지 신뢰 기기는 "파일·텍스트를 주고받을 수 있다"였다. v0.1.4부터 Galaxy Tab은 이 Mac의 확장 모니터가 되고
// 앱·단축키를 실행시킬 수 있다 — 그래서 신뢰와 별개로 기기마다 "작업 공간 허용"을 둔다(`BridgeTrustedDevice.workspace`).
//   · 허용은 이 Mac에서 사용자가 켠다(태블릿이 요청하면 Mac에 묻는다). 신뢰를 해제하면 함께 꺼진다.
//   · 모든 요청은 엔진의 mTLS(신뢰 지문) 위에서 온다. 허용이 없으면 상태 조회와 허용 요청 말고는 403.
//   · 화면은 케이블(USB 통로) 또는 같은 네트워크(사설 LAN 주소 — v0.1.4 B2, 사용자 지시 2026-12-08)로 연다. 원격(외부망)으로는 열지 않는다.
//
// 이 파일은 요청의 문지기다. 실제로 가상 디스플레이를 만들고 앱을 여는 것은 앱 쪽의 `BridgeWorkspaceHost`가 한다.

nonisolated enum BridgeWorkspaceConstants {
    static let path = "/api/notchbridge/v1/workspace"
    static let accessPath = path + "/access"
    static let displayPath = path + "/display"
    /// 같은 네트워크의 화면 흐름(v0.1.4 B2): `POST …/workspace/display/stream?token=…`, `Upgrade: nb-display`.
    static let displayStreamPath = displayPath + "/stream"
    static let displayUpgrade = "nb-display"
    static let protocolVersion = 1
    /// USB 서비스 흐름의 이름.
    static let displayService = "display"
}

/// `GET …/workspace` — 이 기기가 지금 무엇을 할 수 있는가.
nonisolated struct BridgeWorkspaceStatusDTO: Codable, Equatable, Sendable {
    var version = BridgeWorkspaceConstants.protocolVersion
    var platform = "macos"
    var hostAlias: String
    /// 이 기기에 작업 공간이 허용돼 있다.
    var granted: Bool
    /// 허용을 요청했고 호스트의 답을 기다린다.
    var pending: Bool
    /// 이 요청이 케이블(USB 통로)로 왔다.
    var usb: Bool
    /// 이 요청이 온 길로 화면을 열 수 있다(케이블 또는 같은 네트워크, v0.1.4 B2). 없으면(v0.1.4 B1 호스트) 케이블만.
    var displayNetwork: Bool? = nil
    /// 주 화면 비추기("mirror")를 안다(v0.1.4 B2).
    var displayMirror: Bool? = nil
    /// 이 호스트가 확장 디스플레이를 만들 수 있다.
    var display: Bool
    /// 지금 이 기기에 화면을 보내고 있다.
    var displayActive: Bool
    /// Control Deck을 쓸 수 있다(허용이 있을 때).
    var deck: Bool? = nil
}

nonisolated protocol BridgeWorkspaceHost: AnyObject, Sendable {
    /// 이 Mac이 가상 디스플레이를 만들 수 있는가.
    var displayAvailable: Bool { get }
    /// 지금 화면을 받고 있는 기기(지문).
    var activeDisplayFingerprint: String? { get }
    /// 기기가 작업 공간 허용을 요청했다 — 사용자에게 묻는다.
    func workspaceAccessRequested(fingerprint: String, alias: String)
    /// 가상 디스플레이를 준비한다(이미 그 기기의 것이 있으면 그대로 쓴다). 못 만들면 nil.
    func prepareDisplay(for fingerprint: String, offer: BridgeDisplayOffer, completion: @escaping @Sendable (BridgeDisplayOffer?) -> Void)
    /// 화면 흐름이 열렸다 — 캡처를 시작해 이 흐름으로 보낸다.
    func attachDisplay(_ stream: BridgeDisplayStream, fingerprint: String, offer: BridgeDisplayOffer) -> Bool
    func stopDisplay(for fingerprint: String)
}

nonisolated struct BridgeWorkspaceEnvironment: Sendable {
    var localAlias: @Sendable () -> String
    var isTrusted: @Sendable (String) -> Bool
    var isRevoked: @Sendable (String) -> Bool
    var alias: @Sendable (String) -> String?
    var isGranted: @Sendable (String) -> Bool
    var isUSBLinked: @Sendable (String) -> Bool
}

nonisolated final class BridgeWorkspaceCenter: @unchecked Sendable {
    private let environment: BridgeWorkspaceEnvironment
    private let lock = NSLock()
    private weak var hostReference: BridgeWorkspaceHost?
    private var pendingAccess: Set<String> = []
    let displayTokens = BridgeDisplayTokens()
    /// Control Deck — 허용된 기기의 요청만 넘긴다.
    let deck: BridgeDeckCenter

    init(environment: BridgeWorkspaceEnvironment) {
        self.environment = environment
        deck = BridgeDeckCenter(localAlias: environment.localAlias)
    }

    var host: BridgeWorkspaceHost? {
        get { lock.lock(); defer { lock.unlock() }; return hostReference }
        set { lock.lock(); hostReference = newValue; lock.unlock() }
    }

    /// 허용 요청에 호스트가 답했다(허용·거절 모두) — 기다림을 끝낸다.
    func accessResolved(_ fingerprint: String) {
        lock.lock(); pendingAccess.remove(fingerprint.uppercased()); lock.unlock()
    }

    func isPending(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pendingAccess.contains(fingerprint.uppercased())
    }

    func status(for fingerprint: String, peer: BridgePeer) -> BridgeWorkspaceStatusDTO {
        let host = self.host
        let granted = environment.isGranted(fingerprint)
        return BridgeWorkspaceStatusDTO(hostAlias: environment.localAlias(), granted: granted, pending: !granted && isPending(fingerprint),
                                        usb: arrivedOverUSB(peer, fingerprint: fingerprint),
                                        displayNetwork: arrivedOverLAN(peer), displayMirror: true, display: host?.displayAvailable ?? false,
                                        displayActive: host?.activeDisplayFingerprint?.uppercased() == fingerprint,
                                        deck: deck.host != nil)
    }

    /// 루프백으로 들어온 요청 중 USB 통로로 이어진 기기의 것만 케이블이다(원격 터널도 루프백으로 들어온다).
    private func arrivedOverUSB(_ peer: BridgePeer, fingerprint: String) -> Bool {
        BridgeAddress.isLoopback(peer.address) && environment.isUSBLinked(fingerprint)
    }

    /// 같은 네트워크에서 직접 온 요청(사설 LAN 주소). 원격 터널은 루프백으로 들어오므로 여기에 들지 않는다.
    private func arrivedOverLAN(_ peer: BridgePeer) -> Bool { BridgeAddress.isPrivateLAN(peer.address) }

    func handle(_ request: BridgeHTTPRequest, body: Data, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard let fingerprint = peer.fingerprint?.uppercased() else { respond(.status(403, message: "Client certificate required")); return }
        if environment.isRevoked(fingerprint) { respond(.status(403, message: "Device revoked")); return }
        guard environment.isTrusted(fingerprint) else { respond(.status(403, message: "Pairing required")); return }
        if BridgeDeckCenter.handles(request.path) {
            // Deck은 케이블이 아니어도 된다(같은 네트워크·원격) — 허용만 본다.
            guard environment.isGranted(fingerprint) else { respond(.status(403, message: "Workspace access required")); return }
            deck.handle(request, body: body, fingerprint: fingerprint, respond: respond)
            return
        }
        switch (request.method, request.path) {
        case ("GET", BridgeWorkspaceConstants.path):
            respond(.json(status(for: fingerprint, peer: peer)))
        case ("POST", BridgeWorkspaceConstants.accessPath):
            if !environment.isGranted(fingerprint), let host {
                lock.lock(); let fresh = pendingAccess.insert(fingerprint).inserted; lock.unlock()
                // 같은 요청을 되풀이해도 한 번만 묻는다.
                if fresh { host.workspaceAccessRequested(fingerprint: fingerprint, alias: environment.alias(fingerprint) ?? fingerprint) }
            }
            respond(.json(status(for: fingerprint, peer: peer)))
        case ("POST", BridgeWorkspaceConstants.displayPath):
            startDisplay(body: body, fingerprint: fingerprint, peer: peer, respond: respond)
        case ("POST", BridgeWorkspaceConstants.displayStreamPath):
            openNetworkStream(request, fingerprint: fingerprint, peer: peer, respond: respond)
        case ("DELETE", BridgeWorkspaceConstants.displayPath):
            guard environment.isGranted(fingerprint) else { respond(.status(403, message: "Workspace access required")); return }
            host?.stopDisplay(for: fingerprint)
            respond(.status(200))
        default:
            respond(.status(404))
        }
    }

    private func startDisplay(body: Data, fingerprint: String, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard environment.isGranted(fingerprint) else { respond(.status(403, message: "Workspace access required")); return }
        guard arrivedOverUSB(peer, fingerprint: fingerprint) || arrivedOverLAN(peer) else {
            respond(.status(409, message: "Display needs the USB cable or the same network")); return
        }
        guard let host, host.displayAvailable else { respond(.status(503, message: "Display host unavailable")); return }
        guard let request = try? BridgeJSON.decoder().decode(BridgeDisplayRequest.self, from: body), let planned = BridgeDisplayPlanner.plan(request) else {
            respond(.status(400, message: "Invalid display request")); return
        }
        if let active = host.activeDisplayFingerprint?.uppercased(), active != fingerprint {
            respond(.status(409, message: "Display in use by another device")); return
        }
        let tokens = displayTokens
        host.prepareDisplay(for: fingerprint, offer: planned) { ready in
            guard var offer = ready else { respond(.status(503, message: "Could not create the display")); return }
            offer.token = tokens.issue(fingerprint: fingerprint, offer: offer)
            respond(.json(offer))
        }
    }

    /// 같은 네트워크에서 태블릿이 화면 흐름을 연다(v0.1.4 B2). 토큰을 받은 그 기기가, 사설 LAN 주소에서, 여전히 허용된 채로 와야 한다.
    private func openNetworkStream(_ request: BridgeHTTPRequest, fingerprint: String, peer: BridgePeer, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard environment.isGranted(fingerprint) else { respond(.status(403, message: "Workspace access required")); return }
        guard arrivedOverLAN(peer) else { respond(.status(409, message: "Display stream needs the same network")); return }
        guard request.headers["upgrade"]?.lowercased() == BridgeWorkspaceConstants.displayUpgrade else { respond(.status(400, message: "Upgrade required")); return }
        guard let host else { respond(.status(503, message: "Display host unavailable")); return }
        // 다른 기기의 토큰이면 쓰지 않고 돌려놓지도 않는다(한 번 보인 토큰은 버린다).
        guard let grant = displayTokens.redeem(request.query["token"]), grant.fingerprint == fingerprint else { respond(.status(409, message: "Display token invalid")); return }
        var response = BridgeHTTPResponse.status(101)
        response.upgrade = BridgeUpgradeHandoff(protocolName: BridgeWorkspaceConstants.displayUpgrade) { stream in
            host.attachDisplay(stream, fingerprint: grant.fingerprint, offer: grant.offer)
        }
        respond(response)
    }

    /// USB 통로에서 건너편이 서비스 흐름을 열었다. 토큰이 맞고 그 기기가 여전히 허용돼 있을 때만 받는다.
    func acceptService(_ stream: BridgeUSBServiceStream) -> Bool {
        guard stream.request.service == BridgeWorkspaceConstants.displayService,
              let grant = displayTokens.redeem(stream.request.token),
              environment.isTrusted(grant.fingerprint), environment.isGranted(grant.fingerprint), let host else { return false }
        return host.attachDisplay(stream, fingerprint: grant.fingerprint, offer: grant.offer)
    }
}
