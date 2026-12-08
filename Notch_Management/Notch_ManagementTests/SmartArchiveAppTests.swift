import AppKit
import Foundation
import Testing
@testable import Notch_Management

// Smart Transfer Shelf — 앱 쪽 연결. 임시 폴더·격리된 UserDefaults·메모리 DB만 쓴다(사용자 트레이·설정·DB를 건드리지 않음).

@MainActor
private struct TrayHarness {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let tray: FileTrayStore
    let bridge: NotchBridgeController

    init() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("smart-tray-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "smart-tray-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        tray = FileTrayStore(saveFolder: root, defaults: defaults)
        bridge = NotchBridgeController(defaults: defaults, destinationRoot: root)
    }

    @discardableResult
    func receive(_ name: String, contents: String = "data") -> URL {
        let url = root.appendingPathComponent("2026-11-02", isDirectory: true).appendingPathComponent(name)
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
private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

@MainActor
@Suite("Smart Transfer Shelf — 수신 파일 목록 (MKV 결함)", .serialized)
struct SmartTrayRegistrationTests {
    @Test("수신이 끝나면 File Tray 화면이 없어도 목록이 갱신된다 — 예전에는 화면의 onChange에만 묶여 있었다")
    func receivedFileAppearsWithoutView() async {
        let h = TrayHarness(); defer { h.cleanup() }
        #expect(h.tray.items.isEmpty)
        h.receive("Spider-Man.2026.mkv")
        h.bridge.fileReceived()
        // follow 전에는 갱신되지 않는다(결함 재현 — 화면 없이 수신 완료 이벤트만 온 상황)
        _ = await waitUntil(0.3) { !h.tray.items.isEmpty }
        #expect(h.tray.items.isEmpty)
        // 수리: 저장소가 직접 구독한다
        h.tray.follow(h.bridge)
        h.receive("second.mkv")
        h.bridge.fileReceived()
        #expect(await waitUntil { h.tray.items.count == 2 })
        #expect(Set(h.tray.items.map(\.name)) == ["Spider-Man.2026.mkv", "second.mkv"])
    }

    @Test("형식 필터 없음 — MKV·ZIP·DOCX·알 수 없는 바이너리·확장자 없는 파일도 모두 목록에 오른다")
    func everyFormatIsListed() {
        let h = TrayHarness(); defer { h.cleanup() }
        let names = ["movie.mkv", "archive.zip", "report.docx", "sheet.xlsx", "doc.pdf", "photo.heic", "blob.bin", "README"]
        names.forEach { h.receive($0) }
        h.tray.scan()
        #expect(Set(h.tray.items.map(\.name)) == Set(names))
    }

    @Test("단위 테스트 모드에서는 기록 DB 파일을 열지 않는다(메모리 DB)")
    func unitTestUsesInMemoryDatabase() {
        #expect(SmartArchiveController.defaultDatabaseURL() == nil)
        #expect(SmartArchiveController.defaultDatabaseURL(mode: .app) != nil)
        let archive = SmartArchiveController()
        #expect(archive.store?.db.url == nil)
    }
}

@MainActor
@Suite("Smart Transfer Shelf — 수신함 · 이력 · 아카이브 연결", .serialized)
struct SmartArchiveControllerTests {
    @Test("스캔마다 수신함 레코드가 맞춰지고, 확인 후 실제 삭제(휴지통)한 파일은 REMOVED로 남는다(수리 2차: 영구 삭제 아님)")
    func inboxSyncAndRemoval() async throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let archive = SmartArchiveController(databaseURL: nil)
        let photo = h.receive("a.jpg")
        h.receive("b.pdf")
        h.tray.scan()
        archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { archive.recordsByPath.count == 2 })
        let item = try #require(h.tray.items.first { $0.name == "a.jpg" })
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        h.tray.trash = { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }
        #expect(h.tray.trashItems([item.id]) == 0)
        #expect(FileManager.default.fileExists(atPath: bin.appendingPathComponent("a.jpg").path))
        let removed = await waitUntil { (try? archive.store?.files(where: "file_name = 'a.jpg'").first?.lifecycle) == .removed }
        #expect(removed)
        #expect(!FileManager.default.fileExists(atPath: photo.path))
    }

