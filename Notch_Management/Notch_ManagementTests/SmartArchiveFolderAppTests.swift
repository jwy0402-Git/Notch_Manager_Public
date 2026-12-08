import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.3 B8 — 모음 안 폴더 항목: 계획(체크 해제 반영) → 보관 → 되돌리기를 컨트롤러 경로로 확인한다(지시서 Scenario 2·6).
// 메모리 DB·임시 폴더만 쓴다.

@MainActor
private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@MainActor
@Suite("모음 안 폴더 — 보관 계획·선택·보관·되돌리기 (v0.1.3 B8)", .serialized)
struct SmartArchiveFolderAppTests {
    @Test("일반 파일 + 폴더 2개: 폴더가 건너뛰지 않고 계획에 들어가며, 체크를 끈 폴더는 남고 고른 것만 통째로 옮겨진다 → 되돌리면 원래 자리")
    func twoFolderArchiveAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b8-folder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        let archive = SmartArchiveController(databaseURL: nil)
        archive.archiveRoot = archiveRoot
        let store = try #require(archive.store)
        let day = root.appendingPathComponent("tray/받은 파일/2026-11-19", isDirectory: true)
        func write(_ text: String, _ url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("a1", day.appendingPathComponent("사후조리원/250902/IMG_001.jpg"))
        try write("a22", day.appendingPathComponent("사후조리원/0909/VIDEO_001.mp4"))
        try write("b1", day.appendingPathComponent("둘째 폴더/x.jpg"))
        try write("photo", day.appendingPathComponent("single.jpg"))
        let trayRoot = ArchivePaths.directory(root.appendingPathComponent("tray"))
        let paths = ["사후조리원", "둘째 폴더", "single.jpg"].map { ArchivePaths.canonical(day.appendingPathComponent($0)) }
        try store.syncInbox([ArchiveInboxFile(path: paths[0], name: "사후조리원", size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true),
                             ArchiveInboxFile(path: paths[1], name: "둘째 폴더", size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true),
                             ArchiveInboxFile(path: paths[2], name: "single.jpg", size: 5, addedAt: Date(), origin: nil, isDirectory: false)], root: trayRoot)
        let ids = try paths.map { try #require(try store.file(atPath: $0)).id }
        guard case .success(let created) = archive.createCollection(name: "주말", fileIDs: ids) else { Issue.record("생성 실패"); return }

        var plan: ArchiveCollectionPlan?
        archive.planCollection(created, members: try store.members(of: created.id), options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        var ready = try #require(plan)
        #expect(ready.moving.count == 3 && ready.movingFolders == 2 && ready.movingNestedFiles == 3 && ready.movingBytes == 2 + 3 + 2 + 5)
        #expect(ready.entries.allSatisfy { $0.status.willMove })
        // 검토 화면에서 둘째 폴더의 체크를 끈다(TrayWorkflowSheet.effectivePlan과 같은 방식).
        ready.entries.removeAll { $0.fileID == ids[1] }
        #expect(ready.moving.count == 2 && ready.movingFolders == 1)

        archive.archiveCollection(created, plan: ready)
        #expect(await waitUntil { archive.lastBatch?.collectionID == created.id && !archive.isWorking })
        #expect(archive.lastBatch?.moved == 2 && archive.lastBatch?.failures.isEmpty == true)
        let folder = archiveRoot.appendingPathComponent("주말").path
        #expect(FileManager.default.fileExists(atPath: folder + "/사후조리원/250902/IMG_001.jpg"))
        #expect(FileManager.default.fileExists(atPath: folder + "/사후조리원/0909/VIDEO_001.mp4"))
        #expect(FileManager.default.fileExists(atPath: folder + "/single.jpg"))
        #expect(FileManager.default.fileExists(atPath: paths[1] + "/x.jpg") && !FileManager.default.fileExists(atPath: paths[0]))
        let moved = try #require(try store.file(id: ids[0]))
        #expect(moved.lifecycle == .archived && moved.currentPath?.hasSuffix("/Archive/주말/사후조리원") == true, "\(moved.lifecycle) \(moved.currentPath ?? "nil")")
        #expect(moved.currentPath.map { FileManager.default.fileExists(atPath: $0 + "/250902/IMG_001.jpg") } == true)
        #expect(try store.file(id: ids[1])?.lifecycle.isInInbox == true)
        #expect(try store.primaryCollectionIDs()[ids[0]] == created.id)
        // 보관된 폴더는 다시 계획하면 "이미 이 모음 폴더에 있음", 남은 폴더는 여전히 옮길 수 있다.
        var again: ArchiveCollectionPlan?
        archive.planCollection(created, members: try store.members(of: created.id), options: .init()) { again = $0 }
        #expect(await waitUntil { again != nil })
        #expect(again?.entries.first { $0.fileID == ids[0] }?.status == .alreadyInFolder && again?.moving.map(\.fileID) == [ids[1]])

        archive.undoLastBatch()
        #expect(await waitUntil { archive.lastBatch?.undone == true && !archive.isWorking })
        #expect(FileManager.default.fileExists(atPath: paths[0] + "/250902/IMG_001.jpg") && FileManager.default.fileExists(atPath: paths[0] + "/0909/VIDEO_001.mp4"))
        #expect(!FileManager.default.fileExists(atPath: folder + "/사후조리원"))
        #expect(try store.file(id: ids[0])?.lifecycle.isInInbox == true)
    }
}
