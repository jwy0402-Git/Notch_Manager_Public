import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// v0.1.2_B3 동일 빌드 수리 — GUI QA용 합성 데이터(개인 데이터 없음). 보관 위치는 QA 폴더 안(설정 archive.root)이다.
//   qaseed-repair <qaRoot>
// 만드는 것:
//   · 이전 방식으로 보관된 사진: 사진/2026/2026-09(6장, 서울·제주 GPS) · 사진/2026/2026-11(3장, 부산·GPS 없음)
//     → 앱 첫 실행 때 "이전 보관" 모음 2개 + 물리 모음 연결(파일 이동 없음)
//   · 빈 사용자 모음 "주말 여행"(실사용 상태와 같은 모양)
//   · 모음 "가족"(보관 폴더 가족/)에 이전 보관 사진과 같은 이름·다른 내용의 파일(충돌 시험)
//   · DB에 없는 파일 사진/2026/2026-09/메모.txt(이름 바꾸기·이동 때 그대로 남아야 함)
//   · 수신함 사진 2장

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
let tray = root.appendingPathComponent("NotchIsland/FileTray")
let archiveRoot = root.appendingPathComponent("Archive")
try fm.createDirectory(at: tray, withIntermediateDirectories: true)
try fm.createDirectory(at: archiveRoot, withIntermediateDirectories: true)

func jpeg(_ url: URL, capture: String, lat: Double?, lon: Double?, hue: CGFloat) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: hue, green: 1 - hue, blue: 0.55, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.7)); ctx.fill(CGRect(x: 40 + hue * 200, y: 60, width: 60, height: 60))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: capture]]
    if let lat, let lon {
        props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: lat, kCGImagePropertyGPSLatitudeRef: "N",
                                                kCGImagePropertyGPSLongitude: lon, kCGImagePropertyGPSLongitudeRef: "E"]
    }
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

let store = try ArchiveStore(database: ArchiveDatabase(url: root.appendingPathComponent("NotchIsland/SmartArchive/archive.sqlite")))
try store.setSetting("archive.root", archiveRoot.path)

func archived(_ url: URL, capture: String, lat: Double?, lon: Double?) throws -> String {
    var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent,
                                                         size: Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0),
                                                         addedAt: Date(), origin: "Galaxy S25 Ultra", isDirectory: false))
    r.lifecycle = .archived
    r.archivePath = ArchivePaths.canonical(url)
    r.sha256 = try ArchiveHashing.sha256(of: url)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
    r.metadata.captureDate = f.date(from: capture)
    r.metadata.latitude = lat; r.metadata.longitude = lon
    r.analysisState = .done
    try store.insert(r)
    return r.id
}

let sept = archiveRoot.appendingPathComponent("사진/2026/2026-09")
let places: [(Double, Double)] = [(37.5665, 126.9780), (33.4996, 126.5312)]
for i in 1...6 {
    let p = places[i % 2]
    let url = sept.appendingPathComponent(String(format: "IMG_%04d.jpg", 900 + i))
    try jpeg(url, capture: String(format: "2026:09:%02d 10:%02d:00", 3 + i, i), lat: p.0, lon: p.1, hue: CGFloat(i) / 8)
    _ = try archived(url, capture: String(format: "2026:09:%02d 10:%02d:00", 3 + i, i), lat: p.0, lon: p.1)
}
try Data("DB에 없는 메모 — 옮기지 않아야 함".utf8).write(to: sept.appendingPathComponent("메모.txt"))
let nov = archiveRoot.appendingPathComponent("사진/2026/2026-11")
for i in 1...3 {
    let url = nov.appendingPathComponent(String(format: "IMG_%04d.jpg", 1100 + i))
    let gps: (Double, Double)? = i == 3 ? nil : (35.1796, 129.0756)
    try jpeg(url, capture: String(format: "2026:11:%02d 09:00:00", i), lat: gps?.0, lon: gps?.1, hue: 0.6 + CGFloat(i) / 10)
    _ = try archived(url, capture: String(format: "2026:11:%02d 09:00:00", i), lat: gps?.0, lon: gps?.1)
}

// 이름 충돌: 가족/IMG_0901.jpg(다른 내용, DB에 등록된 가족 모음 보관 파일)
let family = archiveRoot.appendingPathComponent("가족")
let clash = family.appendingPathComponent("IMG_0901.jpg")
try jpeg(clash, capture: "2025:05:05 12:00:00", lat: 37.0, lon: 127.0, hue: 0.95)
let clashID = try archived(clash, capture: "2025:05:05 12:00:00", lat: 37.0, lon: 127.0)
let familyCollection = try store.createCollection(name: "가족", fileIDs: [clashID], archiveFolder: "가족")
try store.applyAssignment(ArchiveAssignmentState(primaryCollectionID: familyCollection.id), fileID: clashID)
_ = try store.createCollection(name: "주말 여행")

// 수신함 사진 2장(오늘 받은 폴더)
let today = tray.appendingPathComponent(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate]))
for i in 1...2 {
    try jpeg(today.appendingPathComponent("KakaoTalk_2026110\(i).jpg"), capture: "2026:11:0\(i) 18:00:00", lat: 37.4, lon: 127.1, hue: 0.33 * CGFloat(i))
}
print("[seed] archive \(archiveRoot.path) legacy 9 (2026-09 6 · 2026-11 3) · family 1 · empty collection 1 · inbox 2 · stray file 1")
