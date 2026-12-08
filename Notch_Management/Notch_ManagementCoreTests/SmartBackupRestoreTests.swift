import Foundation
import Testing

// Smart Backup 복원(v0.1.3 B7) — 매체만으로 목록·미리보기, 파일/폴더/모음/세대 복원, 겹침 정책, SHA-256 검증, 빈 DB, 모음 재구성,
// 매체 불변(모든 파일·수정 시각·메타데이터). 임시 폴더만 쓴다(사용자 데이터 없음).

private final class RestoreCounter: @unchecked Sendable { var n = 0 }

/// 시험용 휴지통: 임시 "trash" 폴더로 옮긴다.
private struct RestoreFolderTrash: BackupTrash {
    let folder: URL
    func trash(_ url: URL) throws -> URL? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let to = folder.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: to)
        return to
    }
}

private struct RestoreFailingTrash: BackupTrash {
    func trash(_ url: URL) throws -> URL? { throw BackupError.io("trash-unsupported") }
}

private struct RestoreCollectionFixture {
    var root: URL
    var familyID: String
    var tripID: String
    var workID: String
}

private enum RestoreFixture {
    /// 2026-11-18 15:30(현지 시각) — 별도 폴더 이름 확인용.
    static let now: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 18; c.hour = 15; c.minute = 30
        return Calendar(identifier: .gregorian).date(from: c)!
    }()

    /// 실제 경로(`/private/var/…`) — 파일 레코드 경로 조회와 백업 루트 비교가 같은 문자열을 보게.
    static func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nb7r-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: BackupRealPath.resolve(url), isDirectory: true)
    }

    @discardableResult
    static func write(_ text: String, _ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    static func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    static func bump(_ url: URL, _ text: String) {
        write(text, url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
    }

    static func backupRoot(_ base: URL) throws -> (URL, String) {
        let root = base.appendingPathComponent("NotchManager_Backup", isDirectory: true)
        let id = UUID().uuidString
        let identity = BackupRootIdentity(schemaVersion: 1, backupRootID: id, createdAt: Date(), createdBy: "test", volumeUUIDAtCreation: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try BackupFileIO.writeSmallFile(try encoder.encode(identity), to: BackupManifestStore.metadataURL(root).appendingPathComponent(BackupLayout.rootIdentityFile))
        return (root, id)
    }

    static func item(_ path: URL, _ logical: String) -> BackupSourceItem {
        BackupSourceItem(sourceRecordID: nil, sourceType: .file, sourcePath: path.path, logicalPath: logical, collectionIDs: [],
                         originalRelativePath: nil, fingerprint: BackupFileIO.fingerprint(of: path)!)
    }

    /// 파일 세대 둘: 세대 1 → a.txt 바뀜 → 세대 2(모든 항목 다시). 세대 1의 a.txt 객체는 Versions/로 밀려난다.
    static func filesBackup(_ base: URL) throws -> URL {
        let (root, id) = try backupRoot(base)
        let a = write("alpha-1", base.appendingPathComponent("src/a.txt"))
        let r = write("report", base.appendingPathComponent("src/프로젝트/report.pdf"))
        let b = write("bravo", base.appendingPathComponent("src/프로젝트/sub/b.txt"))
        let k = write("한글 내용", base.appendingPathComponent("src/한글.txt"))
        func snapshot() -> BackupSourceSnapshot {
            BackupSourceSnapshot(id: UUID().uuidString, createdAt: Date(),
                                 items: [item(a, "Files/a.txt"), item(r, "Files/프로젝트/report.pdf"), item(b, "Files/프로젝트/sub/b.txt"), item(k, "Files/한글.txt")],
                                 emptyDirectories: ["Files/프로젝트/빈 폴더"], excluded: [], collections: [])
        }
        let engine = BackupEngine(root: root, backupRootID: id)
        let r1 = try engine.run(try engine.plan(snapshot: snapshot()), sessionID: "g1", profile: nil)
        bump(a, "alpha-2")
        let r2 = try engine.run(try engine.plan(snapshot: snapshot()), sessionID: "g2", profile: nil)
        #expect(r1.state == .completed && r2.state == .completed && r2.displaced == 1)
        return root
    }

    /// 선반 모음(가족 기록 ⊃ 여행, 업무 자료)을 실제 원본 스냅샷 생성기로 백업한다.
    /// x = 가족 기록, y = 여행(+상위), z = 여행(+상위) + 업무 자료(관계없는 두 모음 → 매체에 두 사본).
    static func collectionBackup(_ base: URL) throws -> RestoreCollectionFixture {
        let store = try ArchiveStore.inMemory()
        func record(_ name: String, _ text: String) throws -> ArchiveFileRecord {
            let url = write(text, base.appendingPathComponent("tray/\(name)"))
            let r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: url.path, name: name, size: Int64(text.utf8.count), addedAt: Date(),
                                                                 origin: nil, isDirectory: false))
            try store.insert(r)
            return r
        }
        let x = try record("x.jpg", "x-data")
        let y = try record("y.jpg", "y-data")
        let z = try record("z.jpg", "z-data")
        let family = try store.createCollection(name: "가족 기록", fileIDs: [x.id, y.id, z.id])
        let trip = try store.createSubgroup(parent: family, name: "여행", folder: "가족 기록/여행")
        try store.addMembers(collectionID: trip.id, fileIDs: [y.id, z.id])
        let work = try store.createCollection(name: "업무 자료", fileIDs: [z.id])
        let snapshot = try BackupSourceResolver(store: store).resolve(BackupSelection(collectionIDs: [family.id, work.id]))
        let (root, id) = try backupRoot(base)
        let engine = BackupEngine(root: root, backupRootID: id)
        let result = try engine.run(try engine.plan(snapshot: snapshot), sessionID: "c1", profile: nil)
        #expect(result.state == .completed && result.copied == 4, "x, y, z(여행), z(업무 자료)")
        return RestoreCollectionFixture(root: root, familyID: family.id, tripID: trip.id, workID: work.id)
    }

    /// 매체 전체(숨김·메타데이터·저널 포함): 상대 경로 → 종류|크기|수정 시각(ns)|내용 해시.
    static func driveState(_ root: URL) -> [String: String] {
        var out: [String: String] = [:]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else { return out }
        let base = root.standardizedFileURL.path
        for case let url as URL in walker {
            let path = url.standardizedFileURL.path
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            let ns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            let kind = st.st_mode & S_IFMT
            let hash = kind == S_IFREG ? ((try? BackupFileIO.sha256(of: url)) ?? "?") : "-"
            out[String(path.dropFirst(base.count + 1))] = "\(kind)|\(st.st_size)|\(ns)|\(hash)"
        }
        return out
    }

    /// 폴더 안 모든 상대 경로(숨김 포함).
    static func listAll(_ dir: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: []) else { return [] }
        let base = dir.standardizedFileURL.path
        return walker.compactMap { ($0 as? URL).map { String($0.standardizedFileURL.path.dropFirst(base.count + 1)) } }.sorted()
    }

    static func expectedSeparateName(_ sequence: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return "NotchManager 복원 \(f.string(from: now)) (v\(sequence))"
    }

    static func objectID(_ root: URL, sequence: Int, logical: String) throws -> String {
        try #require(try BackupManifestStore.loadGeneration(root: root, sequence: sequence).entries.first { $0.logicalPath == logical }).objectID
    }
}

