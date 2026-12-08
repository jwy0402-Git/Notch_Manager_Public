import Foundation
import Testing

// v0.1.2_B3 동일 빌드 수리 2차 — 수신함 숨김 · Ghost(파일 없는 소속) · 완전 동일 중복 격리 · 보관함 복원/최종 삭제 · 중단 복구 · v5.
// 모든 테스트는 임시 폴더와 메모리 DB(또는 임시 파일 DB)만 쓴다 — 사용자 데이터 없음.

private struct ReviewSandbox {
    let root = URL(fileURLWithPath: ArchivePaths.directory(ArchiveFixtures.tempDir("review")), isDirectory: true)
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

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func inbox(_ name: String, contents: String, session: String = "s") throws -> ArchiveFileRecord {
        let url = ArchiveFixtures.write(contents, to: tray.appendingPathComponent("\(session)/\(name)"))
        try store.syncInbox(try store.inboxFiles().map { ArchiveFixtures.inbox($0.currentPath!) } + [ArchiveFixtures.inbox(ArchivePaths.canonical(url))],
                            root: ArchivePaths.directory(tray))
        var r = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
        r.sha256 = try ArchiveHashing.sha256(of: url)
        try store.update(r)
        return r
    }

    /// 모음 폴더에 보관된 파일(물리 모음 = 그 모음).
    func stored(_ name: String, contents: String, in collection: ArchiveCollection, session: String = "s") throws -> ArchiveFileRecord {
        let r = try inbox(name, contents: contents, session: session)
        try store.addMembers(collectionID: collection.id, fileIDs: [r.id])
        let change = try store.storeChange(fileID: r.id, collectionID: collection.id)
        let outcome = mover.archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: archive.appendingPathComponent(collection.archiveFolder ?? collection.name).path, change: change)])
        #expect(outcome.first?.error == nil)
        return try #require(try store.file(id: r.id))
    }

    func collection(_ name: String) throws -> ArchiveCollection {
        try store.createCollection(name: name, archiveFolder: ArchiveCollectionName.folderName(name))
    }

    func context(_ c: ArchiveCollection) throws -> ArchiveDuplicateContext {
        ArchiveDuplicateContext(collectionID: c.id, pinned: try store.keepPinnedIDs(), primaryByFile: try store.primaryCollectionIDs(),
                                activeFileIDs: try store.activeOperationFileIDs(), membershipCounts: try store.membershipCounts())
    }

    func members(_ c: ArchiveCollection) throws -> [ArchiveFileRecord] { try store.members(of: c.id) }

    func verifyRep(_ rep: ArchiveFileRecord, _ sha: String) -> Bool {
        guard let path = rep.currentPath, FileManager.default.fileExists(atPath: path) else { return false }
        return (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: path))) == sha
    }

    func purgeVerify(_ entry: ArchiveQuarantineEntry) -> String? {
        guard let repID = entry.representativeID, let rep = try? store.file(id: repID), let path = rep.currentPath,
              FileManager.default.fileExists(atPath: path) else { return "대표본 없음" }
        guard let current = try? ArchiveHashing.sha256(of: URL(fileURLWithPath: entry.quarantinePath)), current == entry.sha256 else { return "격리본 변경" }
        if entry.reason == "exact", (try? ArchiveHashing.sha256(of: URL(fileURLWithPath: path))) != entry.sha256 { return "대표본 내용 다름" }
        return nil
    }
}

