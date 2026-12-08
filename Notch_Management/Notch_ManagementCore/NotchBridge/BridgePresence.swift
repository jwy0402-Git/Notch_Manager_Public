import Foundation

// MARK: - 케이블로 지금 이어진 기기(v0.1.3 B13 실기 수리)
//
// 실기에서 PC ↔ Mac Thunderbolt 케이블로 텍스트·파일이 오갔는데, Notch Manager는 그 PC를 "오프라인"으로 보였다.
// 온라인 판정이 탐색 알림·register를 본 시각(5분)뿐이었기 때문이다. 들어오는 연결을 막는 PC는 Mac에 알림이
// 닿지 않을 수 있지만, 케이블로 2초마다 Mac의 보낼 목록을 확인한다(mTLS로 지문을 확인한 요청).
//
// 여기서는 "지금 케이블로 이어져 있다"의 근거만 모은다. 보낼 주소(`resolveDevice`·`sendCandidates`)는 바꾸지 않는다.
// - USB 통로(Galaxy AOA): 문이 열려 있는 동안(끊기면 바로 사라진다).
// - 가져가기·메시지 대기 목록 확인이 케이블 주소에서 왔다: 마지막 확인 뒤 30초까지(3차 수리 — 케이블을 뽑은 것은 링크 알림으로 바로 알므로,
//   여기서는 "꽂힌 채 PC가 잠시 조용함"만 너그럽게 본다. 이전 PC 빌드는 22초씩 확인을 멈췄다 — 10초 창에서는 51초마다 표시가 뒤집혔다).
// - 케이블 주소에서 탐색 알림·register를 받았다: 90초까지(알림은 1분마다 온다).
// 케이블이 꽂혀 있다는 사실만으로는 연결로 세지 않는다 — 상대가 실제로 요청을 보냈거나 알렸을 때만이다.
// 2차 수리(실기 2026-11-26): 케이블 링크가 빠지면 서비스가 케이블 근거를 그 자리에서 지운다(`BridgeLinkWatch`).
// 링크가 살아났지만 아직 응답이 없으면, 전에 케이블로 이어졌던 기기를 "확인 중"(`checking`)으로 보인다 — 온라인으로 세지 않는다.

nonisolated enum BridgeDeviceLink: String, Equatable, Sendable {
    /// USB 케이블 직접 연결(Galaxy AOA 통로).
    case usb
    /// 케이블 네트워크(Thunderbolt Bridge · USB4 · 테더링) 위의 연결.
    case cable
    /// 케이블 링크는 살아났지만 아직 상대가 응답하지 않았다 — 온라인이 아니다.
    case checking

    /// 실제로 응답한 연결인가(`checking`은 아니다).
    var isVerified: Bool { self != .checking }
}

nonisolated enum BridgePresence {
    /// 케이블 주소에서 받은 탐색 알림·register를 연결로 세는 시간 — 상대는 1분마다 다시 알린다.
    static let cableSightingFreshness: TimeInterval = 90
    /// 케이블 주소에서 온 목록 확인을 연결로 세는 시간 — PC는 2초마다 확인하지만, 조용한 틈(실기: 이전 빌드 22~23초)에 흔들리지 않게 30초.
    /// 케이블을 뽑은 것은 이 창과 상관없이 링크 알림으로 1초 안에 안다.
    static let cablePullFreshness: TimeInterval = 30

    /// 지금 케이블로 이어진 기기(지문 → 길). USB 통로가 케이블 네트워크보다 먼저다.
    /// - pulls: 지문 → (마지막 목록 확인 시각, 그 요청이 케이블 주소에서 왔는가)
    /// - cableSightings: 지문 → 케이블 주소에서 마지막으로 알림·register를 받은 시각
    /// - checking: 케이블 링크가 살아 있는 동안 "확인 중"으로 보일 기기(전에 케이블로 이어졌던 기기). 응답한 기기는 그 길이 먼저다.
    static func links(now: Date, usbDoors: Set<String>, pulls: [String: (at: Date, overCable: Bool)],
                      cableSightings: [String: Date], checking: Set<String> = []) -> [String: BridgeDeviceLink] {
        var links: [String: BridgeDeviceLink] = [:]
        for fingerprint in checking {
            links[fingerprint.uppercased()] = .checking
        }
        for (fingerprint, pull) in pulls where pull.overCable && now.timeIntervalSince(pull.at) < cablePullFreshness {
            links[fingerprint.uppercased()] = .cable
        }
        for (fingerprint, seen) in cableSightings where now.timeIntervalSince(seen) < cableSightingFreshness {
            links[fingerprint.uppercased()] = .cable
        }
        for fingerprint in usbDoors {
            links[fingerprint.uppercased()] = .usb
        }
        return links
    }
}
