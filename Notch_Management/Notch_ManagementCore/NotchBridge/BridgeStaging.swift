import Foundation
import CryptoKit

// MARK: - 수신 파일 스테이징
//
// 받는 중인 바이트는 File Tray 폴더 밖의 스테이징 폴더에 `.partial`로 쓰고, 크기·SHA-256을 확인한 뒤에만
// 목적지(File Tray 날짜 폴더)로 확정한다. 확정은 목적지 폴더 안의 숨김 임시 파일로 복사한 뒤 rename —
// File Tray 스캔은 숨김 파일을 건너뛰므로 완성되기 전의 파일이 트레이에 보이지 않는다.

nonisolated enum BridgeChecksum {
    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 파일을 1MB씩 읽어 해시한다(대용량 파일을 메모리에 올리지 않는다).
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }
}

/// 한 파일의 수신 진행. 쓰면서 해시를 갱신한다.
nonisolated final class BridgeIncomingWriter: @unchecked Sendable {
    let partialURL: URL
    let expectedSize: Int64
    let expectedSHA256: String?
    private let handle: FileHandle
    private var hasher = SHA256()
    private(set) var written: Int64 = 0

    init(partialURL: URL, expectedSize: Int64, expectedSHA256: String?) throws {
        self.partialURL = partialURL
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256?.lowercased()
        FileManager.default.createFile(atPath: partialURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        handle = try FileHandle(forWritingTo: partialURL)
    }

    func append(_ data: Data) throws {
        guard written + Int64(data.count) <= expectedSize else {
            throw BridgeError(.transferInterrupted, detail: "body exceeds declared size")
        }
        try handle.write(contentsOf: data)
        hasher.update(data: data)
        written += Int64(data.count)
    }

    /// 크기·해시를 확인한다. 실패하면 `.partial`을 지운다.
    func verify() throws -> String {
        try handle.close()
        guard written == expectedSize else {
            discard()
            throw BridgeError(.transferInterrupted, detail: "size \(written) != \(expectedSize)")
        }
        let actual = BridgeChecksum.hex(hasher.finalize())
        if let expectedSHA256, expectedSHA256 != actual {
            discard()
            throw BridgeError(.checksumMismatch)
        }
        return actual
    }

    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: partialURL)
    }
}

nonisolated struct BridgeStaging: Sendable {
    let stagingDirectory: URL
    /// 확정된 파일에 남기는 확장 속성 — File Tray가 "수신" 표시와 보낸 기기 이름을 읽는다.
    static let originAttribute = "app.notchbridge.source"
    /// 저장 공간 여유분.
    static let reserveBytes: Int64 = 64 << 20

    init(stagingDirectory: URL) {
        self.stagingDirectory = stagingDirectory
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func makeWriter(sessionID: String, fileID: String, size: Int64, sha256: String?) throws -> BridgeIncomingWriter {
        try prepare()
        let safeID = "\(sessionID)-\(fileID)".unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
            .map(String.init).joined()
        let url = stagingDirectory.appendingPathComponent("\(safeID).partial")
        return try BridgeIncomingWriter(partialURL: url, expectedSize: size, expectedSHA256: sha256)
    }

    /// 목적지 볼륨에 `총 크기 + 여유분`이 있는지 본다.
    static func hasCapacity(for totalBytes: Int64, at directory: URL) -> Bool {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = values?.volumeAvailableCapacityForImportantUsage else { return true }
        return available >= totalBytes + reserveBytes
    }

    /// 검증된 `.partial`을 목적지 폴더로 확정한다 — 숨김 임시 이름으로 복사 후 rename, 같은 이름이 있으면 (1), (2)….
    func finalize(_ writer: BridgeIncomingWriter, fileName: String, into directory: URL, sourceAlias: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent(".notchbridge-\(UUID().uuidString).tmp")
        do {
            try fm.moveItem(at: writer.partialURL, to: temp)
        } catch {
            try fm.copyItem(at: writer.partialURL, to: temp)   // 다른 볼륨
            writer.discard()
        }
        setxattr(temp.path, Self.originAttribute, sourceAlias, sourceAlias.utf8.count, 0, 0)
        // 병렬 업로드에서 같은 이름이 동시에 확정될 수 있다 — 이름이 겹치면 다음 번호로 다시 시도한다.
        var lastError: Error?
        for _ in 0..<5 {
            let destination = Self.uniqueURL(in: directory, fileName: BridgeFileName.sanitize(fileName))
            do {
                try fm.moveItem(at: temp, to: destination)
                return destination
            } catch {
                lastError = error
                guard fm.fileExists(atPath: destination.path) else { break }
            }
        }
        try? fm.removeItem(at: temp)
        throw lastError ?? BridgeError(.storageInsufficient)
    }

    /// 검증된 `.partial`을 정해진 자리(폴더 임시 트리 안)로 옮긴다 — manifest 경로 그대로, 이름을 바꾸지 않는다(v0.1.3 B4).
    func place(_ writer: BridgeIncomingWriter, at destination: URL, sourceAlias: String) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw BridgeError(.protocolIncompatible, detail: "duplicate folder path") }
        do {
            try fm.moveItem(at: writer.partialURL, to: destination)
        } catch {
            try fm.copyItem(at: writer.partialURL, to: destination)   // 다른 볼륨
            writer.discard()
        }
        setxattr(destination.path, Self.originAttribute, sourceAlias, sourceAlias.utf8.count, 0, 0)
    }

    /// 앱이 중간에 끝나 남은 `.partial`을 지운다(재시작 복원).
    func cleanupLeftovers() {
        guard let items = try? FileManager.default.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension == "partial" {
            try? FileManager.default.removeItem(at: item)
        }
    }

    static func uniqueURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var index = 1
        repeat {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    /// File Tray가 읽는다 — 수신 파일이면 보낸 기기 이름, 아니면 nil.
    /// 수신 표시를 지운다(v0.1.3 B6) — 선반에 다시 올린 복사본이 받은 파일로 분류되지 않게. 원본에는 쓰지 않는다.
    static func clearOrigin(at url: URL) {
        _ = url.withUnsafeFileSystemRepresentation { path in
            path.map { removexattr($0, originAttribute, XATTR_NOFOLLOW) }
        }
    }

    static func origin(of url: URL) -> String? {
        let size = getxattr(url.path, originAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = getxattr(url.path, originAttribute, &buffer, size, 0, 0)
        guard read > 0 else { return nil }
        return String(decoding: buffer.prefix(read), as: UTF8.self)
    }
}
