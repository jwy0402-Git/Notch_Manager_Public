import Foundation
import Testing

// Smart Backup 볼륨·대상 계층 — 이름 정리(순수), 원본·대상 겹침(임시 폴더), 볼륨·능력 검사·루트 id(실제 디스크 이미지 APFS·exFAT·FAT32).

private func nfd(_ text: String) -> String { text.decomposedStringWithCanonicalMapping }
private func same(_ lhs: String, _ rhs: String) -> Bool { BridgeFolderPath.sameScalars(lhs, rhs) }

@Suite("Smart Backup — 이름 정리")
struct SmartBackupNameTests {
    @Test("NFD 한글은 NFC로, 금지·제어 문자는 _로, 끝 점·공백은 지운다")
    func basicSanitize() {
        let decomposed = nfd("가족 기록")
        #expect(!same(decomposed, "가족 기록"))
        #expect(same(BackupNames.sanitizeComponent(decomposed), "가족 기록"))
        #expect(BackupNames.sanitizeComponent("a/b\\c:d*e?f\"g<h>i|j") == "a_b_c_d_e_f_g_h_i_j")
        #expect(BackupNames.sanitizeComponent("tab\there\u{7F}\u{0}x") == "tab_here__x")
        #expect(BackupNames.sanitizeComponent("report. . ") == "report")
        #expect(BackupNames.sanitizeComponent("v1.2.") == "v1.2")
        #expect(BackupNames.sanitizeComponent("...") == "_")
        #expect(BackupNames.sanitizeComponent("..") == "_")
        #expect(BackupNames.sanitizeComponent(".") == "_")
        #expect(BackupNames.sanitizeComponent("") == "_")
        #expect(BackupNames.sanitizeComponent(" lead.txt") == " lead.txt")
        #expect(BackupNames.sanitizeComponent("plain.txt") == "plain.txt")
    }

    @Test("Windows 예약 이름(대소문자·확장자 무시)과 모든 검사에서 건너뛰는 이름은 앞에 _")
    func reservedAndIgnoredNames() {
        #expect(BackupNames.sanitizeComponent("con.txt") == "_con.txt")
        #expect(BackupNames.sanitizeComponent("CON") == "_CON")
        #expect(BackupNames.sanitizeComponent("Lpt9.tar.gz") == "_Lpt9.tar.gz")
        #expect(BackupNames.sanitizeComponent("COM1 .log") == "_COM1 .log")
        #expect(BackupNames.sanitizeComponent("nul.") == "_nul")
        #expect(BackupNames.sanitizeComponent("aux") == "_aux")
        #expect(BackupNames.sanitizeComponent("console.txt") == "console.txt")
        #expect(BackupNames.sanitizeComponent("COM10") == "COM10")
        #expect(BackupNames.sanitizeComponent("._photo.jpg") == "_._photo.jpg")
        #expect(BackupNames.sanitizeComponent(".DS_Store") == "_.DS_Store")
        #expect(BackupNames.sanitizeComponent(".Trashes") == "_.Trashes")
        #expect(BackupNames.sanitizeComponent("BackupMetadata") == "_BackupMetadata")
        #expect(BackupNames.sanitizeComponent("BackupJournal") == "_BackupJournal")
        #expect(BackupNames.sanitizeComponent(".nmbk-123.part") == "_.nmbk-123.part")
        for name in ["._x", ".DS_Store", ".Spotlight-V100", ".fseventsd", "BackupMetadata", ".nmbk-a", ".TemporaryItems"] {
            #expect(!BackupLayout.isIgnored(BackupNames.sanitizeComponent(name)), "\(name)")
        }
    }

    @Test("긴 이름은 NFD UTF-16 255단위 안으로 — 확장자 보존, 글자·이모지를 쪼개지 않는다")
    func longNames() {
        let ascii = BackupNames.sanitizeComponent(String(repeating: "a", count: 300) + ".txt")
        #expect(ascii.utf16.count == 255 && ascii.hasSuffix(".txt"))
        let korean = BackupNames.sanitizeComponent(String(repeating: "가", count: 300) + ".jpg")
        #expect(same(korean, String(repeating: "가", count: 125) + ".jpg"))   // "가" = NFD 2단위 → (255-4)/2
        let family = "👨‍👩‍👧"
        let emoji = BackupNames.sanitizeComponent(String(repeating: family, count: 40) + ".png")
        #expect(emoji.hasSuffix(".png") && BackupNames.units(emoji) <= 255)
        #expect(emoji.dropLast(4).allSatisfy { $0 == Character(family) })
        let longExtension = BackupNames.sanitizeComponent("a." + String(repeating: "x", count: 300))
        #expect(longExtension.utf16.count == 255 && longExtension.hasPrefix("a.x"))
        let trailing = BackupNames.sanitizeComponent(String(repeating: "b", count: 254) + " c")
        #expect(trailing == String(repeating: "b", count: 254))   // 자른 뒤 끝 공백도 지운다
    }

