import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// QA 도구 (v0.1.2_B3) — 개인 데이터 없이 GUI 검증을 하기 위한 합성 환경. B2 도구에 모음 시나리오(A~H) 데이터를 더했다.
//   qaseed peer <dataDir> <inboxDir> <port> <alias>   NotchBridge 테스트 피어(Core 엔진, 자동 수락, 지문 유지).
//        <dataDir>/send-requests/*.req 파일("host port 경로…")을 넣으면 그 주소로 보낸다(Galaxy → Mac 흉내).
//   qaseed seed <qaRoot> <fp1> <port1> <alias1> [<fp2> <port2> <alias2>]   합성 트레이·기록·신뢰 기기·아카이브 설정/규칙

final class PeerDelegate: BridgeServiceDelegate, @unchecked Sendable {
    weak var service: BridgeService?
    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
        if let request = snapshot.pendingIncoming, let service {
            print("[peer] incoming from \(request.senderAlias) — accept"); fflush(stdout)
            DispatchQueue.global().async { service.resolveIncoming(id: request.id, decision: .acceptOnce) }
        }
    }
    func bridgeDidFinalizeFile(at url: URL, from alias: String) {
        let sha = (try? ArchiveHashing.sha256(of: url)) ?? "?"
        print("[peer] received \(url.lastPathComponent) from \(alias) sha256=\(sha)"); fflush(stdout)
    }
}

