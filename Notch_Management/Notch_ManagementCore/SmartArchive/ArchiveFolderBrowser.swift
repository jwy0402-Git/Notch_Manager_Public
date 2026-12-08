import Foundation

// MARK: - Smart Archive — 폴더 항목 안 보기(읽기 전용) · 세부 분류 후보 설명 (v0.1.3 B8)
//
// 선반의 폴더는 레코드 하나다. 안의 파일·하위 폴더는 DB 레코드 없이 디스크에서 바로 읽어 보여 준다(아무것도 바꾸지 않는다).
// 탐색은 그 폴더 항목 안으로만 — 링크는 따라 들어가지 않고, 루트 밖 경로는 열지 않는다.

nonisolated struct ArchiveFolderEntry: Equatable, Sendable, Identifiable {
    var name: String
    var path: String
    var isDirectory: Bool
    var isSymbolicLink: Bool
    var size: Int64
    var modified: Date?
    var id: String { path }
}

nonisolated enum ArchiveFolderListing: Equatable, Sendable {
    case loading
    /// 항목(폴더 먼저, 이름 순). `truncated`면 상한까지만 읽었다.
    case loaded([ArchiveFolderEntry], truncated: Bool)
    case emptyDirectory
    case permissionDenied
    /// 폴더가 기록된 위치에 없다.
    case sourceMissing
    /// 폴더가 있던 볼륨·상위 경로가 없다(외장 디스크 분리 등).
    case pathUnavailable
    case scanError(String)

    var message: String? {
        switch self {
        case .loading, .loaded: return nil
        case .emptyDirectory: return "빈 폴더입니다"
        case .permissionDenied: return "이 폴더를 읽을 권한이 없습니다 — Finder에서 권한을 확인하세요"
        case .sourceMissing: return "폴더를 기록된 위치에서 찾을 수 없습니다(옮겨졌거나 삭제됨)"
        case .pathUnavailable: return "폴더가 있던 위치에 접근할 수 없습니다 — 외장 디스크가 연결돼 있는지 확인하세요"
        case .scanError(let detail): return "폴더를 읽는 중 오류가 났습니다: \(detail)"
        }
    }
}

nonisolated struct ArchiveFolderCrumb: Equatable, Sendable, Identifiable {
    var name: String
    var path: String
    var id: String { path }
}

nonisolated enum ArchiveFolderBrowser {
    static let entryLimit = 5_000

    /// `path` 바로 아래 항목. `root`(폴더 항목) 밖이면 읽지 않는다.
    static func list(_ path: String, root: String) -> ArchiveFolderListing {
        let fm = FileManager.default
        guard ArchiveTree.isSameOrInside(path, root) else { return .scanError("폴더 항목 밖의 경로") }
        guard fm.fileExists(atPath: path) else {
            return fm.fileExists(atPath: (root as NSString).deletingLastPathComponent) || fm.fileExists(atPath: root) ? .sourceMissing : .pathUnavailable
        }
        guard ArchiveTree.isDirectory(path) else { return .scanError("폴더가 아닙니다") }
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: path)
        } catch let error as NSError {
            let denied = error.code == NSFileReadNoPermissionError || (error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM)))
                || (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.code == Int(EACCES) || $0.code == Int(EPERM) } == true
            return denied ? .permissionDenied : .scanError(error.localizedDescription)
        }
        let visible = names.filter { !ArchiveTree.ignoredNames.contains($0) }
        guard !visible.isEmpty else { return .emptyDirectory }
        var entries: [ArchiveFolderEntry] = []
        for name in visible.prefix(entryLimit) {
            let full = (path as NSString).appendingPathComponent(name)
            let attributes = try? fm.attributesOfItem(atPath: full)
            let type = attributes?[.type] as? FileAttributeType
            entries.append(ArchiveFolderEntry(name: name.precomposedStringWithCanonicalMapping, path: full, isDirectory: type == .typeDirectory,
                                              isSymbolicLink: type == .typeSymbolicLink,
                                              size: (attributes?[.size] as? NSNumber)?.int64Value ?? 0, modified: attributes?[.modificationDate] as? Date))
        }
        entries.sort { a, b in
            a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return .loaded(entries, truncated: visible.count > entryLimit)
    }

    /// 루트(폴더 항목)부터 지금 위치까지.
    static func crumbs(root: String, current: String) -> [ArchiveFolderCrumb] {
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
        let currentPath = URL(fileURLWithPath: current).standardizedFileURL.path
        var result = [ArchiveFolderCrumb(name: (rootPath as NSString).lastPathComponent, path: rootPath)]
        guard currentPath.hasPrefix(rootPath + "/") else { return result }
        var walking = rootPath
        for part in currentPath.dropFirst(rootPath.count + 1).split(separator: "/") {
            walking = (walking as NSString).appendingPathComponent(String(part))
            result.append(ArchiveFolderCrumb(name: String(part).precomposedStringWithCanonicalMapping, path: walking))
        }
        return result
    }

    /// 들어갈 수 있는 항목인가 — 폴더이고, 링크가 아니고, 루트 안.
    static func canOpen(_ entry: ArchiveFolderEntry, root: String) -> Bool {
        entry.isDirectory && !entry.isSymbolicLink && ArchiveTree.isSameOrInside(entry.path, root)
    }
}