    @Test("끝난 전송은 영구 이력에 들어가고 검색된다 — 같은 상태는 한 번만")
    func historyFeed() async throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let archive = SmartArchiveController(databaseURL: nil)
        archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        let url = h.receive("어린이집_소풍.jpg")
        var record = BridgeTransferRecord(direction: .incoming, peerFingerprint: "FP", peerAlias: "Galaxy S25 Ultra",
                                          files: [BridgeTransferFile(fileName: url.lastPathComponent, size: 4, sha256: "ab", path: url.path,
                                                                     mimeType: "image/jpeg")])
        for state in [BridgeTransferState.queued, .transferring, .verifying, .completed] { record.transition(to: state) }
        archive.commitFinished([record])
        archive.commitFinished([record])
        archive.historyQuery.text = "린이집"
        let ok = await waitUntil { archive.historyTotal == 1 }
        #expect(ok)
        #expect(archive.historyEntries.first?.direction == .received)
        #expect(archive.historyEntries.first?.peerAlias == "Galaxy S25 Ultra")
    }

    @Test("승인한 항목만 옮기고 트레이를 다시 읽는다 — 되돌리기로 원래 자리")
    func approveAndUndo() async throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let archive = SmartArchiveController(databaseURL: nil)
        archive.setArchiveRoot(h.root.deletingLastPathComponent().appendingPathComponent("archive-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: archive.archiveRoot) }
        let source = h.receive("kid.jpg", contents: "photo")
        h.tray.scan()
        archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { archive.recordsByPath[ArchivePaths.canonical(source)] != nil })
        let id = try #require(archive.recordsByPath[ArchivePaths.canonical(source)]?.id)
        let folder = archive.archiveRoot.appendingPathComponent("Family/Childcare/2026/2026-11").path
        archive.approve([ArchiveProposalItem(fileID: id, destinationDirectory: folder)])
        #expect(await waitUntil { archive.lastBatch != nil && !archive.isWorking })
        #expect(archive.lastBatch?.moved == 1 && archive.lastBatch?.failures.isEmpty == true)
        #expect(FileManager.default.fileExists(atPath: folder + "/kid.jpg"))
        #expect(await waitUntil { h.tray.items.isEmpty })
        #expect(archive.record(id: id)?.lifecycle == .archived)
        archive.undoLastBatch()
        #expect(await waitUntil { archive.lastBatch?.undone == true && !archive.isWorking })
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(await waitUntil { h.tray.items.count == 1 })
    }

    @Test("아카이브 이동 중에는 기록 삭제·초기화를 막는다")
    func resetBlockedWhileWorking() {
        let archive = SmartArchiveController(databaseURL: nil)
        #expect(archive.resetBlockReason == nil)
        archive.isWorking = true
        #expect(archive.resetBlockReason != nil)
        #expect(archive.deleteHistory(.all) == nil)
        #expect(archive.lastError != nil)
    }
}

@Suite("Smart Transfer Shelf — Galaxy로 보내기 버튼")
struct BridgeSendButtonStateTests {
    private func device(_ alias: String, _ fp: String, trusted: Bool = true, seen: TimeInterval? = 0) -> BridgeDevice {
        BridgeDevice(fingerprint: fp, alias: alias, deviceModel: nil, deviceType: nil, address: "10.0.0.2", port: 53317,
                     lastSeen: seen.map { Date().addingTimeInterval(-$0) }, isTrusted: trusted)
    }

    @Test("Bridge가 꺼져 있으면 버튼도 안내도 없다(기본 꺼짐 — 트레이 화면이 그대로)")
    func hiddenWhenStopped() {
        let state = BridgeSendState.resolve(running: false, trusted: [device("S25", "AAAA")], selectionCount: 2)
        #expect(state.primary == nil && !state.showsNoDeviceHint && !state.enabled)
    }

    @Test("켜져 있지만 신뢰한 기기가 없으면 안내만, 신뢰하지 않은 기기는 대상이 아니다")
    func hintWithoutTrustedDevice() {
        let state = BridgeSendState.resolve(running: true, trusted: [device("Unknown", "BBBB", trusted: false)], selectionCount: 1)
        #expect(state.primary == nil && state.showsNoDeviceHint)
    }

    @Test("선택이 없으면 보이되 비활성, 선택하면 활성 — 온라인 기기가 주 대상, 나머지는 메뉴")
    func enabledWithSelection() {
        let offline = device("Galaxy Tab", "CCCC", seen: 3_600)
        let online = device("Galaxy S25 Ultra", "DDDD", seen: 10)
        let none = BridgeSendState.resolve(running: true, trusted: [offline, online], selectionCount: 0)
        #expect(none.primary?.alias == "Galaxy S25 Ultra" && !none.enabled && none.others.map(\.alias) == ["Galaxy Tab"])
        let some = BridgeSendState.resolve(running: true, trusted: [offline, online], selectionCount: 3)
        #expect(some.enabled)
    }

