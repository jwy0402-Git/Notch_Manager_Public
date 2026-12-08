import CoreGraphics
import Foundation
import Testing

private struct DisplayVectors: Decodable {
    struct Message: Decodable { let name: String; let type: UInt8; let payloadHex: String; let hex: String; let keyframe: Bool?; let hasParameterSets: Bool?; let presentationMicros: UInt64?; let dataHex: String? }
    struct Input: Decodable { let name: String; let action: UInt8; let tool: UInt8; let pointer: UInt8; let buttons: UInt8; let x: UInt16; let y: UInt16; let pressure: UInt16; let deltaX: Int16; let deltaY: Int16; let hex: String }
    struct Plan: Decodable { let name: String; let request: BridgeDisplayRequest; let offer: BridgeDisplayOffer }
    let maxPayload: Int
    let messages: [Message]
    let inputs: [Input]
    let plans: [Plan]

    static func load(_ file: StaticString = #filePath) throws -> DisplayVectors {
        var url = URL(fileURLWithPath: "\(file)")
        for _ in 0..<3 { url.deleteLastPathComponent() }
        return try JSONDecoder().decode(DisplayVectors.self, from: Data(contentsOf: url.appendingPathComponent("NotchBridge_Shared/contracts/display_stream.json")))
    }
}

private func bytes(hex: String) -> Data {
    var out = Data(); var index = hex.startIndex
    while index < hex.endIndex { let next = hex.index(index, offsetBy: 2); out.append(UInt8(hex[index..<next], radix: 16)!); index = next }
    return out
}

@Suite("NotchBridge — 화면 흐름의 규약 (v0.1.4 B1)")
struct NotchBridgeDisplayProtocolCoreTests {
    @Test("메시지·영상 머리·입력은 공통 계약과 바이트 단위로 같다(Kotlin과 같은 파일). 조각나 와도 같은 메시지로 읽히고 모르는 종류는 그대로 넘어온다")
    func messagesMatchTheSharedContract() throws {
        let vectors = try DisplayVectors.load()
        #expect(vectors.maxPayload == BridgeDisplayMessage.maxPayload)
        var stream = Data()
        for vector in vectors.messages {
            let message = BridgeDisplayMessage(type: vector.type, payload: bytes(hex: vector.payloadHex))
            #expect(message.encoded == bytes(hex: vector.hex), "\(vector.name)")
            stream.append(message.encoded)
            if let micros = vector.presentationMicros {
                let decoded = try #require(BridgeDisplayVideoHeader.decode(message.payload))
                #expect(decoded.header == BridgeDisplayVideoHeader(keyframe: vector.keyframe == true, hasParameterSets: vector.hasParameterSets == true, presentationMicros: micros))
                #expect(decoded.data == bytes(hex: vector.dataHex ?? ""))
                #expect(BridgeDisplayVideoHeader.message(decoded.header, annexB: decoded.data) == message)
            }
        }
        stream.append(BridgeDisplayMessage(type: 200, payload: Data([1, 2, 3])).encoded)   // 다음 버전의 종류
        var parser = BridgeDisplayParser()
        var parsed: [BridgeDisplayMessage] = []
        for byte in stream { parsed += try parser.append(Data([byte])) }
        #expect(parsed.map(\.type) == vectors.messages.map(\.type) + [200])
        #expect(parsed.last?.payload == Data([1, 2, 3]))
        var strict = BridgeDisplayParser()
        #expect(throws: BridgeDisplayError.oversized) { _ = try strict.append(Data([2, 0x7F, 0, 0, 0])) }

        for vector in vectors.inputs {
            let input = BridgeDisplayInput(action: try #require(.init(rawValue: vector.action)), tool: try #require(.init(rawValue: vector.tool)), pointer: vector.pointer, buttons: vector.buttons,
                                           x: vector.x, y: vector.y, pressure: vector.pressure, deltaX: vector.deltaX, deltaY: vector.deltaY)
            #expect(input.encoded == bytes(hex: vector.hex), "\(vector.name)")
            #expect(BridgeDisplayInput.decode(bytes(hex: vector.hex)) == input, "\(vector.name)")
        }
        #expect(BridgeDisplayInput.decode(Data(count: 13)) == nil)
        #expect(BridgeDisplayInput.decode(Data([9] + [UInt8](repeating: 0, count: 13))) == nil, "an unknown action is refused, not guessed")
    }

