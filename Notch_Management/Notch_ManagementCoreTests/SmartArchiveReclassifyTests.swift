import Foundation
import Testing

// v0.1.2_B3 동일 빌드 수리 — 모음 재분류(이동·추가·합치기·나누기·이름 바꾸기)와 실제 폴더 재배치.
// 모두 임시 폴더의 실제 파일로 검증한다(사용자 데이터 없음). 판정: 파일은 정확히 한 곳, 내용(SHA) 보존, DB 소속·물리 모음·경로 일치.

private struct ReclassSandbox {
    /// 정규 경로(/private/var…) — DB 키·이동기 경로·보관 위치가 같은 표기를 쓰게.
    let root = URL(fileURLWithPath: ArchivePaths.directory(ArchiveFixtures.tempDir("reclass")), isDirectory: true)
    let store: ArchiveStore
    let mover: ArchiveMover
    var tray: URL { root.appendingPathComponent("tray", isDirectory: true) }
    var archive: URL { root.appendingPathComponent("Archive", isDirectory: true) }
    var archivePath: String { ArchivePaths.directory(archive) }

    init() throws {
        store = try ArchiveStore.inMemory()
        mover = ArchiveMover(store: store)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// 수신함 파일 — 촬영 월·GPS를 정한다.
    func inbox(_ name: String, contents: String? = nil, month: Int = 9, lat: Double? = nil, lon: Double? = nil, session: String = "s") throws -> ArchiveFileRecord {
        let url = ArchiveFixtures.write(contents ?? "content-\(name)-\(UUID().uuidString)", to: tray.appendingPathComponent("\(session)/\(name)"))
        try store.syncInbox(try store.inboxFiles().map { ArchiveFixtures.inbox($0.currentPath!) } + [ArchiveFixtures.inbox(ArchivePaths.canonical(url))],
                            root: ArchivePaths.directory(tray))
        var r = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
        var c = DateComponents(); c.year = 2026; c.month = month; c.day = 4; c.hour = 10
        r.metadata.captureDate = Calendar(identifier: .gregorian).date(from: c)
        r.metadata.latitude = lat; r.metadata.longitude = lon
        r.sessionID = session
        try store.update(r)
        return r
    }

    /// 이전 방식(연/월 폴더)으로 보관된 파일.
    func archived(_ name: String, folder: String, contents: String? = nil, month: Int = 9, lat: Double? = nil) throws -> ArchiveFileRecord {
        let r = try inbox(name, contents: contents, month: month, lat: lat, lon: lat.map { _ in 127.0 }, session: folder.replacingOccurrences(of: "/", with: "-"))
        let outcome = mover.archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: archive.appendingPathComponent(folder).path)])
        #expect(outcome.first?.error == nil)
        return try #require(try store.file(id: r.id))
    }

    /// 실제 폴더별 "이전 보관" 모음(앱 시작 때와 같은 연결) + 물리 모음 채우기.
    func linkLegacy() throws -> [ArchiveCollection] {
        _ = try store.linkLegacyArchiveFolders(root: archivePath)
        _ = try store.backfillPrimaryCollections(root: archivePath)
        return try store.collections().filter { $0.origin == .legacy }.sorted { $0.name < $1.name }
    }

    func context(_ files: [ArchiveFileRecord]) throws -> ArchiveReclassifyContext {
        let names = Dictionary(try store.collections().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return ArchiveReclassifyContext(root: archivePath, files: try files.map { try #require(try store.file(id: $0.id)) },
                                        primaryByFile: try store.primaryCollectionIDs(), collectionNames: names,
                                        physicalFolders: try store.physicalFolders())
    }

    func plan(_ mode: ArchiveReclassifyMode, target: ArchiveCollection?, newName: String? = nil, files: [ArchiveFileRecord],
              options: ArchiveReclassifyOptions = .init()) throws -> ArchiveReclassifyPlan {
        ArchiveReclassifyPlanner.plan(mode: mode, target: target.flatMap { try? store.collection(id: $0.id) }, newName: newName,
                                      context: try context(files), options: options)
    }

    func run(_ plan: ArchiveReclassifyPlan) throws -> ArchiveReclassifyResult {
        try ArchiveReclassifyExecutor.execute(plan, store: store, mover: mover)
    }

    func sha(_ path: String) -> String? { try? ArchiveHashing.sha256(of: URL(fileURLWithPath: path)) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func listing(_ relative: String) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: archive.appendingPathComponent(relative).path)) ?? []).filter { !$0.hasPrefix(".") })
    }
    func members(_ c: ArchiveCollection) throws -> Set<String> { Set(try store.members(of: c.id).map(\.id)) }
}

