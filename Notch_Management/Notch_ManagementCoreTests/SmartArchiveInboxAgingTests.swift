import Foundation
import Testing

// v0.1.2_B2 수신함 보관 기간 수리 — B1은 파일 생성일(FileTrayItem.addedAt)로 보관 기간을 셌다. Finder 이동·날짜 보존 복사는
// 생성일을 그대로 두므로(실측: 2020년 생성 파일을 오늘 넣어도 생성일 2020) 넣자마자 "장기 미정리"가 됐다.
// 기준: 파일이 File Tray 수신함에 처음 들어온 시각(inbox_entered_at) — 한 번만 기록하고 재스캔·재시작·Undo로 바꾸지 않는다.
// 근거 우선순위: 전송 수신 시각 > 폴더에 들어온 시각(addedToDirectoryDate) > 날짜 폴더 이름 > 처음 관찰한 시각/확인 불가.
// 생성일은 어떤 경우에도 쓰지 않는다.

private enum AgingFixtures {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!

    static func calendar(_ zone: TimeZone = seoul) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static func date(_ text: String, zone: TimeZone = seoul) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    static func inbox(_ path: String, created: Date, addedToDirectory: Date?) -> ArchiveInboxFile {
        ArchiveInboxFile(path: path, name: (path as NSString).lastPathComponent, size: 10, addedAt: created, origin: nil,
                         isDirectory: false, addedToDirectoryAt: addedToDirectory)
    }

    /// B1(v1) 스키마 DB를 그대로 만든다 — 수신 기록에 이어진 파일 1개, 드롭한 파일 1개.
    static func makeV1Database(at url: URL?, receivedAt: Date, created: Date) throws -> ArchiveDatabase {
        let db = try ArchiveDatabase(url: url)
        try db.perform { db in
            try db.executeScript(ArchiveSchema.v1)
            try db.setUserVersion(1)
            for (id, path, source) in [("F-RECV", "/tray/2026-11-02/photo.jpg", "received"), ("F-DROP", "/tray/2026-11-02/old.png", "dropped")] {
                try db.execute("""
                    INSERT INTO file_records (id, file_name, current_path, original_path, last_known_path, size, source, received_at,
                        lifecycle, location_status, fs_created) VALUES (?, ?, ?, ?, ?, 10, ?, ?, 'REGISTERED', 'verified', ?)
                    """, [.text(id), .text((path as NSString).lastPathComponent), .text(path), .text(path), .text(path), .text(source),
                          ArchiveSQLValue(created), ArchiveSQLValue(created)])
            }
            try db.execute("""
                INSERT INTO transfer_sessions (id, direction, peer_alias, peer_fingerprint, local_device, started_at, completed_at,
                    file_count, total_bytes, result) VALUES ('S1', 'received', 'Solid Pineapple', 'FP', 'Mac', ?, ?, 1, 10, 'completed')
                """, [ArchiveSQLValue(receivedAt), ArchiveSQLValue(receivedAt)])
            try db.execute("""
                INSERT INTO transfer_items (id, session_id, file_id, file_name, size, mime, ext, transferred_at, destination_path, status)
                VALUES ('S1#0', 'S1', 'F-RECV', 'photo.jpg', 10, 'image/jpeg', 'jpg', ?, '/tray/2026-11-02/photo.jpg', 'completed')
                """, [ArchiveSQLValue(receivedAt)])
        }
        return db
    }
}

@Suite("Smart Archive — 수신함 보관 기간 기준 (v0.1.2_B2)")
struct SmartArchiveInboxAgingTests {

