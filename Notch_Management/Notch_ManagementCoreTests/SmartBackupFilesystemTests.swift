import Foundation
import Testing

// Smart Backup 엔진 — 실제 파일시스템 통합 시험(지시서 Gate E/F, §8·§15). 원본은 부트 볼륨(APFS) 임시 폴더,
// 대상은 hdiutil 디스크 이미지(APFS·exFAT·FAT32). 사용자 데이터를 쓰지 않고, 이미지는 시험마다 만들어 반드시 분리한다.

private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private extension BackupDiskImage.Format {
    /// 볼륨 이름 꼬리(FAT 볼륨 이름은 대문자 11자 이내).
    var tag: String {
        switch self {
        case .apfs: return "A"
        case .exfat: return "X"
        case .fat32: return "F"
        }
    }
}

private struct PreparedRoot {
    var root: URL
    var identity: BackupRootIdentity
    var destination: BackupDestination
    var volume: BackupVolumeInfo
    var engine: BackupEngine { BackupEngine(root: root, backupRootID: identity.backupRootID, maxFileSize: volume.maxFileSize) }
}

private enum FSFixture {
    static let mib = 1 << 20

    static func item(_ url: URL, logical: String) -> BackupSourceItem {
        BackupSourceItem(sourceRecordID: nil, sourceType: .file, sourcePath: url.path, logicalPath: logical, collectionIDs: [],
                         originalRelativePath: nil, fingerprint: BackupFileIO.fingerprint(of: url)!)
    }

    static func snapshot(_ items: [BackupSourceItem], empty: [String] = []) -> BackupSourceSnapshot {
        BackupSourceSnapshot(id: UUID().uuidString, createdAt: Date(), items: items, emptyDirectories: empty, excluded: [], collections: [])
    }

    static func record(_ store: ArchiveStore, _ url: URL, directory: Bool = false) throws -> ArchiveFileRecord {
        let file = ArchiveInboxFile(path: url.path, name: url.lastPathComponent, size: 1, addedAt: Date(), origin: nil, isDirectory: directory)
        let record = ArchiveStore.newRecord(for: file)
        try store.insert(record)
        return record
    }

    /// 이미지 위에 백업 루트를 만든다: 능력 검사 → 루트 id 파일 → 대상 레코드.
    /// 경로는 시험마다 다르게 — 동시에 만든 exFAT 이미지는 UUID가 같을 수 있어(포맷 시각으로 합성) 다른 시험의 루트를 UUID로 찾지 않게.
    static func prepareRoot(on disk: BackupDiskImage, relative: String = "백업/NotchManager_Backup-\(UUID().uuidString.prefix(8))") throws -> PreparedRoot {
        guard let volume = BackupVolumes.info(for: disk.mountURL) else { throw BackupError.io("볼륨 정보 없음: \(disk.mountURL.path)") }
        let root = BackupRootIdentityStore.rootURL(mountPath: disk.mountURL.path, relative: relative)
        let caps = BackupCapabilityProbe.probe(root: root, volume: volume)
        guard caps.isUsable else { throw BackupError.io("능력 검사 실패: \(caps.problems)") }
        let identity = try BackupRootIdentityStore.create(at: root, volumeUUID: volume.uuid, createdBy: "SmartBackupFilesystemTests")
        let destination = BackupRootIdentityStore.makeDestination(root: root, identity: identity, volume: volume, capabilities: caps)
        return PreparedRoot(root: root, identity: identity, destination: destination, volume: volume)
    }