@Suite("재분류 — 이동·추가·합치기·나누기 (v0.1.2_B3 수리)", .serialized)
struct SmartArchiveReclassifyTests {
    @Test("Scenario A·B·C: 9월·11월·서로 다른 장소의 보관 파일을 새 모음으로 이동 — 한 폴더, 내용 보존, 원래 폴더에서 빠짐, Finder 대상 일치")
    func moveArchivedAcrossMonthsAndPlaces() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("IMG_001.jpg", folder: "사진/2026/2026-09", month: 9, lat: 37.5)
        let b = try box.archived("IMG_002.jpg", folder: "사진/2026/2026-09", month: 9, lat: 33.4)
        let keep = try box.archived("IMG_KEEP.jpg", folder: "사진/2026/2026-09", month: 9)
        let c = try box.archived("IMG_003.jpg", folder: "사진/2026/2026-11", month: 11)
        let legacy = try box.linkLegacy()
        #expect(legacy.count == 2)
        #expect(try box.store.primaryCollectionIDs()[a.id] == legacy[0].id)   // 이전 보관 모음이 물리 모음으로 연결됨
        let shas = [a, b, c].map { box.sha($0.currentPath!) }
        let target = try box.store.createCollection(name: "주말 여행")
        let plan = try box.plan(.move(sources: legacy.map(\.id)), target: target, files: [a, b, c])
        #expect(plan.blockingIssues.isEmpty && plan.moving.count == 3 && plan.expectedFolders == ["주말 여행"])
        let result = try box.run(plan)
        #expect(result.failures.isEmpty)
        #expect(box.listing("주말 여행") == ["IMG_001.jpg", "IMG_002.jpg", "IMG_003.jpg"])
        #expect(box.listing("사진/2026/2026-09") == ["IMG_KEEP.jpg"])                    // 남은 파일이 있는 폴더는 그대로
        #expect(!box.exists(box.archive.appendingPathComponent("사진/2026/2026-11").path))  // 비게 된 폴더만 정리
        for (record, sha) in zip([a, b, c], shas) {
            let now = try #require(try box.store.file(id: record.id))
            #expect(now.lifecycle == .archived && now.currentPath == now.archivePath && box.sha(now.currentPath!) == sha)
            #expect(try box.store.primaryCollectionID(of: record.id) == target.id)
        }
        #expect(try box.members(target) == [a.id, b.id, c.id])
        #expect(try box.members(legacy[0]) == [keep.id] && (try box.members(legacy[1])).isEmpty)
        #expect(try box.store.collectionExclusions()[legacy[0].id] == [a.id, b.id])          // 다시 제안되지 않게 제외 기록
        let folder = (box.archivePath as NSString).appendingPathComponent("주말 여행")
        #expect(try ArchiveFinder.collectionTarget(try #require(try box.store.collection(id: target.id)), members: try box.store.members(of: target.id),
                                               root: box.archivePath) == .folder(folder))
        #expect(try box.store.collection(id: legacy[1].id) != nil)                            // 빈 모음은 자동 삭제하지 않음
    }

    @Test("추가(Add) = 가상 소속만 — 실제 경로·물리 모음 그대로, 복사 없음")
    func addIsLogicalOnly() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let legacy = try box.linkLegacy()
        let other = try box.store.createCollection(name: "가족")
        try box.store.addMembers(collectionID: other.id, fileIDs: [a.id])
        #expect(try box.store.file(id: a.id)?.currentPath == a.currentPath)
        #expect(try box.store.primaryCollectionID(of: a.id) == legacy[0].id)
        #expect(try box.store.files().count == 1)
        // 보관하기 계획에서도 다른 모음에 실제로 보관된 파일은 옮기지 않는다(빼앗지 않음).
        let names = Dictionary(try box.store.collections().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let plan = ArchiveCollectionPlanner.plan(collection: other, members: try box.store.members(of: other.id), root: box.archivePath,
                                                 options: .init(relocateArchived: true), otherFolders: [:],
                                                 primaryByFile: try box.store.primaryCollectionIDs(), collectionNames: names)
        #expect(plan.entries.first?.status == .inOtherCollection(legacy[0].name) && plan.moving.isEmpty)
    }

    @Test("물리 모음 변경 — 다른 모음의 가상 소속은 유지, 원래 모음만 빠진다")
    func primaryChangeKeepsSecondary() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let legacy = try box.linkLegacy()
        let family = try box.store.createCollection(name: "가족", fileIDs: [a.id])
        let target = try box.store.createCollection(name: "주말 여행")
        _ = try box.run(try box.plan(.move(sources: [legacy[0].id]), target: target, files: [a]))
        #expect(try box.members(family) == [a.id])
        #expect(try box.store.primaryCollectionID(of: a.id) == target.id)
        #expect(try box.store.collectionNamesByFile()[a.id]?.sorted() == ["가족", "주말 여행"])
    }

    @Test("Scenario D 합치기: 두 모음(겹치는 파일 포함)을 한 대상으로 — 중복 이동·중복 소속 없음, 원래 모음은 남음")
    func mergeCollections() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let b = try box.archived("b.jpg", folder: "사진/2026/2026-11", month: 11)
        let legacy = try box.linkLegacy()
        try box.store.addMembers(collectionID: legacy[1].id, fileIDs: [a.id])    // a는 두 모음에 모두 소속
        let target = try box.store.createCollection(name: "합친 모음")
        let files = try box.store.members(of: legacy[0].id) + box.store.members(of: legacy[1].id)
        let plan = try box.plan(.move(sources: legacy.map(\.id)), target: target, files: files)
        #expect(plan.entries.count == 2 && plan.moving.count == 2)
        let result = try box.run(plan)
        #expect(result.succeeded.count == 2)
        #expect(box.listing("합친 모음") == ["a.jpg", "b.jpg"])
        #expect(try box.members(target) == [a.id, b.id])
        #expect(try box.store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM collection_members WHERE collection_id = ?", [.text(target.id)]) } == 2)
        #expect(legacy.allSatisfy { (try? box.store.collection(id: $0.id)) != nil })
        #expect(try box.members(legacy[0]).isEmpty && (try box.members(legacy[1])).isEmpty)
    }

    @Test("Scenario E 나누기: 일부만 새 모음(실행 때 생성)으로 — 나머지는 원래 폴더에 남음, 계획만 보고 취소하면 아무것도 바뀌지 않음")
    func splitCollection() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let files = try (0..<4).map { try box.archived("IMG_\($0).jpg", folder: "사진/2026/2026-09") }
        let legacy = try box.linkLegacy()[0]
        let plan = try box.plan(.move(sources: [legacy.id]), target: nil, newName: "운동회", files: Array(files.prefix(2)))
        #expect(try box.store.collections().count == 1)        // 계획(Dry Run)만으로는 모음이 생기지 않는다
        #expect(box.listing("사진/2026/2026-09").count == 4)
        let result = try box.run(plan)
        let created = try #require(try box.store.collection(id: result.targetCollectionID ?? ""))
        #expect(created.name == "운동회" && created.archiveFolder == "운동회")
        #expect(box.listing("운동회") == ["IMG_0.jpg", "IMG_1.jpg"])
        #expect(box.listing("사진/2026/2026-09") == ["IMG_2.jpg", "IMG_3.jpg"])
        #expect(try box.members(legacy) == [files[2].id, files[3].id])
    }

    @Test("보관 전(수신함) 파일을 다른 모음으로 이동 = 대상 모음 폴더로 보관(B3 보관과 같은 경로)")
    func moveInboxMember() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.inbox("a.jpg")
        let from = try box.store.createCollection(name: "임시", fileIDs: [a.id])
        let to = try box.store.createCollection(name: "가족")
        let plan = try box.plan(.move(sources: [from.id]), target: to, files: [a])
        #expect(plan.moving.first?.status == .archive)
        _ = try box.run(plan)
        let now = try #require(try box.store.file(id: a.id))
        #expect(now.lifecycle == .archived && now.currentPath?.hasSuffix("/Archive/가족/a.jpg") == true)
        #expect(try box.members(to) == [a.id] && (try box.members(from)).isEmpty)
    }

    @Test("이미 대상 폴더에 있는 파일은 소속만 바꾸고(저널 reassign), Undo로 되돌린다")
    func reassignOnlyAndUndo() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "가족")
        let family = try box.store.createCollection(name: "가족", archiveFolder: "가족")
        let source = try box.store.createCollection(name: "임시", fileIDs: [a.id])
        let plan = try box.plan(.move(sources: [source.id]), target: family, files: [a])
        #expect(plan.entries.first?.status == .reassign && plan.moving.isEmpty)
        let result = try box.run(plan)
        #expect(result.succeeded.count == 1)
        #expect(try box.members(family) == [a.id] && (try box.members(source)).isEmpty)
        #expect(try box.store.primaryCollectionID(of: a.id) == family.id)
        #expect(box.mover.undo(batchID: result.batchID).allSatisfy { $0.error == nil })
        #expect(try box.members(source) == [a.id] && (try box.members(family)).isEmpty)
        #expect(try box.store.primaryCollectionID(of: a.id) == nil)
        #expect(try box.store.collectionExclusions()[source.id] == nil)
    }
}

