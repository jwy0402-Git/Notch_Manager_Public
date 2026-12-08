import CryptoKit
import Darwin
import Foundation
import Testing

// Smart Backup 통합 해시·중복 분석(v0.1.3 B7, 지시서 §6) — TYPE 1~7, 무시 이름·링크, 읽기 전용 보장, 안전 분류, 캐시, 동시 읽기 상한, 규모.
// 임시 폴더만 쓴다(사용자 데이터 없음). 규모 측정값은 stdout에 `[SmartBackupDupPerf]`로 남긴다.

private enum DupFixture {
    static func tempRoot(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nb7-dup-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 권한을 되돌린 뒤 지운다(chmod 000 시험 뒤에도 정리되게).
    static func remove(_ root: URL) {
        if let walker = FileManager.default.enumerator(atPath: root.path) {
            for case let rel as String in walker { chmod(root.path + "/" + rel, 0o755) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    static func write(_ data: Data, _ rel: String, in root: URL) -> URL {
        let url = root.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        return url
    }

    @discardableResult
    static func write(_ text: String, _ rel: String, in root: URL) -> URL { write(Data(text.utf8), rel, in: root) }

    static func sha(_ text: String) -> String { sha(Data(text.utf8)) }
    static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func item(_ rel: String, size: Int64 = 10, mtime: Int64 = 0, identity: String? = nil, objectID: String? = nil,
                     generations: [Int] = [], collections: [String] = []) -> DuplicateScanItem {
        DuplicateScanItem(id: rel, path: "/backup/" + rel, relativePath: rel, size: size, modifiedNs: mtime, fileIdentity: identity,
                          collectionIDs: collections, objectID: objectID, generations: generations)
    }

    static func audit(_ root: URL, mode: DuplicateAnalysisMode = .storageAudit(managed: false), hasher: BackupHasher,
                      tracked: [String: DuplicateTrackedObject] = [:], reads: Int = 1) -> DuplicateScanReport {
        DuplicateAnalyzer.audit(root: root, context: DuplicateAnalysisContext(mode: mode, rootPath: root.path, trackedObjects: tracked),
                                hasher: hasher, maxConcurrentReads: reads)
    }

    static func group(_ report: DuplicateScanReport, containing rel: String) -> DuplicateGroup? {
        report.groups.first { $0.members.contains { $0.item.relativePath == rel } }
    }

    /// 읽기 전용 확인용 상태: 모든 항목(무시 이름 포함, 링크는 따라가지 않음)의 종류·크기·mtime·ctime(ns)·xattr 이름과 값.
    static func snapshot(_ root: String) -> [String: String] {
        var result: [String: String] = [:]
        var stack = [""]
        while let rel = stack.popLast() {
            let path = rel.isEmpty ? root : root + "/" + rel
            var info = stat()
            guard lstat(path, &info) == 0 else { result[rel] = "lstat-failed"; continue }
            let mtime = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            let ctime = Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec)
            result[rel] = "mode=\(info.st_mode) size=\(info.st_size) m=\(mtime) c=\(ctime) x=\(xattrs(path))"
            if info.st_mode & S_IFMT == S_IFDIR, let names = try? FileManager.default.contentsOfDirectory(atPath: path) {
                result[rel + "/<list>"] = names.sorted().joined(separator: "|")
                stack.append(contentsOf: names.map { rel.isEmpty ? $0 : rel + "/" + $0 })
            }
        }
        return result
    }

    static func xattrs(_ path: String) -> String {
        let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: length)
        _ = listxattr(path, &buffer, length, XATTR_NOFOLLOW)
        let names = buffer.split(separator: 0).map { String(cString: Array($0) + [0]) }.sorted()
        return names.map { name -> String in
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            var value = [UInt8](repeating: 0, count: max(0, size))
            if size > 0 { _ = getxattr(path, name, &value, size, 0, XATTR_NOFOLLOW) }
            return name + "=" + value.map { String(format: "%02x", $0) }.joined()
        }.joined(separator: ",")
    }
}

/// 동시에 몇 개를 읽는지 세는 계측기.
private final class InflightMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0
    func enter() { lock.lock(); current += 1; peak = max(peak, current); lock.unlock() }
    func leave() { lock.lock(); current -= 1; lock.unlock() }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}

@Suite("Smart Backup — 통합 중복 분석")
struct SmartBackupDuplicateTests {
    // MARK: TYPE 1

    @Test("TYPE 1 — 같은 실제 파일을 두 번 고르면 해시 없이 묶인다(다른 모음이면 TYPE 3도)")
    func sameSourceReferenceWithoutHashing() throws {
        let root = DupFixture.tempRoot("t1"); defer { DupFixture.remove(root) }
        DupFixture.write("only one physical file", "photo.jpg", in: root)
        DupFixture.write("different size file", "other.txt", in: root)
        let scanned = BackupTreeScanner.scan(root: root).items
        let photo = try #require(scanned.first { $0.relativePath == "photo.jpg" })
        var viaA = photo; viaA.id = "a"; viaA.relativePath = "Collections/A/photo.jpg"; viaA.collectionIDs = ["A"]
        var viaB = photo; viaB.id = "b"; viaB.relativePath = "Collections/B/photo.jpg"; viaB.collectionIDs = ["B"]
        let other = try #require(scanned.first { $0.relativePath == "other.txt" })
        let hasher = BackupHasher(cache: nil)
        let report = DuplicateAnalyzer.analyze(items: [viaA, viaB, other], context: DuplicateAnalysisContext(mode: .preBackup, rootPath: root.path), hasher: hasher)
        #expect(hasher.filesHashed == 0)
        #expect(report.groups.count == 1)
        let group = try #require(report.groups.first)
        #expect(group.sha256 == "" && group.id.hasPrefix("ref:"))
        #expect(group.kinds == [.sameSourceReference, .duplicateCollectionMembership])
        #expect(group.members.allSatisfy { $0.safety == .requiresReview && $0.keepRecommended })
        #expect(report.fileCount == 3 && report.uniqueContentCount == 2)
    }