    /// 희소가 아닌 무작위 내용 파일(1MiB 무작위 블록 + 블록마다 다른 머리 8바이트).
    static func randomFile(at url: URL, mebibytes: Int) throws -> URL {
        var block = [UInt8](repeating: 0, count: mib)
        arc4random_buf(&block, block.count)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw BackupError.io("파일 생성 실패") }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        for index in 0..<mebibytes {
            withUnsafeBytes(of: UInt64(index).littleEndian) { block.replaceSubrange(0..<8, with: $0) }
            try handle.write(contentsOf: block)
        }
        return url
    }

    static func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    static func bump(_ url: URL, _ text: String) {
        BackupTestSupport.write(text, to: url)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
    }

    static func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
        let start = ProcessInfo.processInfo.systemUptime
        let value = try body()
        return (value, ProcessInfo.processInfo.systemUptime - start)
    }

    static func ms(_ seconds: Double) -> String { String(format: "%.0fms", seconds * 1000) }

    /// 거르지 않은 목록에서 AppleDouble(`._*`)·임시(`.nmbk-*`) 항목.
    static func appleDouble(in root: URL) -> [String] {
        BackupTestSupport.listAll(root).filter { ($0 as NSString).lastPathComponent.hasPrefix("._") }
    }

    static func tempLeftovers(in root: URL) -> [String] {
        BackupTestSupport.listAll(root).filter { ($0 as NSString).lastPathComponent.hasPrefix(BackupLayout.tempPrefix) }
    }

    static func normalization(_ name: String) -> String {
        if name.unicodeScalars.allSatisfy(\.isASCII) { return "ASCII" }
        if BridgeFolderPath.sameScalars(name, name.precomposedStringWithCanonicalMapping) { return "NFC" }
        return BridgeFolderPath.sameScalars(name, name.decomposedStringWithCanonicalMapping) ? "NFD" : "mixed"
    }

    static func cleanVerification(_ report: BackupVerificationReport, objects: Int) -> Bool {
        report.checked == objects && report.ok == objects && report.missing.isEmpty && report.corrupted.isEmpty
            && report.untracked.isEmpty && report.missingGenerations.isEmpty
    }
}

@Suite("Smart Backup 엔진 — 실제 파일시스템(APFS·exFAT·FAT32 디스크 이미지)", .serialized)
struct SmartBackupFilesystemTests {
    // MARK: (1)(2)(3) 트리 백업 · 다시 실행 재사용 · 바뀐 원본은 Versions/

    @Test("트리 백업(NFD·긴 한글·정리 필요 이름·대소문자 겹침·빈 폴더·숨김) → 이름·전체 해시·AppleDouble 없음, 다시 실행은 전부 재사용, 바뀐 원본은 Versions/로",
          arguments: BackupDiskImage.Format.allCases)
    func treeBackupIncrementalAndVersioning(format: BackupDiskImage.Format) throws { try BackupTestSupport.exclusiveDiskImages { try treeBackupIncrementalAndVersioningBody(format: format) } }