/// QA 전용: 피어 PKCS#12 암호를 QA 데이터 폴더 파일(0600)에 둔다 — 재시작해도 같은 지문(포트·주소 변경 시험용).
final class QAFileSecretStore: BridgeSecretStoring, @unchecked Sendable {
    let url: URL
    init(url: URL) { self.url = url }
    func readSecret(for account: String) -> BridgeSecretRead {
        (try? String(contentsOf: url, encoding: .utf8)).map(BridgeSecretRead.found) ?? .notFound
    }
    func setSecret(_ secret: String, for account: String) throws {
        try Data(secret.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

func runPeer(data: URL, inbox: URL, port: UInt16, alias: String) throws -> Never {
    var config = BridgeServiceConfiguration(alias: alias, deviceModel: "Samsung", dataDirectory: data, destinationRoot: inbox)
    config.ports = [port]
    config.discoveryEnabled = false
    let delegate = PeerDelegate()
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let identity = BridgeFileIdentityStore(directory: data.appendingPathComponent("Identity"),
                                           secrets: QAFileSecretStore(url: data.appendingPathComponent("qa-peer-secret")))
    let service = BridgeService(configuration: config, identityProvider: identity, delegate: delegate)
    delegate.service = service
    try service.start()
    print("[peer] \(alias) fingerprint \(service.snapshot.localFingerprint) port \(port)"); fflush(stdout)
    let requests = data.appendingPathComponent("send-requests", isDirectory: true)
    try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
    var reported: [UUID: BridgeTransferState] = [:]
    while true {
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        for request in (try? FileManager.default.contentsOfDirectory(at: requests, includingPropertiesForKeys: nil)) ?? []
        where request.pathExtension == "req" {
            let parts = ((try? String(contentsOf: request, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            try? FileManager.default.removeItem(at: request)
            guard parts.count >= 3, let target = Int(parts[1]) else { continue }
            let host = parts[0], files = parts.dropFirst(2).map { URL(fileURLWithPath: $0) }
            Task.detached {
                do {
                    let device = try await service.addDevice(host: host, port: target)
                    service.trust(device)
                    let id = service.send(files: files, to: device)
                    print("[peer] send \(files.count) file(s) to \(device.alias) id \(id)"); fflush(stdout)
                } catch { print("[peer] send failed: \(error)"); fflush(stdout) }
            }
        }
        for record in service.snapshot.transfers where record.direction == .outgoing && reported[record.id] != record.state {
            reported[record.id] = record.state
            print("[peer] outgoing \(record.id) \(record.state) \(Int(record.progress * 100))%" + (record.errorCode.map { " \($0.rawValue)" } ?? "")); fflush(stdout)
        }
    }
}

func jpeg(_ url: URL, capture: String, lat: Double, lon: Double, hue: CGFloat) throws {
    let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: hue, green: 0.6, blue: 1 - hue, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.8)); ctx.fillEllipse(in: CGRect(x: 110, y: 70, width: 100, height: 100))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let props: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: capture, "OffsetTimeOriginal" as CFString: "+09:00"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: lat, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: lon, kCGImagePropertyGPSLongitudeRef: "E"],
    ]
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

func pdf(_ url: URL) {
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 60, y: 600, width: 475, height: 180))
    ctx.endPDFPage(); ctx.closePDF()
}

func setCreated(_ url: URL, _ date: Date) {
    try? FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
}

func seed(root: URL, peers: [(fingerprint: String, port: Int, alias: String)]) throws {
    let fingerprint = peers[0].fingerprint, alias = peers[0].alias
    let fm = FileManager.default
    let tray = root.appendingPathComponent("NotchIsland/FileTray", isDirectory: true)
    let bridgeDir = root.appendingPathComponent("NotchIsland/NotchBridge", isDirectory: true)
    let archiveRoot = root.appendingPathComponent("archive", isDirectory: true)
    try fm.createDirectory(at: bridgeDir, withIntermediateDirectories: true)
    let old = Date().addingTimeInterval(-15 * 86_400)
    let oldDir = tray.appendingPathComponent(ISO8601DateFormatter.string(from: old, timeZone: .current, formatOptions: [.withFullDate]))
    try fm.createDirectory(at: oldDir, withIntermediateDirectories: true)
    // 1) 어린이집 소풍 사진 24장 — KakaoTalk 파일명, EXIF +09:00, 같은 장소(GPS), 15일 전 수신
    var photoFiles: [BridgeTransferFile] = []
    for i in 0..<24 {
        let name = String(format: "KakaoTalk_20261018_10%02d%02d%03d.jpg", 15 + i / 6, (i * 7) % 60, i)
        let url = oldDir.appendingPathComponent(name)
        try jpeg(url, capture: String(format: "2026:10:18 10:%02d:%02d", 15 + i, (i * 7) % 60), lat: 37.5665 + Double(i) * 0.00001,
                 lon: 126.9780, hue: CGFloat(i) / 24)
        setCreated(url, old)
        photoFiles.append(BridgeTransferFile(fileName: name, size: Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0),
                                             sha256: try ArchiveHashing.sha256(of: url), path: url.path, mimeType: "image/jpeg"))
    }
    // 2) 오늘 받은 여러 형식 — MKV(2.2GB 희소), PDF, ZIP, DOCX, 알 수 없는 바이너리, 파일명 날짜형 사진
    let today = tray.appendingPathComponent(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate]))
    try fm.createDirectory(at: today, withIntermediateDirectories: true)
    let mkv = today.appendingPathComponent("Sample.Movie.2026.1080p.mkv")
    fm.createFile(atPath: mkv.path, contents: nil)
    let handle = try FileHandle(forWritingTo: mkv); try handle.truncate(atOffset: 2_200_000_000); try handle.close()
    pdf(today.appendingPathComponent("견적서_2026-11.pdf"))
    try Data("notes".utf8).write(to: today.appendingPathComponent("notes.txt"))
    let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); zip.currentDirectoryURL = today
    zip.arguments = ["-q", "자료모음.zip", "notes.txt"]; try zip.run(); zip.waitUntilExit()
    try fm.removeItem(at: today.appendingPathComponent("notes.txt"))
    try Data((0..<4096).map { UInt8($0 % 251) }).write(to: today.appendingPathComponent("회의록.docx"))
    try Data((0..<2048).map { UInt8(($0 * 7) % 256) }).write(to: today.appendingPathComponent("firmware.bin"))
    try jpeg(today.appendingPathComponent("20261102_080101.jpg"), capture: "2026:11:02 08:01:01", lat: 37.40, lon: 127.10, hue: 0.3)
    // 3) 송수신 기록 — 받음(사진 24장), 보냄(견적서), 실패(영상)
    var incoming = BridgeTransferRecord(direction: .incoming, peerFingerprint: fingerprint, peerAlias: alias, files: photoFiles, now: old)
    for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { incoming.transition(to: s, now: old.addingTimeInterval(90)) }
    let pdfURL = today.appendingPathComponent("견적서_2026-11.pdf")
    var outgoing = BridgeTransferRecord(direction: .outgoing, peerFingerprint: fingerprint, peerAlias: alias,
                                        files: [BridgeTransferFile(fileName: pdfURL.lastPathComponent, size: 2000, sha256: nil, path: pdfURL.path,
                                                                   mimeType: "application/pdf")], now: Date().addingTimeInterval(-3600))
    for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { outgoing.transition(to: s, now: Date().addingTimeInterval(-3500)) }
    var failed = BridgeTransferRecord(direction: .incoming, peerFingerprint: fingerprint, peerAlias: alias,
                                      files: [BridgeTransferFile(fileName: "clip_0001.mp4", size: 52_000_000, sha256: nil, path: nil, mimeType: "video/mp4")],
                                      now: Date().addingTimeInterval(-86_400 * 2))
    for s in [BridgeTransferState.queued, .transferring] { failed.transition(to: s, now: Date().addingTimeInterval(-86_400 * 2)) }
    failed.transition(to: .failed, error: .transferInterrupted, now: Date().addingTimeInterval(-86_400 * 2 + 60))
    try BridgeJSON.encoder().encode([outgoing, failed, incoming]).write(to: bridgeDir.appendingPathComponent("transfer-history.json"))
    // 4) 신뢰 기기 = 테스트 피어들(LocalSend식 무작위 이름)
    let trusted = peers.map { BridgeTrustedDevice(fingerprint: $0.fingerprint, alias: $0.alias, deviceModel: "Samsung", deviceType: .mobile,
                                                   lastAddress: "127.0.0.1", lastPort: $0.port, trustedAt: Date()) }
    try BridgeJSON.encoder().encode(trusted).write(to: bridgeDir.appendingPathComponent("trusted-devices.json"))
    // 4-1) Finder에서 옮긴 오래된 사진(생성일 2020) — B2: 넣자마자 장기 미정리가 되면 안 된다
    let finderOld = today.appendingPathComponent("2020_가족여행.jpg")
    try jpeg(finderOld, capture: "2020:01:02 10:00:00", lat: 33.45, lon: 126.57, hue: 0.8)
    setCreated(finderOld, Date(timeIntervalSince1970: 1_577_926_800))
    // 4-2) 긴 파일 이름
    try jpeg(today.appendingPathComponent("아주_긴_파일_이름_테스트_2026년_11월_2일_어린이집_가을_소풍_단체사진_최종_수정본_v3.jpg"),
             capture: "2026:11:02 09:00:00", lat: 37.5, lon: 127.0, hue: 0.5)
    // B3-1) 월·장소·세션이 다른 사진 3장 — 각각 다른 수신 세션(시나리오 A·B·C)
    var b3Records: [BridgeTransferRecord] = []
    for (i, spec) in [("IMG_001.jpg", "2026:09:04 10:00:00", 37.5665, 126.9780, "2026-10-20"), ("IMG_002.jpg", "2026:10:15 11:00:00", 33.4996, 126.5312, "2026-10-28"),
                      ("IMG_003.jpg", "2026:11:02 09:00:00", 0.0, 0.0, "2026-11-02")].enumerated() {
        let dir = tray.appendingPathComponent(spec.4)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(spec.0)
        if spec.2 == 0 {   // GPS 없음
            let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.9, green: 0.7, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: spec.1]] as CFDictionary)
            _ = CGImageDestinationFinalize(dest)
        } else {
            try jpeg(url, capture: spec.1, lat: spec.2, lon: spec.3, hue: CGFloat(i) * 0.3)
        }
        let file = BridgeTransferFile(fileName: spec.0, size: Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0),
                                      sha256: try ArchiveHashing.sha256(of: url), path: url.path, mimeType: "image/jpeg")
        let when = Date().addingTimeInterval(-Double(3 - i) * 86_400)
        var record = BridgeTransferRecord(direction: .incoming, peerFingerprint: fingerprint, peerAlias: alias, files: [file], now: when)
        for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { record.transition(to: s, now: when.addingTimeInterval(5)) }
        b3Records.append(record)
    }
    let historyURL = bridgeDir.appendingPathComponent("transfer-history.json")
    let existing = (try? BridgeJSON.decoder().decode([BridgeTransferRecord].self, from: Data(contentsOf: historyURL))) ?? []
    try BridgeJSON.encoder().encode(existing + b3Records).write(to: historyURL)
    // B3-2) 모음 폴더에 같은 이름의 다른 파일(시나리오 H — 이름 충돌 → "IMG_002 (1).jpg")
    let conflictDir = archiveRoot.appendingPathComponent("주말 소풍")
    try fm.createDirectory(at: conflictDir, withIntermediateDirectories: true)
    try jpeg(conflictDir.appendingPathComponent("IMG_002.jpg"), capture: "2025:01:01 00:00:00", lat: 37.0, lon: 127.0, hue: 0.95)
    // 5) 아카이브 위치(QA 폴더 안) + 규칙 "어린이집"
    let store = try ArchiveStore(database: ArchiveDatabase(url: root.appendingPathComponent("NotchIsland/SmartArchive/archive.sqlite")))
    try store.setSetting("archive.root", archiveRoot.path)
    try store.saveRule(ArchiveRule(name: "어린이집", category: "Childcare",
                                   conditions: ArchiveRuleConditions(fileKinds: [.photo], filenamePattern: "KakaoTalk_*", sourceDevice: nil),
                                   template: "{root}/Family/{category}/{yyyy}/{yyyy-MM}", priority: 1))
    // B3-3) 이전 방식(연/월 폴더)으로 보관된 사진 3장 — 앱이 "이전 보관" 모음으로 연결(파일 이동 없음), 재배치 시험
    let legacyDir = archiveRoot.appendingPathComponent("사진/2026/2026-09")
    try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    for i in 1...3 {
        let url = legacyDir.appendingPathComponent(String(format: "가을소풍_%02d.jpg", i))
        try jpeg(url, capture: String(format: "2026:09:%02d 10:00:00", 10 + i), lat: 37.40, lon: 127.10, hue: 0.2 + CGFloat(i) * 0.1)
        var record = ArchiveStore.newRecord(for: ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent,
                                                                   size: Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0),
                                                                   addedAt: Date(), origin: alias, isDirectory: false))
        record.lifecycle = .archived
        record.archivePath = ArchivePaths.canonical(url)
        record.sha256 = try ArchiveHashing.sha256(of: url)
        try store.insert(record)
    }
    print("[seed] tray \(tray.path) archive \(archiveRoot.path) photos \(photoFiles.count) + B3 cross-session 3, legacy archived 3, conflict 1")
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "peer": try runPeer(data: URL(fileURLWithPath: args[2]), inbox: URL(fileURLWithPath: args[3]), port: UInt16(args[4]) ?? 53480,
                         alias: args.count > 5 ? args[5] : "Solid Pineapple")
case "seed":
    var peers: [(fingerprint: String, port: Int, alias: String)] = []
    var i = 3
    while i + 2 < args.count { peers.append((args[i], Int(args[i + 1]) ?? 53480, args[i + 2])); i += 3 }
    try seed(root: URL(fileURLWithPath: args[2]), peers: peers)
default: print("usage"); exit(64)
}