@Suite("재분류 — 이름 바꾸기·충돌·폴더 규칙 (v0.1.2_B3 수리)", .serialized)
struct SmartArchiveRenameConflictTests {
    @Test("Scenario F 이름 바꾸기: 실제 폴더도 새 이름으로 — 같은 폴더의 다른(소속 아닌) 파일은 그대로, Undo는 이름·폴더·경로 복귀")
    func renameMovesFolder() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let b = try box.archived("b.jpg", folder: "사진/2026/2026-09")
        let legacy = try box.linkLegacy()[0]
        ArchiveFixtures.write("stranger", to: box.archive.appendingPathComponent("사진/2026/2026-09/stranger.jpg"))   // DB에 없는 파일
        let stored = try box.store.members(of: legacy.id).filter { (try? box.store.primaryCollectionID(of: $0.id)) == legacy.id }
        let plan = try box.plan(.rename(newName: "주말 소풍"), target: legacy, files: stored)
        #expect(plan.blockingIssues.isEmpty && plan.moving.count == 2 && plan.folder == "주말 소풍")
        let result = try box.run(plan)
        #expect(result.failures.isEmpty)
        let renamed = try #require(try box.store.collection(id: legacy.id))
        #expect(renamed.name == "주말 소풍" && renamed.archiveFolder == "주말 소풍")
        #expect(box.listing("주말 소풍") == ["a.jpg", "b.jpg"])
        #expect(box.listing("사진/2026/2026-09") == ["stranger.jpg"])        // 다른 파일은 옮기지 않음
        #expect(try box.members(renamed) == [a.id, b.id])
        #expect(box.mover.undo(batchID: result.batchID).allSatisfy { $0.error == nil })
        let back = try #require(try box.store.collection(id: legacy.id))
        #expect(back.name == legacy.name && back.archiveFolder == nil)
        #expect(box.listing("사진/2026/2026-09") == ["a.jpg", "b.jpg", "stranger.jpg"])
        #expect(try box.store.primaryCollectionID(of: a.id) == legacy.id)
    }

    @Test("이름 바꾸기 — 보관된 파일이 없으면 이름만, 중복 이름은 막음")
    func renameNameOnly() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.inbox("a.jpg")
        let c = try box.store.createCollection(name: "가을", fileIDs: [a.id])
        _ = try box.store.createCollection(name: "겨울")
        #expect(try box.plan(.rename(newName: "겨울"), target: c, files: []).blockingIssues.first?.contains("같은 이름") == true)
        let plan = try box.plan(.rename(newName: "2026 가을"), target: c, files: [])
        #expect(plan.isNameOnly && plan.canExecute)
        #expect(try box.run(plan).renamedOnly)
        #expect(try box.store.collection(id: c.id)?.name == "2026 가을")
        #expect(try box.store.file(id: a.id)?.currentPath == a.currentPath)
    }

    @Test("Scenario G 충돌: 같은 이름·다른 내용 → 기본 둘 다 보관(새 이름), 건너뜀 선택 가능 — 어떤 경우에도 덮어쓰지 않음")
    func filenameConflict() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let existing = ArchiveFixtures.write("EXISTING", to: box.archive.appendingPathComponent("가족/IMG.jpg"))
        let a = try box.archived("IMG.jpg", folder: "사진/2026/2026-09", contents: "INCOMING")
        let legacy = try box.linkLegacy()[0]
        let family = try box.store.createCollection(name: "가족", archiveFolder: "가족")
        var options = ArchiveReclassifyOptions()
        options.nameConflict = .skip
        let skip = try box.plan(.move(sources: [legacy.id]), target: family, files: [a], options: options)
        #expect(skip.entries.first?.status == .skipConflict(existing.path) && !skip.canExecute)
        let keep = try box.plan(.move(sources: [legacy.id]), target: family, files: [a])
        #expect(keep.moving.first?.destinationName == "IMG (1).jpg" && keep.renamedCount == 1)
        _ = try box.run(keep)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "EXISTING")
        #expect(try String(contentsOfFile: box.archive.appendingPathComponent("가족/IMG (1).jpg").path, encoding: .utf8) == "INCOMING")
    }

    @Test("중복 내용: 같은 이름·같은 내용 → 기본 건너뜀(원본 그대로·소속 변경 없음), 다른 이름·같은 내용은 알림만")
    func duplicateContent() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        ArchiveFixtures.write("SAME", to: box.archive.appendingPathComponent("가족/IMG.jpg"))
        let a = try box.archived("IMG.jpg", folder: "사진/2026/2026-09", contents: "SAME")
        let legacy = try box.linkLegacy()[0]
        let family = try box.store.createCollection(name: "가족", archiveFolder: "가족")
        let plan = try box.plan(.move(sources: [legacy.id]), target: family, files: [a])
        guard case .skipDuplicate = plan.entries.first?.status else { Issue.record("expected duplicate skip"); return }
        #expect(!plan.canExecute)
        #expect(try box.exists(a.currentPath!) && (try box.members(legacy)) == [a.id])
        var analyzed = try #require(try box.store.file(id: a.id)); analyzed.sha256 = box.sha(a.currentPath!)   // 분석이 계산한 해시
        try box.store.update(analyzed)
        var ctx = try box.context([a])
        ctx.knownContent = [analyzed.sha256!: "/elsewhere/OTHER.jpg"]
        var options = ArchiveReclassifyOptions(); options.duplicate = .keepBoth
        let keep = ArchiveReclassifyPlanner.plan(mode: .move(sources: [legacy.id]), target: family, context: ctx, options: options)
        #expect(keep.moving.first?.renamed == true && keep.moving.first?.sameContentAs == "/elsewhere/OTHER.jpg")
    }

    @Test("폴더 규칙 — 이전 보관 폴더와 겹치는 이름(예: '사진')·다른 모음 폴더는 막고, 대상 폴더의 낯선 파일은 알린다")
    func folderCollisionRules() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let legacy = try box.linkLegacy()[0]
        let nested = try box.plan(.move(sources: [legacy.id]), target: nil, newName: "사진", files: [a])
        #expect(nested.blockingIssues.contains { $0.contains("겹칩니다") })
        _ = try box.store.createCollection(name: "가족", archiveFolder: "가족")
        let clash = try box.plan(.move(sources: [legacy.id]), target: nil, newName: "가족 ", files: [a])
        #expect(!clash.blockingIssues.isEmpty)
        ArchiveFixtures.write("x", to: box.archive.appendingPathComponent("운동회/낯선.jpg"))
        let foreign = try box.plan(.move(sources: [legacy.id]), target: nil, newName: "운동회", files: [a])
        #expect(foreign.blockingIssues.isEmpty && foreign.warnings.contains { $0.contains("이미 항목 1개") })
        #expect(!ArchiveCollectionName.folderName("../..").contains("/"))   // 경로 구분자 제거 — 보관 위치 밖으로 못 나간다
        #expect(ArchiveFolderRules.isInside((box.archivePath as NSString).appendingPathComponent(ArchiveCollectionName.folderName("../x")), root: box.archivePath))
    }

    @Test("삭제·빼기 보호 — 실제로 보관된 파일이 있는 모음은 지우지 않고, 그 파일은 '빼기' 대신 이동해야 한다. 빈 모음은 지울 수 있다")
    func deleteAndRemoveGuards() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09")
        let legacy = try box.linkLegacy()[0]
        #expect(throws: ArchiveAssignmentError.hasStoredFiles(1)) { try box.store.deleteCollection(id: legacy.id) }
        #expect(throws: ArchiveAssignmentError.storedInCollection(1)) { try box.store.removeMembers(collectionID: legacy.id, fileIDs: [a.id]) }
        let empty = try box.store.createCollection(name: "빈 모음")
        try box.store.deleteCollection(id: empty.id)
        #expect(try box.store.collection(id: empty.id) == nil)
        #expect(box.exists(a.currentPath!))
    }

    @Test("빈 폴더 정리 — 완전히 빈 폴더만 rmdir, .DS_Store만 남은 폴더·다른 파일이 있는 폴더·보관 위치 자체는 남김")
    func emptyFolderCleanup() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let fm = FileManager.default
        let empty = box.archive.appendingPathComponent("사진/2026/2026-11")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        ArchiveFixtures.write("keep", to: box.archive.appendingPathComponent("사진/2026/2026-09/keep.jpg"))
        ArchiveFixtures.write("", to: box.archive.appendingPathComponent("영상/.DS_Store"))
        let result = ArchiveFolderCleanup.removeEmptyFolders([empty.path, box.archive.appendingPathComponent("영상").path, box.archive.path],
                                                             root: box.archive.path)
        #expect(result.removed == [empty.path])
        #expect(result.keptDSStoreOnly == [box.archive.appendingPathComponent("영상").path])
        #expect(fm.fileExists(atPath: box.archive.appendingPathComponent("사진/2026/2026-09/keep.jpg").path))
        #expect(fm.fileExists(atPath: box.archive.path))
    }

    @Test("심볼릭 링크 원본은 계획에서 확인 필요, 이동기도 따라가지 않고 거부한다")
    func symlinkRefused() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let target = ArchiveFixtures.write("real", to: box.root.appendingPathComponent("elsewhere/real.jpg"))
        let link = box.tray.appendingPathComponent("s/link.jpg")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try box.store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(link))], root: ArchivePaths.directory(box.tray))
        let record = try #require(try box.store.file(atPath: ArchivePaths.canonical(link)))
        let c = try box.store.createCollection(name: "가족")
        #expect(try box.plan(.move(sources: []), target: c, files: [record]).entries.first?.status == .symlink)
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])
        #expect(outcome.first?.error == .unsupportedSource(record.currentPath!))
        #expect(try String(contentsOf: target, encoding: .utf8) == "real")
    }
}

