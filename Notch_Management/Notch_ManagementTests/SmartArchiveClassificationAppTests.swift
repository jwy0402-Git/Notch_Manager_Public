import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.3 B9 — 폴더가 든 모음의 세부 분류를 컨트롤러 경로로 확인한다: 폴더 안 파일 분석(진행·끝) → 추천 → 계획 → 소속만 적용 → 되돌리기.
// 보관 계획은 건드리지 않는다(분류는 보관과 따로). 메모리 DB·임시 폴더만 쓴다.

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
@Suite("세부 분류 — 폴더 안 파일 분석·소속 적용·되돌리기 (v0.1.3 B9)", .serialized)
struct SmartArchiveClassificationAppTests {
    @Test("파일 + 폴더 2개 모음: 분석 전에는 이유를 말하고, 분석하면 폴더 안 파일이 후보가 되며, 소속만 적용하고 되돌린다(파일·보관 계획 그대로)")
    func analyzeApplyUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b9-classify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        let archive = SmartArchiveController(databaseURL: nil)
        archive.archiveRoot = archiveRoot
        let store = try #require(archive.store)
        let day = root.appendingPathComponent("tray/받은 파일/2026-11-21", isDirectory: true)
        func write(_ text: String, _ url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        // 파일 이름의 날짜(yyyyMMdd_HHmmss)는 진짜 추출기가 읽는다(근거: 파일명).
        for i in 0..<6 { try write("a\(i)", day.appendingPathComponent(String(format: "사후조리원/2025090%d_10100%d.jpg", 1 + i % 3, i))) }
        for i in 0..<4 { try write("b\(i)", day.appendingPathComponent(String(format: "신생아/첫 주/2025110%d_09000%d.jpg", 1 + i % 2, i))) }
        try write("single", day.appendingPathComponent("single.jpg"))
        let trayRoot = ArchivePaths.directory(root.appendingPathComponent("tray"))
        let paths = ["사후조리원", "신생아", "single.jpg"].map { ArchivePaths.canonical(day.appendingPathComponent($0)) }
        try store.syncInbox([ArchiveInboxFile(path: paths[0], name: "사후조리원", size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true),
                             ArchiveInboxFile(path: paths[1], name: "신생아", size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true),
                             ArchiveInboxFile(path: paths[2], name: "single.jpg", size: 6, addedAt: Date(), origin: nil, isDirectory: false)], root: trayRoot)
        let ids = try paths.map { try #require(try store.file(atPath: $0)).id }
        guard case .success(let created) = archive.createCollection(name: "가족 앨범", fileIDs: ids) else { Issue.record("생성 실패"); return }

        // 분석 전: 폴더 2개는 아직 읽지 않았다 — 빈 화면 대신 이유.
        var analysis: ArchiveClassificationAnalysis?
        archive.classificationAnalysis(created.id) { loaded, _ in analysis = loaded }
        #expect(await waitUntil { analysis != nil })
        #expect(analysis?.counts.unscannedFolders == 2 && analysis?.counts.nestedFiles == 0)
        #expect(analysis?.emptyReason?.contains("분석") == true)

        // 분석(메인 스레드 밖) — 진행 상태가 생겼다가 끝나면 사라진다.
        var report: ArchiveNestedAnalysisReport?
        archive.analyzeFolders(created.id, scope: .changed) { finished, _ in report = finished }
        #expect(archive.classificationProgress?.collectionID == created.id)
        #expect(await waitUntil { report != nil && archive.classificationProgress == nil })
        #expect(report?.folders == 2 && report?.added == 10 && report?.cancelled == false)

        analysis = nil
        archive.classificationAnalysis(created.id) { loaded, _ in analysis = loaded }
        #expect(await waitUntil { analysis != nil })
        let ready = try #require(analysis)
        #expect(ready.counts.topLevelItems == 3 && ready.counts.rootFolders == 2 && ready.counts.nestedFiles == 10 && ready.counts.eligible == 11)
        let byFolder = try #require(ready.suggestions.first { $0.method == .folder })
        #expect(byFolder.groups.map(\.name).sorted() == ["사후조리원", "신생아/첫 주"])
        #expect(ready.items.values.filter(\.isNested).allSatisfy { $0.captureDate != nil && $0.dateEvidence == "파일명에서 추출" })

        // 보관 계획(옮길 것이 있든 없든)은 분류와 무관하다 — 분류 전후로 같다.
        var archivePlan: ArchiveCollectionPlan?
        archive.planCollection(created, members: try store.members(of: created.id), options: .init()) { archivePlan = $0 }
        #expect(await waitUntil { archivePlan != nil })
        let movingBefore = archivePlan?.moving.map(\.fileID)

        let drafts = byFolder.groups.map { ArchiveSubgroupDraft(name: $0.name.replacingOccurrences(of: "/", with: " "), fileIDs: $0.fileIDs) }
        var plan: ArchiveClassificationPlan?
        archive.planClassification(created, drafts: drafts, mode: .logical) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        #expect(plan?.canExecute == true && plan?.assigning.count == 10 && plan?.moving.isEmpty == true)

        let listing = FileManager.default.subpaths(atPath: root.path)?.sorted()
        var result: ArchiveClassificationResult?
        archive.applyClassification(created, drafts: drafts, mode: .logical, method: "folder") { result = $0 }
        #expect(await waitUntil { result != nil && !archive.isWorking })
        #expect(result?.nestedAssigned == 10 && result?.moved == 0 && result?.failures.isEmpty == true && result?.verified == true)
        #expect(FileManager.default.subpaths(atPath: root.path)?.sorted() == listing)
        let subs = try store.subgroups(of: created.id)
        #expect(subs.count == 2 && subs.allSatisfy { $0.archiveFolder == nil })

        // 세부 모음을 열면 폴더 안 파일이 지금 경로로 보인다.
        var nested: [ArchiveClassificationItem]?
        let weekSub = try #require(subs.first { $0.displayName == "신생아 첫 주" })
        archive.nestedMembers(of: weekSub.id) { nested = $0 }
        #expect(await waitUntil { nested != nil })
        #expect(nested?.count == 4 && nested?.allSatisfy { $0.path.map { FileManager.default.fileExists(atPath: $0) } == true && $0.sourceGroup == "신생아/첫 주" } == true)

        archivePlan = nil
        archive.planCollection(created, members: try store.members(of: created.id), options: .init()) { archivePlan = $0 }
        #expect(await waitUntil { archivePlan != nil })
        #expect(archivePlan?.moving.map(\.fileID) == movingBefore)

        // 되돌리기.
        var last: ArchiveClassificationApplication?
        analysis = nil
        archive.classificationAnalysis(created.id) { loaded, application in analysis = loaded; last = application }
        #expect(await waitUntil { analysis != nil })
        #expect(analysis?.counts.alreadyClassified == 10 && last?.id == result?.applicationID)
        var undone: ArchiveClassificationUndoResult?
        archive.undoClassification(try #require(last).id) { undone = $0 }
        #expect(await waitUntil { undone != nil && !archive.isWorking })
        #expect(undone?.removedNested == 10 && undone?.removedSubgroups == 2 && undone?.failures.isEmpty == true)
        #expect(try store.subgroups(of: created.id).isEmpty)
        #expect(FileManager.default.subpaths(atPath: root.path)?.sorted() == listing)
    }

    @Test("분석 중단: 진행 중에 멈추면 진행 표시가 사라지고 '중단'으로 보고한다")
    func cancelAnalysis() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("b9-cancel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = SmartArchiveController(databaseURL: nil)
        let store = try #require(archive.store)
        let folder = root.appendingPathComponent("tray/큰 폴더", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<400 { try Data("f\(i)".utf8).write(to: folder.appendingPathComponent("file_\(i).txt")) }
        let path = ArchivePaths.canonical(folder)
        try store.syncInbox([ArchiveInboxFile(path: path, name: "큰 폴더", size: 0, addedAt: Date(), origin: nil, isDirectory: true)],
                            root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let id = try #require(try store.file(atPath: path)).id
        guard case .success(let created) = archive.createCollection(name: "중단", fileIDs: [id]) else { Issue.record("생성 실패"); return }
        var report: ArchiveNestedAnalysisReport?
        archive.analyzeFolders(created.id, scope: .full) { finished, _ in report = finished }
        archive.cancelFolderAnalysis()
        #expect(await waitUntil { report != nil && archive.classificationProgress == nil })
        #expect(report?.cancelled == true)
        // 다시 분석하면 끝까지 읽는다.
        report = nil
        archive.analyzeFolders(created.id, scope: .changed) { finished, _ in report = finished }
        #expect(await waitUntil { report != nil })
        #expect(report?.cancelled == false)
        #expect(try store.nestedEntries(folderID: id).count == 400)
    }
}