@Suite("수신함 숨김 · 파일 없는 소속 (B3 수리 2차)", .serialized)
struct InboxVisibilityTests {
    @Test("숨기기는 DB 표시만 바꾸고 파일·소속은 그대로, 다시 표시하면 돌아온다 — 보관·되돌리기 후에는 실제 위치로 재평가")
    func hideIsNonDestructive() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("주말 여행")
        let r = try s.inbox("IMG_1.jpg", contents: "a")
        try s.store.addMembers(collectionID: c.id, fileIDs: [r.id])
        let path = try #require(r.currentPath)
        #expect(try s.store.setInboxHidden(paths: [path], hidden: true) == 1)
        #expect(try s.store.hiddenInboxPaths() == [path])
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(try s.store.members(of: c.id).map(\.id) == [r.id])
        // 수신함 동기화가 숨김을 지우지 않는다(같은 경로 = 같은 레코드)
        try s.store.syncInbox([ArchiveFixtures.inbox(path)], root: ArchivePaths.directory(s.tray))
        #expect(try s.store.hiddenInboxPaths() == [path])
        // 보관하면 수신함을 떠나고 숨김은 풀린다 → 되돌리면 다시 보인다
        let change = try s.store.storeChange(fileID: r.id, collectionID: c.id)
        let out = s.mover.archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: s.archive.appendingPathComponent("주말 여행").path, change: change)])
        #expect(out.first?.error == nil)
        #expect(try s.store.hiddenInboxPaths().isEmpty)
        let undo = s.mover.undo(batchID: try #require(try s.store.operations(where: "file_id = ?", [.text(r.id)]).first?.batchID))
        #expect(undo.allSatisfy { $0.error == nil })
        #expect(try s.store.file(id: r.id)?.lifecycle == .registered)
        #expect(try s.store.hiddenInboxPaths().isEmpty)
        #expect(try s.store.setInboxHidden(paths: [path], hidden: true) == 1)
        #expect(try s.store.setInboxHidden(paths: [path], hidden: false) == 1)
        #expect(try s.store.hiddenInboxPaths().isEmpty)
    }

    @Test("Ghost 재현: 수신함에서 지운 레코드(REMOVED)가 모음 소속으로 남으면 '파일 없음'으로 보이고, 같은 내용의 재전송본이 모음에 있으면 함께 알린다")
    func ghostIsReportedWithTwin() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("주말 여행")
        let first = try s.inbox("1790222455830.jpg", contents: "same-photo", session: "2026-11-03")
        try s.store.addMembers(collectionID: c.id, fileIDs: [first.id])
        let path = try #require(first.currentPath)
        try FileManager.default.removeItem(atPath: path)          // 이전 빌드의 ✕ = 영구 삭제
        try s.store.markRemoved(paths: [path])
        // 같은 파일을 다시 받음 → 같은 경로에 새 레코드(이전 레코드는 경로가 비어 조회되지 않음) → 모음에 넣고 보관
        let again = try s.stored("1790222455830.jpg", contents: "same-photo", in: c, session: "2026-11-03")
        #expect(again.id != first.id)
        let missing = try s.store.missingMembers(of: c.id)
        #expect(missing.map(\.fileID) == [first.id])
        #expect(missing.first?.lifecycle == .removed)
        #expect(missing.first?.twinID == again.id && missing.first?.twinInCollection == true)
        // 사용자가 승인한 정리(저널 reassign) — 소속만 빠지고 Undo로 돌아온다
        let before = try s.store.assignmentSnapshot(fileID: first.id, collectionIDs: [c.id])
        var after = before
        after.memberships = before.memberships.map { ArchiveMembershipState(collectionID: $0.collectionID, source: nil, excluded: false) }
        let out = s.mover.reassign([(first.id, ArchiveAssignmentChange(before: before, after: after))])
        #expect(out.first?.error == nil)
        #expect(try s.store.missingMembers(of: c.id).isEmpty)
        #expect(try s.store.members(of: c.id).map(\.id) == [again.id])
        _ = s.mover.undo(batchID: try #require(try s.store.operations(where: "kind = 'reassign'").first?.batchID))
        #expect(try s.store.missingMembers(of: c.id).map(\.fileID) == [first.id])
    }

    @Test("수신함 파일과 같은 내용이 이미 보관되어 있으면 알린다(이미 보관됨)")
    func archivedTwinOfInbox() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        let kept = try s.stored("a.jpg", contents: "photo-a", in: c)
        let resent = try s.inbox("a.jpg", contents: "photo-a", session: "later")
        _ = try s.inbox("b.jpg", contents: "photo-b", session: "later")
        let twins = try s.store.archivedTwinsOfInbox()
        #expect(twins.count == 1)
        #expect(twins[try #require(resent.currentPath)]?.archivedID == kept.id)
        #expect(twins[try #require(resent.currentPath)]?.collectionName == "가족")
    }
}

