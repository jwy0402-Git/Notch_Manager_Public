// 키체인 진단 프로브 (v0.1.2_B2) — 비밀값을 출력하지 않는다. 사용자 입력 창(허용 창)은 끈다.
// 서로 다른 서명으로 두 개를 만들어 쓴다:  swiftc kcprobe.swift -o probeA && cp probeA probeB
//   codesign -f -s - -i probe.owner probeA ; codesign -f -s - -i probe.other probeB
//   kcprobe create <service>     테스트 항목 생성(가짜 값)
//   kcprobe probe <service>      다른 서명에서 읽기/갱신/삭제/추가(B1 setSecret 순서) 상태 코드
//   kcprobe readcheck <service>  만든 쪽에서 다시 읽어 처음 값과 같은지(덮어쓰기 함정 확인)
//   kcprobe acl <service>        ACL의 신뢰 앱 경로(읽기 전용)
//   kcprobe cleanup <service>    테스트 항목 삭제
// 일회용 서비스 이름(NotchBridge.KeychainProbe.<UUID>)만 쓰고, 끝나면 cleanup으로 지운다.
import Foundation
import Security

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage"); exit(64) }
let mode = args[1], service = args[2]
let account = "identity.p12"
SecKeychainSetUserInteractionAllowed(false)

func msg(_ s: OSStatus) -> String { "\(s) \((SecCopyErrorMessageString(s, nil) as String?) ?? "")" }
let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service, kSecAttrAccount as String: account]

switch mode {
case "create":
    var item = base
    item[kSecValueData as String] = Data("probe-value-not-a-secret".utf8)
    print("add:", msg(SecItemAdd(item as CFDictionary, nil)))
case "probe":
    var q = base; q[kSecReturnAttributes as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var r: CFTypeRef?
    print("copy attributes:", msg(SecItemCopyMatching(q as CFDictionary, &r)))
    q = base; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    print("copy data:", msg(SecItemCopyMatching(q as CFDictionary, &r)))
    print("update data:", msg(SecItemUpdate(base as CFDictionary, [kSecValueData as String: Data("probe-2".utf8)] as CFDictionary)))
    print("delete:", msg(SecItemDelete(base as CFDictionary)))
    var item = base
    item[kSecValueData as String] = Data("probe-3".utf8)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    print("add (B1 setSecret 순서):", msg(SecItemAdd(item as CFDictionary, nil)))
case "readcheck":
    var q = base; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var r: CFTypeRef?
    let s = SecItemCopyMatching(q as CFDictionary, &r)
    let same = (r as? Data) == Data("probe-value-not-a-secret".utf8)
    print("owner read:", msg(s), "· 처음 값과", same ? "같음" : "다름(덮어써짐)")
case "acl":
    var q = base; q[kSecReturnRef as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var r: CFTypeRef?
    let s = SecItemCopyMatching(q as CFDictionary, &r)
    guard s == errSecSuccess, let ref = r else { print("ref:", msg(s)); exit(1) }
    var access: SecAccess?
    print("copy access:", msg(SecKeychainItemCopyAccess(ref as! SecKeychainItem, &access)))
    guard let access else { exit(1) }
    var list: CFArray?
    SecAccessCopyACLList(access, &list)
    for acl in (list as? [SecACL]) ?? [] {
        let auths = (SecACLCopyAuthorizations(acl) as? [String]) ?? []
        var apps: CFArray?; var desc: CFString?; var prompt = SecKeychainPromptSelector()
        SecACLCopyContents(acl, &apps, &desc, &prompt)
        let paths: [String] = ((apps as? [SecTrustedApplication]) ?? []).map { app in
            var data: CFData?
            SecTrustedApplicationCopyData(app, &data)
            return data.flatMap { String(data: $0 as Data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0")) } ?? "?"
        }
        let short = auths.map { $0.replacingOccurrences(of: "ACLAuthorization", with: "") }
        print("ACL", short.prefix(6).joined(separator: ","), short.count > 6 ? "…(\(short.count))" : "",
              "apps:", apps == nil ? "ANY" : paths.joined(separator: " | "))
    }
case "cleanup":
    print("delete:", msg(SecItemDelete(base as CFDictionary)))
default: print("usage"); exit(64)
}
