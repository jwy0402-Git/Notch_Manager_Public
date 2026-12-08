import Foundation
import Testing

// v0.1.2_B3 모음(Collection) — 의미 기반 분류. 날짜·장소·세션이 달라도 한 모음, 다대다 소속, 사용자 지정 우선,
// 이름 ≠ 보관 폴더, 계획(Dry Run)·충돌·중복, 재배치(승인한 경우만), Finder 대상, v3 마이그레이션·이전 보관 연결.

private enum CollectionFixtures {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = seoul; return c }

    static func date(_ text: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = seoul; f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }

    /// 파일 레코드 하나 — 촬영일·GPS·세션을 정한다.
    static func record(_ store: ArchiveStore, _ name: String, capture: String?, lat: Double? = nil, lon: Double? = nil,
                       session: String? = nil, path: String? = nil, sha: String? = nil) throws -> ArchiveFileRecord {
        var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: path ?? "/tray/2026-11-02/\(name)", name: name, size: 100,
                                                             addedAt: Date(), origin: "Galaxy", isDirectory: false))
        r.metadata.captureDate = capture.map(date)
        r.metadata.latitude = lat; r.metadata.longitude = lon
        r.sessionID = session
        r.sha256 = sha
        try store.insert(r)
        return r
    }
}

@Suite("모음 — 만들기·이름·소속 (v0.1.2_B3)", .serialized)
struct SmartArchiveCollectionTests {
    @Test("월·장소·세션이 다른 파일 세 개를 한 모음으로 — 자동 분석을 다시 해도 나누지 않는다")
    func crossDateLocationSession() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "IMG_001.jpg", capture: "2026-09-04 10:00", lat: 37.56, lon: 126.97, session: "S1")
        let b = try CollectionFixtures.record(store, "IMG_002.jpg", capture: "2026-10-15 11:00", lat: 33.45, lon: 126.57, session: "S2")
        let c = try CollectionFixtures.record(store, "IMG_003.jpg", capture: "2026-11-02 09:00", session: "S3")
        let collection = try store.createCollection(name: "주말 소풍", fileIDs: [a.id, b.id, c.id])
        #expect(Set(try store.members(of: collection.id).map(\.id)) == [a.id, b.id, c.id])
        #expect(collection.dateSubfolders == false)

        // 자동 분류를 다시 돌려도 사용자 지정 파일은 월별·세션별 제안에 다시 나오지 않는다(사용자 지정 우선).
        let inbox = try store.inboxFiles()
        let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: inbox, root: "/A", calendar: CollectionFixtures.calendar,
                                                                         assigned: try store.userAssignedFileIDs()))
        #expect(proposals.flatMap(\.fileIDs).isEmpty)
        #expect(try store.members(of: collection.id).count == 3)
    }

    @Test("이름 바꾸기 — ID·소속·보관 폴더 유지, 빈 이름·중복 이름(대소문자·NFC 무시) 거부")
    func renameAndValidation() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "a.jpg", capture: "2026-09-01 10:00")
        let c = try store.createCollection(name: "2026/09", fileIDs: [a.id], archiveFolder: "2026-09")
        try store.renameCollection(id: c.id, to: "  주말   소풍 ")
        let renamed = try #require(try store.collection(id: c.id))
        #expect(renamed.name == "주말 소풍" && renamed.archiveFolder == "2026-09")
        #expect(try store.members(of: c.id).map(\.id) == [a.id])
        #expect(throws: ArchiveCollectionError.emptyName) { try store.renameCollection(id: c.id, to: "   ") }
        _ = try store.createCollection(name: "Family")
        #expect(throws: ArchiveCollectionError.duplicateName("Family")) { try store.createCollection(name: "family") }
        let decomposed = "주말 소풍".decomposedStringWithCanonicalMapping
        #expect(throws: ArchiveCollectionError.duplicateName("주말 소풍")) { try store.createCollection(name: decomposed) }
    }

    @Test("다대다 — 한 파일이 여러 모음에, 파일은 한 곳(복사 없음)")
    func manyToMany() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "a.jpg", capture: nil)
        let x = try store.createCollection(name: "주말 소풍", fileIDs: [a.id])
        let y = try store.createCollection(name: "가족사진", fileIDs: [a.id])
        let z = try store.createCollection(name: "2026년 가을", fileIDs: [a.id])
        #expect(try store.collectionNamesByFile()[a.id]?.sorted() == ["2026년 가을", "가족사진", "주말 소풍"].sorted())
        #expect(try store.files().count == 1)
        for c in [x, y, z] { #expect(try store.members(of: c.id).count == 1) }
    }

    @Test("빼기는 제외를 남겨 규칙이 다시 제안하지 않고, 직접 다시 넣으면 제외가 풀린다")
    func removeRecordsExclusion() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "KakaoTalk_1.jpg", capture: nil)
        let c = try store.createCollection(name: "어린이집", fileIDs: [a.id])
        try store.removeMembers(collectionID: c.id, fileIDs: [a.id])
        #expect(try store.collectionExclusions()[c.id] == [a.id])
        try store.addMembers(collectionID: c.id, fileIDs: [a.id], source: .rule)
        #expect(try store.members(of: c.id).isEmpty)   // 규칙 승인도 제외를 넘지 않는다
        try store.addMembers(collectionID: c.id, fileIDs: [a.id], source: .user)
        #expect(try store.members(of: c.id).count == 1 && (try store.collectionExclusions()[c.id] ?? []).isEmpty)
    }

    @Test("출처 우선순위 — 규칙·이전 연결은 직접 지정으로 올라가고, 직접 지정은 내려가지 않는다")
    func sourcePriority() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "a.jpg", capture: nil)
        let c = try store.createCollection(name: "모음", fileIDs: [a.id], source: .rule)
        try store.addMembers(collectionID: c.id, fileIDs: [a.id], source: .user)
        #expect(try store.membershipSources(of: c.id)[a.id] == .user)
        try store.addMembers(collectionID: c.id, fileIDs: [a.id], source: .legacy)
        #expect(try store.membershipSources(of: c.id)[a.id] == .user)
    }

    @Test("삭제 정책 — 모음·소속·제외·규칙 대상만 지우고 파일 레코드는 그대로")
    func deletePolicy() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "a.jpg", capture: nil)
        let c = try store.createCollection(name: "모음", fileIDs: [a.id])
        try store.saveRule(ArchiveRule(name: "규칙", category: "", conditions: ArchiveRuleConditions(filenamePattern: "a"),
                                       template: ArchiveTemplate.defaultTemplate, priority: 1, targetCollectionID: c.id))
        try store.deleteCollection(id: c.id)
        #expect(try store.collections().isEmpty)
        #expect(try store.file(id: a.id) != nil)
        #expect(try store.rules().first?.targetCollectionID == nil)
        #expect(try store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM collection_members") } == 0)
    }

    @Test("합치기(합집합·강한 출처·규칙 대상 이전)와 나누기(새 모음 + 원래 모음 제외)")
    func mergeAndSplit() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "a.jpg", capture: nil)
        let b = try CollectionFixtures.record(store, "b.jpg", capture: nil)
        let x = try store.createCollection(name: "9월", fileIDs: [a.id], source: .legacy)
        let y = try store.createCollection(name: "주말 소풍", fileIDs: [b.id])
        try store.saveRule(ArchiveRule(name: "r", category: "", conditions: ArchiveRuleConditions(filenamePattern: "a"),
                                       template: ArchiveTemplate.defaultTemplate, priority: 1, targetCollectionID: x.id))
        try store.mergeCollection(x.id, into: y.id)
        #expect(try store.collection(id: x.id) == nil)
        #expect(Set(try store.members(of: y.id).map(\.id)) == [a.id, b.id])
        #expect(try store.rules().first?.targetCollectionID == y.id)
        let split = try store.splitCollection(y.id, fileIDs: [b.id], newName: "운동회")
        #expect(try store.members(of: split.id).map(\.id) == [b.id])
        #expect(try store.members(of: y.id).map(\.id) == [a.id])
        #expect(try store.collectionExclusions()[y.id] == [b.id])
    }

    @Test("규칙 충돌 — 두 규칙이 서로 다른 모음을 가리키면 우선순위 규칙이 제안, 나머지는 후보로 남는다")
    func ruleConflict() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "KakaoTalk_7.jpg", capture: nil)
        let x = try store.createCollection(name: "어린이집"), y = try store.createCollection(name: "가족")
        let rules = [
            ArchiveRule(name: "카톡", category: "", conditions: ArchiveRuleConditions(filenamePattern: "KakaoTalk_*"),
                        template: "", priority: 1, targetCollectionID: x.id),
            ArchiveRule(name: "사진", category: "", conditions: ArchiveRuleConditions(fileKinds: [.photo]),
                        template: "", priority: 2, targetCollectionID: y.id),
        ]
        let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(
            inbox: [a], rules: rules, root: "/A", collectionNames: [x.id: x.name, y.id: y.name]))
        let rule = try #require(proposals.first { $0.kind == .rule })
        #expect(rule.targetCollectionID == x.id)
        #expect(rule.items.first?.alternatives == ["사진"])
        #expect(rule.items.first?.destinationDirectory == "")   // 모음 추가 제안은 이동이 아니다
    }
}

