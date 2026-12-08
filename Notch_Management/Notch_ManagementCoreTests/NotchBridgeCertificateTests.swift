import Foundation
import Testing

// NotchBridge TLS 인증서 회귀 — 이전 빌드는 macOS LibreSSL 기본 설정으로 X.509 v1을 만들어
// LocalSend(Rust rustls/webpki)가 `UnsupportedCertVersion`으로 연결을 끊었다.
// 검증의 기준(oracle)은 코드 밖의 `/usr/bin/openssl x509 -text`이고, 프로필 파서는 그 결과와 함께 확인한다.

private enum CertificateFixtures {
    static let generatedAt = Date()
    static let passphrase = "fresh"
    static let commonName = "NotchBridge 남궁+Mac's / Pro = \\ 테스트"
    static let freshPKCS12 = try! BridgeIdentityFactory.generatePKCS12(commonName: commonName, passphrase: passphrase,
                                                                        now: generatedAt)
    static let fresh = try! BridgeIdentityFactory.importPKCS12(freshPKCS12, passphrase: passphrase)
    static let legacyPKCS12 = try! makeLegacyPKCS12(passphrase: "legacy")
    static let legacy = try! BridgeIdentityFactory.importPKCS12(legacyPKCS12, passphrase: "legacy")

    /// 수정 전 생성 명령 그대로 — 확장 없는 `req -x509`(LibreSSL은 X.509 v1을 만든다).
    static func makeLegacyPKCS12(passphrase: String) throws -> Data {
        let work = TemporaryDirectory("legacy-identity"); defer { work.remove() }
        try Data("[ req ]\ndistinguished_name = dn\n[ dn ]\n".utf8).write(to: work.file("legacy.cnf"))
        _ = try openssl(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "3650", "-config", "legacy.cnf",
                         "-subj", "/CN=NotchBridge Legacy", "-keyout", "key.pem", "-out", "cert.pem"], in: work.url)
        _ = try openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "id.p12",
                         "-certpbe", "PBE-SHA1-3DES", "-keypbe", "PBE-SHA1-3DES", "-macalg", "sha1",
                         "-passout", "env:LEGACY_PASS"], in: work.url, environment: ["LEGACY_PASS": passphrase])
        return try Data(contentsOf: work.file("id.p12"))
    }

    /// `openssl x509` 출력(인증서 DER 입력).
    static func describe(_ der: Data, _ options: [String] = ["-text"]) throws -> String {
        let work = TemporaryDirectory("cert-text"); defer { work.remove() }
        try der.write(to: work.file("cert.der"))
        return try openssl(["x509", "-inform", "der", "-in", "cert.der", "-noout"] + options, in: work.url)
    }

    @discardableResult
    static func openssl(_ arguments: [String], in directory: URL, environment: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return String(decoding: data, as: UTF8.self)
    }
}