@Suite("Smart Backup 복원 — 매체만으로 미리보기·복원·모음 재구성(v0.1.3 B7)", .serialized)
struct SmartBackupRestoreTests {
    @Test("목록: 매체만으로 세대(최신 먼저·완전 여부·항목 수·용량)와 트리(Collections 모음 노드·Files·빈 폴더)")
    func catalogFromDriveOnly() throws {
        let base = RestoreFixture.temp("catalog"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let catalog = try BackupRestoreCatalog.load(root: root)
        #expect(catalog.generations.map(\.sequence) == [2, 1])
        #expect(catalog.generations.allSatisfy { $0.complete && $0.fileAvailable && $0.entryCount == 4 })
        #expect(catalog.generations.first?.totalBytes == Int64("alpha-2report".utf8.count + "bravo".utf8.count + "한글 내용".utf8.count))
        let tree = try catalog.tree(sequence: 2)
        let files = try #require(tree.children.first { $0.logicalPath == "Files" })
        #expect(files.kind == .group && files.fileCount == 4)
        let project = try #require(files.children.first { $0.name == "프로젝트" })
        #expect(project.kind == .folder && project.fileCount == 2)
        // 폴더 먼저, 그다음 파일(같은 종류 안의 순서는 현재 로캘의 Finder식 정렬).
        #expect(Set(project.children.prefix(2).map(\.name)) == ["sub", "빈 폴더"] && project.children.last?.name == "report.pdf")

        let cbase = RestoreFixture.temp("catalog-col"); defer { try? FileManager.default.removeItem(at: cbase) }
        let fx = try RestoreFixture.collectionBackup(cbase)
        let ctree = try BackupRestoreCatalog.load(root: fx.root).tree(sequence: 1)
        let collections = try #require(ctree.children.first { $0.logicalPath == "Collections" })
        let family = try #require(collections.children.first { $0.collectionID == fx.familyID })
        #expect(family.kind == .collection && family.name == "가족 기록" && family.fileCount == 3)
        let trip = try #require(family.children.first { $0.collectionID == fx.tripID })
        #expect(trip.name == "여행" && trip.logicalPath == "Collections/가족 기록/여행" && trip.fileCount == 2)
    }

    @Test("단일 파일: 기본은 새 별도 폴더(이름에 날짜·세대), 실행 때 그 폴더가 생겼으면 \" (2)\" — 기존 폴더에 쓰지 않는다")
    func singleFileIntoSeparateFolder() throws {
        let base = RestoreFixture.temp("single"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let before = RestoreFixture.driveState(root)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: dest, now: RestoreFixture.now)
        #expect(plan.collision == .separateFolder && plan.blockingProblems.isEmpty)
        #expect(plan.restoreRoot.lastPathComponent == RestoreFixture.expectedSeparateName(2))
        #expect(!FileManager.default.fileExists(atPath: plan.restoreRoot.path), "preview writes nothing")
        #expect(plan.fileCount == 1 && plan.totalBytes == 7 && plan.items.first?.relativePath == "a.txt" && plan.conflicts.isEmpty)
        let twin = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "files/A.TXT"), destination: dest, now: RestoreFixture.now)
        #expect(twin.fileCount == 1, "selection matches case-insensitively")

