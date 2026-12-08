import Foundation

// MARK: - Smart Backup 해시(캐시) · 원본 지문 · 읽기 전용 열거 (v0.1.3 B7, 지시서 §6.3)
//
// 백업 전 검사·기존 저장소 검사·엔진이 같은 해시 경로를 쓴다 — 실제 읽기는 `ArchiveHashing.sha256(of:cancelled:)`(1MiB 스트리밍) 하나뿐이다.
// 원칙: 심볼릭 링크를 따라가지 않는다(lstat), 일반 파일만 연다(FIFO를 열면 멈춘다), 아무것도 쓰지 않는다(xattr·이름·시각 그대로).

/// lstat 한 번의 결과(종류 + 지문).
nonisolated struct BackupFileStat: Hashable, Sendable {
    nonisolated enum Kind: String, Hashable, Sendable { case regular, directory, symlink, special }
    var kind: Kind
    var fingerprint: BackupSourceFingerprint
}

nonisolated enum BackupHashError: Error, Equatable, Sendable {
    /// 경로에 파일이 없다(검사 뒤 사라짐).
    case missing(path: String)
    /// 열거나 읽지 못함(권한·입출력 오류). detail은 진단용("도메인#코드" 또는 errno 이름).
    case unreadable(path: String, detail: String)
    /// 일반 파일이 아니다(심볼릭 링크·FIFO·장치·폴더) — 열지 않는다.
    case notRegularFile(path: String, kind: BackupFileStat.Kind)
    /// 검사(열거) 때의 지문과 해시 직전 지문이 다르다.
    case changedSinceScan(path: String)
    /// 해시하는 동안 바뀌었다(해시 뒤 다시 잰 지문이 다름) — TYPE 7.
    case changedDuringHash(path: String)
    case cancelled

    /// `DuplicateScanError.reason`·`BackupExcludedSource.reason`과 같은 어휘.
    var reason: String {
        switch self {
        case .missing: return "missing"
        case .unreadable: return "unreadable"
        case .notRegularFile(_, let kind): return kind == .symlink ? "symlink" : "special"
        case .changedSinceScan: return "changed-during-scan"
        case .changedDuringHash: return "changed-during-hash"
        case .cancelled: return "cancelled"
        }
    }
}

// MARK: 원본 지문(lstat — 링크를 따라가지 않는다)

nonisolated enum BackupFingerprinter {
    /// 크기·수정 시각(ns, st_mtimespec)·"dev:ino". 심볼릭 링크면 링크 자신의 지문이다.
    static func fingerprint(of url: URL) throws -> BackupSourceFingerprint {
        try inspect(path: url.path).fingerprint
    }

    static func inspect(path: String) throws -> BackupFileStat {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { throw BackupHashError.missing(path: path) }
            throw BackupHashError.unreadable(path: path, detail: String(cString: strerror(code)))
        }
        let kind: BackupFileStat.Kind
        switch info.st_mode & S_IFMT {
        case S_IFREG: kind = .regular
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .special
        }
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        return BackupFileStat(kind: kind, fingerprint: BackupSourceFingerprint(size: Int64(info.st_size), modifiedNs: modified,
                                                                              fileIdentity: "\(info.st_dev):\(info.st_ino)"))
    }

    /// 같은 파일 상태인지 — 기대 지문에 식별자가 없으면 크기·시각만 본다.
    static func matches(_ current: BackupSourceFingerprint, expected: BackupSourceFingerprint) -> Bool {
        guard current.size == expected.size, current.modifiedNs == expected.modifiedNs else { return false }
        guard let identity = expected.fileIdentity else { return true }
        return current.fileIdentity == identity
    }
}

// MARK: 해시(신뢰 캐시 + 변경 감지)

