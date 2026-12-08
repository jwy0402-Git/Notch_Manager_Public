import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

// v0.1.2_B2 대량 처리 시험 — 생성한 실제 JPEG 3,000장(개인 사진 없음)으로 Core 파이프라인 전체를 잰다.
//   qabulk <workDir> [count] [diskImageMount]
// 등록 → 분석(메타데이터·SHA-256, 동시 2) → Quick Look 썸네일 → 중복·분류 제안 → 승인 이동 → 검색 색인 → 위치 확인 → Undo
// → 중단 지점 6곳 복구 → (선택) 다른 볼륨(디스크 이미지) 이동·Undo. 파일 이름·내용은 출력하지 않는다(건수·시간만).

let args = CommandLine.arguments
let work = URL(fileURLWithPath: args[1])
let count = args.count > 2 ? Int(args[2]) ?? 3000 : 3000
let externalMount = args.count > 3 ? URL(fileURLWithPath: args[3]) : nil
let fm = FileManager.default
let tray = work.appendingPathComponent("tray", isDirectory: true)
let archiveRoot = work.appendingPathComponent("archive", isDirectory: true)

// MARK: 계측

func usageNow() -> (cpu: Double, maxRSS: Int) {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    return (cpu, Int(u.ru_maxrss) / 1_048_576)   // macOS: bytes
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

var peakFootprint = 0.0
let sampler = DispatchSource.makeTimerSource(queue: .global())
sampler.schedule(deadline: .now(), repeating: .milliseconds(100))
sampler.setEventHandler { peakFootprint = max(peakFootprint, footprintMB()) }
sampler.resume()

var report: [String] = []
func stage(_ name: String, items: Int, _ body: () throws -> String) rethrows {
    let start = Date(), cpu0 = usageNow().cpu
    let note = try body()
    let wall = Date().timeIntervalSince(start), cpu = usageNow().cpu - cpu0
    let line = String(format: "%-28@ %7.2fs  %8.1f files/s  CPU %5.0f%%  %@", name as NSString, wall, Double(items) / max(wall, 0.0001),
                      cpu / max(wall, 0.0001) * 100, note as NSString)
    print(line); fflush(stdout); report.append(line)
}

func asyncStage(_ name: String, items: Int, _ body: @escaping () async throws -> String) {
    let sema = DispatchSemaphore(value: 0)
    var result: Result<String, Error> = .success("")
    let start = Date(), cpu0 = usageNow().cpu
    Task { do { result = .success(try await body()) } catch { result = .failure(error) }; sema.signal() }
    sema.wait()
    let wall = Date().timeIntervalSince(start), cpu = usageNow().cpu - cpu0
    let note = (try? result.get()) ?? "오류 \(String(describing: result))"
    let line = String(format: "%-28@ %7.2fs  %8.1f files/s  CPU %5.0f%%  %@", name as NSString, wall, Double(items) / max(wall, 0.0001),
                      cpu / max(wall, 0.0001) * 100, note as NSString)
    print(line); fflush(stdout); report.append(line)
}

// MARK: 데이터 생성 (생성 이미지 — 결정적 난수)

struct Seeded { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state } }
var seeded = Seeded(state: 20261102)
func rand(_ n: Int) -> Int { Int(seeded.next() >> 33) % n }

func writeJPEG(_ url: URL, width: Int, height: Int, hue: CGFloat, exif: (String, String)?, gps: (Double, Double)?) throws {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: hue, green: 0.5, blue: 1 - hue, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for i in 0..<6 {
        ctx.setFillColor(CGColor(red: CGFloat(rand(100)) / 100, green: CGFloat(rand(100)) / 100, blue: CGFloat(i) / 6, alpha: 0.8))
        ctx.fillEllipse(in: CGRect(x: rand(max(width - 40, 1)), y: rand(max(height - 40, 1)), width: 20 + rand(width / 3 + 1), height: 20 + rand(height / 3 + 1)))
    }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
    if let exif { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: exif.0, "OffsetTimeOriginal" as CFString: exif.1] }
    if let gps {
        props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: abs(gps.0), kCGImagePropertyGPSLatitudeRef: gps.0 >= 0 ? "N" : "S",
                                                kCGImagePropertyGPSLongitude: abs(gps.1), kCGImagePropertyGPSLongitudeRef: gps.1 >= 0 ? "E" : "W"]
    }
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "jpeg", code: 1) }
}

