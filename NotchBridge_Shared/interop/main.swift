// NotchBridge 상호운용 하네스 — macOS NotchManager의 Core NotchBridge 소스(Swift)를 그대로 컴파일한 명령줄 도구.
// Rust 엔진(nb-localsend)·원격 터널(nb-remote)과 실제 Mac 엔진이 같은 계약으로 통하는지 이 Mac에서 확인한다.
// 앱·키체인·사용자 데이터를 쓰지 않는다(메모리 비밀 저장소, 임시 폴더).
//
//   bridge-interop check-cert <der>
//   bridge-interop serve <work-dir> [port]                 → "READY <port> <fingerprint>", 받으면 "RECEIVED <path>"
//   bridge-interop send <work-dir> <host> <port> <fp> <file>… → "LOCAL <fp>" 후 stdin 한 줄을 기다렸다가 보냄 → "RESULT COMPLETED" | "RESULT FAILED <code>"
//   serve는 stdin 줄 "TRUST <fp>" / "UNTRUST <fp>" / "SEND <host> <port> <fp> <file>…"(같은 신원으로 송신 → "RESULT …")를 받는다.
//   v0.1.3 B11: 받은 텍스트 메시지는 "MESSAGE <id> <저장된 본문의 sha256> <바이트> <경로>".
//   stdin "SENDTEXT <host> <port> <fp> <model|-> <base64 본문>" → "MSGRESULT <id> <상태> <경로|->", 대기(QUEUED)였다가 바뀌면 "MSGFINAL <id> <상태> <경로|->".
//   v0.1.3 B4: <file> 자리에 폴더도 줄 수 있다(BridgeService가 펼친다). 받은 폴더는 반영된 루트마다 "RECEIVED <폴더 경로>" 한 줄.
import Foundation

nonisolated final class Delegate: BridgeServiceDelegate, @unchecked Sendable {
    var service: BridgeService?
    var auto = true
    var resolved = Set<UUID>()
    let lock = NSLock()
    var onUpdate: ((BridgeSnapshot) -> Void)?
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
        if auto, let pending = snapshot.pendingIncoming {
            lock.lock(); let fresh = resolved.insert(pending.id).inserted; lock.unlock()
            if fresh {
                print("INCOMING \(pending.senderFingerprint) trusted=\(pending.isTrusted) files=\(pending.files.count)"); fflush(stdout)
                DispatchQueue.global().async { self.service?.resolveIncoming(id: pending.id, decision: .acceptOnce) }
            }
        }
        onUpdate?(snapshot)
    }
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {
        print("RECEIVED \(url.path)"); fflush(stdout)
    }
    /// 텍스트 메시지(v0.1.3 B11) — 저장된 본문에서 다시 계산한 해시·바이트 수를 알린다(본문은 찍지 않는다).
    func bridgeDidReceiveMessage(_ record: BridgeMessageRecord) {
        let stored = service?.messages.store.record(id: record.id)?.body ?? ""
        print("MESSAGE \(record.id) \(BridgeMessageConstants.sha256(stored)) \(stored.utf8.count) \(record.route ?? "-")"); fflush(stdout)
    }
}