@Suite("재분류 — 실패·중단·복구·Undo (v0.1.2_B3 수리)", .serialized)
struct SmartArchiveReclassifyRecoveryTests {
    /// 보관된 파일 하나 + 이전 보관 모음 + 대상 모음.
    private func setup(_ box: ReclassSandbox, contents: String = "PAYLOAD") throws -> (ArchiveFileRecord, ArchiveCollection, ArchiveCollection) {
        let a = try box.archived("a.jpg", folder: "사진/2026/2026-09", contents: contents)
        let legacy = try box.linkLegacy()[0]
        let target = try box.store.createCollection(name: "주말 여행")
        return (try #require(try box.store.file(id: a.id)), legacy, target)
    }

    /// 파일 한 곳 · DB 경로 일치 · 내용 보존 · 소속/물리 모음이 실제 위치와 일치.
    private func consistent(_ box: ReclassSandbox, _ id: String, sha: String?, legacy: ArchiveCollection, target: ArchiveCollection) throws -> String {
        let record = try #require(try box.store.file(id: id))
        let old = box.archive.appendingPathComponent("사진/2026/2026-09/a.jpg").path
        let new = box.archive.appendingPathComponent("주말 여행/a.jpg").path
        let copies = [old, new].filter(box.exists)
        #expect(copies.count == 1)
        let at = try #require(copies.first)
        #expect(ArchivePaths.canonical(URL(fileURLWithPath: record.currentPath!)) == ArchivePaths.canonical(URL(fileURLWithPath: at)))
        #expect(record.lifecycle == .archived && box.sha(at) == sha)
        let primary = try box.store.primaryCollectionID(of: id)
        if at == new {
            #expect(try primary == target.id && (try box.members(target)) == [id] && (try box.members(legacy)).isEmpty)
        } else {
            #expect(try primary == legacy.id && (try box.members(legacy)) == [id] && (try box.members(target)).isEmpty)
        }
        #expect(try !box.store.hasActiveOperations())
        return at == new ? "new" : "old"
    }

    @Test("Scenario H: 이동 중 앱 종료(모든 단계, 같은/다른 볼륨) → 재시작 복구 후 파일·소속·물리 모음이 한 상태로 일치", arguments: ArchiveFaultPoint.allCases)
    func crashDuringMove(point: ArchiveFaultPoint) throws {
        for crossVolume in [false, true] {
            let box = try ReclassSandbox(); defer { box.cleanup() }
            let (a, legacy, target) = try setup(box, contents: "P-\(point.rawValue)-\(crossVolume)")
            let sha = box.sha(a.currentPath!)
            let plan = try box.plan(.move(sources: [legacy.id]), target: target, files: [a])
            let faulty = ArchiveMover(store: box.store)
            faulty.sameVolume = { _, _ in !crossVolume }
            faulty.fault = { if $0 == point { throw ArchiveFaultSimulation(point: point) } }
            _ = try ArchiveReclassifyExecutor.execute(plan, store: box.store, mover: faulty)
            let restarted = ArchiveMover(store: box.store)
            restarted.sameVolume = faulty.sameVolume
            _ = restarted.recover()
            let side = try consistent(box, a.id, sha: sha, legacy: legacy, target: target)
            // 복사·검증 전(계획 직후, 다른 볼륨 복사 직후)은 원래대로, 이름 바꾸기·검증 이후는 끝까지(해당 없는 지점은 정상 완료).
            let expectOld = point == .afterPlan || (crossVolume && point == .afterCopy)
            #expect(side == (expectOld ? "old" : "new"), "point \(point.rawValue) crossVolume \(crossVolume)")
        }
    }

    @Test("원본 제거 직후(source_removed) 종료 → 복구가 확정만 마무리한다")
    func crashAfterSourceRemoval() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let sha = box.sha(a.currentPath!)
        let faulty = ArchiveMover(store: box.store)
        faulty.sameVolume = { _, _ in false }
        faulty.fault = { if $0 == .afterLocationUpdate { throw ArchiveFaultSimulation(point: $0) } }
        _ = try ArchiveReclassifyExecutor.execute(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]), store: box.store, mover: faulty)
        // 원본 정리까지 끝났고 "committed" 기록 전에 꺼진 상태를 만든다.
        try FileManager.default.removeItem(atPath: a.currentPath!)
        try box.store.db.perform { try $0.execute("UPDATE archive_operations SET state = 'source_removed' WHERE state = 'finalized'") }
        _ = ArchiveMover(store: box.store).recover()
        #expect(try consistent(box, a.id, sha: sha, legacy: legacy, target: target) == "new")
    }

    @Test("옮기는 동안 원본이 바뀜(다른 볼륨) → 원본을 지우지 않고 둘 다 남김, recovery_required")
    func sourceMutationDuringMove() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let source = a.currentPath!
        let mutating = ArchiveMover(store: box.store)
        mutating.sameVolume = { _, _ in false }
        mutating.fault = { if $0 == .afterLocationUpdate { try Data("EDITED".utf8).write(to: URL(fileURLWithPath: source)) } }
        let result = try ArchiveReclassifyExecutor.execute(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]), store: box.store, mover: mutating)
        #expect(result.failures.first?.error == .sourceChanged(source))
        #expect(try String(contentsOfFile: source, encoding: .utf8) == "EDITED")
        #expect(try String(contentsOfFile: box.archive.appendingPathComponent("주말 여행/a.jpg").path, encoding: .utf8) == "PAYLOAD")
        #expect(try box.store.operations(where: "kind = 'relocate'").first?.state == .recoveryRequired)
        #expect(try !box.store.hasActiveOperations())                       // 복구가 계속 다시 시도하지 않는다
        _ = ArchiveMover(store: box.store).recover()
        #expect(box.exists(source))                                            // 복구도 원본을 지우지 않는다
    }

    @Test("대상 폴더 권한 실패 → 원본·소속 그대로")
    func destinationPermissionFailure() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let locked = box.archive.appendingPathComponent("주말 여행")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let result = try box.run(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]))
        #expect(result.failures.count == 1)
        #expect(try consistent(box, a.id, sha: box.sha(a.currentPath!), legacy: legacy, target: target) == "old")
    }

    @Test("디스크 가득 참(공간 부족) → 계획이 막고, 이동기도 복사하지 않음 — 원본·소속 그대로")
    func diskFull() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let plan = ArchiveReclassifyPlanner.plan(mode: .move(sources: [legacy.id]), target: target, context: try box.context([a]), options: .init(),
                                                 capacity: { _ in 1024 }, sameVolume: { _, _ in false })
        #expect(plan.blockingIssues.contains { $0.contains("공간이 부족") })
        let mover = ArchiveMover(store: box.store)
        mover.sameVolume = { _, _ in false }
        mover.capacity = { _ in 1024 }
        let outcome = mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.appendingPathComponent("주말 여행").path,
                                                        relocateArchived: true, change: try box.store.moveChange(fileID: a.id, target: target.id, sources: [legacy.id], physical: true))])
        guard case .insufficientSpace = outcome.first?.error else { Issue.record("expected insufficientSpace"); return }
        #expect(try consistent(box, a.id, sha: box.sha(a.currentPath!), legacy: legacy, target: target) == "old")
    }

    @Test("외장 볼륨 분리(복사 뒤 임시 파일·대상 폴더가 사라짐) → 복구는 원본 유지, 다시 연결돼 남은 임시 파일은 다음 복구가 지움")
    func externalVolumeDisconnection() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let sha = box.sha(a.currentPath!)
        let faulty = ArchiveMover(store: box.store)
        faulty.sameVolume = { _, _ in false }
        faulty.fault = { if $0 == .afterCopy { throw ArchiveFaultSimulation(point: $0) } }
        _ = try ArchiveReclassifyExecutor.execute(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]), store: box.store, mover: faulty)
        let op = try #require(try box.store.operations(where: "kind = 'relocate'").first)
        let temp = try #require(op.tempPath)
        let saved = try Data(contentsOf: URL(fileURLWithPath: temp))
        let volume = box.archive.appendingPathComponent("주말 여행")
        try FileManager.default.removeItem(at: volume)                    // "분리"
        _ = ArchiveMover(store: box.store).recover()
        #expect(try consistent(box, a.id, sha: sha, legacy: legacy, target: target) == "old")
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)   // "다시 연결" — 이전 임시 파일이 남아 있다
        try saved.write(to: URL(fileURLWithPath: temp))
        _ = ArchiveMover(store: box.store).recover()
        #expect(!box.exists(temp))
        #expect(box.exists(a.currentPath!))
    }

    @Test("Undo 충돌 — 원래 자리에 다른 파일이 생기면 덮어쓰지 않고 그 파일만 실패")
    func undoConflict() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let result = try box.run(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]))
        ArchiveFixtures.write("NEWCOMER", to: URL(fileURLWithPath: a.currentPath!))
        let undo = box.mover.undo(batchID: result.batchID)
        #expect(undo.first?.error == .destinationOccupied(a.currentPath!))
        #expect(try String(contentsOfFile: a.currentPath!, encoding: .utf8) == "NEWCOMER")
        #expect(try box.store.primaryCollectionID(of: a.id) == target.id && (try box.members(target)) == [a.id])
    }

    @Test("Undo 도중 앱 종료 → 복구가 Undo를 끝내고 원래 작업의 undone_by를 채움, 소속·물리 모음도 원래대로", arguments: [ArchiveFaultPoint.afterRename, .afterVerify, .afterLocationUpdate])
    func crashDuringUndo(point: ArchiveFaultPoint) throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        let sha = box.sha(a.currentPath!)
        let crossVolume = point != .afterRename
        let mover = ArchiveMover(store: box.store)
        mover.sameVolume = { _, _ in !crossVolume }
        let result = try ArchiveReclassifyExecutor.execute(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]), store: box.store, mover: mover)
        mover.fault = { if $0 == point { throw ArchiveFaultSimulation(point: point) } }
        _ = mover.undo(batchID: result.batchID)
        #expect(try box.store.hasActiveOperations())
        let restarted = ArchiveMover(store: box.store)
        restarted.sameVolume = mover.sameVolume
        _ = restarted.recover()
        #expect(try consistent(box, a.id, sha: sha, legacy: legacy, target: target) == "old")
        let original = try #require(try box.store.operations(where: "kind = 'relocate'").first)
        #expect(original.undoneBy != nil)
        #expect(box.mover.undo(batchID: result.batchID).first?.error == .nothingToUndo)   // 두 번 되돌리지 않음
    }

    @Test("Scenario I: 사용자 재분류 후 재분석·이전 보관 연결·물리 모음 채우기를 다시 해도 지정이 유지된다")
    func manualOverridePersists() throws {
        let box = try ReclassSandbox(); defer { box.cleanup() }
        let (a, legacy, target) = try setup(box)
        _ = try box.run(try box.plan(.move(sources: [legacy.id]), target: target, files: [a]))
        // 메타데이터 재분석(열 단위 갱신)·자동 분류·한 번만 도는 연결 작업을 다시 실행
        var r = try #require(try box.store.file(id: a.id)); r.metadata.latitude = 35.0; r.metadata.longitude = 129.0
        try box.store.update(r)
        _ = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: try box.store.inboxFiles(), root: box.archivePath, assigned: try box.store.userAssignedFileIDs()))
        #expect(try box.store.linkLegacyArchiveFolders(root: box.archivePath) == 0)
        #expect(try box.store.backfillPrimaryCollections(root: box.archivePath) == 0)
        #expect(try box.store.userAssignedFileIDs().contains(a.id))
        #expect(try box.store.primaryCollectionID(of: a.id) == target.id)
        #expect(try box.members(target) == [a.id] && (try box.members(legacy)).isEmpty)
        // 규칙 제안이 빠진 모음으로 다시 넣지 않는다(제외 기록).
        try box.store.addMembers(collectionID: legacy.id, fileIDs: [a.id], source: .rule)
        #expect(try box.members(legacy).isEmpty)
        #expect(try box.store.file(id: a.id)?.currentPath?.contains("주말 여행") == true)
    }
}

