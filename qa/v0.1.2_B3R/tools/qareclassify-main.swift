import Foundation

// v0.1.2_B3 동일 빌드 수리 — 재분류(모음 이동·이름 바꾸기)의 실제 파일 중단·복구 시험. 현재 Core 소스(실행기·이동기)를 그대로 쓴다.
//   qareclassify <workDir>
// 같은 볼륨(workDir)과 다른 볼륨(hdiutil 희소 APFS 디스크 이미지)에서:
//   A. 이동(이전 보관 → 새 모음) 도중 6개 지점 "앱 종료" → 재시작 복구 → 정합 → Undo → 정합
//   B. Undo 도중 6개 지점 종료 → 복구 → 정합. 확정 이후 중단은 Undo 완료(원래 자리·소속·undone_by·재Undo 없음),
//      복사·검증 전 중단은 Undo 되돌림(대상 폴더 그대로·undone_by 없음) 뒤 재Undo가 원래 자리로 — 둘 다 파일 한 곳·소속 일치.
//   C. 이름 바꾸기(실제 폴더) 도중 종료 → 복구 → 이름·폴더·파일 위치 일치
//   D. 실제 공간 부족(작은 디스크 이미지) → 원본·소속 그대로
//   E. 복사 뒤 디스크 이미지 분리 → 복구(원본 유지) → 다시 연결 → 남은 임시 파일 정리
// 판정: 파일 정확히 한 곳 · DB 경로 일치 · SHA 보존 · 소속/물리 모음이 실제 위치와 일치 · 진행 중 작업 없음 · .part 없음.
// 사용자 파일 없음(생성 데이터). 출력은 지점·건수만.

let work = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
try? fm.removeItem(at: work)
try fm.createDirectory(at: work, withIntermediateDirectories: true)
var report: [String] = ["qareclassify — \(ISO8601DateFormatter().string(from: Date()))"]
var failures = 0
func emit(_ line: String, bad: Int = 0) { print(line); fflush(stdout); report.append(line); failures += bad }