    private func treeBackupIncrementalAndVersioningBody(format: BackupDiskImage.Format) throws {
        guard let disk = BackupDiskImage.make(format, name: "NBFT\(format.tag)", sizeMB: 160) else { return }
        defer { disk.destroy() }
        let src = BackupTestSupport.tempDir("fs-src"); defer { BackupTestSupport.remove(src) }
        let longName = String(repeating: "가", count: 120) + ".txt"
        // (원본 상대 경로, 내용, 기대 논리 경로)
        let files: [(String, String, String)] = [
            ("Tree/" + "가족 사진.jpg".decomposedStringWithCanonicalMapping, "photo", "Files/Tree/가족 사진.jpg"),
            ("Tree/" + longName, "long korean", "Files/Tree/" + longName),
            ("Tree/a:b.txt", "colon v1", "Files/Tree/a_b.txt"),
            ("Tree/a?b.txt", "question", "Files/Tree/a_b (1).txt"),
            ("Tree/trailing.", "trailing dot", "Files/Tree/trailing"),
            ("Tree/con.txt", "reserved", "Files/Tree/_con.txt"),
            ("Tree/.hidden", "hidden", "Files/Tree/.hidden"),
            ("Tree/하위/깊은 파일.txt", "deep", "Files/Tree/하위/깊은 파일.txt"),
            ("One/A.txt", "upper", "Files/A.txt"),
            ("Two/a.txt", "lower", "Files/a (1).txt"),
        ]
        for (relative, text, _) in files { BackupTestSupport.write(text, to: src.appendingPathComponent(relative)) }
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Tree/빈 폴더"), withIntermediateDirectories: true)
        let photo = src.appendingPathComponent(files[0].0)
        #expect(setxattr(photo.path, "com.notchmanager.test", "v", 1, 0, 0) == 0)   // 데이터만 복사하는지(AppleDouble이 생기지 않는지) 보려고

        let store = try ArchiveStore.inMemory()
        let upper = try FSFixture.record(store, src.appendingPathComponent("One/A.txt"))
        let lower = try FSFixture.record(store, src.appendingPathComponent("Two/a.txt"))
        let tree = try FSFixture.record(store, src.appendingPathComponent("Tree"), directory: true)
        let selection = BackupSelection(fileIDs: [upper.id, lower.id], folderIDs: [tree.id])
        let resolver = BackupSourceResolver(store: store)
        let prepared = try FSFixture.prepareRoot(on: disk)
        let engine = prepared.engine
        let root = prepared.root

        // (1) 첫 백업
        let snapshot1 = try resolver.resolve(selection)
        #expect(Set(snapshot1.items.map(\.logicalPath)) == Set(files.map(\.2)), "\(snapshot1.items.map(\.logicalPath).sorted())")
        #expect(snapshot1.items.allSatisfy { BridgeFolderPath.sameScalars($0.logicalPath, $0.logicalPath.precomposedStringWithCanonicalMapping) })
        #expect(snapshot1.emptyDirectories == ["Files/Tree/빈 폴더"])
        let plan1 = try engine.plan(snapshot: snapshot1)
        #expect(plan1.newCount == files.count && plan1.blockingProblems.isEmpty)
        let (first, firstTime) = try FSFixture.timed { try engine.run(plan1, sessionID: "first", profile: nil) }
        #expect(first.state == .completed && first.copied == files.count && first.failed.isEmpty, "\(first.failed)")

        let filesDir = root.appendingPathComponent(BackupLayout.filesFolder)
        let expectedOnDisk = Set(files.map { String($0.2.dropFirst("Files/".count)) } + ["Tree", "Tree/하위", "Tree/빈 폴더"])
        #expect(Set(BackupTestSupport.listAll(filesDir)) == expectedOnDisk, "\(BackupTestSupport.listAll(filesDir))")
        for (relative, _, logical) in files {
            let copy = root.appendingPathComponent(logical)
            #expect((try? Data(contentsOf: copy)) == (try? Data(contentsOf: src.appendingPathComponent(relative))), "\(logical)")
        }
        let rawKorean = (try? FileManager.default.contentsOfDirectory(atPath: filesDir.appendingPathComponent("Tree").path))?
            .first { $0.hasSuffix("사진.jpg") } ?? "?"
        #expect(getxattr(root.appendingPathComponent(files[0].2).path, "com.notchmanager.test", nil, 0, 0, 0) < 0)
        #expect(FSFixture.appleDouble(in: root).isEmpty, "\(FSFixture.appleDouble(in: root))")
        let report1 = try BackupVerifier.verify(root: root, fullHash: true, write: false)
        #expect(FSFixture.cleanVerification(report1, objects: files.count), "\(report1)")

        // (2) 바뀌지 않은 원본으로 다시 실행 → 모두 재사용(대상 수정 시각 정밀도와 무관 — 원본 지문끼리만 비교)
        let plan2 = try engine.plan(snapshot: try resolver.resolve(selection))
        #expect(plan2.reuseCount == files.count && plan2.bytesToWrite == 0)
        let (second, secondTime) = try FSFixture.timed { try engine.run(plan2, sessionID: "second", profile: nil) }
        #expect(second.state == .completed && second.copied == 0 && second.reused == files.count)

        // (3) 원본 하나가 바뀜 → 이전 버전은 Versions/로, 세대 1은 계속 이전 내용을 가리킨다
        FSFixture.bump(src.appendingPathComponent("Tree/a:b.txt"), "colon v2")
        let plan3 = try engine.plan(snapshot: try resolver.resolve(selection))
        #expect(plan3.changedCount == 1 && plan3.reuseCount == files.count - 1)
        let (third, thirdTime) = try FSFixture.timed { try engine.run(plan3, sessionID: "third", profile: nil) }
        #expect(third.state == .completed && third.copied == 1 && third.displaced == 1)
        #expect(FSFixture.read(root.appendingPathComponent("Files/Tree/a_b.txt")) == "colon v2")
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        #expect(manifest.generations.map(\.sequence) == [1, 2, 3] && manifest.generations.allSatisfy(\.complete))
        let generation1 = try BackupManifestStore.loadGeneration(root: root, sequence: 1)
        let oldEntry = try #require(generation1.entries.first { $0.logicalPath == "Files/Tree/a_b.txt" })
        let oldObject = try #require(manifest.objects[oldEntry.objectID])
        #expect(oldObject.physicalPath.hasPrefix(BackupLayout.versionsFolder + "/"), "\(oldObject.physicalPath)")
        #expect(FSFixture.read(root.appendingPathComponent(oldObject.physicalPath)) == "colon v1")
        let report3 = try BackupVerifier.verify(root: root, fullHash: true, write: false)
        #expect(FSFixture.cleanVerification(report3, objects: files.count + 1), "\(report3)")
        #expect(FSFixture.appleDouble(in: root).isEmpty && FSFixture.tempLeftovers(in: root).isEmpty)
        #expect(BackupJournal.pending(root: root).isEmpty)
        print("[SmartBackupFS] \(format.rawValue): first \(first.copied) files \(FSFixture.ms(firstTime)) · second reuse \(second.reused) \(FSFixture.ms(secondTime))"
              + " · versioned \(FSFixture.ms(thirdTime)) · fsyncFallbacks first=\(first.fsyncFallbacks) third=\(third.fsyncFallbacks)"
              + " · on-disk Korean name \(FSFixture.normalization(rawKorean))")
    }

