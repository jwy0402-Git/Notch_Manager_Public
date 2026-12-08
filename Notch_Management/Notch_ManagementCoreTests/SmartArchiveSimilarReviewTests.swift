import Foundation
import Testing

// v0.1.2 Build 4 — 유사 사진 연속 검토 모델(v6): 다중 보존 · 확정/건너뜀/재검토 · 확정은 파일을 옮기지 않음 · 일괄 격리(승인 후)
// · 재분석·재시작에도 선택 유지 · 예전 결정 이어받기 · 대량(1,000 그룹). 임시 폴더와 메모리/임시 DB만 쓴다.

private struct SimilarSandbox {
    let root = URL(fileURLWithPath: ArchivePaths.directory(ArchiveFixtures.tempDir("similar-review")), isDirectory: true)
    let store: ArchiveStore
    let mover: ArchiveMover
    var archivePath: String { ArchivePaths.directory(root.appendingPathComponent("Archive")) }

    init(dbURL: URL? = nil) throws {
        store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
        mover = ArchiveMover(store: store)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// 모음 폴더에 보관된 파일 n개.
    func stored(_ count: Int, in c: ArchiveCollection, prefix: String = "IMG") throws -> [ArchiveFileRecord] {
        let tray = root.appendingPathComponent("tray/\(UUID().uuidString)")
        var out: [ArchiveFileRecord] = []
        for i in 0..<count {
            let url = ArchiveFixtures.write("\(prefix)-\(i)-\(UUID().uuidString)", to: tray.appendingPathComponent("\(prefix)_\(i).jpg"))
            try store.syncInbox(try store.inboxFiles().map { ArchiveFixtures.inbox($0.currentPath!) } + [ArchiveFixtures.inbox(ArchivePaths.canonical(url))],
                                root: ArchivePaths.directory(root.appendingPathComponent("tray")))
            var r = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
            r.sha256 = try ArchiveHashing.sha256(of: url)
            try store.update(r)
            try store.addMembers(collectionID: c.id, fileIDs: [r.id])
            let out1 = mover.archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: root.appendingPathComponent("Archive/\(c.name)").path,
                                                         change: try store.storeChange(fileID: r.id, collectionID: c.id))])
            #expect(out1.first?.error == nil)
            out.append(try #require(try store.file(id: r.id)))
        }
        return out
    }

    func group(_ files: [ArchiveFileRecord], recommended: Int = 0) -> ArchiveSimilarGroup {
        let ids = files.map(\.id)
        return ArchiveSimilarGroup(key: ArchiveSimilarity.key(ids), kind: .similarScene, fileIDs: ids.sorted(), recommendedKeeperID: files[recommended].id,
                                   reasons: ["선명도 평가 우세"])
    }

    func review(_ c: ArchiveCollection) throws -> [ArchiveReviewGroup] { try store.similarReview(collectionID: c.id) }
}

