import Foundation
import Testing

// Smart Archive — 폴더 항목 수명주기(v0.1.3 B8): 계획(크기·개수·사유), 통째 보관(같은 볼륨·다른 볼륨), 복구, 되돌리기.
// 실제 임시 폴더로 검증한다. 사용자 데이터는 건드리지 않는다.

private struct FolderSandbox {
    let root = ArchiveFixtures.tempDir("folder-life")
    let store: ArchiveStore
    let mover: ArchiveMover
    var tray: URL { root.appendingPathComponent("tray/받은 파일/2026-11-19", isDirectory: true) }
    var archive: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    init() throws {
        store = try ArchiveStore.inMemory()
        mover = ArchiveMover(store: store)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    }

    /// 수신함에 폴더 트리를 만들고(파일 3 · 하위 폴더 2 · 빈 폴더 1) 폴더 레코드 하나로 등록한다(DB 크기 0 — 실제 수신과 같음).
    func addFolder(_ name: String, tag: String = "") throws -> ArchiveFileRecord {
        let dir = tray.appendingPathComponent(name, isDirectory: true)
        ArchiveFixtures.write("one\(tag)", to: dir.appendingPathComponent("250902/IMG_001.jpg"))
        ArchiveFixtures.write("two-two\(tag)", to: dir.appendingPathComponent("250902/IMG_002.jpg"))
        ArchiveFixtures.write("video\(tag)", to: dir.appendingPathComponent("0909/한글 영상.mp4"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("빈 폴더"), withIntermediateDirectories: true)
        try store.syncInbox([ArchiveInboxFile(path: dir.path, name: name, size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true)], root: tray.path)
        return try #require(try store.file(atPath: dir.path))
    }

    func addFile(_ name: String, contents: String) throws -> ArchiveFileRecord {
        let url = ArchiveFixtures.write(contents, to: tray.appendingPathComponent(name))
        try store.syncInbox([ArchiveFixtures.inbox(url.path, size: Int64(contents.utf8.count))], root: tray.path)
        return try #require(try store.file(atPath: url.path))
    }

    func listing(_ path: String) -> [String] {
        (FileManager.default.subpaths(atPath: path) ?? []).filter { !$0.hasSuffix(".DS_Store") }
            .map { $0.precomposedStringWithCanonicalMapping }.sorted()
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Smart Archive — 폴더 항목 수명주기(v0.1.3 B8)")
struct SmartArchiveFolderTests {
    @Test("트리 측정·지문: 파일 수·폴더 수·크기 합, 내용이 바뀌면 지문이 달라지고 .DS_Store는 무시")
    func treeMeasureAndDigest() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let folder = try box.addFolder("사후조리원")
        let path = try #require(folder.currentPath)
        #expect(ArchiveTree.measure(path) == ArchiveTreeSummary(fileCount: 3, folderCount: 3, bytes: Int64("one".utf8.count + "two-two".utf8.count + "video".utf8.count)))
        let before = try ArchiveTree.digest(of: path)
        #expect(before.hasPrefix("tree:"))
        ArchiveFixtures.write("finder", to: URL(fileURLWithPath: path).appendingPathComponent(".DS_Store"))
        #expect(try ArchiveTree.digest(of: path) == before)
        ArchiveFixtures.write("ONE", to: URL(fileURLWithPath: path).appendingPathComponent("250902/IMG_001.jpg"))
        #expect(try ArchiveTree.digest(of: path) != before)
        #expect(ArchiveTree.measure(box.root.appendingPathComponent("없음").path) == nil)
        #expect(ArchiveTree.numbered("2026.10_삿포로", 1, isDirectory: true) == "2026.10_삿포로 (1)")
        #expect(ArchiveTree.numbered("a.b.jpg", 2, isDirectory: false) == "a.b (2).jpg")
    }

    @Test("계획: 폴더 2개 + 파일 — 폴더는 건너뛰지 않고 이동 작업 2개, 안의 파일 수·실제 크기, 빈 폴더도 대상, 이름 충돌은 '이름 (1)'")
    func planTreatsFoldersAsMoves() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let a = try box.addFolder("사후조리원"), b = try box.addFolder("2026.10_삿포로", tag: "!")
        let file = try box.addFile("memo.txt", contents: "memo")
        let emptyDir = box.tray.appendingPathComponent("빈것", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try box.store.syncInbox([ArchiveInboxFile(path: a.currentPath!, name: a.fileName, size: 0, addedAt: Date(), origin: nil, isDirectory: true),
                                 ArchiveInboxFile(path: b.currentPath!, name: b.fileName, size: 0, addedAt: Date(), origin: nil, isDirectory: true),
                                 ArchiveFixtures.inbox(file.currentPath!, size: 4),
                                 ArchiveInboxFile(path: emptyDir.path, name: "빈것", size: 0, addedAt: Date(), origin: nil, isDirectory: true)], root: box.tray.path)
        let empty = try #require(try box.store.file(atPath: emptyDir.path))
        let c = try box.store.createCollection(name: "주말", fileIDs: [a.id, b.id, file.id, empty.id])
        // 대상 폴더에 같은 이름의 다른 폴더가 이미 있다 → 덮어쓰지 않고 새 이름.
        try FileManager.default.createDirectory(at: box.archive.appendingPathComponent("주말/2026.10_삿포로"), withIntermediateDirectories: true)
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: try box.store.members(of: c.id), root: box.archive.path,
                                                 options: .init(), otherFolders: [:])
        #expect(plan.blockingIssue == nil)
        #expect(plan.moving.count == 4 && plan.movingFolders == 3 && plan.movingNestedFiles == 6)
        let entryA = try #require(plan.entries.first { $0.fileID == a.id })
        #expect(entryA.status == .move && entryA.isDirectory && entryA.nestedFiles == 3 && entryA.nestedFolders == 3 && entryA.size == 15)
        let entryB = try #require(plan.entries.first { $0.fileID == b.id })
        #expect(entryB.status == .rename("2026.10_삿포로 (1)"))
        let entryEmpty = try #require(plan.entries.first { $0.fileID == empty.id })
        #expect(entryEmpty.status == .move && entryEmpty.size == 0 && entryEmpty.nestedFiles == 0)
        #expect(plan.movingBytes == 15 + 18 + 4)
        // 선택 해제(제외)는 호출 쪽에서 moving을 거른다 — 요청은 선택한 항목만.
        #expect(plan.requests.count == 4 && Set(plan.requests.map(\.fileID)) == [a.id, b.id, file.id, empty.id])
        // 읽을 수 없는 폴더·사라진 폴더는 사유를 구분한다.
        let unreadable = ArchiveCollectionPlanner.plan(collection: c, members: [a], root: box.archive.path, options: .init(), otherFolders: [:],
                                                       folderSummary: { _ in nil })
        #expect(unreadable.entries[0].status == .folderUnreadable && unreadable.moving.isEmpty && unreadable.reviewCount == 1)
        try FileManager.default.removeItem(atPath: b.currentPath!)
        let missing = ArchiveCollectionPlanner.plan(collection: c, members: [b], root: box.archive.path, options: .init(), otherFolders: [:])
        #expect(missing.entries[0].status == .sourceMissing)
    }

    @Test("계획: 보관 위치가 폴더 자신 안이면 옮기지 않는다(이동기도 거부, 폴더 안에 아무것도 만들지 않음)")
    func destinationInsideSource() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let a = try box.addFolder("사후조리원")
        let c = try box.store.createCollection(name: "안쪽", fileIDs: [a.id])
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: [a], root: a.currentPath!, options: .init(), otherFolders: [:])
        #expect(plan.entries[0].status == .destinationInsideSource && plan.moving.isEmpty)
        let before = box.listing(a.currentPath!)
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: a.currentPath! + "/안쪽")])[0]
        #expect(outcome.error == .unsupportedSource(a.currentPath!))
        #expect(box.listing(a.currentPath!) == before)
        #expect(try box.store.file(id: a.id)?.lifecycle == .registered)
    }

    @Test("같은 볼륨: 폴더를 통째로 보관 → 구조 그대로, 레코드 위치 갱신, 되돌리면 원래 자리로(원래 자리에 다른 것이 있으면 덮어쓰지 않음)")
    func sameVolumeArchiveAndUndo() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let a = try box.addFolder("사후조리원"), b = try box.addFolder("둘째")
        let before = box.listing(a.currentPath!)
        let digest = try ArchiveTree.digest(of: a.currentPath!)
        let batch = UUID().uuidString
        let destination = box.archive.appendingPathComponent("주말").path
        let outcomes = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: destination),
                                          ArchiveMoveRequest(fileID: b.id, destinationDirectory: destination)], batchID: batch)
        #expect(outcomes.allSatisfy { $0.error == nil })
        let moved = try #require(try box.store.file(id: a.id))
        #expect(moved.lifecycle == .archived && moved.currentPath == destination + "/사후조리원" && moved.isDirectory && moved.sha256 == nil)
        #expect(!FileManager.default.fileExists(atPath: a.currentPath!))
        #expect(box.listing(moved.currentPath!) == before)
        #expect(try ArchiveTree.digest(of: moved.currentPath!) == digest)
        // b의 원래 자리를 다른 폴더가 차지 → b만 실패, a는 복원.
        try FileManager.default.createDirectory(atPath: b.currentPath!, withIntermediateDirectories: true)
        let undone = box.mover.undo(batchID: batch)
        #expect(undone.first { $0.fileID == a.id }?.error == nil)
        #expect(undone.first { $0.fileID == b.id }?.error == .destinationOccupied(b.currentPath!))
        let restored = try #require(try box.store.file(id: a.id))
        #expect(restored.lifecycle == .registered && restored.currentPath == a.currentPath && restored.archivePath == nil)
        #expect(box.listing(a.currentPath!) == before)
        #expect(try ArchiveTree.digest(of: a.currentPath!) == digest)
        #expect(try box.store.file(id: b.id)?.lifecycle == .archived)
        #expect(box.listing(destination + "/둘째").count == before.count)
    }

    @Test("같은 볼륨: 이름 바꾸기 직후 앱이 꺼져도 복구가 끝까지 진행한다(폴더는 목적지에, 레코드 보관됨)")
    func sameVolumeCrashRecovery() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let a = try box.addFolder("사후조리원")
        let before = box.listing(a.currentPath!)
        box.mover.fault = { point in if point == .afterRename { throw ArchiveFaultSimulation(point: point) } }
        _ = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path)])
        #expect(try box.store.file(id: a.id)?.lifecycle == .moving)
        box.mover.fault = nil
        #expect(box.mover.recover().allSatisfy { $0.error == nil })
        let record = try #require(try box.store.file(id: a.id))
        #expect(record.lifecycle == .archived && box.listing(record.currentPath!) == before)
    }

    @Test("다른 볼륨 경로: 임시 복사 → 트리 지문 검증 → 확정 → 원본 정리, 되돌리기도 같은 경로")
    func crossVolumeArchiveAndUndo() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        let a = try box.addFolder("사후조리원")
        let before = box.listing(a.currentPath!)
        let digest = try ArchiveTree.digest(of: a.currentPath!)
        let batch = UUID().uuidString
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path)], batchID: batch)[0]
        #expect(outcome.error == nil)
        let op = try #require(try box.store.operations().first)
        #expect(op.crossVolume && op.state == .committed && op.expectedSHA == digest)
        #expect(!FileManager.default.fileExists(atPath: op.tempPath!) && !FileManager.default.fileExists(atPath: a.currentPath!))
        let moved = try #require(try box.store.file(id: a.id))
        #expect(box.listing(moved.currentPath!) == before && moved.sha256 == nil)
        // 보관 뒤 폴더 안에 파일이 늘어도(사용자가 추가) 되돌리기는 지금 내용 기준으로 검증한다.
        ArchiveFixtures.write("added later", to: URL(fileURLWithPath: moved.currentPath!).appendingPathComponent("new.txt"))
        #expect(box.mover.undo(batchID: batch).allSatisfy { $0.error == nil })
        #expect(box.listing(a.currentPath!) == (before + ["new.txt"]).sorted())
        #expect(!FileManager.default.fileExists(atPath: moved.currentPath!))
    }

    @Test("다른 볼륨 경로: 복사본이 원본과 다르면 확정하지 않고 원본 폴더를 그대로 둔다 · 공간 부족이면 복사하지 않는다")
    func crossVolumeFailuresKeepSource() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        let a = try box.addFolder("사후조리원")
        let before = box.listing(a.currentPath!)
        // 복사 직후 임시 복사본 안의 파일 하나를 바꾼다(전송 손상 흉내).
        box.mover.fault = { point in
            guard point == .afterCopy, let op = try? box.store.operations().first, let temp = op.tempPath else { return }
            ArchiveFixtures.write("corrupted", to: URL(fileURLWithPath: temp).appendingPathComponent("250902/IMG_001.jpg"))
        }
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.error == .checksumMismatch)
        #expect(box.listing(a.currentPath!) == before)
        #expect(try box.store.file(id: a.id)?.lifecycle == .registered)
        #expect((FileManager.default.subpaths(atPath: box.archive.path) ?? []).isEmpty, "no temp or partial folder left at the destination")
        box.mover.fault = nil
        box.mover.capacity = { _ in 1024 }
        let second = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path)])[0]
        guard case .insufficientSpace = second.error else { Issue.record("expected insufficientSpace, got \(String(describing: second.error))"); return }
        #expect(box.listing(a.currentPath!) == before)
    }

    @Test("다른 볼륨 경로: 확정 뒤 원본 폴더가 그 사이 바뀌었으면 원본을 지우지 않는다(둘 다 남김)")
    func crossVolumeSourceMutationKeepsBoth() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        let a = try box.addFolder("사후조리원")
        box.mover.fault = { point in
            if point == .afterLocationUpdate { ArchiveFixtures.write("late", to: URL(fileURLWithPath: a.currentPath!).appendingPathComponent("late.txt")) }
        }
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.error == .sourceChanged(a.currentPath!))
        #expect(FileManager.default.fileExists(atPath: a.currentPath! + "/late.txt"))
        #expect(FileManager.default.fileExists(atPath: box.archive.path + "/사후조리원/250902/IMG_001.jpg"))
    }

    @Test("수신함 다시 읽기(크기 0) 뒤에도 계획은 실제 크기를 쓴다 · 세부 분류 후보에 폴더는 들지 않는다")
    func rescanAndSubgroupFilter() throws {
        let box = try FolderSandbox(); defer { box.cleanup() }
        let a = try box.addFolder("사후조리원")
        let c = try box.store.createCollection(name: "주말", fileIDs: [a.id])
        try box.store.syncInbox([ArchiveInboxFile(path: a.currentPath!, name: a.fileName, size: 0, addedAt: Date(), origin: nil, isDirectory: true)], root: box.tray.path)
        let plan = ArchiveCollectionPlanner.plan(collection: c, members: try box.store.members(of: c.id), root: box.archive.path, options: .init(), otherFolders: [:])
        #expect(plan.movingBytes == 15 && plan.moving.count == 1)
        _ = box.mover.archive(plan.requests)
        #expect(try ArchiveAutoReviewRunner.subgroupSuggestions(collectionID: c.id, store: box.store).isEmpty)
    }
}

