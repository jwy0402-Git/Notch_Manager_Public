import Foundation
import Testing

// v0.1.2_B2 키체인 수리 회귀 — B1 QA 번들에서 NotchBridge가 시작하지 못했다.
// 재현(격리된 프로브 항목, 서로 다른 서명): 다른 서명의 앱이 만든 항목은 데이터 읽기 -25293, 삭제 -25244,
// 추가 -25299(중복)인데 B1 `setSecret`은 삭제 결과를 보지 않고 추가해 permissionDenied로 실패했다.
// 같은 조건에서 SecItemUpdate는 성공한다(ACL Encrypt = ANY) — 읽지 못하는 항목을 덮어쓰면 다음 실행에 신원을 잃는다.
// 그래서 규칙: 읽을 수 없는 항목은 "없음"이 아니다 → 아무것도 바꾸지 않고 멈춘다. 갱신은 읽기에 성공한 항목만.

/// 읽기 결과·쓰기 실패를 정해 두는 저장소. 쓰기 횟수를 센다(정상 실행은 0회여야 한다).
private final class ScriptedSecretStore: BridgeSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var read: BridgeSecretRead
    private let writeError: Error?
    private var writeLog: [String] = []

    init(read: BridgeSecretRead, writeError: Error? = nil) {
        self.read = read
        self.writeError = writeError
    }

    var writes: Int { lock.lock(); defer { lock.unlock() }; return writeLog.count }

    func readSecret(for account: String) -> BridgeSecretRead { lock.lock(); defer { lock.unlock() }; return read }

    func setSecret(_ secret: String, for account: String) throws {
        lock.lock(); defer { lock.unlock() }
        if let writeError { throw writeError }
        writeLog.append(secret)
        read = .found(secret)
    }
}

private enum KeychainFixtures {
    static let passphrase = "kc-fixture"
    static let pkcs12 = try! BridgeIdentityFactory.generatePKCS12(commonName: "NotchBridge Keychain Fixture", passphrase: passphrase)
    static let identity = try! BridgeIdentityFactory.importPKCS12(pkcs12, passphrase: passphrase)
}

@Suite("NotchBridge 키체인 수리 (v0.1.2_B2)")
struct NotchBridgeKeychainRepairTests {