@discardableResult
func sh(_ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try? p.run(); p.waitUntilExit()
    return (p.terminationStatus, String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
}

struct Image {
    let file: URL, mount: URL
    static func make(_ name: String, size: String) -> Image? {
        let file = work.appendingPathComponent("\(name).sparseimage"), mount = work.appendingPathComponent("mnt-\(name)")
        try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
        guard sh(["hdiutil", "create", "-size", size, "-fs", "APFS", "-type", "SPARSE", "-volname", name, work.appendingPathComponent(name).path]).0 == 0 else { return nil }
        let image = Image(file: file, mount: mount)
        return image.attach() ? image : nil
    }
    func attach() -> Bool { sh(["hdiutil", "attach", "-nobrowse", "-mountpoint", mount.path, file.path]).0 == 0 }
    func detach() { sh(["hdiutil", "detach", mount.path, "-force"]) }
}

/// 한 시나리오의 작업 공간: 보관 위치(root)와 이전 보관 파일이 있는 곳(legacyBase — 같은 볼륨이면 root, 다른 볼륨이면 다른 곳).
final class Lab {
    let store: ArchiveStore
    let root: URL, legacyBase: URL, tray: URL
    init(_ name: String, root: URL, legacyBase: URL) throws {
        self.root = root; self.legacyBase = legacyBase
        tray = work.appendingPathComponent("\(name)-tray")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: tray, withIntermediateDirectories: true)
        store = try ArchiveStore(database: ArchiveDatabase(url: work.appendingPathComponent("\(name).sqlite")))
    }
    var rootPath: String { ArchivePaths.directory(root) }

    /// 이전 연/월 폴더(legacyBase/사진/2026/2026-09)에 보관된 파일 하나 + 그 폴더의 "이전 보관" 모음(물리 모음 연결).
    func legacyFile(_ tag: String, bytes: Int = 4096) throws -> (id: String, sha: String, legacy: ArchiveCollection, old: String) {
        let url = tray.appendingPathComponent("\(tag).jpg")
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ tag.count) }).write(to: url)
        try store.syncInbox([ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: Int64(bytes), addedAt: Date(), origin: "QA", isDirectory: false)],
                            root: ArchivePaths.directory(tray))
        let r = try store.file(atPath: ArchivePaths.canonical(url))!
        let folder = legacyBase.appendingPathComponent("사진/2026/2026-09-\(tag)")
        guard ArchiveMover(store: store).archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: folder.path)]).first?.error == nil else {
            throw NSError(domain: "setup", code: 1)
        }
        let legacy = try store.createCollection(name: "\(tag) (이전 보관)", fileIDs: [r.id], source: .legacy, origin: .legacy, legacyKey: "사진/2026/2026-09-\(tag)")
        try store.applyAssignment(ArchiveAssignmentState(primaryCollectionID: legacy.id), fileID: r.id)
        let now = try store.file(id: r.id)!
        return (r.id, try ArchiveHashing.sha256(of: URL(fileURLWithPath: now.currentPath!)), legacy, now.currentPath!)
    }

    func plan(_ mode: ArchiveReclassifyMode, target: ArchiveCollection?, newName: String? = nil, ids: [String]) throws -> ArchiveReclassifyPlan {
        let names = Dictionary(try store.collections().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let ctx = ArchiveReclassifyContext(root: rootPath, files: try ids.map { try store.file(id: $0)! }, primaryByFile: try store.primaryCollectionIDs(),
                                           collectionNames: names, physicalFolders: try store.physicalFolders())
        return ArchiveReclassifyPlanner.plan(mode: mode, target: target.flatMap { try? store.collection(id: $0.id) }, newName: newName, context: ctx, options: .init())
    }

    /// 정합: 파일 한 곳(old/new 중) · DB 경로 · SHA · 소속/물리 모음이 위치와 일치 · 진행 중 없음 · .part 없음. 위치("old"/"new") 또는 nil(불일치).
    func check(_ id: String, sha: String, old: String, new: String, oldOwner: String, newOwner: String) throws -> String? {
        let copies = [old, new].filter { fm.fileExists(atPath: $0) }
        guard copies.count == 1, let at = copies.first, let r = try store.file(id: id) else { return nil }
        let parts = [old, new].map { ($0 as NSString).deletingLastPathComponent }.flatMap { ((try? fm.contentsOfDirectory(atPath: $0)) ?? []).filter { $0.hasSuffix(".part") } }
        let side = at == new ? "new" : "old"
        let owner = side == "new" ? newOwner : oldOwner, other = side == "new" ? oldOwner : newOwner
        let members = Set(try store.members(of: owner).map(\.id)), otherMembers = Set(try store.members(of: other).map(\.id))
        let primary = try store.primaryCollectionID(of: id)
        let active = try store.hasActiveOperations()
        let ok = ArchivePaths.canonical(URL(fileURLWithPath: r.currentPath ?? "")) == ArchivePaths.canonical(URL(fileURLWithPath: at))
            && r.lifecycle == .archived && (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: at))) == sha
            && primary == owner && members.contains(id) && !otherMembers.contains(id) && !active && parts.isEmpty
        return ok ? side : nil
    }
}

