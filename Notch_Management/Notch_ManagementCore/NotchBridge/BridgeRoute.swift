import Foundation
import SystemConfiguration

// MARK: - 전송 경로의 종류(v0.1.3 B11) — 같은 네트워크 주소가 실제로 어느 길로 나가는가
//
// USB 테더링(휴대폰이 만든 RNDIS·NCM 망)과 USB4·Thunderbolt 네트워킹(Thunderbolt Bridge)은 IP 망이다 —
// 그 위에서는 기존 mTLS 전송을 그대로 쓴다(인증·신뢰 확인·SHA-256 검증을 건너뛰지 않는다).
// 여기서는 기록에 남길 이름만 정한다: 그 주소의 서브넷이 USB 계열 인터페이스면 "usb", 아니면 "local".
// 케이블이 꽂혀 있다는 것만으로 USB라고 하지 않는다.

nonisolated struct BridgeInterface: Equatable, Sendable {
    /// BSD 이름("en0", "bridge0").
    var name: String
    /// 시스템이 보이는 이름("Wi-Fi", "Thunderbolt Bridge", "USB 10/100/1000 LAN", "Galaxy S25 Ultra").
    var displayName: String
    var address: UInt32
    var netmask: UInt32
}

nonisolated enum BridgeRoute {
    static let local = "local"
    static let usb = "usb"

    /// 인터페이스 이름으로 경로를 가른다. Wi-Fi·유선 랜은 "local".
    static func transport(name: String, displayName: String) -> String {
        let text = "\(name) \(displayName)".lowercased()
        // 유선 랜 어댑터("USB 10/100/1000 LAN")는 USB로 꽂혀 있어도 같은 네트워크다 — 기기 사이를 USB로 직접 잇는 것만 "usb"로 본다.
        if text.contains("lan") && !text.contains("thunderbolt") { return local }
        let usbLike = ["thunderbolt", "usb4", "rndis", "ncm", "tethering", "iphone usb", "galaxy", "android", "sm-"]
        return usbLike.contains { text.contains($0) } ? usb : local
    }

    static func ipv4(_ text: String) -> UInt32? {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return UInt32(bigEndian: address.s_addr)
    }

    /// `host`와 같은 서브넷의 인터페이스로 경로를 정한다. 찾지 못하면 "local".
    static func route(forHost host: String, interfaces: [BridgeInterface]) -> String {
        guard let target = ipv4(host) else { return local }
        // 169.254.0.0/16은 여러 인터페이스가 함께 가질 수 있다 — 같은 서브넷 가운데 USB 계열(케이블)이 있으면 그쪽이다(v0.1.3 B12).
        let matches = interfaces.filter { $0.netmask != 0 && ($0.address & $0.netmask) == (target & $0.netmask) }
        return matches.contains { transport(name: $0.name, displayName: $0.displayName) == usb } ? usb : local
    }

    /// 케이블(Thunderbolt Bridge·USB4·테더링) 인터페이스의 IPv4 주소 — 바뀌면(케이블을 꽂으면) 바로 알린다(v0.1.3 B12).
    static func cableAddresses(_ interfaces: [BridgeInterface] = systemInterfaces()) -> Set<UInt32> {
        Set(interfaces.filter { transport(name: $0.name, displayName: $0.displayName) == usb }.map(\.address))
    }

    /// 지금 켜져 있는 IPv4 인터페이스(루프백 제외)와 시스템 이름.
    static func systemInterfaces() -> [BridgeInterface] {
        var names: [String: String] = [:]
        for interface in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            names[bsd] = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?) ?? ""
        }
        var list: [BridgeInterface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let mask = entry.pointee.ifa_netmask else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            list.append(BridgeInterface(name: name, displayName: names[name] ?? "", address: ip, netmask: netmask))
        }
        return list
    }

    /// 지금 이 Mac에서 `host`로 나가는 길의 이름.
    static func route(forHost host: String) -> String {
        route(forHost: host, interfaces: systemInterfaces())
    }

    /// 화면 문구.
    static func label(_ route: String?) -> String {
        guard let route else { return "" }
        if route.hasPrefix(usb) { return "USB" }
        if route.hasPrefix("remote") { return "원격" }
        return "같은 네트워크"
    }
}
