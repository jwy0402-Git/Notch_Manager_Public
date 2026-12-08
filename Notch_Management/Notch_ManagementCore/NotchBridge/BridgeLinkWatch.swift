import Foundation
import SystemConfiguration

// MARK: - 케이블 링크가 바뀌는 순간을 바로 안다(v0.1.3 B13 실기 수리 2차)
//
// 실기(2026-11-26): 케이블을 뽑으면 macOS(configd)는 0.1초 안에 링크가 끊긴 것을 알고 169.254 주소를 지웠는데,
// 앱은 3초마다 훑고 마지막 확인 뒤 20초를 기다려서야 "케이블 연결됨"을 지웠다. 꽂을 때도 링크는 바로 살아났지만 아무 표시가 없었다.
// 시스템 설정 저장소(SCDynamicStore)의 인터페이스 링크·IPv4 키가 바뀔 때 알림을 받아 그 자리에서 다시 판정한다.
// 링크가 살아났다는 것만으로 "연결됨"이라고 하지 않는다 — 상대가 실제로 응답해야 연결이다(그 전에는 "확인 중").

nonisolated final class BridgeLinkWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var store: SCDynamicStore?
    private let queue = DispatchQueue(label: "app.notchbridge.link-watch")
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    /// 링크(`State:/Network/Interface/<bsd>/Link`)·IPv4 주소 키가 바뀌면 `onChange`를 부른다. 실패하면 false(3초 점검이 대신한다).
    @discardableResult
    func start() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard store == nil else { return true }
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        guard let created = SCDynamicStoreCreate(nil, "NotchBridge.link" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<BridgeLinkWatch>.fromOpaque(info).takeUnretainedValue().onChange()
        }, &context) else { return false }
        let patterns = ["State:/Network/Interface/[^/]+/Link", "State:/Network/Interface/[^/]+/IPv4"] as CFArray
        guard SCDynamicStoreSetNotificationKeys(created, nil, patterns), SCDynamicStoreSetDispatchQueue(created, queue) else { return false }
        store = created
        return true
    }

    /// 알림을 멈춘다. 이 객체가 사라지기 전에 반드시 부른다(콜백이 이 객체를 붙잡지 않는다).
    func stop() {
        lock.lock(); defer { lock.unlock() }
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }

    /// 케이블 계열 인터페이스(Thunderbolt Bridge·Thunderbolt 포트·USB4·테더링) 가운데 링크가 살아 있는 것이 있는가.
    static func cableLinkActive() -> Bool {
        guard let store = SCDynamicStoreCreate(nil, "NotchBridge.link-read" as CFString, nil, nil) else { return false }
        let cables = ((SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? []).compactMap { interface -> String? in
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { return nil }
            let name = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?) ?? ""
            return BridgeRoute.transport(name: bsd, displayName: name) == BridgeRoute.usb ? bsd : nil
        }
        return cables.contains { bsd in
            let value = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(bsd)/Link" as CFString) as? [String: Any]
            return (value?["Active"] as? Bool) == true
        }
    }
}
