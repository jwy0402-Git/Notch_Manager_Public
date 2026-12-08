import Foundation
import Testing

// Smart Backup 엔진(v0.1.3 B7) — 원본 스냅샷·증분 백업·이전 버전 보호·충돌 이름·복구·검증. 임시 폴더만 쓴다(사용자 데이터 없음).

/// @Sendable 결함 훅 안에서 세는 상자.
private final class Counter: @unchecked Sendable { var n = 0 }

private enum EngineFixture {
    static func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nb7-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func write(_ text: String, _ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    /// 백업 루트 + 루트 id 파일.
    static func backupRoot(_ base: URL, id: String = UUID().uuidString) throws -> (URL, String) {
        let root = base.appendingPathComponent("NotchManager_Backup", isDirectory: true)
        let identity = BackupRootIdentity(schemaVersion: 1, backupRootID: id, createdAt: Date(), createdBy: "test", volumeUUIDAtCreation: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try BackupFileIO.writeSmallFile(try encoder.encode(identity), to: BackupManifestStore.metadataURL(root).appendingPathComponent(BackupLayout.rootIdentityFile))
        return (root, id)
    }

    static func item(_ path: URL, logical: String, collections: [String] = []) -> BackupSourceItem {
        BackupSourceItem(sourceRecordID: nil, sourceType: .file, sourcePath: path.path, logicalPath: logical, collectionIDs: collections,
                         originalRelativePath: nil, fingerprint: BackupFileIO.fingerprint(of: path)!)
    }

    static func snapshot(_ items: [BackupSourceItem], empty: [String] = []) -> BackupSourceSnapshot {
        BackupSourceSnapshot(id: UUID().uuidString, createdAt: Date(), items: items, emptyDirectories: empty, excluded: [], collections: [])
    }

    static func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    static func names(_ dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

    static func bump(_ url: URL, _ text: String) {
        write(text, url)
        // 같은 초 안에 다시 쓰여도 바뀐 것으로 보이게 수정 시각을 확실히 옮긴다.
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
    }
}

@Suite("Smart Backup 엔진 — 증분 백업·이전 버전·복구(v0.1.3 B7)", .serialized)
struct SmartBackupEngineTests {
    @Test("첫 백업 → 다시 실행은 재사용, 바뀐 파일은 이전 버전을 Versions/로 밀어내고 새로 복사, 원본은 그대로")
    func incrementalWithVersioning() throws {
        let base = EngineFixture.temp("incr"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let a = EngineFixture.write("alpha-1", base.appendingPathComponent("src/a.txt"))
        let b = EngineFixture.write("bravo", base.appendingPathComponent("src/b.txt"))
        let engine = BackupEngine(root: root, backupRootID: id)
        let snap1 = EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt"), EngineFixture.item(b, logical: "Collections/모음/b.txt")], empty: ["Files/빈 폴더"])
        let plan1 = try engine.plan(snapshot: snap1)
        #expect(plan1.newCount == 2 && plan1.blockingProblems.isEmpty)
        let r1 = try engine.run(plan1, sessionID: "s1", profile: nil)
        #expect(r1.state == .completed && r1.copied == 2 && r1.verified == 2)
        #expect(EngineFixture.read(root.appendingPathComponent("Files/a.txt")) == "alpha-1")
        #expect(EngineFixture.read(root.appendingPathComponent("Collections/모음/b.txt")) == "bravo")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Files/빈 폴더").path), "empty directory kept")
        #expect(EngineFixture.read(a) == "alpha-1", "source untouched")

        // 바뀌지 않음 → 재사용(다시 복사하지 않음)
        let plan2 = try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt"), EngineFixture.item(b, logical: "Collections/모음/b.txt")]))
        #expect(plan2.reuseCount == 2 && plan2.bytesToWrite == 0)
        let r2 = try engine.run(plan2, sessionID: "s2", profile: nil)
        #expect(r2.copied == 0 && r2.reused == 2)

        // a가 바뀜 → 이전 버전은 Versions/로, 새 내용은 제자리. 세대 1은 여전히 이전 내용을 가리킨다.
        EngineFixture.bump(a, "alpha-2")
        let plan3 = try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")]))
        #expect(plan3.changedCount == 1)
        let r3 = try engine.run(plan3, sessionID: "s3", profile: nil)
        #expect(r3.copied == 1 && r3.displaced == 1)
        #expect(EngineFixture.read(root.appendingPathComponent("Files/a.txt")) == "alpha-2")
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(manifest.generations.map(\.sequence) == [1, 2, 3])
        let gen1 = try BackupManifestStore.loadGeneration(root: root, sequence: 1)
        let oldEntry = try #require(gen1.entries.first { $0.logicalPath == "Files/a.txt" })
        let oldObject = try #require(manifest.objects[oldEntry.objectID])
        #expect(oldObject.physicalPath.hasPrefix("Versions/"), "\(oldObject.physicalPath)")
        #expect(EngineFixture.read(root.appendingPathComponent(oldObject.physicalPath)) == "alpha-1", "generation 1 stays restorable")
        // 원본 삭제는 대상에 전파되지 않는다
        try FileManager.default.removeItem(at: b)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")])), sessionID: "s4", profile: nil)
        #expect(EngineFixture.read(root.appendingPathComponent("Collections/모음/b.txt")) == "bravo")
        #expect(BackupJournal.pending(root: root).isEmpty)
    }

    @Test("대상 사본이 사라지면 복구 복사, 매니페스트가 모르는 파일이 자리에 있으면 덮어쓰지 않고 새 이름(원래 이름 기록)")
    func repairAndCollision() throws {
        let base = EngineFixture.temp("repair"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let a = EngineFixture.write("A", base.appendingPathComponent("src/a.txt"))
        let engine = BackupEngine(root: root, backupRootID: id)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")])), sessionID: "s1", profile: nil)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Files/a.txt"))
        let plan = try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")]))
        #expect(plan.repairCount == 1)
        _ = try engine.run(plan, sessionID: "s2", profile: nil)
        #expect(EngineFixture.read(root.appendingPathComponent("Files/a.txt")) == "A")

        // 다른 도구가 둔 파일(매니페스트 밖)과 이름이 겹침 → 그대로 두고 새 이름
        let c = EngineFixture.write("C-new", base.appendingPathComponent("src/c.txt"))
        EngineFixture.write("someone else's", root.appendingPathComponent("Files/c.txt"))
        let r = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(c, logical: "Files/c.txt")])), sessionID: "s3", profile: nil)
        #expect(r.renamedForCollision == 1)
        #expect(EngineFixture.read(root.appendingPathComponent("Files/c.txt")) == "someone else's")
        #expect(EngineFixture.read(root.appendingPathComponent("Files/c (1).txt")) == "C-new")
        let gen = try BackupManifestStore.loadGeneration(root: root, sequence: 3)
        #expect(gen.entries.first?.originalName == "c.txt")
    }

    @Test("복사 도중 원본이 바뀌면 그 항목은 실패(완료로 표시하지 않음), 세대는 일부(complete=false)로 남는다")
    func sourceChangedDuringCopy() throws {
        let base = EngineFixture.temp("changed"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let a = EngineFixture.write("A", base.appendingPathComponent("src/a.txt"))
        let b = EngineFixture.write("B", base.appendingPathComponent("src/b.txt"))
        var engine = BackupEngine(root: root, backupRootID: id)
        let bPath = b.path
        let snap = EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt"), EngineFixture.item(b, logical: "Files/b.txt")])
        let plan = try engine.plan(snapshot: snap)
        let copied = Counter()
        // b를 임시 파일로 복사한 직후 원본을 바꾼다(a를 먼저 복사 — a에는 영향 없음).
        engine.faults = BackupFaults { point in
            if point == .afterStreamCopy {
                copied.n += 1
                if copied.n == 2 { EngineFixture.bump(URL(fileURLWithPath: bPath), "B-changed") }
            }
        }
        let r = try engine.run(plan, sessionID: "s1", profile: nil)
        #expect(r.state == .partial)
        #expect(r.failed.map(\.logicalPath) == ["Files/b.txt"] && r.failed.first?.reason == "source-changed")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Files/b.txt").path), "nothing committed for the changed file")
        #expect(EngineFixture.names(root.appendingPathComponent("Files")).filter { $0.hasPrefix(".nmbk-") }.isEmpty, "temp removed")
        let gen = try BackupManifestStore.loadGeneration(root: root, sequence: 1)
        #expect(!gen.complete && gen.entries.map(\.logicalPath) == ["Files/a.txt"])
    }

    @Test("충돌(이름 바꾼 직후 종료) → 저널로 복구: 확정된 파일은 세대에, 임시 파일은 정리, 다음 백업은 정상")
    func crashRecovery() throws {
        let base = EngineFixture.temp("crash"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let files = (0..<3).map { EngineFixture.write("F\($0)", base.appendingPathComponent("src/f\($0).txt")) }
        var engine = BackupEngine(root: root, backupRootID: id)
        let commits = Counter()
        engine.faults = BackupFaults { point in
            if point == .afterCommitRename { commits.n += 1; if commits.n == 2 { throw BackupSimulatedCrash() } }
        }
        let plan = try engine.plan(snapshot: EngineFixture.snapshot(files.enumerated().map { EngineFixture.item($1, logical: "Files/f\($0).txt") }))
        #expect(throws: BackupSimulatedCrash.self) { try engine.run(plan, sessionID: "crashy", profile: nil) }
        #expect(BackupJournal.pending(root: root).count == 1)
        // 다음 실행은 복구 전에는 막힌다
        engine.faults = .none
        #expect(throws: BackupError.self) { try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([])), sessionID: "next", profile: nil) }
        let report = try BackupRecovery.recover(root: root, backupRootID: id)
        #expect(report.recoveredSessions == ["crashy"])
        #expect(report.committedRecovered == 2, "f0 committed + f1 renamed but not yet marked (intent resolved by hash)")
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(manifest.generations.count == 1 && manifest.generations[0].complete == false)
        #expect(BackupJournal.pending(root: root).isEmpty)
        let r = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot(files.enumerated().map { EngineFixture.item($1, logical: "Files/f\($0).txt") })), sessionID: "after", profile: nil)
        #expect(r.state == .completed && r.copied == 1 && r.reused == 2)
    }

    @Test("루트 id가 다르면(이름이 같은 다른 매체) 계획·실행하지 않는다")
    func identityMismatch() throws {
        let base = EngineFixture.temp("ident"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try EngineFixture.backupRoot(base, id: "ROOT-A")
        let engine = BackupEngine(root: root, backupRootID: "ROOT-B")
        #expect(throws: BackupError.identityMismatch(expected: "ROOT-B", found: "ROOT-A")) { try engine.plan(snapshot: EngineFixture.snapshot([])) }
    }

    @Test("매니페스트가 쓰다 깨지면 .bak의 마지막 완전한 상태를 읽고, 검증은 사라진·바뀐 파일과 모르는 파일을 찾는다")
    func manifestRecoveryAndVerification() throws {
        let base = EngineFixture.temp("verify"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let a = EngineFixture.write("A", base.appendingPathComponent("src/a.txt"))
        let b = EngineFixture.write("B", base.appendingPathComponent("src/b.txt"))
        let engine = BackupEngine(root: root, backupRootID: id)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")])), sessionID: "s1", profile: nil)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt"), EngineFixture.item(b, logical: "Files/b.txt")])), sessionID: "s2", profile: nil)
        try Data("{garbage".utf8).write(to: BackupManifestStore.manifestURL(root))
        let loaded = try #require(try BackupManifestStore.load(root: root))
        #expect(loaded.recoveredFrom == ".bak" && loaded.manifest.generations.count == 1, "previous complete state")
        // 다시 정상 매니페스트로
        _ = try BackupManifestStore.save(loaded.manifest, root: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Files/a.txt"))
        EngineFixture.write("stranger", root.appendingPathComponent("Files/untracked.txt"))
        let report = try BackupVerifier.verify(root: root, fullHash: true, write: true)
        #expect(report.missing == ["Files/a.txt"])
        #expect(report.untracked.contains("Files/untracked.txt"))
        let after = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(after.objects.values.contains { $0.physicalPath == "Files/a.txt" && $0.state == .missing })
    }

    @Test("검증: 크기가 같은데 내용이 바뀌면 전체 해시 검증에서 corrupted, 다음 백업은 새 사본으로 복구")
    func corruptedDestinationRepair() throws {
        let base = EngineFixture.temp("corrupt"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let a = EngineFixture.write("AAAA", base.appendingPathComponent("src/a.txt"))
        let engine = BackupEngine(root: root, backupRootID: id)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")])), sessionID: "s1", profile: nil)
        EngineFixture.write("BBBB", root.appendingPathComponent("Files/a.txt"))
        let report = try BackupVerifier.verify(root: root, fullHash: true, write: true)
        #expect(report.corrupted == ["Files/a.txt"])
        let plan = try engine.plan(snapshot: EngineFixture.snapshot([EngineFixture.item(a, logical: "Files/a.txt")]))
        #expect(plan.repairCount == 1)
        let r = try engine.run(plan, sessionID: "s2", profile: nil)
        #expect(r.copied == 1)
        #expect(EngineFixture.read(root.appendingPathComponent("Files/a.txt")) == "AAAA")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Versions").path), "corrupted copy kept aside, not overwritten")
    }
}

