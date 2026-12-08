import Foundation

// v0.1.2_B3 "이미 보관된 파일 옮기기(relocate)" 중단 지점 복구 시험 — 현재 Core 소스(ArchiveMover)를 그대로 쓴다.
//   qarelocate <workDir> [diskImageMount]
// 1) 이전 연/월 폴더(Archive/2026/09)에 보관된 파일을 만든다(일반 archive).
// 2) 중단 지점 6곳마다 relocate(모음 폴더로) 도중 "앱 종료"를 흉내 내고 → 재시작 복구 → 정합성 확인 → Undo로 이전 보관 폴더 복귀 확인.
// 3) Undo(relocateUndo) 도중 중단도 같은 방식으로 확인한다.
// 같은 볼륨, 그리고 (선택) 디스크 이미지(다른 볼륨)에서 반복한다. 파일 이름·내용은 출력하지 않는다(지점·건수만).

let args = CommandLine.arguments
let work = URL(fileURLWithPath: args[1])
let externalMount = args.count > 2 ? URL(fileURLWithPath: args[2]) : nil
let fm = FileManager.default
try? fm.removeItem(at: work)
let tray = work.appendingPathComponent("tray", isDirectory: true)
let archiveRoot = work.appendingPathComponent("Archive", isDirectory: true)
let legacyFolder = archiveRoot.appendingPathComponent("2026/09", isDirectory: true)
try fm.createDirectory(at: tray, withIntermediateDirectories: true)
try fm.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
let store = try ArchiveStore(database: ArchiveDatabase(url: work.appendingPathComponent("archive.sqlite")))

func canonical(_ path: String?) -> String? { path.map { ArchivePaths.canonical(URL(fileURLWithPath: $0)) } }

/// 이전 연/월 폴더에 보관된 파일 `count`개를 만든다(내용이 서로 다름 → SHA로 내용 보존 확인).
func makeArchived(_ count: Int, tag: String) throws -> [(id: String, sha: String)] {
    var inbox: [ArchiveInboxFile] = []
    for i in 0..<count {
        let url = tray.appendingPathComponent("\(tag)-\(i).jpg")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* (i + 7) &+ tag.count) }).write(to: url)
        inbox.append(ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: 4096, addedAt: Date(),
                                      origin: "QA", isDirectory: false))
    }
    let existing = try store.inboxFiles().map { ArchiveInboxFile(path: $0.currentPath!, name: $0.fileName, size: 4096, addedAt: Date(), origin: "QA", isDirectory: false) }
    try store.syncInbox(existing + inbox, root: ArchivePaths.directory(tray))
    let paths = Set(inbox.map(\.path))
    let records = try store.inboxFiles().filter { paths.contains($0.currentPath ?? "") }
    let outcomes = ArchiveMover(store: store).archive(records.map { ArchiveMoveRequest(fileID: $0.id, destinationDirectory: legacyFolder.path) })
    guard outcomes.allSatisfy({ $0.error == nil }), records.count == count else { throw NSError(domain: "setup", code: 1) }
    return try records.map { r in
        let now = try store.file(id: r.id)!
        guard now.lifecycle == .archived else { throw NSError(domain: "setup", code: 2) }
        return (r.id, try ArchiveHashing.sha256(of: URL(fileURLWithPath: now.currentPath!)))
    }
}

/// 파일이 정확히 한 곳(DB가 가리키는 곳)에만 있고, ARCHIVED·archivePath 일치·내용(SHA) 보존·진행 중 작업 없음·임시(.part) 없음인지.
func consistent(_ id: String, sha: String, candidates: [String], tempDirs: [URL]) throws -> (ok: Bool, at: String?) {
    guard let record = try store.file(id: id) else { return (false, nil) }
    let copies = Set(candidates.compactMap(canonical)).filter { fm.fileExists(atPath: $0) }
    let parts = tempDirs.flatMap { ((try? fm.contentsOfDirectory(atPath: $0.path)) ?? []).filter { $0.hasSuffix(".part") } }
    guard copies.count == 1, let only = copies.first else { return (false, nil) }
    let ok = canonical(record.currentPath) == only && canonical(record.archivePath) == only && record.lifecycle == .archived
        && (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: only))) == sha
        && (try? store.hasActiveOperations()) == false && parts.isEmpty
    return (ok, only)
}

/// relocate 도중 중단 → 복구 → 정합 → Undo(이전 연/월 폴더로) → 정합.
func relocateRound(volume: String, target: URL, files: [(id: String, sha: String)]) throws -> (line: String, bad: Int) {
    var fired = 0, good = 0, undoGood = 0, details: [String] = []
    for (point, file) in zip(ArchiveFaultPoint.allCases, files) {
        let before = try store.file(id: file.id)!
        let old = before.currentPath!
        let name = (old as NSString).lastPathComponent
        let candidates = [old, target.appendingPathComponent(name).path]
        let faulty = ArchiveMover(store: store)
        var hit = false
        faulty.fault = { if $0 == point { hit = true; throw ArchiveFaultSimulation(point: point) } }
        let batch = UUID().uuidString
        _ = faulty.archive([ArchiveMoveRequest(fileID: file.id, destinationDirectory: target.path, relocateArchived: true)], batchID: batch)
        let midState = try store.file(id: file.id)!.lifecycle
        _ = ArchiveMover(store: store).recover()
        let after = try consistent(file.id, sha: file.sha, candidates: candidates, tempDirs: [target, legacyFolder])
        let committed = after.at != nil && after.at != canonical(old)
        // Undo — 확정된 relocate면 이전 보관 폴더로 돌아와야 하고, 되돌려진 relocate면 되돌릴 것이 없어야 한다(파일은 그대로).
        let undo = ArchiveMover(store: store).undo(batchID: batch)
        let back = try consistent(file.id, sha: file.sha, candidates: candidates, tempDirs: [target, legacyFolder])
        let undoOK = back.ok && back.at == canonical(old)
            && (committed ? undo.allSatisfy { $0.error == nil } : undo.first?.error == .nothingToUndo)
        if hit { fired += 1 }
        if after.ok { good += 1 }
        if undoOK { undoGood += 1 }
        details.append("\(point.rawValue):\(hit ? "중단(\(midState.rawValue))" : "해당없음")→\(committed ? "확정" : "되돌림")\(after.ok ? "" : "✗")→Undo \(committed ? "복귀" : "없음")\(undoOK ? "" : "✗")")
    }
    let n = min(files.count, ArchiveFaultPoint.allCases.count)
    return ("\(volume) relocate 중단 \(fired)/\(n) · 복구 정합 \(good)/\(n) · Undo 정합 \(undoGood)/\(n)\n    [\(details.joined(separator: " "))]",
            (n - good) + (n - undoGood))
}

