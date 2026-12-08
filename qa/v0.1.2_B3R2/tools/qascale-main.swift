import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// v0.1.2_B3 수리 2차 — 대량 시험(합성 데이터만): 수신 N개 → 모음 지정 → 보관(저널) → Auto-Review(완전 동일 격리·특징·유사·세부 분류) → 정합성 점검.
//   qascale <작업 폴더> <N> [vision=1]
// 약 5%는 같은 바이트의 재전송(완전 동일), 나머지는 서로 다른 합성 사진. 촬영 시각은 3일에 걸쳐 분포.

let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let n = Int(CommandLine.arguments[2]) ?? 100
let vision = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] == "1" : true
let fm = FileManager.default
try? fm.removeItem(at: work)
let tray = work.appendingPathComponent("tray"), root = work.appendingPathComponent("Archive")
try fm.createDirectory(at: tray, withIntermediateDirectories: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)

func jpeg(_ url: URL, seed: Int) throws {
    var rng = UInt64(seed) &* 2654435761
    func r() -> CGFloat { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(rng >> 33) / CGFloat(1 << 31) }
    let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
    for _ in 0..<12 { ctx.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 1)); ctx.fillEllipse(in: CGRect(x: r() * 300, y: r() * 220, width: 20 + r() * 120, height: 20 + r() * 120)) }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

var t = Date()
func lap(_ label: String) { print(String(format: "  %@ %.2fs", label, Date().timeIntervalSince(t))); t = Date() }
let duplicates = max(1, n / 20)
var files: [ArchiveInboxFile] = []
let day = tray.appendingPathComponent("2026-11-03")
try fm.createDirectory(at: day, withIntermediateDirectories: true)
for i in 0..<(n - duplicates) {
    let url = day.appendingPathComponent(String(format: "IMG_%05d.jpg", i))
    try jpeg(url, seed: i)
    files.append(ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: Int64((try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0), addedAt: Date(), origin: "Galaxy", isDirectory: false))
}
let again = tray.appendingPathComponent("2026-11-04")
try fm.createDirectory(at: again, withIntermediateDirectories: true)
for i in 0..<duplicates {
    let src = day.appendingPathComponent(String(format: "IMG_%05d.jpg", i)), dst = again.appendingPathComponent(String(format: "IMG_%05d.jpg", i))
    try fm.copyItem(at: src, to: dst)
    files.append(ArchiveInboxFile(path: ArchivePaths.canonical(dst), name: dst.lastPathComponent, size: Int64((try fm.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.intValue ?? 0), addedAt: Date(), origin: "Galaxy", isDirectory: false))
}
print("[scale] N=\(n) (exact re-sends \(duplicates)) vision=\(vision)")
lap("generate")
let store = try ArchiveStore(database: ArchiveDatabase(url: work.appendingPathComponent("archive.sqlite")))
let mover = ArchiveMover(store: store)
try store.syncInbox(files, root: ArchivePaths.directory(tray))
let records = try store.inboxFiles()
for (i, var r) in records.enumerated() {
    r.sha256 = try ArchiveHashing.sha256(of: URL(fileURLWithPath: r.currentPath!))
    r.metadata.captureDate = Date(timeIntervalSince1970: 1_788_000_000 + Double(i % 3) * 86_400 + Double(i) * 37)
    try store.update(r)
}
lap("register+hash")
let c = try store.createCollection(name: "대량 시험", fileIDs: records.map(\.id), archiveFolder: "대량 시험")
let collection = try store.collection(id: c.id)!
let plan = ArchiveCollectionPlanner.plan(collection: collection, members: try store.members(of: c.id), root: ArchivePaths.directory(root), options: .init(), otherFolders: [:],
                                         primaryByFile: try store.primaryCollectionIDs())
lap("plan(dry run) moving \(plan.moving.count)")
let outcomes = try ArchiveReclassifyExecutor.store(plan, collection: collection, store: store, mover: mover)
lap("archive(journal) failed \(outcomes.filter { $0.error != nil }.count)")
var options = ArchiveAutoReviewRunner.Options(); options.trigger = "archive"; options.visionPrint = vision
let summary = ArchiveAutoReviewRunner.run(collectionID: c.id, store: store, mover: mover, root: ArchivePaths.directory(root), options: options)
lap("auto-review")
print("  summary exactGroups \(summary?.exactGroups ?? -1) · quarantined \(summary?.exactQuarantined ?? -1) · held \(summary?.exactHeld ?? -1) · analyzed \(summary?.analyzedFiles ?? -1) · new \(summary?.newFiles ?? -1) · similar \(summary?.similarGroups ?? -1) · subgroup methods \(summary?.subgroupMethods ?? -1)")
let rerun = ArchiveAutoReviewRunner.run(collectionID: c.id, store: store, mover: mover, root: ArchivePaths.directory(root), options: options)
lap("auto-review rerun (incremental, new \(rerun?.newFiles ?? -1))")
// 정합성: 모든 레코드의 위치 = 디스크, 디스크 파일 수 = N, 보관함 항목 경로 존재, 진행 중 작업 0
let all = try store.files(where: "1")
let archived = all.filter { $0.lifecycle == .archived }, quarantined = all.filter { $0.lifecycle == .quarantined }
let missing = (archived + quarantined).filter { !fm.fileExists(atPath: $0.currentPath ?? "") }.count
let onDisk = (fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jpg") }.count
let trayLeft = (fm.enumerator(atPath: tray.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".jpg") }.count
print("  check archived \(archived.count) · quarantined \(quarantined.count) · missing \(missing) · files on disk \(onDisk) (expected \(n)) · tray left \(trayLeft) · active ops \(try store.activeOperationFileIDs().count)")
print("  RESULT \(missing == 0 && onDisk == n && quarantined.count == duplicates && archived.count == n - duplicates && trayLeft == 0 ? "PASS" : "FAIL")")