@Suite("Smart Backup 원본 스냅샷 — 모음 트리·실제 폴더(v0.1.3 B7)", .serialized)
struct SmartBackupResolverTests {
    private func record(_ store: ArchiveStore, _ path: URL, directory: Bool = false) throws -> ArchiveFileRecord {
        let file = ArchiveInboxFile(path: path.path, name: path.lastPathComponent, size: 1, addedAt: Date(), origin: nil, isDirectory: directory)
        let r = ArchiveStore.newRecord(for: file)
        try store.insert(r)
        return r
    }

    @Test("중첩 모음(3단계)·상위와 하위에 모두 속한 파일은 하위 한 곳·서로 다른 모음은 각각·실제 폴더는 하위 구조와 빈 폴더 그대로·링크 제외")
    func collectionTreeAndFolders() throws {
        let base = EngineFixture.temp("resolve"); defer { try? FileManager.default.removeItem(at: base) }
        let store = try ArchiveStore.inMemory()
        let photo = try record(store, EngineFixture.write("p", base.appendingPathComponent("tray/photo.jpg")))
        let doc = try record(store, EngineFixture.write("d", base.appendingPathComponent("tray/doc.pdf")))
        let folderURL = base.appendingPathComponent("tray/Project")
        EngineFixture.write("r", folderURL.appendingPathComponent("README.md"))
        EngineFixture.write("h", folderURL.appendingPathComponent(".hidden"))
        EngineFixture.write("x", folderURL.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: folderURL.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folderURL.appendingPathComponent("link"), withDestinationURL: base)
        let folder = try record(store, folderURL, directory: true)

        let family = try store.createCollection(name: "가족 기록", fileIDs: [photo.id])
        let kids = try store.createSubgroup(parent: family, name: "어린이집", folder: "가족 기록/어린이집")
        let month = try store.createSubgroup(parent: kids, name: "2026-09", folder: "가족 기록/어린이집/2026-09")
        try store.addMembers(collectionID: kids.id, fileIDs: [photo.id])
        try store.addMembers(collectionID: month.id, fileIDs: [photo.id])
        let work = try store.createCollection(name: "업무", fileIDs: [photo.id, doc.id])

        let snapshot = try BackupSourceResolver(store: store).resolve(BackupSelection(fileIDs: [doc.id], folderIDs: [folder.id], collectionIDs: [family.id, work.id]))
        let paths = Set(snapshot.items.map(\.logicalPath))
        #expect(paths.contains("Collections/가족 기록/어린이집/2026-09/photo.jpg"), "\(paths.sorted())")
        #expect(!paths.contains("Collections/가족 기록/photo.jpg") && !paths.contains("Collections/가족 기록/어린이집/photo.jpg"), "deepest only")
        #expect(paths.contains("Collections/업무/photo.jpg") && paths.contains("Collections/업무/doc.pdf"), "unrelated collections each keep a copy")
        #expect(paths.contains("Files/doc.pdf"))
        #expect(paths.contains("Files/Project/README.md") && paths.contains("Files/Project/.hidden"))
        #expect(!paths.contains { $0.hasSuffix(".DS_Store") })
        #expect(snapshot.emptyDirectories.contains("Files/Project/empty"))
        #expect(snapshot.excluded.contains { $0.reason == "symlink" })
        #expect(Set(snapshot.collections.map(\.folderPath)) == ["가족 기록", "가족 기록/어린이집", "가족 기록/어린이집/2026-09", "업무"])
        // 하위 한 곳에 두되 소속은 모두 기록(배치한 모음 먼저 + 조상 모음) — 복원 때 상위 소속도 되살린다.
        let placed = try #require(snapshot.items.first { $0.logicalPath == "Collections/가족 기록/어린이집/2026-09/photo.jpg" })
        #expect(placed.collectionIDs.first == month.id && Set(placed.collectionIDs) == [month.id, kids.id, family.id])
        let workCopy = try #require(snapshot.items.first { $0.logicalPath == "Collections/업무/photo.jpg" })
        #expect(workCopy.collectionIDs == [work.id])
    }
}

