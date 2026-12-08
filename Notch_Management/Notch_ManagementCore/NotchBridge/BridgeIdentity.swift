import Foundation
import Security
import CryptoKit

// MARK: - 기기 신원 (자체 서명 TLS 인증서)
//
// LocalSend와 같은 RSA-2048 자체 서명 인증서를 처음 한 번 만들고 계속 쓴다. 생성은 시스템 `/usr/bin/openssl`이
// PKCS#12로 만들고, 앱은 매 실행 때 키체인에 넣지 않고 메모리에만 가져온다(`kSecImportToMemoryOnly`, macOS 15+).
// 인증서는 X.509 v3 leaf(`BridgeCertificateProfile`)여야 한다 — 저장된 신원이 이를 어기면 새로 만든다.

nonisolated struct BridgeIdentity: @unchecked Sendable {
    let secIdentity: SecIdentity
    let certificateDER: Data

    /// 인증서 DER의 SHA-256, 대문자 hex — LocalSend 지문 형식.
    var fingerprint: String { Self.fingerprint(ofDER: certificateDER) }

    static func fingerprint(ofDER der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return fingerprint(ofDER: SecCertificateCopyData(leaf) as Data)
    }
}

nonisolated protocol BridgeIdentityProviding: Sendable {
    func loadOrCreate(commonName: String) throws -> BridgeIdentity
}

/// 비밀 읽기 결과 — "없음"과 "읽을 수 없음"(다른 서명이 만든 항목·거부·잠김)을 구분한다.
/// 읽을 수 없는 항목을 없음으로 보고 새 신원을 만들면 기존 인증서와 상대 기기의 신뢰가 깨진다.
nonisolated enum BridgeSecretRead: Equatable, Sendable {
    case found(String)
    case notFound
    case inaccessible(OSStatus)
}

/// PKCS#12 암호 보관 — 운영은 키체인, 테스트는 메모리.
nonisolated protocol BridgeSecretStoring: Sendable {
    func readSecret(for account: String) -> BridgeSecretRead
    /// 기존 항목을 지우지 않는다. 이 프로세스가 읽을 수 있는 항목만 갱신하고, 없을 때만 추가한다.
    func setSecret(_ secret: String, for account: String) throws
}

nonisolated extension BridgeSecretStoring {
    func secret(for account: String) -> String? {
        if case .found(let value) = readSecret(for: account) { return value }
        return nil
    }
}

/// 신원(인증서 암호·키체인) 오류 — 앱 안에서만 쓴다(Android와 공유하는 `BridgeErrorCode` 계약과 별개).
/// 문구에는 OSStatus만 담고 비밀값·경로는 담지 않는다.
nonisolated enum BridgeIdentityError: Error, Equatable, Sendable {
    /// 항목은 있지만 이 앱이 읽을 수 없다(앱 서명 변경·접근 거부·키체인 잠김).
    case keychainUnreadable(OSStatus)
    case keychainWriteFailed(OSStatus)

    var message: String {
        switch self {
        case .keychainUnreadable(let status): return "키체인의 NotchBridge 인증서 암호를 읽을 수 없습니다 (OSStatus \(status))"
        case .keychainWriteFailed(let status): return "키체인에 NotchBridge 인증서 암호를 저장하지 못했습니다 (OSStatus \(status))"
        }
    }

    var recovery: String {
        switch self {
        case .keychainUnreadable:
            return "앱 서명이 바뀌었으면 키체인 허용 창에서 '항상 허용'을 누른 뒤 다시 켜세요. 기존 인증서와 신뢰한 기기는 그대로 두었습니다."
        case .keychainWriteFailed:
            return "기존 인증서 파일은 그대로 두었습니다. 키체인 접근을 확인한 뒤 다시 켜세요."
        }
    }
}