@Suite("유사 사진 연속 검토 모델 (v0.1.2 Build 4)", .serialized)
struct SimilarReviewModelTests {
    @Test("기본: 추천본만 보존 제안, 나머지는 미결정 — 추천본 해제·다른 사진 보존·여러 장 보존·모두 보존")
    func multiKeeperSelection() throws {
        let s = try SimilarSandbox(); defer { s.cleanup() }
        let c = try s.store.createCollection(name: "가을 산책", archiveFolder: "가을 산책")
        let f = try s.stored(4, in: c)
        try s.store.saveSimilarGroups([s.group(f)], collectionID: c.id)
        var g = try #require(try s.review(c).first)
        #expect(g.files.first { $0.fileID == f[0].id }?.selection == .keep)
        #expect(g.files.filter { $0.selection == .undecided }.count == 3)
        // 세 번째 사진도 보존, 두 번째·네 번째는 격리 대상
        try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: f[2].id, .keep)
        try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: f[1].id, .quarantine)
        try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: f[3].id, .quarantine)
        g = try #require(try s.review(c).first)
        #expect(g.keepCount == 2 && g.plannedCount == 2 && g.undecidedCount == 0)
        // 추천본을 격리 대상으로 바꿔도 다른 보존본이 있으면 허용
        try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: f[0].id, .quarantine)
        g = try #require(try s.review(c).first)
        #expect(g.keepCount == 1)
        // 마지막 보존본은 격리 대상으로 바꿀 수 없다
        #expect(throws: ArchiveReviewError.lastKeeper) { try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: f[2].id, .quarantine) }
        // 모두 보존
        try s.store.keepAllInReview(collectionID: c.id, group: g)
        #expect(try s.review(c).first?.keepCount == 4)
    }

    @Test("검토 확정: 미결정은 보존으로 기록, 보존 최소 1장, 파일은 옮기지 않음 · 건너뜀은 아무것도 바꾸지 않음 · 재검토는 선택 복원")
    func confirmSkipReopen() throws {
        let s = try SimilarSandbox(); defer { s.cleanup() }
        let c = try s.store.createCollection(name: "가족", archiveFolder: "가족")
        let a = try s.stored(3, in: c, prefix: "A"), b = try s.stored(2, in: c, prefix: "B")
        try s.store.saveSimilarGroups([s.group(a), s.group(b)], collectionID: c.id)
        let paths = Set(try (a + b).map { try #require(try s.store.file(id: $0.id)?.currentPath) })
        var groups = try s.review(c)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[1].id, .quarantine)
        groups = try s.review(c)
        try s.store.confirmReview(collectionID: c.id, group: groups[0])
        groups = try s.review(c)
        #expect(groups[0].status == .reviewed)
        #expect(groups[0].keepCount == 2 && groups[0].plannedCount == 1 && groups[0].undecidedCount == 0)   // 미결정 a[2] → 보존
        #expect(Set(try (a + b).map { try #require(try s.store.file(id: $0.id)?.currentPath) }) == paths)       // 확정은 이동 없음
        #expect(try s.store.quarantineEntries(states: [.pending, .quarantined]).isEmpty)
        // 건너뜀
        try s.store.skipReview(collectionID: c.id, group: groups[1])
        groups = try s.review(c)
        #expect(groups[1].status == .skipped && groups[1].plannedCount == 0)
        let progress = ArchiveStore.reviewProgress(groups)
        #expect(progress.total == 2 && progress.reviewed == 1 && progress.skipped == 1 && progress.planned == 1 && progress.unreviewed == 0)
        // 재검토 — 상태만 지워지고 선택은 그대로, 다른 그룹은 그대로
        try s.store.reopenReview(collectionID: c.id, groupKey: groups[0].key)
        groups = try s.review(c)
        #expect(groups[0].status == .unreviewed && groups[0].plannedCount == 1 && groups[0].keepCount == 2)
        #expect(groups[1].status == .skipped)
        // 모두 격리 대상이면 확정할 수 없다
        let solo = try s.stored(2, in: c, prefix: "C")
        try s.store.saveSimilarGroups([s.group(a), s.group(b), s.group(solo)], collectionID: c.id)
        groups = try s.review(c)
        try s.store.setSimilarSelection(collectionID: c.id, fileIDs: solo.map(\.id), .quarantine)   // (화면은 막지만 저장 경로를 직접 시험)
        groups = try s.review(c)
        #expect(throws: ArchiveReviewError.noKeeper) { try s.store.confirmReview(collectionID: c.id, group: groups[2]) }
    }

    @Test("일괄 격리: 검토 완료 그룹의 격리 대상만, 대표본은 실제 있는 보존본 · 저널로 이동 · 복원하면 다시 보존")
    func batchApply() throws {
        let s = try SimilarSandbox(); defer { s.cleanup() }
        let c = try s.store.createCollection(name: "주말 여행", archiveFolder: "주말 여행")
        let a = try s.stored(4, in: c, prefix: "A"), b = try s.stored(2, in: c, prefix: "B")
        try s.store.saveSimilarGroups([s.group(a), s.group(b)], collectionID: c.id)
        var groups = try s.review(c)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[1].id, .quarantine)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[3].id, .quarantine)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[1], fileID: b[1].id, .quarantine)   // 확정 안 함 → 적용 대상 아님
        groups = try s.review(c)
        try s.store.confirmReview(collectionID: c.id, group: groups[0])
        let plan = try s.store.similarApplyPlan(collectionID: c.id)
        #expect(plan.items.count == 1 && plan.fileCount == 2)
        #expect(plan.items.first?.keeperID == a[0].id)
        let result = ArchiveSimilarApplyExecutor.apply(plan, collectionID: c.id, root: s.archivePath, store: s.store, mover: s.mover)
        #expect(Set(result.quarantined) == [a[1].id, a[3].id] && result.failed.isEmpty)
        #expect(try s.store.file(id: a[1].id)?.lifecycle == .quarantined)
        #expect(try s.store.file(id: b[1].id)?.lifecycle == .archived)
        groups = try s.review(c)
        #expect(groups[0].quarantinedCount == 2 && groups[0].plannedCount == 0)
        #expect(try s.store.quarantineEntries().allSatisfy { $0.reason == "similar" && $0.representativeID == a[0].id })
        // 복원 → 선택은 보존으로
        _ = s.mover.restore(fileIDs: [a[1].id])
        try s.store.keepAfterRestore(fileIDs: [a[1].id])
        groups = try s.review(c)
        #expect(groups[0].files.first { $0.fileID == a[1].id }?.selection == .keep)
        #expect(groups[0].files.first { $0.fileID == a[1].id }?.status == .restored)
        #expect(try s.store.similarApplyPlan(collectionID: c.id).fileCount == 0)
        // 복원된 사진도 "모음에 있는 사진" — 보존 수에 들고, 다시 격리 대상으로 골라 확정하면 다음 일괄 적용에 들어간다
        #expect(groups[0].keepCount == 3)   // a[0], a[2](확정 시 보존), 복원된 a[1]
        try s.store.reopenReview(collectionID: c.id, groupKey: groups[0].key)
        groups = try s.review(c)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[1].id, .quarantine)
        groups = try s.review(c)
        #expect(groups[0].plannedCount == 1)
        try s.store.confirmReview(collectionID: c.id, group: groups[0])
        let again = try s.store.similarApplyPlan(collectionID: c.id)
        #expect(again.fileCount == 1 && again.items.first?.fileIDs == [a[1].id])
        // 일부 그룹만 다시 읽어도 순번은 전체 목록 기준(GUI QA: 확정 뒤 접힌 줄이 모두 "그룹 1"로 보이던 결함)
        #expect(try s.store.similarReview(collectionID: c.id, keys: [groups[1].key]).first?.ordinal == 1)
        #expect(try s.store.similarReview(collectionID: c.id, keys: [groups[0].key]).first?.ordinal == 0)
        let second = ArchiveSimilarApplyExecutor.apply(again, collectionID: c.id, root: s.archivePath, store: s.store, mover: s.mover)
        #expect(second.quarantined == [a[1].id] && second.failed.isEmpty)
        #expect(try s.store.file(id: a[1].id)?.lifecycle == .quarantined)
    }

    @Test("보존본이 디스크에 없으면 그 그룹은 격리하지 않는다")
    func applyRequiresExistingKeeper() throws {
        let s = try SimilarSandbox(); defer { s.cleanup() }
        let c = try s.store.createCollection(name: "가족", archiveFolder: "가족")
        let a = try s.stored(2, in: c)
        try s.store.saveSimilarGroups([s.group(a)], collectionID: c.id)
        var groups = try s.review(c)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[1].id, .quarantine)
        groups = try s.review(c)
        try s.store.confirmReview(collectionID: c.id, group: groups[0])
        try FileManager.default.removeItem(atPath: try #require(a[0].currentPath))
        let plan = try s.store.similarApplyPlan(collectionID: c.id)
        #expect(plan.items.isEmpty && plan.skipped.count == 1)
    }

    @Test("재분석으로 그룹 구성이 바뀌어도 사진별 선택은 남고, 바뀐 그룹만 다시 확정 대상 · 예전 결정(keepAll) 이어받기")
    func reanalysisAndLegacy() throws {
        let s = try SimilarSandbox(); defer { s.cleanup() }
        let c = try s.store.createCollection(name: "여행", archiveFolder: "여행")
        let a = try s.stored(3, in: c, prefix: "A"), extra = try s.stored(1, in: c, prefix: "X")
        try s.store.saveSimilarGroups([s.group(a)], collectionID: c.id)
        var groups = try s.review(c)
        try s.store.setReviewSelection(collectionID: c.id, group: groups[0], fileID: a[2].id, .quarantine)
        groups = try s.review(c)
        try s.store.confirmReview(collectionID: c.id, group: groups[0])
        // 재분석: 같은 그룹에 사진 1장 추가 → 새 키
        try s.store.saveSimilarGroups([s.group(a + extra)], collectionID: c.id)
        groups = try s.review(c)
        #expect(groups[0].status == .unreviewed)
        #expect(groups[0].files.first { $0.fileID == a[2].id }?.selection == .quarantine)
        #expect(groups[0].files.first { $0.fileID == a[1].id }?.selection == .keep)
        #expect(groups[0].files.first { $0.fileID == extra[0].id }?.selection == .undecided)
        // 예전 화면 결정(keepAll) — 선택이 없는 그룹이면 모두 보존·검토 완료로
        let legacy = try s.stored(2, in: c, prefix: "L")
        let lg = s.group(legacy)
        try s.store.setReviewDecision(collectionID: c.id, groupKey: lg.key, kind: "similarScene", decision: "keepAll", keeperID: legacy[0].id)
        try s.store.saveSimilarGroups([s.group(a + extra), lg], collectionID: c.id)
        groups = try s.review(c)
        let adopted = try #require(groups.first { $0.key == lg.key })
        #expect(adopted.status == .reviewed && adopted.keepCount == 2)
    }

    @Test("재시작: 파일 DB를 다시 열어도 선택·상태·검토 위치가 그대로")
    func restartPersistence() throws {
        let dir = ArchiveFixtures.tempDir("review-db"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("archive.sqlite")
        var keys: [String] = []
        var ids: [String] = []
        do {
            let s = try SimilarSandbox(dbURL: url)
            let c = try s.store.createCollection(name: "가족", archiveFolder: "가족")
            let a = try s.stored(3, in: c)
            ids = a.map(\.id)
            try s.store.saveSimilarGroups([s.group(a)], collectionID: c.id)
            let g = try #require(try s.review(c).first)
            keys = [g.key, c.id]
            try s.store.setReviewSelection(collectionID: c.id, group: g, fileID: a[1].id, .quarantine)
            try s.store.confirmReview(collectionID: c.id, group: try #require(try s.review(c).first))
            try s.store.setReviewAnchor(collectionID: c.id, groupKey: g.key)
        }
        let reopened = try ArchiveStore(database: ArchiveDatabase(url: url))
        let g = try #require(try reopened.similarReview(collectionID: keys[1]).first)
        #expect(g.key == keys[0] && g.status == .reviewed)
        #expect(g.files.first { $0.fileID == ids[1] }?.selection == .quarantine)
        #expect(try reopened.reviewAnchor(collectionID: keys[1]) == keys[0])
    }

    @Test("대량: 1,000개 그룹(3,000장) 목록을 1초 안에 읽고, 진행 수가 맞다")
    func thousandGroups() throws {
        let store = try ArchiveStore.inMemory()
        let c = try store.createCollection(name: "대량", archiveFolder: "대량")
        var groups: [ArchiveSimilarGroup] = []
        try store.db.transaction { db in
            for g in 0..<1000 {
                var ids: [String] = []
                for i in 0..<3 {
                    let id = "f-\(g)-\(i)"
                    ids.append(id)
                    try db.execute("""
                        INSERT INTO file_records (id, file_name, current_path, original_path, last_known_path, size, source, received_at, lifecycle, location_status)
                        VALUES (?,?,?,?,?,1,'received',1,'ARCHIVED','LOCATION_VERIFIED')
                        """, [.text(id), .text("\(id).jpg"), .text("/nonexistent/\(id).jpg"), .text("/x"), .text("/x")])
                }
                groups.append(ArchiveSimilarGroup(key: ArchiveSimilarity.key(ids), kind: .similarScene, fileIDs: ids, recommendedKeeperID: ids[0], reasons: []))
            }
        }
        try store.saveSimilarGroups(groups, collectionID: c.id)
        let start = Date()
        let loaded = try store.similarReview(collectionID: c.id)
        let elapsed = Date().timeIntervalSince(start)
        #expect(loaded.count == 1000)
        #expect(elapsed < 1.0, "loaded in \(elapsed)s")
        try store.confirmReview(collectionID: c.id, group: loaded[0])
        try store.skipReview(collectionID: c.id, group: loaded[1])
        let progress = ArchiveStore.reviewProgress(try store.similarReview(collectionID: c.id))
        #expect(progress.total == 1000 && progress.reviewed == 1 && progress.skipped == 1 && progress.unreviewed == 998)
    }

    @Test("추천 근거는 과장하지 않는다 — 10% 미만 차이는 '비슷함', 같으면 '동일', 우열이 없으면 직접 비교 안내")
    func recommendationWording() {
        let t = Date(timeIntervalSince1970: 1_790_000_000)
        func item(_ id: String, sharp: Double, w: Int = 4000) -> ArchiveSimilarItem {
            ArchiveSimilarItem(fileID: id, fileName: id, size: 3_000_000, captureDate: t,
                               features: ArchiveImageFeatures(dhash: 0, featurePrint: nil, sharpness: sharp, pixelWidth: w, pixelHeight: 3000, metadataScore: 1, edited: false))
        }
        let (_, close) = ArchiveSimilarity.recommend([item("a", sharp: 105), item("b", sharp: 100)], kind: .similarScene)
        #expect(close.contains("선명도 비슷함(축소 이미지 기준)"))
        #expect(close.contains("해상도 동일(4000×3000)"))
        #expect(close.contains("촬영 시각 동일"))
        #expect(close.contains { $0.hasPrefix("뚜렷한 우열이 없음") })
        let (keeper, clear) = ArchiveSimilarity.recommend([item("a", sharp: 100), item("b", sharp: 140)], kind: .similarScene)
        #expect(keeper == "b" && clear.contains("선명도 평가 우세(축소 이미지 기준)"))
        #expect(!clear.contains { $0.contains("가장 높음") && $0.contains("선명도") })
        // 같은 사진 3장: 원본·연사본이 해상도 공동 1위, 축소본은 절반 — "비슷함"이 아니라 공동 1위로
        let (_, tie) = ArchiveSimilarity.recommend([item("a", sharp: 100), item("c", sharp: 100), item("s", sharp: 100, w: 2000)], kind: .sameShot)
        #expect(tie.contains("해상도 가장 높음 — 같은 해상도의 사진이 더 있음(4000×3000)"))
        #expect(!tie.contains("해상도 비슷함"))
        // 유사 장면: 선명도로 추천됐지만 다른 사진의 해상도가 훨씬 높으면 그 사실을 적는다
        let (sharpPick, lower) = ArchiveSimilarity.recommend([item("hi", sharp: 100, w: 4000), item("lo", sharp: 150, w: 2000)], kind: .similarScene)
        #expect(sharpPick == "lo" && lower.contains("해상도는 다른 사진이 더 높음"))
        // 같은 사진: 해상도로 추천됐지만 다른 사진이 훨씬 선명하게 평가되면 그 사실을 적는다
        let (pixPick, blur) = ArchiveSimilarity.recommend([item("big", sharp: 100, w: 4000), item("crisp", sharp: 200, w: 3000)], kind: .sameShot)
        #expect(pixPick == "big" && blur.contains("선명도는 다른 사진이 더 높게 평가됨(축소 이미지 기준)"))
        #expect(blur.contains("해상도가 가장 높음(4000×3000)"))
    }

    @Test("v5 → v6: 추가만, 기존 데이터·결정 유지, v5-backup")
    func migrateV5toV6() throws {
        let dir = ArchiveFixtures.tempDir("v6"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("archive.sqlite")
        let v5 = try ArchiveDatabase(url: url)
        try v5.perform { db in
            try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try ArchiveSchema.applyV5(db); try db.setUserVersion(5)
            try db.execute("INSERT INTO collections (id, name, name_key, created_at, updated_at) VALUES ('c1','가족','가족',1,1)")
            try db.execute("INSERT INTO review_decisions (collection_id, group_key, kind, decision, keeper_id, decided_at) VALUES ('c1','k','similarScene','keepAll',NULL,1)")
        }
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try store.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        #expect(try store.reviewDecisions(collectionID: "c1")["k"] == "keepAll")
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("archive.sqlite.v5-backup").path))
        #expect(try store.similarGroupSnapshot(collectionID: "c1").isEmpty)
    }
}