    @Test("TYPE 1 — 하드 링크(같은 dev:ino)는 관리 안 된 저장소에서 같은 실제 파일, 남길 사본 하나")
    func hardLinkIsSameSource() throws {
        let root = DupFixture.tempRoot("t1hl"); defer { DupFixture.remove(root) }
        let original = DupFixture.write("hard linked content", "a/original.txt", in: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("b/deeper"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: root.appendingPathComponent("b/deeper/link.txt"))
        let hasher = BackupHasher(cache: nil)
        let report = DupFixture.audit(root, hasher: hasher)
        #expect(hasher.filesHashed == 0)
        let group = try #require(report.groups.first)
        #expect(report.groups.count == 1 && group.kinds == [.sameSourceReference] && group.members.count == 2)
        #expect(group.members.filter(\.keepRecommended).map(\.item.relativePath) == ["a/original.txt"])
        #expect(group.members.allSatisfy { $0.safety == .requiresReview })
    }

    @Test("TYPE 1 — dev:ino가 같아도 크기·수정 시각이 다르면(FAT/exFAT 식별자 재사용) 같은 실제 파일로 묶지 않는다")
    func reusedIdentityIsNotSameSource() {
        let items = [DupFixture.item("a/x.bin", size: 10, mtime: 1, identity: "7:42"), DupFixture.item("b/y.bin", size: 20, mtime: 2, identity: "7:42")]
        let hasher = BackupHasher(cache: nil, contentHash: { path, _ in "unexpected:" + path }, stat: { _ in throw BackupHashError.missing(path: "") })
        let report = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: "/backup"), hasher: hasher)
        #expect(report.groups.isEmpty && report.uniqueContentCount == 2 && hasher.filesHashed == 0)
    }

    // MARK: TYPE 2

    @Test("TYPE 2 — 다른 경로 같은 SHA-256, 크기가 유일한 파일은 해시하지 않는다")
    func sameContentDifferentPath() throws {
        let root = DupFixture.tempRoot("t2"); defer { DupFixture.remove(root) }
        DupFixture.write("same bytes here", "x/a.txt", in: root)
        DupFixture.write("same bytes here", "y/z/b.txt", in: root)
        DupFixture.write("a unique-size file that nobody else matches", "c.txt", in: root)
        let hasher = BackupHasher(cache: nil)
        let report = DupFixture.audit(root, hasher: hasher)
        #expect(hasher.filesHashed == 2)
        let group = try #require(report.groups.first)
        #expect(report.groups.count == 1 && group.sha256 == DupFixture.sha("same bytes here"))
        #expect(group.kinds == [.sameContentDifferentPath] && group.duplicateLogicalBytes == 15)
        #expect(report.fileCount == 3 && report.folderCount == 3 && report.uniqueContentCount == 2)
        #expect(report.unverified.isEmpty && report.filenameCollisions.isEmpty && !report.cancelled)
    }

    // MARK: TYPE 3 · 관리형 모음 보존

    @Test("TYPE 3 — 서로 다른 모음 폴더의 같은 내용, 관리형이면 PRESERVE_COLLECTION_STRUCTURE")
    func collectionMembershipManaged() throws {
        let root = DupFixture.tempRoot("t3"); defer { DupFixture.remove(root) }
        let content = "family trip photo"
        DupFixture.write(content, "Collections/가족/여행/x.jpg", in: root)
        DupFixture.write(content, "Collections/업무/x.jpg", in: root)
        let sha = DupFixture.sha(content)
        let tracked = [
            "o1": DuplicateTrackedObject(sha256: sha, generations: [1, 2], logicalPaths: ["Collections/가족/여행/x.jpg"],
                                         collectionPaths: ["Collections/가족/여행/x.jpg"], physicalPath: "Collections/가족/여행/x.jpg"),
            "o2": DuplicateTrackedObject(sha256: sha, generations: [2], logicalPaths: ["Collections/업무/x.jpg"],
                                         collectionPaths: ["Collections/업무/x.jpg"], physicalPath: "Collections/업무/x.jpg"),
        ]
        let report = DupFixture.audit(root, mode: .storageAudit(managed: true), hasher: BackupHasher(cache: nil), tracked: tracked)
        let group = try #require(report.groups.first)
        #expect(report.managed && group.kinds.contains(.duplicateCollectionMembership) && group.kinds.contains(.sameContentDifferentPath))
        #expect(group.members.allSatisfy { $0.safety == .preserveCollectionStructure && $0.keepRecommended })
        #expect(Set(group.members.compactMap(\.item.objectID)) == ["o1", "o2"])
    }

    // MARK: TYPE 4

