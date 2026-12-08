import Foundation

// MARK: - Control Deck(v0.1.4 B1)
//
// 태블릿이 Mac·PC를 다루는 판(앱 열기 · 단축키 · 미디어 · 시스템 · 상태 보기). 판의 배치는 태블릿이 갖고, 실행은 호스트가 한다:
// 태블릿은 "무엇을"만 보내고(종류 + 대상), 호스트가 정해진 다섯 종류 안에서 읽어 실행한다 — 셸 명령·스크립트·파일 경로는 종류에 없다.
// 작업 공간 허용(신뢰와 별개)이 있는 기기의 요청만 받는다. 계약: `NotchBridge_Shared/contracts/deck.json`.

nonisolated enum BridgeDeckConstants {
    static let path = BridgeWorkspaceConstants.path + "/deck"
    static let statsPath = path + "/stats"
    static let runPath = path + "/run"
    static let iconPrefix = path + "/icon/"
    static let maxURLLength = 2048
}

/// 태블릿이 보내는 동작 하나.
nonisolated struct BridgeDeckAction: Codable, Equatable, Sendable {
    var kind: String
    var target: String
}

nonisolated enum BridgeDeckMediaKey: String, CaseIterable, Sendable { case playPause, next, previous, volumeUp, volumeDown, mute }
nonisolated enum BridgeDeckSystemAction: String, CaseIterable, Sendable { case lockScreen, sleepDisplay }

/// 단축키 하나: 보조 키들 + 키 하나. 표기는 소문자, "+"로 잇고, 보조 키는 ctrl · alt · shift · meta 순서(meta = Mac의 ⌘, Windows의 ⊞).
nonisolated struct BridgeDeckChord: Equatable, Sendable {
    var control = false
    var alt = false
    var shift = false
    var meta = false
    var key: String

    static let namedKeys: Set<String> = ["enter", "tab", "space", "escape", "backspace", "delete", "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
                                         "minus", "equal", "comma", "period", "slash", "semicolon", "quote", "bracketleft", "bracketright", "backslash", "grave"]

    static func isKey(_ name: String) -> Bool {
        if namedKeys.contains(name) { return true }
        if name.count == 1, let c = name.unicodeScalars.first { return (c.value >= 97 && c.value <= 122) || (c.value >= 48 && c.value <= 57) }
        if name.hasPrefix("f"), let n = Int(name.dropFirst()), String(n) == name.dropFirst() { return (1...24).contains(n) }
        return false
    }

    /// 사람이 적은 표기("Cmd + Shift + 4")를 읽는다. 키가 없거나 둘이거나, 보조 키가 겹치거나, 모르는 이름이면 nil.
    static func parse(_ text: String) -> BridgeDeckChord? {
        var chord = BridgeDeckChord(key: "")
        for raw in text.split(separator: "+", omittingEmptySubsequences: false) {
            let token = raw.trimmingCharacters(in: .whitespaces).lowercased()
            switch token {
            case "ctrl", "control": if chord.control { return nil }; chord.control = true
            case "alt", "option", "opt": if chord.alt { return nil }; chord.alt = true
            case "shift": if chord.shift { return nil }; chord.shift = true
            case "meta", "cmd", "command", "win", "super": if chord.meta { return nil }; chord.meta = true
            default:
                guard chord.key.isEmpty, isKey(token) else { return nil }
                chord.key = token
            }
        }
        return chord.key.isEmpty ? nil : chord
    }

    var canonical: String {
        ((control ? ["ctrl"] : []) + (alt ? ["alt"] : []) + (shift ? ["shift"] : []) + (meta ? ["meta"] : []) + [key]).joined(separator: "+")
    }
}

/// 읽어 낸 동작 — 호스트는 이 다섯 가지만 실행한다.
nonisolated enum BridgeDeckCommand: Equatable, Sendable {
    case app(String)
    case url(URL)
    case keys(BridgeDeckChord)
    case media(BridgeDeckMediaKey)
    case system(BridgeDeckSystemAction)

    static func parse(_ action: BridgeDeckAction) -> BridgeDeckCommand? {
        let target = action.target
        switch action.kind {
        case "app":
            // 앱의 식별자(Mac: 번들 ID, Windows: 호스트가 목록에서 준 ID) — 경로가 아니다. 목록에 있는지는 호스트가 실행 전에 확인한다.
            guard !target.isEmpty, target.count <= 255, !target.contains("/"), !target.contains("\\"), !target.contains("..") else { return nil }
            return .app(target)
        case "url":
            guard target.count <= BridgeDeckConstants.maxURLLength, let url = URL(string: target), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
            return .url(url)
        case "keys": return BridgeDeckChord.parse(target).map(BridgeDeckCommand.keys)
        case "media": return BridgeDeckMediaKey(rawValue: target).map(BridgeDeckCommand.media)
        case "system": return BridgeDeckSystemAction(rawValue: target).map(BridgeDeckCommand.system)
        default: return nil
        }
    }
}