nonisolated enum BridgeIdentityFactory {
    static let opensslPath = "/usr/bin/openssl"
    static let validityYears = 10
    /// 시계가 조금 늦은 상대(LocalSend는 유효기간을 검사한다)도 막 만든 인증서를 받도록 시작 시각을 하루 당긴다.
    static let backdate: TimeInterval = 24 * 3600

    /// 시스템 openssl.cnf에 기대지 않는 명시적 설정. macOS LibreSSL은 확장이 없으면 X.509 v1을 만들기 때문에
    /// v3 확장을 직접 지정한다. SAN은 넣지 않는다 — 상대는 바뀌는 IP로 접속하고 신원은 지문으로만 확인한다.
    /// (Android Companion `IdentityGenerator`와 같은 프로필.)
    static let configuration = """
        [ ca ]
        default_ca = notchbridge_ca
        [ notchbridge_ca ]
        database = index.txt
        new_certs_dir = .
        serial = serial
        default_md = sha256
        policy = notchbridge_policy
        unique_subject = no
        copy_extensions = none
        x509_extensions = notchbridge_leaf
        [ notchbridge_policy ]
        commonName = supplied
        [ req ]
        distinguished_name = notchbridge_dn
        string_mask = utf8only
        [ notchbridge_dn ]
        [ notchbridge_leaf ]
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature, keyEncipherment
        extendedKeyUsage = serverAuth, clientAuth
        subjectKeyIdentifier = hash

        """

    /// openssl로 RSA-2048 자체 서명 X.509 v3 인증서(−1일 ~ +10년)와 PKCS#12를 만든다.
    /// 작업 파일은 0700 임시 폴더에 두고 바로 지운다.
    static func generatePKCS12(commonName: String, passphrase: String, now: Date = Date()) throws -> Data {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("notchbridge-id-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        try Data(configuration.utf8).write(to: work.appendingPathComponent("notchbridge.cnf"))
        try Data().write(to: work.appendingPathComponent("index.txt"))
        try Data((try randomSerial() + "\n").utf8).write(to: work.appendingPathComponent("serial"))

        try run([
            "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256", "-config", "notchbridge.cnf", "-utf8",
            "-subj", subject(commonName: commonName), "-keyout", "key.pem", "-out", "request.pem",
        ], in: work)
        try run([
            "ca", "-batch", "-config", "notchbridge.cnf", "-selfsign", "-keyfile", "key.pem", "-in", "request.pem",
            "-out", "cert.pem", "-md", "sha256", "-utf8", "-notext", "-preserveDN",
            "-startdate", asn1Time(now.addingTimeInterval(-backdate)), "-enddate", asn1Time(expiry(from: now)),
        ], in: work)
        // 암호는 인자 대신 환경 변수로 넘긴다(프로세스 목록에 남지 않게).
        try run([
            "pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "id.p12",
            "-certpbe", "PBE-SHA1-3DES", "-keypbe", "PBE-SHA1-3DES", "-macalg", "sha1",
            "-passout", "env:NOTCHBRIDGE_P12_PASS",
        ], in: work, environment: ["NOTCHBRIDGE_P12_PASS": passphrase])
        return try Data(contentsOf: work.appendingPathComponent("id.p12"))
    }

    /// `-subj` 인자. `\` `/` `+`는 openssl 구분자라 이스케이프하고, 제어 문자는 빼고, CN 상한(64자) 안으로 자른다.
    static func subject(commonName: String) -> String {
        let scalars = commonName.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(60)
        var name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "NotchBridge" }
        var escaped = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if scalar == "\\" || scalar == "/" || scalar == "+" { escaped.append("\\") }
            escaped.append(scalar)
        }
        return "/CN=" + String(escaped)
    }

    /// 생성마다 다른 양수 16바이트 serial(hex).
    static func randomSerial() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw BridgeError(.tlsVerificationFailed, detail: "random serial unavailable")
        }
        bytes[0] = bytes[0] & 0x7F | 0x40
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func expiry(from now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(byAdding: .year, value: validityYears, to: now) ?? now.addingTimeInterval(3650 * 86_400)
    }

    /// `ca -startdate/-enddate` 형식(GeneralizedTime, UTC).
    static func asn1Time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return formatter.string(from: date)
    }

    static func importPKCS12(_ data: Data, passphrase: String) throws -> BridgeIdentity {
        guard #available(macOS 15.0, *) else {
            throw BridgeError(.permissionDenied, detail: "NotchBridge requires macOS 15 or later")
        }
        var items: CFArray?
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: true,
        ]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let identityRef = first[kSecImportItemIdentity as String] else {
            throw BridgeError(.tlsVerificationFailed, detail: "PKCS#12 import failed (\(status))")
        }
        let identity = identityRef as! SecIdentity   // CF 타입은 조건부 캐스트가 항상 성공한다
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw BridgeError(.tlsVerificationFailed, detail: "identity has no certificate")
        }
        return BridgeIdentity(secIdentity: identity, certificateDER: SecCertificateCopyData(certificate) as Data)
    }

    static func randomPassphrase() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    private static func run(_ arguments: [String], in directory: URL, environment: [String: String] = [:]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: opensslPath)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw BridgeError(.tlsVerificationFailed, detail: "openssl \(arguments.first ?? "") exit \(process.terminationStatus)")
        }
    }
}