@Suite("모음 — 보관 계획·재배치·Finder (v0.1.2_B3)", .serialized)
struct SmartArchiveCollectionPlanTests {
    @Test("기본은 모음 폴더 하나(날짜 하위 폴더 꺼짐), 켜면 연/월 — 경로 미리보기")
    func folderModes() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "IMG_001.jpg", capture: "2026-09-04 10:00", path: "/tray/a/IMG_001.jpg")
        let b = try CollectionFixtures.record(store, "IMG_002.jpg", capture: "2026-11-02 10:00", path: "/tray/b/IMG_002.jpg")
        let c = try store.createCollection(name: "주말 소풍", fileIDs: [a.id, b.id])
        let exists: (String) -> Bool = { $0 == "/Archive" || $0.hasPrefix("/tray/") }
        let flat = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: "/Archive",
                                                 options: .init(), otherFolders: [:], calendar: CollectionFixtures.calendar, fileExists: exists)
        #expect(flat.expectedFolders == ["주말 소풍"])
        #expect(flat.moving.count == 2 && flat.blockingIssue == nil)
        let dated = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: "/Archive",
                                                  options: .init(dateSubfolders: true), otherFolders: [:], calendar: CollectionFixtures.calendar,
                                                  fileExists: exists)
        #expect(dated.expectedFolders == ["주말 소풍/2026/09", "주말 소풍/2026/11"])
    }

    @Test("경로 정리 — 슬래시·콜론·앞뒤 점, 빈 이름은 '모음', 다른 모음이 같은 폴더(대소문자 무시)를 쓰면 막는다")
    func sanitizationAndFolderConflict() throws {
        #expect(ArchiveCollectionName.folderName("a/b:c") == "a-b-c")
        #expect(ArchiveCollectionName.folderName(" ..숨김. ") == "숨김")
        #expect(ArchiveCollectionName.folderName("   ") == "모음")
        let store = try ArchiveStore.inMemory()
        let c = try store.createCollection(name: "Family")
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: [], root: "/Archive", options: .init(),
                                                 otherFolders: [ArchiveCollectionName.folderKey("FAMILY"): "가족"], fileExists: { _ in true })
        #expect(plan.blockingIssue?.contains("가족") == true)
        let other = try store.createCollection(name: "가족")
        try store.setArchiveFolder(id: other.id, "family")
        #expect(throws: ArchiveCollectionError.folderInUse("가족")) { try store.setArchiveFolder(id: c.id, "FAMILY") }
    }

    @Test("이름 충돌은 이동기와 같은 규칙으로 새 이름, 같은 내용이면 중복으로 옮기지 않음, 계획 안의 같은 이름도 피함")
    func collisionsAndDuplicates() throws {
        let store = try ArchiveStore.inMemory()
        let a = try CollectionFixtures.record(store, "IMG.jpg", capture: nil, path: "/tray/s1/IMG.jpg", sha: "AAA")
        let b = try CollectionFixtures.record(store, "IMG.jpg", capture: nil, path: "/tray/s2/IMG.jpg", sha: "BBB")
        let d = try CollectionFixtures.record(store, "dup.jpg", capture: nil, path: "/tray/s3/dup.jpg", sha: "DDD")
        let c = try store.createCollection(name: "모음", fileIDs: [a.id, b.id, d.id])
        let onDisk: Set<String> = ["/Archive", "/Archive/모음/IMG.jpg", "/Archive/모음/dup.jpg", "/tray/s1/IMG.jpg", "/tray/s2/IMG.jpg", "/tray/s3/dup.jpg"]
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: "/Archive", options: .init(),
                                                 otherFolders: [:], fileExists: { onDisk.contains($0) },
                                                 contentHash: { $0 == "/Archive/모음/dup.jpg" ? "DDD" : "ZZZ" })
        let names = plan.entries.filter(\.status.willMove).map(\.destinationName).sorted()
        #expect(names == ["IMG (1).jpg", "IMG (2).jpg"])
        #expect(plan.duplicateCount == 1 && plan.renamedCount == 2)
    }

    @Test("이미 보관된 파일 — 기본은 그대로, 켜면 재배치, 다른 모음 폴더의 파일은 빼앗지 않음, 원본 없으면 확인 필요")
    func archivedMembers() throws {
        let store = try ArchiveStore.inMemory()
        func archived(_ name: String, at path: String) throws -> ArchiveFileRecord {
            var r = try CollectionFixtures.record(store, name, capture: nil, path: path)
            r.lifecycle = .archived; r.archivePath = path; try store.update(r); return r
        }
        let legacy = try archived("a.jpg", at: "/Archive/사진/2026/2026-09/a.jpg")
        let other = try archived("b.jpg", at: "/Archive/가족/b.jpg")
        let gone = try CollectionFixtures.record(store, "c.jpg", capture: nil, path: "/tray/x/c.jpg")
        let c = try store.createCollection(name: "주말 소풍", fileIDs: [legacy.id, other.id, gone.id])
        let exists: (String) -> Bool = { $0 == "/Archive" || $0.hasSuffix("a.jpg") || $0.hasSuffix("b.jpg") }
        let keep = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: "/Archive", options: .init(),
                                                 otherFolders: ["가족": "가족"], fileExists: exists)
        let status = Dictionary(uniqueKeysWithValues: keep.entries.map { ($0.fileID, $0.status) })
        #expect(status[legacy.id] == .archivedElsewhere("/Archive/사진/2026/2026-09"))
        #expect(status[other.id] == .inOtherCollection("가족"))
        #expect(status[gone.id] == .sourceMissing)
        let relocate = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: "/Archive",
                                                     options: .init(relocateArchived: true), otherFolders: ["가족": "가족"], fileExists: exists)
        #expect(relocate.requests.map(\.fileID) == [legacy.id] && relocate.requests.first?.relocateArchived == true)
    }

    @Test("실제 파일: 보관 → 모음 폴더 하나, 재배치(승인) → Undo는 이전 보관 폴더로 돌아가고 보관 상태 유지")
    func executeAndRelocateWithRealFiles() throws {
        let root = ArchiveFixtures.tempDir("collection-exec")
        let archiveRoot = root.appendingPathComponent("Archive")
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        let store = try ArchiveStore.inMemory()
        let mover = ArchiveMover(store: store)
        var ids: [String] = []
        for (i, month) in ["09", "10", "11"].enumerated() {
            let url = ArchiveFixtures.write("photo-\(i)", to: root.appendingPathComponent("tray/s\(i)/IMG_00\(i).jpg"))
            try store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(url))], root: ArchivePaths.directory(root.appendingPathComponent("tray")))
            var r = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
            r.metadata.captureDate = CollectionFixtures.date("2026-\(month)-04 10:00")
            try store.update(r)
            ids.append(r.id)
        }
        // 이전 방식으로 연/월 폴더에 보관된 파일 하나
        let legacyURL = ArchiveFixtures.write("legacy", to: root.appendingPathComponent("tray/old/IMG_OLD.jpg"))
        try store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(legacyURL))], root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let legacyID = try #require(try store.file(atPath: ArchivePaths.canonical(legacyURL))).id
        _ = mover.archive([ArchiveMoveRequest(fileID: legacyID, destinationDirectory: archiveRoot.appendingPathComponent("사진/2026/2026-09").path)])

        let c = try store.createCollection(name: "주말 소풍", fileIDs: ids + [legacyID])
        let rootPath = ArchivePaths.directory(archiveRoot)
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: rootPath,
                                                 options: .init(relocateArchived: true), otherFolders: [:])
        #expect(plan.moving.count == 4)
        let batch = UUID().uuidString
        #expect(mover.archive(plan.requests, batchID: batch).allSatisfy { $0.error == nil })
        let folder = (rootPath as NSString).appendingPathComponent("주말 소풍")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder)) == ["IMG_000.jpg", "IMG_001.jpg", "IMG_002.jpg", "IMG_OLD.jpg"])
        let members = try store.members(of: c.id)
        #expect(members.allSatisfy { $0.lifecycle == .archived })
        #expect(ArchiveFinder.collectionTarget(c, members: members, root: rootPath) == .folder(folder))

        #expect(mover.undo(batchID: batch).allSatisfy { $0.error == nil })
        let legacyAfter = try #require(try store.file(id: legacyID))
        #expect(legacyAfter.lifecycle == .archived)
        #expect(legacyAfter.currentPath?.hasSuffix("사진/2026/2026-09/IMG_OLD.jpg") == true)
        #expect(try store.file(id: ids[0])?.lifecycle.isInInbox == true)
    }

    @Test("보관 때 이름이 바뀐 파일(IMG (1).jpg)은 계획·격자·실제 재배치 모두 지금 이름을 쓴다")
    func renamedOnDiskKeepsCurrentName() throws {
        let root = ArchiveFixtures.tempDir("collection-current-name")
        let store = try ArchiveStore.inMemory()
        let x = root.appendingPathComponent("A/x")
        ArchiveFixtures.write("other", to: x.appendingPathComponent("IMG.jpg"))
        let url = ArchiveFixtures.write("mine", to: root.appendingPathComponent("tray/IMG.jpg"))
        try store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(url))], root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let id = try #require(try store.file(atPath: ArchivePaths.canonical(url))).id
        _ = ArchiveMover(store: store).archive([ArchiveMoveRequest(fileID: id, destinationDirectory: x.path)])
        #expect(try store.file(id: id)?.currentPath?.hasSuffix("IMG (1).jpg") == true)
        let c = try store.createCollection(name: "Y", fileIDs: [id])
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: try store.members(of: c.id), root: ArchivePaths.directory(root.appendingPathComponent("A")),
                                                 options: .init(relocateArchived: true), otherFolders: [:])
        #expect(plan.entries.first?.fileName == "IMG (1).jpg" && plan.entries.first?.destinationName == "IMG (1).jpg")
        let outcome = ArchiveMover(store: store).archive(plan.requests)
        #expect(outcome.first?.destination?.hasSuffix("/Y/IMG (1).jpg") == true)
    }

    @Test("재배치 중단(복사 전) → 복구는 이전 보관 위치·보관 상태로 되돌린다")
    func relocateRecovery() throws {
        let root = ArchiveFixtures.tempDir("collection-recover")
        let store = try ArchiveStore.inMemory()
        let url = ArchiveFixtures.write("x", to: root.appendingPathComponent("tray/IMG.jpg"))
        try store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(url))], root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let id = try #require(try store.file(atPath: ArchivePaths.canonical(url))).id
        _ = ArchiveMover(store: store).archive([ArchiveMoveRequest(fileID: id, destinationDirectory: root.appendingPathComponent("A/old").path)])
        let faulty = ArchiveMover(store: store)
        faulty.fault = { if $0 == .afterPlan { throw ArchiveFaultSimulation(point: .afterPlan) } }
        _ = faulty.archive([ArchiveMoveRequest(fileID: id, destinationDirectory: root.appendingPathComponent("A/new").path, relocateArchived: true)])
        _ = ArchiveMover(store: store).recover()
        let after = try #require(try store.file(id: id))
        #expect(after.lifecycle == .archived && after.currentPath?.hasSuffix("A/old/IMG.jpg") == true)
        #expect(try store.hasActiveOperations() == false)
    }

    @Test("Finder 대상 — 보관 전 모음은 폴더 없음, 보관 위치 없음은 다른 폴더를 열지 않음, 폴더가 여럿이면 파일 표시")
    func finderResolution() throws {
        let store = try ArchiveStore.inMemory()
        var a = try CollectionFixtures.record(store, "a.jpg", capture: nil, path: "/Archive/x/a.jpg")
        var b = try CollectionFixtures.record(store, "b.jpg", capture: nil, path: "/Archive/y/b.jpg")
        let c = try store.createCollection(name: "모음", fileIDs: [a.id, b.id])
        #expect(ArchiveFinder.collectionTarget(c, members: try store.members(of: c.id), root: "/Archive", fileExists: { _ in true }) == .notArchived)
        a.lifecycle = .archived; b.lifecycle = .archived
        try store.update(a); try store.update(b)
        let members = try store.members(of: c.id)
        #expect(ArchiveFinder.collectionTarget(c, members: members, root: "/Archive", fileExists: { _ in true }) == .files(["/Archive/x/a.jpg", "/Archive/y/b.jpg"]))
        #expect(ArchiveFinder.collectionTarget(c, members: members, root: "/Archive", fileExists: { $0 != "/Archive" }) == .rootMissing("/Archive"))
        #expect(ArchiveFinder.collectionTarget(c, members: members, root: "/Archive", fileExists: { $0 == "/Archive" }) == .missing)
        #expect(ArchiveFinder.rootTarget("/nope", fileExists: { _ in false }).message?.contains("다시 지정") == true)
    }

    @Test("권한 실패 — 쓸 수 없는 보관 위치면 이동기가 원본을 그대로 두고 실패를 알린다")
    func permissionFailure() throws {
        let root = ArchiveFixtures.tempDir("collection-perm")
        let locked = root.appendingPathComponent("Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let store = try ArchiveStore.inMemory()
        let url = ArchiveFixtures.write("x", to: root.appendingPathComponent("tray/IMG.jpg"))
        try store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(url))], root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let id = try #require(try store.file(atPath: ArchivePaths.canonical(url))).id
        let outcome = ArchiveMover(store: store).archive([ArchiveMoveRequest(fileID: id, destinationDirectory: locked.appendingPathComponent("모음").path)])
        #expect(outcome.first?.error != nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try store.file(id: id)?.lifecycle.isInInbox == true)
    }
}

