import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// v0.1.2_B3 수리 2차 — GUI QA용 합성 데이터(개인 데이터 없음). QA 데이터 폴더(NOTCH_QA_DATA_ROOT) 아래만 쓴다.
//   qaseed-r2 <qaRoot>
// 수신함(2026-11-03): 오전 서울 4장 · 오후 서울 3장 · 11-04 부산 3장, 같은 바이트 재전송 2장(완전 동일), 크기만 줄인 유사본 1장 · 촬영일 없는 사진 1장
// 모음 "주말 여행"(보관 폴더 있음): 보관된 사진 3장 + Ghost(REMOVED 레코드, 같은 내용 보관본 있음) 1건
// 모음 "가족"(보관 폴더 있음): 보관 사진 1장(이름 충돌 시험: 수신함 IMG_3001.jpg와 같은 이름·다른 내용)

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
let tray = root.appendingPathComponent("NotchIsland/FileTray")
let archiveRoot = root.appendingPathComponent("Archive")
try fm.createDirectory(at: tray, withIntermediateDirectories: true)
try fm.createDirectory(at: archiveRoot, withIntermediateDirectories: true)

func scene(_ seed: UInt64, shift: CGFloat = 0, w: Int = 1200, h: Int = 900) -> CGImage {
    var rng = seed
    func r() -> CGFloat { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(rng >> 33) / CGFloat(1 << 31) }
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(red: r(), green: r(), blue: r(), alpha: 1), CGColor(red: r(), green: r(), blue: r(), alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    for _ in 0..<30 {
        ctx.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 0.7 + 0.3 * r()))
        let rect = CGRect(x: r() * CGFloat(w) + shift, y: r() * CGFloat(h), width: 40 + r() * 260, height: 40 + r() * 260)
        if r() > 0.5 { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
    }
    return ctx.makeImage()!
}

func jpeg(_ url: URL, _ image: CGImage, capture: String?, gps: (Double, Double)?, scale: CGFloat = 1) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var img = image
    if scale != 1 {
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); img = c.makeImage()!
    }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
    if let capture { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: capture] }
    if let gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: gps.0, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: gps.1, kCGImagePropertyGPSLongitudeRef: "E"] }
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

let store = try ArchiveStore(database: ArchiveDatabase(url: root.appendingPathComponent("NotchIsland/SmartArchive/archive.sqlite")))
try store.setSetting("archive.root", archiveRoot.path)
// 실사용 업그레이드 경로와 같게 — B3 첫 실행에서 끝난 일회성 연결 표식(없으면 사용자 모음 폴더도 "이전 보관"으로 다시 연결된다)
try store.setSetting(ArchiveStore.legacyCollectionsKey, "seed")
try store.setSetting(ArchiveStore.primaryBackfillKey, "seed")
let seoul = (37.5665, 126.9780), busan = (35.1796, 129.0756)
let d3 = tray.appendingPathComponent("2026-11-03"), d4 = tray.appendingPathComponent("2026-11-04")
for i in 1...4 { try jpeg(d3.appendingPathComponent("IMG_30\(String(format: "%02d", i)).jpg"), scene(UInt64(100 + i)), capture: "2026:11:01 09:\(10 + i * 5):00", gps: seoul) }
for i in 5...7 { try jpeg(d3.appendingPathComponent("IMG_30\(String(format: "%02d", i)).jpg"), scene(UInt64(100 + i)), capture: "2026:11:01 15:\(10 + i * 3):00", gps: seoul) }
for i in 8...10 { try jpeg(d4.appendingPathComponent("IMG_30\(String(format: "%02d", i)).jpg"), scene(UInt64(100 + i)), capture: "2026:11:02 11:\(10 + i * 2):00", gps: busan) }
try fm.copyItem(at: d3.appendingPathComponent("IMG_3001.jpg"), to: d4.appendingPathComponent("IMG_3001.jpg"))   // 완전 동일 재전송
try fm.copyItem(at: d3.appendingPathComponent("IMG_3005.jpg"), to: d4.appendingPathComponent("IMG_3005.jpg"))
try jpeg(d4.appendingPathComponent("IMG_3006_small.jpg"), scene(106), capture: "2026:11:01 15:28:00", gps: nil, scale: 0.5)            // 유사본(크기만 다름)
try jpeg(d4.appendingPathComponent("KakaoTalk_20261102.jpg"), scene(200), capture: nil, gps: nil)                                     // 촬영일 없음

func archived(_ url: URL, collection: ArchiveCollection, capture: String) throws -> ArchiveFileRecord {
    var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent,
                                                         size: Int64((try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0),
                                                         addedAt: Date(), origin: "Galaxy S25 Ultra", isDirectory: false))
    r.lifecycle = .archived
    r.archivePath = ArchivePaths.canonical(url)
    r.sha256 = try ArchiveHashing.sha256(of: url)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
    r.metadata.captureDate = f.date(from: capture)
    r.analysisState = .done
    try store.insert(r)
    try store.addMembers(collectionID: collection.id, fileIDs: [r.id])
    try store.applyAssignment(ArchiveAssignmentState(primaryCollectionID: collection.id), fileID: r.id)
    return r
}
let party = try store.createCollection(name: "주말 여행", archiveFolder: "주말 여행")
var partyIDs: [String] = []
for i in 1...3 {
    let url = archiveRoot.appendingPathComponent("주말 여행/DOL_\(i).jpg")
    try jpeg(url, scene(UInt64(300 + i)), capture: "2026:10:2\(i) 12:00:00", gps: seoul)
    partyIDs.append(try archived(url, collection: party, capture: "2026:10:2\(i) 12:00:00").id)
}
// Ghost: 같은 내용(DOL_1)으로 받았다가 이전 빌드의 ✕로 영구 삭제된 레코드가 모음 소속으로 남은 상태
let ghostPath = d3.appendingPathComponent("DOL_1.jpg")
var ghost = ArchiveStore.newRecord(for: ArchiveInboxFile(path: ArchivePaths.canonical(ghostPath), name: "DOL_1.jpg", size: 1000, addedAt: Date(), origin: "Galaxy S25 Ultra", isDirectory: false))
ghost.lifecycle = .removed; ghost.locationStatus = .missing; ghost.currentPath = nil
ghost.sha256 = try ArchiveHashing.sha256(of: archiveRoot.appendingPathComponent("주말 여행/DOL_1.jpg"))
try store.insert(ghost)
try store.addMembers(collectionID: party.id, fileIDs: [ghost.id])
let family = try store.createCollection(name: "가족", archiveFolder: "가족")
let clash = archiveRoot.appendingPathComponent("가족/IMG_3001.jpg")
try jpeg(clash, scene(999), capture: "2025:05:05 12:00:00", gps: nil)
_ = try archived(clash, collection: family, capture: "2025:05:05 12:00:00")
print("[seed-r2] archive \(archiveRoot.path) · inbox 14 (exact re-send 2 · similar 1 · no-date 1) · 주말 여행 3 + ghost 1 · 가족 1")