    @Test("TYPE 4 — 대상의 같은 논리 경로에 검증된 같은 내용(크기가 유일해도 비교용으로 해시)")
    func existingDestinationCopy() throws {
        let root = DupFixture.tempRoot("t4"); defer { DupFixture.remove(root) }
        DupFixture.write("already backed up", "Files/report.pdf", in: root)
        DupFixture.write("changed since last backup!", "Files/changed.pdf", in: root)
        DupFixture.write("brand new file, unique size....", "Files/new.pdf", in: root)
        var context = DuplicateAnalysisContext(mode: .preBackup, rootPath: root.path)
        context.existingDestination = ["Files/report.pdf": DupFixture.sha("already backed up"), "Files/changed.pdf": DupFixture.sha("old content")]
        let hasher = BackupHasher(cache: nil)
        let report = DuplicateAnalyzer.analyze(items: BackupTreeScanner.scan(root: root).items, context: context, hasher: hasher)
        #expect(hasher.filesHashed == 2)  // report·changed만(new.pdf는 크기 유일 + 대상 기록 없음)
        let group = try #require(report.groups.first)
        #expect(report.groups.count == 1 && group.kinds == [.existingDestinationCopy] && group.members.count == 1)
        #expect(group.members[0].item.relativePath == "Files/report.pdf" && group.members[0].safety == .notDuplicate && group.members[0].keepRecommended)
        #expect(group.duplicateLogicalBytes == 0 && report.uniqueContentCount == 3)
    }

    // MARK: TYPE 5 · SAFE_CANDIDATE

    @Test("TYPE 5 — 이전·최신 세대의 같은 내용은 세대 보존, 매니페스트가 모르는 사본만 SAFE_CANDIDATE")
    func crossGenerationAndSafeCandidate() throws {
        let root = DupFixture.tempRoot("t5"); defer { DupFixture.remove(root) }
        let content = "quarterly numbers v1"
        DupFixture.write(content, "Versions/3_2026-11-01/Files/a.txt", in: root)
        DupFixture.write(content, "Files/a.txt", in: root)
        DupFixture.write(content, "Files/a copy.txt", in: root)
        let sha = DupFixture.sha(content)
        let tracked = [
            "old": DuplicateTrackedObject(sha256: sha, generations: [3], logicalPaths: ["Files/a.txt"], collectionPaths: [],
                                          physicalPath: "Versions/3_2026-11-01/Files/a.txt"),
            "cur": DuplicateTrackedObject(sha256: sha, generations: [4, 5], logicalPaths: ["Files/a.txt"], collectionPaths: [], physicalPath: "Files/a.txt"),
        ]
        let report = DupFixture.audit(root, mode: .storageAudit(managed: true), hasher: BackupHasher(cache: nil), tracked: tracked)
        let group = try #require(report.groups.first)
        #expect(group.kinds == [.sameContentDifferentPath, .crossGeneration])
        let byPath = Dictionary(uniqueKeysWithValues: group.members.map { ($0.item.relativePath, $0) })
        #expect(byPath["Versions/3_2026-11-01/Files/a.txt"]?.safety == .preserveBackupGeneration)
        #expect(byPath["Files/a.txt"]?.safety == .preserveBackupGeneration)
        let copy = try #require(byPath["Files/a copy.txt"])
        #expect(copy.safety == .safeCandidate && !copy.keepRecommended)
        #expect(copy.reason.contains("cur") && copy.reason.contains("Files/a.txt"))
    }

    @Test("추적 사본의 매니페스트 SHA가 실제와 다르면(손상) 모르는 사본은 SAFE가 아니다")
    func staleManifestShaBlocksSafeCandidate() throws {
        let root = DupFixture.tempRoot("t5bad"); defer { DupFixture.remove(root) }
        DupFixture.write("bit rotted content", "Files/a.txt", in: root)
        DupFixture.write("bit rotted content", "Files/a copy.txt", in: root)
        let tracked = ["cur": DuplicateTrackedObject(sha256: DupFixture.sha("what was originally written"), generations: [1],
                                                      logicalPaths: ["Files/a.txt"], collectionPaths: [], physicalPath: "Files/a.txt")]
        let report = DupFixture.audit(root, mode: .storageAudit(managed: true), hasher: BackupHasher(cache: nil), tracked: tracked)
        let group = try #require(report.groups.first)
        #expect(!group.members.contains { $0.safety == .safeCandidate })
        #expect(group.members.allSatisfy { $0.safety == .requiresReview })
        #expect(group.members.filter(\.keepRecommended).count == 1)
    }

    // MARK: TYPE 6

    @Test("TYPE 6 — 같은 이름 다른 내용(같은 크기는 해시 비교, 다른 크기는 해시 없이), NFD/NFC·대소문자 무시")
    func filenameCollisions() throws {
        let root = DupFixture.tempRoot("t6"); defer { DupFixture.remove(root) }
        DupFixture.write("AAAA-1", "a/report.txt", in: root)
        DupFixture.write("BBBB-2", "b/report.txt", in: root)        // 같은 크기, 다른 내용
        DupFixture.write("short", "c/notes.txt", in: root)
        DupFixture.write("much longer notes", "d/NOTES.txt", in: root) // 다른 크기 → 해시 없이 다름
        let nfd = "cafe\u{301}.txt", nfc = "caf\u{e9}.txt"
        DupFixture.write("nfd version", "e/" + nfd, in: root)
        DupFixture.write("nfc version!!", "f/" + nfc, in: root)
        DupFixture.write("identical", "g/same.txt", in: root)
        DupFixture.write("identical", "h/same.txt", in: root)       // 같은 이름 같은 내용 → TYPE 2, 충돌 아님
        let hasher = BackupHasher(cache: nil)
        let report = DupFixture.audit(root, hasher: hasher)
        #expect(hasher.filesHashed == 4)  // report 2 + same 2 (notes·café는 크기가 유일)
        let names = report.filenameCollisions.map { $0.map(\.relativePath) }
        #expect(names.count == 3)
        #expect(names.contains(["a/report.txt", "b/report.txt"]))
        #expect(names.contains(["c/notes.txt", "d/NOTES.txt"]))
        let cafe = try #require(report.filenameCollisions.first { $0.contains { $0.relativePath.hasPrefix("e/") } })
        #expect(cafe.count == 2)
        let nfcRel = "e/" + nfc
        let eItem = try #require(cafe.first { $0.relativePath.hasPrefix("e/") })
        #expect(Array(eItem.relativePath.unicodeScalars) == Array(nfcRel.unicodeScalars))  // relativePath는 NFC
        #expect(eItem.path.hasSuffix(nfd) && Array(Array(eItem.path.unicodeScalars).suffix(9)) == Array(nfd.unicodeScalars))  // 실제 경로는 디스크 이름 그대로
        #expect(DupFixture.group(report, containing: "g/same.txt")?.kinds == [.sameContentDifferentPath])
    }

