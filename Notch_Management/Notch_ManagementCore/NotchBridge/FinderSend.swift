import Foundation

// MARK: - Finder에서 보내기(v0.1.3 B10) — 서비스 메뉴 "NotchBridge로 보내기"의 판단
//
// Finder에서 파일·폴더를 고르고 우클릭 › 서비스(또는 빠른 동작 아래) › "NotchBridge로 보내기"를 누르면 앱이 그 경로를 받는다.
// Windows의 탐색기 "보내기 › NotchBridge"와 같은 규칙: 보낼 곳은 그 자리에서 항상 묻는다(기기가 하나여도 확인한다).
// 미리 앱에서 받는 기기를 골라 둘 필요가 없어야 한다 — 우클릭에서 시작해 그 자리에서 끝난다(2026-11-23 사용자 결정).
// 여기는 판단만 한다(화면·전송은 앱의 `FinderSendService`). 파일은 읽거나 바꾸지 않는다 — 경로가 있는지만 본다.

nonisolated struct FinderSendCandidate: Equatable, Sendable, Identifiable {
    var device: BridgeDevice
    var displayName: String
    /// 지금 닿는 기기(LAN에서 최근에 보였거나 원격 연결됨).
    var isOnline: Bool
    var id: String { device.id }
}

nonisolated enum FinderSendDecision: Equatable, Sendable {
    /// 기기를 고르게 한다. 첫 항목이 기본 선택(Enter)이다 — 연결된 기기 중 지난번에 고른 기기, 없으면 연결된 첫 기기.
    case choose([FinderSendCandidate])
    case unavailable(FinderSendProblem)
}

nonisolated enum FinderSendProblem: Equatable, Sendable {
    case noFiles
    case bridgeOff
    case noTrustedDevice

    var title: String {
        switch self {
        case .noFiles: return "보낼 파일이 없습니다"
        case .bridgeOff: return "NotchBridge가 꺼져 있습니다"
        case .noTrustedDevice: return "신뢰한 기기가 없습니다"
        }
    }

    var detail: String {
        switch self {
        case .noFiles: return "고른 항목을 찾을 수 없습니다(옮겨졌거나 지워졌을 수 있습니다)."
        case .bridgeOff: return "노치의 파일 트레이에서 NotchBridge를 켠 뒤 다시 보내세요."
        case .noTrustedDevice: return "노치의 파일 트레이 › NotchBridge에서 기기를 먼저 신뢰하세요."
        }
    }
}

nonisolated enum FinderSend {
    /// 서비스가 넘긴 경로를 정리한다: 파일 URL만, 지금 있는 것만, 같은 경로는 한 번만(순서 유지).
    static func items(_ urls: [URL], exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [URL] {
        var seen = Set<String>()
        return urls.filter { url in
            guard url.isFileURL else { return false }
            let path = url.standardizedFileURL.path
            return exists(path) && seen.insert(path).inserted
        }
    }

    /// 누구에게 보낼지 — 보낼 수 있으면 항상 고르게 한다(묻지 않고 보내지 않는다).
    /// `candidates`: 신뢰한 기기. `lastUsed`: 지난번에 Finder에서 고른 기기(지문).
    static func decide(items: [URL], enabled: Bool, candidates: [FinderSendCandidate], lastUsed: String? = nil) -> FinderSendDecision {
        guard !items.isEmpty else { return .unavailable(.noFiles) }
        guard enabled else { return .unavailable(.bridgeOff) }
        guard !candidates.isEmpty else { return .unavailable(.noTrustedDevice) }
        return .choose(ordered(candidates, lastUsed: lastUsed))
    }

    /// 고르는 순서: 연결된 기기 먼저(그 안에서는 지난번에 고른 기기 먼저), 연결 안 된 기기는 뒤. 그 밖의 순서는 받은 그대로.
    static func ordered(_ candidates: [FinderSendCandidate], lastUsed: String?) -> [FinderSendCandidate] {
        let last = lastUsed?.uppercased()
        func rank(_ c: FinderSendCandidate) -> Int { !c.isOnline ? 2 : (c.id.uppercased() == last ? 0 : 1) }
        return candidates.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// 고르는 창의 단추 이름: "Galaxy" · "Windows PC — 연결 안 됨".
    static func buttonTitle(_ candidate: FinderSendCandidate) -> String {
        candidate.displayName + (candidate.isOnline ? "" : " — 연결 안 됨")
    }

    /// 고르는 창·알림에 보일 한 줄: "사진.jpg 외 2개" · "폴더 '여행'".
    static func summary(_ items: [URL], isDirectory: (URL) -> Bool = { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }) -> String {
        guard let first = items.first else { return "" }
        let name = first.lastPathComponent
        let head = isDirectory(first) ? "폴더 '\(name)'" : name
        return items.count == 1 ? head : "\(head) 외 \(items.count - 1)개"
    }
}
