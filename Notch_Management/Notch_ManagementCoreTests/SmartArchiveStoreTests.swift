import Foundation
import Testing

// Smart Archive 저장소 — 마이그레이션·수신함 동기화·영구 이력·검색·삭제. 메모리 DB 또는 임시 폴더만 쓴다(사용자 데이터 없음).

enum ArchiveFixtures {
    static func tempDir(_ name: String = "archive") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func write(_ text: String, to url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    static func transfer(_ direction: BridgeTransferDirection, files: [BridgeTransferFile], state: BridgeTransferState,
                         id: UUID = UUID(), alias: String = "Galaxy S25 Ultra", at date: Date = Date()) -> BridgeTransferRecord {
        var record = BridgeTransferRecord(id: id, direction: direction, peerFingerprint: "FP", peerAlias: alias, files: files, now: date)
        let path: [BridgeTransferState]
        switch state {
        case .completed: path = [.queued, .transferring, .verifying, .completed]
        case .failed: path = [.queued, .transferring, .failed]
        case .cancelled: path = [.queued, .cancelled]
        default: path = [.queued]
        }
        for next in path { record.transition(to: next, now: date) }
        return record
    }

    static func file(_ name: String, path: String?, size: Int64 = 10, sha: String? = nil, mime: String = "image/jpeg") -> BridgeTransferFile {
        BridgeTransferFile(fileName: name, size: size, sha256: sha, path: path, mimeType: mime)
    }

    /// 걸린 시간(초) — 배포 타깃(12.3)에서는 ContinuousClock을 쓸 수 없다.
    @discardableResult
    /// `systemUptime`은 단조 시계라 측정 중 잠자기·시계 조정에 흔들리지 않는다(B2 CI: `Date`로 재다가 잠자기 16분이 976초로 잡혀 실패).
    static func seconds(_ body: () throws -> Void) rethrows -> Double {
        let start = ProcessInfo.processInfo.systemUptime
        try body()
        return ProcessInfo.processInfo.systemUptime - start
    }

    static func inbox(_ path: String, size: Int64 = 10, added: Date = Date(), origin: String? = nil) -> ArchiveInboxFile {
        ArchiveInboxFile(path: path, name: (path as NSString).lastPathComponent, size: size, addedAt: added, origin: origin, isDirectory: false)
    }
}

@Suite("Smart Archive — 스키마와 수신함")
struct SmartArchiveInboxTests {
    @Test("마이그레이션은 한 번만 적용되고 다시 열어도 안전하다(user_version)")
    func migrationIsIdempotent() throws {
        let dir = ArchiveFixtures.tempDir()
        let url = dir.appendingPathComponent("archive.sqlite")
        _ = try ArchiveStore(database: ArchiveDatabase(url: url))
        let reopened = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try reopened.db.perform { $0.userVersion } == ArchiveSchema.currentVersion)
        try ArchiveSchema.migrate(reopened.db)
        let mode = try reopened.db.perform { try $0.query("PRAGMA journal_mode") }.first?.string("journal_mode")
        #expect(mode == "wal")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test("수신함 동기화 — 새 경로 등록, 크기 갱신, 사라진 파일은 삭제로 단정하지 않는다")
    func syncInbox() throws {
        let store = try ArchiveStore.inMemory()
        let root = "/tray"
        var present = Set(["/tray/2026-11-02/a.jpg", "/tray/2026-11-02/b.mkv"])
        let first = try store.syncInbox([ArchiveFixtures.inbox("/tray/2026-11-02/a.jpg"),
                                         ArchiveFixtures.inbox("/tray/2026-11-02/b.mkv", size: 2_634_204_037, origin: "S25")],
                                        root: root, exists: { present.contains($0) })
        #expect(first == ArchiveInboxSyncResult(inserted: 2, updated: 0, departed: 0))
        let mkv = try #require(try store.file(atPath: "/tray/2026-11-02/b.mkv"))
        #expect(mkv.source == .received && mkv.sourceDevice == "S25" && mkv.size == 2_634_204_037 && mkv.lifecycle == .registered)
        // 같은 스캔을 다시 해도 레코드가 늘지 않는다(ID 고정)
        let again = try store.syncInbox([ArchiveFixtures.inbox("/tray/2026-11-02/a.jpg"),
                                         ArchiveFixtures.inbox("/tray/2026-11-02/b.mkv", size: 2_634_204_037, origin: "S25")],
                                        root: root, exists: { present.contains($0) })
        #expect(again == ArchiveInboxSyncResult())
        #expect(try store.file(atPath: "/tray/2026-11-02/b.mkv")?.id == mkv.id)
        // a.jpg가 바깥에서 사라짐 → LEFT_TRAY, 마지막 경로 보존
        present.remove("/tray/2026-11-02/a.jpg")
        let departed = try store.syncInbox([ArchiveFixtures.inbox("/tray/2026-11-02/b.mkv", size: 2_634_204_037, origin: "S25")],
                                           root: root, exists: { present.contains($0) })
        #expect(departed.departed == 1)
        let gone = try #require(try store.files(where: "file_name = 'a.jpg'").first)
        #expect(gone.lifecycle == .leftTray && gone.currentPath == nil && gone.lastKnownPath == "/tray/2026-11-02/a.jpg")
    }