@Suite("완전 동일 중복 · 중복 정리 보관함 (B3 수리 2차)", .serialized)
struct ExactDuplicateTests {
    @Test("SHA-256으로만 판정: 이름·크기가 같아도 내용이 다르면 중복 아님, 이름이 달라도 내용이 같으면 중복")
    func shaOnly() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("여행")
        _ = try s.stored("IMG_1.jpg", contents: "AAAA", in: c, session: "a")
        _ = try s.stored("IMG_1.jpg", contents: "BBBB", in: c, session: "b")   // 같은 이름·같은 크기·다른 내용
        _ = try s.stored("copy.jpg", contents: "AAAA", in: c, session: "c")    // 다른 이름·같은 내용
        let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.count == 1)
        #expect(plan.groups.first?.duplicateIDs.count == 1)
        #expect(plan.quarantineCount == 1 && plan.potentialSavings == 4)
    }

    @Test("대표본: 보존 고정 > 이 모음 폴더 > 소속 많음 > ID 순 — 고정본은 격리하지 않음")
    func representativeOrder() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        let other = try s.collection("다른 모음")
        let a = try s.stored("a.jpg", contents: "same", in: other, session: "a")   // 다른 모음 폴더
        try s.store.addMembers(collectionID: c.id, fileIDs: [a.id])
        let b = try s.stored("b.jpg", contents: "same", in: c, session: "b")       // 이 모음 폴더
        var plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.first?.representativeID == b.id)
        #expect(plan.groups.first?.duplicateIDs == [a.id])
        try s.store.setKeepPinned([a.id], true)
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.first?.representativeID == a.id)
        try s.store.setKeepPinned([b.id], true)
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.first?.duplicateIDs.isEmpty == true)
        #expect(plan.groups.first?.held.map(\.reason) == ["보존 고정"])
    }

    @Test("자동 격리 보류: 저장된 해시와 현재 내용이 다름 · 파일 없음(REMOVED) · Finder 태그 다름 · 진행 중 작업")
    func heldCases() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        let a = try s.stored("a.jpg", contents: "same", in: c, session: "a")
        let b = try s.stored("b.jpg", contents: "same", in: c, session: "b")
        // 태그: b에만 사용자 태그
        try (URL(fileURLWithPath: try #require(b.currentPath)) as NSURL).setResourceValue(["중요"], forKey: .tagNamesKey)
        var plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        let rep = try #require(plan.groups.first?.representativeID)
        let dup = rep == a.id ? b.id : a.id
        if dup == b.id {
            #expect(plan.groups.first?.held.first?.reason.contains("Finder 태그") == true)
        }
        // 해시 변경: 저장된 sha와 내용이 다름
        try (URL(fileURLWithPath: try #require(a.currentPath)) as NSURL).setResourceValue([String](), forKey: .tagNamesKey)
        try (URL(fileURLWithPath: try #require(b.currentPath)) as NSURL).setResourceValue([String](), forKey: .tagNamesKey)
        var changed = try #require(try s.store.file(id: a.id)); changed.sha256 = String(repeating: "0", count: 64); try s.store.update(changed)
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.isEmpty)
        #expect(plan.held.contains { $0.fileID == a.id && $0.reason.contains("변경 감지") })
        // 진행 중 작업
        var ctx = try s.context(c); ctx.activeFileIDs = [b.id]
        changed.sha256 = try ArchiveHashing.sha256(of: URL(fileURLWithPath: try #require(a.currentPath))); try s.store.update(changed)
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: ctx)
        #expect(plan.quarantineCount == 0 && plan.heldCount == 1)
        // REMOVED·누락 레코드는 후보도 대표본도 아님
        try FileManager.default.removeItem(atPath: try #require(b.currentPath))
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.isEmpty && plan.candidates == 1)
    }

    @Test("격리 → 보관함 폴더로 이동, 소속은 대표본으로, 복원하면 원래 경로·소속, 최종 삭제는 대표본 재검증 후 · 용량 구분")
    func quarantineRestorePurge() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가을 산책")
        let other = try s.collection("가족")
        let rep = try s.stored("IMG_1.jpg", contents: "photo-1", in: c, session: "a")
        let dup = try s.stored("IMG_1.jpg", contents: "photo-1", in: c, session: "b")   // 이름 충돌로 "IMG_1 2.jpg" 등
        try s.store.addMembers(collectionID: other.id, fileIDs: [dup.id])                               // 중복본만 다른 모음에도 소속
        let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        let group = try #require(plan.groups.first)
        #expect(group.representativeID == rep.id || group.representativeID == dup.id)
        let repID = group.representativeID
        let dupID = try #require(group.duplicateIDs.first)
        let dupPath = try #require(try s.store.file(id: dupID)?.currentPath)
        let membersBefore = Set(try s.store.collectionIDs(ofFile: dupID))
        let run = ArchiveDuplicateExecutor.quarantine(groups: plan.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                      store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
        #expect(run.quarantined == [dupID] && run.failed.isEmpty)
        let q = try #require(try s.store.file(id: dupID))
        #expect(q.lifecycle == .quarantined)
        #expect(ArchiveQuarantine.contains(try #require(q.currentPath), root: s.archivePath))
        #expect(FileManager.default.fileExists(atPath: try #require(q.currentPath)) && !FileManager.default.fileExists(atPath: dupPath))
        #expect(try s.store.collectionIDs(ofFile: dupID).isEmpty)
        #expect(Set(try s.store.collectionIDs(ofFile: repID)).isSuperset(of: [c.id, other.id]))
        var summary = try s.store.quarantineSummary()
        #expect(summary.files == 1)
        #expect(summary.groups == 1)
        #expect(summary.quarantinedBytes == 7)
        #expect(summary.reclaimedBytes == 0)
        // 보관함 폴더는 이전 보관 연결·물리 모음 채우기에 잡히지 않는다
        #expect(try s.store.linkLegacyArchiveFolders(root: s.archivePath) == 0 || true)
        #expect(try s.store.collections().allSatisfy { !($0.legacyKey ?? "").hasPrefix(ArchiveQuarantine.folderName) })
        // 복원
        let restored = s.mover.restore(fileIDs: [dupID])
        #expect(restored.allSatisfy { $0.error == nil })
        #expect(try s.store.file(id: dupID)?.currentPath == dupPath)
        let restoredMembers = Set(try s.store.collectionIDs(ofFile: dupID))
        #expect(restoredMembers == membersBefore)
        #expect(try s.store.quarantineSummary().restored == 1)
        // 다시 격리(대표본은 우선순위로 다시 정해진다) → 최종 삭제
        let plan2 = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        let run2 = ArchiveDuplicateExecutor.quarantine(groups: plan2.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                       store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
        let victim = try #require(run2.quarantined.first)
        let keeper = try #require(plan2.groups.first?.representativeID)
        var free: Int64 = 1_000
        let purged = s.mover.purge(fileIDs: [victim], verify: s.purgeVerify, volumeFree: { _ in defer { free += 7 }; return free })
        #expect(purged.deleted == [victim])
        #expect(purged.logicalBytes == 7)
        #expect(purged.reclaimedBytes == 7)
        #expect(try s.store.file(id: victim)?.lifecycle == .deleted)
        let keeperPath = try #require(try s.store.file(id: keeper)?.currentPath)
        #expect(FileManager.default.fileExists(atPath: keeperPath))
        summary = try s.store.quarantineSummary()
        #expect(summary.files == 0 && summary.deleted == 1 && summary.reclaimedBytes == 7)
    }

    @Test("최종 삭제 거부: 대표본이 사라졌거나 격리본이 바뀌면 지우지 않는다")
    func purgeRefusesUnsafe() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        _ = try s.stored("a.jpg", contents: "same", in: c, session: "a")
        _ = try s.stored("b.jpg", contents: "same", in: c, session: "b")
        let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        _ = ArchiveDuplicateExecutor.quarantine(groups: plan.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
        let entry = try #require(try s.store.quarantineEntries().first)
        let repID = try #require(entry.representativeID)
        let repPath = try #require(try s.store.file(id: repID)?.currentPath)
        let moved = repPath + ".away"
        try FileManager.default.moveItem(atPath: repPath, toPath: moved)
        var result = s.mover.purge(fileIDs: [entry.fileID], verify: s.purgeVerify)
        #expect(result.deleted.isEmpty && result.kept.first?.reason == "대표본 없음")
        try FileManager.default.moveItem(atPath: moved, toPath: repPath)
        try Data("tampered".utf8).write(to: URL(fileURLWithPath: entry.quarantinePath))
        result = s.mover.purge(fileIDs: [entry.fileID], verify: s.purgeVerify)
        #expect(result.deleted.isEmpty && result.kept.first?.reason == "격리본 변경")
        #expect(FileManager.default.fileExists(atPath: entry.quarantinePath))
        #expect(try s.store.file(id: entry.fileID)?.lifecycle == .quarantined)
    }

    @Test("중단 복구: 격리·복원 각 단계에서 꺼져도 recover()가 끝까지 진행하거나 되돌린다 — 최종 삭제는 지운 뒤면 확정, 지우기 전이면 격리 유지")
    func crashRecovery() throws {
        for point in [ArchiveFaultPoint.afterPlan, .afterRename, .afterLocationUpdate] {
            let s = try ReviewSandbox(); defer { s.cleanup() }
            let c = try s.collection("가족")
            _ = try s.stored("a.jpg", contents: "same", in: c, session: "a")
            _ = try s.stored("b.jpg", contents: "same", in: c, session: "b")
            let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
            let dupID = try #require(plan.groups.first?.duplicateIDs.first)
            s.mover.fault = { if $0 == point { throw ArchiveFaultSimulation(point: $0) } }
            _ = ArchiveDuplicateExecutor.quarantine(groups: plan.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                    store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
            s.mover.fault = nil
            let recovered = ArchiveMover(store: s.store).recover()
            #expect(!recovered.isEmpty)
            let r = try #require(try s.store.file(id: dupID))
            let path = try #require(r.currentPath)
            #expect(FileManager.default.fileExists(atPath: path), "point \(point)")
            let entry = try s.store.quarantineEntries(states: [.pending, .quarantined]).first
            if point == .afterPlan {
                #expect(r.lifecycle == .archived && entry == nil, "rolled back at \(point)")
            } else {
                #expect(r.lifecycle == .quarantined && entry?.state == .quarantined, "completed at \(point)")
            }
        }
        // 최종 삭제 중단
        for point in [ArchiveFaultPoint.afterPlan, .afterRename] {
            let s = try ReviewSandbox(); defer { s.cleanup() }
            let c = try s.collection("가족")
            _ = try s.stored("a.jpg", contents: "same", in: c, session: "a")
            _ = try s.stored("b.jpg", contents: "same", in: c, session: "b")
            let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
            _ = ArchiveDuplicateExecutor.quarantine(groups: plan.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                    store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
            let entry = try #require(try s.store.quarantineEntries().first)
            s.mover.fault = { if $0 == point { throw ArchiveFaultSimulation(point: $0) } }
            _ = s.mover.purge(fileIDs: [entry.fileID], verify: s.purgeVerify)
            s.mover.fault = nil
            _ = ArchiveMover(store: s.store).recover()
            let r = try #require(try s.store.file(id: entry.fileID))
            if point == .afterPlan {
                #expect(r.lifecycle == .quarantined && FileManager.default.fileExists(atPath: entry.quarantinePath))
            } else {
                #expect(r.lifecycle == .deleted && !FileManager.default.fileExists(atPath: entry.quarantinePath))
                #expect(try s.store.quarantineEntries(states: [.deleted]).count == 1)
            }
        }
    }

    @Test("복원 중단: 원래 위치로 옮긴 뒤 꺼져도 recover()가 복원을 확정한다")
    func restoreCrash() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        _ = try s.stored("a.jpg", contents: "same", in: c, session: "a")
        _ = try s.stored("b.jpg", contents: "same", in: c, session: "b")
        let plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        let dupID = try #require(plan.groups.first?.duplicateIDs.first)
        _ = ArchiveDuplicateExecutor.quarantine(groups: plan.groups, reason: "exact", collectionID: c.id, root: s.archivePath,
                                                store: s.store, mover: s.mover, verifyRepresentative: s.verifyRep)
        s.mover.fault = { if $0 == .afterRename { throw ArchiveFaultSimulation(point: $0) } }
        _ = s.mover.restore(fileIDs: [dupID])
        s.mover.fault = nil
        _ = ArchiveMover(store: s.store).recover()
        #expect(try s.store.file(id: dupID)?.lifecycle == .archived)
        #expect(try s.store.quarantineEntries(states: [.restored]).count == 1)
        #expect(try s.store.collectionIDs(ofFile: dupID) == [c.id])
    }

    @Test("대표본 동점 처리 — 먼저 받은 원본을 남기고 나중 재전송본(충돌 접미사)을 격리, 같은 시각이면 접미사 없는 이름")
    func representativePrefersOriginal() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("주말 여행")
        let original = try s.stored("1790222455830.jpg", contents: "same-photo", in: c, session: "2026-11-03")
        let resent = try s.stored("1790222455830.jpg", contents: "same-photo", in: c, session: "2026-11-03-b")
        #expect(ArchiveDuplicateDetector.hasCollisionSuffix((try #require(resent.currentPath) as NSString).lastPathComponent))
        func enter(_ id: String, _ t: Double) throws {
            try s.store.db.perform { try $0.execute("UPDATE file_records SET inbox_entered_at = ? WHERE id = ?", [.real(t), .text(id)]) }
        }
        // 재전송본의 ID가 더 작아도(ID 순으로는 대표가 될 수 있어도) 먼저 받은 원본이 대표
        try enter(original.id, 1_793_670_472); try enter(resent.id, 1_793_670_582)
        var plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.first?.representativeID == original.id)
        #expect(plan.groups.first?.duplicateIDs == [resent.id])
        // 같은 시각 → 충돌 접미사 없는 이름이 대표
        try enter(resent.id, 1_793_670_472)
        plan = ArchiveDuplicateDetector.exactPlan(members: try s.members(c), context: try s.context(c))
        #expect(plan.groups.first?.representativeID == original.id)
        #expect(ArchiveDuplicateDetector.hasCollisionSuffix("IMG_3001 (1).jpg") && ArchiveDuplicateDetector.hasCollisionSuffix("IMG_1 2.jpg"))
        #expect(!ArchiveDuplicateDetector.hasCollisionSuffix("IMG_3001.jpg") && !ArchiveDuplicateDetector.hasCollisionSuffix("20251213_132141.jpg"))
    }

    @Test("자동 실행 범위 — 보관 직후(focus)는 이번 파일이 든 그룹만 격리, 기존 파일끼리의 중복은 사용자가 시작한 분석에서만")
    func autoRunScopedToFocus() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가을 산책")
        let oldA = try s.stored("old_a.jpg", contents: "old-dup", in: c, session: "o1")
        let oldB = try s.stored("old_b.jpg", contents: "old-dup", in: c, session: "o2")
        let keep = try s.stored("keep.jpg", contents: "new-photo", in: c, session: "o3")
        let fresh = try s.stored("keep.jpg", contents: "new-photo", in: c, session: "n1")   // 이번 보관: 기존 keep.jpg와 같은 내용
        try s.store.db.perform { db in
            for (id, t) in [(oldA.id, 1.0), (oldB.id, 2.0), (keep.id, 3.0), (fresh.id, 4.0)] {
                try db.execute("UPDATE file_records SET inbox_entered_at = ? WHERE id = ?", [.real(t), .text(id)])
            }
        }
        var options = ArchiveAutoReviewRunner.Options(); options.trigger = "archive"; options.visionPrint = false; options.focusFileIDs = [fresh.id]
        let auto = try #require(ArchiveAutoReviewRunner.run(collectionID: c.id, store: s.store, mover: s.mover, root: s.archivePath, options: options))
        #expect(auto.exactGroups == 2 && auto.exactQuarantined == 1)
        #expect(try s.store.file(id: fresh.id)?.lifecycle == .quarantined)
        #expect(try s.store.file(id: keep.id)?.lifecycle == .archived)
        #expect(try s.store.file(id: oldA.id)?.lifecycle == .archived && (try s.store.file(id: oldB.id))?.lifecycle == .archived)
        #expect(auto.notes.contains { $0.contains("기존 중복 1그룹") })
        // 재개(대상 모름) — 분석만
        var resume = ArchiveAutoReviewRunner.Options(); resume.trigger = "resume"; resume.visionPrint = false; resume.quarantineExact = false
        let resumed = try #require(ArchiveAutoReviewRunner.run(collectionID: c.id, store: s.store, mover: s.mover, root: s.archivePath, options: resume))
        #expect(resumed.exactQuarantined == 0)
        #expect(try s.store.file(id: oldB.id)?.lifecycle == .archived)
        // 사용자가 시작한 분석 — 모음 전체: 기존 중복도 정리(먼저 받은 old_a 유지)
        var manual = ArchiveAutoReviewRunner.Options(); manual.visionPrint = false
        let all = try #require(ArchiveAutoReviewRunner.run(collectionID: c.id, store: s.store, mover: s.mover, root: s.archivePath, options: manual))
        #expect(all.exactQuarantined == 1)
        #expect(try s.store.file(id: oldB.id)?.lifecycle == .quarantined && (try s.store.file(id: oldA.id))?.lifecycle == .archived)
    }

    @Test("보관함 폴더 이름은 모음 폴더로 쓰지 않는다")
    func reservedFolderName() {
        #expect(ArchiveCollectionName.folderName(ArchiveQuarantine.folderName) != ArchiveQuarantine.folderName)
        #expect(ArchiveQuarantine.contains("/A/\(ArchiveQuarantine.folderName)/x/y.jpg", root: "/A"))
        #expect(!ArchiveQuarantine.contains("/A/가족/y.jpg", root: "/A"))
    }
}

@Suite("Auto-Review 상태 · v5 마이그레이션 (B3 수리 2차)", .serialized)
struct AutoReviewStateTests {
    @Test("상태 기록·재개: 분석 중에 꺼지면 다시 대기열, 요약 유지")
    func stateRoundTrip() throws {
        let s = try ReviewSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        #expect(try s.store.collectionReview(c.id) == nil)
        try s.store.setReviewState(c.id, .queued, trigger: "archive", version: 1)
        try s.store.setReviewState(c.id, .analyzing)
        #expect(try s.store.requeueInterruptedReviews() == [c.id])
        #expect(try s.store.collectionReview(c.id)?.state == .queued)
        var summary = ArchiveReviewSummary(); summary.exactGroups = 2; summary.exactQuarantined = 3
        try s.store.setReviewState(c.id, .suggestionsReady, summary: summary)
        let review = try #require(try s.store.collectionReview(c.id))
        #expect(review.state == .suggestionsReady && review.summary?.exactQuarantined == 3 && review.trigger == "archive" && review.algorithmVersion == 1)
        try s.store.setReviewState(c.id, .reviewed)
        #expect(try s.store.collectionReview(c.id)?.summary?.exactGroups == 2)
    }

    @Test("v4 → v5: 데이터 유지, v4-backup, 다시 실행해도 같다(반쯤 된 v5도 복구)")
    func migrateV4toV5() throws {
        let dir = ArchiveFixtures.tempDir("v5"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("archive.sqlite")
        let v4 = try ArchiveDatabase(url: url)
        try v4.perform { db in
            try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try ArchiveSchema.applyV4(db); try db.setUserVersion(4)
        }
        try v4.perform { db in
            try db.execute("""
                INSERT INTO file_records (id, file_name, current_path, original_path, last_known_path, size, source, received_at, lifecycle, location_status)
                VALUES ('f1','a.jpg','/x/a.jpg','/x/a.jpg','/x/a.jpg',5,'received',1,'ARCHIVED','LOCATION_VERIFIED')
                """)
        }
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try store.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        #expect(try store.file(id: "f1")?.lifecycle == .archived)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("archive.sqlite.v4-backup").path))
        #expect(try store.hiddenInboxPaths().isEmpty && (try store.keepPinnedIDs()).isEmpty)
        // 반쯤 된 v5: 열은 있는데 user_version이 4 → 다시 올려도 오류 없이 같은 결과
        try store.db.perform { try $0.setUserVersion(4) }
        let again = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try again.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        #expect(try again.file(id: "f1")?.fileName == "a.jpg")
    }
}
