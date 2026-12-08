import Foundation

// MARK: - USB 직접 연결(v0.1.3 B12) — Android Open Accessory 규칙(순수 값·판단)
//
// 케이블로 꽂힌 Android 휴대폰을 "액세서리 모드"로 바꾸면(벤더 요청 51·52·53) 휴대폰이 Google의 액세서리 ID로 다시 잡히고,
// 벌크 끝점 한 쌍이 생긴다 — 그 위에 `BridgeUSBMux`를 올린다. 테더링·개발자 옵션·드라이버가 필요 없다.
// 여기에는 판단과 값만 둔다(어느 기기에 말을 걸지, 식별 문자열, 끝점 찾기). 실제 USB 입출력은 앱의 `BridgeUSBHost`.

nonisolated enum BridgeUSBAccessory {
    /// 휴대폰의 NotchBridge가 받는 식별 문자열 — Android `res/xml/accessory_filter.xml`과 정확히 같아야 그 앱이 열린다.
    static let manufacturer = "NixusLab"
    static let model = "NotchBridge"
    static let version = "1"
    /// 순서: 제조사 · 모델 · 설명 · 버전 · 주소 · 일련번호(요청 52의 index 0~5).
    static let strings = [manufacturer, model, "NotchBridge USB Link", version, "", "notchbridge"]

    static let requestGetProtocol: UInt8 = 51
    static let requestSendString: UInt8 = 52
    static let requestStart: UInt8 = 53

    static let googleVendor = 0x18D1
    /// 액세서리 모드의 제품 ID(0x2D00 액세서리 · 0x2D01 액세서리+ADB · 0x2D02~05 오디오 조합).
    static func isAccessory(vendor: Int, product: Int) -> Bool {
        vendor == googleVendor && (0x2D00...0x2D05).contains(product)
    }

    /// Android 휴대폰을 만드는 회사의 USB 벤더 ID — 여기 없는 기기에는 말을 걸지 않는다.
    static let phoneVendors: Set<Int> = [0x04E8, 0x18D1, 0x22B8, 0x2717, 0x12D1, 0x0BB4, 0x054C, 0x0FCE, 0x1004, 0x2A70, 0x22D9, 0x2D95, 0x2A45, 0x0E8D, 0x05C6, 0x19D2, 0x17EF, 0x0B05, 0x2916]

    /// 이 기기에 액세서리 프로토콜을 물어봐도 되는가. 같은 회사의 저장 장치·키보드·허브·오디오·카메라에는 묻지 않는다
    /// (예: Samsung 외장 SSD는 벤더 ID가 휴대폰과 같다).
    static func shouldProbe(vendor: Int, product: Int, interfaceClasses: [Int]) -> Bool {
        guard phoneVendors.contains(vendor), !isAccessory(vendor: vendor, product: product), !interfaceClasses.isEmpty else { return false }
        let notPhones: Set<Int> = [1, 3, 7, 8, 9, 14]   // 오디오 · HID · 프린터 · 저장 장치 · 허브 · 비디오
        guard interfaceClasses.allSatisfy({ !notPhones.contains($0) }) else { return false }
        // 휴대폰이 내는 인터페이스: MTP/PTP(6) · 벤더 지정(255, ADB 등) · RNDIS(224) · CDC(2·10).
        return interfaceClasses.contains { [6, 255, 224, 2, 10].contains($0) }
    }

    struct Endpoints: Equatable, Sendable {
        var interfaceNumber: UInt8
        var input: UInt8
        var output: UInt8
        var maxPacket: Int
    }

    /// 구성 설명자(바이트)에서 액세서리 인터페이스(벤더 지정 255/255/0)의 벌크 끝점 한 쌍을 찾는다.
    /// ADB 인터페이스(255/66/1)는 건너뛴다.
    static func bulkEndpoints(configuration: Data) -> Endpoints? {
        let bytes = [UInt8](configuration)
        var index = 0
        var current: (number: UInt8, accessory: Bool)?
        var input: UInt8?, output: UInt8?, packet = 512
        func result() -> Endpoints? {
            guard let current, current.accessory, let input, let output else { return nil }
            return Endpoints(interfaceNumber: current.number, input: input, output: output, maxPacket: packet)
        }
        while index + 2 <= bytes.count {
            let length = Int(bytes[index]), type = bytes[index + 1]
            guard length >= 2, index + length <= bytes.count else { break }
            if type == 4, length >= 9 {   // 인터페이스
                if let found = result() { return found }
                current = (bytes[index + 2], bytes[index + 5] == 255 && bytes[index + 6] == 255 && bytes[index + 7] == 0)
                input = nil; output = nil
            } else if type == 5, length >= 7, current?.accessory == true, bytes[index + 3] & 0x03 == 2 {   // 벌크 끝점
                let address = bytes[index + 2]
                packet = Int(bytes[index + 4]) | (Int(bytes[index + 5]) << 8)
                if address & 0x80 != 0 { input = input ?? address } else { output = output ?? address }
            }
            index += length
        }
        return result()
    }

    /// 벌크 OUT으로 보낼 조각: 길이가 패킷 크기의 배수면 휴대폰 쪽 읽기가 끝을 알 수 없어 기다린다 — 마지막 한 바이트를 따로 보낸다.
    static func writeChunks(_ data: Data, maxPacket: Int) -> [Data] {
        guard !data.isEmpty else { return [] }
        guard maxPacket > 0, data.count % maxPacket == 0, data.count > 1 else { return [data] }
        return [data.prefix(data.count - 1), data.suffix(1)]
    }
}