    @Test("저장 폴더를 바꾸면 이전 폴더의 파일은 OUTSIDE_INBOX — 누락으로 보지 않는다")
    func saveFolderChange() throws {
        let store = try ArchiveStore.inMemory()
        try store.syncInbox([ArchiveFixtures.inbox("/old/x.pdf")], root: "/old", exists: { _ in true })
        try store.syncInbox([], root: "/new", exists: { _ in true })
        let record = try #require(try store.files().first)
        #expect(record.lifecycle == .outsideInbox && record.locationStatus == .verified && record.currentPath == "/old/x.pdf")
    }

    @Test("✕로 지운 파일은 REMOVED, 끌어 옮긴 파일은 LEFT_TRAY")
    func explicitDepartures() throws {
        let store = try ArchiveStore.inMemory()
        try store.syncInbox([ArchiveFixtures.inbox("/t/a"), ArchiveFixtures.inbox("/t/b")], root: "/t", exists: { _ in true })
        try store.markRemoved(paths: ["/t/a"])
        try store.markLeftTray(paths: ["/t/b"])
        #expect(try store.files(where: "file_name = 'a'").first?.lifecycle == .removed)
        #expect(try store.files(where: "file_name = 'b'").first?.lifecycle == .leftTray)
        #expect(try store.inboxFiles().isEmpty)
    }