/// 정상 relocate 뒤 Undo(relocateUndo) 도중 중단 → 복구 → 정합(파일 한 곳, ARCHIVED). 두 번째 Undo가 덮어쓰지 않는지도 본다.
func undoFaultRound(volume: String, target: URL, files: [(id: String, sha: String)]) throws -> (line: String, bad: Int) {
    var fired = 0, good = 0, safeAgain = 0, details: [String] = []
    for (point, file) in zip(ArchiveFaultPoint.allCases, files) {
        let old = try store.file(id: file.id)!.currentPath!
        let candidates = [old, target.appendingPathComponent((old as NSString).lastPathComponent).path]
        let batch = UUID().uuidString
        let moved = ArchiveMover(store: store).archive([ArchiveMoveRequest(fileID: file.id, destinationDirectory: target.path, relocateArchived: true)], batchID: batch)
        guard moved.first?.error == nil else { details.append("\(point.rawValue):준비 실패✗"); continue }
        let faulty = ArchiveMover(store: store)
        var hit = false
        faulty.fault = { if $0 == point { hit = true; throw ArchiveFaultSimulation(point: point) } }
        _ = faulty.undo(batchID: batch)
        _ = ArchiveMover(store: store).recover()
        let after = try consistent(file.id, sha: file.sha, candidates: candidates, tempDirs: [target, legacyFolder])
        let where_ = after.at == canonical(old) ? "이전 폴더" : (after.at == nil ? "?" : "모음 폴더")
        // 두 번째 Undo: 덮어쓰기·사본 생성 없이 끝나야 한다(성공이든 거부든 정합 유지).
        let again = ArchiveMover(store: store).undo(batchID: batch)
        let afterAgain = try consistent(file.id, sha: file.sha, candidates: candidates, tempDirs: [target, legacyFolder])
        let againLabel = again.first?.error.map { e -> String in
            if case .nothingToUndo = e { return "없음" }
            if case .destinationOccupied = e { return "거부(덮어쓰지 않음)" }
            return "오류"
        } ?? "복귀"
        if hit { fired += 1 }
        if after.ok { good += 1 }
        if afterAgain.ok { safeAgain += 1 }
        details.append("\(point.rawValue):\(hit ? "중단" : "해당없음")→\(where_)\(after.ok ? "" : "✗")·재Undo \(againLabel)\(afterAgain.ok ? "" : "✗")")
        // 다음 회차를 위해 파일을 이전 폴더로 돌려 둔다(이미 돌아왔으면 그대로).
    }
    let n = min(files.count, ArchiveFaultPoint.allCases.count)
    return ("\(volume) Undo 중단 \(fired)/\(n) · 복구 정합 \(good)/\(n) · 재Undo 후 정합 \(safeAgain)/\(n)\n    [\(details.joined(separator: " "))]",
            (n - good) + (n - safeAgain))
}

var report: [String] = ["qarelocate — \(ISO8601DateFormatter().string(from: Date()))"]
var failures = 0
func emit(_ r: (line: String, bad: Int)) { print(r.line); fflush(stdout); report.append(r.line); failures += r.bad }

let sameTarget = archiveRoot.appendingPathComponent("주말 소풍", isDirectory: true)
emit(try relocateRound(volume: "같은 볼륨", target: sameTarget, files: try makeArchived(6, tag: "s")))
emit(try undoFaultRound(volume: "같은 볼륨", target: sameTarget.appendingPathComponent("u"), files: try makeArchived(6, tag: "su")))
if let externalMount {
    let crossTarget = externalMount.appendingPathComponent("Archive/주말 소풍", isDirectory: true)
    emit(try relocateRound(volume: "다른 볼륨(디스크 이미지)", target: crossTarget, files: try makeArchived(6, tag: "x")))
    emit(try undoFaultRound(volume: "다른 볼륨(디스크 이미지)", target: crossTarget.appendingPathComponent("u"), files: try makeArchived(6, tag: "xu")))
}
let tail = "진행 중 작업 \(try store.hasActiveOperations() ? "남음" : "없음") · 불일치 \(failures)건 → \(failures == 0 ? "PASS" : "FAIL")"
print(tail); report.append(tail)
try report.joined(separator: "\n").write(to: work.appendingPathComponent("relocate-fault-report.txt"), atomically: true, encoding: .utf8)
exit(failures == 0 ? 0 : 1)