    @Test("정리 결과를 다시 정리해도 바뀌지 않는다")
    func idempotent() {
        let inputs = ["con.txt", "a:b", "x. ", "", "..", "._x", nfd("가족 사진.JPG"), String(repeating: "가", count: 300) + ".txt",
                      "CON .txt", "BackupMetadata", "nul.", String(repeating: "😀", count: 200), "a." + String(repeating: "x", count: 300)]
        for input in inputs {
            let once = BackupNames.sanitizeComponent(input)
            #expect(same(BackupNames.sanitizeComponent(once), once), "\(input)")
            #expect(BackupNames.units(once) <= BackupNames.maxComponentUnits)
        }
    }

    @Test("겹침 키 — NFC 뒤 대소문자 무시")
    func foldKeys() {
        #expect(BackupNames.foldKey("A.txt") == BackupNames.foldKey("a.txt"))
        #expect(same(BackupNames.foldKey(nfd("가족.JPG")), "가족.jpg"))
        #expect(BackupNames.foldKey("a.txt") != BackupNames.foldKey("b.txt"))
    }

    @Test("이름 고르기 — 대소문자·정규화만 다른 이름도 겹침으로 보고 (1), (2)…")
    func allocator() {
        var allocator = BackupNames.NameAllocator(taken: ["Files": ["A.txt"]])
        #expect(allocator.allocate("a.txt", in: "Files") == "a (1).txt")
        #expect(allocator.allocate("A.TXT", in: "files/") == "A (2).TXT")
        #expect(allocator.allocate("a.txt", in: "Files/other") == "a.txt")
        #expect(allocator.allocate("b.txt", in: "Files") == "b.txt")
        #expect(same(allocator.allocate("사진.jpg", in: "Files"), "사진.jpg"))
        #expect(same(allocator.allocate(nfd("사진.jpg"), in: "Files"), "사진 (1).jpg"))
        #expect(allocator.allocate("x:y.txt", in: "Files") == "x_y.txt")
        #expect(allocator.allocate("x?y.txt", in: "Files") == "x_y (1).txt")
        #expect(allocator.allocate(".profile", in: "Files") == ".profile")
        #expect(allocator.allocate(".PROFILE", in: "Files") == ".PROFILE (1)")
        #expect(allocator.contains("A (1).TXT", in: "FILES"))
        let long = String(repeating: "가", count: 200) + ".txt"
        let first = allocator.allocate(long, in: "Long"), next = allocator.allocate(long, in: "Long")
        #expect(BackupNames.units(first) <= 255 && BackupNames.units(next) <= 255)
        #expect(next.hasSuffix(" (1).txt") && !same(first, next))
        var reserved = BackupNameAllocator()
        reserved.reserve("Report.pdf", in: "")
        #expect(reserved.allocate("report.PDF", in: "/") == "report (1).PDF")
    }

    @Test("논리 경로 — 구성 요소마다 정리하고 바뀐 것만 기록")
    func paths() {
        let result = BackupNames.sanitizePath("Collections/" + nfd("가족:기록") + "/con.txt")
        #expect(same(result.path, "Collections/가족_기록/_con.txt"))
        #expect(result.changed.count == 2)
        #expect(result.changed.map(\.sanitized) == ["가족_기록", "_con.txt"])
        #expect(same(result.changed[0].original, nfd("가족:기록")))
        #expect(BackupNames.sanitizePath("Files//a/./b..").path == "Files/a/_/b")
        let unchanged = BackupNames.sanitizePath("Files/폴더/plain.txt")
        #expect(unchanged.changed.isEmpty && same(unchanged.path, "Files/폴더/plain.txt"))
        #expect(BackupNames.sanitizePath(nfd("Files/사진.jpg")).changed.count == 1)   // NFD→NFC도 원래 이름을 남긴다
    }
}

