import CoreGraphics
import Foundation

// MARK: - 유선 확장 디스플레이(v0.1.4 B1) — 화면 흐름의 규약
//
// Galaxy Tab이 케이블(USB 서비스 흐름 "display") 위에서 Mac·PC의 확장 모니터가 된다.
// 이 파일은 그 흐름 위의 바이트 규약만 안다(가상 디스플레이·캡처·인코더는 앱 쪽 `WorkspaceDisplayHost`).
// 계약 `NotchBridge_Shared/contracts/display_stream.json` — Kotlin `core/display/DisplayProtocol.kt`와 바이트 단위로 같다.
//
//   메시지 = 종류(1) + 길이(4, BE) + 본문
//   호스트 → 태블릿   1 CONFIG(JSON: 코덱·크기·주사율)   2 VIDEO(플래그 1 + 표시 시각 µs 8 + Annex-B)   3 BYE(JSON: 이유)
//   태블릿 → 호스트  16 INPUT(14바이트, 터치·펜·휠)      17 KEYFRAME(키프레임 요청)                    18 STATS(JSON)
// 모르는 종류는 건너뛴다(다음 버전이 종류를 더해도 이 버전이 끊기지 않는다).
//
// 흐름은 mTLS 밖이다. 그래서 시작은 엔진의 mTLS 요청(`POST …/workspace/display`)이고, 그 응답의 일회용 토큰을
// 서비스 흐름 OPEN에 실어야 받는다 — "이 화면 흐름은 방금 인증된, 작업 공간을 허락받은 그 기기의 것"이 이어진다.

nonisolated enum BridgeDisplayMessageType {
    static let config: UInt8 = 1
    static let video: UInt8 = 2
    /// 살아 있음(빈 메시지) — 네트워크 길에서 2초마다 보낸다.
    static let ping: UInt8 = 4
    static let bye: UInt8 = 3
    static let input: UInt8 = 16
    static let keyframe: UInt8 = 17
    static let stats: UInt8 = 18
}