    @Test("대용량 MKV(2.1GB 초과)도 미리보기·분석 없이 바로 수신함에 등록된다")
    func largeMKVRegistersImmediately() throws {
        let dir = ArchiveFixtures.tempDir("mkv")
        let url = dir.appendingPathComponent("movie.mkv")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 2_200_000_000)   // sparse — 디스크를 거의 쓰지 않는다
        try handle.close()
        let store = try ArchiveStore.inMemory()
        try store.syncInbox([ArchiveFixtures.inbox(url.path, size: 2_200_000_000, origin: "S25")], root: dir.path)
        let record = try #require(try store.inboxFiles().first)
        #expect(record.fileName == "movie.mkv" && record.analysisState == .pending && record.metadata.ext == "mkv")
        // 분석 단계는 256MB 초과 파일을 전체 해시하지 않는다(quick hash만)
        #expect(record.size > ArchiveHashing.analysisFullHashLimit)
        let quick = try ArchiveHashing.quickHash(of: url, size: record.size)
        #expect(quick.count == 64)
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("Smart Archive — 영구 송수신 이력")
struct SmartArchiveHistoryTests {
    @Test("끝난 전송만 기록하고, 재시도는 같은 ID라 행이 늘지 않는다")
    func commitAndRetry() throws {
        let store = try ArchiveStore.inMemory()
        let id = UUID()
        let files = [ArchiveFixtures.file("photo.jpg", path: "/tray/photo.jpg", sha: "aa")]
        #expect(try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: files, state: .transferring, id: id), localDevice: "Mac") == false)
        #expect(try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: files, state: .failed, id: id), localDevice: "Mac",
                                          exists: { _ in true }))
        #expect(try store.history(ArchiveHistoryQuery(filter: .failed)).count == 1)
        #expect(try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: files, state: .completed, id: id), localDevice: "Mac",
                                          exists: { _ in true }))
        let rows = try store.history(ArchiveHistoryQuery())
        #expect(rows.count == 1 && rows[0].item.status == .completed && rows[0].direction == .received)
        // 수신 완료 파일은 파일 레코드에 이어진다(SHA-256은 전송 기록 값을 쓴다 — 다시 해시하지 않음)
        let record = try #require(try store.file(atPath: "/tray/photo.jpg"))
        #expect(record.sha256 == "aa" && record.source == .received && record.sessionID == id.uuidString)
        #expect(rows[0].item.fileID == record.id)
    }

    @Test("레거시 transfer-history.json은 한 번만 옮기고 건수를 기록한다")
    func legacyImportOnce() throws {
        let store = try ArchiveStore.inMemory()
        let legacy = [
            ArchiveFixtures.transfer(.outgoing, files: [ArchiveFixtures.file("a.png", path: "/x/a.png")], state: .completed),
            ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("b.mkv", path: "/t/b.mkv", size: 2_634_204_037)], state: .completed),
            ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("c.jpg", path: nil)], state: .transferring),
        ]
        let first = try store.importLegacyHistory(legacy, localDevice: "Mac", exists: { _ in true })
        #expect(first.imported == 2 && first.skipped == 1)
        #expect(try store.setting(ArchiveStore.legacyImportKey) == "2/3")
        let second = try store.importLegacyHistory(legacy, localDevice: "Mac", exists: { _ in true })
        #expect(second.imported == 0)
        #expect(try store.historyCount(ArchiveHistoryQuery()) == 2)
    }

    @Test("지운 이력은 엔진 기록이 남아 있어도 다시 만들어지지 않는다(tombstone)")
    func tombstonesPreventRecreation() throws {
        let store = try ArchiveStore.inMemory()
        let record = ArchiveFixtures.transfer(.outgoing, files: [ArchiveFixtures.file("a.png", path: "/x/a.png")], state: .completed)
        try store.commitTransfer(record, localDevice: "Mac")
        let impact = try store.deleteHistory(.all)
        #expect(impact == ArchiveDeletionImpact(items: 1, sessions: 1))
        #expect(try store.commitTransfer(record, localDevice: "Mac") == false)
        #expect(try store.historyCount(ArchiveHistoryQuery()) == 0)
    }

    @Test("검색 — 한국어 부분 문자열(trigram), 짧은 검색어(LIKE), 경로·기기·방향·상태·기간·크기")
    func search() throws {
        let store = try ArchiveStore.inMemory()
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("어린이집사진_001.jpg", path: "/tray/어린이집사진_001.jpg", size: 2_000)],
                                                          state: .completed, at: day), localDevice: "Mac", exists: { _ in true })
        try store.commitTransfer(ArchiveFixtures.transfer(.outgoing, files: [ArchiveFixtures.file("report.pdf", path: "/Users/me/Documents/report.pdf", size: 9_000_000, mime: "application/pdf")],
                                                          state: .completed, alias: "Office PC", at: day.addingTimeInterval(86_400)), localDevice: "Mac")
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("v.mkv", path: nil)], state: .failed,
                                                          at: day.addingTimeInterval(2 * 86_400)), localDevice: "Mac")
        func names(_ q: ArchiveHistoryQuery) throws -> [String] { try store.history(q).map(\.item.fileName) }
        #expect(try names(ArchiveHistoryQuery(text: "린이집")) == ["어린이집사진_001.jpg"])
        #expect(try names(ArchiveHistoryQuery(text: "집")) == ["어린이집사진_001.jpg"])
        #expect(try names(ArchiveHistoryQuery(text: "Documents")) == ["report.pdf"])
        #expect(try names(ArchiveHistoryQuery(text: "Office")) == ["report.pdf"])
        #expect(try names(ArchiveHistoryQuery(text: "pdf report")) == ["report.pdf"])
        #expect(try names(ArchiveHistoryQuery(filter: .sent)) == ["report.pdf"])
        #expect(try names(ArchiveHistoryQuery(filter: .failed)) == ["v.mkv"])
        #expect(try names(ArchiveHistoryQuery(filter: .received)) == ["v.mkv", "어린이집사진_001.jpg"])  // 최신순
        #expect(try names(ArchiveHistoryQuery(from: day, to: day.addingTimeInterval(3600))) == ["어린이집사진_001.jpg"])
        #expect(try names(ArchiveHistoryQuery(minSize: 1_000_000)) == ["report.pdf"])
        #expect(try names(ArchiveHistoryQuery(text: "100%_")).isEmpty)                      // LIKE 특수문자 이스케이프
        #expect(try names(ArchiveHistoryQuery(text: "\"report")) .isEmpty == false)          // FTS 따옴표 이스케이프
    }

    @Test("아카이브 뒤에도 이력은 남고 최종 위치로 검색된다")
    func historySurvivesArchive() throws {
        let store = try ArchiveStore.inMemory()
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("kid.jpg", path: "/tray/kid.jpg")], state: .completed),
                                 localDevice: "Mac", exists: { _ in true })
        var record = try #require(try store.file(atPath: "/tray/kid.jpg"))
        record.currentPath = "/Archive/Family/Childcare/2026/2026-10/kid.jpg"
        record.archivePath = record.currentPath
        record.lifecycle = .archived
        try store.update(record)
        let rows = try store.history(ArchiveHistoryQuery(text: "Childcare"))
        #expect(rows.count == 1 && rows[0].isArchived && rows[0].finalLocation == record.archivePath)
        #expect(try store.history(ArchiveHistoryQuery(filter: .archived)).count == 1)
    }

    @Test("삭제 범위 — 선택·기간·보냄·받음·전체, 영향 건수를 먼저 보이고 실제 파일·파일 레코드는 남긴다")
    func deletionScopes() throws {
        let dir = ArchiveFixtures.tempDir()
        let kept = ArchiveFixtures.write("data", to: dir.appendingPathComponent("kept.jpg"))
        let store = try ArchiveStore.inMemory()
        let day = Date(timeIntervalSince1970: 1_793_000_000)
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file("kept.jpg", path: kept.path)], state: .completed, at: day),
                                 localDevice: "Mac")
        try store.commitTransfer(ArchiveFixtures.transfer(.outgoing, files: [ArchiveFixtures.file("s1", path: "/s1"), ArchiveFixtures.file("s2", path: "/s2")],
                                                          state: .completed, at: day.addingTimeInterval(86_400)), localDevice: "Mac")
        #expect(try store.deletionImpact(.direction(.sent)) == ArchiveDeletionImpact(items: 2, sessions: 1))
        let first = try store.history(ArchiveHistoryQuery(filter: .sent)).first!.id
        try store.deleteHistory(.items([first]))
        #expect(try store.historyCount(ArchiveHistoryQuery(filter: .sent)) == 1)
        try store.deleteHistory(.dateRange(day.addingTimeInterval(80_000), day.addingTimeInterval(90_000)))
        #expect(try store.historyCount(ArchiveHistoryQuery(filter: .sent)) == 0)
        try store.deleteHistory(.direction(.received))
        #expect(try store.historyCount(ArchiveHistoryQuery()) == 0)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(try store.file(atPath: kept.path) != nil)
        #expect(try store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM history_fts") } == 0)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test("관리 정보 전체 초기화 — 이력·규칙·결정·아카이브 색인·분석 캐시를 지우고 수신함 파일과 실제 파일은 남긴다")
    func resetAllMetadata() throws {
        let dir = ArchiveFixtures.tempDir()
        let inboxFile = ArchiveFixtures.write("x", to: dir.appendingPathComponent("inbox.jpg"))
        let store = try ArchiveStore.inMemory()
        try store.syncInbox([ArchiveFixtures.inbox(inboxFile.path)], root: dir.path)
        let id = try #require(try store.inboxFiles().first?.id)
        try store.saveAnalysis(id: id, metadata: ArchiveMetadata(ext: "jpg", captureDate: Date()), sha256: "s", quickHash: nil, error: nil)
        try store.saveRule(ArchiveRule(name: "어린이집", category: "Childcare", conditions: ArchiveRuleConditions(filenamePattern: "kid"),
                                       template: ArchiveTemplate.defaultTemplate, priority: 1))
        try store.setDecision("dismissed", for: "batch-1")
        var archived = ArchiveStore.newRecord(for: ArchiveFixtures.inbox("/Archive/old.jpg"))
        archived.lifecycle = .archived
        try store.insert(archived)
        try store.commitTransfer(ArchiveFixtures.transfer(.outgoing, files: [ArchiveFixtures.file("a", path: "/a")], state: .completed), localDevice: "Mac")
        let impact = try store.resetAllManagementMetadata()
        #expect(impact.items == 1)
        #expect(try store.rules().isEmpty && store.dismissedProposalKeys().isEmpty && store.historyCount(ArchiveHistoryQuery()) == 0)
        #expect(try store.files().map(\.id) == [id])
        let reset = try #require(try store.file(id: id))
        #expect(reset.analysisState == .pending && reset.metadata.captureDate == nil && reset.sha256 == "s")
        #expect(FileManager.default.fileExists(atPath: inboxFile.path))
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite("Smart Archive — 이력 기간·날짜 묶음")
struct SmartArchivePeriodTests {
    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }

    @Test("기간 범위 — 오늘·어제·7일·30일·직접 지정(끝 날짜 포함), 전체는 nil")
    func ranges() {
        let now = Date(timeIntervalSince1970: 1_793_600_000)   // 2026-11-02 KST 무렵
        let today = calendar.startOfDay(for: now)
        let day: TimeInterval = 86_400
        #expect(ArchiveHistoryPeriod.all.range(now: now, calendar: calendar) == nil)
        #expect(ArchiveHistoryPeriod.today.range(now: now, calendar: calendar).map { [$0.from, $0.to] } == [today, today.addingTimeInterval(day)])
        #expect(ArchiveHistoryPeriod.yesterday.range(now: now, calendar: calendar).map { [$0.from, $0.to] } == [today.addingTimeInterval(-day), today])
        #expect(ArchiveHistoryPeriod.last7Days.range(now: now, calendar: calendar)?.from == today.addingTimeInterval(-6 * day))
        #expect(ArchiveHistoryPeriod.last30Days.range(now: now, calendar: calendar)?.from == today.addingTimeInterval(-29 * day))
        let custom = ArchiveHistoryPeriod.custom(from: now, to: now.addingTimeInterval(-2 * day)).range(now: now, calendar: calendar)
        #expect(custom.map { [$0.from, $0.to] } == [today.addingTimeInterval(-2 * day), today.addingTimeInterval(day)])
    }

    @Test("날짜 묶음 — 최신순 이력을 오늘·어제·지난 7일·지난 30일·월별로 나눈다(순서 유지)")
    func sections() {
        let now = Date(timeIntervalSince1970: 1_793_600_000)
        func entry(_ daysAgo: Double) -> ArchiveHistoryEntry {
            ArchiveHistoryEntry(item: ArchiveTransferItem(id: "\(daysAgo)", sessionID: "s", fileID: nil, fileName: "f", size: 1, mime: "",
                                                          ext: "", transferredAt: now.addingTimeInterval(-daysAgo * 86_400),
                                                          sourcePath: nil, destinationPath: nil, status: .completed, errorCode: nil, sha256: nil),
                                direction: .received, peerAlias: "S25", currentPath: nil, archivePath: nil, lastKnownPath: nil,
                                lifecycle: nil, locationStatus: nil, category: nil)
        }
        let groups = ArchiveDateSection.group([entry(0), entry(1), entry(3), entry(10), entry(40), entry(75)], now: now, calendar: calendar)
        #expect(groups.map(\.section.title).prefix(4) == ["오늘", "어제", "지난 7일", "지난 30일"])
        #expect(groups.count == 6 && groups[4].section.title.hasSuffix("월") && groups[4].section < groups[5].section)
    }
}

