import Darwin
import Foundation
import Testing

// Smart Backup 기존 저장소 검사 · 의존 관계 · 안전한 정리(v0.1.3 B7, 지시서 §9~§11).
// 실제 BackupEngine으로 만든 관리형 백업과 관리 안 된 폴더를 임시 폴더에 만든다. 휴지통은 시험용(임시 폴더로 옮기기·항상 실패) — 사용자 데이터 없음.

private enum AuditFixture {
    static func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nb7-audit-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: BackupRealPath.resolve(url), isDirectory: true)
    }

    @discardableResult
    static func write(_ text: String, _ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    static func bump(_ url: URL, _ text: String) {
        write(text, url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(7)], ofItemAtPath: url.path)
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    static let shared = "family photo bytes — shared by two collections"

    /// 실제 엔진으로 만든 관리형 백업: 서로 관계없는 두 모음(가족·여행)이 같은 파일을 가진다 + 낱개 파일 하나.
    /// 그 뒤 "다른 도구"가 같은 내용의 추적되지 않은 사본을 넣는다(`untracked` 상대 경로들).
    static func managedBackup(_ base: URL, untracked: [String] = ["Collections/가족/shared copy.jpg"]) throws -> (root: URL, rootID: String) {
        let root = base.appendingPathComponent("NotchManager_Backup", isDirectory: true)
        let rootID = UUID().uuidString
        let identity = BackupRootIdentity(schemaVersion: 1, backupRootID: rootID, createdAt: Date(), createdBy: "test", volumeUUIDAtCreation: nil)
        try BackupFileIO.writeSmallFile(try BackupManifestStore.encoder.encode(identity),
                                        to: BackupManifestStore.metadataURL(root).appendingPathComponent(BackupLayout.rootIdentityFile))
        let photo = write(shared, base.appendingPathComponent("src/shared.jpg"))
        let doc = write("a document only backed up once", base.appendingPathComponent("src/doc.txt"))
        func item(_ url: URL, _ logical: String, _ collections: [String]) -> BackupSourceItem {
            BackupSourceItem(sourceRecordID: nil, sourceType: collections.isEmpty ? .file : .collectionMember, sourcePath: url.path, logicalPath: logical,
                             collectionIDs: collections, originalRelativePath: nil, fingerprint: BackupFileIO.fingerprint(of: url)!)
        }
        let snapshot = BackupSourceSnapshot(
            id: UUID().uuidString, createdAt: Date(),
            items: [item(photo, "Collections/가족/shared.jpg", ["A"]), item(photo, "Collections/여행/shared.jpg", ["B"]), item(doc, "Files/doc.txt", [])],
            emptyDirectories: [], excluded: [],
            collections: [BackupCollectionNode(id: "A", name: "가족", parentID: nil, folderPath: "가족"),
                          BackupCollectionNode(id: "B", name: "여행", parentID: nil, folderPath: "여행")])
        let engine = BackupEngine(root: root, backupRootID: rootID)
        let result = try engine.run(try engine.plan(snapshot: snapshot), sessionID: "gen1", profile: nil)
        #expect(result.state == .completed && result.copied == 3)
        for path in untracked { write(shared, root.appendingPathComponent(path)) }
        return (root, rootID)
    }

    /// 관리 안 된 폴더(Finder로 만든 백업): 같은 내용 세 개 + 고유 파일.
    static func unmanagedFolder(_ base: URL) -> URL {
        let root = base.appendingPathComponent("백업", isDirectory: true)
        write("kindergarten photo", root.appendingPathComponent("어린이집/x.jpg"))
        write("kindergarten photo", root.appendingPathComponent("이전백업/x.jpg"))
        write("kindergarten photo", root.appendingPathComponent("이전백업/2025/x.jpg"))
        write("unique travel note", root.appendingPathComponent("여행/note.txt"))
        return root
    }

    static func audit(_ root: URL, store: BackupStore? = nil, active: Bool = false) -> BackupAuditResult {
        BackupAuditor(store: store).audit(root: root, activeBackupJob: active)
    }

    static func item(_ result: BackupAuditResult, _ relative: String) -> DuplicateScanItem? {
        BackupReportIndex(result.report).item(relative) ?? BackupTreeScanner.scan(root: URL(fileURLWithPath: result.report.rootPath)).items.first { $0.relativePath == relative }
    }

    /// 목록·종류·크기·mtime·ctime(ns)·xattr(링크는 따라가지 않음, 무시 이름 포함).
    static func snapshot(_ root: String) -> [String: String] {
        var result: [String: String] = [:]
        var stack = [""]
        while let rel = stack.popLast() {
            let path = rel.isEmpty ? root : root + "/" + rel
            var info = stat()
            guard lstat(path, &info) == 0 else { result[rel] = "missing"; continue }
            let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            var names = [CChar](repeating: 0, count: max(1, length))
            if length > 0 { _ = listxattr(path, &names, length, XATTR_NOFOLLOW) }
            result[rel] = "\(info.st_mode) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) "
                + "\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec) x=\(length > 0 ? String(cString: names) : "")"
            if info.st_mode & S_IFMT == S_IFDIR, let children = try? FileManager.default.contentsOfDirectory(atPath: path) {
                result[rel + "/<list>"] = children.sorted().joined(separator: "|")
                stack.append(contentsOf: children.map { rel.isEmpty ? $0 : rel + "/" + $0 })
            }
        }
        return result
    }

    static func cleanupFiles(_ root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: BackupManifestStore.historyURL(root).path)) ?? []).filter { $0.hasPrefix("cleanup-") }
    }
}