@Suite("Smart Backup 엔진 — 취소·일부 세대 뒤 증분(v0.1.3 B7)", .serialized)
struct SmartBackupPartialGenerationTests {
    @Test("일부 세대(취소) 뒤 계획은 앞선 세대의 검증된 항목을 재사용한다 — 다시 복사·밀어내기 없음, 항목 없는 취소 세대는 만들지 않음")
    func planAfterPartialGeneration() throws {
        let base = EngineFixture.temp("partial"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let files = (0..<3).map { EngineFixture.write("F\($0)", base.appendingPathComponent("src/f\($0).txt")) }
        let items = { files.enumerated().map { EngineFixture.item($1, logical: "Files/f\($0).txt") } }
        let engine = BackupEngine(root: root, backupRootID: id)
        _ = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot(items())), sessionID: "full", profile: nil)
        // 두 번째 실행: f0만 바꾸고, 첫 파일 처리 뒤 취소 → f0만 담긴 일부 세대
        EngineFixture.bump(files[0], "F0-new")
        let plan = try engine.plan(snapshot: EngineFixture.snapshot(items()))
        let cancelAfterFirst = Counter()
        let r = try engine.run(plan, sessionID: "cut", profile: nil, progress: { p in if p.filesDone >= 1 { cancelAfterFirst.n = 1 } }, cancelled: { cancelAfterFirst.n == 1 })
        #expect(r.state == .cancelled)
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(manifest.generations.count == 2 && manifest.generations[1].complete == false)
        // 다음 계획: f1·f2는 첫 세대의 검증된 항목 → 재사용, f0은 일부 세대의 새 항목 → 재사용
        let next = try engine.plan(snapshot: EngineFixture.snapshot(items()))
        #expect(next.reuseCount == 3 && next.newCount == 0 && next.bytesToWrite == 0, "\(next.items.map(\.action))")
        // 아무것도 확정하지 못한 취소는 빈 세대를 남기지 않는다
        let none = Counter(); none.n = 1
        let empty = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot(items())), sessionID: "empty", profile: nil, cancelled: { none.n == 1 })
        #expect(empty.state == .cancelled && empty.generationSequence == nil)
        #expect(try #require(try BackupManifestStore.load(root: root)?.manifest).generations.count == 2)
        #expect(BackupJournal.pending(root: root).isEmpty)
    }
}

