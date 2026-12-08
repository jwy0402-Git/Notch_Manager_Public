import Foundation

// MARK: - Smart Archive — 폴더 항목 안 파일(중첩 항목): 열거 · 메타데이터 캐시 · 논리 소속 (v0.1.3 B9, 스키마 v8)
//
// 선반의 폴더는 레코드 하나다(B8). 그래서 B8까지는 폴더 안의 파일이 세부 분류·분석 대상에 들지 못했다.
// B9: 폴더 안 파일을 (폴더 레코드 ID, NFC 상대 경로)로 가리키는 "중첩 항목"으로 다룬다. `file_records`에 넣지 않는다 —
//   넣으면 보관 계획이 폴더 안 파일을 꺼내 옮기려 하고, 폴더를 통째로 옮기면 자식 경로가 낡고, 백업이 같은 파일을 두 번 싣는다.
// 실제 경로는 매번 "폴더 레코드의 현재 경로 + 상대 경로"로 푼다 — 폴더를 통째로 옮겨도 소속이 따라간다.
// 여기서는 아무 파일도 옮기거나 지우지 않는다(읽기만).

/// 분류 엔진에 넘기는 중첩 항목의 가상 ID — `n|<폴더 레코드 ID>|<상대 경로>`. 레코드 ID(UUID)와 겹치지 않는다.
nonisolated enum ArchiveNestedID {
    static let prefix = "n|"

    static func make(folderID: String, relativePath: String) -> String { "\(prefix)\(folderID)|\(relativePath)" }

    static func parse(_ id: String) -> (folderID: String, relativePath: String)? {
        guard id.hasPrefix(prefix) else { return nil }
        let rest = id.dropFirst(prefix.count)
        guard let bar = rest.firstIndex(of: "|") else { return nil }
        let folder = String(rest[..<bar]), path = String(rest[rest.index(after: bar)...])
        return folder.isEmpty || path.isEmpty ? nil : (folder, path)
    }

    static func isNested(_ id: String) -> Bool { id.hasPrefix(prefix) }
}

/// 분석에서 뺀 이유. 조용히 빼지 않고 사유와 함께 남긴다.
nonisolated enum ArchiveNestedExclusion: String, Sendable, CaseIterable {
    case symlink, hidden, package, unreadable, special, limit

    var label: String {
        switch self {
        case .symlink: return "링크(따라가지 않음)"
        case .hidden: return "숨김 파일"
        case .package: return "패키지(하나의 문서로 취급)"
        case .unreadable: return "읽을 수 없음"
        case .special: return "일반 파일 아님"
        case .limit: return "항목 수 상한 초과"
        }
    }
}

nonisolated enum ArchiveNestedScanState: String, Sendable {
    case notScanned = "NOT_SCANNED"
    case scanning = "SCANNING"
    case scanned = "SCANNED"
    /// 일부 항목을 읽지 못했거나 중단됐다.
    case partial = "PARTIAL"
    case failed = "FAILED"
    case sourceMissing = "SOURCE_MISSING"
    case permissionRequired = "PERMISSION_REQUIRED"
    case changedSinceScan = "CHANGED_SINCE_SCAN"

    var label: String {
        switch self {
        case .notScanned: return "분석 전"
        case .scanning: return "분석 중"
        case .scanned: return "분석됨"
        case .partial: return "일부만 분석됨"
        case .failed: return "분석 실패"
        case .sourceMissing: return "폴더 없음"
        case .permissionRequired: return "권한 필요"
        case .changedSinceScan: return "분석 뒤 바뀜"
        }
    }
}

nonisolated struct ArchiveNestedScan: Equatable, Sendable, Identifiable {
    var folderID: String
    var state: ArchiveNestedScanState
    var rootPath: String?
    var fileCount = 0
    var folderCount = 0
    var totalBytes: Int64 = 0
    var excludedCount = 0
    var error: String?
    var scannedAt: Date?
    var id: String { folderID }
}