// MARK: - 세부 분류 후보 설명

/// 세부 분류 화면이 비어 보일 때 이유를 말하기 위한 집계. "세부 분류안 N"의 N은 추천 분류 방법 수이지 파일 수가 아니다.
nonisolated struct ArchiveSubgroupAvailability: Equatable, Sendable {
    var members = 0
    /// 세부 분류 후보 — 이 모음 폴더에 보관돼 있고 아직 세부 모음에 들지 않은 파일.
    var candidates = 0
    var notArchived = 0
    var folders = 0
    var inSubgroups = 0
    var storedElsewhere = 0

    /// 후보·추천이 없을 때 보여 줄 설명(추천이 있으면 nil).
    func emptyReason(suggestionCount: Int) -> String? {
        guard suggestionCount == 0 else { return nil }
        if members == 0 { return "모음이 비어 있습니다." }
        var parts: [String] = []
        if notArchived > 0 { parts.append("보관 전(수신함) \(notArchived)개 — 먼저 보관하면 후보가 됩니다") }
        if folders > 0 { parts.append("폴더 항목 \(folders)개 — 폴더는 통째로 두며 안의 파일을 나누지 않습니다") }
        if inSubgroups > 0 { parts.append("이미 세부 모음에 있음 \(inSubgroups)개") }
        if storedElsewhere > 0 { parts.append("다른 모음 폴더에 보관됨 \(storedElsewhere)개") }
        if candidates > 0 { parts.append("후보 \(candidates)개는 촬영일·위치 등 나눌 근거가 부족합니다(그룹 2개 이상이 되어야 추천)") }
        return parts.isEmpty ? "분류할 파일이 없습니다." : "지금 추천할 분류 방법이 없습니다 — " + parts.joined(separator: " · ")
    }
}

nonisolated extension ArchiveAutoReviewRunner {
    static func subgroupAvailability(collectionID: String, store: ArchiveStore) throws -> ArchiveSubgroupAvailability {
        let subIDs = Set(try store.subgroups(of: collectionID).map(\.id))
        let primary = try store.primaryCollectionIDs()
        var result = ArchiveSubgroupAvailability()
        for record in try store.members(of: collectionID) {
            result.members += 1
            if record.isDirectory { result.folders += 1; continue }
            guard record.lifecycle == .archived, record.currentPath != nil else { result.notArchived += 1; continue }
            if primary[record.id] == collectionID { result.candidates += 1 }
            else if primary[record.id].map(subIDs.contains) == true { result.inSubgroups += 1 }
            else { result.storedElsewhere += 1 }
        }
        return result
    }

    /// 저장된 요약의 "추천 분류 방법 수"를 지금 값으로 맞춘다(상태·시각은 건드리지 않는다) — 버튼 숫자와 화면 목록이 같은 기준이 되게.
    static func refreshSubgroupMethodCount(collectionID: String, count: Int, store: ArchiveStore) throws {
        guard let review = try store.collectionReview(collectionID), var summary = review.summary, summary.subgroupMethods != count else { return }
        summary.subgroupMethods = count
        guard let json = String(data: try JSONEncoder().encode(summary), encoding: .utf8) else { return }
        try store.db.perform { try $0.execute("UPDATE collection_reviews SET summary_json = ? WHERE collection_id = ?", [.text(json), .text(collectionID)]) }
    }
}