@Suite("Smart Archive — 한글 정규화 · 동시 갱신")
struct SmartArchiveUnicodeTests {
    @Test("NFD로 저장된 한글 경로를 NFC로 찾고, NFC 검색어로 NFD 파일명을 찾는다")
    func normalization() throws {
        let store = try ArchiveStore.inMemory()
        let nfc = "/tray/어린이집_소풍.jpg"
        let nfd = nfc.decomposedStringWithCanonicalMapping
        #expect(!nfc.utf8.elementsEqual(nfd.utf8))
        try store.syncInbox([ArchiveFixtures.inbox(nfd)], root: "/tray", exists: { _ in true })
        #expect(try store.file(atPath: nfc) != nil)
        // 같은 파일이 다른 형식으로 다시 들어와도 레코드가 둘로 갈라지지 않는다
        try store.syncInbox([ArchiveFixtures.inbox(nfc)], root: "/tray", exists: { _ in true })
        #expect(try store.files().count == 1)
        try store.commitTransfer(ArchiveFixtures.transfer(.incoming, files: [ArchiveFixtures.file((nfd as NSString).lastPathComponent, path: nfd)],
                                                          state: .completed), localDevice: "Mac", exists: { _ in true })
        #expect(try store.historyCount(ArchiveHistoryQuery(text: "린이집")) == 1)
        #expect(try store.historyCount(ArchiveHistoryQuery(text: "집".decomposedStringWithCanonicalMapping)) == 1)
        #expect(try store.files().count == 1)   // 수신 기록도 같은 레코드에 이어진다
    }