/// 폴더 안 파일 하나(분석 캐시). `exclusion`이 있으면 분류 후보가 아니다.
nonisolated struct ArchiveNestedEntry: Equatable, Sendable, Identifiable {
    var folderID: String
    var relativePath: String
    var size: Int64 = 0
    var modifiedNS: Int64 = 0
    var ext = ""
    var captureDate: Date?
    var captureSource: ArchiveCaptureSource = .unknown
    var latitude: Double?
    var longitude: Double?
    var sha256: String?
    var exclusion: ArchiveNestedExclusion?

    var id: String { ArchiveNestedID.make(folderID: folderID, relativePath: relativePath) }
    var fileName: String { (relativePath as NSString).lastPathComponent }
    var kind: ArchiveFileKind { ArchiveFileKind.of(ext: ext) }
    /// 폴더 항목 안에서 이 파일이 든 하위 폴더(상대, 없으면 "").
    var parentRelative: String { (relativePath as NSString).deletingLastPathComponent }
}

nonisolated struct ArchiveNestedMember: Equatable, Sendable, Identifiable {
    var parentCollectionID: String
    var folderID: String
    var relativePath: String
    var collectionID: String
    var applicationID: String?
    var createdAt: Date
    var id: String { ArchiveNestedID.make(folderID: folderID, relativePath: relativePath) }
}

// MARK: - 열거(읽기 전용)

nonisolated struct ArchiveNestedListing: Equatable, Sendable {
    struct File: Equatable, Sendable {
        var relativePath: String
        var size: Int64
        var modifiedNS: Int64
    }

    struct Excluded: Equatable, Sendable {
        var relativePath: String
        var reason: ArchiveNestedExclusion
    }

    var files: [File] = []
    var excluded: [Excluded] = []
    var folderCount = 0
    var cancelled = false
    /// 루트 자체를 열지 못한 이유.
    var rootState: ArchiveNestedScanState?
    var rootError: String?
}

/// 폴더 항목 아래를 재귀로 연다. 링크는 따라가지 않고(루트 밖으로 나가지 않는다 — 순환도 없다), 숨김 파일과 패키지(앱·문서 묶음)는
/// 열지 않고 사유와 함께 제외로 남긴다. 한 폴더씩 읽어 깊이 우선으로 돈다(전체 트리를 한 번에 메모리에 올리지 않는다 — 결과는 경로·크기뿐).
nonisolated enum ArchiveNestedScanner {
    static let entryLimit = ArchiveTree.entryLimit
    static let depthLimit = ArchiveTree.depthLimit

    static func scan(root rootPath: String, cancelled: () -> Bool = { false }) -> ArchiveNestedListing {
        var listing = ArchiveNestedListing()
        let fm = FileManager.default
        let root = rootPath.count > 1 && rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath
        guard fm.fileExists(atPath: root) else {
            listing.rootState = .sourceMissing
            return listing
        }
        guard ArchiveTree.isDirectory(root) else {
            listing.rootState = .failed
            listing.rootError = "폴더가 아닙니다"
            return listing
        }
        guard fm.isReadableFile(atPath: root) else {
            listing.rootState = .permissionRequired
            return listing
        }
        var stack: [(path: String, relative: String, depth: Int)] = [(root, "", 0)]
        var seen = 0
        while let (directory, relative, depth) = stack.popLast() {
            if cancelled() { listing.cancelled = true; break }
            guard let names = try? fm.contentsOfDirectory(atPath: directory) else {
                if relative.isEmpty {
                    listing.rootState = fm.isReadableFile(atPath: directory) ? .failed : .permissionRequired
                    return listing
                }
                listing.excluded.append(.init(relativePath: relative, reason: .unreadable))
                continue
            }
            var subdirectories: [(String, String, Int)] = []
            for name in names.sorted(by: { $0.precomposedStringWithCanonicalMapping < $1.precomposedStringWithCanonicalMapping })
            where !ArchiveTree.ignoredNames.contains(name) {
                let full = (directory as NSString).appendingPathComponent(name)
                let nfc = name.precomposedStringWithCanonicalMapping
                let rel = relative.isEmpty ? nfc : relative + "/" + nfc
                seen += 1
                if seen > entryLimit {
                    listing.excluded.append(.init(relativePath: rel, reason: .limit))
                    return listing
                }
                if name.hasPrefix(".") { listing.excluded.append(.init(relativePath: rel, reason: .hidden)); continue }
                guard let attributes = try? fm.attributesOfItem(atPath: full), let type = attributes[.type] as? FileAttributeType else {
                    listing.excluded.append(.init(relativePath: rel, reason: .unreadable)); continue
                }
                switch type {
                case .typeSymbolicLink:
                    listing.excluded.append(.init(relativePath: rel, reason: .symlink))
                case .typeDirectory:
                    if (try? URL(fileURLWithPath: full).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                        listing.excluded.append(.init(relativePath: rel, reason: .package))
                    } else if depth + 1 > depthLimit {
                        listing.excluded.append(.init(relativePath: rel, reason: .limit))
                    } else {
                        listing.folderCount += 1
                        subdirectories.append((full, rel, depth + 1))
                    }
                case .typeRegular:
                    let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    listing.files.append(.init(relativePath: rel, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                                               modifiedNS: Int64((modified * 1_000_000_000).rounded())))
                default:
                    listing.excluded.append(.init(relativePath: rel, reason: .special))
                }
            }
            stack.append(contentsOf: subdirectories.reversed())
        }
        return listing
    }
}

