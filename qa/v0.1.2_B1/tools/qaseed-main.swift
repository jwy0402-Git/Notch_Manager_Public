import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// QA 도구 (v0.1.2_B1) — 개인 데이터 없이 GUI 검증을 하기 위한 합성 환경.
//   qaseed peer <dataDir> <inboxDir> <port>   NotchBridge 테스트 피어(Core 엔진, 자동 수락). 지문을 출력한다.
//   qaseed seed <qaRoot> <peerFingerprint> <peerPort>   합성 트레이·송수신 기록·신뢰 기기·아카이브 설정/규칙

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

func runPeer(data: URL, inbox: URL, port: UInt16) throws -> Never {
    var config = BridgeServiceConfiguration(alias: "Galaxy S25 Ultra", deviceModel: "SM-S938N", dataDirectory: data, destinationRoot: inbox)
    config.ports = [port]
    config.discoveryEnabled = false
    let delegate = PeerDelegate()
    let identity = BridgeFileIdentityStore(directory: data.appendingPathComponent("Identity"), secrets: BridgeMemorySecretStore())
    let service = BridgeService(configuration: config, identityProvider: identity, delegate: delegate)
    delegate.service = service
    try service.start()
    print("[peer] fingerprint \(service.snapshot.localFingerprint) port \(port)"); fflush(stdout)
    while true { RunLoop.main.run(until: Date().addingTimeInterval(1)) }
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

func seed(root: URL, fingerprint: String, port: Int) throws {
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
    var incoming = BridgeTransferRecord(direction: .incoming, peerFingerprint: fingerprint, peerAlias: "Galaxy S25 Ultra", files: photoFiles, now: old)
    for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { incoming.transition(to: s, now: old.addingTimeInterval(90)) }
    let pdfURL = today.appendingPathComponent("견적서_2026-11.pdf")
    var outgoing = BridgeTransferRecord(direction: .outgoing, peerFingerprint: fingerprint, peerAlias: "Galaxy S25 Ultra",
                                        files: [BridgeTransferFile(fileName: pdfURL.lastPathComponent, size: 2000, sha256: nil, path: pdfURL.path,
                                                                   mimeType: "application/pdf")], now: Date().addingTimeInterval(-3600))
    for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { outgoing.transition(to: s, now: Date().addingTimeInterval(-3500)) }
    var failed = BridgeTransferRecord(direction: .incoming, peerFingerprint: fingerprint, peerAlias: "Galaxy S25 Ultra",
                                      files: [BridgeTransferFile(fileName: "clip_0001.mp4", size: 52_000_000, sha256: nil, path: nil, mimeType: "video/mp4")],
                                      now: Date().addingTimeInterval(-86_400 * 2))
    for s in [BridgeTransferState.queued, .transferring] { failed.transition(to: s, now: Date().addingTimeInterval(-86_400 * 2)) }
    failed.transition(to: .failed, error: .transferInterrupted, now: Date().addingTimeInterval(-86_400 * 2 + 60))
    try BridgeJSON.encoder().encode([outgoing, failed, incoming]).write(to: bridgeDir.appendingPathComponent("transfer-history.json"))
    // 4) 신뢰 기기 = 테스트 피어
    let trusted = [BridgeTrustedDevice(fingerprint: fingerprint, alias: "Galaxy S25 Ultra", deviceModel: "SM-S938N", deviceType: nil,
                                       lastAddress: "127.0.0.1", lastPort: port, trustedAt: Date())]
    try BridgeJSON.encoder().encode(trusted).write(to: bridgeDir.appendingPathComponent("trusted-devices.json"))
    // 5) 아카이브 위치(QA 폴더 안) + 규칙 "어린이집"
    let store = try ArchiveStore(database: ArchiveDatabase(url: root.appendingPathComponent("NotchIsland/SmartArchive/archive.sqlite")))
    try store.setSetting("archive.root", archiveRoot.path)
    try store.saveRule(ArchiveRule(name: "어린이집", category: "Childcare",
                                   conditions: ArchiveRuleConditions(fileKinds: [.photo], filenamePattern: "KakaoTalk_*", sourceDevice: "S25"),
                                   template: "{root}/Family/{category}/{yyyy}/{yyyy-MM}", priority: 1))
    print("[seed] tray \(tray.path) archive \(archiveRoot.path) photos \(photoFiles.count)")
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "peer": try runPeer(data: URL(fileURLWithPath: args[2]), inbox: URL(fileURLWithPath: args[3]), port: UInt16(args[4]) ?? 53480)
case "seed": try seed(root: URL(fileURLWithPath: args[2]), fingerprint: args[3], port: Int(args[4]) ?? 53480)
default: print("usage"); exit(64)
}
