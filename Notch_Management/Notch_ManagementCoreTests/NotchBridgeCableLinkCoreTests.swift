import Foundation
import Testing

/// Thunderbolt·USB4 케이블 링크(Windows PC ↔ Mac, v0.1.3 B12) — 실제 케이블 없이 확인할 수 있는 것만.
/// 실제 케이블 위의 탐색·전송은 실기(Windows 자가 진단의 "케이블 링크" 항목 + Mac 기록의 경로)로 확인한다.
@Suite("NotchBridge — 케이블 링크 (v0.1.3 B12)")
struct NotchBridgeCableLinkCoreTests {
    private func ip(_ text: String) -> UInt32 { BridgeRoute.ipv4(text)! }

    @Test("링크 로컬(169.254/16)을 여러 인터페이스가 함께 가지면 케이블(Thunderbolt Bridge) 쪽을 고른다 — 순서와 상관없이")
    func cableWinsOnASharedLinkLocalSubnet() {
        let shared = [
            BridgeInterface(name: "en0", displayName: "Wi-Fi", address: ip("169.254.3.3"), netmask: ip("255.255.0.0")),   // DHCP를 못 받은 Wi-Fi
            BridgeInterface(name: "bridge0", displayName: "Thunderbolt Bridge", address: ip("169.254.10.2"), netmask: ip("255.255.0.0")),
            BridgeInterface(name: "en5", displayName: "Ethernet", address: ip("10.20.240.129"), netmask: ip("255.255.0.0")),
        ]
        #expect(BridgeRoute.route(forHost: "169.254.77.1", interfaces: shared) == "usb")
        #expect(BridgeRoute.route(forHost: "169.254.77.1", interfaces: shared.reversed()) == "usb")
        #expect(BridgeRoute.route(forHost: "10.20.1.9", interfaces: shared) == "local")
        // 케이블 인터페이스의 주소만 "케이블 주소"다(새로 생기면 바로 알린다).
        #expect(BridgeRoute.cableAddresses(shared) == [ip("169.254.10.2")])
        #expect(BridgeRoute.cableAddresses([shared[0], shared[2]]).isEmpty)
    }

    @Test("탐색 소켓: 인터페이스 목록을 훑고 가입해도 죽지 않으며, 유니캐스트 답을 보낼 수 있다(루프백으로 자기에게)")
    func discoveryCanJoinPerInterfaceAndReplyByUnicast() async throws {
        #expect(BridgeDiscovery.multicastInterfaces().allSatisfy { $0.s_addr != 0 })
        let port = UInt16.random(in: 41000...59000)
        final class Box: @unchecked Sendable { var hosts: [String] = []; let lock = NSLock() }
        let box = Box()
        let discovery = BridgeDiscovery(port: port) { announcement, host in
            box.lock.lock(); box.hosts.append("\(announcement.alias)@\(host)"); box.lock.unlock()
        }
        try discovery.start()
        defer { discovery.stop() }
        discovery.refreshMemberships()
        discovery.refreshMemberships()   // 두 번째는 이미 가입한 것을 건너뛴다
        let reply = BridgeAnnouncement(alias: "mac", version: BridgeProtocol.version, deviceModel: nil, deviceType: .desktop,
                                       fingerprint: "AA", port: 53317, protocol: "https", download: false, announce: false)
        #expect(!discovery.sendUnicast(reply, to: "이름"))
        for _ in 0..<20 where box.hosts.isEmpty {
            #expect(discovery.sendUnicast(reply, to: "127.0.0.1"))
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        box.lock.lock(); let hosts = box.hosts; box.lock.unlock()
        #expect(hosts.first == "mac@127.0.0.1")
    }
}