@Suite("Smart Backup — 원본·대상 겹침")
struct SmartBackupOverlapTests {
    @Test("대상이 원본 안·원본이 대상 안·같은 경로를 막고, 심볼릭 링크·대소문자·/var 별칭으로 간접 포함도 막는다")
    func overlapVectors() throws {
        let base = BackupTestSupport.tempDir("overlap"); defer { BackupTestSupport.remove(base) }
        let fm = FileManager.default
        let source = base.appendingPathComponent("Source", isDirectory: true)
        let elsewhere = base.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link-to-source")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        let linkIntoSub = elsewhere.appendingPathComponent("into-sub")
        try fm.createSymbolicLink(at: linkIntoSub, withDestinationURL: source.appendingPathComponent("sub"))

        #expect(BackupOverlap.problem(sources: [source], destinationRoot: elsewhere.appendingPathComponent("Backup")) == nil)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: base.appendingPathComponent("Source2")) == nil)   // 접두사만 같음
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: source)?.contains("같습니다") == true)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: link)?.contains("같습니다") == true)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: source.appendingPathComponent("sub/NotYet")) != nil)
        #expect(BackupOverlap.problem(sources: [source.appendingPathComponent("sub")], destinationRoot: source) != nil)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: link.appendingPathComponent("Backup")) != nil)
        #expect(BackupOverlap.problem(sources: [link], destinationRoot: source.appendingPathComponent("B")) != nil)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: linkIntoSub) != nil)
        #expect(BackupOverlap.problem(sources: [source], destinationRoot: base.appendingPathComponent("source/sub")) != nil)
        #expect(BackupOverlap.problem(sources: [elsewhere, source], destinationRoot: source.appendingPathComponent("x")) != nil)
        if source.path.hasPrefix("/private/var/") {
            let alias = URL(fileURLWithPath: String(source.path.dropFirst("/private".count)))
            #expect(BackupOverlap.problem(sources: [alias], destinationRoot: source.appendingPathComponent("x")) != nil)
        }
    }

    @Test("기존 백업 루트의 BackupMetadata·BackupJournal 안에는 대상을 만들지 않는다")
    func insideExistingBackupMetadata() throws {
        let base = BackupTestSupport.tempDir("overlap-meta"); defer { BackupTestSupport.remove(base) }
        let existing = base.appendingPathComponent("Existing", isDirectory: true)
        _ = try BackupRootIdentityStore.create(at: existing, volumeUUID: nil, createdBy: "test")
        let sources = [base.appendingPathComponent("Src", isDirectory: true)]
        #expect(BackupOverlap.problem(sources: sources, destinationRoot: existing.appendingPathComponent("BackupMetadata/Nested")) != nil)
        #expect(BackupOverlap.problem(sources: sources, destinationRoot: existing.appendingPathComponent("BackupJournal/x")) != nil)
        #expect(BackupOverlap.problem(sources: sources, destinationRoot: existing.appendingPathComponent("backupmetadata/x")) != nil)
        #expect(BackupOverlap.problem(sources: sources, destinationRoot: base.appendingPathComponent("Plain/BackupMetadata/x")) == nil)
    }
}

// MARK: - 실제 디스크 이미지

/// 세 파일시스템 이미지를 만들어 넘기고 끝나면 모두 분리한다. 하나라도 못 만들면 출력하고 건너뛴다.
private func withAllImages(_ prefix: String, _ body: ([BackupDiskImage]) throws -> Void) throws {
    try BackupTestSupport.exclusiveDiskImages { try withAllImagesUnlocked(prefix, body) }
}

private func withAllImagesUnlocked(_ prefix: String, _ body: ([BackupDiskImage]) throws -> Void) throws {
    let names: [BackupDiskImage.Format: String] = [.apfs: "\(prefix)A", .exfat: "\(prefix)X", .fat32: "\(prefix)F"]
    var images: [BackupDiskImage] = []
    defer { images.reversed().forEach { $0.destroy() } }
    for format in BackupDiskImage.Format.allCases {
        guard let image = BackupDiskImage.make(format, name: names[format]!) else { return }
        images.append(image)
    }
    try body(images)
}

private let gib: Int64 = 1 << 30
private let allowedSystemEntries = [".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems"]