/// SHA-256 계산기 하나(검사·엔진 공용). 스레드 안전 — 카운터는 잠금으로 보호한다.
/// 시험용 주입: `contentHash`(실제 읽기), `stat`(해시 전후 지문) — 합성 100,000건 시험은 둘 다 바꿔 파일 입출력 없이 돈다.
nonisolated final class BackupHasher: @unchecked Sendable {
    typealias ContentHash = @Sendable (String, () -> Bool) throws -> String
    typealias Stat = @Sendable (String) throws -> BackupFileStat

    static let streamingContentHash: ContentHash = { path, cancelled in
        try ArchiveHashing.sha256(of: URL(fileURLWithPath: path), cancelled: cancelled)
    }
    static let lstatInspector: Stat = { try BackupFingerprinter.inspect(path: $0) }

    let cache: BackupHashCache?
    private let contentHash: ContentHash
    private let stat: Stat
    private let lock = NSLock()
    private var hits = 0
    private var hashed = 0
    private var bytes: Int64 = 0

    init(cache: BackupHashCache?, contentHash: @escaping ContentHash = BackupHasher.streamingContentHash,
         stat: @escaping Stat = BackupHasher.lstatInspector) {
        self.cache = cache
        self.contentHash = contentHash
        self.stat = stat
    }

    var cacheHits: Int { lock.lock(); defer { lock.unlock() }; return hits }
    var filesHashed: Int { lock.lock(); defer { lock.unlock() }; return hashed }
    var bytesHashed: Int64 { lock.lock(); defer { lock.unlock() }; return bytes }

    func resetCounters() { lock.lock(); hits = 0; hashed = 0; bytes = 0; lock.unlock() }

    /// `fingerprint`는 호출자가 알고 있는 지금 상태(검사 때 잰 값). 순서:
    /// lstat(일반 파일·지문 일치 확인) → 캐시(useCache이고 경로+크기+시각+식별자 일치) → 스트리밍 해시 → 다시 lstat(바뀌었으면 TYPE 7, 캐시에 넣지 않음).
    /// 정리 실행 직전 재검증은 `useCache: false`로 부른다.
    func sha256(path: String, fingerprint: BackupSourceFingerprint, useCache: Bool, cancelled: () -> Bool = { false }) throws -> String {
        if cancelled() { throw BackupHashError.cancelled }
        let before = try stat(path)
        guard before.kind == .regular else { throw BackupHashError.notRegularFile(path: path, kind: before.kind) }
        guard BackupFingerprinter.matches(before.fingerprint, expected: fingerprint) else { throw BackupHashError.changedSinceScan(path: path) }
        let key = BackupHashCacheKey(path: path, size: fingerprint.size, modifiedNs: fingerprint.modifiedNs, fileIdentity: fingerprint.fileIdentity)
        if useCache, let cached = cache?.lookup(key) {
            lock.lock(); hits += 1; lock.unlock()
            return cached
        }
        let digest: String
        do {
            digest = try contentHash(path, cancelled)
        } catch is CancellationError {
            throw BackupHashError.cancelled
        } catch let error as BackupHashError {
            throw error
        } catch {
            let ns = error as NSError
            throw BackupHashError.unreadable(path: path, detail: "\(ns.domain)#\(ns.code)")
        }
        let after: BackupFileStat
        do { after = try stat(path) } catch { throw BackupHashError.changedDuringHash(path: path) }
        guard after.kind == .regular, BackupFingerprinter.matches(after.fingerprint, expected: fingerprint) else {
            throw BackupHashError.changedDuringHash(path: path)
        }
        cache?.store(key, sha256: digest)
        lock.lock(); hashed += 1; bytes += fingerprint.size; lock.unlock()
        return digest
    }
}

// MARK: 읽기 전용 열거