    // MARK: TYPE 7

    @Test("TYPE 7 — 읽을 수 없는 파일(chmod 000)은 확인 불가, 그룹에 넣지 않고 검사는 계속")
    func unreadableIsUnverified() throws {
        let root = DupFixture.tempRoot("t7"); defer { DupFixture.remove(root) }
        DupFixture.write("same-size-1", "ok.txt", in: root)
        let locked = DupFixture.write("same-size-2", "locked.txt", in: root)
        DupFixture.write("twin content", "p/twin.txt", in: root)
        DupFixture.write("twin content", "q/twin.txt", in: root)
        DupFixture.write("hidden", "closed/inside.txt", in: root)
        #expect(chmod(locked.path, 0) == 0)
        #expect(chmod(root.appendingPathComponent("closed").path, 0) == 0)
        let report = DupFixture.audit(root, hasher: BackupHasher(cache: nil))
        #expect(report.unverified.map(\.relativePath) == ["locked.txt"])
        #expect(report.errors.contains { $0.path.hasSuffix("/locked.txt") && $0.reason == "unreadable" })
        #expect(report.errors.contains { $0.path.hasSuffix("/closed") && $0.reason == "unreadable" })
        #expect(!report.groups.contains { $0.members.contains { $0.item.relativePath == "locked.txt" } })
        #expect(report.groups.count == 1 && report.groups[0].members.count == 2)  // twin
        #expect(report.uniqueContentCount == 2)  // ok.txt + twin (locked 제외)
        #expect(DuplicateSafetyClassifier.ungroupedSafety(verified: false) == .unverified)
    }

