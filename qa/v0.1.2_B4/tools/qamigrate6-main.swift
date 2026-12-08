import Foundation
// v0.1.2 Build 4 — 실사용 DB 사본(sqlite3 .backup, 원본은 읽기 전용)으로 v5 → v6 시험 마이그레이션 + 유사 그룹 분포 점검.
//   qamigrate6 <사본 archive.sqlite>
// 파일 이름·경로는 출력하지 않는다(개수·크기·종류만). 사진 파일은 열지 않는다 — 저장된 특징(file_features)만 쓴다.
let url = URL(fileURLWithPath: CommandLine.arguments[1])
func count(_ s: ArchiveStore, _ sql: String) throws -> Int { try s.db.perform { db in try db.query(sql.replacingOccurrences(of: "count(*)", with: "count(*) AS n")).first.flatMap { $0.int("n") }.map(Int.init) ?? -1 } }
let t0 = Date()
let store = try ArchiveStore(database: ArchiveDatabase(url: url))
print("migrated user_version", try store.db.perform { $0.userVersion }, String(format: "(%.2fs)", Date().timeIntervalSince(t0)))
print("v5-backup exists", FileManager.default.fileExists(atPath: url.path + ".v5-backup"))
for (label, sql) in [("archived", "SELECT count(*) FROM file_records WHERE lifecycle='ARCHIVED'"), ("removed", "SELECT count(*) FROM file_records WHERE lifecycle='REMOVED'"),
                     ("collections", "SELECT count(*) FROM collections"), ("reviews", "SELECT count(*) FROM collection_reviews"),
                     ("decisions", "SELECT count(*) FROM review_decisions"), ("quarantine", "SELECT count(*) FROM quarantine_entries"),
                     ("features", "SELECT count(*) FROM file_features"), ("ops", "SELECT count(*) FROM archive_operations"),
                     ("members", "SELECT count(*) FROM collection_members"), ("similar_groups", "SELECT count(*) FROM similar_groups"),
                     ("similar_selections", "SELECT count(*) FROM similar_selections")] {
    print(label, try count(store, sql))
}
for (i, c) in try store.collections().enumerated() {
    let t = Date()
    let computed = try ArchiveAutoReviewRunner.computeSimilarGroups(collectionID: c.id, store: store)
    let elapsed = Date().timeIntervalSince(t)
    try store.saveSimilarGroups(computed.groups, collectionID: c.id, firstCapture: computed.firstCapture)
    let review = try store.similarReview(collectionID: c.id)
    var sizes: [Int: Int] = [:]
    for g in computed.groups { sizes[g.fileIDs.count, default: 0] += 1 }
    let kinds = Dictionary(grouping: computed.groups, by: \.kind.rawValue).mapValues(\.count)
    let p = ArchiveStore.reviewProgress(review)
    let photos = Set(computed.groups.flatMap(\.fileIDs)).count
    print("collection#\(i + 1) members \(try store.members(of: c.id).count) groups \(computed.groups.count) photosInGroups \(photos) compute \(String(format: "%.1fs", elapsed))")
    print("  sizes", sizes.sorted { $0.key < $1.key }.map { "\($0.key)장×\($0.value)" }.joined(separator: " "), "max", sizes.keys.max() ?? 0)
    print("  kinds", kinds.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    print("  review reviewed \(p.reviewed) skipped \(p.skipped) unreviewed \(p.unreviewed) planned \(p.planned)")
    let decisive = computed.groups.filter { $0.reasons.contains { $0.contains("우세") || $0.hasPrefix("해상도가 가장 높음") } }.count
    let undecided = computed.groups.filter { $0.reasons.contains { $0.hasPrefix("뚜렷한 우열이 없음") } }.count
    print("  reasons decisive \(decisive) noClearWinner \(undecided)")
}

// 연쇄 결합 점검(임계값은 바꾸지 않음): 4장 이상 그룹에서 "직접 비슷하지 않은" 쌍 비율과 그룹 지름(최대 거리)·촬영 시간 폭.
let distance = ArchiveImageAnalyzer.memoizedDistance()
for (i, c) in try store.collections().enumerated() {
    let records = Dictionary(try store.members(of: c.id).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var chained = 0, examined = 0
    for g in try ArchiveAutoReviewRunner.computeSimilarGroups(collectionID: c.id, store: store).groups where g.fileIDs.count >= 4 {
        examined += 1
        let fs = g.fileIDs.compactMap { id in records[id].flatMap { r in (try? store.cachedFeatures(fileID: id, contentSHA: r.sha256)).flatMap { $0 }.map { (r, $0) } } }
        var pairs = 0, direct = 0
        var maxD: Float = 0, maxH = 0
        for x in 0..<fs.count { for y in (x + 1)..<fs.count {
            pairs += 1
            let h = ArchiveSimilarity.hamming(fs[x].1.dhash, fs[y].1.dhash)
            let d = distance(fs[x].1.featurePrint, fs[y].1.featurePrint) ?? 9
            maxD = max(maxD, d); maxH = max(maxH, h)
            let near = h <= ArchiveSimilarity.sameShotHamming || d <= ArchiveSimilarity.sceneDistance
            if near { direct += 1 }
        } }
        let times = fs.compactMap { $0.0.metadata.captureDate }
        let span = (times.max() ?? .distantPast).timeIntervalSince(times.min() ?? .distantPast)
        if direct < pairs { chained += 1 }
        print(String(format: "  c#%d group %d장 %@ directPairs %d/%d maxFeatureDist %.2f maxHamming %d span %.0fs", i + 1, g.fileIDs.count, g.kind.rawValue, direct, pairs, maxD, maxH, span))
    }
    print("collection#\(i + 1) 4장 이상 그룹 \(examined) · 직접 비슷하지 않은 쌍이 있는 그룹(연쇄) \(chained)")
}
