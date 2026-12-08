import Foundation
import UniformTypeIdentifiers

// MARK: - 폴더 보내기 — 펼치기 · manifest 만들기 (v0.1.3 Build 4, 계약 §3.4)
//
// 심볼릭 링크·별칭은 따라가지 않고 건너뛴다. 건너뛴 항목·읽을 수 없는 항목·계약 경로 규칙에 맞지 않는 이름
// (macOS는 `con.txt`·끝 점·`:`·`?` 등을 허용하지만 Windows·계약은 거부한다)은 세어서 기록·화면에 보인다 —
// 그런 파일 하나 때문에 상대가 manifest 전체를 400으로 거절하지 않게, 보내기 전에 같은 규칙으로 걸러 낸다.
// `.DS_Store`(Finder 보기 설정)는 사용자 파일이 아니므로 세지 않고 뺀다.

nonisolated enum BridgeFolderScanError: Error, Equatable {
    case tooManyFiles
    case cancelled
    case unreadableRoot
}

nonisolated struct BridgeFolderScan: Sendable {
    nonisolated struct File: Sendable {
        let url: URL
        /// 루트 이름을 포함한 NFC 상대 경로.
        let relativePath: String
        let size: Int64
    }

    let rootName: String
    /// 루트 이름이 계약 규칙에 맞는지 — 맞지 않으면 이 폴더는 구조 없이(파일만) 보낸다.
    let rootIsValid: Bool
    var files: [File] = []
    /// 안에 보낼 것이 없는 폴더(빈 폴더) — 루트 자신일 수도 있다.
    var emptyDirectories: [String] = []
    var skipped = 0
    var unreadable = 0
    var invalidNames = 0

    static let ignoredNames: Set<String> = [".DS_Store"]

    /// 폴더를 펼친다(따라가지 않음). `budget`을 넘는 파일이 나오면 tooManyFiles.
    static func scan(folder: URL, rootName raw: String, budget: Int, isCancelled: () -> Bool = { false }) throws -> BridgeFolderScan {
        let rootName = BridgeFolderPath.nfc(raw)
        let rootIsValid = BridgeFolderPath.violation(of: rootName) == nil && BridgeFolderPath.components(rootName).count == 1
        var scan = BridgeFolderScan(rootName: rootName, rootIsValid: rootIsValid)
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey]
        let keySet = Set(keys)
        // 이름 검사용 루트 — 루트 이름이 규칙에 맞지 않아도 안의 이름은 따로 검사한다.
        let checkRoot = rootIsValid ? rootName : "R"
        var stack: [(URL, [String])] = [(folder, [])]
        var fileCount = 0
        while let (directory, relative) = stack.popLast() {
            if isCancelled() { throw BridgeFolderScanError.cancelled }
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
            } catch {
                if relative.isEmpty { throw BridgeFolderScanError.unreadableRoot }
                scan.unreadable += 1
                continue
            }
            var kept = 0
            var siblings = Set<String>()
            for (offset, child) in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
                if offset % 256 == 255, isCancelled() { throw BridgeFolderScanError.cancelled }   // 파일이 많은 폴더 하나에서도 취소를 듣는다
                let name = BridgeFolderPath.nfc(child.lastPathComponent)
                if ignoredNames.contains(name) { continue }
                guard let values = try? child.resourceValues(forKeys: keySet) else { scan.unreadable += 1; continue }
                if values.isSymbolicLink == true || values.isAliasFile == true { scan.skipped += 1; continue }
                let isDirectory = values.isDirectory == true
                guard isDirectory || values.isRegularFile == true else { scan.skipped += 1; continue }   // 소켓·장치 등
                let parts = relative + [name]
                // 같은 폴더 안에서 대소문자·NFC만 다른 이름(대소문자 구분 볼륨)도 받는 쪽에서 부딪히므로 뒤의 것을 뺀다.
                guard BridgeFolderPath.violation(of: ([checkRoot] + parts).joined(separator: "/")) == nil,
                      siblings.insert(name.lowercased()).inserted else { scan.invalidNames += 1; continue }
                if isDirectory {
                    stack.append((child, parts))
                    kept += 1
                    continue
                }
                guard fm.isReadableFile(atPath: child.path) else { scan.unreadable += 1; continue }
                fileCount += 1
                if fileCount > budget { throw BridgeFolderScanError.tooManyFiles }
                scan.files.append(File(url: child, relativePath: ([rootName] + parts).joined(separator: "/"),
                                       size: Int64(values.fileSize ?? 0)))
                kept += 1
            }
            if kept == 0 { scan.emptyDirectories.append(([rootName] + relative).joined(separator: "/")) }
        }
        scan.files.sort { $0.relativePath < $1.relativePath }
        scan.emptyDirectories.sort()
        return scan
    }

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

nonisolated enum BridgeFolderSend {
    /// 여러 폴더를 함께 보낼 때 루트 이름은 대소문자 무시로 달라야 한다 — 겹치면 `이름 (1)`.
    static func uniqueRootName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name.lowercased()) else { return name }
        var index = 1
        while taken.contains("\(name) (\(index))".lowercased()) { index += 1 }
        return "\(name) (\(index))"
    }

    static func mimeType(for url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// 보낼 기록에서 manifest를 만든다. 파일 ID는 기록 순서의 `f<index>`(prepare-upload·가져가기와 같다).
    /// 구조를 지키는 폴더(`structureKept != false`)의 파일만 넣고, `includeDirectories`면 빈 폴더도 넣는다.
    /// 항목이 하나도 없는 루트는 넣지 않고(Rust 받는 쪽은 "unused root"·"empty manifest"를 거절한다), 항목이 없으면 nil.
    static func manifest(for record: BridgeTransferRecord, includeDirectories: Bool,
                         modified: (String) -> Date? = Self.modificationDate) -> BridgeFolderManifestDTO? {
        let folders = (record.folders ?? []).filter { $0.structureKept != false && $0.fileCount != nil }
        guard !folders.isEmpty else { return nil }
        let roots = folders.map(\.name)
        let rootKeys = Set(roots)
        var entries: [BridgeFolderEntryDTO] = []
        var total: Int64 = 0
        for (index, file) in record.files.enumerated() {
            guard let relative = file.relativePath, let root = BridgeFolderPath.components(relative).first, rootKeys.contains(root) else { continue }
            entries.append(.file(id: "f\(index)", relativePath: relative, size: file.size,
                                 modified: file.path.flatMap(modified).map(iso8601), sha256: file.sha256))
            total += file.size
        }
        if includeDirectories {
            var index = 0
            for folder in folders {
                for directory in folder.emptyDirectories ?? [] {
                    entries.append(.directory(id: "d\(index)", relativePath: directory))
                    index += 1
                }
            }
        }
        let used = Set(entries.compactMap { BridgeFolderPath.components($0.relativePath).first })
        guard !entries.isEmpty else { return nil }
        return BridgeFolderManifestDTO(manifestVersion: BridgeFolderLimits.manifestVersion, batchId: record.id.uuidString,
                                       roots: roots.filter { used.contains($0) }, entries: entries, totalBytes: total)
    }

    static func modificationDate(_ path: String) -> Date? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// ISO-8601 UTC("2026-11-16T10:00:00Z").
    static func iso8601(_ date: Date) -> String { date.ISO8601Format() }
}