nonisolated func makeService(_ work: URL, ports: [UInt16], delegate: Delegate) throws -> BridgeService {
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let config = BridgeServiceConfiguration(alias: "Mac Interop", deviceModel: "MacInterop", ports: ports, discoveryEnabled: false,
                                            dataDirectory: work.appendingPathComponent("data"),
                                            destinationRoot: work.appendingPathComponent("tray"), approvalTimeout: 30)
    let provider = BridgeFileIdentityStore(directory: work.appendingPathComponent("data"), secrets: BridgeMemorySecretStore())
    let service = BridgeService(configuration: config, identityProvider: provider, delegate: delegate)
    delegate.service = service
    return service
}

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage"); exit(64) }
switch args[1] {
case "check-cert":
    let der = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    let problems = BridgeCertificateProfile.violations(of: der, at: Date())
    print("FINGERPRINT \(BridgeIdentity.fingerprint(ofDER: der))")
    print(problems.isEmpty ? "PROFILE OK" : "PROFILE VIOLATIONS \(problems.joined(separator: ","))")
case "serve":
    let delegate = Delegate()
    let port = args.count > 3 ? UInt16(args[3])! : 0
    let service = try makeService(URL(fileURLWithPath: args[2]), ports: [port], delegate: delegate)
    try service.start()
    guard case .running(let bound, _) = service.snapshot.status else { print("START FAILED"); exit(1) }
    print("READY \(bound) \(service.snapshot.localFingerprint)"); fflush(stdout)
    DispatchQueue.global().async {
        while let line = readLine() {
            let parts = line.split(separator: " ").map(String.init)
            if parts.first == "TRUST", parts.count == 2 {
                service.trust(BridgeDevice(fingerprint: parts[1], alias: "Peer", address: "", port: 0, isTrusted: true))
                print("TRUSTED"); fflush(stdout)
            } else if parts.first == "UNTRUST", parts.count == 2 {
                service.untrust(parts[1]); print("UNTRUSTED"); fflush(stdout)
            } else if parts.first == "SENDTEXT", parts.count == 6, let port = Int(parts[2]), let data = Data(base64Encoded: parts[5]), let body = String(data: data, encoding: .utf8) {
                let model: String? = parts[4] == "-" ? nil : parts[4].replacingOccurrences(of: "_", with: " ")
                service.trust(BridgeDevice(fingerprint: parts[3], alias: "Peer", deviceModel: model, address: parts[1], port: port, lastSeen: Date(), isTrusted: true))
                guard case .success(let id) = service.messages.send(body: body, to: parts[3]) else { print("MSGRESULT - REFUSED -"); fflush(stdout); continue }
                DispatchQueue.global().async {
                    var reported: BridgeMessageState?
                    for _ in 0..<1200 {
                        if let r = service.messages.store.record(id: id), !r.state.isInFlight, r.state != reported {
                            print("\(reported == nil ? "MSGRESULT" : "MSGFINAL") \(id) \(r.state.rawValue) \(r.route ?? r.error ?? "-")"); fflush(stdout)
                            if r.state != .queued { return }
                            reported = r.state
                        }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
            } else if parts.first == "SEND", parts.count >= 5, let port = Int(parts[2]) {
                // 페어링된 같은 신원(이 serve의 BridgeService)으로 보낸다 — 실제 Mac 앱과 같은 조건.
                let device = BridgeDevice(fingerprint: parts[3], alias: "Peer", address: parts[1], port: port, lastSeen: Date(), isTrusted: true)
                service.trust(device)
                let id = service.send(files: parts[4...].map { URL(fileURLWithPath: $0) }, to: device)
                DispatchQueue.global().async {
                    while true {
                        if let r = service.snapshot.transfers.first(where: { $0.id == id }),
                           r.state == .completed || r.state == .failed || r.state == .cancelled {
                            print(r.state == .completed ? "RESULT COMPLETED" : "RESULT FAILED \(r.errorCode?.rawValue ?? "-")"); fflush(stdout)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                }
            }
        }
        exit(0)
    }
    RunLoop.main.run()
case "send":
    guard args.count >= 7 else { print("usage"); exit(64) }
    let delegate = Delegate()
    let service = try makeService(URL(fileURLWithPath: args[2]), ports: [0], delegate: delegate)
    try service.start()
    print("LOCAL \(service.snapshot.localFingerprint)"); fflush(stdout)
    _ = readLine()   // 상대가 이 지문을 신뢰할 시간을 준다("GO")
    let device = BridgeDevice(fingerprint: args[5], alias: "Peer", address: args[3], port: Int(args[4])!, lastSeen: Date(), isTrusted: true)
    service.trust(device)
    let done = DispatchSemaphore(value: 0)
    var id: UUID?
    delegate.onUpdate = { snapshot in
        guard let id, let r = snapshot.transfers.first(where: { $0.id == id }) else { return }
        if r.state == .completed || r.state == .failed || r.state == .cancelled {
            print(r.state == .completed ? "RESULT COMPLETED" : "RESULT FAILED \(r.errorCode?.rawValue ?? "-")"); fflush(stdout)
            done.signal()
        }
    }
    id = service.send(files: args[6...].map { URL(fileURLWithPath: $0) }, to: device)
    if done.wait(timeout: .now() + 180) == .timedOut { print("RESULT TIMEOUT"); exit(2) }
    service.stop()
case "serve-enroll":
    // serve-enroll <work-dir> <helper> <provisioning-out> [approve|reject]
    // 실제 Mac helper를 띄우고 사전 설정을 발급해 <provisioning-out>에 쓴다(Windows 데이터 폴더의 provisioning.json 자리).
    // → "READY <port> <fp> <id>", 승인 요청 "VERIFY <fp> <sas> <transport>", 완료 "ENROLLED <fp> <key> <renewal>", 실패 "ENROLL_FAILED <reason>"
    guard args.count >= 5 else { print("usage"); exit(64) }
    let work = URL(fileURLWithPath: args[2])
    let approve = args.count < 6 || args[5] == "approve"
    let delegate = Delegate()
    let service = try makeService(work, ports: [0], delegate: delegate)
    try service.start()
    guard case .running(let bound, _) = service.snapshot.status else { print("START FAILED"); exit(1) }
    let fingerprint = service.snapshot.localFingerprint
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: args[3])
    let toHelper = Pipe(), fromHelper = Pipe()
    helper.standardInput = toHelper
    helper.standardOutput = fromHelper
    try helper.run()
    let write: @Sendable (BridgeRemoteCommand) -> Void = { toHelper.fileHandleForWriting.write(Data($0.jsonLine().utf8)) }
    let broker = BridgeEnrollmentBroker(send: write)
    service.setEnrollmentRelay(broker)
    let store = BridgeProvisioningStore(directory: work.appendingPathComponent("data"), secrets: BridgeMemorySecretStore())
    let target = BridgeProvisioningTarget(alias: "Mac Interop", fingerprint: fingerprint, port: Int(bound), lanHosts: ["127.0.0.1"])
    let (record, exported) = try store.create(target: target, remote: nil)
    let out = URL(fileURLWithPath: args[4])
    try? FileManager.default.removeItem(at: out)
    try FileManager.default.copyItem(at: exported, to: out)
    DispatchQueue.global().async {
        var buffer = Data()
        while true {
            let chunk = fromHelper.fileHandleForReading.availableData
            if chunk.isEmpty { exit(3) }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let event = BridgeRemoteEvent.parse(line) else { continue }
                broker.helperEvent(event)
                switch event {
                case .ready:
                    let me = BridgeRemotePeerIdentity(alias: "Mac Interop", model: "MacInterop", platform: "macos", fingerprint: fingerprint)
                    write(.start(server: nil, identity: me, localPort: Int(bound), forceRelay: false))
                    write(.provisions(store.hostProvisions()))
                    broker.update(accepting: [record.id], helperReady: true)
                    print("READY \(bound) \(fingerprint) \(record.id)"); fflush(stdout)
                case .enrollVerify(let id, _, let peer, let sas, let transport):
                    print("VERIFY \(peer.fingerprint) \(sas.replacingOccurrences(of: " ", with: "")) \(transport)"); fflush(stdout)
                    write(.enrollDecide(id: id, accept: approve))
                    if !approve { store.markRejected(id: id) }
                case .enrolled(let id, _, let peer, let key, let renewal):
                    store.markUsed(id: id, by: peer.fingerprint)
                    service.trust(BridgeDevice(fingerprint: peer.fingerprint, alias: peer.alias, address: "", port: 0, isTrusted: true))
                    let exportGone = !FileManager.default.fileExists(atPath: exported.path)
                    print("ENROLLED \(peer.fingerprint) \(key) \(renewal) exportRemoved=\(exportGone)"); fflush(stdout)
                case .enrollFailed(_, _, let reason):
                    print("ENROLL_FAILED \(reason.replacingOccurrences(of: " ", with: "_"))"); fflush(stdout)
                default:
                    break
                }
            }
        }
    }
    DispatchQueue.global().async {
        while let line = readLine() {
            if line == "QUIT" { break }
            // SEND <host> <port> <fp> <file> — 등록된 Windows로 보낸다 → "RESULT …"
            let parts = line.split(separator: " ").map(String.init)
            if parts.first == "SEND", parts.count >= 5, let port = Int(parts[2]) {
                let device = BridgeDevice(fingerprint: parts[3], alias: "Windows", address: parts[1], port: port, lastSeen: Date(), isTrusted: true)
                service.trust(device)   // 등록으로 신뢰한 기기에 주소를 넣는다(serve의 SEND와 같은 조건)
                let id = service.send(files: parts[4...].map { URL(fileURLWithPath: $0) }, to: device)
                DispatchQueue.global().async {
                    while true {
                        if let r = service.snapshot.transfers.first(where: { $0.id == id }),
                           r.state == .completed || r.state == .failed || r.state == .cancelled {
                            print(r.state == .completed ? "RESULT COMPLETED" : "RESULT FAILED \(r.errorCode?.rawValue ?? "-")"); fflush(stdout)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                }
            }
        }
        helper.terminate()
        exit(0)
    }
    RunLoop.main.run()
default:
    print("unknown command"); exit(64)
}