@Suite("Smart Backup — 볼륨·대상 (디스크 이미지)", .serialized)
struct SmartBackupVolumeTests {
    @Test("마운트된 이미지는 외장·로컬·자격 있음, 루트 파일 시스템·홈 폴더·시스템 볼륨·내장·네트워크·읽기 전용은 자격 없음")
    func discoveryAndEligibility() throws {
        try withAllImages("NBVD") { images in
            let mounted = BackupVolumes.mounted()
            var sample: BackupVolumeInfo?
            for disk in images {
                let info = try #require(mounted.first { $0.mountPath == disk.mountURL.path }, "\(disk.format) 목록에 없음")
                sample = info
                #expect(info.fileSystem == disk.format.fileSystemType)
                #expect(info.name == disk.volumeName && info.uuid != nil)
                #expect(info.isRemovable || info.isEjectable)
                #expect(!info.isInternal && info.isLocal && !info.isRootFileSystem && !info.isReadOnly)
                #expect(info.totalBytes > 0 && info.availableBytes > 0)
                #expect(BackupVolumes.eligibility(info).eligible, "\(BackupVolumes.eligibility(info))")
                #expect(BackupVolumes.eligibility(destinationRoot: disk.mountURL.appendingPathComponent("백업/NotchManager_Backup")).eligible)
                #expect(BackupVolumes.info(for: disk.mountURL.appendingPathComponent("없는/폴더/깊이"))?.uuid == info.uuid)
            }
            let root = try #require(BackupVolumes.info(for: URL(fileURLWithPath: "/")))
            let rootCheck = BackupVolumes.eligibility(root)
            #expect(root.isRootFileSystem && !rootCheck.eligible && rootCheck.reason?.isEmpty == false)
            let home = FileManager.default.homeDirectoryForCurrentUser
            let homeCheck = BackupVolumes.eligibility(destinationRoot: home.appendingPathComponent("NotchManager_Backup"))
            #expect(!homeCheck.eligible && homeCheck.reason?.contains("홈") == true)
            #expect(!BackupVolumes.eligibility(destinationRoot: home).eligible)
            for info in mounted where info.mountPath.hasPrefix("/System/Volumes/") {
                #expect(!BackupVolumes.eligibility(info).eligible, "\(info.mountPath)")
            }
            var variant = try #require(sample)
            variant.mountPath = home.appendingPathComponent("Mounted/Device").path
            #expect(!BackupVolumes.eligibility(variant, homeDirectory: home).eligible)
            variant = try #require(sample); variant.isInternal = true
            #expect(BackupVolumes.eligibility(variant).reason?.contains("내장") == true)
            variant = try #require(sample); variant.isLocal = false
            #expect(BackupVolumes.eligibility(variant).reason?.contains("네트워크") == true)
            variant = try #require(sample); variant.isReadOnly = true
            #expect(BackupVolumes.eligibility(variant).reason?.contains("읽기 전용") == true)
        }
    }

