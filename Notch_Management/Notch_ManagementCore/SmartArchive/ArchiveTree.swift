import CryptoKit
import Foundation

// MARK: - Smart Archive — 폴더 항목(트리) 측정·내용 지문 (v0.1.3 B8)
//
// 선반의 폴더는 레코드 하나(원자 단위)다 — 자식 파일에는 레코드를 만들지 않는다(current_path UNIQUE·저널 1작업 = 경로 1쌍을 지킨다).
// 보관·되돌리기는 폴더를 통째로 옮긴다. 다른 볼륨으로 옮길 때는 복사본의 트리 지문이 원본과 같을 때만 확정하고,
// 원본은 그 뒤에도 지문이 그대로일 때만 지운다(파일의 SHA-256 규칙과 같은 원칙).
// 링크는 따라가지 않는다(링크 자체만 기록). `.DS_Store`는 Finder가 언제든 만들므로 지문·개수에서 뺀다(복사는 된다).

nonisolated struct ArchiveTreeSummary: Equatable, Sendable {
    var fileCount: Int
    var folderCount: Int
    var bytes: Int64
}

nonisolated enum ArchiveTreeError: Error, Equatable {
    case tooDeep(String)
    case tooMany(String)
    case unreadable(String)
}

nonisolated enum ArchiveTree {
    static let entryLimit = 200_000
    static let depthLimit = 256
    static let ignoredNames: Set<String> = [".DS_Store"]

    /// 링크를 따라가지 않고 본 종류.
    static func type(of path: String) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
    }

    static func isDirectory(_ path: String) -> Bool { type(of: path) == .typeDirectory }

    /// 폴더 안 파일 수·하위 폴더 수·파일 크기 합. 읽지 못하는 하위 항목이 있거나 상한을 넘으면 nil(크기를 추측하지 않는다).
    static func measure(_ path: String) -> ArchiveTreeSummary? {
        var summary = ArchiveTreeSummary(fileCount: 0, folderCount: 0, bytes: 0)
        do {
            try walk(path) { _, kind, full in
                switch kind {
                case .directory: summary.folderCount += 1
                case .file: summary.fileCount += 1; summary.bytes += fileSize(full)
                case .link, .other: summary.fileCount += 1
                }
            }
        } catch { return nil }
        return summary
    }

    /// 트리 지문 — 정렬한 (종류, NFC 상대 경로, 크기, SHA-256) 목록의 SHA-256. 파일 SHA-256과 섞이지 않게 "tree:"를 붙인다.
    static func digest(of path: String) throws -> String {
        var hasher = SHA256()
        try walk(path) { relative, kind, full in
            let line: String
            switch kind {
            case .directory: line = "D\t\(relative)\n"
            case .file: line = "F\t\(relative)\t\(fileSize(full))\t\(try ArchiveHashing.sha256(of: URL(fileURLWithPath: full)))\n"
            case .link: line = "L\t\(relative)\t\((try? FileManager.default.destinationOfSymbolicLink(atPath: full)) ?? "")\n"
            case .other: line = "O\t\(relative)\n"
            }
            hasher.update(data: Data(line.utf8))
        }
        return "tree:" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 파일이면 SHA-256, 폴더면 트리 지문.
    static func contentDigest(of path: String) throws -> String {
        isDirectory(path) ? try digest(of: path) : try ArchiveHashing.sha256(of: URL(fileURLWithPath: path))
    }

    /// 겹치지 않는 이름 — 파일은 "이름 (n).확장자"(`BridgeStaging.uniqueURL`과 같음), 폴더는 점이 있어도 "이름 (n)".
    static func numbered(_ name: String, _ index: Int, isDirectory: Bool) -> String {
        if isDirectory { return "\(name) (\(index))" }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        return ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
    }

    static func uniqueURL(in directory: URL, name: String, isDirectory: Bool) -> URL {
        guard isDirectory else { return BridgeStaging.uniqueURL(in: directory, fileName: name) }
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(name)
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(numbered(name, index, isDirectory: true))
            index += 1
        }
        return candidate
    }

    /// `inner`가 `outer`와 같거나 그 안인가(표준화한 경로 기준).
    static func isSameOrInside(_ inner: String, _ outer: String) -> Bool {
        let a = URL(fileURLWithPath: inner).standardizedFileURL.path, b = URL(fileURLWithPath: outer).standardizedFileURL.path
        return a == b || a.hasPrefix(b.hasSuffix("/") ? b : b + "/")
    }

    // MARK: 내부

    enum Kind { case directory, file, link, other }

    private static func fileSize(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 깊이 우선, 이름(NFC) 순. 루트 자신은 부르지 않는다.
    private static func walk(_ root: String, visit: (_ relative: String, _ kind: Kind, _ fullPath: String) throws -> Void) throws {
        var seen = 0
        func descend(_ directory: String, _ prefix: String, _ depth: Int) throws {
            guard depth <= depthLimit else { throw ArchiveTreeError.tooDeep(directory) }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: directory) } catch { throw ArchiveTreeError.unreadable(directory) }
            let sorted = names.filter { !ignoredNames.contains($0) }
                .map { (key: $0.precomposedStringWithCanonicalMapping, name: $0) }.sorted { $0.key < $1.key }
            for item in sorted {
                seen += 1
                guard seen <= entryLimit else { throw ArchiveTreeError.tooMany(root) }
                let full = (directory as NSString).appendingPathComponent(item.name)
                let relative = prefix.isEmpty ? item.key : prefix + "/" + item.key
                switch type(of: full) {
                case .typeDirectory?:
                    try visit(relative, .directory, full)
                    try descend(full, relative, depth + 1)
                case .typeRegular?: try visit(relative, .file, full)
                case .typeSymbolicLink?: try visit(relative, .link, full)
                case nil: throw ArchiveTreeError.unreadable(full)
                default: try visit(relative, .other, full)
                }
            }
        }
        try descend(root, "", 0)
    }
}