/// A·B: 이동 도중 / Undo 도중 종료.
func moveRounds(_ label: String, lab: Lab) throws {
    var good = 0, undoGood = 0, undoCrashGood = 0, fired = 0, details: [String] = []
    for point in ArchiveFaultPoint.allCases {
        let f = try lab.legacyFile("\(label)-m-\(point.rawValue)")
        let target = try lab.store.createCollection(name: "\(label) 대상 \(point.rawValue)")
        let plan = try lab.plan(.move(sources: [f.legacy.id]), target: target, ids: [f.id])
        let new = (plan.moving.first?.destinationPath) ?? ""
        var hit = false
        let faulty = ArchiveMover(store: lab.store)
        faulty.fault = { if $0 == point { hit = true; throw ArchiveFaultSimulation(point: point) } }
        let result = try ArchiveReclassifyExecutor.execute(plan, store: lab.store, mover: faulty)
        _ = ArchiveMover(store: lab.store).recover()
        let side = try lab.check(f.id, sha: f.sha, old: f.old, new: new, oldOwner: f.legacy.id, newOwner: target.id)
        if hit { fired += 1 }
        if side != nil { good += 1 }
        let undo = ArchiveMover(store: lab.store).undo(batchID: result.batchID)
        let back = try lab.check(f.id, sha: f.sha, old: f.old, new: new, oldOwner: f.legacy.id, newOwner: target.id)
        let undoOK = back == "old" && (side == "new" ? undo.allSatisfy { $0.error == nil } : undo.first?.error == .nothingToUndo)
        if undoOK { undoGood += 1 }
        details.append("\(point.rawValue):\(hit ? "중단" : "해당없음")→\(side ?? "✗")→Undo \(undoOK ? "old" : "✗")")
    }
    emit("\(label) 이동 중단 \(fired)/6 · 복구 정합 \(good)/6 · Undo 정합 \(undoGood)/6\n    [\(details.joined(separator: " "))]", bad: (6 - good) + (6 - undoGood))
    details = []
    var undoFired = 0
    for point in ArchiveFaultPoint.allCases {
        let f = try lab.legacyFile("\(label)-u-\(point.rawValue)")
        let target = try lab.store.createCollection(name: "\(label) Undo 대상 \(point.rawValue)")
        let plan = try lab.plan(.move(sources: [f.legacy.id]), target: target, ids: [f.id])
        let new = plan.moving.first?.destinationPath ?? ""
        let result = try ArchiveReclassifyExecutor.execute(plan, store: lab.store, mover: ArchiveMover(store: lab.store))
        var hit = false
        let faulty = ArchiveMover(store: lab.store)
        faulty.fault = { if $0 == point { hit = true; throw ArchiveFaultSimulation(point: point) } }
        _ = faulty.undo(batchID: result.batchID)
        _ = ArchiveMover(store: lab.store).recover()
        let side = try lab.check(f.id, sha: f.sha, old: f.old, new: new, oldOwner: f.legacy.id, newOwner: target.id)
        let original = try lab.store.operations(where: "batch_id = ?", [.text(result.batchID)]).first
        let again = ArchiveMover(store: lab.store).undo(batchID: result.batchID)
        // 정상 결과 두 가지: (가) 복구가 Undo를 끝냄 → 원래 자리·undone_by·재Undo 없음
        //                   (나) 복사·검증 전 중단이라 Undo가 되돌려짐 → 대상 폴더 그대로·undone_by 없음·재Undo가 성공해 원래 자리로
        let completed = side == "old" && original?.undoneBy != nil && again.first?.error == .nothingToUndo
        let afterAgain = try lab.check(f.id, sha: f.sha, old: f.old, new: new, oldOwner: f.legacy.id, newOwner: target.id)
        let rolledBack = side == "new" && original?.undoneBy == nil && again.allSatisfy { $0.error == nil } && afterAgain == "old"
        let ok = completed || rolledBack
        if hit { undoFired += 1 }
        if ok { undoCrashGood += 1 }
        details.append("\(point.rawValue):\(hit ? "중단" : "해당없음")→\(completed ? "Undo 완료(old·undone_by)" : rolledBack ? "Undo 되돌림(new)→재Undo old" : "✗")")
    }
    emit("\(label) Undo 중단 \(undoFired)/6 · 복구 정합(완료 또는 되돌림) + 재Undo 안전 \(undoCrashGood)/6\n    [\(details.joined(separator: " "))]", bad: 6 - undoCrashGood)
}

/// C: 이름 바꾸기(실제 폴더) 도중 종료.
func renameRounds(_ label: String, lab: Lab) throws {
    var good = 0, details: [String] = []
    for point in ArchiveFaultPoint.allCases {
        let f = try lab.legacyFile("\(label)-r-\(point.rawValue)")
        let newName = "\(label) 새 이름 \(point.rawValue)"
        let plan = try lab.plan(.rename(newName: newName), target: f.legacy, ids: [f.id])
        let new = plan.moving.first?.destinationPath ?? ""
        let faulty = ArchiveMover(store: lab.store)
        faulty.fault = { if $0 == point { throw ArchiveFaultSimulation(point: point) } }
        _ = try ArchiveReclassifyExecutor.execute(plan, store: lab.store, mover: faulty)
        _ = ArchiveMover(store: lab.store).recover()
        let c = try lab.store.collection(id: f.legacy.id)!
        let atNew = fm.fileExists(atPath: new), atOld = fm.fileExists(atPath: f.old)
        let r = try lab.store.file(id: f.id)!
        let pathOK = ArchivePaths.canonical(URL(fileURLWithPath: r.currentPath ?? "")) == ArchivePaths.canonical(URL(fileURLWithPath: atNew ? new : f.old))
        let nameOK = atNew ? (c.name == newName && c.archiveFolder == plan.folder) : (c.name == f.legacy.name && c.archiveFolder == nil)
        let primary = try lab.store.primaryCollectionID(of: f.id)
        let active = try lab.store.hasActiveOperations()
        let ok = atNew != atOld && pathOK && nameOK && primary == f.legacy.id && !active
        if ok { good += 1 }
        details.append("\(point.rawValue):\(atNew ? "새 폴더·새 이름" : "원래 폴더·원래 이름")\(ok ? "" : "✗")")
    }
    emit("\(label) 이름 바꾸기 중단 복구 정합 \(good)/6\n    [\(details.joined(separator: " "))]", bad: 6 - good)
}