// MARK: - 저장

nonisolated extension ArchiveStore {
    func nestedScan(folderID: String) throws -> ArchiveNestedScan? {
        try db.perform { try $0.query("SELECT * FROM nested_scans WHERE folder_file_id = ?", [.text(folderID)]) }.first.map(Self.nestedScan(from:))
    }

    func nestedScans(folderIDs: [String]) throws -> [String: ArchiveNestedScan] {
        var result: [String: ArchiveNestedScan] = [:]
        for id in folderIDs { if let scan = try nestedScan(folderID: id) { result[id] = scan } }
        return result
    }

    func saveNestedScan(_ scan: ArchiveNestedScan) throws {
        try db.perform { try $0.execute("""
            INSERT INTO nested_scans (folder_file_id, state, root_path, file_count, folder_count, total_bytes, excluded_count, error, scanned_at)
            VALUES (?,?,?,?,?,?,?,?,?)
            ON CONFLICT(folder_file_id) DO UPDATE SET state = excluded.state, root_path = excluded.root_path, file_count = excluded.file_count,
                folder_count = excluded.folder_count, total_bytes = excluded.total_bytes, excluded_count = excluded.excluded_count,
                error = excluded.error, scanned_at = excluded.scanned_at
            """, [.text(scan.folderID), .text(scan.state.rawValue), ArchiveSQLValue(scan.rootPath), .int(Int64(scan.fileCount)),
                  .int(Int64(scan.folderCount)), .int(scan.totalBytes), .int(Int64(scan.excludedCount)), ArchiveSQLValue(scan.error),
                  ArchiveSQLValue(scan.scannedAt)]) }
    }

    /// 상태만 바꾼다(개수·시각은 그대로) — 폴더가 사라졌을 때 이전 분석 결과를 지우지 않으려는 것.
    func setNestedScanState(folderID: String, _ state: ArchiveNestedScanState, error: String? = nil) throws {
        if try nestedScan(folderID: folderID) == nil {
            try saveNestedScan(ArchiveNestedScan(folderID: folderID, state: state, error: error))
        } else {
            try db.perform { try $0.execute("UPDATE nested_scans SET state = ?, error = ? WHERE folder_file_id = ?",
                                            [.text(state.rawValue), ArchiveSQLValue(error), .text(folderID)]) }
        }
    }

    func nestedEntries(folderID: String, includeExcluded: Bool = false) throws -> [ArchiveNestedEntry] {
        try db.perform { try $0.query("""
            SELECT * FROM nested_entries WHERE folder_file_id = ?\(includeExcluded ? "" : " AND exclusion IS NULL") ORDER BY relative_path
            """, [.text(folderID)]) }.map(Self.nestedEntry(from:))
    }

    /// 폴더의 분석 결과를 통째로 바꾼다(한 트랜잭션) — 사라진 파일의 캐시는 지워지지만 논리 소속(`nested_members`)은 건드리지 않는다.
    func replaceNestedEntries(folderID: String, _ entries: [ArchiveNestedEntry], now: Date = Date()) throws {
        try db.transaction { db in
            try db.execute("DELETE FROM nested_entries WHERE folder_file_id = ?", [.text(folderID)])
            try db.executeBatch("""
                INSERT OR REPLACE INTO nested_entries (folder_file_id, relative_path, size, modified_ns, ext, capture_date, capture_source,
                    gps_lat, gps_lon, sha256, exclusion, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                """, rows: entries.map { e in
                    [.text(folderID), .text(e.relativePath), .int(e.size), .int(e.modifiedNS), .text(e.ext), ArchiveSQLValue(e.captureDate),
                     .text(e.captureSource.rawValue), ArchiveSQLValue(e.latitude), ArchiveSQLValue(e.longitude), ArchiveSQLValue(e.sha256),
                     ArchiveSQLValue(e.exclusion?.rawValue), ArchiveSQLValue(now)]
                })
        }
    }

    func setNestedSHA(folderID: String, relativePath: String, sha256: String) throws {
        try db.perform { try $0.execute("UPDATE nested_entries SET sha256 = ? WHERE folder_file_id = ? AND relative_path = ?",
                                        [.text(sha256), .text(folderID), .text(relativePath)]) }
    }

    /// 상위 모음 안의 논리 소속 전부(세부 모음 무관).
    func nestedMembers(parentID: String) throws -> [ArchiveNestedMember] {
        try db.perform { try $0.query("SELECT * FROM nested_members WHERE parent_collection_id = ? ORDER BY folder_file_id, relative_path",
                                      [.text(parentID)]) }.map(Self.nestedMember(from:))
    }

    /// 세부 모음에 논리로 든 폴더 안 파일.
    func nestedMembers(of collectionID: String) throws -> [ArchiveNestedMember] {
        try db.perform { try $0.query("SELECT * FROM nested_members WHERE collection_id = ? ORDER BY folder_file_id, relative_path",
                                      [.text(collectionID)]) }.map(Self.nestedMember(from:))
    }

    func nestedMemberCounts() throws -> [String: Int] {
        var result: [String: Int] = [:]
        for row in try db.perform({ try $0.query("SELECT collection_id AS cid, COUNT(*) AS n FROM nested_members GROUP BY collection_id") }) {
            if let id = row.string("cid") { result[id] = Int(row.int("n") ?? 0) }
        }
        return result
    }

    /// 논리 소속 하나를 뺀다(파일은 그대로). 뺀 행 수.
    @discardableResult
    func removeNestedMember(parentID: String, folderID: String, relativePath: String) throws -> Int {
        try db.transaction { db in
            let before = try db.scalarInt("SELECT COUNT(*) FROM nested_members WHERE parent_collection_id = ? AND folder_file_id = ? AND relative_path = ?",
                                          [.text(parentID), .text(folderID), .text(relativePath)])
            try db.execute("DELETE FROM nested_members WHERE parent_collection_id = ? AND folder_file_id = ? AND relative_path = ?",
                           [.text(parentID), .text(folderID), .text(relativePath)])
            return Int(before)
        }
    }

    static func nestedScan(from row: ArchiveRow) -> ArchiveNestedScan {
        ArchiveNestedScan(folderID: row.string("folder_file_id") ?? "", state: ArchiveNestedScanState(rawValue: row.string("state") ?? "") ?? .notScanned,
                          rootPath: row.string("root_path"), fileCount: Int(row.int("file_count") ?? 0), folderCount: Int(row.int("folder_count") ?? 0),
                          totalBytes: row.int("total_bytes") ?? 0, excludedCount: Int(row.int("excluded_count") ?? 0), error: row.string("error"),
                          scannedAt: row.date("scanned_at"))
    }

    static func nestedEntry(from row: ArchiveRow) -> ArchiveNestedEntry {
        ArchiveNestedEntry(folderID: row.string("folder_file_id") ?? "", relativePath: row.string("relative_path") ?? "", size: row.int("size") ?? 0,
                           modifiedNS: row.int("modified_ns") ?? 0, ext: row.string("ext") ?? "", captureDate: row.date("capture_date"),
                           captureSource: ArchiveCaptureSource(rawValue: row.string("capture_source") ?? "") ?? .unknown,
                           latitude: row.double("gps_lat"), longitude: row.double("gps_lon"), sha256: row.string("sha256"),
                           exclusion: row.string("exclusion").flatMap(ArchiveNestedExclusion.init(rawValue:)))
    }

    static func nestedMember(from row: ArchiveRow) -> ArchiveNestedMember {
        ArchiveNestedMember(parentCollectionID: row.string("parent_collection_id") ?? "", folderID: row.string("folder_file_id") ?? "",
                            relativePath: row.string("relative_path") ?? "", collectionID: row.string("collection_id") ?? "",
                            applicationID: row.string("application_id"), createdAt: row.date("created_at") ?? Date())
    }
}