/// 검사 루트 아래를 재귀로 연다 — 링크를 따라가지 않고, `BackupLayout.isIgnored` 이름은 모든 단계에서 건너뛴다.
/// 아무것도 쓰지 않는다(lstat·readdir만). 읽지 못한 폴더·파일은 오류로 남기고 계속한다(전체를 멈추지 않는다).
nonisolated enum BackupTreeScanner {
    /// - items: 일반 파일만. `id`·`relativePath` = 루트 기준 NFC `/` 경로, `path` = 디스크의 실제 이름 그대로.
    /// - folderCount: 루트 아래 폴더 수(루트 자신·무시한 폴더 제외).
    /// - errors: "symlink" | "special" | "unreadable" | "missing" | "directory-revisit" | "cancelled"(루트 경로로 한 건).
    static func scan(root: URL, cancelled: () -> Bool = { false },
                     progress: (DuplicateAnalysisProgress) -> Void = { _ in }) -> (items: [DuplicateScanItem], folderCount: Int, errors: [DuplicateScanError]) {
        let rootPath = root.path.count > 1 && root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        var items: [DuplicateScanItem] = []
        var errors: [DuplicateScanError] = []
        var folderCount = 0
        var bytes: Int64 = 0
        var visited: Set<String> = []

        switch Result(catching: { try BackupFingerprinter.inspect(path: rootPath) }) {
        case .success(let info) where info.kind == .directory:
            visited.insert(info.fingerprint.fileIdentity ?? rootPath)
        case .success(let info):
            errors.append(.init(path: rootPath, reason: info.kind == .symlink ? "symlink" : "special"))
            return (items, 0, errors)
        case .failure(let error):
            errors.append(.init(path: rootPath, reason: (error as? BackupHashError)?.reason ?? "unreadable"))
            return (items, 0, errors)
        }

        // (실제 경로, 루트 기준 성분들)
        var stack: [(String, [String])] = [(rootPath, [])]
        while let entry = stack.popLast() {
            let (directory, components) = entry
            if cancelled() {
                errors.append(.init(path: rootPath, reason: "cancelled"))
                break
            }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: directory).sorted()
            } catch {
                errors.append(.init(path: directory, reason: "unreadable"))
                continue
            }
            var subdirectories: [(String, [String])] = []
            for name in names where !BackupLayout.isIgnored(name) {
                let path = directory == "/" ? "/" + name : directory + "/" + name
                let info: BackupFileStat
                do { info = try BackupFingerprinter.inspect(path: path) } catch {
                    errors.append(.init(path: path, reason: (error as? BackupHashError)?.reason ?? "unreadable"))
                    continue
                }
                switch info.kind {
                case .directory:
                    // HFS+ 디렉터리 하드 링크(Time Machine) 등으로 같은 폴더를 두 번 열지 않는다.
                    guard visited.insert(info.fingerprint.fileIdentity ?? path).inserted else {
                        errors.append(.init(path: path, reason: "directory-revisit")); continue
                    }
                    folderCount += 1
                    subdirectories.append((path, components + [name]))
                case .regular:
                    let relative = (components + [name]).joined(separator: "/").precomposedStringWithCanonicalMapping
                    items.append(DuplicateScanItem(id: relative, path: path, relativePath: relative, size: info.fingerprint.size,
                                                   modifiedNs: info.fingerprint.modifiedNs, fileIdentity: info.fingerprint.fileIdentity))
                    bytes += info.fingerprint.size
                    if items.count % 500 == 0 {
                        progress(DuplicateAnalysisProgress(phase: .enumerating, completedFiles: items.count, totalFiles: 0, completedBytes: bytes, totalBytes: 0))
                    }
                case .symlink:
                    errors.append(.init(path: path, reason: "symlink"))
                case .special:
                    errors.append(.init(path: path, reason: "special"))
                }
            }
            // 이름 순서대로 열도록 뒤집어 쌓는다(결과 순서 결정적).
            stack.append(contentsOf: subdirectories.reversed())
        }
        progress(DuplicateAnalysisProgress(phase: .enumerating, completedFiles: items.count, totalFiles: items.count, completedBytes: bytes, totalBytes: bytes))
        return (items, folderCount, errors)
    }
}