@Suite("모음 — v3 마이그레이션·이전 보관 연결·규모 (v0.1.2_B3)", .serialized)
struct SmartArchiveCollectionMigrationTests {
    @Test("v2 → v3: 기존 데이터 보존, 다시 열어도 안전, user_version만 올라간 반쯤 된 DB도 복구")
    func migrationIdempotent() throws {
        let dir = ArchiveFixtures.tempDir("v3-migrate")
        let url = dir.appendingPathComponent("archive.sqlite")
        let v2 = try ArchiveDatabase(url: url)
        try v2.perform { db in
            try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try db.setUserVersion(2)
            try db.execute("INSERT INTO archive_rules (id, name, category, conditions, template, priority, enabled, created_at) VALUES ('R','r','c','{\"fileKinds\":[]}','t',1,1,0)")
        }
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try store.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)   // v4(B3 수리)부터는 v3 위에 한 단계 더
        #expect(try store.rules().count == 1)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("archive.sqlite.v2-backup").path))
        _ = try ArchiveStore(database: ArchiveDatabase(url: url))   // 다시 열기
        // 중간 빌드가 user_version만 3으로 올린 경우: 다시 적용해도 같은 결과
        try store.db.perform { try ArchiveSchema.applyV3($0) }
        _ = try store.createCollection(name: "확인")
        #expect(try store.collections().count == 1)
    }

    @Test("이전 보관 폴더 연결 — 실제 폴더별 모음, 파일 이동 없음, 한 번만(지운 연결은 다시 만들지 않음)")
    func legacyLinking() throws {
        let store = try ArchiveStore.inMemory()
        for (i, folder) in (["사진/2026/2026-09"] + Array(repeating: "사진/2026/2026-09", count: 2) + ["사진/2026/2026-11"]).enumerated() {
            var r = try CollectionFixtures.record(store, "f\(i).jpg", capture: nil, path: "/Archive/\(folder)/f\(i).jpg")
            r.lifecycle = .archived; r.archivePath = "/Archive/\(folder)/f\(i).jpg"; try store.update(r)
        }
        #expect(try store.linkLegacyArchiveFolders(root: "/Archive") == 2)
        let summaries = try store.collectionSummaries().sorted { $0.collection.name < $1.collection.name }
        #expect(summaries.map(\.collection.name) == ["사진 2026 2026-09 (이전 보관)", "사진 2026 2026-11 (이전 보관)"])
        #expect(summaries.map(\.count) == [3, 1])
        #expect(summaries.allSatisfy { $0.collection.origin == .legacy && $0.sources[.legacy] == $0.count })
        #expect(try store.files().allSatisfy { $0.currentPath?.hasPrefix("/Archive/사진/") == true })
        try store.deleteCollection(id: summaries[0].collection.id)
        #expect(try store.linkLegacyArchiveFolders(root: "/Archive") == 0)
        #expect(try store.collections().count == 1)
    }

    @Test("규모 — 3,000개 선택으로 모음 만들기·요약·계획이 빠르다(회귀 감지용 상한)")
    func largeBatch() throws {
        let store = try ArchiveStore.inMemory()
        var ids: [String] = []
        try store.db.transaction { _ in
            for i in 0..<3_000 {
                let r = try CollectionFixtures.record(store, "IMG_\(i).jpg", capture: String(format: "2026-%02d-%02d 10:00", 9 + i % 3, 1 + i % 9), path: "/tray/d/IMG_\(i).jpg")
                ids.append(r.id)
            }
        }
        var collection: ArchiveCollection?
        let create = try ArchiveFixtures.seconds { collection = try store.createCollection(name: "주말 소풍", fileIDs: ids) }
        let c = try #require(collection)
        var members: [ArchiveFileRecord] = []
        let read = try ArchiveFixtures.seconds { members = try store.members(of: c.id) }
        let summary = try ArchiveFixtures.seconds { _ = try store.collectionSummaries() }
        let plan = ArchiveFixtures.seconds {
            _ = ArchiveCollectionPlanner.plan(collection: c, members: members, root: "/Archive", options: .init(), otherFolders: [:],
                                              fileExists: { $0 == "/Archive" || $0.hasPrefix("/tray/") })
        }
        print("[CollectionPerf] create 3k: \(create) members: \(read) summaries: \(summary) plan: \(plan)")
        #expect(members.count == 3_000)
        #expect(create < 5 && read < 2 && summary < 2 && plan < 2)
    }
}