    @Test("분석 저장은 분석 열만 고친다 — 그 사이의 ✕ 삭제·이동 상태를 덮어쓰지 않는다")
    func analysisDoesNotClobberLifecycle() throws {
        let store = try ArchiveStore.inMemory()
        try store.syncInbox([ArchiveFixtures.inbox("/t/a.jpg")], root: "/t", exists: { _ in true })
        let stale = try #require(try store.file(atPath: "/t/a.jpg"))     // 분석이 읽어 둔 상태
        try store.markRemoved(paths: ["/t/a.jpg"])                         // 그 사이 사용자가 ✕
        try store.saveAnalysis(id: stale.id, metadata: ArchiveMetadata(ext: "jpg", captureDate: Date()), sha256: "x", quickHash: nil, error: nil)
        let after = try #require(try store.file(id: stale.id))
        #expect(after.lifecycle == .removed && after.currentPath == nil)
        #expect(after.analysisState == .done && after.metadata.captureDate != nil && after.sha256 == "x")
    }
}

@Suite("Smart Archive — 정규 경로")
struct SmartArchivePathTests {
    @Test("심볼릭 링크 폴더 안의 파일은 있을 때와 지운 뒤가 같은 키다(/private·링크 해석은 부모 폴더 기준)")
    func canonicalIsExistenceIndependent() throws {
        let base = ArchiveFixtures.tempDir("paths"); defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let viaLink = link.appendingPathComponent("a.jpg")
        ArchiveFixtures.write("x", to: real.appendingPathComponent("a.jpg"))
        let present = ArchivePaths.canonical(viaLink)
        let direct = ArchivePaths.canonical(real.appendingPathComponent("a.jpg"))
        try FileManager.default.removeItem(at: real.appendingPathComponent("a.jpg"))
        let deleted = ArchivePaths.canonical(viaLink)
        #expect(present == deleted && present == direct)
        #expect(present.hasPrefix(ArchivePaths.directory(link)))
        #expect(!present.hasPrefix("/var/"))   // 임시 폴더의 /var 링크도 해석된다(/private/var)
    }
}
