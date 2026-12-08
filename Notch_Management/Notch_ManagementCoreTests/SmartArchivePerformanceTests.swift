import Foundation
import Testing

// Smart Archive 규모 시험 — 이력 100,000건 검색, 수신함 10,000건 동기화. 측정값은 stdout에 남긴다(보고서 근거).
// 한계값은 회귀 감지용 넉넉한 상한이다(실측 기준이 아님).

@Suite("Smart Archive — 규모", .serialized)
struct SmartArchivePerformanceTests {
    @Test("이력 100,000건 — 검색어·필터·페이지가 상한 안에서 끝난다")
    func searchHundredThousand() throws {
        let dir = ArchiveFixtures.tempDir("perf"); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ArchiveStore(database: ArchiveDatabase(url: dir.appendingPathComponent("perf.sqlite")))
        let base = Date(timeIntervalSince1970: 1_780_000_000)
        let insert = try ArchiveFixtures.seconds {
            try store.db.transaction { db in
                var sessions: [[ArchiveSQLValue]] = []
                var items: [[ArchiveSQLValue]] = []
                for i in 0..<100_000 {
                    let session = "s\(i / 4)"
                    let at = base.addingTimeInterval(Double(i) * 60)
                    if i % 4 == 0 {
                        sessions.append([.text(session), .text(i % 8 == 0 ? "received" : "sent"), .text(i % 3 == 0 ? "Galaxy S25 Ultra" : "Office PC"),
                                         .text("FP"), .text("Mac"), ArchiveSQLValue(at), ArchiveSQLValue(at), .int(4), .int(4_000), .text("completed"), .null])
                    }
                    let name = i % 1_000 == 0 ? "어린이집사진_\(i).jpg" : "file_\(i).\(["jpg", "pdf", "mkv", "zip"][i % 4])"
                    items.append([.text("i\(i)"), .text(session), .null, .text(name), .int(Int64(1_000 + i)), .text("application/octet-stream"),
                                  .text((name as NSString).pathExtension), ArchiveSQLValue(at), .text("/Users/me/Desktop/\(name)"), .null,
                                  .text(i % 50 == 0 ? "failed" : "completed"), .null, .null])
                }
                try db.executeBatch("INSERT INTO transfer_sessions VALUES (?,?,?,?,?,?,?,?,?,?,?)", rows: sessions)
                try db.executeBatch("INSERT INTO transfer_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)", rows: items)
            }
            try store.reindexItems((0..<100_000).map { "i\($0)" })
        }
        var results: [String: Double] = [:]
        var found: [String: Int] = [:]
        let queries: [(String, ArchiveHistoryQuery)] = [
            ("fts-korean", ArchiveHistoryQuery(text: "린이집", limit: 100)),
            ("fts-path", ArchiveHistoryQuery(text: "file_99999", limit: 100)),
            ("like-short", ArchiveHistoryQuery(text: "집", limit: 100)),
            ("filter-failed", ArchiveHistoryQuery(filter: .failed, limit: 100)),
            ("filter-received-range", ArchiveHistoryQuery(filter: .received, from: base.addingTimeInterval(86_400 * 10),
                                                          to: base.addingTimeInterval(86_400 * 11), limit: 100)),
            ("page-deep", ArchiveHistoryQuery(limit: 100, offset: 90_000)),
        ]
        for (name, query) in queries {
            var rows: [ArchiveHistoryEntry] = []
            results[name] = try ArchiveFixtures.seconds { rows = try store.history(query) }
            found[name] = rows.count
        }
        let count = try ArchiveFixtures.seconds { _ = try store.historyCount(ArchiveHistoryQuery(text: "린이집")) }
        print("[SmartArchivePerf] insert+index 100k: \(insert)")
        for (name, duration) in results.sorted(by: { $0.key < $1.key }) {
            print("[SmartArchivePerf] \(name): \(duration) rows=\(found[name] ?? 0)")
        }
        print("[SmartArchivePerf] count fts: \(count)")
        #expect(found["fts-korean"] == 100 && found["fts-path"] == 1 && found["like-short"] == 100)
        #expect(found["filter-failed"] == 100 && found["page-deep"] == 100)
        #expect(results.values.allSatisfy { $0 < 2 })
    }

    @Test("수신함 10,000건 동기화와 재동기화")
    func inboxTenThousand() throws {
        let store = try ArchiveStore.inMemory()
        let files = (0..<10_000).map { ArchiveFixtures.inbox("/tray/2026-11-02/IMG_\($0).jpg", size: Int64($0)) }
        let first = try ArchiveFixtures.seconds { try store.syncInbox(files, root: "/tray", exists: { _ in true }) }
        let again = try ArchiveFixtures.seconds { try store.syncInbox(files, root: "/tray", exists: { _ in true }) }
        print("[SmartArchivePerf] inbox sync 10k first: \(first), again: \(again)")
        #expect(try store.inboxFiles().count == 10_000)
        #expect(first < 20 && again < 20)
    }
}