private func permissions(of url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

@Suite("NotchBridge 인증서 — X.509 v3 leaf (LocalSend rustls/webpki 호환)", .serialized)
struct BridgeCertificateTests {
    typealias Profile = BridgeCertificateProfile

    @Test("새 인증서: X.509 v3, critical CA:FALSE·keyUsage, serverAuth+clientAuth, SAN 없음 — openssl로 독립 확인")
    func generatedCertificateIsV3LeafPerOpenSSL() throws {
        let text = try CertificateFixtures.describe(CertificateFixtures.fresh.certificateDER)
        #expect(text.contains("Version: 3 (0x2)"))
        #expect(text.contains("X509v3 Basic Constraints: critical"))
        #expect(text.contains("CA:FALSE"))
        #expect(text.contains("X509v3 Key Usage: critical"))
        #expect(text.contains("Digital Signature, Key Encipherment"))
        #expect(text.contains("TLS Web Server Authentication, TLS Web Client Authentication"))
        #expect(text.contains("X509v3 Subject Key Identifier"))
        #expect(!text.contains("Subject Alternative Name"))
        #expect(text.contains("Signature Algorithm: sha256WithRSAEncryption"))
        #expect(text.contains("(2048 bit)"))
    }

    @Test("새 인증서: 프로필 위반 없음, 유효기간 −1일 ~ +10년, 16바이트 양수 serial")
    func generatedCertificateMeetsProfile() throws {
        let profile = try Profile(der: CertificateFixtures.fresh.certificateDER)
        let generatedAt = CertificateFixtures.generatedAt
        #expect(profile.version == 3)
        #expect(profile.violations(at: generatedAt).isEmpty)
        #expect(profile.isCA == false)
        #expect(profile.extension(Profile.basicConstraintsOID)?.critical == true)
        #expect(profile.extension(Profile.keyUsageOID)?.critical == true)
        #expect(profile.extendedKeyUsage == [Profile.serverAuthOID, Profile.clientAuthOID])
        #expect(profile.extension(Profile.subjectAltNameOID) == nil)
        #expect(abs(profile.notBefore.timeIntervalSince(generatedAt.addingTimeInterval(-BridgeIdentityFactory.backdate))) < 2)
        #expect(abs(profile.notAfter.timeIntervalSince(BridgeIdentityFactory.expiry(from: generatedAt))) < 2)
        #expect(profile.serial.count == 16)
        #expect(profile.serial[0] & 0x80 == 0)
        let serials = try (0..<4).map { _ in try BridgeIdentityFactory.randomSerial() }
        #expect(Set(serials).count == 4)
        #expect(serials.allSatisfy { $0.count == 32 && "4567".contains($0.first!) })
    }

    @Test("주체 이름: openssl 구분자(\\ / +) 이스케이프, UTF-8 보존, 제어 문자 제거, 60자 상한")
    func subjectIsEscapedAndPreservedAsUTF8() throws {
        #expect(BridgeIdentityFactory.subject(commonName: "a+b/c\\d=e") == "/CN=a\\+b\\/c\\\\d=e")
        #expect(BridgeIdentityFactory.subject(commonName: " \n\t ") == "/CN=NotchBridge")
        #expect(BridgeIdentityFactory.subject(commonName: String(repeating: "가", count: 100))
                == "/CN=" + String(repeating: "가", count: 60))
        let subject = try CertificateFixtures.describe(CertificateFixtures.fresh.certificateDER,
                                                       ["-subject", "-nameopt", "utf8,-esc_msb,sep_multiline"])
        #expect(subject.contains("CN=\(CertificateFixtures.commonName)"))
    }

    @Test("프로필 검사: 이전 빌드의 v1 인증서, 유효기간 밖·만료 30일 이내, 파싱 불가를 거부한다")
    func profileRejectsLegacyAndOutOfValidity() throws {
        let legacy = try Profile(der: CertificateFixtures.legacy.certificateDER)
        try #require(legacy.version == 1)
        let violations = legacy.violations(at: Date())
        for expected in ["X.509 v1", "basicConstraints", "keyUsage", "extendedKeyUsage"] {
            #expect(violations.contains(expected))
        }
        let fresh = try Profile(der: CertificateFixtures.fresh.certificateDER)
        let expiry = BridgeIdentityFactory.expiry(from: CertificateFixtures.generatedAt)
        #expect(fresh.violations(at: CertificateFixtures.generatedAt.addingTimeInterval(-2 * 86_400)) == ["validity"])
        #expect(fresh.violations(at: expiry.addingTimeInterval(-10 * 86_400)) == ["validity"])
        #expect(Profile.violations(of: Data([0x30, 0x03, 0x02, 0x01]), at: Date()) == ["unparseable certificate"])
    }

    @Test("저장된 v1 신원은 v3로 교체된다 — 지문 변경, 암호 교체, 0600, 이전 키 사본 없음, 다시 열면 같은 신원")
    func legacyIdentityIsReplacedOnce() throws {
        let root = TemporaryDirectory("bridge-identity-upgrade"); defer { root.remove() }
        let secrets = BridgeMemorySecretStore()
        try CertificateFixtures.legacyPKCS12.write(to: root.file("identity.p12"))
        try secrets.setSecret("legacy", for: BridgeFileIdentityStore.secretAccount)
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        let upgraded = try store.loadOrCreate(commonName: "NotchBridge Upgrade")
        #expect(upgraded.fingerprint != CertificateFixtures.legacy.fingerprint)
        #expect(Profile.violations(of: upgraded.certificateDER, at: Date()).isEmpty)
        #expect(secrets.secret(for: BridgeFileIdentityStore.secretAccount) != "legacy")
        #expect(try Data(contentsOf: root.file("identity.p12")) != CertificateFixtures.legacyPKCS12)
        #expect(try permissions(of: root.file("identity.p12")) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.url.path) == ["identity.p12"])

        let reopened = try store.loadOrCreate(commonName: "NotchBridge Upgrade")
        #expect(reopened.fingerprint == upgraded.fingerprint)
    }

    @Test("교체에 실패하면 지금 신원으로 계속한다 — 파일·암호 그대로")
    func failedReplacementKeepsCurrentIdentity() throws {
        let root = TemporaryDirectory("bridge-identity-keep"); defer { root.remove() }
        let secrets = BridgeMemorySecretStore()
        try CertificateFixtures.legacyPKCS12.write(to: root.file("identity.p12"))
        try secrets.setSecret("legacy", for: BridgeFileIdentityStore.secretAccount)
        var store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)
        store.generate = { _, _, _ in throw BridgeError(.tlsVerificationFailed, detail: "test") }

        let kept = try store.loadOrCreate(commonName: "NotchBridge Keep")
        #expect(kept.fingerprint == CertificateFixtures.legacy.fingerprint)
        #expect(try Data(contentsOf: root.file("identity.p12")) == CertificateFixtures.legacyPKCS12)
        #expect(secrets.secret(for: BridgeFileIdentityStore.secretAccount) == "legacy")
    }

    @Test("생성기가 프로필을 어긴 인증서를 내면 저장하지 않는다 — 매 실행 재생성(지문 변동) 방지")
    func nonCompliantGeneratedIdentityIsNotStored() throws {
        let root = TemporaryDirectory("bridge-identity-reject"); defer { root.remove() }
        var store = BridgeFileIdentityStore(directory: root.url, secrets: BridgeMemorySecretStore())
        store.generate = { _, passphrase, _ in try CertificateFixtures.makeLegacyPKCS12(passphrase: passphrase) }
        #expect(throws: BridgeError.self) { try store.loadOrCreate(commonName: "NotchBridge Reject") }
        #expect(!root.exists("identity.p12"))
    }

    @Test("만료 30일 이내인 신원은 미리 새로 만든다")
    func identityNearExpiryIsRenewed() throws {
        let root = TemporaryDirectory("bridge-identity-renew"); defer { root.remove() }
        let secrets = BridgeMemorySecretStore()
        try CertificateFixtures.freshPKCS12.write(to: root.file("identity.p12"))
        try secrets.setSecret(CertificateFixtures.passphrase, for: BridgeFileIdentityStore.secretAccount)
        let later = BridgeIdentityFactory.expiry(from: CertificateFixtures.generatedAt).addingTimeInterval(-10 * 86_400)
        var store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)
        store.now = { later }

        let renewed = try store.loadOrCreate(commonName: "NotchBridge Renew")
        #expect(renewed.fingerprint != CertificateFixtures.fresh.fingerprint)
        #expect(Profile.violations(of: renewed.certificateDER, at: later).isEmpty)
    }
}