@Suite("재분류 — v4 마이그레이션·규모 (v0.1.2_B3 수리)", .serialized)
struct SmartArchiveV4MigrationTests {
    @Test("v3 → v4: 이전 보관 모음의 물리 모음을 한 번 채움, 파일 이동 없음, v3-backup, 반쯤 된 v3(표 없음)도 v3 표부터 다시 만든다")
    func migrateV3ToV4() throws {
        let dir = ArchiveFixtures.tempDir("v4-migrate")
        let url = dir.appendingPathComponent("archive.sqlite")
        let v3 = try ArchiveDatabase(url: url)
        try v3.perform { db in
            try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try ArchiveSchema.applyV3(db); try db.setUserVersion(3)
        }
        // B3(v3)가 만든 상태 그대로: 이전 보관 폴더의 보관 파일 3개 + 그 폴더의 "이전 보관" 모음(legacy_key).
        try v3.perform { db in
            try db.execute("""
                INSERT INTO collections (id, name, name_key, origin, legacy_key, created_at, updated_at)
                VALUES ('L', '사진 2026 2026-09 (이전 보관)', '사진 2026 2026-09 (이전 보관)', 'legacy', '사진/2026/2026-09', 0, 0)
                """)
            for i in 0..<3 {
                let path = "/Archive/사진/2026/2026-09/f\(i).jpg"
                try db.execute("""
                    INSERT INTO file_records (id, file_name, current_path, original_path, last_known_path, archive_path, source, received_at, lifecycle, location_status)
                    VALUES (?,?,?,?,?,?,'received',0,'ARCHIVED','LOCATION_VERIFIED')
                    """, [.text("F\(i)"), .text("f\(i).jpg"), .text(path), .text(path), .text(path), .text(path)])
                try db.execute("INSERT INTO collection_members (collection_id, file_id, source, created_at) VALUES ('L', ?, 'legacy', 0)", [.text("F\(i)")])
            }
        }
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try store.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("archive.sqlite.v3-backup").path))
        #expect(try store.backfillPrimaryCollections(root: "/Archive") == 3)
        let legacy = try #require(try store.collections().first)
        #expect(try store.storedFileIDs(in: legacy.id).count == 3)
        #expect(try store.files().allSatisfy { $0.currentPath?.hasPrefix("/Archive/사진/2026/2026-09/") == true })
        #expect(try store.backfillPrimaryCollections(root: "/Archive") == 0)        // 한 번만

        let half = dir.appendingPathComponent("half.sqlite")
        let halfDB = try ArchiveDatabase(url: half)
        try halfDB.perform { db in try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try db.setUserVersion(3) }
        let repaired = try ArchiveStore(database: ArchiveDatabase(url: half))
        #expect(try repaired.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        _ = try repaired.createCollection(name: "확인")
        #expect(try repaired.collections().count == 1)
    }

    @Test("규모 — 3,000개 이동 계획이 빠르다(회귀 감지용 상한)")
    func planScale() throws {
        let store = try ArchiveStore.inMemory()
        var files: [ArchiveFileRecord] = []
        try store.db.transaction { _ in
            for i in 0..<3_000 {
                var r = ArchiveStore.newRecord(for: ArchiveFixtures.inbox("/Archive/사진/2026/2026-09/IMG_\(i).jpg"))
                r.lifecycle = .archived; r.archivePath = r.currentPath
                try store.insert(r); files.append(r)
            }
        }
        let target = try store.createCollection(name: "대상")
        let ctx = ArchiveReclassifyContext(root: "/Archive", files: files)
        var plan: ArchiveReclassifyPlan?
        let seconds = ArchiveFixtures.seconds {
            plan = ArchiveReclassifyPlanner.plan(mode: .move(sources: []), target: target, context: ctx, options: .init(),
                                                 fileExists: { $0 == "/Archive" || $0.hasPrefix("/Archive/사진/") }, fileType: { _ in .typeRegular },
                                                 folderEntries: { _ in [] }, capacity: { _ in nil }, writable: { _ in true }, sameVolume: { _, _ in true })
        }
        print("[ReclassifyPerf] plan 3k: \(seconds)")
        #expect(plan?.moving.count == 3_000 && seconds < 2)
    }
}