    @Test("TYPE 7 — 해시하는 동안 바뀐 파일은 확인 불가이고 캐시에 넣지 않는다")
    func changedDuringHashIsUnverified() throws {
        let root = DupFixture.tempRoot("t7chg"); defer { DupFixture.remove(root) }
        DupFixture.write("12345678", "victim.txt", in: root)
        DupFixture.write("12345678", "peer.txt", in: root)
        let cache = InMemoryBackupHashCache()
        let hasher = BackupHasher(cache: cache, contentHash: { path, cancelled in
            let digest = try ArchiveHashing.sha256(of: URL(fileURLWithPath: path), cancelled: cancelled)
            if path.hasSuffix("/victim.txt"), let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile(); handle.write(Data("appended".utf8)); try? handle.close()
            }
            return digest
        })
        let items = BackupTreeScanner.scan(root: root).items
        let report = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path), hasher: hasher)
        #expect(report.unverified.map(\.relativePath) == ["victim.txt"])
        #expect(report.errors.contains { $0.reason == "changed-during-hash" })
        #expect(report.groups.isEmpty)
        let victim = try #require(items.first { $0.relativePath == "victim.txt" })
        #expect(cache.lookup(BackupHashCacheKey(path: victim.path, size: victim.size, modifiedNs: victim.modifiedNs, fileIdentity: victim.fileIdentity)) == nil)
        #expect(cache.lookup(BackupHashCacheKey(path: root.path + "/peer.txt", size: 8, modifiedNs: items.first { $0.relativePath == "peer.txt" }!.modifiedNs,
                                                fileIdentity: items.first { $0.relativePath == "peer.txt" }!.fileIdentity)) == DupFixture.sha("12345678"))
    }

    @Test("TYPE 7 — 주입한 지문이 해시 뒤 달라지면 changedDuringHash, 검사 뒤 바뀌면 changed-during-scan")
    func injectedFingerprintChange() throws {
        let fingerprint = BackupSourceFingerprint(size: 5, modifiedNs: 100, fileIdentity: "1:2")
        let calls = Counter()
        let hasher = BackupHasher(cache: nil, contentHash: { _, _ in "abc" }, stat: { _ in
            let n = calls.increment()
            var current = fingerprint
            if n >= 2 { current.modifiedNs += 1 }
            return BackupFileStat(kind: .regular, fingerprint: current)
        })
        #expect(throws: BackupHashError.changedDuringHash(path: "/x")) {
            try hasher.sha256(path: "/x", fingerprint: fingerprint, useCache: true)
        }
        let root = DupFixture.tempRoot("t7scan"); defer { DupFixture.remove(root) }
        DupFixture.write("aaaa", "one.txt", in: root)
        DupFixture.write("bbbb", "two.txt", in: root)
        let items = BackupTreeScanner.scan(root: root).items
        DupFixture.write("cccccc", "two.txt", in: root)  // 열거 뒤 바뀜
        let report = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path),
                                               hasher: BackupHasher(cache: nil))
        #expect(report.unverified.map(\.relativePath) == ["two.txt"])
        #expect(report.errors.contains { $0.reason == "changed-during-scan" })
    }

    @Test("중단하면 남은 후보는 확인 불가, cancelled 표시")
    func cancellationMarksRemainingUnverified() throws {
        let root = DupFixture.tempRoot("cancel"); defer { DupFixture.remove(root) }
        for i in 0..<10 { DupFixture.write("same-size-\(i)", "f\(i).txt", in: root) }
        let seen = Counter()
        let stop = Counter()
        let hasher = BackupHasher(cache: nil, contentHash: { path, cancelled in
            _ = seen.increment()
            return try ArchiveHashing.sha256(of: URL(fileURLWithPath: path), cancelled: cancelled)
        })
        let report = DuplicateAnalyzer.analyze(items: BackupTreeScanner.scan(root: root).items,
                                               context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path),
                                               hasher: hasher, cancelled: { stop.increment() > 4 })
        #expect(report.cancelled)
        #expect(!report.unverified.isEmpty && hasher.filesHashed < 10)
        let unverified = Set(report.unverified.map(\.relativePath))
        #expect(!report.groups.contains { $0.members.contains { unverified.contains($0.item.relativePath) } })
        #expect(!report.errors.contains { $0.reason == "cancelled" })  // 중단은 오류 목록이 아니라 cancelled로
    }

    // MARK: 열거 규칙

    @Test("무시 이름(._*, .Trashes, .DS_Store, BackupMetadata 등)은 모든 단계에서 빠지고, 링크·FIFO는 따라가지 않는다")
    func ignoredNamesSymlinksAndSpecialFiles() throws {
        let root = DupFixture.tempRoot("ignore"); defer { DupFixture.remove(root) }
        let outside = DupFixture.tempRoot("outside"); defer { DupFixture.remove(outside) }
        DupFixture.write("outside content", "secret.txt", in: outside)
        DupFixture.write("keep", "keep.txt", in: root)
        DupFixture.write("keep two", "sub/keep2.txt", in: root)
        for junk in ["._x", ".Trashes/501/x", ".DS_Store", "BackupMetadata/x", "BackupJournal/j.jsonl", ".nmbk-1.part",
                     "sub/._y", "sub/.DS_Store", ".Spotlight-V100/a", ".fseventsd/b", "sub/BackupMetadata/z"] {
            DupFixture.write("junk", junk, in: root)
        }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: root.path + "/link.txt", withDestinationPath: root.path + "/keep.txt")
        try fm.createSymbolicLink(atPath: root.path + "/dirlink", withDestinationPath: outside.path)
        try fm.createSymbolicLink(atPath: root.path + "/sub/loop", withDestinationPath: "..")
        #expect(mkfifo(root.path + "/pipe", 0o644) == 0)
        let scan = BackupTreeScanner.scan(root: root)
        #expect(scan.items.map(\.relativePath) == ["keep.txt", "sub/keep2.txt"])
        #expect(scan.folderCount == 1)
        #expect(scan.errors.filter { $0.reason == "symlink" }.map { ($0.path as NSString).lastPathComponent }.sorted() == ["dirlink", "link.txt", "loop"])
        #expect(scan.errors.filter { $0.reason == "special" }.map { ($0.path as NSString).lastPathComponent } == ["pipe"])
        // FIFO·링크가 해시기에 닿지 않는다(닿으면 FIFO에서 멈춘다)
        let report = DupFixture.audit(root, hasher: BackupHasher(cache: nil))
        #expect(report.fileCount == 2 && report.groups.isEmpty)
        // 해시기도 링크를 열지 않는다
        let linkFingerprint = try BackupFingerprinter.fingerprint(of: root.appendingPathComponent("link.txt"))
        #expect(throws: BackupHashError.notRegularFile(path: root.path + "/link.txt", kind: .symlink)) {
            try BackupHasher(cache: nil).sha256(path: root.path + "/link.txt", fingerprint: linkFingerprint, useCache: false)
        }
    }

    @Test("검사(열거+분석)는 아무것도 바꾸지 않는다 — 목록·크기·mtime·ctime·xattr 동일")
    func scanAndAnalyzeAreReadOnly() throws {
        let root = DupFixture.tempRoot("readonly"); defer { DupFixture.remove(root) }
        DupFixture.write("dup content", "a/one.txt", in: root)
        DupFixture.write("dup content", "b/two.txt", in: root)
        DupFixture.write("same len A", "c/name.txt", in: root)
        DupFixture.write("same len B", "d/name.txt", in: root)
        DupFixture.write("junk", ".Trashes/501/old.txt", in: root)
        DupFixture.write("junk", "._one.txt", in: root)
        let tagged = DupFixture.write("tagged file", "e/tagged.txt", in: root)
        DupFixture.write("tagged file", "e/tagged copy.txt", in: root)
        let value = Array("hello".utf8)
        #expect(setxattr(tagged.path, "com.notchmanager.test", value, value.count, 0, 0) == 0)
        try FileManager.default.createSymbolicLink(atPath: root.path + "/a/link", withDestinationPath: "../b/two.txt")
        let before = DupFixture.snapshot(root.path)
        let report = DupFixture.audit(root, hasher: BackupHasher(cache: InMemoryBackupHashCache()), reads: 2)
        let after = DupFixture.snapshot(root.path)
        #expect(report.groups.count == 2 && report.filenameCollisions.count == 1)
        #expect(before == after)
        #expect(before.count > 10)
    }

    // MARK: 안전 분류(순수 함수)

    @Test("관리 안 된 저장소 — 모두 REQUIRES_REVIEW, 남길 사본 하나(얕은 경로 → 오래된 시각 → 경로)")
    func unmanagedSafetyVectors() {
        let classify = { (items: [DuplicateScanItem]) in DuplicateSafetyClassifier.classify(items, sha256: "s", mode: .storageAudit(managed: false)) }
        let byDepth = classify([DupFixture.item("x/y/z.txt"), DupFixture.item("x/z.txt", mtime: 9), DupFixture.item("q/r/s/z.txt")])
        #expect(byDepth.allSatisfy { $0.safety == .requiresReview })
        #expect(byDepth.filter(\.keepRecommended).map(\.item.relativePath) == ["x/z.txt"])
        let byTime = classify([DupFixture.item("b/z.txt", mtime: 5), DupFixture.item("a/z.txt", mtime: 7)])
        #expect(byTime.filter(\.keepRecommended).map(\.item.relativePath) == ["b/z.txt"])
        let byPath = classify([DupFixture.item("b/z.txt"), DupFixture.item("a/z.txt")])
        #expect(byPath.filter(\.keepRecommended).map(\.item.relativePath) == ["a/z.txt"])
    }

    @Test("관리형 저장소 — 모음 보존 · 세대 보존 · 모르는 사본 SAFE · 미지 객체·하드 링크는 확인 필요")
    func managedSafetyVectors() {
        let tracked = [
            "c": DuplicateTrackedObject(sha256: "s", generations: [2], logicalPaths: ["Collections/A/p.jpg"], collectionPaths: ["Collections/A/p.jpg"]),
            "g": DuplicateTrackedObject(sha256: "s", generations: [1], logicalPaths: ["Files/p.jpg"], collectionPaths: []),
            "orphan": DuplicateTrackedObject(sha256: "s", generations: [], logicalPaths: [], collectionPaths: []),
        ]
        let classify = { (items: [DuplicateScanItem], sha: String) in
            DuplicateSafetyClassifier.classify(items, sha256: sha, mode: .storageAudit(managed: true), trackedObjects: tracked)
        }
        let mixed = classify([DupFixture.item("Collections/A/p.jpg", objectID: "c"), DupFixture.item("Versions/1_x/Files/p.jpg", objectID: "g"),
                              DupFixture.item("Files/p (1).jpg"), DupFixture.item("Files/p.jpg", objectID: "unknown")], "s")
        let safety = Dictionary(uniqueKeysWithValues: mixed.map { ($0.item.relativePath, $0.safety) })
        #expect(safety["Collections/A/p.jpg"] == .preserveCollectionStructure)
        #expect(safety["Versions/1_x/Files/p.jpg"] == .preserveBackupGeneration)
        #expect(safety["Files/p (1).jpg"] == .safeCandidate)
        #expect(safety["Files/p.jpg"] == .requiresReview)
        #expect(mixed.first { $0.safety == .safeCandidate }?.keepRecommended == false)

        let untrackedOnly = classify([DupFixture.item("a/p.jpg"), DupFixture.item("b/c/p.jpg")], "s")
        #expect(untrackedOnly.allSatisfy { $0.safety == .requiresReview } && untrackedOnly.filter(\.keepRecommended).count == 1)

        let orphanAnchor = classify([DupFixture.item("Files/o.jpg", objectID: "orphan"), DupFixture.item("Files/o copy.jpg")], "s")
        #expect(!orphanAnchor.contains { $0.safety == .safeCandidate })  // 세대·모음이 가리키지 않는 추적 사본은 근거가 되지 않는다
        #expect(orphanAnchor.filter(\.keepRecommended).count == 1)

        let identityOnly = classify([DupFixture.item("Files/p.jpg", objectID: "g"), DupFixture.item("Files/hardlink.jpg")], "")
        #expect(identityOnly.first { $0.item.objectID == nil }?.safety == .requiresReview)  // 해시 없는 그룹은 SAFE 금지
    }

    @Test("백업 전 검사 — 정보용(REQUIRES_REVIEW·모두 남김), 단독은 NOT_DUPLICATE, 어떤 모드도 남길 사본이 0개가 아니다")
    func preBackupAndKeepInvariant() {
        let pre = DuplicateSafetyClassifier.classify([DupFixture.item("Files/a.txt"), DupFixture.item("Files/b.txt")], sha256: "s", mode: .preBackup)
        #expect(pre.allSatisfy { $0.safety == .requiresReview && $0.keepRecommended })
        let solo = DuplicateSafetyClassifier.classify([DupFixture.item("Files/a.txt")], sha256: "s", mode: .preBackup)
        #expect(solo.map(\.safety) == [.notDuplicate])
        let tracked = ["t": DuplicateTrackedObject(sha256: "other", generations: [1], logicalPaths: [], collectionPaths: [])]
        let vectors: [[DuplicateScanItem]] = [
            [DupFixture.item("a"), DupFixture.item("b")],
            [DupFixture.item("a", objectID: "t"), DupFixture.item("b")],
            [DupFixture.item("a", objectID: "missing"), DupFixture.item("b", objectID: "missing2")],
            [DupFixture.item("Collections/X/a", objectID: "t"), DupFixture.item("b"), DupFixture.item("c")],
        ]
        for mode in [DuplicateAnalysisMode.preBackup, .storageAudit(managed: false), .storageAudit(managed: true)] {
            for items in vectors {
                for sha in ["s", "other", ""] {
                    let members = DuplicateSafetyClassifier.classify(items, sha256: sha, mode: mode, trackedObjects: tracked)
                    let hasKeep = members.contains { $0.keepRecommended }
                    #expect(hasKeep, "\(mode) \(items.map(\.relativePath)) \(sha)")
                    #expect(members.count == items.count)
                }
            }
        }
    }

    // MARK: 캐시 · 동시 읽기

    @Test("캐시 — 두 번째 검사는 캐시 적중, 수정 시각이 바뀐 파일만 다시 해시, useCache=false는 모두 다시")
    func trustedCache() throws {
        let root = DupFixture.tempRoot("cache"); defer { DupFixture.remove(root) }
        for i in 0..<6 { DupFixture.write("content-\(i % 3)", "d\(i)/f.txt", in: root) }  // 같은 크기 6개, 내용 3종
        let cache = InMemoryBackupHashCache()
        let first = BackupHasher(cache: cache)
        let report1 = DupFixture.audit(root, hasher: first)
        #expect(first.filesHashed == 6 && first.cacheHits == 0 && report1.groups.count == 3)
        let second = BackupHasher(cache: cache)
        let report2 = DupFixture.audit(root, hasher: second)
        #expect(second.filesHashed == 0 && second.cacheHits == 6)
        #expect(report2.groups.map(\.id) == report1.groups.map(\.id))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: root.path + "/d0/f.txt")
        let third = BackupHasher(cache: cache)
        _ = DupFixture.audit(root, hasher: third)
        #expect(third.filesHashed == 1 && third.cacheHits == 5)
        let fresh = BackupHasher(cache: cache)
        var context = DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path)
        context.useCache = false
        _ = DuplicateAnalyzer.analyze(items: BackupTreeScanner.scan(root: root).items, context: context, hasher: fresh)
        #expect(fresh.filesHashed == 6 && fresh.cacheHits == 0)
        #expect(fresh.bytesHashed == 6 * Int64("content-0".utf8.count))
    }

    @Test("동시 읽기 — maxConcurrentReads를 넘지 않는다(기본 1, 상한 8)")
    func boundedConcurrency() throws {
        let root = DupFixture.tempRoot("conc"); defer { DupFixture.remove(root) }
        for i in 0..<24 { DupFixture.write(String(format: "same-%04d", i), "f\(i).txt", in: root) }
        let items = BackupTreeScanner.scan(root: root).items
        for (reads, limit) in [(1, 1), (3, 3), (100, DuplicateAnalyzer.maxConcurrentReadsLimit)] {
            let meter = InflightMeter()
            let hasher = BackupHasher(cache: nil, contentHash: { path, cancelled in
                meter.enter(); defer { meter.leave() }
                usleep(3_000)
                return try ArchiveHashing.sha256(of: URL(fileURLWithPath: path), cancelled: cancelled)
            })
            let report = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path),
                                                   hasher: hasher, maxConcurrentReads: reads)
            #expect(hasher.filesHashed == 24 && report.groups.isEmpty)
            #expect(meter.peak >= 1 && meter.peak <= limit, "reads=\(reads) peak=\(meter.peak)")
            if reads == 1 { #expect(meter.peak == 1) }
        }
    }
}

