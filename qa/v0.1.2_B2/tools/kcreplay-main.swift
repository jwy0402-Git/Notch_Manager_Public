// 수정된 Core 소스를 그대로 컴파일해 실제 로그인 키체인에서 확인한다(v0.1.2_B2). 비밀값은 출력하지 않는다.
// 빌드: cp kcreplay-main.swift main.swift && swiftc main.swift \
//   Notch_ManagementCore/NotchBridge/{BridgeIdentity,BridgeError,BridgeCertificate,BridgeProtocol}.swift -o kcreplay
//   codesign -f -s - -i probe.replay kcreplay   (kcprobe와 다른 서명)
//   kcreplay foreign <service> <emptyDir>   다른 서명이 만든 항목: 읽기·쓰기·신원 생성이 모두 멈추는지
//   kcreplay own <service>                  이 바이너리가 만드는 새 항목: 추가 → 다시 읽기 → 갱신 → 다시 읽기
//   kcreplay identity <service> <dir>       BridgeFileIdentityStore 전체 경로(첫 생성·재실행 지문)
//   kcreplay cleanup <service>              이 바이너리가 만든 항목만 삭제
import Foundation
import Security

SecKeychainSetUserInteractionAllowed(false)   // 허용 창 대신 상태 코드로 받는다
let args = CommandLine.arguments
let mode = args[1], service = args[2]
let store = BridgeKeychainSecretStore(service: service)
let account = BridgeFileIdentityStore.secretAccount

func describe(_ read: BridgeSecretRead) -> String {
    switch read {
    case .found: return "found(값 숨김)"
    case .notFound: return "notFound"
    case .inaccessible(let s): return "inaccessible(\(s))"
    }
}

switch mode {
case "foreign":
    print("readSecret:", describe(store.readSecret(for: account)))
    do { try store.setSecret("replay-should-not-write", for: account); print("setSecret: 썼음 (실패해야 함)") }
    catch { print("setSecret: throw \(error)") }
    let dir = URL(fileURLWithPath: args[3])
    let identity = BridgeFileIdentityStore(directory: dir, secrets: store)
    do { _ = try identity.loadOrCreate(commonName: "NotchBridge Replay"); print("loadOrCreate: 만들었음 (실패해야 함)") }
    catch let error as BridgeIdentityError { print("loadOrCreate: throw \(error) — \(error.message)") }
    catch { print("loadOrCreate: throw \(error)") }
    print("identity dir:", (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
case "own":
    print("before:", describe(store.readSecret(for: account)))
    do {
        try store.setSecret("replay-one", for: account)
        print("after add:", store.readSecret(for: account) == .found("replay-one") ? "found·일치" : "불일치")
        try store.setSecret("replay-two", for: account)
        print("after update:", store.readSecret(for: account) == .found("replay-two") ? "found·일치" : "불일치")
    } catch { print("error:", error) }
case "identity":
    let identity = BridgeFileIdentityStore(directory: URL(fileURLWithPath: args[3]), secrets: store)
    do {
        let first = try identity.loadOrCreate(commonName: "NotchBridge Replay")
        let second = try identity.loadOrCreate(commonName: "NotchBridge Replay")
        print("first", BridgeFingerprint.shortCode(first.fingerprint), "second", BridgeFingerprint.shortCode(second.fingerprint),
              first.fingerprint == second.fingerprint ? "같음" : "다름")
    } catch { print("error:", error) }
case "cleanup":
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                            kSecAttrAccount as String: account]
    print("delete:", SecItemDelete(q as CFDictionary))
default:
    print("usage")
}