    private func contents(_ root: TemporaryDirectory) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.url.path).sorted()
    }

    @Test("읽을 수 없는 키체인 항목(-25293)이면 신원을 만들지도 바꾸지도 않고 명확한 오류로 멈춘다")
    func unreadableSecretLeavesIdentityUntouched() throws {
        let root = TemporaryDirectory("kc-unreadable"); defer { root.remove() }
        try KeychainFixtures.pkcs12.write(to: root.file("identity.p12"))
        let secrets = ScriptedSecretStore(read: .inaccessible(-25293))
        var store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)
        store.generate = { _, _, _ in Issue.record("키를 만들면 안 된다"); throw BridgeError(.tlsVerificationFailed, detail: "test") }

        #expect(throws: BridgeIdentityError.keychainUnreadable(-25293)) { try store.loadOrCreate(commonName: "NotchBridge Test") }
        #expect(secrets.writes == 0)
        #expect(try Data(contentsOf: root.file("identity.p12")) == KeychainFixtures.pkcs12)
        #expect(try contents(root) == ["identity.p12"])
    }

    @Test("신원 파일이 없어도 읽을 수 없는 항목이면 새로 만들지 않는다 — B1 QA 경로(다른 서명이 만든 오래된 항목)")
    func unreadableSecretWithoutFileDoesNotCreate() throws {
        let root = TemporaryDirectory("kc-unreadable-empty"); defer { root.remove() }
        let secrets = ScriptedSecretStore(read: .inaccessible(-25293))
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        #expect(throws: BridgeIdentityError.keychainUnreadable(-25293)) { try store.loadOrCreate(commonName: "NotchBridge Test") }
        #expect(secrets.writes == 0)
        #expect(!root.exists("identity.p12"))
    }

    @Test("정상 재실행은 키체인에 쓰지 않고 같은 지문을 돌려준다")
    func existingIdentityIsReusedWithoutWrites() throws {
        let root = TemporaryDirectory("kc-reuse"); defer { root.remove() }
        try KeychainFixtures.pkcs12.write(to: root.file("identity.p12"))
        let secrets = ScriptedSecretStore(read: .found(KeychainFixtures.passphrase))
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        for _ in 0..<3 {
            #expect(try store.loadOrCreate(commonName: "NotchBridge Test").fingerprint == KeychainFixtures.identity.fingerprint)
        }
        #expect(secrets.writes == 0)
        #expect(try Data(contentsOf: root.file("identity.p12")) == KeychainFixtures.pkcs12)
    }

    @Test("첫 실행(파일·항목 모두 없음)은 한 번만 만들고, 다시 열면 같은 신원")
    func firstLaunchCreatesOnce() throws {
        let root = TemporaryDirectory("kc-first"); defer { root.remove() }
        let secrets = ScriptedSecretStore(read: .notFound)
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        let created = try store.loadOrCreate(commonName: "NotchBridge Test")
        let reopened = try store.loadOrCreate(commonName: "NotchBridge Test")
        #expect(created.fingerprint == reopened.fingerprint)
        #expect(secrets.writes == 1)
        #expect(try contents(root) == ["identity.p12"])
    }

    @Test("암호 항목이 없는 신원 파일은 지우지 않고 보존한 뒤 새로 만든다", arguments: [
        BridgeSecretRead.notFound, BridgeSecretRead.found("wrong-passphrase"),
    ])
    func unusableFileIsPreservedBeforeCreating(read: BridgeSecretRead) throws {
        let root = TemporaryDirectory("kc-unusable"); defer { root.remove() }
        try KeychainFixtures.pkcs12.write(to: root.file("identity.p12"))
        let secrets = ScriptedSecretStore(read: read)
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        let created = try store.loadOrCreate(commonName: "NotchBridge Test")
        #expect(created.fingerprint != KeychainFixtures.identity.fingerprint)
        let names = try contents(root)
        let kept = try #require(names.first { $0.hasPrefix("identity.p12.unusable-") })
        #expect(try Data(contentsOf: root.file(kept)) == KeychainFixtures.pkcs12)
        #expect(try permissions(of: root.file(kept)) == 0o600)
        #expect(try store.loadOrCreate(commonName: "NotchBridge Test").fingerprint == created.fingerprint)
    }

    @Test("새 암호 저장에 실패하면 원래 신원 파일을 그대로 되돌린다")
    func writeFailureRestoresOriginalFile() throws {
        let root = TemporaryDirectory("kc-restore"); defer { root.remove() }
        try KeychainFixtures.pkcs12.write(to: root.file("identity.p12"))
        let secrets = ScriptedSecretStore(read: .notFound, writeError: BridgeIdentityError.keychainWriteFailed(-25299))
        let store = BridgeFileIdentityStore(directory: root.url, secrets: secrets)

        #expect(throws: BridgeIdentityError.keychainWriteFailed(-25299)) { try store.loadOrCreate(commonName: "NotchBridge Test") }
        #expect(try contents(root) == ["identity.p12"])
        #expect(try Data(contentsOf: root.file("identity.p12")) == KeychainFixtures.pkcs12)
    }

    @Test("키체인 상태 코드 분류 — 0만 읽힘, -25300만 없음, 나머지는 모두 읽을 수 없음")
    func readStatusClassification() {
        let data = Data("x".utf8) as CFTypeRef
        #expect(BridgeKeychainSecretStore.classify(status: errSecSuccess, result: data) == .found("x"))
        #expect(BridgeKeychainSecretStore.classify(status: errSecItemNotFound, result: nil) == .notFound)
        for status: OSStatus in [-25293, -25308, -128, -25244, errSecInteractionNotAllowed] {
            #expect(BridgeKeychainSecretStore.classify(status: status, result: nil) == .inaccessible(status))
        }
        #expect(BridgeKeychainSecretStore.classify(status: errSecSuccess, result: nil) == .inaccessible(errSecDecode))
    }

    @Test("쓰기 계획 — 읽은 항목만 갱신, 없을 때만 추가, 읽을 수 없으면 거부(삭제는 어떤 경우에도 없음)")
    func writePlan() {
        #expect(BridgeKeychainSecretStore.writePlan(for: .found("old")) == .update)
        #expect(BridgeKeychainSecretStore.writePlan(for: .notFound) == .add)
        #expect(BridgeKeychainSecretStore.writePlan(for: .inaccessible(-25293)) == .refuse(-25293))
    }

    @Test("오류 문구는 상태 코드를 담고 비밀값·경로는 담지 않는다")
    func errorMessages() {
        let unreadable = BridgeIdentityError.keychainUnreadable(-25293)
        #expect(unreadable.message.contains("-25293"))
        #expect(unreadable.recovery.contains("그대로"))
        #expect(BridgeIdentityError.keychainWriteFailed(-25299).message.contains("-25299"))
    }
}

private func permissions(of url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}
