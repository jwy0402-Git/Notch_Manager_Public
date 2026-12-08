import Foundation

// MARK: - NotchBridge Native Remote Connectivity — Core 쪽 계약 (v0.1.3 Build 1)
//
// 원격(다른 네트워크) 전송은 별도 전송 엔진이 아니라 "주소 하나 더"다. 앱 번들의 helper(`notchbridge-remote`, Rust)가
// 자체 Signaling 서버로 신뢰 기기와 WebRTC P2P(안 되면 TURN 중계) 링크를 맺고, 기기마다 루프백 포트(127.0.0.1:N)를 연다.
// 그 포트로 접속하면 상대 기기의 LocalSend 포트까지 터널링된다 — 승인·mTLS 지문·SHA-256은 기존 엔진이 그대로 처리한다.
// 여기에는 입출력 없는 부분만 둔다: 주소 분류, 원격 후보, helper JSON 줄 프로토콜(앱의 NotchBridgeRemoteController가 쓴다).

/// 보낼 때 쓸 원격 후보. host는 항상 루프백.
nonisolated struct BridgeRemoteEndpoint: Equatable, Sendable {
    var host: String
    var port: Int
    /// "remote-direct" | "remote-relay" | "remote"(링크가 아직 없어 경로 미확정)
    var route: String
}

nonisolated enum BridgeAddress {
    /// 사설 LAN 주소(RFC1918·링크 로컬·IPv6 ULA/링크 로컬). 루프백(원격 터널)·공인 주소는 아니다.
    /// 이 밖에서 온 미신뢰 기기에는 승인 창을 띄우지 않는다.
    static func isPrivateLAN(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let b = withUnsafeBytes(of: v4.s_addr) { Array($0) }   // 네트워크 순서
            switch (b[0], b[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, 16...31): return true
            default: return false
            }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            return (b[0] & 0xFE) == 0xFC || (b[0] == 0xFE && (b[1] & 0xC0) == 0x80)
        }
        return false
    }

    static func isLoopback(_ address: String) -> Bool {
        address == "127.0.0.1" || address == "::1" || address.hasPrefix("127.")
    }
}

// MARK: - helper JSON 줄 프로토콜

nonisolated struct BridgeRemoteServer: Equatable, Sendable {
    var url: String
    var accessKey: String?
    var certSHA256: String?
}

nonisolated struct BridgeRemotePeerIdentity: Equatable, Sendable {
    var alias: String
    var model: String
    var platform: String
    var fingerprint: String
}