    @Test("태블릿 화면에 맞춘 모드: Galaxy Tab S7+는 2800x1752 HiDPI 60Hz HEVC, 세로는 눕히고, 너무 크면 줄이고, 모르는 코덱은 H.264")
    func theDisplayModeFollowsTheTablet() throws {
        for plan in try DisplayVectors.load().plans {
            let offer = try #require(BridgeDisplayPlanner.plan(plan.request), "\(plan.name)")
            #expect(offer == plan.offer, "\(plan.name)")
            #expect(offer.width % 2 == 0 && offer.height % 2 == 0)
        }
        #expect(BridgeDisplayPlanner.plan(BridgeDisplayRequest(widthPixels: 320, heightPixels: 240, refreshRate: 60, densityDpi: 160, codecs: ["h264"])) == nil)
        // 본문에 크기만 있어도 읽힌다(나머지는 기본값).
        let minimal = try JSONDecoder().decode(BridgeDisplayRequest.self, from: Data(#"{"widthPixels":2800,"heightPixels":1752}"#.utf8))
        #expect(minimal.refreshRate == 60 && minimal.codecs == ["h264"])
        let tab = try #require(BridgeDisplayPlanner.plan(BridgeDisplayRequest(widthPixels: 2800, heightPixels: 1752, refreshRate: 120, densityDpi: 266, codecs: ["hevc"])))
        #expect(BridgeDisplayPlanner.bitrate(tab) == 20_603_520)
        #expect((8_000_000...40_000_000).contains(BridgeDisplayPlanner.bitrate(BridgeDisplayOffer(token: nil, width: 3840, height: 2400, fps: 60, codec: "h264", scale: 2))))
        // 좌표: 왼쪽 위 화면(음수 좌표)에서도 가장자리가 정확히 맞는다.
        let bounds = CGRect(x: -1400, y: -876, width: 1400, height: 876)
        #expect(BridgeDisplayPlanner.point(x: 0, y: 0, in: bounds) == CGPoint(x: -1400, y: -876))
        #expect(BridgeDisplayPlanner.point(x: 65535, y: 65535, in: bounds) == CGPoint(x: -1, y: -1))
    }

    @Test("토큰은 한 번만, 30초 안에만 쓸 수 있다 — 그 기기의 지문과 정한 모드가 따라온다")
    func tokensAreSingleUseAndExpire() {
        let tokens = BridgeDisplayTokens()
        let offer = BridgeDisplayOffer(token: nil, width: 2800, height: 1752, fps: 60, codec: "hevc", scale: 2)
        let start = Date()
        let token = tokens.issue(fingerprint: "ab12", offer: offer, now: start)
        #expect(token.count == 48)
        #expect(tokens.redeem("wrong", now: start) == nil && tokens.redeem(nil, now: start) == nil)
        #expect(tokens.redeem(token, now: start.addingTimeInterval(5)) == .init(fingerprint: "AB12", offer: offer))
        #expect(tokens.redeem(token, now: start.addingTimeInterval(6)) == nil, "single use")
        let late = tokens.issue(fingerprint: "AB12", offer: offer, now: start)
        #expect(tokens.redeem(late, now: start.addingTimeInterval(31)) == nil, "expired")
    }

    @Test("비추기(v0.1.4 B2): 주 화면 비율을 지키며 태블릿 크기 안에 넣는다(짝수, 키우지 않음) — 네트워크 길은 비트레이트를 절반으로(4~16Mbit)")
    func mirroringFitsTheMainScreenAndTheNetworkPathUsesLessBitrate() throws {
        let request = BridgeDisplayRequest(widthPixels: 2800, heightPixels: 1752, refreshRate: 120, densityDpi: 266, codecs: ["hevc"], mode: "mirror")
        let offer = try #require(BridgeDisplayPlanner.plan(request))
        #expect(offer.isMirror && offer.scale == 1 && offer.width == 2800 && offer.height == 1752)
        // 16:10 주 화면(3456×2234)은 세로에 맞춰 줄고, 작은 화면(1440×900)은 그대로다.
        let big = try #require(BridgeDisplayPlanner.fit(source: (3456, 2234), into: offer))
        #expect(big.height == 1752 && big.width == 2710 && big.width % 2 == 0)
        let small = try #require(BridgeDisplayPlanner.fit(source: (1440, 900), into: offer))
        #expect(small.width == 1440 && small.height == 900)
        #expect(BridgeDisplayPlanner.fit(source: (0, 0), into: offer) == nil)
        // 모드가 없거나 모르는 값이면 확장이다(이전 태블릿).
        let old = try BridgeJSON.decoder().decode(BridgeDisplayRequest.self, from: Data(#"{"widthPixels":2800,"heightPixels":1752}"#.utf8))
        #expect(old.mode == nil && BridgeDisplayPlanner.plan(old)?.isMirror == false)
        // 답에는 비추기일 때만 mode가 실린다(이전 태블릿이 모르는 값을 보지 않는다).
        let extended = try #require(BridgeDisplayPlanner.plan(BridgeDisplayRequest(widthPixels: 2800, heightPixels: 1752, refreshRate: 60, densityDpi: 266, codecs: ["hevc"])))
        #expect(!String(decoding: try BridgeJSON.encoder().encode(extended), as: UTF8.self).contains("mode"))
        let cable = BridgeDisplayPlanner.bitrate(extended)
        #expect(BridgeDisplayPlanner.bitrate(extended, overNetwork: false) == cable)
        #expect(BridgeDisplayPlanner.bitrate(extended, overNetwork: true) == min(16_000_000, max(4_000_000, cable / 2)))
        #expect(BridgeDisplayMessage(type: BridgeDisplayMessageType.ping, payload: Data()).encoded == Data([4, 0, 0, 0, 0]))
    }
}