    // MARK: (4) FAT32 4GiB 한도

    @Test("FAT32: 4GiB+1 희소 원본은 계획에서 too-large-for-destination으로 건너뛰고, 실행은 실패 항목으로 보고, 아무것도 쓰지 않는다")
    func fat32TooLarge() throws { try BackupTestSupport.exclusiveDiskImages { try fat32TooLargeBody() } }

    private func fat32TooLargeBody() throws {
        guard let disk = BackupDiskImage.make(.fat32, name: "NBFBIG", sizeMB: 160) else { return }
        defer { disk.destroy() }
        let prepared = try FSFixture.prepareRoot(on: disk)
        #expect(prepared.volume.maxFileSize == 4_294_967_295)
        let src = BackupTestSupport.tempDir("fs-big"); defer { BackupTestSupport.remove(src) }
        let big = try BackupTestSupport.sparseFile(at: src.appendingPathComponent("big.mov"), size: (4 << 30) + 1)
        let small = BackupTestSupport.write("small", to: src.appendingPathComponent("small.txt"))
        let engine = prepared.engine
        let plan = try engine.plan(snapshot: FSFixture.snapshot([FSFixture.item(big, logical: "Files/big.mov"), FSFixture.item(small, logical: "Files/small.txt")]))
        #expect(plan.items.first { $0.item.logicalPath == "Files/big.mov" }?.action == .skipped(reason: "too-large-for-destination"))
        #expect(plan.skippedCount == 1 && plan.newCount == 1 && plan.bytesToWrite == 5 && plan.blockingProblems.isEmpty)
        let result = try engine.run(plan, sessionID: "big", profile: nil)
        #expect(result.state == .partial && result.copied == 1)
        #expect(result.failed == [BackupFailure(logicalPath: "Files/big.mov", reason: "too-large-for-destination")])
        #expect(!FileManager.default.fileExists(atPath: prepared.root.appendingPathComponent("Files/big.mov").path))
        #expect(FSFixture.tempLeftovers(in: prepared.root).isEmpty)
        let generation = try BackupManifestStore.loadGeneration(root: prepared.root, sequence: 1)
        #expect(generation.entries.map(\.logicalPath) == ["Files/small.txt"] && !generation.complete)
        #expect((BackupVolumes.info(for: disk.mountURL)?.availableBytes ?? 0) > 32 << 20)
    }

    // MARK: (5) 복사 도중 분리 → 다시 연결 → 복구 → 재실행