    @Test("새 등록은 폴더에 들어온 시각을 쓰고 생성일은 쓰지 않는다")
    func newRegistrationUsesDirectoryAdded() throws {
        let store = try ArchiveStore.inMemory()
        let now = AgingFixtures.date("2026-11-02 16:00")
        let entered = AgingFixtures.date("2026-11-02 15:00")
        let created2020 = AgingFixtures.date("2020-01-02 10:00")
        try store.syncInbox([AgingFixtures.inbox("/tray/2026-11-02/old.jpg", created: created2020, addedToDirectory: entered)],
                            root: "/tray", now: now, exists: { _ in true })
        let record = try #require(try store.file(atPath: "/tray/2026-11-02/old.jpg"))
        #expect(record.inboxEnteredAt == entered)
        #expect(record.inboxEnteredSource == .directoryAdded)
        #expect(try store.retentionSummary(now: now).tier == .normal)
    }

    @Test("폴더 시각이 없으면 날짜 폴더 이름, 그것도 없으면 처음 관찰한 시각 — 생성일은 끝까지 쓰지 않는다")
    func registrationFallbacks() throws {
        let store = try ArchiveStore.inMemory()
        let now = AgingFixtures.date("2026-11-02 16:00")
        let created = AgingFixtures.date("2020-01-02 10:00")
        try store.syncInbox([AgingFixtures.inbox("/tray/2026-10-20/a.jpg", created: created, addedToDirectory: nil),
                             AgingFixtures.inbox("/tray/loose.jpg", created: created, addedToDirectory: nil)],
                            root: "/tray", now: now, exists: { _ in true }, calendar: AgingFixtures.calendar())
        let dated = try #require(try store.file(atPath: "/tray/2026-10-20/a.jpg"))
        #expect(dated.inboxEnteredSource == .folderDate)
        #expect(dated.inboxEnteredAt == AgingFixtures.date("2026-10-20 00:00"))
        let loose = try #require(try store.file(atPath: "/tray/loose.jpg"))
        #expect(loose.inboxEnteredSource == .observed)
        #expect(loose.inboxEnteredAt == now)
    }

    @Test("재스캔·재시작·되돌아온 파일(폴더 시각이 새로 바뀜)도 처음 기록을 바꾸지 않는다")
    func entryIsWrittenOnce() throws {
        let dir = ArchiveFixtures.tempDir("aging-once")
        let url = dir.appendingPathComponent("archive.sqlite")
        let first = AgingFixtures.date("2026-10-01 09:00")
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        let path = "/tray/2026-10-01/p.jpg"
        try store.syncInbox([AgingFixtures.inbox(path, created: first, addedToDirectory: first)], root: "/tray", exists: { _ in true })
        try store.syncInbox([AgingFixtures.inbox(path, created: first, addedToDirectory: Date())], root: "/tray", exists: { _ in true })
        let reopened = try ArchiveStore(database: ArchiveDatabase(url: url))
        try reopened.syncInbox([AgingFixtures.inbox(path, created: first, addedToDirectory: Date())], root: "/tray", exists: { _ in true })
        let record = try #require(try reopened.file(atPath: path))
        #expect(record.inboxEnteredAt == first)
        #expect(record.inboxEnteredSource == .directoryAdded)
    }

    @Test("아카이브 후 Undo로 돌아와도 처음 유입 시각을 유지한다(실제 파일 이동)")
    func undoKeepsOriginalEntry() throws {
        let root = ArchiveFixtures.tempDir("aging-undo")
        let source = ArchiveFixtures.write("photo", to: root.appendingPathComponent("tray/2026-10-01/p.jpg"))
        let store = try ArchiveStore.inMemory()
        let entered = AgingFixtures.date("2026-10-01 09:00")
        let path = ArchivePaths.canonical(source)
        try store.syncInbox([AgingFixtures.inbox(path, created: entered, addedToDirectory: entered)],
                            root: ArchivePaths.directory(root.appendingPathComponent("tray")))
        let id = try #require(try store.file(atPath: path)).id
        let mover = ArchiveMover(store: store)
        let moved = mover.archive([ArchiveMoveRequest(fileID: id, destinationDirectory: root.appendingPathComponent("archive").path)])
        #expect(moved.first?.error == nil)
        let batch = try #require(try store.operations(where: "file_id = ?", [.text(id)]).first).batchID
        #expect(mover.undo(batchID: batch).first?.error == nil)
        let restored = try #require(try store.file(id: id))
        #expect(restored.lifecycle.isInInbox)
        #expect(restored.inboxEnteredAt == entered)
    }