struct Profile { var exif = 0, noExif = 0, gps = 0, korean = 0, duplicate = 0, corrupt = 0, large = 0, sameTime = 0 }
var profile = Profile()

func generate() throws -> [URL] {
    try? fm.removeItem(at: work)
    let day = tray.appendingPathComponent("2026-11-02", isDirectory: true)
    try fm.createDirectory(at: day, withIntermediateDirectories: true)
    try fm.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
    let places: [(Double, Double)] = [(37.5665, 126.9780), (37.4979, 127.0276), (33.4996, 126.5312), (35.1796, 129.0756), (37.2636, 127.0286)]
    var urls: [URL] = []
    var originals: [URL] = []
    for i in 0..<count {
        let session = i / 60                    // 60장씩 같은 날·같은 장소 묶음(촬영 세션)
        let place = places[session % places.count]
        let pattern = i % 10
        let name: String
        switch pattern {
        case 0, 1: name = String(format: "어린이집_소풍_%04d.jpg", i); profile.korean += 1
        case 2, 3: name = String(format: "KakaoTalk_202610%02d_%06d%03d.jpg", 1 + session % 28, 100_000 + i, i % 1000)
        case 4: name = String(format: "Screenshot_202610%02d-%06d.jpg", 1 + session % 28, i)
        case 5, 6: name = String(format: "IMG_%04d.jpg", i)
        case 7: name = String(format: "DSC%05d.jpg", i)
        default: name = String(format: "202610%02d_%02d%02d%02d.jpg", 1 + session % 28, 9 + (i / 3600) % 10, (i / 60) % 60, i % 60)
        }
        let url = day.appendingPathComponent(name)
        if i % 100 == 99 {   // 손상 파일 30개
            try Data((0..<1500).map { UInt8(($0 * 31 + i) % 256) }).write(to: url); profile.corrupt += 1
        } else if i % 20 == 19, let source = originals.last {   // 완전 중복(같은 바이트, 다른 이름) 150개
            try fm.copyItem(at: source, to: url); profile.duplicate += 1
        } else {
            let large = i % 60 == 0
            let (w, h) = large ? (2400, 1800) : [(320, 240), (640, 480), (480, 640), (160, 120)][i % 4]
            if large { profile.large += 1 }
            let minute = (i % 60) / (i % 7 == 0 ? 60 : 1)   // 일부는 같은 시각
            if i % 7 == 0 { profile.sameTime += 1 }
            let exif: (String, String)? = i % 5 == 4 ? nil : (String(format: "2026:10:%02d %02d:%02d:%02d", 1 + session % 28, 9 + minute / 60, minute % 60, (i * 13) % 60), "+09:00")
            exif == nil ? (profile.noExif += 1) : (profile.exif += 1)
            let gps: (Double, Double)? = i % 3 == 2 ? nil : (place.0 + Double(rand(100)) * 0.00001, place.1 + Double(rand(100)) * 0.00001)
            if gps != nil { profile.gps += 1 }
            try writeJPEG(url, width: w, height: h, hue: CGFloat(i % 50) / 50, exif: exif, gps: gps)
            originals.append(url)
        }
        urls.append(url)
    }
    return urls
}

// MARK: 실행

var urls: [URL] = []
try stage("0. 생성(측정 제외 참고)", items: count) {
    urls = try generate()
    let bytes = urls.reduce(Int64(0)) { $0 + Int64((try? fm.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
    return "총 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) · EXIF \(profile.exif)/없음 \(profile.noExif) · GPS \(profile.gps) · 한글 \(profile.korean) · 중복 \(profile.duplicate) · 손상 \(profile.corrupt) · 대형 \(profile.large) · 같은 시각 \(profile.sameTime)"
}

let dbURL = work.appendingPathComponent("archive.sqlite")
let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
let root = ArchivePaths.directory(tray)
try store.setSetting("archive.root", archiveRoot.path)

try stage("1. 등록(syncInbox)", items: count) {
    let files = urls.map { url -> ArchiveInboxFile in
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .addedToDirectoryDateKey])
        return ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: Int64(v?.fileSize ?? 0),
                                addedAt: v?.creationDate ?? Date(), origin: nil, isDirectory: false, addedToDirectoryAt: v?.addedToDirectoryDate)
    }
    let r = try store.syncInbox(files, root: root)
    return "등록 \(r.inserted)"
}

