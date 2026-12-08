import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// v0.1.2_B3 모음 규모 시험 — 생성 JPEG(9·10·11월, 장소 5곳, 세션 여러 개)를 한 모음으로 묶어 계획·보관·Undo까지 실제 파일로 잰다.
//   qacollect <workDir> 100 1000 3000
// 사용자 사진 없음. 파일 이름·내용은 출력하지 않는다(건수·시간·메모리만).

let args = CommandLine.arguments
let work = URL(fileURLWithPath: args[1])
let sizes = args.dropFirst(2).compactMap { Int($0) }
let fm = FileManager.default

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

func seconds(_ body: () throws -> Void) rethrows -> Double {
    let start = ProcessInfo.processInfo.systemUptime
    try body()
    return ProcessInfo.processInfo.systemUptime - start
}

func jpeg(_ url: URL, month: Int, day: Int, lat: Double?, lon: Double?) throws {
    let ctx = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: CGFloat(month) / 12, green: CGFloat(day) / 31, blue: 0.5, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: String(format: "2026:%02d:%02d 10:00:00", month, day)]]
    if let lat, let lon { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: lat, kCGImagePropertyGPSLatitudeRef: "N",
                                                                  kCGImagePropertyGPSLongitude: lon, kCGImagePropertyGPSLongitudeRef: "E"] }
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

let places: [(Double, Double)?] = [(37.5665, 126.9780), (33.4996, 126.5312), (35.1796, 129.0756), (37.2636, 127.0286), nil]
print("files  create  members  plan  archive(move)  verify  undo  footprint  result"); fflush(stdout)
for n in sizes {
    let dir = work.appendingPathComponent("n\(n)")
    try? fm.removeItem(at: dir)
    let tray = dir.appendingPathComponent("tray"), archiveRoot = dir.appendingPathComponent("Archive")
    try fm.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
    let store = try ArchiveStore(database: ArchiveDatabase(url: dir.appendingPathComponent("archive.sqlite")))
    var inbox: [ArchiveInboxFile] = []
    for i in 0..<n {
        let month = 9 + i % 3, day = 1 + (i / 3) % 28
        let session = tray.appendingPathComponent(String(format: "2026-%02d-%02d", month, day))   // 날짜 폴더 = 수신 세션
        try fm.createDirectory(at: session, withIntermediateDirectories: true)
        let url = session.appendingPathComponent(String(format: "IMG_%05d.jpg", i))
        let place = places[i % places.count]
        try jpeg(url, month: month, day: day, lat: place?.0, lon: place?.1)
        inbox.append(ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: 2000, addedAt: Date(),
                                      origin: "Galaxy", isDirectory: false))
    }
    try store.syncInbox(inbox, root: ArchivePaths.directory(tray))
    let ids = try store.inboxFiles().map(\.id)
    var collection: ArchiveCollection?
    var members: [ArchiveFileRecord] = []
    var plan: ArchiveCollectionPlan?
    let tCreate = try seconds { collection = try store.createCollection(name: "주말 소풍", fileIDs: ids) }
    let c = collection!
    let tMembers = try seconds { members = try store.members(of: c.id) }
    let tPlan = seconds { plan = ArchiveCollectionPlanner.plan(collection: c, members: members, root: ArchivePaths.directory(archiveRoot), options: .init(), otherFolders: [:]) }
    let mover = ArchiveMover(store: store)
    let batch = UUID().uuidString
    var failures = 0
    let tArchive = seconds { failures = mover.archive(plan!.requests, batchID: batch).filter { $0.error != nil }.count }
    var inFolder = 0
    let tVerify = try seconds {
        let folder = archiveRoot.appendingPathComponent("주말 소풍").path
        inFolder = try fm.contentsOfDirectory(atPath: folder).count
        _ = ArchiveFinder.collectionTarget(c, members: try store.members(of: c.id), root: ArchivePaths.directory(archiveRoot))
    }
    var undone = 0
    let tUndo = seconds { undone = mover.undo(batchID: batch).filter { $0.error == nil }.count }
    // 분석(EXIF 추출) 없이 등록만 하므로 촬영 월은 날짜 폴더(세션) 이름에서 센다.
    let months = Set(inbox.compactMap { Int((($0.path as NSString).deletingLastPathComponent as NSString).lastPathComponent.split(separator: "-")[1]) })
    print(String(format: "%5d  %6.3f  %7.3f  %5.3f  %13.2f  %6.3f  %5.2f  %6.0f MB  moved %d · 실패 %d · 폴더 1개에 %d · Undo %d · 월 %@ · 세션 %d",
                 n, tCreate, tMembers, tPlan, tArchive, tVerify, tUndo, footprintMB(), plan!.moving.count, failures, inFolder, undone,
                 months.sorted().map(String.init).joined(separator: ",") as NSString, Set(inbox.map { ($0.path as NSString).deletingLastPathComponent }).count))
    fflush(stdout)
}