    @Test("복사 도중 분리(hdiutil detach -force) → INTERRUPTED·부트 볼륨에 쓰지 않음, 다시 연결 → online·복구·임시 파일 없음·재실행 완료·검증 깨끗",
          arguments: BackupDiskImage.Format.allCases)
    func disconnectMidCopy(format: BackupDiskImage.Format) throws {
        try disconnectScenario(format: format, name: "NBFD\(format.tag)", committed: 1) { progress in
            // 두 번째 파일을 16MiB 쓴 시점(열린 임시 파일에 쓰는 중)
            progress.filesDone == 1 && progress.bytesDone >= Int64(64 + 16) * Int64(FSFixture.mib)
        }
    }

    @Test("파일 사이에서 분리(다음 파일을 시작하기 직전) → INTERRUPTED·부트 볼륨의 빈 마운트 폴더에 아무것도 만들지 않음")
    func disconnectBetweenFiles() throws {
        try disconnectScenario(format: .fat32, name: "NBFDB", committed: 1) { progress in
            progress.filesDone == 1 && progress.bytesDone == Int64(64 * FSFixture.mib)
        }
    }

    @Test("세 파일을 모두 확정한 뒤 세대 확정 직전에 분리 → 세대·매니페스트를 부트 볼륨에 쓰지 않음(오류로 끝남), 다시 연결 → 복구로 세 파일 모두 세대에")
    func disconnectBeforeGenerationCommit() throws {
        try disconnectScenario(format: .exfat, name: "NBFDC", committed: 3) { progress in progress.phase == .committing }
    }

    /// `committed`: 분리 전에 확정된 파일 수. run은 `.interrupted`를 돌려주거나 destinationOffline을 던져야 한다(어느 쪽인지 기록).
    private func disconnectScenario(format: BackupDiskImage.Format, name: String, committed: Int,
                                    when trigger: @escaping (BackupProgress) -> Bool) throws {
        try BackupTestSupport.exclusiveDiskImages { try disconnectScenarioBody(format: format, name: name, committed: committed, when: trigger) }
    }