// MARK: - 규모

@Suite("Smart Backup — 중복 분석 규모", .serialized)
struct SmartBackupDuplicateScaleTests {
    @Test("합성 메타데이터 100,000건(파일 입출력 없음) — 크기 후보만 해시, 상한 안에서 끝난다")
    func syntheticHundredThousand() throws {
        var items: [DuplicateScanItem] = []
        var stats: [String: BackupFileStat] = [:]
        var contents: [String: String] = [:]
        items.reserveCapacity(100_100)
        for i in 0..<100_000 {
            let rel = "d\(i / 1_000)/f\(i).bin"
            let path = "/synthetic/" + rel
            // 5%는 크기 5개씩 같은 묶음(1,000묶음) — 그 안에서 내용 2종(3+2) → 내용 그룹 2,000개
            let size: Int64 = i % 20 == 0 ? 5_000 + Int64(i / 100) : 1_000_000 + Int64(i)
            let fingerprint = BackupSourceFingerprint(size: size, modifiedNs: Int64(i), fileIdentity: "1:\(i)")
            items.append(DuplicateScanItem(id: rel, path: path, relativePath: rel, size: size, modifiedNs: Int64(i), fileIdentity: "1:\(i)"))
            stats[path] = BackupFileStat(kind: .regular, fingerprint: fingerprint)
            if i % 20 == 0 { contents[path] = (i % 40 == 0 ? "A" : "B") + "\(size)" }
        }
        // TYPE 1: 크기가 유일한 파일 100개를 한 번 더 고름(해시 없음)
        for i in stride(from: 1, to: 100_000, by: 1_000) {
            var again = items[i]; again.id += "#again"; items.append(again)
        }
        let statTable = stats, contentTable = contents
        let hasher = BackupHasher(cache: InMemoryBackupHashCache(), contentHash: { path, _ in contentTable[path] ?? "unexpected:" + path },
                                  stat: { path in
                                      guard let stat = statTable[path] else { throw BackupHashError.missing(path: path) }
                                      return stat
                                  })
        var report: DuplicateScanReport?
        let elapsed = ArchiveFixtures.seconds {
            report = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: "/synthetic"),
                                               hasher: hasher)
        }
        let result = try #require(report)
        let warm = ArchiveFixtures.seconds {
            _ = DuplicateAnalyzer.analyze(items: items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: "/synthetic"), hasher: hasher)
        }
        print("[SmartBackupDupPerf] synthetic items=\(items.count) analyze=\(String(format: "%.3f", elapsed))s warm-cache=\(String(format: "%.3f", warm))s hashed=5000 groups=\(result.groups.count)")
        #expect(hasher.filesHashed == 5_000 && hasher.cacheHits == 5_000)
        #expect(result.groups.filter { !$0.sha256.isEmpty }.count == 2_000)
        #expect(result.groups.filter { $0.sha256.isEmpty }.count == 100)
        #expect(result.fileCount == 100_100 && result.unverified.isEmpty && result.filenameCollisions.isEmpty)
        #expect(result.uniqueContentCount == 95_000 + 2_000)
        #expect(elapsed < 20)
    }

    @Test("실제 파일 1,000 · 10,000개(중복 약 5%) — 열거·해시·분석 시간")
    func realFiles() throws {
        for count in [1_000, 10_000] {
            let root = DupFixture.tempRoot("scale\(count)"); defer { DupFixture.remove(root) }
            var previous = Data()
            var duplicates = 0
            let create = ArchiveFixtures.seconds {
                for i in 0..<count {
                    let data: Data
                    if i > 0 && i % 20 == 0 { data = previous; duplicates += 1 } else {
                        // 크기 4,096~4,159바이트(64종) — 같은 크기가 많아 거의 모든 파일이 해시 후보가 된다
                        let length = 4_096 + Int(arc4random_uniform(64))
                        var bytes = [UInt8](repeating: 0, count: length)
                        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, length) }
                        data = Data(bytes)
                    }
                    previous = data
                    DupFixture.write(data, "dir\(i % 100)/file\(i).bin", in: root)
                }
            }
            var scan: (items: [DuplicateScanItem], folderCount: Int, errors: [DuplicateScanError]) = ([], 0, [])
            let scanTime = ArchiveFixtures.seconds { scan = BackupTreeScanner.scan(root: root) }
            let cache = InMemoryBackupHashCache()
            let cold = BackupHasher(cache: cache)
            var report: DuplicateScanReport?
            let coldTime = ArchiveFixtures.seconds {
                report = DuplicateAnalyzer.analyze(items: scan.items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path), hasher: cold)
            }
            let warm = BackupHasher(cache: cache)
            let warmTime = ArchiveFixtures.seconds {
                _ = DuplicateAnalyzer.analyze(items: scan.items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path), hasher: warm)
            }
            let parallel = BackupHasher(cache: nil)
            let parallelTime = ArchiveFixtures.seconds {
                _ = DuplicateAnalyzer.analyze(items: scan.items, context: DuplicateAnalysisContext(mode: .storageAudit(managed: false), rootPath: root.path),
                                              hasher: parallel, maxConcurrentReads: 4)
            }
            let result = try #require(report)
            print("[SmartBackupDupPerf] real files=\(count) create=\(String(format: "%.2f", create))s scan=\(String(format: "%.3f", scanTime))s "
                  + "analyze-cold(1 read)=\(String(format: "%.3f", coldTime))s hashed=\(cold.filesHashed) bytes=\(cold.bytesHashed) "
                  + "warm-cache=\(String(format: "%.3f", warmTime))s hits=\(warm.cacheHits) cold(4 reads)=\(String(format: "%.3f", parallelTime))s "
                  + "groups=\(result.groups.count) dups=\(duplicates)")
            #expect(scan.items.count == count && scan.folderCount == 100 && scan.errors.isEmpty)
            #expect(result.groups.count == duplicates && result.groups.allSatisfy { $0.members.count == 2 })
            #expect(result.unverified.isEmpty && result.uniqueContentCount == count - duplicates)
            #expect(cold.filesHashed > count * 9 / 10)  // 시간이 의미 있으려면 대부분 실제로 해시해야 한다
            #expect(warm.filesHashed == 0 && warm.cacheHits == cold.filesHashed)
            #expect(scanTime + coldTime < 60)
        }
    }
}

@Suite("Smart Backup 중복 — 조상 소속 기록 뒤 TYPE 3(v0.1.3 B7)")
struct SmartBackupCollectionKeyTests {
    @Test("같은 하위 모음의 두 사본(배치+조상 소속 기록)은 '다른 모음'이 아니고, 서로 관계없는 모음이면 TYPE 3")
    func placementOnlyKeys() {
        func item(_ id: String, _ cols: [String]) -> DuplicateScanItem {
            DuplicateScanItem(id: id, path: "/x/" + id, relativePath: "Collections/c/" + id, size: 4, modifiedNs: 0, fileIdentity: id, collectionIDs: cols)
        }
        let a = item("a", ["child", "parent"]), b = item("b", ["child", "parent"]), w = item("w", ["work"])
        #expect(DuplicateAnalyzer.collectionKeys(a) == ["child"])
        #expect(!DuplicateAnalyzer.kinds(refs: [a, b], physicalCount: 2, sha: "s", existingDestination: [:]).contains(.duplicateCollectionMembership))
        #expect(DuplicateAnalyzer.kinds(refs: [a, w], physicalCount: 2, sha: "s", existingDestination: [:]).contains(.duplicateCollectionMembership))
    }
}
