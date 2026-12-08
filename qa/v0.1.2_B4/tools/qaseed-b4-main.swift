import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// v0.1.2 Build 4 — GUI QA용 합성 데이터(개인 데이터 없음). QA 데이터 폴더(NOTCH_QA_DATA_ROOT) 아래만 쓴다.
//   qaseed-b4 <qaRoot> [대량 그룹 수=1000] [운동회 장수=1500]
// 수신함(2026-11-04): 새 사진 4장 + 같은 바이트 재전송 1장(완전 동일) — 보관하면 보관 중 → Auto-Review → 완전 동일 자동 격리
// 모음 "주말 여행"(보관됨, 분석 전): 장면 12개 × 2~3장(원본·축소·약간 이동) + 단독 6장 — "중복 검사 시작"으로 분석 진행률·검토 대기·연속 검토
// 모음 "운동회(진행률 확인)"(보관됨, 분석 전): 2400×1800 단독 160장 — 분석 진행률 Glow 관찰용
// 모음 "검토 113"(보관됨, 분석 결과 스냅샷만): 113개 그룹 × 2~4장 — 시나리오 C 연속 검토
// 모음 "대량 검토"(보관됨, 분석 결과 스냅샷만): N개 그룹 × 3장(작은 JPEG) — 1,000+ 그룹 스크롤·확정·자동 진행. 이 모음은 "다시 분석"하지 않는다(실제 특징이 없음).

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let massGroups = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) ?? 1000 : 1000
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
    let sx = CGFloat(w) / 1200
    for _ in 0..<30 {
        ctx.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 0.7 + 0.3 * r()))
        let rect = CGRect(x: (r() * 1200 + shift) * sx, y: r() * CGFloat(h), width: (40 + r() * 260) * sx, height: (40 + r() * 260) * sx)
        if r() > 0.5 { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
    }
    return ctx.makeImage()!
}

func jpeg(_ url: URL, _ image: CGImage, capture: String?, scale: CGFloat = 1, quality: CGFloat = 0.85) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var img = image
    if scale != 1 {
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); img = c.makeImage()!
    }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
    if let capture { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: capture] }
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

let store = try ArchiveStore(database: ArchiveDatabase(url: root.appendingPathComponent("NotchIsland/SmartArchive/archive.sqlite")))
try store.setSetting("archive.root", archiveRoot.path)
// 실사용 업그레이드 경로와 같게 — B3 첫 실행에서 끝난 일회성 연결 표식
try store.setSetting(ArchiveStore.legacyCollectionsKey, "seed")
try store.setSetting(ArchiveStore.primaryBackfillKey, "seed")

let posix = DateFormatter(); posix.locale = Locale(identifier: "en_US_POSIX"); posix.dateFormat = "yyyy:MM:dd HH:mm:ss"

func archived(_ url: URL, collection: ArchiveCollection, capture: String?) throws -> ArchiveFileRecord {
    var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent,
                                                         size: Int64((try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0),
                                                         addedAt: Date(), origin: "Galaxy S25 Ultra", isDirectory: false))
    r.lifecycle = .archived
    r.archivePath = ArchivePaths.canonical(url)
    r.sha256 = try ArchiveHashing.sha256(of: url)
    r.metadata.captureDate = capture.flatMap(posix.date(from:))
    r.analysisState = .done
    try store.insert(r)
    try store.addMembers(collectionID: collection.id, fileIDs: [r.id])
    try store.applyAssignment(ArchiveAssignmentState(primaryCollectionID: collection.id), fileID: r.id)
    return r
}

// 1) 수신함 — 새 사진 4장 + 완전 동일 재전송 1장
let d4 = tray.appendingPathComponent("2026-11-04")
for i in 1...4 { try jpeg(d4.appendingPathComponent("IMG_40\(String(format: "%02d", i)).jpg"), scene(UInt64(400 + i)), capture: "2026:11:04 10:\(10 + i * 4):00") }
try fm.createDirectory(at: tray.appendingPathComponent("2026-11-03"), withIntermediateDirectories: true)
try fm.copyItem(at: d4.appendingPathComponent("IMG_4001.jpg"), to: tray.appendingPathComponent("2026-11-03/IMG_4001.jpg"))

