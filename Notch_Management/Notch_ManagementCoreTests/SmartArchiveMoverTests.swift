import Foundation
import Testing

// Smart Archive 안전 이동 — 실제 임시 폴더로 검증한다. 다른 볼륨은 hdiutil 희소 디스크 이미지(256MB, -nobrowse)로 만든다.

private struct MoverSandbox {
    let root = ArchiveFixtures.tempDir("mover")
    let store: ArchiveStore
    let mover: ArchiveMover
    var tray: URL { root.appendingPathComponent("tray", isDirectory: true) }
    var archive: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    init() throws {
        store = try ArchiveStore.inMemory()
        mover = ArchiveMover(store: store)
    }

    /// 수신함에 파일을 만들고 등록한다.
    func add(_ name: String, contents: String = UUID().uuidString) throws -> ArchiveFileRecord {
        let url = ArchiveFixtures.write(contents, to: tray.appendingPathComponent(name))
        try store.syncInbox([ArchiveFixtures.inbox(url.path, size: Int64(contents.utf8.count))], root: tray.path)
        return try #require(try store.file(atPath: url.path))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private func simulateCrash(at target: ArchiveFaultPoint) -> (ArchiveFaultPoint) throws -> Void {
    { point in if point == target { throw ArchiveFaultSimulation(point: point) } }
}

@Suite("Smart Archive — 안전 이동")
struct SmartArchiveMoverTests {
    @Test("같은 볼륨 — 이름 바꾸기로 옮기고 위치·Bookmark·이력 상태를 갱신한다")
    func sameVolumeMove() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        let record = try box.add("kid.jpg", contents: "photo")
        let destination = box.archive.appendingPathComponent("Family/Childcare/2026/2026-10").path
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: destination)])[0]
        #expect(outcome.error == nil)
        let moved = try #require(try box.store.file(id: record.id))
        #expect(moved.lifecycle == .archived && moved.archivePath == destination + "/kid.jpg" && moved.currentPath == moved.archivePath)
        #expect(moved.bookmark != nil && moved.locationStatus == .verified && moved.originalPath == record.currentPath)
        #expect(!FileManager.default.fileExists(atPath: record.currentPath!))
        #expect(try String(contentsOfFile: destination + "/kid.jpg", encoding: .utf8) == "photo")
        let op = try #require(try box.store.operations().first)
        #expect(op.state == .committed && op.crossVolume == false && op.tempPath == nil)
    }

    @Test("이름이 겹치면 덮어쓰지 않고 (1)을 붙인다")
    func collisionKeepsBoth() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        let existing = ArchiveFixtures.write("old", to: box.archive.appendingPathComponent("a.jpg"))
        let record = try box.add("a.jpg", contents: "new")
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.destination == box.archive.appendingPathComponent("a (1).jpg").path)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "old")
    }

    @Test("Undo — 원래 자리로 돌리고, 원래 자리에 다른 파일이 있으면 덮어쓰지 않는다")
    func undo() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        let a = try box.add("a.jpg"), b = try box.add("b.jpg")
        let batch = UUID().uuidString
        _ = box.mover.archive([ArchiveMoveRequest(fileID: a.id, destinationDirectory: box.archive.path),
                               ArchiveMoveRequest(fileID: b.id, destinationDirectory: box.archive.path)], batchID: batch)
        #expect(try box.store.lastUndoableBatch() == batch)
        ArchiveFixtures.write("someone else", to: URL(fileURLWithPath: b.currentPath!))   // b의 원래 자리를 다른 파일이 차지
        let outcomes = box.mover.undo(batchID: batch)
        #expect(outcomes.first { $0.fileID == a.id }?.error == nil)
        #expect(outcomes.first { $0.fileID == b.id }?.error == .destinationOccupied(b.currentPath!))
        let restored = try #require(try box.store.file(id: a.id))
        #expect(restored.lifecycle == .registered && restored.currentPath == a.currentPath && restored.archivePath == nil)
        #expect(try box.store.file(id: b.id)?.lifecycle == .archived)
        #expect(try String(contentsOfFile: b.currentPath!, encoding: .utf8) == "someone else")
        #expect(box.mover.undo(batchID: batch).allSatisfy { $0.fileID != a.id })   // 이미 되돌린 항목은 다시 안 함
    }

    @Test("다른 볼륨 경로 — 임시 복사 → SHA-256 검증 → 확정 → DB 갱신 → 원본 정리")
    func crossVolumePath() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        let record = try box.add("clip.mov", contents: String(repeating: "v", count: 4096))
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.error == nil)
        let op = try #require(try box.store.operations().first)
        #expect(op.crossVolume && op.state == .committed && op.expectedSHA != nil)
        #expect(!FileManager.default.fileExists(atPath: op.tempPath!))
        #expect(!FileManager.default.fileExists(atPath: record.currentPath!))
        #expect(try box.store.file(id: record.id)?.sha256 == op.expectedSHA)
    }

    @Test("목적지 공간이 부족하면 복사하지 않고 원본을 남긴다")
    func insufficientSpace() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        box.mover.capacity = { _ in 1024 }
        let record = try box.add("big.mov")
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0]
        guard case .insufficientSpace = outcome.error else { Issue.record("expected insufficientSpace, got \(String(describing: outcome.error))"); return }
        #expect(FileManager.default.fileExists(atPath: record.currentPath!))
        #expect(try box.store.file(id: record.id)?.lifecycle == .registered)
        #expect(try box.store.operations().first?.state == .failed)
    }

    @Test("복사본 해시가 다르면 원본을 지우지 않는다")
    func checksumMismatch() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        var record = try box.add("a.jpg")
        record.sha256 = String(repeating: "0", count: 64)   // 기록된 해시와 실제가 다름
        try box.store.update(record)
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.error == .checksumMismatch)
        #expect(FileManager.default.fileExists(atPath: record.currentPath!))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: box.archive.path)) ?? []
        #expect(leftovers.allSatisfy { !$0.hasSuffix(".part") })
    }

    @Test("단계마다 앱이 꺼져도 재시작 복구가 원본을 지키거나 끝까지 진행한다", arguments: ArchiveFaultPoint.allCases)
    func recoveryAfterCrash(point: ArchiveFaultPoint) throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        let crossVolume = point != .afterRename
        box.mover.sameVolume = { _, _ in !crossVolume }
        let record = try box.add("photo.jpg", contents: "payload-\(point.rawValue)")
        box.mover.fault = simulateCrash(at: point)
        _ = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])
        #expect(try box.store.hasActiveOperations())   // 앱이 꺼진 시점 — 저널에 끝나지 않은 작업이 남는다
        // 재시작: 새 mover(결함 없음)가 저널을 읽는다
        let restarted = ArchiveMover(store: box.store)
        restarted.sameVolume = box.mover.sameVolume
        _ = restarted.recover()
        let after = try #require(try box.store.file(id: record.id))
        let op = try #require(try box.store.operations().first)
        let source = record.currentPath!
        let destination = box.archive.appendingPathComponent("photo.jpg").path
        switch point {
        case .afterPlan, .afterCopy:
            // 복사·검증 전 — 원본 그대로, 수신함으로 복귀, 임시 파일 없음
            #expect(op.state == .failed && after.lifecycle == .registered && after.currentPath == source)
            #expect(FileManager.default.fileExists(atPath: source) && !FileManager.default.fileExists(atPath: destination))
        default:
            // 이름 바꾸기·검증·확정 이후 — 끝까지 진행
            #expect(op.state == .committed && after.lifecycle == .archived && after.currentPath == destination)
            #expect(!FileManager.default.fileExists(atPath: source))
            #expect(try String(contentsOfFile: destination, encoding: .utf8) == "payload-\(point.rawValue)")
        }
        let parts = (try? FileManager.default.contentsOfDirectory(atPath: box.archive.path))?.filter { $0.hasSuffix(".part") } ?? []
        #expect(parts.isEmpty)
        #expect(try !box.store.hasActiveOperations())
    }

    @Test("DB 갱신 실패 — 목적지가 확정됐으면 저널에 남기고 복구가 위치를 갱신한다")
    func databaseUpdateFailure() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        box.mover.sameVolume = { _, _ in false }
        struct DBDown: Error {}
        box.mover.fault = { point in if point == .afterFinalize { throw DBDown() } }
        let record = try box.add("a.jpg", contents: "abc")
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0]
        #expect(outcome.error != nil)
        #expect(try box.store.operations().first?.state == .finalized)
        #expect(FileManager.default.fileExists(atPath: record.currentPath!))   // 원본은 아직 지우지 않았다
        _ = ArchiveMover(store: box.store).recover()
        #expect(try box.store.operations().first?.state == .committed)
        #expect(try box.store.file(id: record.id)?.lifecycle == .archived)
        #expect(!FileManager.default.fileExists(atPath: record.currentPath!))
    }

    @Test("수신함 상태가 아니거나 원본이 없으면 옮기지 않는다")
    func guards() throws {
        let box = try MoverSandbox(); defer { box.cleanup() }
        let record = try box.add("a.jpg")
        try FileManager.default.removeItem(atPath: record.currentPath!)
        #expect(box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.path)])[0].error
                == .sourceMissing(record.currentPath!))
        #expect(box.mover.archive([ArchiveMoveRequest(fileID: "nope", destinationDirectory: box.archive.path)])[0].error == .fileNotFound)
    }
}

