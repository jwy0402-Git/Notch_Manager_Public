import AppKit
import Foundation
import Testing
@testable import Notch_Management

// Smart Backup(v0.1.3 B7) — 앱 쪽 연결. 임시 폴더를 "외장 볼륨"으로 보이게 주입하고(실제 볼륨·NSWorkspace 알림·휴지통을 쓰지 않음),
// 메모리 DB·격리된 UserDefaults만 쓴다(사용자 트레이·보관 위치·archive.sqlite를 건드리지 않음).

private struct FolderTrash: BackupTrash {
    let bin: URL
    func trash(_ url: URL) throws -> URL? {
        let target = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}

@MainActor
private final class BackupHarness {
    let base: URL
    let volumeRoot: URL
    let sources: URL
    let bin: URL
    let suite = "smart-backup-app-\(UUID().uuidString)"
    let defaults: UserDefaults
    let center = NotificationCenter()
    let archiveStore: ArchiveStore
    let volume: BackupVolumeInfo
    var probeProblems: [String] = []
    private(set) var controllers: [SmartBackupController] = []

    init() throws {
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("nmbk-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        base = URL(fileURLWithPath: BackupRealPath.resolve(raw), isDirectory: true)
        volumeRoot = base.appendingPathComponent("TESTVOL", isDirectory: true)
        sources = base.appendingPathComponent("Shelf", isDirectory: true)
        bin = base.appendingPathComponent("Trash", isDirectory: true)
        for dir in [volumeRoot, sources, bin] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        defaults = UserDefaults(suiteName: suite)!
        archiveStore = try ArchiveStore.inMemory()
        volume = BackupVolumeInfo(mountPath: volumeRoot.path, name: "TESTVOL", uuid: "TEST-VOLUME-UUID", fileSystem: "apfs", fileSystemDescription: "APFS",
                                  totalBytes: 1 << 40, availableBytes: 1 << 39, isReadOnly: false, isRemovable: true, isEjectable: true, isInternal: false,
                                  isLocal: true, isRootFileSystem: false, caseSensitive: false, maxFileSize: nil, supportsExclusiveRename: true)
    }

    var env: SmartBackupEnvironment {
        let volume = self.volume
        let problems = probeProblems
        return SmartBackupEnvironment(
            volumes: { [volume] },
            eligibility: { _ in (true, nil) },
            rootEligibility: { _ in (true, nil) },
            volumeInfo: { _ in volume },
            check: { destination, _ in
                let root = BackupRootIdentityStore.rootURL(mountPath: volume.mountPath, relative: destination.rootRelativePath)
                let mounted = FileManager.default.fileExists(atPath: root.path) ? root : nil
                let availability = BackupRootIdentityStore.verify(destination: destination, mountedRoot: mounted)
                return BackupDestinationCheck(availability: availability, root: availability == .offline ? nil : root, volumeChanged: false, message: nil)
            },
            probe: { _, _ in
                BackupCapabilities(writable: problems.isEmpty, canCreateAndRename: true, rereadMatches: true, fullFsync: true, trashSupported: true,
                                   maxFileSize: nil, caseSensitive: false, checkedAt: Date(), problems: problems)
            },
            trash: FolderTrash(bin: bin),
            workspaceCenter: center,
            now: { Date() },
            deviceName: "Test Mac")
    }

    func makeController() -> SmartBackupController {
        let c = SmartBackupController(archiveStore: archiveStore, env: env, defaults: defaults)
        controllers.append(c)
        return c
    }

    var defaultRoot: URL { SmartBackupController.defaultRoot(for: volume) }

    @discardableResult
    func write(_ name: String, _ text: String) -> URL {
        let url = sources.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    func record(_ url: URL) throws -> ArchiveFileRecord {
        let file = ArchiveInboxFile(path: url.path, name: url.lastPathComponent, size: 1, addedAt: Date(), origin: nil, isDirectory: false)
        let r = ArchiveStore.newRecord(for: file)
        try archiveStore.insert(r)
        return r
    }

    /// a·b는 같은 내용(다른 경로), c는 다른 크기. 모음1 = {a, b, c}, 모음2 = {a}(관계없는 모음 — a가 두 번 들어간다).
    func standardSource() throws -> (ids: [String], a: URL) {
        let a = write("a.txt", "same"), b = write("b.txt", "same"), c = write("c.txt", "other!")
        let ra = try record(a), rb = try record(b), rc = try record(c)
        let first = try archiveStore.createCollection(name: "모음1", fileIDs: [ra.id, rb.id, rc.id])
        let second = try archiveStore.createCollection(name: "모음2", fileIDs: [ra.id])
        return ([first.id, second.id], a)
    }

    /// 대상 만들기(확인 포함) → 온라인으로 보일 때까지.
    func connectDestination(_ c: SmartBackupController) async throws -> BackupDestination {
        var candidate: SmartBackupDestinationCandidate?
        c.evaluateDestination(defaultRoot) { candidate = $0 }
        #expect(await waitUntil { candidate != nil })
        var created: Result<BackupDestination, SmartBackupFailure>?
        c.createDestination(try #require(candidate), confirmed: true) { created = $0 }
        #expect(await waitUntil { created != nil })
        let destination = try #require(try? created?.get())
        #expect(await waitUntil { c.selectedDestination?.isOnline == true })
        return destination
    }

    func prepared(_ c: SmartBackupController) async throws -> BackupPreparation {
        c.prepareBackup()
        #expect(await waitUntil { c.job == nil && c.preparation != nil }, "\(String(describing: c.lastError))")
        return try #require(c.preparation)
    }

    func cleanup() {
        controllers.forEach { $0.detach() }
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: base)
    }
}

@MainActor
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

@MainActor
@Suite("Smart Backup — 앱 연결(대상·미리보기·실행·취소·분리·복구) v0.1.3 B7", .serialized)
struct SmartBackupAppTests {
    @Test("선반 머리 줄에 '백업' 영역이 있다(새 최상위 탭이 아니라 File Tray 안)")
    func trayModeIncludesBackup() {
        #expect(TrayMode.allCases.contains(.backup))
        #expect(TrayMode.backup.label == "백업")
        #expect(SmartBackupTab.allCases.map(\.label) == ["백업", "분석", "관리", "복원", "기록"])
    }

    @Test("백업 위치: 평가는 쓰지 않고, 확인 없이는 만들지 않으며, 확인 뒤 루트 id·대상 레코드를 만든다 — 같은 폴더를 다시 고르면 기존 루트에 연결")
    func destinationCreation() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        var candidate: SmartBackupDestinationCandidate?
        c.evaluateDestination(h.defaultRoot) { candidate = $0 }
        #expect(await waitUntil { candidate != nil })
        let found = try #require(candidate)
        #expect(found.canProceed && found.existingIdentity == nil)
        #expect(!FileManager.default.fileExists(atPath: h.defaultRoot.path), "평가는 아무것도 만들지 않는다")

        var refused: Result<BackupDestination, SmartBackupFailure>?
        c.createDestination(found, confirmed: false) { refused = $0 }
        #expect(await waitUntil { refused != nil })
        #expect((try? refused?.get()) == nil)
        #expect(BackupRootIdentityStore.read(at: h.defaultRoot) == nil)

        let destination = try await h.connectDestination(c)
        let identity = try #require(BackupRootIdentityStore.read(at: h.defaultRoot))
        #expect(identity.backupRootID == destination.backupRootID)
        #expect(destination.rootRelativePath == SmartBackupController.defaultRootFolderName)
        #expect(destination.volumeUUID == "TEST-VOLUME-UUID" && destination.bookmark != nil)
        #expect(try c.store?.destinations().count == 1)

        // 같은 폴더 다시 → 덮어쓰지 않고 같은 루트·같은 레코드
        let again = try await h.connectDestination(c)
        #expect(again.id == destination.id && again.backupRootID == destination.backupRootID)
        #expect(try c.store?.destinations().count == 1)
    }

    @Test("쓸 수 없는 매체(능력 검사 실패)는 거부하고 루트 id를 만들지 않는다")
    func unusableDestinationRefused() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        h.probeProblems = ["검사 파일을 쓸 수 없습니다"]
        let c = h.makeController()
        var candidate: SmartBackupDestinationCandidate?
        c.evaluateDestination(h.defaultRoot) { candidate = $0 }
        #expect(await waitUntil { candidate != nil })
        var result: Result<BackupDestination, SmartBackupFailure>?
        c.createDestination(try #require(candidate), confirmed: true) { result = $0 }
        #expect(await waitUntil { result != nil })
        #expect((try? result?.get()) == nil)
        #expect(BackupRootIdentityStore.read(at: h.defaultRoot) == nil)
        #expect(try c.store?.destinations().isEmpty == true)
    }

    @Test("미리보기 수치: 계획 축(새·변경·재사용·복구·건너뜀 = 논리 항목)과 중복 축(고유 콘텐츠 ≤ 고유 원본 ≤ 논리 항목)을 섞지 않는다")
    func previewNumbersConsistent() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        _ = try await h.connectDestination(c)
        let src = try h.standardSource()
        c.source = .collections(src.ids)
        let prep = try await h.prepared(c)
        let p = prep.preview
        #expect(p.logicalEntries == 4)                 // 모음1/a·b·c + 모음2/a
        #expect(p.uniqueSourceFiles == 3)
        #expect(p.duplicateReferences == 1)            // a를 두 모음에서
        #expect(p.sameContentDifferentPath == 1)       // b = a의 내용
        #expect(p.uniqueContent == 2)
        #expect(p.uniqueContent <= p.uniqueSourceFiles && p.uniqueSourceFiles <= p.logicalEntries)
        #expect(p.planAxisConsistent)
        #expect(p.newFiles == 4 && p.alreadyBackedUp == 0 && p.changedFiles == 0)
        #expect(p.estimatedBytesToWrite == prep.plan.bytesToWrite && p.estimatedBytesToWrite == 4 + 4 + 6 + 4)
        #expect(p.inaccessible == 0)
        #expect(prep.canStart)
    }