// 2) 주말 여행 — 장면 12개 × 2~3장 + 단독 6장(분석 전)
let party = try store.createCollection(name: "주말 여행", archiveFolder: "주말 여행")
var partyCount = 0
for s in 0..<12 {
    let base = scene(UInt64(500 + s))
    let minute = String(format: "%02d", s * 4)
    let folder = archiveRoot.appendingPathComponent("주말 여행")
    let a = folder.appendingPathComponent("DOL_\(String(format: "%02d", s))_a.jpg")
    try jpeg(a, base, capture: "2026:10:25 12:\(minute):00")
    _ = try archived(a, collection: party, capture: "2026:10:25 12:\(minute):00")
    let b = folder.appendingPathComponent("DOL_\(String(format: "%02d", s))_b_small.jpg")
    try jpeg(b, base, capture: "2026:10:25 12:\(minute):01", scale: 0.5, quality: 0.7)
    _ = try archived(b, collection: party, capture: "2026:10:25 12:\(minute):01")
    partyCount += 2
    if s % 2 == 0 {
        let c = folder.appendingPathComponent("DOL_\(String(format: "%02d", s))_c_burst.jpg")
        try jpeg(c, scene(UInt64(500 + s), shift: 6), capture: "2026:10:25 12:\(minute):02")
        _ = try archived(c, collection: party, capture: "2026:10:25 12:\(minute):02")
        partyCount += 1
    }
    if s % 4 == 0 {   // 4장 그룹(시나리오 B: 다중 보존)
        let d = folder.appendingPathComponent("DOL_\(String(format: "%02d", s))_d_burst.jpg")
        try jpeg(d, scene(UInt64(500 + s), shift: 12), capture: "2026:10:25 12:\(minute):03")
        _ = try archived(d, collection: party, capture: "2026:10:25 12:\(minute):03")
        partyCount += 1
    }
}
for u in 0..<6 {
    let url = archiveRoot.appendingPathComponent("주말 여행/SOLO_\(u).jpg")
    try jpeg(url, scene(UInt64(900 + u)), capture: "2026:10:25 15:\(String(format: "%02d", u * 7)):00")
    _ = try archived(url, collection: party, capture: "2026:10:25 15:\(String(format: "%02d", u * 7)):00")
    partyCount += 1
}

// 2-b) 운동회(진행률 확인) — 2400×1800 단독 사진(분석 전, 기본 1500장). 분석이 10초 안팎 걸려 Glow 진행률(%)을 화면에서 볼 수 있다.
let sports = try store.createCollection(name: "운동회(진행률 확인)", archiveFolder: "운동회")
let sportsCount = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3]) ?? 1500 : 1500
for u in 0..<sportsCount {
    let url = archiveRoot.appendingPathComponent("운동회/RUN_\(String(format: "%04d", u)).jpg")
    let cap = "2026:10:10 \(String(format: "%02d", 9 + (u / 60) % 14)):\(String(format: "%02d", u % 60)):\(String(format: "%02d", (u / 840) % 60))"
    try jpeg(url, scene(UInt64(20_000 + u * 7), w: 2400, h: 1800), capture: cap, quality: 0.5)
    _ = try archived(url, collection: sports, capture: cap)
}

// 3) 검토용 스냅샷 모음 — N개 그룹 × 2~4장(작은 JPEG), 분석 결과 스냅샷만 저장(실제 특징 없음 → 이 모음은 "다시 분석"하지 않는다)
func snapshotCollection(_ name: String, folder: String, groupCount: Int, seedBase: UInt64) throws {
    let c = try store.createCollection(name: name, archiveFolder: folder)
    var groups: [ArchiveSimilarGroup] = []
    var firstCapture: [String: Date] = [:]
    let start = posix.date(from: "2026:01:01 09:00:00")!
    var files = 0
    for g in 0..<groupCount {
        var ids: [String] = []
        let size = 2 + g % 3
        let base = scene(seedBase + UInt64(g), w: 160, h: 120)
        for k in 0..<size {
            let url = archiveRoot.appendingPathComponent("\(folder)/G\(String(format: "%04d", g + 1))_\(k + 1).jpg")
            try jpeg(url, k == 0 ? base : scene(seedBase + UInt64(g), shift: CGFloat(k * 40), w: 160, h: 120), capture: nil)
            var r = try archived(url, collection: c, capture: nil)
            r.metadata.captureDate = start.addingTimeInterval(Double(g * 60 + k))
            try store.update(r)
            ids.append(r.id)
            files += 1
        }
        let key = ArchiveSimilarity.key(ids)
        groups.append(ArchiveSimilarGroup(key: key, kind: .similarScene, fileIDs: ids.sorted(), recommendedKeeperID: ids[0], reasons: ["QA 합성 그룹 — 근거 없음(직접 비교)"]))
        firstCapture[key] = start.addingTimeInterval(Double(g * 60))
    }
    try store.saveSimilarGroups(groups, collectionID: c.id, firstCapture: firstCapture)
    var summary = ArchiveReviewSummary()
    summary.analyzedFiles = files
    summary.similarGroups = groupCount
    try store.setReviewState(c.id, .suggestionsReady, trigger: "manual", version: ArchiveAutoReviewRunner.algorithmVersion, summary: summary)
}
try snapshotCollection("검토 113", folder: "검토 113", groupCount: 113, seedBase: 30_000)
try snapshotCollection("대량 검토", folder: "대량 검토", groupCount: massGroups, seedBase: 60_000)

print("[seed-b4] archive \(archiveRoot.path) · inbox 5 (exact re-send 1) · 주말 여행 \(partyCount) (scenes 12, 분석 전) · 운동회 \(sportsCount) · 검토 113 · 대량 검토 \(massGroups)그룹")