// MARK: - 실제 다른 볼륨 (hdiutil)

private final class DiskImage {
    let mountPoint: URL
    private let image: URL

    init?(sizeMB: Int = 256) {
        let base = ArchiveFixtures.tempDir("volume")
        image = base.appendingPathComponent("test.sparseimage")
        mountPoint = base.appendingPathComponent("mnt", isDirectory: true)
        guard Self.run(["create", "-size", "\(sizeMB)m", "-fs", "APFS", "-volname", "NMArchiveTest", "-type", "SPARSE", image.path]),
              (try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)) != nil,
              Self.run(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path, image.path]) else { return nil }
    }

    func detach() { _ = Self.run(["detach", mountPoint.path, "-force"]) }

    func reattach() -> Bool { Self.run(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path, image.path]) }

    func destroy() {
        detach()
        try? FileManager.default.removeItem(at: image.deletingLastPathComponent())
    }

    @discardableResult
    static func run(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

@Suite("Smart Archive — 실제 다른 볼륨·위치 추적 (디스크 이미지)", .serialized)
struct SmartArchiveVolumeTests {
    @Test("다른 볼륨으로 옮긴 뒤 바깥 이름 변경·이동을 Bookmark로 따라가고, 분리하면 STORAGE_OFFLINE(삭제 아님)")
    func crossVolumeAndTracking() throws {
        guard let disk = DiskImage() else {
            Issue.record("hdiutil 디스크 이미지를 만들 수 없음")
            return
        }
        defer { disk.destroy() }
        let box = try MoverSandbox(); defer { box.cleanup() }
        let record = try box.add("trip.jpg", contents: String(repeating: "x", count: 100_000))
        let destination = disk.mountPoint.appendingPathComponent("Archive/2026").path
        #expect(!ArchiveVolumes.isSameVolume(URL(fileURLWithPath: record.currentPath!), disk.mountPoint))
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: destination)])[0]
        try #require(outcome.error == nil, "\(String(describing: outcome.error))")
        let op = try #require(try box.store.operations().first)
        #expect(op.crossVolume && op.state == .committed)
        var archived = try #require(try box.store.file(id: record.id))
        #expect(archived.volumeUUID != nil && archived.bookmark != nil && !FileManager.default.fileExists(atPath: record.currentPath!))

        // 바깥에서 이름 변경 + 다른 폴더로 이동 → Bookmark가 따라간다
        let renamed = disk.mountPoint.appendingPathComponent("Moved/renamed.jpg")
        try FileManager.default.createDirectory(at: renamed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: archived.currentPath!, toPath: renamed.path)
        let followed = ArchiveLocator.check(path: archived.currentPath, bookmark: archived.bookmark, volumeUUID: archived.volumeUUID,
                                            mounted: ArchiveVolumes.mountedUUIDs())
        #expect(followed.status == .updated)
        #expect(followed.path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == renamed.resolvingSymlinksInPath().path)

        // 디스크 분리 → 오프라인(삭제로 보지 않는다)
        archived.currentPath = followed.path
        disk.detach()
        let offline = ArchiveLocator.check(path: archived.currentPath, bookmark: archived.bookmark, volumeUUID: archived.volumeUUID,
                                           mounted: ArchiveVolumes.mountedUUIDs())
        #expect(offline.status == .offline)

        // 다시 연결 → 확인됨, 그다음 실제 삭제 → FILE_MISSING
        #expect(disk.reattach())
        let back = ArchiveLocator.check(path: archived.currentPath, bookmark: archived.bookmark, volumeUUID: archived.volumeUUID,
                                        mounted: ArchiveVolumes.mountedUUIDs())
        #expect(back.status == .verified || back.status == .updated)
        try FileManager.default.removeItem(at: renamed)
        let missing = ArchiveLocator.check(path: archived.currentPath, bookmark: archived.bookmark, volumeUUID: archived.volumeUUID,
                                           mounted: ArchiveVolumes.mountedUUIDs())
        #expect(missing.status == .missing)
    }
}
