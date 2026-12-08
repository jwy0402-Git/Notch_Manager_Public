import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2_B3 동일 빌드 수리 2차 — 앱 연결: 수신함 숨김(파일 보존) · 받기→분류→보관 후 Auto-Review 자동 실행(완전 동일 격리)
// · 보관함 복원/최종 삭제 · 파일 없는 소속 정리. 메모리 DB·임시 폴더만 쓴다(UserDefaults.standard·사용자 휴지통 없음).

private struct R2Harness {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let tray: FileTrayStore
    let bridge: NotchBridgeController
    let archive: SmartArchiveController
    var archiveRoot: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    @MainActor
    init() {
        root = URL(fileURLWithPath: ArchivePaths.directory(FileManager.default.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("b3r2-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("tray"), withIntermediateDirectories: true)
        suite = "b3r2-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        tray = FileTrayStore(saveFolder: root.appendingPathComponent("tray"), defaults: defaults)
        bridge = NotchBridgeController(defaults: defaults, destinationRoot: root.appendingPathComponent("tray"))
        archive = SmartArchiveController(databaseURL: nil)
        try? FileManager.default.createDirectory(at: archiveRoot, withIntermediateDirectories: true)
        archive.archiveRoot = archiveRoot
        tray.trash = { _ in throw CocoaError(.featureUnsupported) }   // 이 테스트들은 실제 삭제를 하지 않는다
    }

    @discardableResult
    func receive(_ name: String, contents: String, day: String = "2026-11-03") -> URL {
        let url = root.appendingPathComponent("tray/\(day)/\(name)")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(contents.utf8).write(to: url)
        return url
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@MainActor
@Suite("수신함 · 3단계 보관 · Auto-Review (v0.1.2_B3 수리 2차)", .serialized)
struct B3R2ControllerTests {
    @Test("숨기기: 수신함 기본 목록에서 빠지지만 파일·소속은 그대로, 다시 표시하면 돌아온다")
    func hideKeepsFile() async throws {
        let h = R2Harness(); defer { h.cleanup() }
        let url = h.receive("a.jpg", contents: "photo-a")
        h.tray.scan()
        h.archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { h.archive.recordsByPath.count == 1 })
        let id = try #require(h.archive.recordsByPath.values.first?.id)
        guard case .success(let c) = h.archive.createCollection(name: "주말 여행", fileIDs: [id]) else { throw CancellationError() }
        h.archive.setInboxHidden([url], hidden: true)
        #expect(await waitUntil { h.archive.hiddenInboxPaths.contains(ArchivePaths.canonical(url)) })
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(h.tray.items.count == 1)
        #expect(try h.archive.store?.members(of: c.id).map(\.id) == [id])
        h.archive.setInboxHidden([url], hidden: false)
        #expect(await waitUntil { h.archive.hiddenInboxPaths.isEmpty })
    }

    @Test("받기 → 분류 → 보관: 보관하면 수신함에서 빠지고, 완료 후 Auto-Review가 자동으로 완전 동일 파일을 격리, 보관함에서 복원·최종 삭제")
    func workflowThenAutoReview() async throws {
        let h = R2Harness(); defer { h.cleanup() }
        h.receive("IMG_1.jpg", contents: "same-bytes", day: "2026-11-03")
        h.receive("IMG_1.jpg", contents: "same-bytes", day: "2026-11-04")   // 같은 파일을 다시 받음
        h.receive("IMG_2.jpg", contents: "other-bytes", day: "2026-11-03")
        h.tray.scan()
        h.archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { h.archive.recordsByPath.count == 3 })
        let store = try #require(h.archive.store)
        // 분석(해시)이 끝나야 대표본 판정이 가능 — 분석 대기
        #expect(await waitUntil { (try? store.files(where: "sha256 IS NOT NULL").count) == 3 })
        let ids = h.archive.recordsByPath.values.map(\.id)
        guard case .success(let c) = h.archive.createCollection(name: "가을 산책", fileIDs: ids) else { throw CancellationError() }
        var plan: ArchiveCollectionPlan?
        h.archive.planCollection(c, members: try store.members(of: c.id), options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        #expect(plan?.moving.count == 3)
        h.archive.archiveCollection(c, plan: try #require(plan))
        #expect(await waitUntil { h.archive.lastBatch?.collectionID == c.id && !h.archive.isWorking })
        #expect(h.archive.lastBatch?.moved == 3)
        #expect(await waitUntil { h.tray.items.isEmpty })     // 보관 완료 → 수신함 기본 목록에서 빠짐
        // Auto-Review: 보관 완료 후 자동 — 완전 동일 1개 격리
        #expect(await waitUntil(20) { h.archive.reviews[c.id]?.state == .suggestionsReady })
        let summary = try #require(h.archive.reviews[c.id]?.summary)
        #expect(summary.exactGroups == 1 && summary.exactQuarantined == 1)
        #expect(await waitUntil { h.archive.quarantineTotals.files == 1 })
        let entry = try #require(try store.quarantineEntries().first)
        #expect(FileManager.default.fileExists(atPath: entry.quarantinePath))
        #expect(entry.quarantinePath.contains(ArchiveQuarantine.folderName))
        // 복원
        var restored = 0
        h.archive.restoreQuarantined([entry.fileID]) { n, _ in restored = n }
        #expect(await waitUntil { restored == 1 })
        #expect(try store.file(id: entry.fileID)?.lifecycle == .archived)
        // 다시 분석(사용자 시작) → 다시 격리 → 최종 삭제(대표본 재확인)
        h.archive.queueAutoReview(c.id, trigger: "manual")
        #expect(await waitUntil(20) { (try? store.quarantineEntries().count) == 1 && h.archive.reviews[c.id]?.state == .suggestionsReady })
        let again = try #require(try store.quarantineEntries().first)
        var purged: ArchivePurgeResult?
        h.archive.purgeQuarantined([again.fileID]) { purged = $0 }
        #expect(await waitUntil { purged != nil })
        #expect(purged?.deleted == [again.fileID])
        #expect(!FileManager.default.fileExists(atPath: again.quarantinePath))
        // 빈 보관함 하위 폴더는 rmdir로 정리(GUI QA 수리)
        #expect(!FileManager.default.fileExists(atPath: (again.quarantinePath as NSString).deletingLastPathComponent))
        let keeper = try #require(again.representativeID)
        #expect(FileManager.default.fileExists(atPath: try #require(try store.file(id: keeper)?.currentPath)))
    }

    @Test("자동 실행은 보관 완료에만 — 설정을 끄면 보관 후 자동으로 시작하지 않고, 사용자가 시작하면 실행")
    func autoReviewSetting() async throws {
        let h = R2Harness(); defer { h.cleanup() }
        h.receive("a.jpg", contents: "x")
        h.tray.scan()
        h.archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { h.archive.recordsByPath.count == 1 })
        h.archive.setAutoReviewEnabled(false)
        guard case .success(let c) = h.archive.createCollection(name: "가족", fileIDs: Array(h.archive.recordsByPath.values.map(\.id))) else { throw CancellationError() }
        h.archive.queueAutoReview(c.id, trigger: "archive")
        try? await Task.sleep(nanoseconds: 300_000_000)
        #expect(h.archive.reviews[c.id] == nil)
        h.archive.queueAutoReview(c.id, trigger: "manual")
        #expect(await waitUntil(15) { h.archive.reviews[c.id]?.state == .suggestionsReady })
    }

    @Test("파일 없는 소속 정리 — 확인한 항목의 소속만 빠지고(저널), 파일 있는 소속은 그대로")
    func missingCleanup() async throws {
        let h = R2Harness(); defer { h.cleanup() }
        let gone = h.receive("gone.jpg", contents: "gone")
        h.receive("kept.jpg", contents: "kept")
        h.tray.scan()
        h.archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { h.archive.recordsByPath.count == 2 })
        let store = try #require(h.archive.store)
        guard case .success(let c) = h.archive.createCollection(name: "가족", fileIDs: Array(h.archive.recordsByPath.values.map(\.id))) else { throw CancellationError() }
        try FileManager.default.removeItem(at: gone)                // 이전 빌드의 영구 삭제를 흉내
        try store.markRemoved(paths: [ArchivePaths.canonical(gone)])
        var missing: [ArchiveMissingMember] = []
        h.archive.loadMissingMembers(c.id) { missing = $0 }
        #expect(await waitUntil { missing.count == 1 })
        var removed = 0
        h.archive.removeMissingMembers(c.id, fileIDs: missing.map(\.fileID)) { n, _ in removed = n }
        #expect(await waitUntil { removed == 1 })
        #expect(try store.members(of: c.id).map(\.fileName) == ["kept.jpg"])
    }

    @Test("수신함 보기 이름과 시트 식별자")
    func labels() {
        #expect(InboxFilter.pending.label == "미정리" && InboxFilter.hidden.label == "숨긴 항목")
        #expect(TraySheet.quarantine(nil).id == "quarantine-all")
        #expect(ArchiveDetailFormat.label(.quarantine).contains("격리"))
        #expect(ArchiveReviewState.notAnalyzed.label == "분석 전")
    }
}
