import Foundation

// MARK: - 인증서 프로필 (X.509 v3 leaf)
//
// LocalSend(Rust, rustls/webpki)는 인증서 지문을 신원으로 쓰지만, TLS 핸드셰이크 서명 검증에서 webpki가 인증서를
// 파싱하므로 X.509 v3가 아니면 `UnsupportedCertVersion`으로 끊는다. 기존 신원이 이 프로필을 만족하는지 확인하는 데
// 필요한 필드(버전·serial·유효기간·확장)만 읽는 최소 DER 파서다.

nonisolated struct BridgeCertificateProfile: Equatable {
    struct Extension: Equatable {
        let oid: String
        let critical: Bool
        let value: [UInt8]
    }

    static let basicConstraintsOID = "2.5.29.19"
    static let keyUsageOID = "2.5.29.15"
    static let extendedKeyUsageOID = "2.5.29.37"
    static let subjectAltNameOID = "2.5.29.17"
    static let serverAuthOID = "1.3.6.1.5.5.7.3.1"
    static let clientAuthOID = "1.3.6.1.5.5.7.3.2"
    /// webpki가 아는 확장 — 이 밖의 확장이 critical이면 인증서 전체를 거부한다.
    static let understoodCriticalOIDs: Set<String> = [basicConstraintsOID, keyUsageOID, extendedKeyUsageOID,
                                                      subjectAltNameOID, "2.5.29.30"]
    /// 만료가 이만큼 남으면 미리 새로 만든다.
    static let renewalMargin: TimeInterval = 30 * 24 * 3600

    /// 1 = v1, 3 = v3.
    let version: Int
    let serial: [UInt8]
    let notBefore: Date
    let notAfter: Date
    let extensions: [Extension]

    init(der: Data) throws {
        var outer = BridgeDER(der)
        var certificate = BridgeDER(try outer.read(0x30))
        var tbs = BridgeDER(try certificate.read(0x30))
        if tbs.peekTag == 0xA0 {
            var explicit = BridgeDER(try tbs.read(0xA0))
            let raw = try explicit.read(0x02)
            guard raw.count == 1 else { throw BridgeDER.Failure.malformed }
            version = Int(raw[0]) + 1
        } else {
            version = 1
        }
        serial = try tbs.read(0x02)
        _ = try tbs.read(0x30)   // signature
        _ = try tbs.read(0x30)   // issuer
        var validity = BridgeDER(try tbs.read(0x30))
        notBefore = try BridgeDER.time(validity.readNode())
        notAfter = try BridgeDER.time(validity.readNode())
        _ = try tbs.read(0x30)   // subject
        _ = try tbs.read(0x30)   // subjectPublicKeyInfo
        var found: [Extension] = []
        while !tbs.isAtEnd {
            let node = try tbs.readNode()
            guard node.tag == 0xA3 else { continue }   // [1]·[2] unique ID는 건너뛴다
            var wrapper = BridgeDER(node.content)
            var list = BridgeDER(try wrapper.read(0x30))
            while !list.isAtEnd {
                var item = BridgeDER(try list.read(0x30))
                let oid = BridgeDER.oid(try item.read(0x06))
                var critical = false
                if item.peekTag == 0x01 { critical = try item.read(0x01).first == 0xFF }
                found.append(Extension(oid: oid, critical: critical, value: try item.read(0x04)))
            }
        }
        extensions = found
    }

    func `extension`(_ oid: String) -> Extension? { extensions.first { $0.oid == oid } }

    /// basicConstraints의 cA. 확장이 없으면 nil.
    var isCA: Bool? {
        guard let value = `extension`(Self.basicConstraintsOID)?.value else { return nil }
        var outer = BridgeDER(value)
        guard var sequence = (try? outer.read(0x30)).map({ BridgeDER($0) }) else { return nil }
        guard sequence.peekTag == 0x01 else { return false }
        return (try? sequence.read(0x01))?.first == 0xFF
    }

    /// keyUsage의 (digitalSignature, keyEncipherment).
    var keyUsage: (digitalSignature: Bool, keyEncipherment: Bool)? {
        guard let value = `extension`(Self.keyUsageOID)?.value else { return nil }
        var outer = BridgeDER(value)
        guard let bits = try? outer.read(0x03), bits.count >= 2 else { return nil }
        return (bits[1] & 0x80 != 0, bits[1] & 0x20 != 0)
    }

    var extendedKeyUsage: Set<String> {
        guard let value = `extension`(Self.extendedKeyUsageOID)?.value else { return [] }
        var outer = BridgeDER(value)
        guard var list = (try? outer.read(0x30)).map({ BridgeDER($0) }) else { return [] }
        var purposes: Set<String> = []
        while !list.isAtEnd, let oid = try? list.read(0x06) { purposes.insert(BridgeDER.oid(oid)) }
        return purposes
    }

    /// NotchBridge leaf 프로필을 어긴 항목. 비어 있으면 그대로 쓴다.
    func violations(at now: Date) -> [String] {
        var problems: [String] = []
        if version != 3 { problems.append("X.509 v\(version)") }
        if serial.isEmpty || serial.count > 20 || serial[0] & 0x80 != 0 { problems.append("serial") }
        if notBefore > now || notAfter < now.addingTimeInterval(Self.renewalMargin) { problems.append("validity") }
        if `extension`(Self.basicConstraintsOID)?.critical != true || isCA != false { problems.append("basicConstraints") }
        if !(keyUsage.map { $0.digitalSignature && $0.keyEncipherment } ?? false) { problems.append("keyUsage") }
        if !extendedKeyUsage.isSuperset(of: [Self.serverAuthOID, Self.clientAuthOID]) { problems.append("extendedKeyUsage") }
        for item in extensions where item.critical && !Self.understoodCriticalOIDs.contains(item.oid) {
            problems.append("critical \(item.oid)")
        }
        return problems
    }

    /// 파싱할 수 없는 인증서도 위반으로 본다.
    static func violations(of der: Data, at now: Date) -> [String] {
        guard let profile = try? BridgeCertificateProfile(der: der) else { return ["unparseable certificate"] }
        return profile.violations(at: now)
    }
}