nonisolated enum BridgeRemoteCommand: Equatable, Sendable {
    case start(server: BridgeRemoteServer?, identity: BridgeRemotePeerIdentity, localPort: Int, forceRelay: Bool)
    case peers([(fingerprint: String, alias: String, key: String)])
    case pairStart
    case pairJoin(String)
    case pairDecide(Bool)
    case pairCancel
    case revoke(String)
    /// 대기 중인 사전 설정(비밀 포함).
    case provisions([BridgeHostProvision])
    /// LAN 등록 프레임 + TLS 클라이언트 인증서 지문.
    case enrollFrames(session: String, id: String, peerFingerprint: String, frames: [String])
    case enrollDecide(id: String, accept: Bool)
    case shutdown

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.jsonLine() == rhs.jsonLine() }

    /// helper stdin 한 줄(개행 포함). 키·접근 키가 들어 있을 수 있으므로 로그에 쓰지 않는다.
    func jsonLine() -> String {
        var object: [String: Any]
        switch self {
        case .start(let server, let identity, let localPort, let forceRelay):
            object = ["cmd": "start", "local_port": localPort, "force_relay": forceRelay,
                      "identity": ["alias": identity.alias, "model": identity.model, "platform": identity.platform,
                                   "fingerprint": identity.fingerprint]]
            if let server {
                var s: [String: Any] = ["url": server.url]
                if let key = server.accessKey, !key.isEmpty { s["access_key"] = key }
                if let pin = server.certSHA256, !pin.isEmpty { s["cert_sha256"] = pin }
                object["server"] = s
            } else {
                object["server"] = NSNull()
            }
        case .peers(let list):
            object = ["cmd": "peers", "peers": list.map { ["fingerprint": $0.fingerprint, "alias": $0.alias, "key": $0.key] }]
        case .pairStart: object = ["cmd": "pair_start"]
        case .pairJoin(let code): object = ["cmd": "pair_join", "code": code]
        case .pairDecide(let accept): object = ["cmd": "pair_decide", "accept": accept]
        case .pairCancel: object = ["cmd": "pair_cancel"]
        case .revoke(let fp): object = ["cmd": "revoke", "fingerprint": fp]
        case .provisions(let list):
            object = ["cmd": "provisions", "list": list.map { p -> [String: Any] in
                var o: [String: Any] = ["id": p.id, "secret": p.secret, "expires_at": p.expiresAt, "rejected": p.rejected]
                if let used = p.usedBy { o["used_by"] = used }
                return o
            }]
        case .enrollFrames(let session, let id, let fp, let frames):
            object = ["cmd": "enroll_frames", "session": session, "id": id, "peer_fp": fp, "frames": frames]
        case .enrollDecide(let id, let accept): object = ["cmd": "enroll_decide", "id": id, "accept": accept]
        case .shutdown: object = ["cmd": "shutdown"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

nonisolated enum BridgeRemoteSignalState: String, Equatable, Sendable {
    case disabled, connecting, connected, offline
}

nonisolated enum BridgeRemoteLink: String, Equatable, Sendable {
    case idle, connecting, connected, failed
}

nonisolated struct BridgeRemotePeerStatus: Equatable, Sendable {
    var fingerprint: String
    var online: Bool
    var link: BridgeRemoteLink
    /// "direct" | "relay" — 실제 선택된 ICE 후보 쌍. 링크가 없으면 nil.
    var route: String?
    var tunnelPort: Int
    var detail: String?

    /// 보낼 때 쓸 원격 후보 — 상대가 온라인이거나 링크가 살아 있을 때만.
    var endpoint: BridgeRemoteEndpoint? {
        guard tunnelPort > 0, online || link == .connected else { return nil }
        let label = route == "relay" ? "remote-relay" : route == "direct" ? "remote-direct" : "remote"
        return BridgeRemoteEndpoint(host: "127.0.0.1", port: tunnelPort, route: label)
    }
}

nonisolated enum BridgeRemoteEvent: Equatable, Sendable {
    case ready(version: String)
    case signal(BridgeRemoteSignalState, detail: String?, turn: Bool)
    case peer(BridgeRemotePeerStatus)
    case pairCode(code: String, expiresIn: Int)
    case pairVerify(peer: BridgeRemotePeerIdentity, sas: String)
    /// 양쪽 승인 완료. `key`는 키체인에만 둔다.
    case paired(peer: BridgeRemotePeerIdentity, key: String)
    case pairFailed(String)
    case revokedByPeer(String)
    /// LAN 등록 세션에 돌려줄 프레임.
    case enrollFrames(session: String, frames: [String])
    /// 사전 설정 등록 — Mac 사용자에게 확인 코드와 새 Windows PC를 보여 주고 승인을 받는다.
    case enrollVerify(id: String, session: String, peer: BridgeRemotePeerIdentity, sas: String, transport: String)
    /// 등록 완료. `key`는 키체인에만 둔다. `renewal`이면 이미 승인한 같은 PC의 재등록(키 갱신).
    case enrolled(id: String, session: String, peer: BridgeRemotePeerIdentity, key: String, renewal: Bool)
    case enrollFailed(id: String, session: String, reason: String)
    case error(String)

    /// helper stdout 한 줄 → 이벤트. 모르는 줄은 nil(무시).
    static func parse(_ line: String) -> BridgeRemoteEvent? {
        guard let data = line.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = o["event"] as? String else { return nil }
        func peer(_ any: Any?) -> BridgeRemotePeerIdentity? {
            guard let p = any as? [String: Any], let fp = p["fingerprint"] as? String else { return nil }
            return BridgeRemotePeerIdentity(alias: p["alias"] as? String ?? "", model: p["model"] as? String ?? "",
                                            platform: p["platform"] as? String ?? "", fingerprint: fp)
        }
        switch event {
        case "ready": return .ready(version: o["version"] as? String ?? "")
        case "signal":
            guard let state = (o["state"] as? String).flatMap(BridgeRemoteSignalState.init(rawValue:)) else { return nil }
            return .signal(state, detail: o["detail"] as? String, turn: o["turn"] as? Bool ?? false)
        case "peer":
            guard let fp = o["fingerprint"] as? String,
                  let link = (o["link"] as? String).flatMap(BridgeRemoteLink.init(rawValue:)) else { return nil }
            return .peer(BridgeRemotePeerStatus(fingerprint: fp.uppercased(), online: o["online"] as? Bool ?? false, link: link,
                                                route: o["route"] as? String, tunnelPort: o["tunnel_port"] as? Int ?? 0,
                                                detail: o["detail"] as? String))
        case "pair_code":
            guard let code = o["code"] as? String else { return nil }
            return .pairCode(code: code, expiresIn: o["expires_in"] as? Int ?? 0)
        case "pair_verify":
            guard let p = peer(o["peer"]), let sas = o["sas"] as? String else { return nil }
            return .pairVerify(peer: p, sas: sas)
        case "paired":
            guard let p = peer(o["peer"]), let key = o["key"] as? String else { return nil }
            return .paired(peer: p, key: key)
        case "pair_failed": return .pairFailed(o["reason"] as? String ?? "")
        case "revoked_by_peer":
            guard let fp = o["fingerprint"] as? String else { return nil }
            return .revokedByPeer(fp.uppercased())
        case "enroll_frames":
            guard let session = o["session"] as? String, let frames = o["frames"] as? [String] else { return nil }
            return .enrollFrames(session: session, frames: frames)
        case "enroll_verify":
            guard let id = o["id"] as? String, let session = o["session"] as? String, let p = peer(o["peer"]),
                  let sas = o["sas"] as? String else { return nil }
            return .enrollVerify(id: id, session: session, peer: p, sas: sas, transport: o["transport"] as? String ?? "")
        case "enrolled":
            guard let id = o["id"] as? String, let session = o["session"] as? String, let p = peer(o["peer"]),
                  let key = o["key"] as? String else { return nil }
            return .enrolled(id: id, session: session, peer: p, key: key, renewal: o["renewal"] as? Bool ?? false)
        case "enroll_failed":
            guard let id = o["id"] as? String, let session = o["session"] as? String else { return nil }
            return .enrollFailed(id: id, session: session, reason: o["reason"] as? String ?? "")
        case "error": return .error(o["message"] as? String ?? "")
        default: return nil
        }
    }

    /// 로그에 남겨도 되는 이름(키·코드 없이).
    var logName: String {
        switch self {
        case .ready: return "ready"
        case .signal(let s, _, _): return "signal \(s.rawValue)"
        case .peer(let p): return "peer \(BridgeFingerprint.shortCode(p.fingerprint)) \(p.link.rawValue)"
        case .pairCode: return "pair_code"
        case .pairVerify: return "pair_verify"
        case .paired(let p, _): return "paired \(BridgeFingerprint.shortCode(p.fingerprint))"
        case .pairFailed: return "pair_failed"
        case .revokedByPeer(let fp): return "revoked_by_peer \(BridgeFingerprint.shortCode(fp))"
        case .enrollFrames: return "enroll_frames"
        case .enrollVerify(_, _, let p, _, let t): return "enroll_verify \(BridgeFingerprint.shortCode(p.fingerprint)) \(t)"
        case .enrolled(_, _, let p, _, let renewal): return "enrolled \(BridgeFingerprint.shortCode(p.fingerprint))\(renewal ? " renewal" : "")"
        case .enrollFailed(_, _, let reason): return "enroll_failed \(reason)"
        case .error: return "error"
        }
    }
}
