import CryptoKit
import Foundation

// MARK: - Smart Archive — 해시 · 볼륨 · 위치 추적
//
// 해시는 1MiB씩 스트리밍한다(대용량 영상을 메모리에 올리지 않는다).
// 빠른 식별(quick hash)은 Travel Atlas sampledHash를 옮겼다 — 크기 + 앞·중간·끝 1MiB. 완전 중복 판정은 전체 SHA-256만 쓴다.

nonisolated enum ArchiveHashing {
    static let chunk = 1 << 20
    /// 이 크기 이하만 분석 단계에서 전체 해시를 계산한다(그보다 크면 quick hash, 전체 해시는 필요할 때).
    static let analysisFullHashLimit: Int64 = 256 << 20

    static func sha256(of url: URL, cancelled: () -> Bool = { false }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if cancelled() { throw CancellationError() }
            let data = try autoreleasepool { try handle.read(upToCount: chunk) } ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func quickHash(of url: URL, size: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        hasher.update(data: Data("size:\(size)\n".utf8))
        let sample = Int64(chunk)
        for offset in [0, max(0, size / 2 - sample / 2), max(0, size - sample)] {
            try handle.seek(toOffset: UInt64(offset))
            hasher.update(data: try handle.read(upToCount: Int(min(sample, size))) ?? Data())
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum ArchivePaths {
    /// DB 키로 쓰는 정규 경로 — 부모 폴더의 실제 경로(`canonicalPath`, 심볼릭 링크·/private 해석) + 파일 이름.
    /// `standardizedFileURL`은 파일이 있을 때만 /private를 떼어, 지운 직후의 같은 파일이 다른 경로가 됐다(B1 앱 테스트에서 재현).
    /// 부모 폴더는 파일을 지운 뒤에도 남아 있어 결과가 존재 여부와 무관하다.
    static func canonical(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        return directory(parent) + "/" + url.lastPathComponent
    }

    /// 폴더 자체의 정규 경로(저장 폴더·아카이브 루트).
    static func directory(_ url: URL) -> String {
        // 링크를 먼저 해석하고(마지막 성분이 링크여도) 그 실제 폴더의 canonicalPath를 쓴다(/var → /private/var까지).
        let resolved = url.resolvingSymlinksInPath()
        if let canonical = try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath { return canonical }
        let path = resolved.path
        return path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
    }
}

nonisolated enum ArchiveVolumes {
    /// 같은 볼륨이면 이름 바꾸기(복사 없음), 다르면 복사 → 검증 → 확정 → 원본 정리.
    static func identifier(of url: URL) -> String? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        guard let value = try? probe.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else { return nil }
        return String(describing: value)
    }

    static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        guard let left = identifier(of: a), let right = identifier(of: b) else { return false }
        return left == right
    }

    static func uuid(of url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    static func availableCapacity(at directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func mountedUUIDs() -> Set<String> {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        return Set(urls.compactMap { uuid(of: $0) })
    }
}

/// 파일 위치 확인 결과.
nonisolated struct ArchiveLocationCheck: Equatable, Sendable {
    var status: ArchiveLocationStatus
    /// 찾은 현재 경로(이동·이름 변경을 Bookmark로 따라간 경우 새 경로). 못 찾으면 nil.
    var path: String?
    /// 오래된 Bookmark를 새로 만든 값.
    var refreshedBookmark: Data?
}

nonisolated enum ArchiveLocator {
    /// 비샌드박스 앱이라 보안 범위 없는 Bookmark면 충분하다.
    static func bookmark(for path: String) -> Data? {
        try? URL(fileURLWithPath: path).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// 위치 확인 — Bookmark로 이동·이름 변경을 따라가고, 볼륨이 연결되지 않았으면 STORAGE_OFFLINE(삭제로 보지 않는다).
    static func check(path: String?, bookmark: Data?, volumeUUID: String?, mounted: Set<String>,
                      exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveLocationCheck {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                  relativeTo: nil, bookmarkDataIsStale: &stale), exists(url.path) {
                let resolved = url.standardizedFileURL.path
                let refreshed = stale ? Self.bookmark(for: resolved) : nil
                let moved = path.map { URL(fileURLWithPath: $0).standardizedFileURL.path != resolved } ?? true
                return ArchiveLocationCheck(status: moved ? .updated : .verified, path: resolved, refreshedBookmark: refreshed)
            }
        }
        if let volumeUUID, !mounted.contains(volumeUUID) {
            return ArchiveLocationCheck(status: .offline, path: nil, refreshedBookmark: nil)
        }
        if let path, exists(path) {
            return ArchiveLocationCheck(status: .verified, path: path, refreshedBookmark: bookmark == nil ? nil : Self.bookmark(for: path))
        }
        return ArchiveLocationCheck(status: bookmark == nil ? .unknown : .missing, path: nil, refreshedBookmark: nil)
    }
}