nonisolated struct BridgeDeckApp: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// 지금 실행 중이다.
    var running: Bool?
}

/// `GET …/workspace/deck` — 이 호스트에서 고를 수 있는 것.
nonisolated struct BridgeDeckCatalogDTO: Codable, Equatable, Sendable {
    var version = 1
    var platform = "macos"
    var hostAlias: String
    var apps: [BridgeDeckApp]
    var media: [String] = BridgeDeckMediaKey.allCases.map(\.rawValue)
    var system: [String] = BridgeDeckSystemAction.allCases.map(\.rawValue)
    /// 단축키를 보낼 수 있다(Mac: 손쉬운 사용 권한이 있어야 한다).
    var keys: Bool
}

/// `GET …/workspace/deck/stats` — 상태 위젯의 값. 알 수 없는 값은 뺀다.
nonisolated struct BridgeDeckStatsDTO: Codable, Equatable, Sendable {
    /// 0…1.
    var cpu: Double?
    var memoryUsed: Int64?
    var memoryTotal: Int64?
    var diskFree: Int64?
    var diskTotal: Int64?
    /// 0…1.
    var battery: Double?
    var charging: Bool?
    var uptimeSeconds: Int64?
    /// 지금 맨 앞의 앱.
    var frontApp: String?
}

nonisolated struct BridgeDeckRunResult: Codable, Equatable, Sendable {
    var ok: Bool
    /// 실패했을 때 사용자에게 보일 이유.
    var message: String?
}

/// 실행하는 쪽(앱) — 엔진은 읽고 확인만 한다.
nonisolated protocol BridgeDeckHost: AnyObject, Sendable {
    func deckApps() -> [BridgeDeckApp]
    var deckKeysAvailable: Bool { get }
    func deckStats() -> BridgeDeckStatsDTO
    /// 앱 아이콘(PNG). 없으면 nil.
    func deckIcon(appID: String) -> Data?
    func runDeck(_ command: BridgeDeckCommand, from fingerprint: String, completion: @escaping @Sendable (BridgeDeckRunResult) -> Void)
}

/// Deck 요청의 문지기. `BridgeWorkspaceCenter`가 신뢰·허용을 확인한 뒤에만 부른다.
nonisolated final class BridgeDeckCenter: @unchecked Sendable {
    private let lock = NSLock()
    private weak var hostReference: BridgeDeckHost?
    private let localAlias: @Sendable () -> String

    init(localAlias: @escaping @Sendable () -> String) { self.localAlias = localAlias }

    var host: BridgeDeckHost? {
        get { lock.lock(); defer { lock.unlock() }; return hostReference }
        set { lock.lock(); hostReference = newValue; lock.unlock() }
    }

    static func handles(_ path: String) -> Bool { path == BridgeDeckConstants.path || path.hasPrefix(BridgeDeckConstants.path + "/") }

    func handle(_ request: BridgeHTTPRequest, body: Data, fingerprint: String, respond: @escaping @Sendable (BridgeHTTPResponse) -> Void) {
        guard let host else { respond(.status(503, message: "Deck host unavailable")); return }
        switch (request.method, request.path) {
        case ("GET", BridgeDeckConstants.path):
            respond(.json(BridgeDeckCatalogDTO(hostAlias: localAlias(), apps: host.deckApps(), keys: host.deckKeysAvailable)))
        case ("GET", BridgeDeckConstants.statsPath):
            respond(.json(host.deckStats()))
        case ("POST", BridgeDeckConstants.runPath):
            guard let action = try? BridgeJSON.decoder().decode(BridgeDeckAction.self, from: body), let command = BridgeDeckCommand.parse(action) else {
                respond(.status(400, message: "Unknown deck action")); return
            }
            // 앱은 호스트가 내준 목록 안의 것만 연다.
            if case .app(let id) = command, !host.deckApps().contains(where: { $0.id == id }) { respond(.status(404, message: "App not found")); return }
            if case .keys = command, !host.deckKeysAvailable { respond(.json(BridgeDeckRunResult(ok: false, message: "이 Mac에서 손쉬운 사용 권한이 없어 단축키를 보낼 수 없습니다."))); return }
            host.runDeck(command, from: fingerprint) { respond(.json($0)) }
        case ("GET", let path) where path.hasPrefix(BridgeDeckConstants.iconPrefix):
            let id = String(path.dropFirst(BridgeDeckConstants.iconPrefix.count)).removingPercentEncoding ?? ""
            guard case .app(let app)? = BridgeDeckCommand.parse(BridgeDeckAction(kind: "app", target: id)), let png = host.deckIcon(appID: app) else { respond(.status(404)); return }
            respond(BridgeHTTPResponse(status: 200, body: png, contentType: "image/png"))
        default:
            respond(.status(404))
        }
    }
}