@Suite("Release Notes — RELEASES.md (v0.1.2_B3)")
struct ReleaseNotesTests {
    private var repoRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }

    @Test("저장소 RELEASES.md: 앱 타깃 Version·Build와 같은 항목이 있고, 항목 식별자는 겹치지 않으며, 게시 날짜는 적힌 것만")
    func matchesProjectVersion() throws {
        let markdown = try String(contentsOf: repoRoot.appendingPathComponent("RELEASES.md"), encoding: .utf8)
        let entries = ReleaseNotesParser.parse(markdown)
        #expect(Set(entries.map(\.id)).count == entries.count)
        let pbx = try String(contentsOf: repoRoot.appendingPathComponent("Notch_Management.xcodeproj/project.pbxproj"), encoding: .utf8)
        func setting(_ key: String) -> String? {
            pbx.components(separatedBy: .newlines).first { $0.contains("\(key) = ") }?
                .components(separatedBy: " = ").last?.trimmingCharacters(in: CharacterSet(charactersIn: " ;"))
        }
        let version = try #require(setting("MARKETING_VERSION")), build = try #require(setting("CURRENT_PROJECT_VERSION").flatMap(Int.init))
        let current = try #require(ReleaseNotesParser.entry(in: entries, version: version, build: build))
        #expect(!current.status.isEmpty && !(current.added.isEmpty && current.fixed.isEmpty))
        #expect(ReleaseNotesParser.entry(in: entries, version: version, build: build + 1) == nil)   // 가까운 항목으로 대신하지 않음
        let b2 = try #require(ReleaseNotesParser.entry(in: entries, version: "0.1.2", build: 2))
        #expect(b2.releaseDate == "2026-11-03 09:15")
        #expect(ReleaseNotesParser.entry(in: entries, version: "0.1.1", build: 1)?.releaseDate == nil)   // 미게시 — 날짜를 만들지 않음
    }

    @Test("머리말 분류 — 추가·변경·수리·알려진 한계·상태, 그 밖은 세부, 수리 후보 표시")
    func classification() {
        let entries = ReleaseNotesParser.parse("""
        # History

        ## v9.9.9_B2 — 제목

        - 상태: 게시 2030-01-02 03:04 KST, 첫 줄
          이어지는 줄
        - 추가(동일 빌드 수리 후보 — 게시본에 없음): 새 기능
        - 변경: 바뀐 것
        - 수리(P0): 고친 것
        - 제거: 없앤 것
        - 알려진 한계·미검증: 남은 것
        - QA: 세부
        - 머리말 없는 문장
          - 하위 항목

        ## v9.9.9_B1
        - 게시: 2030-01-01 KST
        """)
        #expect(entries.count == 2)
        let e = entries[0]
        #expect(e.title == "제목" && e.releaseDate == "2030-01-02 03:04")
        #expect(e.status.first?.text == "게시 2030-01-02 03:04 KST, 첫 줄 이어지는 줄")
        #expect(e.added.first?.isRepairCandidate == true && e.added.first?.text == "새 기능")
        #expect(e.improved.map(\.text) == ["바뀐 것", "없앤 것"] && e.fixed.first?.qualifier == "P0")
        #expect(e.knownIssues.map(\.text) == ["남은 것"])
        #expect(e.details.map(\.label) == ["QA", "세부"] && e.details.last?.item.text.contains("· 하위 항목") == true)
        #expect(entries[1].releaseDate == "2030-01-01" && entries[1].title == nil)
    }
}