@Suite("Smart Archive — 폴더 안 보기 · 세부 분류 후보 설명(v0.1.3 B8)")
struct SmartArchiveFolderBrowserTests {
    @Test("폴더 안 목록: 폴더 먼저·이름 순, 빈 폴더·없는 폴더·분리된 위치·루트 밖을 구분, 링크로는 들어가지 않음, 경로 표시")
    func listing() throws {
        let base = ArchiveFixtures.tempDir("browse"); defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("사후조리원", isDirectory: true)
        ArchiveFixtures.write("b", to: root.appendingPathComponent("b.jpg"))
        ArchiveFixtures.write("a", to: root.appendingPathComponent("a10.jpg"))
        ArchiveFixtures.write("a", to: root.appendingPathComponent("a2.jpg"))
        ArchiveFixtures.write("x", to: root.appendingPathComponent("250902/IMG_001.jpg"))
        ArchiveFixtures.write("ds", to: root.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("빈"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "/")
        guard case .loaded(let entries, let truncated) = ArchiveFolderBrowser.list(root.path, root: root.path) else { Issue.record("not loaded"); return }
        #expect(!truncated && entries.map(\.name) == ["250902", "빈", "a2.jpg", "a10.jpg", "b.jpg", "link"])
        #expect(ArchiveFolderBrowser.canOpen(entries[0], root: root.path) && !ArchiveFolderBrowser.canOpen(entries[5], root: root.path))
        #expect(!ArchiveFolderBrowser.canOpen(entries[2], root: root.path))
        #expect(ArchiveFolderBrowser.list(root.appendingPathComponent("빈").path, root: root.path) == .emptyDirectory)
        #expect(ArchiveFolderBrowser.list(root.appendingPathComponent("없음").path, root: root.path) == .sourceMissing)
        #expect(ArchiveFolderBrowser.list("/Volumes/__none__/x/사후조리원", root: "/Volumes/__none__/x/사후조리원") == .pathUnavailable)
        if case .scanError = ArchiveFolderBrowser.list(base.path, root: root.path) {} else { Issue.record("outside root must not be listed") }
        let locked = root.appendingPathComponent("잠김", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(ArchiveFolderBrowser.list(locked.path, root: root.path) == .permissionDenied)
        #expect(ArchiveTree.measure(root.path) == nil, "an unreadable child makes the size unknown, not smaller")
        let crumbs = ArchiveFolderBrowser.crumbs(root: root.path, current: root.appendingPathComponent("250902").path)
        #expect(crumbs.map(\.name) == ["사후조리원", "250902"] && crumbs.last?.path.hasSuffix("/사후조리원/250902") == true)
        #expect(ArchiveFolderBrowser.crumbs(root: root.path, current: root.path).count == 1)
    }

    @Test("세부 분류: 숫자는 추천 방법 수 — 후보가 없으면 이유를 말하고, 저장된 숫자를 지금 값으로 맞춘다")
    func subgroupAvailabilityAndCounter() throws {
        let root = ArchiveFixtures.tempDir("avail"); defer { try? FileManager.default.removeItem(at: root) }
        let store = try ArchiveStore.inMemory()
        let tray = root.appendingPathComponent("tray", isDirectory: true)
        let file = ArchiveFixtures.write("p", to: tray.appendingPathComponent("p.jpg"))
        let dir = tray.appendingPathComponent("폴더", isDirectory: true)
        ArchiveFixtures.write("c", to: dir.appendingPathComponent("c.jpg"))
        try store.syncInbox([ArchiveFixtures.inbox(file.path, size: 1),
                             ArchiveInboxFile(path: dir.path, name: "폴더", size: 0, addedAt: Date(), origin: nil, isDirectory: true)], root: tray.path)
        let ids = try [file.path, dir.path].map { try #require(try store.file(atPath: $0)).id }
        let c = try store.createCollection(name: "주말", fileIDs: ids)
        let availability = try ArchiveAutoReviewRunner.subgroupAvailability(collectionID: c.id, store: store)
        #expect(availability == ArchiveSubgroupAvailability(members: 2, candidates: 0, notArchived: 1, folders: 1, inSubgroups: 0, storedElsewhere: 0))
        let reason = try #require(availability.emptyReason(suggestionCount: 0))
        #expect(reason.contains("보관 전(수신함) 1개") && reason.contains("폴더 항목 1개"))
        #expect(availability.emptyReason(suggestionCount: 2) == nil)
        // 예전 분석이 남긴 숫자 3 → 지금 추천 0으로 맞춘다. 상태는 그대로.
        try store.setReviewState(c.id, .suggestionsReady, summary: ArchiveReviewSummary(subgroupMethods: 3))
        try ArchiveAutoReviewRunner.refreshSubgroupMethodCount(collectionID: c.id, count: 0, store: store)
        let review = try #require(try store.collectionReview(c.id))
        #expect(review.summary?.subgroupMethods == 0 && review.state == .suggestionsReady)
    }
}