/// `<directory>/identity.p12` + 비밀 저장소의 암호. 없거나 v3 leaf 프로필을 어기면(예: 이전 빌드의 X.509 v1) 새로 만든다.
/// 새 인증서는 지문이 달라지므로 상대 기기는 처음 보는 기기로 다시 확인한다 — 이전 신뢰를 옮기지 않는다.
///
/// 결정 순서(v0.1.2_B2):
/// 1. 암호 항목을 읽을 수 없으면(다른 서명·거부·잠김) 아무것도 만들거나 바꾸지 않고 `keychainUnreadable`로 멈춘다.
/// 2. 파일과 암호로 열리면 그대로 쓴다(키체인에 쓰지 않는다). 프로필 위반이면 기존처럼 교체를 시도한다.
/// 3. 파일이 있는데 열 수 없으면(암호 없음·불일치) 지우지 않고 `identity.p12.unusable-<시각>`으로 보존한 뒤 새로 만든다.
///    새 암호 저장이 실패하면 보존한 파일을 원래 자리로 되돌린다.
nonisolated struct BridgeFileIdentityStore: BridgeIdentityProviding {
    let directory: URL
    let secrets: BridgeSecretStoring
    var now: @Sendable () -> Date = { Date() }
    var generate: @Sendable (_ commonName: String, _ passphrase: String, _ now: Date) throws -> Data = {
        try BridgeIdentityFactory.generatePKCS12(commonName: $0, passphrase: $1, now: $2)
    }
    static let secretAccount = "identity.p12"

    func loadOrCreate(commonName: String) throws -> BridgeIdentity {
        let url = directory.appendingPathComponent("identity.p12")
        let read = secrets.readSecret(for: Self.secretAccount)
        if case .inaccessible(let status) = read {
            NSLog("[NotchBridge] keychain item unreadable (OSStatus %d) — identity left untouched", status)
            throw BridgeIdentityError.keychainUnreadable(status)
        }
        let fileData = try? Data(contentsOf: url)
        var current: BridgeIdentity?
        if let fileData, case .found(let passphrase) = read {
            current = try? BridgeIdentityFactory.importPKCS12(fileData, passphrase: passphrase)
        }
        if let current {
            let violations = BridgeCertificateProfile.violations(of: current.certificateDER, at: now())
            if violations.isEmpty { return current }
            NSLog("[NotchBridge] identity %@ needs a new certificate: %@",
                  BridgeFingerprint.shortCode(current.fingerprint), violations.joined(separator: ", "))
            return replace(current, commonName: commonName, at: url)
        }
        guard fileData != nil else { return try create(commonName: commonName, at: url) }
        return try recreatePreservingUnusable(at: url, commonName: commonName, passphraseFound: read != .notFound)
    }

    /// 프로필 위반 신원 교체 — 실패하면 지금 신원으로 계속한다(NotchBridge 기기끼리는 동작). 다음 실행에서 다시 시도한다.
    private func replace(_ current: BridgeIdentity, commonName: String, at url: URL) -> BridgeIdentity {
        do {
            let created = try create(commonName: commonName, at: url)
            NSLog("[NotchBridge] identity replaced %@ -> %@ (peers must confirm the new code)",
                  BridgeFingerprint.shortCode(current.fingerprint), BridgeFingerprint.shortCode(created.fingerprint))
            return created
        } catch {
            NSLog("[NotchBridge] identity replacement failed, keeping the current certificate: %@", "\(error)")
            return current
        }
    }

    /// 열 수 없는 신원 파일은 지우지 않는다 — 다른 저장소에 암호가 남아 있으면 되살릴 수 있게 보존하고 새로 만든다.
    private func recreatePreservingUnusable(at url: URL, commonName: String, passphraseFound: Bool) throws -> BridgeIdentity {
        let kept = directory.appendingPathComponent("identity.p12.unusable-\(Self.stamp(now()))")
        try FileManager.default.moveItem(at: url, to: kept)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
        NSLog("[NotchBridge] identity.p12 could not be opened (%@) — kept as %@, creating a new identity",
              passphraseFound ? "passphrase mismatch" : "passphrase missing", kept.lastPathComponent)
        do {
            return try create(commonName: commonName, at: url)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.moveItem(at: kept, to: url) }
            throw error
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    /// 새 신원을 만들어 프로필을 확인한 뒤에만 저장한다. 저장은 암호 → 파일(원자적 교체) 순서라 중간에 끊겨도
    /// 다음 실행은 가져오기에 실패해 다시 만든다. 이전 개인키는 사본을 남기지 않는다.
    private func create(commonName: String, at url: URL) throws -> BridgeIdentity {
        let passphrase = BridgeIdentityFactory.randomPassphrase()
        let moment = now()
        let data = try generate(commonName, passphrase, moment)
        let identity = try BridgeIdentityFactory.importPKCS12(data, passphrase: passphrase)
        let violations = BridgeCertificateProfile.violations(of: identity.certificateDER, at: moment)
        guard violations.isEmpty else {
            throw BridgeError(.tlsVerificationFailed, detail: "generated certificate: \(violations.joined(separator: ", "))")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try secrets.setSecret(passphrase, for: Self.secretAccount)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return identity
    }
}

/// 운영용: 로그인 키체인(파일 기반)의 일반 암호 항목. 접근은 항목 ACL(만든 앱의 코드 서명 요건)로 정해진다.
///
/// B1은 "삭제 후 추가"였고 삭제 결과를 보지 않았다. 다른 서명의 앱이 만든 항목은 삭제가 -25244로 실패하고 추가가
/// -25299(중복)로 실패한다. 반대로 SecItemUpdate는 다른 서명에서도 성공하지만(ACL Encrypt = ANY) 그 앱은 다시 읽지
/// 못한다 — 그래서 갱신은 같은 호출에서 데이터를 읽은 항목에만 하고, 삭제는 하지 않는다.
nonisolated struct BridgeKeychainSecretStore: BridgeSecretStoring {
    let service: String

    enum WritePlan: Equatable { case update, add, refuse(OSStatus) }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func readSecret(for account: String) -> BridgeSecretRead {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return Self.classify(status: status, result: result)
    }

    func setSecret(_ secret: String, for account: String) throws {
        let data = Data(secret.utf8)
        let status: OSStatus
        switch Self.writePlan(for: readSecret(for: account)) {
        case .refuse(let readStatus):
            throw BridgeIdentityError.keychainUnreadable(readStatus)
        case .update:
            status = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        case .add:
            var item = base(account)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            NSLog("[NotchBridge] keychain write failed (OSStatus %d)", status)
            throw BridgeIdentityError.keychainWriteFailed(status)
        }
        // 다시 읽어 확인한다 — 저장은 됐지만 이 앱이 읽지 못하는 상태로 신원 파일을 쓰지 않게.
        guard readSecret(for: account) == .found(secret) else { throw BridgeIdentityError.keychainWriteFailed(errSecInvalidItemRef) }
    }

    static func classify(status: OSStatus, result: CFTypeRef?) -> BridgeSecretRead {
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { return .inaccessible(errSecDecode) }
            return .found(value)
        case errSecItemNotFound:
            return .notFound
        default:
            return .inaccessible(status)
        }
    }

    static func writePlan(for read: BridgeSecretRead) -> WritePlan {
        switch read {
        case .found: return .update
        case .notFound: return .add
        case .inaccessible(let status): return .refuse(status)
        }
    }
}

/// 테스트용: 프로세스 메모리.
nonisolated final class BridgeMemorySecretStore: BridgeSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()
    init() {}
    func readSecret(for account: String) -> BridgeSecretRead {
        lock.lock(); defer { lock.unlock() }
        return values[account].map(BridgeSecretRead.found) ?? .notFound
    }
    func setSecret(_ secret: String, for account: String) throws { lock.lock(); values[account] = secret; lock.unlock() }
}