    @Test("같은 내용을 새 세션으로 다시 받으면 별도 파일·별도 유입 시각")
    func reReceivedContentHasOwnLifecycle() throws {
        let root = ArchiveFixtures.tempDir("aging-rerecv")
        let a = ArchiveFixtures.write("same", to: root.appendingPathComponent("2026-10-01/v.mkv")).path
        let b = ArchiveFixtures.write("same", to: root.appendingPathComponent("2026-11-02/v.mkv")).path
        let store = try ArchiveStore.inMemory()
        let t1 = AgingFixtures.date("2026-10-01 09:00"), t2 = AgingFixtures.date("2026-11-02 09:00")
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("v.mkv", path: a, sha: "SAME")],
                                                          state: .completed, at: t1), localDevice: "Mac")
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("v.mkv", path: b, sha: "SAME")],
                                                          state: .completed, at: t2), localDevice: "Mac")
        let first = try #require(try store.file(atPath: a)), second = try #require(try store.file(atPath: b))
        #expect(first.id != second.id)
        #expect(first.inboxEnteredAt == t1 && first.inboxEnteredSource == .transfer)
        #expect(second.inboxEnteredAt == t2 && second.inboxEnteredSource == .transfer)
    }

    @Test("v1 → v2 마이그레이션: 수신 기록이 있는 파일은 수신 시각으로, 나머지는 비워 둔다(마이그레이션 시각을 쓰지 않는다)")
    func migrationBackfillsFromTransfers() throws {
        let received = AgingFixtures.date("2026-11-02 11:21")
        let created = AgingFixtures.date("2026-10-14 14:42")
        let store = try ArchiveStore(database: AgingFixtures.makeV1Database(at: nil, receivedAt: received, created: created))
        #expect(try store.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)   // v2 이상(B3에서 v3)
        let recv = try #require(try store.file(id: "F-RECV"))
        #expect(recv.inboxEnteredAt == received && recv.inboxEnteredSource == .transfer)
        let drop = try #require(try store.file(id: "F-DROP"))
        #expect(drop.inboxEnteredAt == nil && drop.inboxEnteredSource == nil)
        #expect(drop.receivedAt == created)   // 이전 열은 그대로 둔다(이력·정렬 호환)
    }

    @Test("마이그레이션 후 채우기: 폴더 시각 → 날짜 폴더 → 확인 불가(처음 확인한 시각, 출처 unknown)")
    func backfillAfterMigration() throws {
        let received = AgingFixtures.date("2026-11-02 11:21")
        let store = try ArchiveStore(database: AgingFixtures.makeV1Database(at: nil, receivedAt: received,
                                                                            created: AgingFixtures.date("2026-10-14 14:42")))
        let now = AgingFixtures.date("2026-11-02 16:05")
        let added = AgingFixtures.date("2026-11-02 13:30")
        let filled = try store.backfillInboxEntries(now: now, calendar: AgingFixtures.calendar(), root: "/tray") { path in
            path.hasSuffix("old.png") ? added : nil
        }
        #expect(filled == 1)
        let drop = try #require(try store.file(id: "F-DROP"))
        #expect(drop.inboxEnteredAt == added && drop.inboxEnteredSource == .directoryAdded)
        #expect(try store.file(id: "F-RECV")?.inboxEnteredSource == .transfer)   // 이미 근거가 있으면 건드리지 않는다

        let other = try ArchiveStore(database: AgingFixtures.makeV1Database(at: nil, receivedAt: received,
                                                                            created: AgingFixtures.date("2026-10-14 14:42")))
        try other.db.perform { try $0.execute("UPDATE file_records SET current_path = '/elsewhere/old.png' WHERE id = 'F-DROP'") }
        _ = try other.backfillInboxEntries(now: now, calendar: AgingFixtures.calendar(), root: "/tray") { _ in nil }
        let unknown = try #require(try other.file(id: "F-DROP"))
        #expect(unknown.inboxEnteredSource == .unknown)
        #expect(unknown.inboxEnteredAt == now)
    }

    @Test("v1 파일 DB를 올리기 전에 같은 폴더에 백업을 남긴다(한 번만)")
    func migrationBacksUpFileDatabase() throws {
        let dir = ArchiveFixtures.tempDir("aging-backup")
        let url = dir.appendingPathComponent("archive.sqlite")
        _ = try AgingFixtures.makeV1Database(at: url, receivedAt: Date(), created: Date())
        _ = try ArchiveStore(database: ArchiveDatabase(url: url))
        let backup = dir.appendingPathComponent("archive.sqlite.v1-backup")
        #expect(FileManager.default.fileExists(atPath: backup.path))
        let old = try ArchiveDatabase(url: backup)
        #expect(try old.perform { $0.userVersion } == 1)
        #expect(try old.perform { try $0.scalarInt("SELECT COUNT(*) FROM file_records") } == 2)
    }

    @Test("보관 단계 경계 — 0·6일 보통, 7·13일 권장, 14·29일 필요, 30일 장기(달력 기준 일수, Asia/Seoul)",
          arguments: [(0, ArchiveRetentionTier.normal), (6, .normal), (7, .advisory), (13, .advisory),
                      (14, .warning), (29, .warning), (30, .longTerm)])
    func tierBoundaries(days: Int, tier: ArchiveRetentionTier) {
        let calendar = AgingFixtures.calendar()
        let now = AgingFixtures.date("2026-11-02 16:00")
        let entered = calendar.date(byAdding: .day, value: -days, to: now)!
        var record = ArchiveStore.newRecord(for: AgingFixtures.inbox("/tray/x.jpg", created: AgingFixtures.date("2001-01-01 00:00"),
                                                                     addedToDirectory: entered), now: now)
        record.receivedAt = AgingFixtures.date("2001-01-01 00:00")
        #expect(ArchiveRetention.summarize([record], now: now, calendar: calendar).tier == tier)
        // 하루가 덜 지나면(1분 전) 아래 단계 — "일수"는 24시간이 아니라 달력 날짜 차이(같은 시각 기준)다.
        if days > 0 {
            let earlier = ArchiveRetention.summarize([record], now: now.addingTimeInterval(-60), calendar: calendar).tier
            #expect(earlier == ArchiveRetentionTier.of(ageDays: days - 1))
        }
    }

    @Test("서머타임 경계(America/New_York, 3월)에서도 7일은 7일(167시간)")
    func daylightSavingBoundary() {
        let zone = TimeZone(identifier: "America/New_York")!
        let calendar = AgingFixtures.calendar(zone)
        let entered = AgingFixtures.date("2026-03-07 12:00", zone: zone)
        let now = AgingFixtures.date("2026-03-14 12:00", zone: zone)
        #expect(now.timeIntervalSince(entered) == 167 * 3600)
        let record = ArchiveStore.newRecord(for: AgingFixtures.inbox("/tray/x.jpg", created: entered, addedToDirectory: entered), now: now)
        #expect(ArchiveRetention.summarize([record], now: now, calendar: calendar).tier == .advisory)
    }

    @Test("생성일이 400일 전이어도 오늘 들어온 파일은 보통")
    func creationDateIsIgnored() {
        let now = Date()
        var record = ArchiveStore.newRecord(for: AgingFixtures.inbox("/tray/x.jpg", created: now.addingTimeInterval(-400 * 86_400),
                                                                     addedToDirectory: now), now: now)
        record.metadata.fsCreated = now.addingTimeInterval(-400 * 86_400)
        #expect(ArchiveRetention.summarize([record], now: now).tier == .normal)
    }
}