/// 시험용 휴지통: 지정한 임시 폴더로 옮긴다(같은 볼륨).
private struct FolderTrash: BackupTrash {
    let folder: URL
    func trash(_ url: URL) throws -> URL? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}

/// 휴지통을 지원하지 않는 볼륨.
private struct UnsupportedTrash: BackupTrash {
    func trash(_ url: URL) throws -> URL? { throw CocoaError(.featureUnsupported) }
}

private final class FaultCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

@Suite("Smart Backup — 기존 저장소 검사·의존 관계·안전한 정리", .serialized)
struct SmartBackupAuditCleanupTests {
    // MARK: 검사 · 의존 관계

    @Test("관리형 검사 — 모음별 추적 사본은 보호, 다른 도구가 넣은 사본만 SAFE_CANDIDATE, 요약은 확보 공간 0")
    func managedAuditAndDependencies() throws {
        let base = AuditFixture.temp("managed"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, rootID) = try AuditFixture.managedBackup(base)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root, store: store)
        let s = result.summary
        #expect(s.managed && s.backupRootID == rootID && s.manifestProblems.isEmpty && s.scannedRoot == root.path)
        #expect(s.fileCount == 4 && s.duplicateGroupCount == 1 && s.duplicateCopyCount == 2)
        #expect(s.safelyActionableCount == 1 && s.protectedDuplicateCount == 2 && s.unverifiedCount == 0 && s.scanErrorCount == 0)
        #expect(s.duplicateLogicalBytes == 2 * Int64(AuditFixture.shared.utf8.count) && s.freedBytes == 0)
        #expect(s.volumeUUID != nil && s.volumeName != nil)
        #expect(try store.scans().first?.id == result.report.id)