// MARK: - 최소 DER 읽기

nonisolated struct BridgeDER {
    enum Failure: Error { case malformed }

    struct Node {
        let tag: UInt8
        let content: [UInt8]
    }

    private let bytes: [UInt8]
    private var index = 0

    init(_ data: Data) { bytes = [UInt8](data) }
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { index >= bytes.count }
    var peekTag: UInt8? { isAtEnd ? nil : bytes[index] }

    mutating func readNode() throws -> Node {
        guard index + 2 <= bytes.count, bytes[index] & 0x1F != 0x1F else { throw Failure.malformed }
        let tag = bytes[index]
        var length = Int(bytes[index + 1])
        index += 2
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard (1...4).contains(count), index + count <= bytes.count else { throw Failure.malformed }
            length = bytes[index..<(index + count)].reduce(0) { $0 << 8 | Int($1) }
            index += count
        }
        guard length <= bytes.count - index else { throw Failure.malformed }
        defer { index += length }
        return Node(tag: tag, content: Array(bytes[index..<(index + length)]))
    }

    mutating func read(_ tag: UInt8) throws -> [UInt8] {
        let node = try readNode()
        guard node.tag == tag else { throw Failure.malformed }
        return node.content
    }

    static func oid(_ bytes: [UInt8]) -> String {
        guard let first = bytes.first else { return "" }
        var parts = first < 80 ? [Int(first) / 40, Int(first) % 40] : [2, Int(first) - 80]
        var value = 0
        for byte in bytes.dropFirst() {
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { parts.append(value); value = 0 }
        }
        return parts.map(String.init).joined(separator: ".")
    }

    /// UTCTime(`YYMMDDHHMMSSZ`) 또는 GeneralizedTime(`YYYYMMDDHHMMSSZ`).
    static func time(_ node: Node) throws -> Date {
        let text = String(decoding: node.content, as: UTF8.self)
        let digits = text.dropLast()
        guard text.hasSuffix("Z"), digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { throw Failure.malformed }
        let numbers = Array(digits)
        func number(_ offset: Int, _ length: Int) -> Int { Int(String(numbers[offset..<(offset + length)]))! }
        var components = DateComponents()
        let offset: Int
        switch (node.tag, numbers.count) {
        case (0x17, 12):
            let year = number(0, 2)
            components.year = year < 50 ? 2000 + year : 1900 + year
            offset = 2
        case (0x18, 14):
            components.year = number(0, 4)
            offset = 4
        default:
            throw Failure.malformed
        }
        (components.month, components.day) = (number(offset, 2), number(offset + 2, 2))
        (components.hour, components.minute, components.second) = (number(offset + 4, 2), number(offset + 6, 2), number(offset + 8, 2))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components) else { throw Failure.malformed }
        return date
    }
}
