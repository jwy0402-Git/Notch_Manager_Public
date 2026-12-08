import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2_B3 동일 빌드 수리 — 앱 연결: 컨트롤러로 재분류 계획 → 승인 → 실제 폴더 이동 → 되돌리기, 삭제 보호,
// 앱 번들의 릴리스 노트(Version·Build 일치). 메모리 DB·임시 폴더만 쓴다(사용자 데이터·UserDefaults.standard 없음).

@MainActor
private func waitUntil(_ timeout: TimeInterval = 8, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@MainActor
@Suite("재분류 — 컨트롤러 흐름 (v0.1.2_B3 수리)", .serialized)
struct ReclassifyControllerTests {
    /// 수신함 파일 2개를 모음 A로 보관(물리 모음 A)한 상태.
    private func stored() async throws -> (SmartArchiveController, URL, ArchiveCollection, [String]) {
        let root = URL(fileURLWithPath: ArchivePaths.directory(FileManager.default.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("b3r-reclassify-\(UUID().uuidString)", isDirectory: true)
        let archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        let archive = SmartArchiveController(databaseURL: nil)
        archive.archiveRoot = archiveRoot
        let store = try #require(archive.store)
        var ids: [String] = []
        for (i, day) in ["2026-09-04", "2026-11-02"].enumerated() {
            let url = root.appendingPathComponent("tray/\(day)/IMG_00\(i + 1).jpg")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("photo-\(i)".utf8).write(to: url)
            try store.syncInbox(try store.inboxFiles().map { ArchiveInboxFile(path: $0.currentPath!, name: $0.fileName, size: 7, addedAt: Date(), origin: nil, isDirectory: false) }
                                + [ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: 7, addedAt: Date(), origin: nil, isDirectory: false)],
                                root: ArchivePaths.directory(root.appendingPathComponent("tray")))
            ids.append(try #require(try store.file(atPath: ArchivePaths.canonical(url))).id)
        }
        guard case .success(let a) = archive.createCollection(name: "사진 2026", fileIDs: ids) else { throw CancellationError() }
        var plan: ArchiveCollectionPlan?
        archive.planCollection(a, members: try store.members(of: a.id), options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        archive.archiveCollection(a, plan: try #require(plan))
        #expect(await waitUntil { archive.lastBatch?.collectionID == a.id && !archive.isWorking })
        #expect(try store.storedFileIDs(in: a.id) == Set(ids))
        return (archive, root, try #require(archive.collection(id: a.id)), ids)
    }

    @Test("새 모음으로 이동: 계획(Dry Run)은 파일을 바꾸지 않고, 승인하면 실제 폴더·소속·물리 모음이 바뀌며 되돌리기로 복귀")
    func moveToNewCollectionAndUndo() async throws {
        let (archive, root, a, ids) = try await stored(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try #require(archive.store)
        var plan: ArchiveReclassifyPlan?
        archive.planReclassification(mode: .move(sources: [a.id]), targetID: nil, newName: "주말 여행", fileIDs: ids, options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        let ready = try #require(plan)
        #expect(ready.canExecute && ready.moving.count == 2 && ready.expectedFolders == ["주말 여행"])
        #expect(try store.collections().count == 1)   // 계획만으로 모음이 생기지 않음
        var result: ArchiveReclassifyResult?
        archive.executeReclassification(ready) { outcome, _ in result = outcome }
        #expect(await waitUntil { result != nil && !archive.isWorking })
        let target = try #require(result?.targetCollectionID)
        let folder = archive.archiveRoot.appendingPathComponent("주말 여행").path
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder)) == ["IMG_001.jpg", "IMG_002.jpg"])
        #expect(try store.storedFileIDs(in: target) == Set(ids) && (try store.members(of: a.id)).isEmpty)
        #expect(archive.lastBatch?.collectionID == target && archive.lastBatch?.moved == 2)

        archive.undoLastBatch()
        #expect(await waitUntil { archive.lastBatch?.undone == true && !archive.isWorking })
        #expect(try store.storedFileIDs(in: a.id) == Set(ids))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: archive.archiveRoot.appendingPathComponent("사진 2026").path)) == ["IMG_001.jpg", "IMG_002.jpg"])
    }

    @Test("이름 바꾸기(실제 폴더 포함)와 삭제 보호 — 보관된 파일이 있는 모음은 지우지 않고, 옮긴 뒤 빈 모음은 지울 수 있다")
    func renameAndDeleteGuard() async throws {
        let (archive, root, a, ids) = try await stored(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(archive.deleteCollection(a.id)?.contains("실제로 보관된 파일이 2개") == true)
        var plan: ArchiveReclassifyPlan?
        archive.planReclassification(mode: .rename(newName: "주말 소풍"), targetID: a.id, newName: nil, fileIDs: ids, options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        var done = false
        archive.executeReclassification(try #require(plan)) { _, _ in done = true }
        #expect(await waitUntil { done && !archive.isWorking })
        #expect(archive.collection(id: a.id)?.name == "주말 소풍" && archive.collection(id: a.id)?.archiveFolder == "주말 소풍")
        #expect(FileManager.default.fileExists(atPath: archive.archiveRoot.appendingPathComponent("주말 소풍/IMG_001.jpg").path))
        guard case .success(let empty) = archive.createCollection(name: "빈 모음", fileIDs: []) else { return }
        #expect(archive.deleteCollection(empty.id) == nil)
    }

    @Test("이동 기록 — 보관·이동이 작업 단위로 보이고, 마지막 묶음이 되돌리기 대상")
    func moveHistory() async throws {
        let (archive, root, _, _) = try await stored(); defer { try? FileManager.default.removeItem(at: root) }
        var rows: [ArchiveMoveHistoryRow] = []
        var undoable: String?
        archive.loadMoveHistory { rows = $0; undoable = $1 }
        #expect(await waitUntil { !rows.isEmpty })
        #expect(rows.count == 2 && rows.allSatisfy { $0.operation.state == .committed && $0.operation.change?.after.primaryCollectionID != nil })
        #expect(undoable == rows.first?.operation.batchID)
    }
}

@Suite("릴리스 노트 — 앱 번들")
struct ReleaseNotesBundleTests {
    @Test("번들의 RELEASES.md에 이 앱의 Version·Build와 정확히 같은 항목이 있고, 상태와 변경 항목이 비어 있지 않다")
    func bundleMatchesVersion() throws {
        let loaded = ReleaseNotesSource.load()
        #expect(loaded.error == nil)
        let build = try #require(Int(ReleaseNotesSource.bundleBuild))
        let entry = try #require(ReleaseNotesParser.entry(in: loaded.entries, version: ReleaseNotesSource.bundleVersion, build: build))
        #expect(entry.identity == "v\(ReleaseNotesSource.bundleVersion)_B\(build)")
        #expect(!entry.status.isEmpty)
        #expect(!(entry.added + entry.improved + entry.fixed).isEmpty)
    }

    @Test("재분류 요청 제목")
    func requestTitles() {
        #expect(ReclassifyRequest(kind: .move, sources: ["A"], fileIDs: nil).title == "전체 파일을 다른 모음으로 이동")
        #expect(ReclassifyRequest(kind: .move, sources: ["A"], fileIDs: ["f"]).title == "다른 모음으로 이동")
        #expect(ReclassifyRequest(kind: .rename(collectionID: "A", newName: "B"), sources: ["A"], fileIDs: nil).title.contains("실제 보관 폴더"))
    }
}