nonisolated struct BridgeDisplayMessage: Equatable, Sendable {
    var type: UInt8
    var payload = Data()

    static let headerLength = 5
    /// 프레임 하나의 상한 — 넘으면 규약 위반으로 본다(끊는다).
    static let maxPayload = 8 << 20

    var encoded: Data {
        var out = Data(capacity: Self.headerLength + payload.count)
        out.append(type)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

nonisolated enum BridgeDisplayError: Error, Equatable, Sendable { case oversized, malformed }

/// 흐름의 바이트(임의의 조각)를 메시지로 자른다.
nonisolated struct BridgeDisplayParser: Sendable {
    private var buffer = Data()

    mutating func append(_ data: Data) throws -> [BridgeDisplayMessage] {
        buffer.append(data)
        var out: [BridgeDisplayMessage] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= BridgeDisplayMessage.headerLength {
            let type = buffer[offset]
            let length = Int(buffer[(offset + 1)..<(offset + 5)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length <= BridgeDisplayMessage.maxPayload else { throw BridgeDisplayError.oversized }
            let end = offset + BridgeDisplayMessage.headerLength + length
            guard buffer.endIndex >= end else { break }
            out.append(BridgeDisplayMessage(type: type, payload: Data(buffer[(offset + 5)..<end])))
            offset = end
        }
        buffer = Data(buffer[offset...])
        return out
    }
}

/// VIDEO 본문의 머리(9바이트) — 그 뒤가 Annex-B(시작 코드로 나뉜 NAL).
nonisolated struct BridgeDisplayVideoHeader: Equatable, Sendable {
    var keyframe: Bool
    /// 파라미터 세트(SPS·PPS·VPS)가 앞에 들어 있다 — 디코더를 (다시) 만들 수 있는 프레임.
    var hasParameterSets: Bool
    var presentationMicros: UInt64

    static let length = 9

    var encoded: Data {
        var out = Data([(keyframe ? 1 : 0) | (hasParameterSets ? 2 : 0)])
        withUnsafeBytes(of: presentationMicros.bigEndian) { out.append(contentsOf: $0) }
        return out
    }

    static func decode(_ payload: Data) -> (header: BridgeDisplayVideoHeader, data: Data)? {
        guard payload.count >= length else { return nil }
        let flags = payload[payload.startIndex]
        let pts = payload[(payload.startIndex + 1)..<(payload.startIndex + 9)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return (BridgeDisplayVideoHeader(keyframe: flags & 1 != 0, hasParameterSets: flags & 2 != 0, presentationMicros: pts), Data(payload[(payload.startIndex + 9)...]))
    }

    static func message(_ header: BridgeDisplayVideoHeader, annexB: Data) -> BridgeDisplayMessage {
        BridgeDisplayMessage(type: BridgeDisplayMessageType.video, payload: header.encoded + annexB)
    }
}

/// 태블릿의 입력 하나(14바이트). 좌표·필압은 0…65535로 정규화한다 — 호스트가 가상 디스플레이의 자리로 옮긴다.
nonisolated struct BridgeDisplayInput: Equatable, Sendable {
    enum Action: UInt8, Sendable { case down = 0, move, up, cancel, hover, scroll }
    enum Tool: UInt8, Sendable { case finger = 0, stylus, mouse, eraser }

    var action: Action
    var tool: Tool = .finger
    /// 손가락 번호(여러 손가락을 구분한다).
    var pointer: UInt8 = 0
    /// 비트 0 주 버튼(펜 끝·왼쪽) · 1 보조 버튼(펜 옆 버튼·오른쪽).
    var buttons: UInt8 = 0
    var x: UInt16
    var y: UInt16
    var pressure: UInt16 = 0
    /// 휠(scroll): 가로·세로 움직임(1/120 눈금 단위).
    var deltaX: Int16 = 0
    var deltaY: Int16 = 0

    static let length = 14

    var encoded: Data {
        var out = Data([action.rawValue, tool.rawValue, pointer, buttons])
        for value in [x, y, pressure, UInt16(bitPattern: deltaX), UInt16(bitPattern: deltaY)] {
            withUnsafeBytes(of: value.bigEndian) { out.append(contentsOf: $0) }
        }
        return out
    }

    static func decode(_ payload: Data) -> BridgeDisplayInput? {
        guard payload.count == length else { return nil }
        let b = [UInt8](payload)
        guard let action = Action(rawValue: b[0]), let tool = Tool(rawValue: b[1]) else { return nil }
        func u16(_ at: Int) -> UInt16 { UInt16(b[at]) << 8 | UInt16(b[at + 1]) }
        return BridgeDisplayInput(action: action, tool: tool, pointer: b[2], buttons: b[3], x: u16(4), y: u16(6), pressure: u16(8),
                                  deltaX: Int16(bitPattern: u16(10)), deltaY: Int16(bitPattern: u16(12)))
    }

    var message: BridgeDisplayMessage { BridgeDisplayMessage(type: BridgeDisplayMessageType.input, payload: encoded) }
}

// MARK: 시작 협상(mTLS 요청의 본문)

/// 태블릿이 알리는 자기 화면.
nonisolated struct BridgeDisplayRequest: Codable, Equatable, Sendable {
    var widthPixels: Int
    var heightPixels: Int
    var refreshRate: Double
    var densityDpi: Int
    /// 태블릿이 풀 수 있는 코덱("hevc" · "h264"), 좋아하는 순서.
    var codecs: [String]
    /// "extend"(가상 디스플레이 — 기본) · "mirror"(주 화면을 그대로 비춘다). 없으면 extend(v0.1.4 B1 태블릿).
    var mode: String?

    init(widthPixels: Int, heightPixels: Int, refreshRate: Double, densityDpi: Int, codecs: [String], mode: String? = nil) {
        self.widthPixels = widthPixels; self.heightPixels = heightPixels; self.refreshRate = refreshRate; self.densityDpi = densityDpi; self.codecs = codecs
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        widthPixels = try c.decode(Int.self, forKey: .widthPixels)
        heightPixels = try c.decode(Int.self, forKey: .heightPixels)
        refreshRate = try c.decodeIfPresent(Double.self, forKey: .refreshRate) ?? 60
        densityDpi = try c.decodeIfPresent(Int.self, forKey: .densityDpi) ?? 160
        codecs = try c.decodeIfPresent([String].self, forKey: .codecs) ?? ["h264"]
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
    }
}

/// 호스트가 정한 화면(가상 디스플레이의 실제 모드)과 서비스 흐름을 여는 토큰. CONFIG 메시지도 같은 모양이다(토큰 없이).
nonisolated struct BridgeDisplayOffer: Codable, Equatable, Sendable {
    var token: String?
    /// 영상의 픽셀 크기.
    var width: Int
    var height: Int
    var fps: Int
    var codec: String
    /// 1이면 픽셀=점, 2면 HiDPI(점 크기는 절반).
    var scale: Int
    /// "mirror"면 주 화면을 비춘다(가상 디스플레이 없음). 없으면 확장.
    var mode: String? = nil

    var isMirror: Bool { mode == BridgeDisplayPlanner.modeMirror }
}

/// 화면 흐름이 지나는 길 하나(v0.1.4 B2) — USB 서비스 흐름이거나, 태블릿이 같은 네트워크에서 이 Mac의 서버에 연 연결.
/// 메시지는 어느 길이든 같다.
nonisolated protocol BridgeDisplayStream: AnyObject, Sendable {
    var onData: (@Sendable (Data) -> Void)? { get set }
    var onClosed: (@Sendable () -> Void)? { get set }
    /// 아직 나가지 못하고 밀린 바이트.
    var backlog: Int { get }
    /// 네트워크 길인가 — 비트레이트를 낮춰 잡는다.
    var overNetwork: Bool { get }
    func send(_ data: Data)
    func close()
}

nonisolated enum BridgeDisplayPlanner {
    static let codecHEVC = "hevc"
    static let codecH264 = "h264"
    static let modeMirror = "mirror"
    static let modeExtend = "extend"
    /// 가상 디스플레이의 픽셀 상한(가로·세로). 태블릿이 더 크다고 알려도 넘지 않는다.
    static let maxPixels = (width: 3840, height: 2400)
    static let minPixels = (width: 640, height: 400)

    /// 태블릿 화면에 맞춘 모드. 가로로 눕힌 화면만 만든다(세로로 온 값은 눕힌다), 짝수 픽셀, 30~60Hz.
    /// 가로 2000픽셀 이상이면 HiDPI(2배) — 태블릿의 촘촘한 화면에서 글자가 Mac 화면처럼 보인다.
    static func plan(_ request: BridgeDisplayRequest) -> BridgeDisplayOffer? {
        var (w, h) = (max(request.widthPixels, request.heightPixels), min(request.widthPixels, request.heightPixels))
        guard w >= minPixels.width, h >= minPixels.height else { return nil }
        if w > maxPixels.width || h > maxPixels.height {
            let shrink = min(Double(maxPixels.width) / Double(w), Double(maxPixels.height) / Double(h))
            (w, h) = (Int(Double(w) * shrink), Int(Double(h) * shrink))
        }
        let scale = w >= 2000 ? 2 : 1
        // HiDPI는 점 크기가 정수여야 하고, 인코더는 짝수 픽셀을 원한다 — 4의 배수로 내린다.
        let step = scale == 2 ? 4 : 2
        (w, h) = (w / step * step, h / step * step)
        let fps = min(60, max(30, Int(request.refreshRate.rounded())))
        let codec = request.codecs.first { $0 == codecHEVC || $0 == codecH264 } ?? codecH264
        let mirror = request.mode == modeMirror
        // 비추기는 주 화면의 그림을 줄여 보내는 것이라 HiDPI 배율이 없다(실제 크기는 호스트가 주 화면 비율에 맞춘다).
        return BridgeDisplayOffer(token: nil, width: w, height: h, fps: fps, codec: codec, scale: mirror ? 1 : scale, mode: mirror ? modeMirror : nil)
    }

    /// 비추기: `source`(주 화면 픽셀) 비율을 지키며 `offer`(태블릿에 맞춘 크기) 안에 들어가는 가장 큰 짝수 크기. 원본보다 키우지 않는다.
    static func fit(source: (width: Int, height: Int), into offer: BridgeDisplayOffer) -> (width: Int, height: Int)? {
        guard source.width > 0, source.height > 0 else { return nil }
        let ratio = min(Double(offer.width) / Double(source.width), Double(offer.height) / Double(source.height), 1)
        let (w, h) = (Int(Double(source.width) * ratio) / 2 * 2, Int(Double(source.height) * ratio) / 2 * 2)
        return w >= minPixels.width / 2 && h >= minPixels.height / 2 ? (w, h) : nil
    }

    /// 네트워크 길의 비트레이트(bit/s) — 케이블 값의 절반, 4~16Mbit. Wi-Fi가 밀리면 프레임을 버리는 규칙은 같다.
    static func bitrate(_ offer: BridgeDisplayOffer, overNetwork: Bool) -> Int {
        overNetwork ? min(16_000_000, max(4_000_000, bitrate(offer) / 2)) : bitrate(offer)
    }

    /// 목표 비트레이트(bit/s) — 픽셀·주사율에 비례, 8~40Mbit. 케이블(USB 2.0도 수백 Mbit)에는 여유가 크다.
    static func bitrate(_ offer: BridgeDisplayOffer) -> Int {
        let perPixel = offer.codec == codecHEVC ? 0.07 : 0.1
        return min(40_000_000, max(8_000_000, Int(Double(offer.width * offer.height * offer.fps) * perPixel)))
    }

    /// 정규화 좌표(0…65535)를 디스플레이의 전역 좌표(점)로.
    static func point(x: UInt16, y: UInt16, in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + (Double(x) / 65535) * (bounds.width - 1), y: bounds.minY + (Double(y) / 65535) * (bounds.height - 1))
    }
}

/// 일회용 토큰 — mTLS 요청으로 발급하고, 서비스 흐름 OPEN에서 한 번 쓴다. 30초 안에 쓰지 않으면 사라진다.
nonisolated final class BridgeDisplayTokens: @unchecked Sendable {
    struct Grant: Equatable, Sendable {
        var fingerprint: String
        var offer: BridgeDisplayOffer
    }

    private let lock = NSLock()
    private var grants: [String: (grant: Grant, expires: Date)] = [:]
    static let lifetime: TimeInterval = 30

    func issue(fingerprint: String, offer: BridgeDisplayOffer, now: Date = Date()) -> String {
        let token = (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        lock.lock(); defer { lock.unlock() }
        grants = grants.filter { $0.value.expires > now }
        grants[token] = (Grant(fingerprint: fingerprint.uppercased(), offer: offer), now.addingTimeInterval(Self.lifetime))
        return token
    }

    /// 맞으면 그 허락을 돌려주고 지운다(다시 쓸 수 없다).
    func redeem(_ token: String?, now: Date = Date()) -> Grant? {
        guard let token else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard let found = grants.removeValue(forKey: token), found.expires > now else { return nil }
        return found.grant
    }
}