    @Test("승인 → 실행 → 작업 기록(완료·프로필 스냅샷) 저장, 다시 분석하면 모두 '기존 백업과 동일'")
    func runSavesSession() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        let destination = try await h.connectDestination(c)
        let src = try h.standardSource()
        c.source = .collections(src.ids)
        _ = try await h.prepared(c)
        c.startBackup(approved: false)
        #expect(c.job == nil && c.lastRun == nil, "승인 없이는 시작하지 않는다")
        c.startBackup(approved: true)
        #expect(await waitUntil { c.job == nil && c.lastRun != nil }, "\(String(describing: c.lastError))")
        let run = try #require(c.lastRun)
        #expect(run.session.state == .completed)
        #expect(run.result.copied == 4 || run.result.copied + run.result.reused == 4)
        let sessions = try #require(try c.store?.sessions(kind: .backup))
        #expect(sessions.count == 1)
        #expect(sessions.first?.state == .completed && sessions.first?.profileSnapshot != nil)
        #expect(sessions.first?.destinationID == destination.id && sessions.first?.generationSequence == 1)
        #expect(FileManager.default.fileExists(atPath: h.defaultRoot.appendingPathComponent("Collections/모음1/a.txt").path))

        let again = try await h.prepared(c)
        #expect(again.preview.alreadyBackedUp == 4 && again.preview.newFiles == 0 && again.preview.estimatedBytesToWrite == 0)
    }