    @Test("FAT32 한도(4GiB-1) — 4GiB+1 희소 원본은 너무 큼, exFAT·APFS는 통과")
    func fileSizeLimit() throws {
        try withAllImages("NBVS") { images in
            let infos = try images.map { try #require(BackupVolumes.info(for: $0.mountURL)) }
            let temp = BackupTestSupport.tempDir("sparse"); defer { BackupTestSupport.remove(temp) }
            let big = try BackupTestSupport.sparseFile(at: temp.appendingPathComponent("big.bin"), size: 4 * gib + 1)
            let values = try big.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
            let size = Int64(try #require(values.fileSize))
            #expect(size == 4 * gib + 1)
            #expect((values.totalFileAllocatedSize ?? 0) < 1 << 20)   // 실제로 4GB를 쓰지 않았다
            for (disk, info) in zip(images, infos) {
                switch disk.format {
                case .fat32:
                    #expect(info.maxFileSize == 4_294_967_295)
                    #expect(BackupVolumes.isTooLarge(size: size, on: info))
                    #expect(BackupVolumes.isTooLarge(size: 4 * gib, on: info))
                    #expect(!BackupVolumes.isTooLarge(size: 4 * gib - 1, on: info))
                case .exfat, .apfs:
                    #expect((info.maxFileSize ?? 0) > 4 * gib)
                    #expect(!BackupVolumes.isTooLarge(size: size, on: info))
                }
            }
            var unknown = infos[0]; unknown.maxFileSize = nil
            #expect(!BackupVolumes.isTooLarge(size: .max, on: unknown))
        }
    }

    @Test("능력 검사 — 세 파일시스템 모두 쓰기·이름 바꾸기·다시 읽기·휴지통 위치 통과, 검사 파일·폴더를 남기지 않는다")
    func capabilityProbe() throws {
        try withAllImages("NBVP") { images in
            for disk in images {
                let volume = try #require(BackupVolumes.info(for: disk.mountURL))
                let before = Set(BackupTestSupport.listAll(disk.mountURL))
                // 1) 루트가 아직 없음 — 검사 때문에 만든 폴더까지 지운다
                let fresh = disk.mountURL.appendingPathComponent("백업/NotchManager_Backup", isDirectory: true)
                let caps = BackupCapabilityProbe.probe(root: fresh, volume: volume)
                #expect(caps.isUsable, "\(disk.format): \(caps.problems)")
                #expect(caps.writable && caps.canCreateAndRename && caps.rereadMatches && caps.trashSupported)
                #expect(caps.maxFileSize == volume.maxFileSize && caps.caseSensitive == volume.caseSensitive)
                print("[SmartBackupTest] \(disk.format.rawValue): F_FULLFSYNC=\(caps.fullFsync) case-sensitive=\(caps.caseSensitive)")
                let after = BackupTestSupport.listAll(disk.mountURL)
                #expect(after.allSatisfy { !$0.contains(BackupLayout.tempPrefix) && !$0.contains(BackupLayout.metadataFolder) }, "\(after)")
                #expect(!FileManager.default.fileExists(atPath: disk.mountURL.appendingPathComponent("백업").path))
                let added = Set(after).subtracting(before)
                #expect(added.allSatisfy { entry in allowedSystemEntries.contains { entry.hasPrefix($0) } }, "\(disk.format): \(added)")

                // 2) 사용자 파일이 있는 기존 루트 — 루트·파일은 그대로, 검사 때문에 만든 BackupMetadata는 지운다
                let existing = disk.mountURL.appendingPathComponent("Existing", isDirectory: true)
                BackupTestSupport.write("keep", to: existing.appendingPathComponent("note.txt"))
                #expect(BackupCapabilityProbe.probe(root: existing, volume: volume).isUsable)
                #expect(BackupTestSupport.listAll(existing).filter { !$0.hasPrefix("._") } == ["note.txt"])

                // 3) BackupMetadata가 이미 있는 루트 — 그 폴더는 남기고 안의 검사 폴더만 지운다
                try FileManager.default.createDirectory(at: existing.appendingPathComponent(BackupLayout.metadataFolder), withIntermediateDirectories: true)
                #expect(BackupCapabilityProbe.probe(root: existing, volume: volume).isUsable)
                #expect(BackupTestSupport.listAll(existing).filter { !$0.hasPrefix("._") } == [BackupLayout.metadataFolder, "note.txt"])
            }
        }
    }

    @Test("정리한 긴 이름(한글·é·이모지·한자·ASCII)과 (n) 접미사 이름은 세 파일시스템 모두에 실제로 만들어진다")
    func sanitizedNamesFitOnRealVolumes() throws {
        try withAllImages("NBVN") { images in
            for disk in images {
                var allocator = BackupNameAllocator()
                for unit in ["가", "\u{00E9}", "😀", "中", "a", "👨‍👩‍👧"] {
                    let raw = String(repeating: unit, count: 300) + ".txt"
                    let names = [allocator.allocate(raw, in: ""), allocator.allocate(raw, in: ""), allocator.allocate(raw, in: "")]
                    #expect(same(names[0], BackupNames.sanitizeComponent(raw)) && names[2].hasSuffix(" (2).txt"))
                    for name in names {
                        let url = disk.mountURL.appendingPathComponent(name)
                        let fd = open(url.path, O_CREAT | O_WRONLY | O_EXCL, 0o644)
                        let code = errno
                        #expect(fd >= 0, "\(disk.format) \(unit) units=\(BackupNames.units(name)): errno \(code)")
                        if fd >= 0 { close(fd) }
                    }
                }
                for name in BackupTestSupport.listAll(disk.mountURL) where name.hasSuffix(".txt") {
                    try? FileManager.default.removeItem(at: disk.mountURL.appendingPathComponent(name))
                }
            }
        }
    }

    @Test("읽기 전용으로 붙인 볼륨 — 자격 없음, 검사는 쓰지 않고 문제로 보고, 확인 결과 readOnly")
    func readOnlyVolume() throws { try BackupTestSupport.exclusiveDiskImages { try readOnlyVolumeBody() } }

    private func readOnlyVolumeBody() throws {
        guard let disk = BackupDiskImage.make(.apfs, name: "NBVRO") else { return }
        defer { disk.destroy() }
        let writable = try #require(BackupVolumes.info(for: disk.mountURL))
        let root = disk.mountURL.appendingPathComponent("NM_Backup", isDirectory: true)
        let identity = try BackupRootIdentityStore.create(at: root, volumeUUID: writable.uuid, createdBy: "test")
        let destination = BackupRootIdentityStore.makeDestination(root: root, identity: identity, volume: writable, capabilities: nil)
        #expect(disk.detach())
        try disk.attach(readOnly: true)
        let info = try #require(BackupVolumes.info(for: disk.mountURL))
        #expect(info.isReadOnly && info.uuid == writable.uuid)
        let eligibility = BackupVolumes.eligibility(info)
        #expect(!eligibility.eligible && eligibility.reason?.contains("읽기 전용") == true)
        let before = BackupTestSupport.listAll(disk.mountURL)
        let caps = BackupCapabilityProbe.probe(root: root, volume: info)
        #expect(!caps.writable && !caps.isUsable && !caps.problems.isEmpty)
        #expect(BackupTestSupport.listAll(disk.mountURL) == before)
        #expect(BackupRootIdentityStore.verify(destination: destination, mountedRoot: root) == .readOnly)
        #expect(BackupRootIdentityStore.check(destination: destination).availability == .readOnly)
    }

    @Test("루트 id — 만들기·읽기·확인 왕복, 두 번 만들지 않음, Bookmark·UUID·마지막 경로로 찾기, 파일 없음·다른 id는 identityMismatch")
    func identityRoundTrip() throws { try BackupTestSupport.exclusiveDiskImages { try identityRoundTripBody() } }

    private func identityRoundTripBody() throws {
        guard let disk = BackupDiskImage.make(.exfat, name: "NBVID") else { return }
        defer { disk.destroy() }
        let store = BackupRootIdentityStore.self
        let volume = try #require(BackupVolumes.info(for: disk.mountURL))
        let root = disk.mountURL.appendingPathComponent("백업/NotchManager_Backup", isDirectory: true)
        let created = try store.create(at: root, volumeUUID: volume.uuid, createdBy: "NotchManager test")
        #expect(store.read(at: root) == created)
        #expect(created.schemaVersion == BackupLayout.schemaVersion && created.volumeUUIDAtCreation == volume.uuid)
        #expect(BackupTestSupport.listAll(root.appendingPathComponent(BackupLayout.metadataFolder)) == [BackupLayout.rootIdentityFile])
        #expect(throws: BackupRootIdentityError.alreadyExists(existingRootID: created.backupRootID)) {
            try store.create(at: root, volumeUUID: volume.uuid, createdBy: "again")
        }
        #expect(store.read(at: root) == created)

        let destination = store.makeDestination(root: root, identity: created, volume: volume, capabilities: nil)
        #expect(destination.rootRelativePath == "백업/NotchManager_Backup")
        #expect(destination.lastKnownMountPath == disk.mountURL.path && destination.volumeUUID == volume.uuid && destination.bookmark != nil)
        #expect(store.verify(destination: destination, mountedRoot: root) == .online)
        #expect(!store.volumeChanged(destination: destination, mountedRoot: root))
        func resolved(_ candidate: BackupDestination) -> String? { store.resolveRoot(for: candidate).map { BackupRealPath.resolve($0) } }
        #expect(resolved(destination) == root.path)
        var byUUID = destination; byUUID.bookmark = nil
        #expect(resolved(byUUID) == root.path)
        var byPath = byUUID; byPath.volumeUUID = nil
        #expect(resolved(byPath) == root.path)
        var missingFolder = byPath; missingFolder.rootRelativePath = "없는/폴더"
        #expect(store.resolveRoot(for: missingFolder) == nil)
        let check = store.check(destination: destination)
        #expect(check.availability == .online && !check.volumeChanged && check.message == nil)

        try FileManager.default.removeItem(at: store.fileURL(at: root))
        #expect(store.verify(destination: destination, mountedRoot: root) == .identityMismatch)
        _ = try store.create(at: root, volumeUUID: volume.uuid, createdBy: "other")
        #expect(store.verify(destination: destination, mountedRoot: root) == .identityMismatch)
        #expect(store.check(destination: destination).availability == .identityMismatch)
    }

    @Test("같은 이름의 다른 매체 → identityMismatch, 분리 → offline, 루트 id가 같은 다른 볼륨 → online + 볼륨 변경 경고")
    func sameNameDifferentMediaAndOffline() throws { try BackupTestSupport.exclusiveDiskImages { try sameNameDifferentMediaAndOfflineBody() } }

    private func sameNameDifferentMediaAndOfflineBody() throws {
        guard let first = BackupDiskImage.make(.exfat, name: "NBVSAME") else { return }
        guard let second = BackupDiskImage.make(.fat32, name: "NBVSAME") else { first.destroy(); return }
        defer { second.destroy(); first.destroy() }   // 두 번째를 첫 번째 자리에 붙이므로 두 번째부터 정리
        let store = BackupRootIdentityStore.self
        // 시험마다 다른 경로 — 동시에 도는 다른 시험의 exFAT 이미지가 같은 UUID를 받을 수 있다(포맷 시각으로 합성).
        let relative = "NotchManager_Backup-\(UUID().uuidString.prefix(8))"
        let volumeA = try #require(BackupVolumes.info(for: first.mountURL))
        let volumeB = try #require(BackupVolumes.info(for: second.mountURL))
        try #require(volumeA.name == volumeB.name && volumeA.uuid != nil && volumeA.uuid != volumeB.uuid)
        let rootA = first.mountURL.appendingPathComponent(relative, isDirectory: true)
        let rootB = second.mountURL.appendingPathComponent(relative, isDirectory: true)
        let identityA = try store.create(at: rootA, volumeUUID: volumeA.uuid, createdBy: "A")
        _ = try store.create(at: rootB, volumeUUID: volumeB.uuid, createdBy: "B")
        let identityFileA = try Data(contentsOf: store.fileURL(at: rootA))
        let destination = store.makeDestination(root: rootA, identity: identityA, volume: volumeA, capabilities: nil)
        var atVolumeRoot = destination; atVolumeRoot.rootRelativePath = ""; atVolumeRoot.bookmark = nil

        // 둘 다 연결: 이름이 같아도 A만 찾는다
        #expect(store.resolveRoot(for: destination).map { BackupRealPath.resolve($0) } == rootA.path)
        #expect(store.verify(destination: destination, mountedRoot: rootB) == .identityMismatch)

        // A 분리 → offline(부트 볼륨에 남은 빈 마운트 폴더를 백업 루트로 잡지 않는다)
        let mountA = first.mountURL
        // 실측(2026-11-18): 이때 A의 Bookmark는 이름이 같은 B의 루트로 풀린다 — resolveRoot는 루트 id·UUID가 다른 Bookmark 결과를 버려야 한다.
        #expect(first.detach())
        #expect(store.resolveRoot(for: destination) == nil)
        #expect(store.resolveRoot(for: atVolumeRoot) == nil)
        #expect(store.verify(destination: destination, mountedRoot: nil) == .offline)
        #expect(store.verify(destination: destination, mountedRoot: rootA) == .offline)
        let offline = store.check(destination: destination)
        #expect(offline.availability == .offline && offline.root == nil)

        // B를 A가 쓰던 자리에 붙임 → 이름·경로가 같아도 루트 id가 달라 identityMismatch
        #expect(second.detach())
        try second.attach(at: mountA)
        #expect(second.mountURL.path == mountA.path)
        #expect(store.check(destination: destination).availability == .identityMismatch)
        #expect(store.check(destination: atVolumeRoot).availability != .online)

        // B에 A의 루트 id를 복제(복제·재포맷 흉내) → online, 볼륨 UUID가 달라 경고
        let rootOnB = mountA.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.removeItem(at: store.fileURL(at: rootOnB))
        try identityFileA.write(to: store.fileURL(at: rootOnB))
        #expect(store.verify(destination: destination, mountedRoot: rootOnB) == .online)
        #expect(store.volumeChanged(destination: destination, mountedRoot: rootOnB))
        let cloned = store.check(destination: destination)
        #expect(cloned.availability == .online && cloned.volumeChanged && cloned.message == store.volumeChangedWarning)
    }
}
