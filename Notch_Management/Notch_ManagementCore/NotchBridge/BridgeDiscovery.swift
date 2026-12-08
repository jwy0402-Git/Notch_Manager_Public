import Foundation
import Darwin

// MARK: - UDP 멀티캐스트 탐색 (224.0.0.167:53317)
//
// BSD 소켓을 쓴다 — SO_REUSEPORT로 같은 포트를 쓰는 다른 앱(LocalSend 데스크톱)과 함께 묶일 수 있다.
//
// 인터페이스별 가입·송신(v0.1.3 B12): INADDR_ANY로 가입하고 그냥 보내면 커널이 고른 한 인터페이스(기본 경로 — Wi-Fi·사내망)로만 오간다.
// Thunderbolt Bridge(Windows PC와의 USB4 케이블 링크)는 기본 경로가 아니라 알림이 가지 않았다 — 켜진 IPv4 인터페이스마다 가입하고,
// 알림을 인터페이스마다 한 번씩 보낸다(IP_MULTICAST_IF). 케이블은 나중에 꽂히므로 보낼 때마다 다시 훑는다.

nonisolated final class BridgeDiscovery: @unchecked Sendable {
    private let port: UInt16
    private let group: String
    private let onAnnouncement: @Sendable (BridgeAnnouncement, String) -> Void
    private let queue = DispatchQueue(label: "app.notchbridge.discovery")
    private var socketFD: Int32 = -1
    private var source: DispatchSourceRead?
    private let lock = NSLock()
    /// 그룹에 가입한 인터페이스 주소(네트워크 순서).
    private var joined: Set<UInt32> = []

    init(port: UInt16 = BridgeProtocol.defaultPort, group: String = BridgeProtocol.multicastGroup,
         onAnnouncement: @escaping @Sendable (BridgeAnnouncement, String) -> Void) {
        self.port = port
        self.group = group
        self.onAnnouncement = onAnnouncement
    }

    func start() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw BridgeError(.permissionDenied, detail: "socket errno \(errno)") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw BridgeError(code == EADDRINUSE ? .portConflict : .permissionDenied, detail: "bind errno \(code)")
        }

        var membership = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(group)), imr_interface: in_addr(s_addr: INADDR_ANY))
        guard setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 else {
            let code = errno
            close(fd)
            throw BridgeError(code == EHOSTUNREACH || code == ENETUNREACH ? .networkUnreachable : .permissionDenied,
                              detail: "join errno \(code)")
        }
        var ttl: UInt8 = 1
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        lock.lock(); socketFD = fd; lock.unlock()
        refreshMemberships()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readDatagram() }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        lock.lock(); socketFD = -1; joined.removeAll(); lock.unlock()
    }

    /// 켜진 IPv4 멀티캐스트 인터페이스의 주소(루프백 제외, 네트워크 순서).
    static func multicastInterfaces() -> [in_addr] {
        var out: [in_addr] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_MULTICAST != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if !out.contains(where: { $0.s_addr == ip.s_addr }) { out.append(ip) }
        }
        return out
    }

    /// 아직 가입하지 않은 인터페이스로 그룹에 가입한다(실패는 넘어간다 — 이미 가입·사라진 주소).
    func refreshMemberships(_ interfaces: [in_addr] = BridgeDiscovery.multicastInterfaces()) {
        lock.lock(); defer { lock.unlock() }
        guard socketFD >= 0 else { return }
        for ip in interfaces where !joined.contains(ip.s_addr) {
            var membership = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(group)), imr_interface: ip)
            if setsockopt(socketFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 || errno == EADDRINUSE {
                joined.insert(ip.s_addr)
            }
        }
    }

    /// 멀티캐스트로 보낸다 — 켜진 인터페이스마다 한 번씩(하나라도 보냈으면 true). 실패는 탐색 실패로만 기록한다(직접 입력으로 대신할 수 있다).
    @discardableResult
    func send(_ announcement: BridgeAnnouncement) -> Bool {
        guard let data = try? BridgeJSON.encoder().encode(announcement) else { return false }
        let interfaces = BridgeDiscovery.multicastInterfaces()
        refreshMemberships(interfaces)
        lock.lock(); defer { lock.unlock() }
        guard socketFD >= 0 else { return false }
        if interfaces.isEmpty { return sendLocked(data, to: inet_addr(group)) }
        var any = false
        for var ip in interfaces {
            guard setsockopt(socketFD, IPPROTO_IP, IP_MULTICAST_IF, &ip, socklen_t(MemoryLayout<in_addr>.size)) == 0 else { continue }
            any = sendLocked(data, to: inet_addr(group)) || any
        }
        var any4 = in_addr(s_addr: INADDR_ANY)
        setsockopt(socketFD, IPPROTO_IP, IP_MULTICAST_IF, &any4, socklen_t(MemoryLayout<in_addr>.size))
        return any
    }

    /// 한 상대에게 직접(유니캐스트) 보낸다 — 멀티캐스트 알림에 대한 답. 들어오는 연결을 막는 PC(회사 보안 프로그램)도
    /// "자기가 보낸 멀티캐스트에 대한 유니캐스트 응답"은 받을 수 있다(v0.1.3 B12).
    @discardableResult
    func sendUnicast(_ announcement: BridgeAnnouncement, to host: String) -> Bool {
        guard let data = try? BridgeJSON.encoder().encode(announcement) else { return false }
        let address = inet_addr(host)
        guard address != INADDR_NONE else { return false }
        lock.lock(); defer { lock.unlock() }
        guard socketFD >= 0 else { return false }
        return sendLocked(data, to: address)
    }

    private func sendLocked(_ data: Data, to address: in_addr_t) -> Bool {
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = port.bigEndian
        destination.sin_addr = in_addr(s_addr: address)
        let sent = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socketFD, bytes.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == data.count
    }

    private func readDatagram() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        var sender = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let received = withUnsafeMutablePointer(to: &sender) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socketFD, &buffer, buffer.count, 0, $0, &length) }
        }
        guard received > 0,
              let announcement = try? BridgeJSON.decoder().decode(BridgeAnnouncement.self, from: Data(buffer.prefix(received))) else { return }
        var addressBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var senderAddress = sender.sin_addr
        inet_ntop(AF_INET, &senderAddress, &addressBuffer, socklen_t(INET_ADDRSTRLEN))
        let host = String(cString: addressBuffer)
        onAnnouncement(announcement, host)
    }
}
