import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2_B3 — 모음(앱 연결): 범위 선택, 컨트롤러로 만들기·이름·계획·보관(실제 임시 파일), Finder 대상 없음 처리.
// 메모리 DB·임시 폴더만 쓴다. Finder 창을 여는 경로(폴더·파일 대상)는 Core의 순수 함수 테스트로 확인한다.

@MainActor
private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@Suite("트레이 범위 선택 (v0.1.2_B3)")
struct TraySelectionTests {
    @Test("Shift-클릭 범위 — 위·아래 어느 방향이든 기준~대상 포함, 범위 밖은 잘라낸다")
    func range() {
        let ids = Array(0..<10)
        #expect(TraySelection.range(ids: ids, from: 2, to: 5) == [2, 3, 4, 5])
        #expect(TraySelection.range(ids: ids, from: 7, to: 4) == [4, 5, 6, 7])
        #expect(TraySelection.range(ids: ids, from: 8, to: 40) == [8, 9])
        #expect(TraySelection.range(ids: [Int](), from: 0, to: 3).isEmpty)
        #expect(TraySelection.range(ids: Array(0..<3_000), from: 0, to: 2_999).count == 3_000)
    }
}

@MainActor
@Suite("모음 — 컨트롤러 흐름 (v0.1.2_B3)", .serialized)
struct CollectionControllerTests {
    private func makeFiles() throws -> (SmartArchiveController, URL, [String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b3-collection-\(UUID().uuidString)", isDirectory: true)
        let archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        let archive = SmartArchiveController(databaseURL: nil)
        archive.archiveRoot = archiveRoot
        let store = try #require(archive.store)
        var ids: [String] = []
        for (i, day) in ["2026-09-04", "2026-10-15", "2026-11-02"].enumerated() {
            let url = root.appendingPathComponent("tray/\(day)/IMG_00\(i + 1).jpg")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("photo-\(i)".utf8).write(to: url)
            try store.syncInbox([ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: 7,
                                                  addedAt: Date(), origin: nil, isDirectory: false)],
                                root: ArchivePaths.directory(root.appendingPathComponent("tray")))
            ids.append(try #require(try store.file(atPath: ArchivePaths.canonical(url))).id)
        }
        return (archive, root, ids)
    }

    @Test("선택한 파일로 모음 만들기 → 목록·파일별 이름 반영, 같은 이름은 문구로 거부, 이름 바꾸기는 ID 유지")
    func createAndRename() async throws {
        let (archive, root, ids) = try makeFiles(); defer { try? FileManager.default.removeItem(at: root) }
        guard case .success(let created) = archive.createCollection(name: "주말 소풍", fileIDs: ids) else { Issue.record("생성 실패"); return }
        archive.refreshNow()
        #expect(await waitUntil { archive.collections.first?.count == 3 })
        #expect(archive.collectionNamesByFile[ids[0]] == ["주말 소풍"])
        guard case .failure(let error) = archive.createCollection(name: "주말 소풍", fileIDs: []) else { Issue.record("중복 허용됨"); return }
        #expect(error == .duplicateName("주말 소풍"))
        #expect(archive.renameCollection(created.id, to: "   ") == ArchiveCollectionError.emptyName.description)
        #expect(archive.renameCollection(created.id, to: "가족사진") == nil)
        #expect(archive.collection(id: created.id)?.name == "가족사진")
    }

    @Test("계획 → 승인 → 모음 폴더 하나에 3개(월이 달라도), 보관 폴더가 정해지고 이름을 바꿔도 같은 폴더")
    func planAndArchive() async throws {
        let (archive, root, ids) = try makeFiles(); defer { try? FileManager.default.removeItem(at: root) }
        guard case .success(let created) = archive.createCollection(name: "주말 소풍", fileIDs: ids) else { return }
        let store = try #require(archive.store)
        let members = try store.members(of: created.id)
        var plan: ArchiveCollectionPlan?
        archive.planCollection(created, members: members, options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        let ready = try #require(plan)
        #expect(ready.moving.count == 3 && ready.expectedFolders == ["주말 소풍"])
        // 승인 전에는 파일이 그대로다
        #expect(try store.members(of: created.id).allSatisfy { $0.lifecycle.isInInbox })

        archive.archiveCollection(created, plan: ready)
        #expect(await waitUntil { archive.lastBatch?.collectionID == created.id && !archive.isWorking })
        #expect(archive.lastBatch?.moved == 3 && archive.lastBatch?.failures.isEmpty == true)
        let folder = archive.archiveRoot.appendingPathComponent("주말 소풍").path
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder)) == ["IMG_001.jpg", "IMG_002.jpg", "IMG_003.jpg"])
        #expect(archive.collection(id: created.id)?.archiveFolder == "주말 소풍")

        _ = archive.renameCollection(created.id, to: "어린이집 2026")
        let renamed = try #require(archive.collection(id: created.id))
        var again: ArchiveCollectionPlan?
        archive.planCollection(renamed, members: try store.members(of: created.id), options: .init()) { again = $0 }
        #expect(await waitUntil { again != nil })
        #expect(again?.folder == "주말 소풍" && again?.folderDiffersFromName == true)
        #expect(again?.keptCount == 3 && again?.moving.isEmpty == true)   // 이미 이 모음 폴더 — 다시 옮기지 않음
    }

    @Test("Finder — 보관 전 모음·보관 위치 없음은 다른 폴더를 열지 않고 문구만")
    func finderWithoutTarget() throws {
        let (archive, root, ids) = try makeFiles(); defer { try? FileManager.default.removeItem(at: root) }
        guard case .success(let created) = archive.createCollection(name: "모음", fileIDs: ids) else { return }
        let members = try #require(archive.store).members(of: created.id)
        archive.openCollectionFolder(created, members: members)
        #expect(archive.lastError == ArchiveFinderTarget.notArchived.message)
        archive.archiveRoot = root.appendingPathComponent("없는 폴더")
        archive.openArchiveRoot()
        #expect(archive.lastError?.contains("다시 지정") == true)
    }
}