    private func disconnectScenarioBody(format: BackupDiskImage.Format, name: String, committed: Int,
                                        when trigger: @escaping (BackupProgress) -> Bool) throws {
        guard let disk = BackupDiskImage.make(format, name: name, sizeMB: 400) else { return }
        defer { disk.destroy() }
        let prepared = try FSFixture.prepareRoot(on: disk)
        let root = prepared.root
        let src = BackupTestSupport.tempDir("fs-unplug"); defer { BackupTestSupport.remove(src) }
        let (sources, generateTime) = try FSFixture.timed {
            try (0..<3).map { try FSFixture.randomFile(at: src.appendingPathComponent("clip\($0).bin"), mebibytes: 64) }
        }
        let items = sources.enumerated().map { FSFixture.item($1, logical: "Files/영상/clip\($0).bin") }
        let engine = prepared.engine
        let plan = try engine.plan(snapshot: FSFixture.snapshot(items))
        #expect(plan.newCount == 3)

        let detached = Box<Bool?>(nil)
        let start = ProcessInfo.processInfo.systemUptime
        let detachAt = Box<Double>(0)
        var outcome = ""
        do {
            let result = try engine.run(plan, sessionID: "unplugged", profile: nil, progress: { progress in
                guard detached.value == nil, trigger(progress) else { return }
                detachAt.value = ProcessInfo.processInfo.systemUptime - start
                detached.value = disk.detach(force: true)
            })
            outcome = "returned .\(result.state.rawValue) (copied \(result.copied), failed \(result.failed.count))"
            #expect(result.state == .interrupted, "\(result)")
            #expect(result.copied == committed)
        } catch {
            outcome = "threw \(error)"
            #expect(error as? BackupError == .destinationOffline, "분리 뒤 예상하지 못한 오류: \(error)")
        }
        let interruptedAfter = ProcessInfo.processInfo.systemUptime - start
        #expect(detached.value == true, "분리 실패 또는 분리 시점에 닿지 않음")
        // 분리된 동안 부트 볼륨에 남은 빈 마운트 폴더에 아무것도 쓰지 않았다(새 쓰기 중단 — §15.3).
        let strayWrites = BackupTestSupport.listAll(disk.mountURL)
        #expect(strayWrites.isEmpty, "부트 볼륨에 쓴 항목: \(strayWrites)")

        // 같은 이미지를 다시 연결 → 같은 루트 id로 online
        let (_, reattachTime) = try FSFixture.timed { try disk.attach() }
        let check = BackupRootIdentityStore.check(destination: prepared.destination)
        // 볼륨 UUID까지 같은지는 포맷에 따라 다르다: APFS·exFAT은 유지되지만, FAT32(msdos)는 강제 분리 뒤
        // 같은 이미지를 다시 붙이면 macOS가 보고하는 볼륨 UUID가 바뀔 수 있다(CI 러너 2026-12-08,
        // NBFDF/NBFDB 두 이미지 모두 동일하게 재현). 제품은 그 경우 경고만 하고 진행하므로,
        // FAT32에서는 경고 문구가 그 경우와 같은지만 본다(경고 자체는 SmartBackupVolumeTests가 따로 막는다).
        #expect(check.availability == .online, "\(check)")
        if format == .fat32 {
            #expect(!check.volumeChanged || check.message == BackupRootIdentityStore.volumeChangedWarning, "\(check)")
        } else {
            #expect(!check.volumeChanged, "\(check)")
        }
        #expect(BackupJournal.pending(root: root).count == 1)
        #expect(throws: BackupError.self) { try engine.run(plan, sessionID: "blocked", profile: nil) }   // 복구 전에는 막힌다
        let tempBefore = FSFixture.tempLeftovers(in: root)
        let recovery = try BackupRecovery.recover(root: root, backupRootID: prepared.identity.backupRootID)
        let loaded = try #require(try BackupManifestStore.load(root: root))
        #expect(BackupManifestStore.isValid(loaded.manifest) && loaded.recoveredFrom == nil)
        #expect(loaded.manifest.generations.count == 1 && loaded.manifest.generations.first?.complete == false)
        #expect(recovery.recoveredSessions == ["unplugged"] && recovery.committedRecovered == committed)
        #expect(FSFixture.tempLeftovers(in: root).isEmpty, "\(FSFixture.tempLeftovers(in: root))")
        #expect(BackupJournal.pending(root: root).isEmpty)

        // 다시 실행 → 확정된 첫 파일은 재사용, 나머지는 새로 복사, 검증 깨끗
        let (rerun, rerunTime) = try FSFixture.timed { try engine.run(try engine.plan(snapshot: FSFixture.snapshot(items)), sessionID: "after-reconnect", profile: nil) }
        #expect(rerun.state == .completed && rerun.copied == 3 - committed && rerun.reused == committed, "\(rerun)")
        let report = try BackupVerifier.verify(root: root, fullHash: true, write: false)
        #expect(FSFixture.cleanVerification(report, objects: 3), "\(report)")
        #expect(FSFixture.appleDouble(in: root).isEmpty && FSFixture.tempLeftovers(in: root).isEmpty)
        for (index, source) in sources.enumerated() {
            #expect(try BackupFileIO.sha256(of: source) == BackupFileIO.sha256(of: root.appendingPathComponent("Files/영상/clip\(index).bin")))
        }
        print("[SmartBackupFS] \(format.rawValue) \(name): 원본 192MiB 생성 \(FSFixture.ms(generateTime)) · 분리 시점 \(FSFixture.ms(detachAt.value))"
              + " · run 종료 \(FSFixture.ms(interruptedAfter)) → \(outcome) · 다시 연결 \(FSFixture.ms(reattachTime))"
              + " · 복구 전 임시 \(tempBefore.count)개 → 지움 \(recovery.tempFilesRemoved) · 재실행 \(FSFixture.ms(rerunTime)) fsyncFallbacks=\(rerun.fsyncFallbacks)")
    }

    // MARK: Gate D — 관리형 백업 안의 추적되지 않은 중복을 실제 볼륨 휴지통으로