// ── 같은 볼륨
let same = try Lab("same", root: work.appendingPathComponent("same/Archive"), legacyBase: work.appendingPathComponent("same/Archive"))
try moveRounds("같은 볼륨", lab: same)
try renameRounds("같은 볼륨", lab: same)

// ── 다른 볼륨: 보관 위치 = 디스크 이미지, 이전 보관 파일 = 내장 디스크(보관 위치를 외장으로 바꾼 사용자 상황)
if let image = Image.make("NMQAX", size: "256m") {
    defer { image.detach() }
    let cross = try Lab("cross", root: image.mount.appendingPathComponent("Archive"), legacyBase: work.appendingPathComponent("cross-internal"))
    try moveRounds("다른 볼륨(디스크 이미지)", lab: cross)

    // E. 복사 뒤 분리
    let f = try cross.legacyFile("detach")
    let target = try cross.store.createCollection(name: "분리 시험")
    let plan = try cross.plan(.move(sources: [f.legacy.id]), target: target, ids: [f.id])
    let faulty = ArchiveMover(store: cross.store)
    faulty.fault = { if $0 == .afterCopy { throw ArchiveFaultSimulation(point: $0) } }
    _ = try ArchiveReclassifyExecutor.execute(plan, store: cross.store, mover: faulty)
    let temp = try cross.store.operations(where: "file_id = ? AND temp_path IS NOT NULL", [.text(f.id)]).last?.tempPath ?? ""
    image.detach()
    _ = ArchiveMover(store: cross.store).recover()
    let afterDetach = try cross.check(f.id, sha: f.sha, old: f.old, new: plan.moving.first?.destinationPath ?? "", oldOwner: f.legacy.id, newOwner: target.id)
    let reattached = image.attach()
    let leftover = fm.fileExists(atPath: temp)
    _ = ArchiveMover(store: cross.store).recover()
    let cleaned = !fm.fileExists(atPath: temp)
    let ok = afterDetach == "old" && reattached && cleaned
    emit("다른 볼륨 분리(복사 뒤): 복구 후 원본·소속 \(afterDetach ?? "✗") · 다시 연결 \(reattached) · 남은 임시 파일 \(leftover ? "있음" : "없음") → 정리 \(cleaned) → \(ok ? "PASS" : "FAIL")", bad: ok ? 0 : 1)
} else {
    emit("디스크 이미지를 만들지 못함 — 다른 볼륨 회차 BLOCKED", bad: 1)
}

// D. 실제 공간 부족: 16MB 이미지에 48MB 파일
if let tiny = Image.make("NMQAT", size: "16m") {
    defer { tiny.detach() }
    let lab = try Lab("tiny", root: tiny.mount.appendingPathComponent("Archive"), legacyBase: work.appendingPathComponent("tiny-internal"))
    let f = try lab.legacyFile("big", bytes: 48 << 20)
    let target = try lab.store.createCollection(name: "공간 부족 시험")
    let plan = try lab.plan(.move(sources: [f.legacy.id]), target: target, ids: [f.id])
    let blocked = plan.blockingIssues.contains { $0.contains("공간이 부족") }
    // 계획을 우회해 이동기에 직접 넘겨도 실제 용량 확인이 막는다.
    let outcome = ArchiveMover(store: lab.store).archive([ArchiveMoveRequest(fileID: f.id, destinationDirectory: lab.root.appendingPathComponent("공간 부족 시험").path,
                                                                             relocateArchived: true, change: try lab.store.moveChange(fileID: f.id, target: target.id, sources: [f.legacy.id], physical: true))])
    var refused = false
    if case .insufficientSpace? = outcome.first?.error { refused = true }
    let side = try lab.check(f.id, sha: f.sha, old: f.old, new: lab.root.appendingPathComponent("공간 부족 시험/big.jpg").path, oldOwner: f.legacy.id, newOwner: target.id)
    let ok = blocked && refused && side == "old"
    emit("실제 공간 부족(16MB 이미지, 48MB 파일): 계획 차단 \(blocked) · 이동기 거부 \(refused) · 원본·소속 \(side ?? "✗") → \(ok ? "PASS" : "FAIL")", bad: ok ? 0 : 1)
} else {
    emit("작은 디스크 이미지를 만들지 못함 — 공간 부족 회차 BLOCKED", bad: 1)
}

let tail = "불일치 \(failures)건 → \(failures == 0 ? "PASS" : "FAIL")"
emit(tail)
try report.joined(separator: "\n").write(to: work.appendingPathComponent("reclassify-fault-report.txt"), atomically: true, encoding: .utf8)
exit(failures == 0 ? 0 : 1)
