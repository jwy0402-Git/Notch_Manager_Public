import AppKit
import Foundation
import Testing
@testable import Notch_Management

// "이미 있는 파일"(완전 중복) 처리 — 실제 순서: 모음에 보관 → 이름만 다른 같은 사진을 다시 받음 → 중복 제안 → 숨기기·휴지통·둘 다 보관.
// 메모리 DB·임시 폴더·격리 UserDefaults만 쓴다. 휴지통은 임시 폴더로 바꾼다(사용자 휴지통 사용 안 함).

@MainActor
private func waitUntil(_ timeout: TimeInterval = 15, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@MainActor
private final class DupHarness {
    let root: URL
    let suite = "dup-resolve-\(UUID().uuidString)"
    let tray: FileTrayStore
    let bridge: NotchBridgeController
    let archive: SmartArchiveController
    var trashed: [URL] = []
    var collection: ArchiveCollection!
    var archivedID = ""

    init() {
        root = URL(fileURLWithPath: ArchivePaths.directory(FileManager.default.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("dup-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: suite)!
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("tray"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Trash"), withIntermediateDirectories: true)
        tray = FileTrayStore(saveFolder: root.appendingPathComponent("tray"), defaults: defaults)
        bridge = NotchBridgeController(defaults: defaults, destinationRoot: root.appendingPathComponent("tray"))
        archive = SmartArchiveController(databaseURL: nil)
        archive.archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        let trashDir = root.appendingPathComponent("Trash")
        tray.trash = { [unowned self] url in
            let dest = trashDir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            self.trashed.append(url)
        }
    }

    func receive(_ name: String, _ text: String, day: String) -> URL {
        let url = root.appendingPathComponent("tray/\(day)/\(name)")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    func cleanup() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    /// 사진 하나를 "주말 여행"에 보관한 뒤, 같은 바이트를 다른 이름으로 다시 받는다 → 중복 제안이 생길 때까지.
    func setUp() async throws -> (copy: URL, item: ArchiveProposalItem) {
        _ = receive("img_20260824_135947_001.jpg", "same-photo-bytes", day: "2026-11-03")
        tray.scan()
        archive.attach(tray: tray, bridge: bridge, legacyHistoryURL: nil)
        let store = try #require(archive.store)
        #expect(await waitUntil { (try? store.files(where: "sha256 IS NOT NULL").count) == 1 })
        archivedID = try #require(try store.files(where: "sha256 IS NOT NULL").first?.id)
        guard case .success(let c) = archive.createCollection(name: "주말 여행", fileIDs: [archivedID]) else { throw CancellationError() }
        collection = c
        var plan: ArchiveCollectionPlan?
        archive.planCollection(c, members: try store.members(of: c.id), options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        archive.archiveCollection(c, plan: try #require(plan))
        #expect(await waitUntil { (try? store.file(id: self.archivedID))??.lifecycle == .archived && !self.archive.isWorking })
        let copy = receive("img_20260828_185942_001.jpg", "same-photo-bytes", day: "2026-11-04")
        tray.scan()
        #expect(await waitUntil { self.archive.proposals.contains { $0.kind == .duplicate } })
        let dup = try #require(archive.proposals.first { $0.kind == .duplicate })
        let item = try #require(dup.items.first)
        #expect(item.duplicateOfID == archivedID)
        #expect(dup.evidence.contains { $0.contains("이름이 달라도") })
        return (copy, item)
    }
}

@MainActor
@Suite("이미 있는 파일 처리 — 숨기기·휴지통·둘 다 보관 (v0.1.2 Build 4)", .serialized)
struct DuplicateResolutionAppTests {
    @Test("숨기기: 수신함 목록에서만 빠지고 파일은 그대로")
    func hideKeepsFile() async throws {
        let h = DupHarness(); defer { h.cleanup() }
        let (copy, item) = try await h.setUp()
        var outcome: SmartArchiveDuplicateOutcome?
        h.archive.resolveDuplicates([item], choice: .hide) { outcome = $0 }
        #expect(await waitUntil { outcome != nil })
        #expect(outcome?.done == 1 && outcome?.skipped.isEmpty == true)
        #expect(await waitUntil { h.archive.hiddenInboxPaths.contains(ArchivePaths.canonical(copy)) })
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(h.trashed.isEmpty)
    }

    @Test("휴지통: 지금 내용이 보관본과 같으면 수신함 사본만 휴지통으로(기록은 삭제됨), 보관본은 그대로")
    func trashMovesOnlyCopy() async throws {
        let h = DupHarness(); defer { h.cleanup() }
        let (copy, item) = try await h.setUp()
        var outcome: SmartArchiveDuplicateOutcome?
        h.archive.resolveDuplicates([item], choice: .trash) { outcome = $0 }
        #expect(await waitUntil { outcome != nil })
        #expect(outcome?.done == 1, "\(outcome?.message ?? "-")")
        #expect(h.trashed.map(ArchivePaths.canonical) == [ArchivePaths.canonical(copy)])
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let store = try #require(h.archive.store)
        #expect(await waitUntil { (try? store.file(id: item.fileID))??.lifecycle == .removed })
        let kept = try #require(try store.file(id: h.archivedID))
        let keptPath = try #require(kept.currentPath)
        #expect(kept.lifecycle == .archived && FileManager.default.fileExists(atPath: keptPath))
    }

    @Test("휴지통 거부: 제안 뒤 사본 내용이 바뀌면 건너뛰고 이유를 알린다(지우지 않음)")
    func trashRefusesChangedCopy() async throws {
        let h = DupHarness(); defer { h.cleanup() }
        let (copy, item) = try await h.setUp()
        try Data("edited-afterwards".utf8).write(to: copy)
        var outcome: SmartArchiveDuplicateOutcome?
        h.archive.resolveDuplicates([item], choice: .trash) { outcome = $0 }
        #expect(await waitUntil { outcome != nil })
        #expect(outcome?.done == 0)
        #expect(outcome?.skipped.contains { $0.contains("지금 내용이 짝 파일과 다름") } == true)
        #expect(FileManager.default.fileExists(atPath: copy.path) && h.trashed.isEmpty)
    }

    @Test("둘 다 보관: 보관본과 같은 모음 폴더에 새 이름으로, 같은 모음 소속·물리 모음, 두 사본 보존 고정")
    func keepBothNextToTwin() async throws {
        let h = DupHarness(); defer { h.cleanup() }
        let (_, item) = try await h.setUp()
        let store = try #require(h.archive.store)
        let twinFolder = try #require(try store.file(id: h.archivedID)?.currentPath).deletingLastPathComponentString
        var outcome: SmartArchiveDuplicateOutcome?
        h.archive.resolveDuplicates([item], choice: .keepBoth) { outcome = $0 }
        #expect(await waitUntil { outcome != nil })
        #expect(outcome?.done == 1, "\(outcome?.message ?? "-")")
        let moved = try #require(try store.file(id: item.fileID))
        #expect(moved.lifecycle == .archived)
        let movedPath = try #require(moved.currentPath)
        #expect(movedPath.deletingLastPathComponentString == twinFolder)
        #expect(movedPath != (try store.file(id: h.archivedID))?.currentPath)   // 이름이 겹치면 새 이름
        let primary = try store.primaryCollectionID(of: item.fileID)
        #expect(primary == h.collection.id)
        #expect(try store.members(of: h.collection.id).map(\.id).contains(item.fileID))
        #expect(try store.keepPinnedIDs().isSuperset(of: [item.fileID, h.archivedID]))
    }

    @Test("이동 승인에는 중복이 섞이지 않는다(카드 처리로만)")
    func approveSkipsDuplicates() async throws {
        let h = DupHarness(); defer { h.cleanup() }
        let (copy, item) = try await h.setUp()
        h.archive.approve([item])
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        let record = try h.archive.store?.file(id: item.fileID)
        #expect(record?.lifecycle.isInInbox == true)
    }
}

private extension String {
    var deletingLastPathComponentString: String { (self as NSString).deletingLastPathComponent }
}