    @Test("같은 이름의 기기는 지문 앞 4자로 구분한다")
    func duplicateNames() {
        let a = device("Galaxy S25 Ultra", "ABCD1234"), b = device("Galaxy S25 Ultra", "EF567890")
        #expect(BridgeSendState.name(of: a, among: [a, b]) == "Galaxy S25 Ultra (ABCD)")
        #expect(BridgeSendState.name(of: a, among: [a]) == "Galaxy S25 Ultra")
    }
}

// MARK: - v0.1.3 B6: 받은 파일 분리(선반과 다른 폴더)

@MainActor
@Suite("File Tray — 받은 파일 분리(v0.1.3 B6)", .serialized)
struct TrayReceivedLayoutTests {
    /// NotchBridge가 받은 파일처럼: `<저장 폴더>/받은 파일/<날짜>/`에 수신 표시와 함께.
    private func received(_ h: TrayHarness, _ name: String, folder: Bool = false) throws -> URL {
        let day = TrayLayout.receivedDirectory(root: h.root)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let url = day.appendingPathComponent(name, isDirectory: folder)
        if folder {
            try FileManager.default.createDirectory(at: url.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url.appendingPathComponent("sub/inner.txt"))
        } else {
            try Data("x".utf8).write(to: url)
        }
        _ = url.withUnsafeFileSystemRepresentation { p in p.map { setxattr($0, BridgeStaging.originAttribute, "Galaxy", 6, 0, 0) } }
        return url
    }

    @Test("스캔: 받은 파일 폴더 안의 파일·폴더는 항목, '받은 파일' 폴더와 그 날짜 폴더는 항목이 아니다 — 선반 파일과 출처 보기로 나뉜다")
    func scanShowsReceivedItemsButNotLayoutFolders() throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let shelf = h.receive("shelf.txt")                 // 선반(날짜 폴더, 수신 표시 없음)
        let file = try received(h, "from-galaxy.jpg")
        let folder = try received(h, "Pkg", folder: true)
        h.tray.scan()
        let names = Set(h.tray.items.map(\.name))
        #expect(names == ["shelf.txt", "from-galaxy.jpg", "Pkg"], "\(names)")
        #expect(!names.contains(TrayLayout.receivedFolderName))
        #expect(!names.contains(TrayLayout.dateFolderName()))
        let root = h.tray.saveFolderURL
        let receivedNames = Set(h.tray.items.filter { TraySourceScope.received.includes($0, root: root) }.map(\.name))
        let shelfNames = Set(h.tray.items.filter { TraySourceScope.shelf.includes($0, root: root) }.map(\.name))
        #expect(receivedNames == ["from-galaxy.jpg", "Pkg"])
        #expect(shelfNames == ["shelf.txt"])
        _ = (shelf, file, folder)
    }

    @Test("Smart Archive: 받은 파일은 received로 등록되고 '받은 파일'·날짜 폴더는 디렉터리 레코드로 등록되지 않는다")
    func archiveRegistersReceivedFilesNotLayoutDirectories() async throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let archive = SmartArchiveController(databaseURL: nil)
        h.receive("shelf.txt")
        let file = try received(h, "from-galaxy.jpg")
        h.tray.scan()
        archive.attach(tray: h.tray, bridge: h.bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { archive.recordsByPath.count == 2 })
        let record = try #require(archive.recordsByPath[ArchivePaths.canonical(file)])
        #expect(record.source == .received)
        #expect(archive.recordsByPath.values.allSatisfy { !TrayLayout.isReceivedFolderName($0.fileName) && $0.fileName != TrayLayout.dateFolderName() })
    }

    @Test("선반에 다시 올린 받은 파일은 선반 파일이 된다(올린 복사본의 수신 표시를 지움, 원본은 그대로)")
    func reDroppedReceivedFileBecomesShelf() async throws {
        let h = TrayHarness(); defer { h.cleanup() }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("redrop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let src = outside.appendingPathComponent("again.txt")
        try Data("x".utf8).write(to: src)
        _ = src.withUnsafeFileSystemRepresentation { p in p.map { setxattr($0, BridgeStaging.originAttribute, "Galaxy", 6, 0, 0) } }
        h.tray.addFiles([src])
        #expect(await waitUntil { h.tray.items.contains { $0.name == "again.txt" } })
        let item = try #require(h.tray.items.first { $0.name == "again.txt" })
        #expect(item.origin == nil)
        #expect(TraySourceScope.shelf.includes(item, root: h.tray.saveFolderURL))
        #expect(BridgeStaging.origin(of: src) == "Galaxy", "source untouched")
    }
}