asyncStage("2. 분석(메타데이터+SHA, 동시 2)", items: count) {
    let pending = try store.pendingAnalysis(limit: count)
    var index = 0
    let lock = NSLock()
    func nextRecord() -> ArchiveFileRecord? { lock.lock(); defer { lock.unlock() }; guard index < pending.count else { return nil }; index += 1; return pending[index - 1] }
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<2 {
            group.addTask {
                while let record = nextRecord() {
                    let url = URL(fileURLWithPath: record.currentPath!)
                    let metadata = await ArchiveMetadataExtractor.extract(from: url)
                    let sha = try? ArchiveHashing.sha256(of: url)
                    let unreadable = metadata.width == nil && metadata.ext == "jpg"
                    try? store.saveAnalysis(id: record.id, metadata: metadata, sha256: sha, quickHash: nil,
                                            error: unreadable ? "image unreadable" : nil)
                }
            }
        }
    }
    let done = try store.files(where: "analysis_state = 'done'").count
    let failed = try store.files(where: "analysis_state = 'failed'").count
    let withCapture = try store.files(where: "capture_date IS NOT NULL").count
    let withGPS = try store.files(where: "gps_lat IS NOT NULL").count
    return "성공 \(done) · 실패 \(failed)(손상) · 촬영시각 \(withCapture) · GPS \(withGPS)"
}

asyncStage("3. Quick Look 썸네일(56px)", items: count) {
    var ok = 0, fallback = 0
    let generator = QLThumbnailGenerator.shared
    for url in urls {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 28, height: 28), scale: 2, representationTypes: .thumbnail)
        if (try? await generator.generateBestRepresentation(for: request)) != nil { ok += 1 } else { fallback += 1 }
    }
    return "썸네일 \(ok) · 아이콘 대체 \(fallback)"
}

var proposals: [ArchiveProposal] = []
try stage("4. 중복·분류 제안", items: count) {
    let inbox = try store.inboxFiles()
    proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: inbox, rules: try store.rules(), root: archiveRoot.path))
    let covered = Set(proposals.flatMap { $0.items.map(\.fileID) }).count
    let kinds = Dictionary(grouping: proposals, by: { "\($0.kind)" }).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
    return "제안 \(proposals.count)건 · 대상 \(covered)/\(inbox.count) (\(String(format: "%.1f", Double(covered) / Double(max(inbox.count, 1)) * 100))%) · \(kinds)"
}

// 검색 색인 — 3,000장을 Galaxy에서 받은 것처럼 이력에 넣는다(이동 후 위치 반영 확인용).
try stage("5. 이력·검색 색인(수신 기록)", items: count) {
    let files = try store.inboxFiles().map { BridgeTransferFile(fileName: $0.fileName, size: $0.size, sha256: $0.sha256, path: $0.currentPath, mimeType: "image/jpeg") }
    var record = BridgeTransferRecord(direction: .incoming, peerFingerprint: "QA", peerAlias: "Solid Pineapple", files: files)
    for s in [BridgeTransferState.queued, .transferring, .verifying, .completed] { record.transition(to: s) }
    try store.commitTransfer(record, localDevice: "Mac")
    let hits = try store.historyCount(ArchiveHistoryQuery(text: "소풍"))
    return "기록 \(try store.historyCount(ArchiveHistoryQuery())) · '소풍' 검색 \(hits)"
}

let mover = ArchiveMover(store: store)
var batches: [String] = []
var moved = 0
try stage("6. 승인 이동(같은 볼륨)", items: count) {
    let approvable = proposals.filter { $0.kind != .duplicate }
    for proposal in approvable {
        let batch = UUID().uuidString
        let outcomes = mover.archive(proposal.items.map { ArchiveMoveRequest(fileID: $0.fileID, destinationDirectory: $0.destinationDirectory) }, batchID: batch)
        moved += outcomes.filter { $0.error == nil }.count
        batches.append(batch)
    }
    return "이동 \(moved) · 묶음 \(batches.count) · 원본 폴더 남은 파일 \((try? fm.contentsOfDirectory(atPath: tray.appendingPathComponent("2026-11-02").path).count) ?? -1)"
}

try stage("7. 검색 정합성(이동 후)", items: 1) {
    let entries = try store.history(ArchiveHistoryQuery(text: "소풍", limit: 500))
    let archived = entries.filter { $0.isArchived && $0.finalLocation?.hasPrefix(archiveRoot.path) == true }.count
    return "'소풍' \(entries.count)건 중 최종 위치=아카이브 \(archived)건"
}