        let result = try BackupRestorer().run(plan)
        #expect(result.state == .completed && result.restoredCount == 1 && result.bytes == 7)
        #expect(RestoreFixture.read(plan.restoreRoot.appendingPathComponent("a.txt")) == "alpha-2")
        let second = try BackupRestorer().run(twin)
        #expect(second.state == .completed)
        #expect(second.restoreRoot.lastPathComponent == RestoreFixture.expectedSeparateName(2) + " (2)")
        #expect(RestoreFixture.listAll(plan.restoreRoot) == ["a.txt"], "first folder untouched, no temp files")
        #expect(RestoreFixture.driveState(root) == before, "backup drive untouched")
    }

    @Test("폴더: 그 폴더 이름부터 하위 구조 그대로(빈 폴더 포함)")
    func folderRestoreKeepsStructure() throws {
        let base = RestoreFixture.temp("folder"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .folder(logicalPath: "Files/프로젝트/"), destination: dest,
                                                 collision: .newName)
        #expect(plan.restoreRoot == dest && plan.fileCount == 2)
        #expect(plan.folders == ["프로젝트", "프로젝트/sub", "프로젝트/빈 폴더"])
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .completed && result.restoredCount == 2 && result.directoriesCreated == 1)
        #expect(RestoreFixture.read(dest.appendingPathComponent("프로젝트/report.pdf")) == "report")
        #expect(RestoreFixture.read(dest.appendingPathComponent("프로젝트/sub/b.txt")) == "bravo")
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dest.appendingPathComponent("프로젝트/빈 폴더").path, isDirectory: &isDir) && isDir.boolValue)
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("a.txt").path))
    }

    @Test("세대 복원: 세대 1은 Versions/의 이전 내용, 세대 2는 새 내용 — 놓는 경로는 논리 경로, 매체는 그대로")
    func generationRestoreOldAndNew() throws {
        let base = RestoreFixture.temp("generation"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let before = RestoreFixture.driveState(root)
        let plan1 = try BackupRestorePlanner.plan(root: root, generation: 1, selection: .generation, destination: dest, now: RestoreFixture.now)
        let old = try #require(plan1.items.first { $0.logicalPath == "Files/a.txt" })
        #expect(old.physicalPath.hasPrefix("Versions/") && old.relativePath == "Files/a.txt", "\(old.physicalPath)")
        #expect(plan1.fileCount == 4 && plan1.unrestorable.isEmpty)
        let r1 = try BackupRestorer().run(plan1)
        #expect(r1.state == .completed && r1.restoredCount == 4)
        #expect(RestoreFixture.read(r1.restoreRoot.appendingPathComponent("Files/a.txt")) == "alpha-1")
        #expect(FileManager.default.fileExists(atPath: r1.restoreRoot.appendingPathComponent("Files/프로젝트/빈 폴더").path))

        let plan2 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation, destination: dest, now: RestoreFixture.now)
        #expect(plan2.restoreRoot != r1.restoreRoot, "next separate folder")
        let r2 = try BackupRestorer().run(plan2)
        #expect(r2.state == .completed && RestoreFixture.read(r2.restoreRoot.appendingPathComponent("Files/a.txt")) == "alpha-2")
        #expect(RestoreFixture.read(r2.restoreRoot.appendingPathComponent("Files/한글.txt")) == "한글 내용")
        #expect(RestoreFixture.driveState(root) == before, "backup drive untouched (files, mtimes, manifest, journal)")
    }

    @Test("모음 복원: 하위 모음까지(맨 위 모음 폴더 이름부터), 여러 모음, 하위 모음만 고르면 그 폴더부터")
    func collectionRestoreNested() throws {
        let base = RestoreFixture.temp("collections"); defer { try? FileManager.default.removeItem(at: base) }
        let fx = try RestoreFixture.collectionBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let family = try BackupRestorePlanner.plan(root: fx.root, generation: 1, selection: .collections([fx.familyID]), destination: dest, now: RestoreFixture.now)
        #expect(Set(family.items.map(\.relativePath)) == ["가족 기록/x.jpg", "가족 기록/여행/y.jpg", "가족 기록/여행/z.jpg"])
        #expect(Set(family.collections.map(\.id)) == [fx.familyID, fx.tripID], "descendants included, unrelated collection excluded")
        let result = try BackupRestorer().run(family)
        #expect(result.state == .completed && result.restoredCount == 3)
        #expect(RestoreFixture.read(result.restoreRoot.appendingPathComponent("가족 기록/여행/y.jpg")) == "y-data")

        let multi = try BackupRestorePlanner.plan(root: fx.root, generation: 1, selection: .collections([fx.tripID, fx.workID]), destination: dest, now: RestoreFixture.now)
        #expect(Set(multi.items.map(\.relativePath)) == ["여행/y.jpg", "여행/z.jpg", "업무 자료/z.jpg"])
        let tripOnly = try #require(multi.items.first { $0.relativePath == "여행/z.jpg" })
        // 배치한 모음(여행)이 먼저, 이어서 그 파일이 속한 조상 모음(가족 기록) — resolver가 모든 소속을 기록(지시서 §13.6).
        #expect(tripOnly.collectionIDs == [fx.tripID, fx.familyID])
    }

    @Test("새 Mac·빈 DB: 백업 루트 폴더만으로 세대 복원 → 빈 선반 DB에 모음 트리(새 id·부모 관계)·레코드·소속(두 모음 소속 유지) 재구성")
    func emptyDatabaseNewMac() throws {
        let base = RestoreFixture.temp("newmac"); defer { try? FileManager.default.removeItem(at: base) }
        let fx = try RestoreFixture.collectionBackup(base)
        try FileManager.default.removeItem(at: base.appendingPathComponent("tray"))   // 원래 Mac의 파일·DB는 없다
        let dest = base.appendingPathComponent("restored", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let before = RestoreFixture.driveState(fx.root)

        let plan = try BackupRestorePlanner.plan(root: fx.root, generation: 1, selection: .generation, destination: dest, now: RestoreFixture.now)
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .completed && result.restoredCount == 4)
        let store = try ArchiveStore.inMemory()
        let report = try BackupCollectionReconstructor(store: store).reconstruct(files: result.restored, collections: plan.collections)
        #expect(report.problems.isEmpty && report.unknownCollectionIDs.isEmpty)
        #expect(report.collections.count == 3 && report.recordsCreated == 3 && report.extraCopies.count == 1)
        let ids = report.idMap
        #expect(Set(ids.keys) == [fx.familyID, fx.tripID, fx.workID])
        #expect(Set(ids.values).isDisjoint(with: [fx.familyID, fx.tripID, fx.workID]), "always new ids")
        let family = try #require(try store.collection(id: ids[fx.familyID]!))
        let trip = try #require(try store.collection(id: ids[fx.tripID]!))
        #expect(family.name == "가족 기록" && family.parentID == nil)
        #expect(trip.parentID == family.id && trip.displayName == "여행" && trip.archiveFolder == "가족 기록/여행")
        let tripMembers = Set(try store.members(of: trip.id).map(\.fileName))
        let workMembers = try store.members(of: ids[fx.workID]!)
        #expect(tripMembers == ["y.jpg", "z.jpg"])
        #expect(workMembers.map(\.fileName) == ["z.jpg"])
        let zInTrip = try #require(try store.members(of: trip.id).first { $0.fileName == "z.jpg" })
        #expect(workMembers.first?.id == zInTrip.id, "one record keeps both memberships")
        #expect(Set(try store.members(of: family.id).map(\.fileName)) == ["x.jpg", "y.jpg", "z.jpg"], "parent membership restored too (resolver records ancestors)")
        let x = try #require(try store.file(atPath: result.restoreRoot.appendingPathComponent("Collections/가족 기록/x.jpg").path))
        #expect(x.sha256 != nil && x.currentPath?.hasPrefix(dest.path) == true)
        #expect(RestoreFixture.driveState(fx.root) == before)
    }

    @Test("겹침 정책: 새 이름·건너뛰기·명시적 덮어쓰기(휴지통)·휴지통 실패는 건너뜀, 대소문자·NFC 무시로 겹침 판단")
    func collisionPolicies() throws {
        let base = RestoreFixture.temp("collide"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let before = RestoreFixture.driveState(root)
        func freshDest(_ name: String) throws -> URL {
            let dest = base.appendingPathComponent(name, isDirectory: true)
            RestoreFixture.write("mine", dest.appendingPathComponent("A.TXT"))
            RestoreFixture.write("내 파일", dest.appendingPathComponent("한글.txt".decomposedStringWithCanonicalMapping))
            return dest
        }
        // 기본(별도 폴더): 겹침 없음, 기존 파일 그대로
        let d0 = try freshDest("d0")
        let p0 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d0, now: RestoreFixture.now)
        #expect(p0.conflicts.isEmpty)
        _ = try BackupRestorer().run(p0)
        #expect(RestoreFixture.read(d0.appendingPathComponent("A.TXT")) == "mine")

        // 새 이름
        let d1 = try freshDest("d1")
        let p1 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d1, collision: .newName)
        #expect(p1.conflicts.count == 1 && p1.conflicts.first?.existingRelativePath == "A.TXT")
        #expect(p1.items.first?.action == .placeRenamed && p1.items.first?.relativePath == "a (1).txt")
        let r1 = try BackupRestorer().run(p1)
        #expect(r1.state == .completed && RestoreFixture.read(d1.appendingPathComponent("a (1).txt")) == "alpha-2")
        #expect(RestoreFixture.read(d1.appendingPathComponent("A.TXT")) == "mine")
        let pk = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/한글.txt"), destination: d1, collision: .newName)
        #expect(pk.conflicts.count == 1, "NFD existing name collides with NFC logical name")

        // 건너뛰기: 정책대로 건너뜀은 완료
        let d2 = try freshDest("d2")
        let p2 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d2, collision: .skipExisting)
        #expect(p2.fileCount == 0 && p2.expectedSkipped == 1)
        let r2 = try BackupRestorer().run(p2)
        #expect(r2.state == .completed && r2.restoredCount == 0 && r2.skipped.first?.planned == true)
        #expect(RestoreFixture.read(d2.appendingPathComponent("A.TXT")) == "mine")

        // 명시적 덮어쓰기: 기존 파일은 휴지통으로(영구 삭제 없음)
        let d3 = try freshDest("d3")
        let trashDir = base.appendingPathComponent("trash", isDirectory: true)
        let p3 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d3, collision: .overwrite)
        #expect(p3.expectedOverwritten == 1)
        let r3 = try BackupRestorer(trash: RestoreFolderTrash(folder: trashDir)).run(p3)
        #expect(r3.state == .completed && r3.trashed.count == 1)
        #expect(RestoreFixture.read(d3.appendingPathComponent("a.txt")) == "alpha-2")
        let trashedTo = try #require(r3.trashed.first?.trashedTo)
        #expect(RestoreFixture.read(URL(fileURLWithPath: trashedTo)) == "mine")

        // 휴지통 실패 → 건너뛰고 보고(기존 파일 그대로, 완료로 표시하지 않음)
        let d4 = try freshDest("d4")
        let p4 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d4, collision: .overwrite)
        let r4 = try BackupRestorer(trash: RestoreFailingTrash()).run(p4)
        #expect(r4.state == .failed && r4.restoredCount == 0 && r4.skipped.first?.reason.hasPrefix("trash-failed") == true)
        #expect(RestoreFixture.read(d4.appendingPathComponent("A.TXT")) == "mine")
        #expect(RestoreFixture.listAll(d4).sorted() == ["A.TXT", "한글.txt".decomposedStringWithCanonicalMapping].sorted(), "no temp files left")

        // 미리보기 뒤에 생긴 파일은 덮어쓰지 않고 새 이름
        let d5 = base.appendingPathComponent("d5", isDirectory: true)
        try FileManager.default.createDirectory(at: d5, withIntermediateDirectories: true)
        let p5 = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .file(logicalPath: "Files/a.txt"), destination: d5, collision: .overwrite)
        #expect(p5.items.first?.action == .place)
        RestoreFixture.write("late", d5.appendingPathComponent("a.txt"))
        let r5 = try BackupRestorer(trash: RestoreFailingTrash()).run(p5)
        #expect(r5.renamedAtRun == 1 && RestoreFixture.read(d5.appendingPathComponent("a.txt")) == "late")
        #expect(RestoreFixture.read(d5.appendingPathComponent("a (1).txt")) == "alpha-2")
        #expect(RestoreFixture.driveState(root) == before)
    }

    @Test("손상된 객체(같은 크기·다른 내용): 그 항목은 checksum 실패로 남고 복원 수에 들지 않는다(임시 파일 없음), 매체는 그대로")
    func corruptedObjectFails() throws {
        let base = RestoreFixture.temp("corrupt"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        let object = try #require(manifest.objects[try RestoreFixture.objectID(root, sequence: 2, logical: "Files/프로젝트/sub/b.txt")])
        RestoreFixture.write("BRAVO", root.appendingPathComponent(object.physicalPath))   // 같은 크기, 다른 내용
        let before = RestoreFixture.driveState(root)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .folder(logicalPath: "Files/프로젝트"), destination: dest, collision: .newName)
        #expect(plan.unrestorable.isEmpty && plan.fileCount == 2, "size matches — only hashing can tell")
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .partial && result.restoredCount == 1)
        #expect(result.failed.map(\.logicalPath) == ["Files/프로젝트/sub/b.txt"] && result.failed.first?.reason == "checksum-mismatch")
        #expect(!result.restored.contains { $0.logicalPath.hasSuffix("b.txt") })
        #expect(!FileManager.default.fileExists(atPath: dest.appendingPathComponent("프로젝트/sub/b.txt").path))
        #expect(!RestoreFixture.listAll(dest).contains { $0.contains(BackupLayout.tempPrefix) })
        #expect(RestoreFixture.driveState(root) == before)
    }

    @Test("없는·휴지통 객체는 미리보기에서 복원 불가로 보이고, 나머지만 복원(결과는 일부)")
    func missingObjectUnrestorable() throws {
        let base = RestoreFixture.temp("missing"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        var manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        let reportID = try RestoreFixture.objectID(root, sequence: 2, logical: "Files/프로젝트/report.pdf")
        let hangulID = try RestoreFixture.objectID(root, sequence: 2, logical: "Files/한글.txt")
        try FileManager.default.removeItem(at: root.appendingPathComponent(manifest.objects[reportID]!.physicalPath))
        manifest.objects[hangulID]?.state = .trashed
        try BackupManifestStore.save(manifest, root: root)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation, destination: dest, now: RestoreFixture.now)
        let reasons = Dictionary(uniqueKeysWithValues: plan.unrestorable.map { ($0.logicalPath, $0.reason) })
        #expect(reasons == ["Files/프로젝트/report.pdf": "physical-missing", "Files/한글.txt": "object-trashed"])
        #expect(plan.fileCount == 2 && plan.expectedUnrestorable == 2)
        let tree = try BackupRestoreCatalog.load(root: root).tree(sequence: 2)
        #expect(tree.unavailableCount == 1, "tree uses manifest state only (trashed); missing physical file shows in preview")
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .partial && result.restoredCount == 2 && result.unrestorable.count == 2)
    }

    @Test("취소: 이미 복원한 파일은 남기고 cancelled, 확정 직전 충돌: 앞 항목은 남고 그 항목은 놓이지 않음(임시 파일 정리)")
    func cancellationAndCrash() throws {
        let base = RestoreFixture.temp("cancel"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation, destination: dest, now: RestoreFixture.now)
        #expect(plan.fileCount == 4)
        var started = 0
        // 두 번째 항목을 시작하면(진행 보고 filesDone == 1) 취소 — 그 항목의 복사 루프가 멈춘다.
        let result = try BackupRestorer().run(plan, progress: { p in started = max(started, p.filesDone) }, cancelled: { started >= 1 })
        #expect(result.state == .cancelled && result.restoredCount == 1 && result.notAttempted == 3)
        let first = try #require(result.restored.first)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(!RestoreFixture.listAll(result.restoreRoot).contains { $0.contains(BackupLayout.tempPrefix) })

        let commits = RestoreCounter()
        let faults = BackupFaults { point in
            if point == .beforeRestoreCommit {
                commits.n += 1
                if commits.n == 2 { throw BackupSimulatedCrash() }
            }
        }
        let crashPlan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation, destination: dest, now: RestoreFixture.now)
        #expect(throws: BackupSimulatedCrash.self) { try BackupRestorer().run(crashPlan, faults: faults) }
        let left = RestoreFixture.listAll(crashPlan.restoreRoot)
        #expect(left.contains("Files/a.txt") && !left.contains("Files/프로젝트/report.pdf"), "\(left)")
        #expect(left.contains { $0.contains(BackupLayout.tempPrefix) }, "crash leaves the temp file like a killed app")
        #expect(BackupRestorer.removeTempFiles(under: crashPlan.restoreRoot, sourceRoot: root) == 1)
        #expect(!RestoreFixture.listAll(crashPlan.restoreRoot).contains { $0.contains(BackupLayout.tempPrefix) })
    }

    @Test("손으로 고친 세대 파일의 위험한 경로(../)는 복원 불가, 복원 위치가 백업 루트 안이면 시작하지 않는다")
    func unsafePathsAndDestinationInsideBackup() throws {
        let base = RestoreFixture.temp("unsafe"); defer { try? FileManager.default.removeItem(at: base) }
        let root = try RestoreFixture.filesBackup(base)
        var gen = try BackupManifestStore.loadGeneration(root: root, sequence: 2)
        let index = try #require(gen.entries.firstIndex { $0.logicalPath == "Files/a.txt" })
        gen.entries[index].logicalPath = "../../escape.txt"
        gen.emptyDirectories.append("../outside")
        try BackupFileIO.writeSmallFile(try BackupManifestStore.encoder.encode(gen), to: BackupManifestStore.generationURL(root, sequence: 2))
        let before = RestoreFixture.driveState(root)
        let dest = base.appendingPathComponent("dest/inner", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation, destination: dest, collision: .newName)
        #expect(Set(plan.unrestorable.filter { $0.reason == "invalid-path" }.map(\.logicalPath)) == ["../../escape.txt", "../outside"])
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .partial && result.restoredCount == 3)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escape.txt").path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("dest/outside").path))

        let inside = try BackupRestorePlanner.plan(root: root, generation: 2, selection: .generation,
                                                   destination: root.appendingPathComponent("Files", isDirectory: true), collision: .newName)
        #expect(!inside.blockingProblems.isEmpty)
        #expect(throws: BackupError.self) { try BackupRestorer().run(inside) }
        #expect(RestoreFixture.driveState(root) == before)
    }

    @Test("모음 재구성: 같은 이름 모음이 있으면 \"(복원)\"으로 따로(합치지 않음), 다시 하면 \"(복원 2)\"·레코드는 경로로 재사용")
    func reconstructionWithExistingNames() throws {
        let base = RestoreFixture.temp("reconstruct"); defer { try? FileManager.default.removeItem(at: base) }
        let fx = try RestoreFixture.collectionBackup(base)
        let dest = base.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let plan = try BackupRestorePlanner.plan(root: fx.root, generation: 1, selection: .collections([fx.familyID]), destination: dest, now: RestoreFixture.now)
        let result = try BackupRestorer().run(plan)
        #expect(result.state == .completed)

        let store = try ArchiveStore.inMemory()
        let existing = try store.createCollection(name: "가족 기록")
        let report = try BackupCollectionReconstructor(store: store).reconstruct(files: result.restored, collections: plan.collections)
        let family = try #require(report.collections.first { $0.oldID == fx.familyID })
        let trip = try #require(report.collections.first { $0.oldID == fx.tripID })
        #expect(family.finalName == "가족 기록 (복원)" && family.renamed && family.newID != existing.id)
        #expect(trip.finalName == "가족 기록 (복원) · 여행" && trip.newParentID == family.newID && !trip.renamed)
        #expect(try store.collection(id: trip.newID)?.archiveFolder == "가족 기록 (복원)/여행")
        #expect(try store.members(of: existing.id).isEmpty, "existing collection not merged")
        #expect(report.recordsCreated == 3 && report.extraCopies.isEmpty)

        let again = try BackupCollectionReconstructor(store: store).reconstruct(files: result.restored, collections: plan.collections)
        #expect(again.collections.first { $0.oldID == fx.familyID }?.finalName == "가족 기록 (복원 2)")
        #expect(again.recordsCreated == 0 && again.recordsReused == 3)
        #expect(Set(again.idMap.values).isDisjoint(with: Set(report.idMap.values)))
    }
}