    @Test("Gate D: 관리형 백업에 다른 도구가 둔 같은 내용 사본 → 검사 SAFE_CANDIDATE → 승인 실행(SystemBackupTrash) → <볼륨>/.Trashes/<uid>, 추적 사본·매니페스트 정리 기록",
          arguments: [BackupDiskImage.Format.exfat, .fat32])
    func cleanupUntrackedDuplicateToVolumeTrash(format: BackupDiskImage.Format) throws { try BackupTestSupport.exclusiveDiskImages { try cleanupUntrackedDuplicateToVolumeTrashBody(format: format) } }

    private func cleanupUntrackedDuplicateToVolumeTrashBody(format: BackupDiskImage.Format) throws {
        guard let disk = BackupDiskImage.make(format, name: "NBFC\(format.tag)", sizeMB: 160) else { return }
        defer { disk.destroy() }
        let prepared = try FSFixture.prepareRoot(on: disk)
        let root = prepared.root
        let src = BackupTestSupport.tempDir("fs-clean"); defer { BackupTestSupport.remove(src) }
        let video = try FSFixture.randomFile(at: src.appendingPathComponent("clip.bin"), mebibytes: 4)
        let note = BackupTestSupport.write("note", to: src.appendingPathComponent("note.txt"))
        let engine = prepared.engine
        let backup = try engine.run(try engine.plan(snapshot: FSFixture.snapshot([FSFixture.item(video, logical: "Files/clip.bin"),
                                                                                  FSFixture.item(note, logical: "Files/note.txt")])),
                                    sessionID: "managed", profile: nil)
        try #require(backup.state == .completed)
        let tracked = root.appendingPathComponent("Files/clip.bin")
        let trackedHash = try BackupFileIO.sha256(of: tracked)
        // 다른 도구가 같은 내용을 다른 이름으로 둔 것(매니페스트 밖)
        let stray = root.appendingPathComponent("Files/clip copy.bin")
        try FileManager.default.copyItem(at: tracked, to: stray)

        let audit = BackupAuditor().audit(root: root)
        #expect(audit.summary.managed && audit.summary.backupRootID == prepared.identity.backupRootID)
        let group = try #require(audit.report.groups.first { $0.members.contains { $0.item.relativePath == "Files/clip copy.bin" } })
        let strayMember = try #require(group.members.first { $0.item.relativePath == "Files/clip copy.bin" })
        let trackedMember = try #require(group.members.first { $0.item.relativePath == "Files/clip.bin" })
        #expect(strayMember.safety == .safeCandidate, "\(strayMember.reason)")
        #expect(trackedMember.safety != .safeCandidate && trackedMember.keepRecommended)

        let preview = BackupCleanupPlanner.preview(selectedPaths: [strayMember.item.path], report: audit.report, root: root)
        #expect(preview.blockingProblem == nil && preview.executableCount == 1 && preview.expectedFreedBytes == 0)
        let freeBefore = BackupVolumes.info(for: disk.mountURL)?.availableBytes
        let outcome = try BackupCleanupExecutor(trash: SystemBackupTrash())
            .execute(preview, report: audit.report, root: root, approved: true)
        let freeAfter = BackupVolumes.info(for: disk.mountURL)?.availableBytes
        #expect(outcome.state == .completed && outcome.manifestUpdated && outcome.keepersVerified, "\(outcome.problems)")
        let entry = try #require(outcome.entries.first)
        let trashDir = disk.mountURL.appendingPathComponent(".Trashes/\(getuid())").path
        #expect(entry.state == .trashed && entry.trashedTo.map { BackupRealPath.resolve(URL(fileURLWithPath: $0)).hasPrefix(trashDir + "/") } == true,
                "\(entry.trashedTo ?? "nil")")
        #expect(entry.trashedTo.map { FileManager.default.fileExists(atPath: $0) } == true)   // 영구 삭제가 아니라 휴지통에 있다
        #expect(!FileManager.default.fileExists(atPath: stray.path))
        #expect(try BackupFileIO.sha256(of: tracked) == trackedHash)
        let manifest = try #require(try BackupManifestStore.load(root: root)?.manifest)
        let record = try #require(manifest.cleanups.last)
        #expect(manifest.cleanups.count == 1 && record.untrackedPaths == ["Files/clip copy.bin"] && record.objectIDs.isEmpty
                && record.trashedBytes == Int64(4 * FSFixture.mib))
        let verification = try BackupVerifier.verify(root: root, fullHash: true, write: false)
        #expect(FSFixture.cleanVerification(verification, objects: 2), "\(verification)")
        // 엔진이 기록한 여유 공간이 지금 값이어야 한다(URL 자원 값 캐시로 백업 전 값이 나오던 문제의 회귀 방지).
        let recordedBefore = try #require(outcome.space.freeBytesBefore), observedBefore = try #require(freeBefore)
        #expect(abs(recordedBefore - observedBefore) < Int64(FSFixture.mib), "recorded \(recordedBefore) vs observed \(observedBefore)")
        #expect(outcome.space.expectedFreedNow == 0)
        print("[SmartBackupFS] Gate D \(format.rawValue): trashSupport=\(preview.trashSupport.rawValue) · 옮긴 논리 용량 \(outcome.space.logicalBytesTrashed)B"
              + " · 엔진 기록 여유 공간 before=\(outcome.space.freeBytesBefore.map(String.init) ?? "nil") after=\(outcome.space.freeBytesAfter.map(String.init) ?? "nil")"
              + " delta=\(outcome.space.actualFreeDelta.map(String.init) ?? "nil") · 볼륨 정보 before=\(freeBefore.map(String.init) ?? "nil")"
              + " after=\(freeAfter.map(String.init) ?? "nil") · expectedFreedNow=\(outcome.space.expectedFreedNow) · 휴지통 위치 \(entry.trashedTo ?? "nil")")
    }

    // MARK: (6) 같은 이름의 다른 매체

    @Test("같은 이름의 다른 매체(루트 id 다름)를 같은 자리에 연결 → engine.plan·run이 identityMismatch를 던지고 아무것도 쓰지 않으며, 대상 확인도 불일치")
    func sameNameDifferentRootID() throws { try BackupTestSupport.exclusiveDiskImages { try sameNameDifferentRootIDBody() } }

    private func sameNameDifferentRootIDBody() throws {
        guard let first = BackupDiskImage.make(.exfat, name: "NBFSAME") else { return }
        guard let second = BackupDiskImage.make(.fat32, name: "NBFSAME") else { first.destroy(); return }
        defer { second.destroy(); first.destroy() }   // 두 번째를 첫 번째 자리에 붙이므로 두 번째부터 정리
        let relative = "NotchManager_Backup-\(UUID().uuidString.prefix(8))"
        let preparedA = try FSFixture.prepareRoot(on: first, relative: relative)
        let preparedB = try FSFixture.prepareRoot(on: second, relative: relative)
        #expect(preparedA.volume.name == preparedB.volume.name)
        let src = BackupTestSupport.tempDir("fs-same"); defer { BackupTestSupport.remove(src) }
        let file = BackupTestSupport.write("payload", to: src.appendingPathComponent("a.txt"))
        let snapshot = FSFixture.snapshot([FSFixture.item(file, logical: "Files/a.txt")])
        let idA = preparedA.identity.backupRootID, idB = preparedB.identity.backupRootID
        let planOnA = try preparedA.engine.plan(snapshot: snapshot)
        #expect(planOnA.newCount == 1)

        let mountA = first.mountURL
        #expect(first.detach() && second.detach())
        try second.attach(at: mountA)
        let check = BackupRootIdentityStore.check(destination: preparedA.destination)
        #expect(check.availability == .identityMismatch, "\(check)")
        let impostorRoot = try #require(check.root)
        let before = BackupTestSupport.listAll(impostorRoot)
        let engine = BackupEngine(root: impostorRoot, backupRootID: idA)
        #expect(throws: BackupError.identityMismatch(expected: idA, found: idB)) { try engine.plan(snapshot: snapshot) }
        #expect(throws: BackupError.identityMismatch(expected: idA, found: idB)) { try engine.run(planOnA, sessionID: "wrong-media", profile: nil) }
        #expect(throws: BackupError.identityMismatch(expected: idA, found: idB)) { try preparedA.engine.run(planOnA, sessionID: "stale-path", profile: nil) }
        #expect(BackupTestSupport.listAll(impostorRoot) == before)
    }
}