try stage("8. 최종 위치 확인(Bookmark)", items: moved) {
    let mounted = Set((fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []).compactMap(ArchiveVolumes.uuid(of:)))
    var verified = 0, other = 0
    for record in try store.files(where: "lifecycle = 'ARCHIVED'") {
        let check = ArchiveLocator.check(path: record.currentPath, bookmark: record.bookmark, volumeUUID: record.volumeUUID, mounted: mounted)
        check.status == .verified ? (verified += 1) : (other += 1)
    }
    return "확인됨 \(verified) · 그 외 \(other)"
}

try stage("9. Undo(전체)", items: moved) {
    var restored = 0
    for batch in batches { restored += mover.undo(batchID: batch).filter { $0.error == nil }.count }
    let left = (try? fm.subpathsOfDirectory(atPath: archiveRoot.path).filter { $0.hasSuffix(".jpg") }.count) ?? -1
    return "되돌림 \(restored) · 아카이브에 남은 JPG \(left) · 수신함 레코드 \(try store.inboxFiles().count)"
}

/// 중단 지점마다: 실제로 중단이 걸렸는지 → 재시작 복구 → 파일이 정확히 한 곳(DB가 가리키는 곳)에만 있는지.
func faultRound(volume: String, target: URL, records: [ArchiveFileRecord]) throws -> String {
    var fired = 0, consistent = 0, details: [String] = []
    for (point, record) in zip(ArchiveFaultPoint.allCases, records) {
        let faulty = ArchiveMover(store: store)
        var hit = false
        faulty.fault = { if $0 == point { hit = true; throw ArchiveFaultSimulation(point: point) } }
        let source = record.currentPath!
        _ = faulty.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: target.path)])
        _ = ArchiveMover(store: store).recover()
        let after = try store.file(id: record.id)
        let destination = (try? fm.contentsOfDirectory(atPath: target.path))?.filter { $0 == record.fileName }.map { target.appendingPathComponent($0).path } ?? []
        let copies = ([source] + destination).filter { fm.fileExists(atPath: $0) }
        let ok = copies.count == 1 && after?.currentPath.map { ArchivePaths.canonical(URL(fileURLWithPath: $0)) } == copies.first.map { ArchivePaths.canonical(URL(fileURLWithPath: $0)) }
            && after?.lifecycle.isMoving == false
        if hit { fired += 1 }
        if ok { consistent += 1 }
        details.append("\(point.rawValue):\(hit ? "중단" : "해당없음")→\(after?.lifecycle == .archived ? "확정" : "되돌림")\(ok ? "" : "✗")")
    }
    return "\(volume) 중단 \(fired)/6 · 정합 \(consistent)/6 [\(details.joined(separator: " "))]"
}

try stage("10. 중단 지점 복구(같은 볼륨)", items: 6) {
    try faultRound(volume: "같은 볼륨", target: archiveRoot.appendingPathComponent("recovery"), records: Array(try store.inboxFiles().prefix(6)))
}
if let externalMount {
    try stage("10b. 중단 지점 복구(다른 볼륨)", items: 6) {
        try faultRound(volume: "다른 볼륨", target: externalMount.appendingPathComponent("recovery"), records: Array(try store.inboxFiles().prefix(6)))
    }
}
try stage("10c. 남은 작업", items: 1) { "진행 중 작업 \(try store.hasActiveOperations() ? "남음" : "없음")" }

if let externalMount {
    try stage("11. 다른 볼륨 이동(디스크 이미지)", items: 300) {
        let external = externalMount.appendingPathComponent("NotchQA-Archive", isDirectory: true)
        let records = try store.inboxFiles().prefix(300)
        let batch = UUID().uuidString
        let outcomes = mover.archive(records.map { ArchiveMoveRequest(fileID: $0.id, destinationDirectory: external.path) }, batchID: batch)
        let ok = outcomes.filter { $0.error == nil }.count
        let undone = mover.undo(batchID: batch).filter { $0.error == nil }.count
        return "다른 볼륨 이동 \(ok)/300 (복사·SHA 검증·확정) · Undo \(undone)"
    }
}

sampler.cancel()
let usage = usageNow()
let summary = String(format: "피크 메모리(phys_footprint) %.0f MB · 최대 RSS %d MB · 누적 CPU %.1fs", peakFootprint, usage.maxRSS, usage.cpu)
print(summary); report.append(summary)
try report.joined(separator: "\n").write(to: work.appendingPathComponent("bulk-report.txt"), atomically: true, encoding: .utf8)
