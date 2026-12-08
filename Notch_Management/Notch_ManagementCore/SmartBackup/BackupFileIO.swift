import CryptoKit
import Foundation

// MARK: - Smart Backup 파일 입출력(복사·동기화·작은 파일의 안전한 쓰기)
//
// 데이터만 복사한다(xattr·리소스 포크 없음 — FAT/exFAT에 `._*`가 생기지 않게). 버퍼는 1MiB, 파일 전체를 메모리에 올리지 않는다.

nonisolated enum BackupFileIO {
    static let bufferSize = 1 << 20

    nonisolated struct CopyResult: Sendable {
        var sha256: String
        var bytes: Int64
        /// F_FULLFSYNC가 됐으면 true(안 되면 fsync로 대신).
        var fullFsync: Bool
    }

    /// 열린 파일을 매체까지 내려쓴다: F_FULLFSYNC → 실패하면 fsync. 어느 쪽이 됐는지 돌려준다.
    @discardableResult
    static func sync(_ fd: Int32) throws -> Bool {
        if fcntl(fd, F_FULLFSYNC) == 0 { return true }
        guard fsync(fd) == 0 else { throw BackupError.io("fsync 실패(errno \(errno))") }
        return false
    }

    /// `source`를 `temp`(새 파일 — 이미 있으면 실패)로 복사하면서 SHA-256을 계산하고 동기화한다.
    static func copyStreaming(from source: URL, to temp: URL, progress: (Int64) -> Void = { _ in },
                              cancelled: () -> Bool = { false }) throws -> CopyResult {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw BackupError.io("임시 파일을 만들지 못했습니다(errno \(errno)): \(temp.lastPathComponent)") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var hasher = SHA256()
        var total: Int64 = 0
        do {
            while true {
                if cancelled() { throw BackupError.cancelled }
                let data = try autoreleasepool { try input.read(upToCount: bufferSize) } ?? Data()
                if data.isEmpty { break }
                try output.write(contentsOf: data)
                hasher.update(data: data)
                total += Int64(data.count)
                progress(total)
            }
            let full = try sync(fd)
            try output.close()
            return CopyResult(sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(), bytes: total, fullFsync: full)
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// 다시 읽어 SHA-256(닫은 뒤 — 매체에 쓰인 내용을 확인).
    static func sha256(of url: URL, cancelled: () -> Bool = { false }) throws -> String {
        do { return try ArchiveHashing.sha256(of: url, cancelled: cancelled) } catch is CancellationError { throw BackupError.cancelled }
    }

    /// 작은 파일(매니페스트·세대·저널 요약)을 안전하게 쓴다: 임시 파일 → 동기화 → 이름 바꾸기. `exclusive`면 이미 있을 때 실패.
    static func writeSmallFile(_ data: Data, to url: URL, exclusive: Bool = false) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if exclusive, fm.fileExists(atPath: url.path) { throw BackupError.io("이미 있습니다: \(url.lastPathComponent)") }
        let temp = url.deletingLastPathComponent().appendingPathComponent("\(BackupLayout.tempPrefix)\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw BackupError.io("쓰지 못했습니다(errno \(errno)): \(url.lastPathComponent)") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try sync(fd)
            try handle.close()
            if !exclusive, fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            guard rename(temp.path, url.path) == 0 else { throw BackupError.io("이름 바꾸기 실패(errno \(errno)): \(url.lastPathComponent)") }
        } catch {
            try? handle.close()
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// 겹치는 이름이 없을 때만 옮긴다(exFAT·FAT32는 원자적 배타 rename을 보장하지 않으므로 존재를 먼저 확인).
    static func moveNoReplace(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: to.path) else { throw BackupError.io("대상이 이미 있습니다: \(to.lastPathComponent)") }
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let err = errno
        if err == EEXIST { throw BackupError.io("대상이 이미 있습니다: \(to.lastPathComponent)") }
        // 일부 볼륨은 RENAME_EXCL을 지원하지 않는다(ENOTSUP/EINVAL) — 위에서 존재를 확인했으므로 일반 rename.
        guard rename(from.path, to.path) == 0 else { throw BackupError.io("옮기지 못했습니다(errno \(errno)): \(to.lastPathComponent)") }
    }

    static func fingerprint(of url: URL) -> BackupSourceFingerprint? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        let ns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return BackupSourceFingerprint(size: Int64(st.st_size), modifiedNs: ns, fileIdentity: "\(st.st_dev):\(st.st_ino)")
    }

    static func freeSpace(at url: URL) -> Int64? {
        // 수정(B7 파일시스템 시험): 외장(비부트) 볼륨은 ...ForImportantUsage가 nil이 아니라 0을 돌려준다(2026-11-18 APFS·exFAT·FAT32
        // 디스크 이미지 실측) — `??`로는 일반 여유 공간으로 넘어가지 않아 모든 외장 매체에서 계획이 "공간 부족"으로 막혔다. 0 이하면 일반 값.
        // 수정(B7 Gate D 시험): URL 객체는 자원 값을 캐시한다(런 루프가 없는 작업 스레드에서는 계속 남는다) — 같은 루트 URL로 다시 물으면
        // 처음 값(백업 전 여유 공간)이 그대로 나와 정리 전후 차이가 늘 0, 계획의 공간 검사도 옛 값이었다. 경로로 새 URL을 만들어 묻는다.
        var fresh = URL(fileURLWithPath: url.path)
        fresh.removeAllCachedResourceValues()
        let values = try? fresh.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

// MARK: - 이름 키 — BackupNames 규칙을 그대로 쓴다(한 곳에서만 정한다)

nonisolated enum BackupPathKey {
    /// NFC + 소문자(대소문자 무시 겹침 키).
    static func fold(_ s: String) -> String { BackupNames.foldKey(s) }
    /// 파일시스템에 쓸 수 있는 이름(금지 문자·예약 이름·끝 점/공백·길이·검사에서 숨는 이름 앞 `_`).
    static func sanitize(_ name: String) -> String { BackupNames.sanitizeComponent(name) }
}