@Suite("Smart Backup 이름 — 긴 이름 + 번호(v0.1.3 B7)")
struct SmartBackupLongNameTests {
    @Test("한도에 가까운 긴 이름이 겹쳐도 \" (n)\"을 붙인 결과가 한도를 넘지 않는다(엔진·스냅샷 모두)")
    func longNameNumbering() {
        let long = String(repeating: "가", count: 127) + ".txt"
        let numbered = BackupEngine.numbered("Files/" + long, 12)
        let last = (numbered as NSString).lastPathComponent
        #expect(last.hasSuffix(" (12).txt"))
        #expect(BackupNames.units(last) <= BackupNames.maxComponentUnits, "\(BackupNames.units(last))")
        #expect(numbered.hasPrefix("Files/"))
        var builder = BackupSourceResolver.Builder()
        let first = builder.allocate(long, in: "Files")
        let second = builder.allocate(long, in: "Files")
        #expect(first == long && second != long)
        #expect(BackupNames.units(second) <= BackupNames.maxComponentUnits && second.hasSuffix(" (1).txt"))
    }
}

@Suite("Smart Backup 엔진 — 밀어낸 뒤 확정 실패(v0.1.3 B7)", .serialized)
struct SmartBackupDisplaceThenFailTests {
    @Test("이전 버전을 밀어낸 뒤 확정이 실패해 세대가 없어도 매니페스트는 실제 Versions 위치를 가리킨다")
    func displacementSurvivesFailedCommit() throws {
        let base = EngineFixture.temp("dispfail"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, id) = try EngineFixture.backupRoot(base)
        let file = EngineFixture.write("OLD", base.appendingPathComponent("src/a.txt"))
        let items = { [EngineFixture.item(file, logical: "Files/a.txt")] }
        _ = try BackupEngine(root: root, backupRootID: id).run(try BackupEngine(root: root, backupRootID: id).plan(snapshot: EngineFixture.snapshot(items())), sessionID: "g1", profile: nil)
        EngineFixture.bump(file, "NEW-CONTENT")
        let faults = BackupFaults(hook: { point in if point == .beforeCommitRename { throw BackupError.io("injected") } })
        let engine = BackupEngine(root: root, backupRootID: id, faults: faults)
        let r = try engine.run(try engine.plan(snapshot: EngineFixture.snapshot(items())), sessionID: "g2", profile: nil)
        #expect(r.state == .partial && r.generationSequence == nil)
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        for object in manifest.objects.values where object.state == .present {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(object.physicalPath).path), "\(object.physicalPath)")
        }
        let report = try BackupVerifier.verify(root: root, fullHash: true, write: false)
        #expect(report.missing.isEmpty && report.corrupted.isEmpty, "\(report)")
    }
}