        let tracked = try #require(AuditFixture.item(result, "Collections/가족/shared.jpg"))
        let dep = result.dependencies(of: tracked)
        #expect(dep.safety == .preserveCollectionStructure && dep.objectID != nil && dep.objectState == .present)
        #expect(dep.generations == [1] && dep.collections == ["가족"] && dep.logicalPaths == ["Collections/가족/shared.jpg"])
        #expect(!dep.isLastVerifiedCopy && dep.otherVerifiedCopies.count == 2)
        let untracked = try #require(AuditFixture.item(result, "Collections/가족/shared copy.jpg"))
        let depU = result.dependencies(of: untracked)
        #expect(depU.safety == .safeCandidate && depU.objectID == nil && depU.concerns.isEmpty)
        let doc = try #require(AuditFixture.item(result, "Files/doc.txt"))
        let depD = result.dependencies(of: doc)
        #expect(depD.safety == .notDuplicate && depD.isLastVerifiedCopy && depD.generations == [1])
    }

    @Test("의존 관계는 보수적 — 진행 중 백업·검사 뒤 변경·매체 분리·매니페스트 없음이면 SAFE가 아니다")
    func conservativeDependencies() throws {
        let base = AuditFixture.temp("conservative"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let result = AuditFixture.audit(root)
        let untracked = try #require(AuditFixture.item(result, "Collections/가족/shared copy.jpg"))
        let active = result.dependencies(of: untracked, activeBackupJob: true)
        #expect(active.safety == .requiresReview && active.concerns.contains(.activeBackupJob))
        #expect(AuditFixture.audit(root, active: true).summary.safelyActionableCount == 0)
        AuditFixture.bump(root.appendingPathComponent("Collections/가족/shared copy.jpg"), AuditFixture.shared)
        #expect(result.dependencies(of: untracked).concerns.contains(.changedSinceScan))
        let moved = base.appendingPathComponent("detached")
        try FileManager.default.moveItem(at: root, to: moved)
        #expect(result.dependencies(of: untracked).concerns.contains(.destinationOffline))
        try FileManager.default.moveItem(at: moved, to: root)

        let plain = AuditFixture.unmanagedFolder(base)
        let unmanaged = AuditFixture.audit(plain)
        let x = try #require(AuditFixture.item(unmanaged, "이전백업/x.jpg"))
        let depX = unmanaged.dependencies(of: x)
        #expect(!unmanaged.summary.managed && depX.safety == .requiresReview && depX.concerns.contains(.manifestMissing))
    }

    @Test("검사는 읽기 전용 — 관리형·관리 안 됨 모두 목록·크기·mtime·ctime·xattr이 그대로")
    func auditIsReadOnly() throws {
        let base = AuditFixture.temp("ro"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let plain = AuditFixture.unmanagedFolder(base)
        let tag = Array("tag".utf8)
        #expect(setxattr(plain.appendingPathComponent("여행/note.txt").path, "com.notchmanager.test", tag, tag.count, 0, 0) == 0)
        let before = AuditFixture.snapshot(base.path)
        let store = try BackupStore.inMemory()
        let managed = AuditFixture.audit(root, store: store)
        let unmanaged = AuditFixture.audit(plain, store: store)
        _ = BackupCleanupPlanner.preview(selectedPaths: managed.report.groups.flatMap { $0.members.map(\.item.path) }, report: managed.report, root: root)
        _ = BackupCleanupPlanner.preview(selectedPaths: unmanaged.report.groups.flatMap { $0.members.map(\.item.path) }, report: unmanaged.report, root: plain)
        #expect(AuditFixture.snapshot(base.path) == before)
        #expect(!FileManager.default.fileExists(atPath: plain.appendingPathComponent(BackupLayout.metadataFolder).path))
    }

    @Test("관리형 루트의 하위 폴더만 검사하면 아무것도 정리할 수 없다")
    func subfolderOfManagedRootIsBlocked() throws {
        let base = AuditFixture.temp("sub"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let sub = root.appendingPathComponent("Collections", isDirectory: true)
        let result = AuditFixture.audit(sub)
        #expect(result.summary.enclosingManagedRoot == root.path && result.summary.safelyActionableCount == 0)
        let preview = BackupCleanupPlanner.preview(selectedPaths: result.report.groups.flatMap { $0.members.map(\.item.path) }, report: result.report, root: sub)
        #expect(preview.blockingProblem != nil && preview.executableCount == 0)
    }

    // MARK: 계획

    @Test("미리 보기 — 추적 객체는 실행 불가(보호), 모르는 사본은 실행 가능, 예상 확보 공간 0")
    func managedPreview() throws {
        let base = AuditFixture.temp("preview"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let result = AuditFixture.audit(root)
        let copy = root.appendingPathComponent("Collections/가족/shared copy.jpg").path
        let trackedPath = root.appendingPathComponent("Collections/여행/shared.jpg").path
        let preview = BackupCleanupPlanner.preview(selectedPaths: [copy, trackedPath, root.appendingPathComponent("Files/doc.txt").path],
                                                   report: result.report, root: root)
        #expect(preview.selectedCount == 3 && preview.executableCount == 1 && preview.unknownPaths.count == 1)
        let exec = try #require(preview.candidates.first { $0.executable })
        #expect(exec.path == copy && exec.safety == .safeCandidate && exec.keeperPaths.count == 2)
        let protected = try #require(preview.candidates.first { $0.path == trackedPath })
        #expect(!protected.executable && protected.objectID != nil && protected.safety == .preserveCollectionStructure)
        #expect(preview.preservationRisks.contains { $0.contains("추적 객체") })
        #expect(preview.expectedFreedBytes == 0 && preview.freedSpaceNote.contains("0"))
        #expect(preview.affectedGenerations.isEmpty && preview.executableLogicalBytes == Int64(AuditFixture.shared.utf8.count))
        #expect(preview.trashSupport == .available && preview.blockingProblem == nil)
    }

    @Test("관리 안 됨 — 모두 REQUIRES_REVIEW, 다른 검증된 사본이 남을 때만 직접 휴지통, 모든 사본은 고를 수 없음")
    func unmanagedPreviewRules() throws {
        let base = AuditFixture.temp("unmanaged"); defer { try? FileManager.default.removeItem(at: base) }
        let root = AuditFixture.unmanagedFolder(base)
        let result = AuditFixture.audit(root)
        #expect(result.summary.safelyActionableCount == 0 && result.report.groups.first?.members.allSatisfy { $0.safety == .requiresReview } == true)
        let one = BackupCleanupPlanner.preview(selectedPaths: ["이전백업/x.jpg"], report: result.report, root: root)
        let only = try #require(one.candidates.first)
        #expect(only.executable && only.safety == .requiresReview && only.keeperPaths.count == 2)
        let all = BackupCleanupPlanner.preview(selectedPaths: ["어린이집/x.jpg", "이전백업/x.jpg", "이전백업/2025/x.jpg"], report: result.report, root: root)
        #expect(all.executableCount == 2)
        let kept = try #require(all.candidates.first { !$0.executable })
        #expect(kept.relativePath == "어린이집/x.jpg" && all.preservationRisks.contains { $0.contains("모든 사본") })
        #expect(all.candidates.filter(\.executable).allSatisfy { $0.keeperPaths.contains(kept.path) })
        let unique = BackupCleanupPlanner.preview(selectedPaths: ["여행/note.txt"], report: result.report, root: root)
        #expect(unique.executableCount == 0)
    }

    // MARK: 실행

    @Test("관리형 실행 — 모르는 사본만 휴지통, 원래 위치 확인, 매니페스트에 정리 기록(이력 보존), 남긴 사본 재확인, 기록 확정")
    func managedExecuteSuccess() throws {
        let base = AuditFixture.temp("exec"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let store = try BackupStore.inMemory()
        let before = try #require(try BackupManifestStore.load(root: root)?.manifest)
        let result = AuditFixture.audit(root, store: store)
        let copy = root.appendingPathComponent("Collections/가족/shared copy.jpg")
        let preview = BackupCleanupPlanner.preview(selectedPaths: [copy.path, root.appendingPathComponent("Collections/여행/shared.jpg").path],
                                                   report: result.report, root: root)
        let trashDir = base.appendingPathComponent("trash")
        let outcome = try BackupCleanupExecutor(store: store, trash: FolderTrash(folder: trashDir))
            .execute(preview, report: result.report, root: root, approved: true)
        print("[SmartBackupCleanup] managed trashed=\(outcome.space.logicalBytesTrashed) free before=\(outcome.space.freeBytesBefore ?? -1) after=\(outcome.space.freeBytesAfter ?? -1) delta=\(outcome.space.actualFreeDelta ?? 0)")
        #expect(outcome.state == .completed && outcome.entries.map(\.state) == [.trashed] && outcome.keepersVerified && outcome.manifestUpdated)
        let trashed = try FileManager.default.contentsOfDirectory(atPath: trashDir.path)
        #expect(!AuditFixture.exists(copy) && trashed.count == 1)
        #expect(AuditFixture.exists(root.appendingPathComponent("Collections/가족/shared.jpg")) && AuditFixture.exists(root.appendingPathComponent("Collections/여행/shared.jpg")))
        #expect(outcome.space.expectedFreedNow == 0 && outcome.space.logicalBytesTrashed == Int64(AuditFixture.shared.utf8.count))
        let after = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(after.objects == before.objects && after.generations == before.generations && after.sequence == before.sequence + 1)
        let record = try #require(after.cleanups.last)
        #expect(record.operationID == outcome.operationID && record.objectIDs.isEmpty && record.untrackedPaths == ["Collections/가족/shared copy.jpg"])
        let journalURL = URL(fileURLWithPath: try #require(outcome.journalPath))
        let journal = try BackupManifestStore.decoder.decode(BackupCleanupJournal.self, from: Data(contentsOf: journalURL))
        #expect(journal.completedAt != nil && journal.result == "completed" && journal.scanID == result.report.id && journal.selectedEntries.count == 1)
        #expect(try store.cleanupRows().first?.string("state") == "completed")
        #expect(BackupCleanupJournalStore.pending(root: root, store: store).isEmpty)
        // 다시 검사하면 같은 내용은 추적 사본 둘만(정리 후보 없음)
        #expect(AuditFixture.audit(root).summary.safelyActionableCount == 0)
    }

    @Test("승인이 없으면 거부 — 아무것도 옮기지 않고 기록도 남기지 않는다")
    func approvalRequired() throws {
        let base = AuditFixture.temp("approve"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root)
        let copy = root.appendingPathComponent("Collections/가족/shared copy.jpg")
        let preview = BackupCleanupPlanner.preview(selectedPaths: [copy.path], report: result.report, root: root)
        #expect(throws: BackupCleanupError.notApproved) {
            try BackupCleanupExecutor(store: store, trash: FolderTrash(folder: base.appendingPathComponent("trash"))).execute(preview, report: result.report, root: root, approved: false)
        }
        let rows = try store.cleanupRows()
        #expect(AuditFixture.exists(copy) && AuditFixture.cleanupFiles(root).isEmpty && rows.isEmpty)
    }

    @Test("실행 전 매체 분리(루트 없음) → 중단, 아무것도 옮기지 않음")
    func rootRemovedBeforeExecute() throws {
        let base = AuditFixture.temp("offline"); defer { try? FileManager.default.removeItem(at: base) }
        let (root, _) = try AuditFixture.managedBackup(base)
        let result = AuditFixture.audit(root)
        let preview = BackupCleanupPlanner.preview(selectedPaths: [root.appendingPathComponent("Collections/가족/shared copy.jpg").path], report: result.report, root: root)
        let detached = base.appendingPathComponent("detached")
        try FileManager.default.moveItem(at: root, to: detached)
        #expect(throws: BackupCleanupError.destinationOffline) {
            try BackupCleanupExecutor(store: nil, trash: FolderTrash(folder: base.appendingPathComponent("trash"))).execute(preview, report: result.report, root: root, approved: true)
        }
        #expect(AuditFixture.exists(detached.appendingPathComponent("Collections/가족/shared copy.jpg")))
        #expect(!AuditFixture.exists(base.appendingPathComponent("trash")))
    }

    @Test("관리 안 됨 실행 — 모든 사본 선택 시 하나는 남기고 휴지통, 기록은 DB에만(사용자 폴더에 메타데이터 없음)")
    func unmanagedExecute() throws {
        let base = AuditFixture.temp("uexec"); defer { try? FileManager.default.removeItem(at: base) }
        let root = AuditFixture.unmanagedFolder(base)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root, store: store)
        let preview = BackupCleanupPlanner.preview(selectedPaths: ["어린이집/x.jpg", "이전백업/x.jpg", "이전백업/2025/x.jpg"], report: result.report, root: root)
        let outcome = try BackupCleanupExecutor(store: store, trash: FolderTrash(folder: base.appendingPathComponent("trash")))
            .execute(preview, report: result.report, root: root, approved: true)
        #expect(outcome.state == .completed && outcome.entries.count == 2 && outcome.entries.allSatisfy { $0.state == .trashed } && outcome.keepersVerified)
        #expect(AuditFixture.exists(root.appendingPathComponent("어린이집/x.jpg")))
        #expect(!AuditFixture.exists(root.appendingPathComponent("이전백업/x.jpg")) && !AuditFixture.exists(root.appendingPathComponent("이전백업/2025/x.jpg")))
        #expect(outcome.journalPath == nil && !outcome.manifestUpdated)
        #expect(!AuditFixture.exists(root.appendingPathComponent(BackupLayout.metadataFolder)))
        #expect(try store.cleanupRows().first?.string("state") == "completed")
        // DB가 없으면 기록 없이 옮기지 않는다
        let again = AuditFixture.unmanagedFolder(AuditFixture.temp("uexec2"))
        defer { try? FileManager.default.removeItem(at: again.deletingLastPathComponent()) }
        let r2 = AuditFixture.audit(again)
        let p2 = BackupCleanupPlanner.preview(selectedPaths: ["이전백업/x.jpg"], report: r2.report, root: again)
        #expect(throws: BackupCleanupError.journalUnavailable) {
            try BackupCleanupExecutor(store: nil, trash: FolderTrash(folder: base.appendingPathComponent("trash2"))).execute(p2, report: r2.report, root: again, approved: true)
        }
        #expect(AuditFixture.exists(again.appendingPathComponent("이전백업/x.jpg")))
    }

    @Test("휴지통 미지원 — 원본 유지, 미지원으로 표시(영구 삭제 없음)")
    func trashUnsupportedKeepsOriginal() throws {
        let base = AuditFixture.temp("notrash"); defer { try? FileManager.default.removeItem(at: base) }
        let root = AuditFixture.unmanagedFolder(base)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root)
        let preview = BackupCleanupPlanner.preview(selectedPaths: ["이전백업/x.jpg"], report: result.report, root: root)
        let outcome = try BackupCleanupExecutor(store: store, trash: UnsupportedTrash()).execute(preview, report: result.report, root: root, approved: true)
        #expect(outcome.state == .failed && outcome.entries.map(\.state) == [.trashUnsupported])
        #expect(AuditFixture.exists(root.appendingPathComponent("이전백업/x.jpg")) && outcome.space.logicalBytesTrashed == 0)
    }

    @Test("검사 뒤 바뀐 파일·남길 사본이 바뀐 파일은 건너뛴다")
    func changedFileOrKeeperIsSkipped() throws {
        let base = AuditFixture.temp("changed"); defer { try? FileManager.default.removeItem(at: base) }
        let root = AuditFixture.unmanagedFolder(base)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root)
        let executor = BackupCleanupExecutor(store: store, trash: FolderTrash(folder: base.appendingPathComponent("trash")))

        let changed = BackupCleanupPlanner.preview(selectedPaths: ["이전백업/x.jpg"], report: result.report, root: root)
        AuditFixture.bump(root.appendingPathComponent("이전백업/x.jpg"), "kindergarten photo")
        let o1 = try executor.execute(changed, report: result.report, root: root, approved: true)
        #expect(o1.entries.map(\.state) == [.skipped] && o1.entries[0].reason?.contains("바뀌") == true)
        #expect(AuditFixture.exists(root.appendingPathComponent("이전백업/x.jpg")))

        let fresh = AuditFixture.audit(root)  // 바뀐 mtime으로 다시 검사
        let keeperCase = BackupCleanupPlanner.preview(selectedPaths: ["이전백업/2025/x.jpg"], report: fresh.report, root: root)
        #expect(keeperCase.candidates.first?.keeperPaths.count == 2)
        AuditFixture.bump(root.appendingPathComponent("어린이집/x.jpg"), "kindergarten photo EDITED")
        AuditFixture.bump(root.appendingPathComponent("이전백업/x.jpg"), "kindergarten photo")  // 내용 같지만 지문이 바뀜
        let o2 = try executor.execute(keeperCase, report: fresh.report, root: root, approved: true)
        #expect(o2.entries.map(\.state) == [.skipped] && o2.entries[0].reason?.contains("남길 사본") == true)
        #expect(AuditFixture.exists(root.appendingPathComponent("이전백업/2025/x.jpg")))
    }

    @Test("중단(2번째 휴지통 이동 직후) → 복구가 항목별로 원래 자리를 보고 마무리, 매니페스트 정리 기록 보강")
    func interruptedCleanupRecovers() throws {
        let base = AuditFixture.temp("crash"); defer { try? FileManager.default.removeItem(at: base) }
        let dupes = ["Files/dupe1.jpg", "Files/dupe2.jpg", "Inbox/dupe3.jpg"]
        let (root, _) = try AuditFixture.managedBackup(base, untracked: dupes)
        let store = try BackupStore.inMemory()
        let result = AuditFixture.audit(root, store: store)
        let preview = BackupCleanupPlanner.preview(selectedPaths: dupes, report: result.report, root: root)
        #expect(preview.executableCount == 3)
        let counter = FaultCounter()
        var executor = BackupCleanupExecutor(store: store, trash: FolderTrash(folder: base.appendingPathComponent("trash")))
        executor.faults = BackupFaults { point in
            if point == .afterTrash, counter.next() == 2 { throw BackupSimulatedCrash() }
        }
        #expect(throws: BackupSimulatedCrash.self) { try executor.execute(preview, report: result.report, root: root, approved: true) }
        let pending = BackupCleanupJournalStore.pending(root: root, store: store)
        #expect(pending.count == 1 && pending[0].completedAt == nil)
        #expect(try BackupManifestStore.load(root: root)?.manifest.cleanups.isEmpty == true)
        // 복구 전에는 새 정리를 시작하지 않는다(같은 파일을 두 기록이 주장하지 않게)
        let retry = BackupCleanupExecutor(store: store, trash: FolderTrash(folder: base.appendingPathComponent("trash")))
        #expect(throws: BackupCleanupError.recoveryRequired) {
            let again = AuditFixture.audit(root)
            let survivorPreview = BackupCleanupPlanner.preview(selectedPaths: dupes, report: again.report, root: root)
            _ = try retry.execute(survivorPreview, report: again.report, root: root, approved: true)
        }

        let recovered = try BackupCleanupRecovery.recover(root: root, store: store)
        let journal = try #require(recovered.first)
        #expect(recovered.count == 1 && journal.result == "recovered" && journal.completedAt != nil)
        let states = Dictionary(uniqueKeysWithValues: journal.selectedEntries.map { ($0.relativePath, $0.state) })
        let trashedPaths = states.filter { $0.value == .trashed }.map(\.key).sorted()
        #expect(trashedPaths.count == 2 && states.values.filter { $0 == .interrupted }.count == 1)
        let survivor = try #require(states.first { $0.value == .interrupted }?.key)
        #expect(AuditFixture.exists(root.appendingPathComponent(survivor)))
        let record = try #require(try BackupManifestStore.load(root: root)?.manifest.cleanups.last)
        #expect(record.operationID == journal.operationID && record.untrackedPaths.sorted() == trashedPaths)
        #expect(BackupCleanupJournalStore.pending(root: root, store: store).isEmpty)
        #expect(try store.cleanupRows().first?.string("state") == "recovered")
        #expect(try BackupCleanupRecovery.recover(root: root, store: store).isEmpty)  // 다시 불러도 할 일 없음
    }
}