    @Test("취소: 작업은 CANCELLED로 끝나고 작업 기록도 CANCELLED")
    func cancelProducesCancelled() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        _ = try await h.connectDestination(c)
        let src = try h.standardSource()
        c.source = .collections(src.ids)
        _ = try await h.prepared(c)
        c.startBackup(approved: true)
        #expect(c.job?.kind == .backup)
        c.cancelJob()
        #expect(await waitUntil { c.job == nil && c.lastRun != nil })
        #expect(c.lastRun?.session.state == .cancelled)
        #expect(c.lastOutcome?.state == .cancelled)
        #expect(try c.store?.sessions(kind: .backup).first?.state == .cancelled)
    }

    @Test("오래된 계획 막기: 미리보기 뒤 원본이 바뀌면 실행하지 않고 새 미리보기(작업 기록·복사 없음)")
    func stalePlanGuard() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        _ = try await h.connectDestination(c)
        let src = try h.standardSource()
        c.source = .collections(src.ids)
        let first = try await h.prepared(c)
        try Data("same — 크기가 바뀐 내용".utf8).write(to: src.a)
        c.startBackup(approved: true)
        #expect(await waitUntil { c.job == nil && c.preparation?.id != first.id && c.preparation != nil })
        #expect(c.preparation?.replannedReason != nil)
        #expect(c.lastRun == nil)
        #expect(try c.store?.sessions(kind: .backup).isEmpty == true)
        #expect(!FileManager.default.fileExists(atPath: h.defaultRoot.appendingPathComponent("Collections").path))
        // 새 미리보기를 승인하면 실행된다
        c.startBackup(approved: true)
        #expect(await waitUntil { c.job == nil && c.lastRun != nil })
        #expect(c.lastRun?.session.state == .completed)
    }

    @Test("작업 중 매체 분리 알림 → 즉시 멈추고 INTERRUPTED(분리 안내), 다른 볼륨의 분리는 무시")
    func unmountInterrupts() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        c.attach(tray: nil)
        _ = try await h.connectDestination(c)
        let src = try h.standardSource()
        c.source = .collections(src.ids)
        _ = try await h.prepared(c)
        c.startBackup(approved: true)
        h.center.post(name: NSWorkspace.didUnmountNotification, object: nil,
                      userInfo: [NSWorkspace.volumeURLUserInfoKey: URL(fileURLWithPath: "/Volumes/OTHER-DISK")])
        #expect(c.cancelToken?.isCancelled == false, "다른 볼륨의 분리는 작업과 무관")
        h.center.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: h.volumeRoot])
        #expect(await waitUntil { c.job == nil && c.lastRun != nil })
        #expect(c.lastRun?.session.state == .interrupted)
        #expect(c.lastOutcome?.state == .interrupted)
        #expect(c.lastError?.contains("분리") == true)
        #expect(try c.store?.sessions(kind: .backup).first?.state == .interrupted)
    }

    @Test("시작 때 복구: 멈춘 작업 기록은 INTERRUPTED로, 연결된 대상의 끝나지 않은 저널은 BackupRecovery로 맞춘다")
    func recoveryAtAttach() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let first = h.makeController()
        let destination = try await h.connectDestination(first)
        let src = try h.standardSource()
        // 앱이 복사 도중 끝난 상황: 확정 이름 바꾸기 직후 멈춤 → 저널만 남는다.
        let snapshot = try BackupSourceResolver(store: h.archiveStore).resolve(BackupSelection(collectionIDs: src.ids))
        var engine = BackupEngine(root: h.defaultRoot, backupRootID: destination.backupRootID)
        engine.faults = BackupFaults(hook: { if $0 == .afterCommitRename { throw BackupSimulatedCrash() } })
        let plan = try engine.plan(snapshot: snapshot)
        #expect(throws: BackupSimulatedCrash.self) { _ = try engine.run(plan, sessionID: "crashed-session", profile: nil) }
        #expect(!BackupJournal.pending(root: h.defaultRoot).isEmpty)
        let store = try #require(first.store)
        try store.save(BackupSessionRecord(id: "crashed-session", kind: .backup, profileID: nil, profileRevision: nil, profileSnapshot: nil,
                                           destinationID: destination.id, backupRootID: destination.backupRootID, generationSequence: nil,
                                           state: .copying, startedAt: Date(), completedAt: nil))

        let restarted = h.makeController()
        restarted.attach(tray: nil)
        #expect(await waitUntil { restarted.recoveryReports[destination.id] != nil }, "\(String(describing: restarted.notice)) \(String(describing: restarted.lastError))")
        #expect(restarted.recoveryReports[destination.id]?.recoveredSessions == ["crashed-session"])
        #expect((restarted.recoveryReports[destination.id]?.committedRecovered ?? 0) >= 1)
        #expect(BackupJournal.pending(root: h.defaultRoot).isEmpty)
        #expect(try store.sessions(kind: .backup).first { $0.id == "crashed-session" }?.state == .interrupted)
        #expect(restarted.notice?.contains("복구") == true)
    }

    /// 백업 한 번 끝낸 상태.
    private func backedUp(_ h: BackupHarness) async throws -> SmartBackupController {
        let c = h.makeController()
        _ = try await h.connectDestination(c)
        c.source = .collections(try h.standardSource().ids)
        _ = try await h.prepared(c)
        c.startBackup(approved: true)
        #expect(await waitUntil { c.job == nil && c.lastRun?.session.state == .completed })
        return c
    }

    @Test("분석 → 관리: 관리형 루트의 매니페스트가 모르는 사본만 '안전 후보', 승인 없이는 실행 안 함, 승인하면 휴지통(주입)으로 · 정리 기록")
    func auditAndCleanupFlow() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = try await backedUp(h)
        let stray = h.defaultRoot.appendingPathComponent("Files/stray-copy.txt")
        try FileManager.default.createDirectory(at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("other!".utf8).write(to: stray)      // c.txt와 같은 내용, 매니페스트는 모름
        c.startAudit(root: h.defaultRoot)
        #expect(await waitUntil { c.job == nil && c.audit != nil }, "\(String(describing: c.lastError))")
        let audit = try #require(c.audit)
        #expect(audit.summary.managed)
        #expect(c.cleanupCandidates.map(\.item.path) == [stray.path], "\(c.cleanupCandidates.map(\.item.path))")
        #expect(!c.protectedDuplicates.isEmpty)
        #expect(!c.cleanupCandidates.contains { c.protectedDuplicates.map(\.id).contains($0.id) }, "안전 후보와 보호됨은 겹치지 않는다")
        #expect(try c.store?.sessions(kind: .audit).first?.state == .completed)

        c.previewCleanup(paths: [stray.path])
        #expect(await waitUntil { c.job == nil && c.cleanupPreview != nil })
        let preview = try #require(c.cleanupPreview)
        #expect(preview.executableCount == 1 && preview.expectedFreedBytes == 0)
        c.executeCleanup(approved: false)
        #expect(FileManager.default.fileExists(atPath: stray.path), "승인 없이는 옮기지 않는다")
        c.executeCleanup(approved: true)
        #expect(await waitUntil { c.job == nil && c.cleanupOutcome != nil }, "\(String(describing: c.lastError))")
        #expect(!FileManager.default.fileExists(atPath: stray.path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: h.bin.path)).count == 1, "주입한 휴지통으로만")
        #expect(c.cleanupOutcome?.entries.filter { $0.state == .trashed }.count == 1)
        #expect(c.auditStale)
        #expect(try c.store?.sessions(kind: .cleanup).first?.itemsCopied == 1)
        #expect(FileManager.default.fileExists(atPath: h.defaultRoot.appendingPathComponent("Collections/모음1/c.txt").path), "추적 사본은 그대로")
    }

    @Test("복원: 매체만으로 목록 → 세대 전체 미리보기(새 별도 폴더) → 승인 → SHA-256 확인 복원 · 복원 기록, 검증은 모두 정상")
    func restoreAndVerifyFlow() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = try await backedUp(h)
        c.openRestoreRoot(h.defaultRoot)
        #expect(await waitUntil { c.restoreCatalog != nil && c.restoreTree != nil }, "\(String(describing: c.lastError))")
        #expect(c.restoreGeneration == 1 && c.restoreCatalog?.generations.first?.complete == true)
        let target = h.base.appendingPathComponent("RestoreHere", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        #expect(!c.restoreTargetsTray(target))
        c.planRestore(selection: .generation, destination: target, collision: .separateFolder)
        #expect(await waitUntil { c.job == nil && c.restorePlan != nil })
        let plan = try #require(c.restorePlan)
        #expect(plan.fileCount == 4 && plan.createsRestoreRoot && plan.blockingProblems.isEmpty)
        c.runRestore(approved: true, reconstruct: true)
        #expect(c.restoreResult == nil && c.lastError?.contains("File Tray") == true, "선반 밖이면 모음 구조 복원을 거부")
        c.runRestore(approved: true, reconstruct: false)
        #expect(await waitUntil { c.job == nil && c.restoreResult != nil }, "\(String(describing: c.lastError))")
        let result = try #require(c.restoreResult)
        #expect(result.state == .completed && result.restored.count == 4)
        #expect(FileManager.default.fileExists(atPath: result.restoreRoot.appendingPathComponent("Collections/모음2/a.txt").path))
        #expect(try c.store?.sessions(kind: .restore).first?.state == .completed)

        c.verifyBackup(root: h.defaultRoot)
        #expect(await waitUntil { c.job == nil && c.verification != nil })
        #expect(c.verification?.ok == c.verification?.checked && c.verification?.missing.isEmpty == true)
    }

    @Test("취소된(불완전) 세대 뒤 다음 분석 — 이미 검증된 항목은 '기존 백업과 동일'이어야 한다(§15.4)")
    func planAfterCancelledGeneration() async throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = try await backedUp(h)
        _ = try await h.prepared(c)
        c.startBackup(approved: true)
        c.cancelJob()
        #expect(await waitUntil { c.job == nil && c.lastRun?.session.state == .cancelled })
        let after = try await h.prepared(c)
        // 수정됨(B7): 계획은 모든 세대를 겹친 가장 최근 항목을 보고, 항목 없는 취소 세대는 만들지 않는다.
        #expect(after.preview.alreadyBackedUp == 4)
    }

    @Test("복원 기본 세대 = 가장 최근의 완전한 세대(일부 세대는 건너뜀), 완전한 세대가 없으면 가장 최근 세대")
    func defaultRestoreGeneration() {
        func info(_ n: Int, complete: Bool, available: Bool = true) -> BackupRestoreGenerationInfo {
            BackupRestoreGenerationInfo(sequence: n, generationID: "g\(n)", createdAt: Date(), complete: complete, entryCount: 1, totalBytes: 1, fileAvailable: available)
        }
        func catalog(_ g: [BackupRestoreGenerationInfo]) -> BackupRestoreCatalog {
            BackupRestoreCatalog(root: URL(fileURLWithPath: "/tmp/x"), backupRootID: "r", manifest: BackupManifestStore.empty(rootID: "r", now: Date()),
                                 manifestRecoveredFrom: nil, generations: g, warnings: [])
        }
        #expect(SmartBackupController.defaultRestoreGeneration(catalog([info(3, complete: false), info(2, complete: true), info(1, complete: true)])) == 2)
        #expect(SmartBackupController.defaultRestoreGeneration(catalog([info(2, complete: true, available: false), info(1, complete: false)])) == 1)
        #expect(SmartBackupController.defaultRestoreGeneration(catalog([])) == nil)
    }

    @Test("선반 선택 → 원본: 등록된 파일·폴더 레코드만, 등록 안 된 항목 수를 센다")
    func traySelectionSource() throws {
        let h = try BackupHarness(); defer { h.cleanup() }
        let c = h.makeController()
        #expect(c.isAvailable)
        c.source = .traySelection(fileIDs: ["f1"], folderIDs: ["d1"], unregistered: 2)
        #expect(c.source?.selection == BackupSelection(fileIDs: ["f1"], folderIDs: ["d1"], collectionIDs: []))
        // 컨트롤러 없이(저장소 없음) 만들면 쓸 수 없다고 보인다
        let none = SmartBackupController(archiveStore: nil, env: h.env, defaults: h.defaults)
        #expect(!none.isAvailable)
    }
}
