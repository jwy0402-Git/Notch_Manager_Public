import Foundation

// MARK: - Smart Archive — 모음 보관 계획(Dry Run) · Finder 대상 (v0.1.2_B3)
//
// 계획은 파일 시스템을 바꾸지 않는다. 실행은 기존 저널 이동기(ArchiveMover)에 계획의 요청만 넘긴다 — 복사·SHA-256 검증·확정·
// 원본 정리 순서, 재시작 복구, Undo, 덮어쓰기 금지는 그대로다. 이름 충돌은 이동기와 같은 규칙("이름 (1).확장자")으로 미리 계산한다.
// 이미 보관된 파일은 기본적으로 그대로 두고, 사용자가 계획에서 "이미 보관된 파일도 옮기기"를 켰을 때만 재배치한다.
// 다른 모음 폴더에 있는 파일은 재배치하지 않는다(한 파일은 한 곳에만 있다 — 그 모음에서 빼앗지 않는다).
// v4: "다른 모음 폴더"는 물리 모음(primary_collection_id)으로 판단하고, 이전 보관 폴더처럼 여러 단계 폴더도 앞부분 일치로 본다.

nonisolated struct ArchiveCollectionPlanOptions: Equatable, Sendable {
    var dateSubfolders = false
    var relocateArchived = false
}

nonisolated enum ArchivePlanStatus: Equatable, Sendable {
    case move
    case rename(String)
    case relocate
    case relocateRename(String)
    case alreadyInFolder
    case archivedElsewhere(String)
    case inOtherCollection(String)
    case duplicate(String)
    case sourceMissing
    case busy
    /// 폴더 안을 다 읽지 못했다(권한·너무 많음) — 크기를 추측하지 않고 옮기지 않는다.
    case folderUnreadable
    /// 대상 폴더가 이 폴더 자신이거나 안쪽이다.
    case destinationInsideSource

    var willMove: Bool {
        switch self {
        case .move, .rename, .relocate, .relocateRename: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .move: return "이동"
        case .rename(let name): return "이름 충돌 → \(name)"
        case .relocate: return "보관 폴더 → 모음 폴더로 이동"
        case .relocateRename(let name): return "보관 폴더 → 모음 폴더, 이름 충돌 → \(name)"
        case .alreadyInFolder: return "이미 이 모음 폴더에 있음"
        case .archivedElsewhere: return "보관됨 — 그대로 둠"
        case .inOtherCollection(let name): return "보관됨 — 모음 '\(name)' 폴더(그대로 둠)"
        case .duplicate: return "같은 내용이 대상 폴더에 있음 — 옮기지 않음"
        case .sourceMissing: return "원본을 찾을 수 없음 — 확인 필요"
        case .busy: return "다른 작업 중 — 건너뜀"
        case .folderUnreadable: return "폴더 안을 읽을 수 없음(권한 또는 항목이 너무 많음) — 확인 필요"
        case .destinationInsideSource: return "보관 폴더가 이 폴더 안에 있음 — 옮길 수 없음"
        }
    }

    var needsReview: Bool {
        switch self {
        case .sourceMissing, .busy, .folderUnreadable, .destinationInsideSource: return true
        default: return false
        }
    }
}

nonisolated struct ArchivePlanEntry: Equatable, Sendable, Identifiable {
    var fileID: String
    var fileName: String
    var sourcePath: String?
    var destinationDirectory: String
    var destinationName: String
    var status: ArchivePlanStatus
    /// 파일 크기. 폴더 항목이면 안의 파일 크기 합(계획 때 측정 — DB의 폴더 크기는 0이다).
    var size: Int64
    /// 폴더 항목(통째로 옮기는 작업 1개) — 안의 파일·하위 폴더 수.
    var isDirectory = false
    var nestedFiles = 0
    var nestedFolders = 0

    var id: String { fileID }
    var destinationPath: String { (destinationDirectory as NSString).appendingPathComponent(destinationName) }
}

nonisolated struct ArchiveCollectionPlan: Equatable, Sendable {
    var root: String
    /// 보관 위치 아래 모음 폴더(상대). 처음 보관이면 이름에서 만들고, 이미 정해졌으면 그 폴더(이름을 바꿔도 그대로).
    var folder: String
    /// 폴더가 지금 이름과 다르다(이름을 바꾼 모음) — 미리보기에서 알린다.
    var folderDiffersFromName: Bool
    var options: ArchiveCollectionPlanOptions
    var entries: [ArchivePlanEntry]
    var blockingIssue: String?

    var folderPath: String { (root as NSString).appendingPathComponent(folder) }
    var moving: [ArchivePlanEntry] { entries.filter { $0.status.willMove } }
    var movingBytes: Int64 { moving.reduce(0) { $0 + $1.size } }
    var movingFolders: Int { moving.filter(\.isDirectory).count }
    /// 옮기는 폴더 안의 파일 수(폴더는 작업 1개지만 내용은 이만큼이다).
    var movingNestedFiles: Int { moving.reduce(0) { $0 + $1.nestedFiles } }
    var renamedCount: Int { entries.filter { if case .rename = $0.status { return true }; if case .relocateRename = $0.status { return true }; return false }.count }
    var duplicateCount: Int { entries.filter { if case .duplicate = $0.status { return true }; return false }.count }
    var keptCount: Int { entries.filter { if case .archivedElsewhere = $0.status { return true }; if case .inOtherCollection = $0.status { return true }; return $0.status == .alreadyInFolder }.count }
    var reviewCount: Int { entries.filter(\.status.needsReview).count }
    /// 예상 폴더 구조(상대) — 연/월 하위 폴더를 켜면 여러 줄.
    var expectedFolders: [String] {
        Array(Set(moving.map { ($0.destinationDirectory as NSString).replacingOccurrences(of: root.hasSuffix("/") ? root : root + "/", with: "") })).sorted()
    }

    var requests: [ArchiveMoveRequest] { requests(change: { _ in nil }) }

    /// 실행 요청 — 각 파일의 소속·물리 모음 변경을 붙인다(이동이 확정되는 트랜잭션에서 적용).
    func requests(change: (String) -> ArchiveAssignmentChange?) -> [ArchiveMoveRequest] {
        moving.map { entry in
            let relocate: Bool
            switch entry.status {
            case .relocate, .relocateRename: relocate = true
            default: relocate = false
            }
            return ArchiveMoveRequest(fileID: entry.fileID, destinationDirectory: entry.destinationDirectory, relocateArchived: relocate,
                                      change: change(entry.fileID))
        }
    }
}

nonisolated enum ArchiveCollectionPlanner {
    /// - otherFolders: 다른 모음의 (폴더 키 → 모음 이름) — 같은 폴더를 쓰려 하면 막는다.
    /// - fileExists / contentHash: 테스트에서 바꿔 끼운다(계획은 파일을 바꾸지 않는다).
    /// - primaryByFile / collectionNames (v4): 파일의 물리 모음. 다른 모음에 실제로 보관된 파일은 옮기지 않고(빼앗지 않음),
    ///   이 모음의 파일인데 폴더 밖에 있으면(예: 이름 변경이 중간에 끊김) 모음 폴더로 정리한다.
    static func plan(collection: ArchiveCollection, members: [ArchiveFileRecord], root: String,
                     options: ArchiveCollectionPlanOptions, otherFolders: [String: String],
                     primaryByFile: [String: String] = [:], collectionNames: [String: String] = [:],
                     calendar: Calendar = Calendar(identifier: .gregorian),
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                     contentHash: (String) -> String? = { try? ArchiveHashing.sha256(of: URL(fileURLWithPath: $0)) },
                     folderSummary: (String) -> ArchiveTreeSummary? = ArchiveTree.measure) -> ArchiveCollectionPlan {
        let folder = collection.archiveFolder ?? ArchiveCollectionName.folderName(collection.name)
        let rootPath = root.hasSuffix("/") ? String(root.dropLast()) : root
        var plan = ArchiveCollectionPlan(root: rootPath, folder: folder,
                                         folderDiffersFromName: collection.archiveFolder != nil && folder != ArchiveCollectionName.folderName(collection.name),
                                         options: options, entries: [], blockingIssue: nil)
        if let owner = otherFolders[ArchiveCollectionName.folderKey(folder)] {
            plan.blockingIssue = ArchiveCollectionError.folderInUse(owner).description
        } else if let nested = ArchiveFolderRules.nestedOwner(of: folder, otherFolders: otherFolders) {
            plan.blockingIssue = ArchiveFolderRules.nestedMessage(folder: folder, owner: nested)
        }
        if !fileExists(rootPath) { plan.blockingIssue = plan.blockingIssue ?? "보관 위치를 찾을 수 없습니다: \(rootPath)" }
        let folderPath = (rootPath as NSString).appendingPathComponent(folder)
        let otherFolderPaths = otherFolders.map { (key: ($0.key), name: $0.value) }
        var reserved: [String: Set<String>] = [:]   // 대상 폴더 → 이번 계획이 차지한 이름(소문자)

        for record in members {
            let destination = directory(for: record, folderPath: folderPath, dateSubfolders: options.dateSubfolders, calendar: calendar)
            // 보관 때 이름이 바뀐 파일(예: "IMG (1).jpg")은 지금 디스크의 이름으로 보인다 — Finder에서 찾을 수 있게.
            let currentName = record.currentPath.map { ($0 as NSString).lastPathComponent } ?? record.fileName
            var entry = ArchivePlanEntry(fileID: record.id, fileName: currentName, sourcePath: record.currentPath,
                                         destinationDirectory: destination, destinationName: currentName, status: .move, size: record.size)
            defer { plan.entries.append(entry) }
            entry.isDirectory = record.isDirectory
            if record.lifecycle.isMoving { entry.status = .busy; continue }
            guard let source = record.currentPath, fileExists(source) else { entry.status = .sourceMissing; continue }
            if record.isDirectory {
                // 폴더 항목(v0.1.3 B8): 통째로 옮기는 작업 1개. 크기·개수는 지금 디스크에서 잰다(빈 폴더도 유효한 대상).
                guard let summary = folderSummary(source) else { entry.status = .folderUnreadable; continue }
                entry.size = summary.bytes; entry.nestedFiles = summary.fileCount; entry.nestedFolders = summary.folderCount
                if ArchiveTree.isSameOrInside(destination, source) { entry.status = .destinationInsideSource; continue }
            }
            let sourceDirectory = (source as NSString).deletingLastPathComponent
            if record.lifecycle == .archived {
                let sourceKey = ArchiveCollectionName.folderKey(sourceDirectory), folderKey = ArchiveCollectionName.folderKey(folderPath)
                if sourceKey == ArchiveCollectionName.folderKey(destination) || sourceKey == folderKey || sourceKey.hasPrefix(folderKey + "/") {
                    entry.status = .alreadyInFolder; continue
                }
                let primary = primaryByFile[record.id]
                if let primary, primary != collection.id {
                    entry.status = .inOtherCollection(collectionNames[primary] ?? "다른 모음"); continue
                }
                if primary == nil {
                    let relative = ArchiveCollectionName.folderKey(sourceDirectory.hasPrefix(rootPath + "/") ? String(sourceDirectory.dropFirst(rootPath.count + 1)) : "")
                    if let owner = otherFolderPaths.first(where: { !relative.isEmpty && (relative == $0.key || relative.hasPrefix($0.key + "/")) }) {
                        entry.status = .inOtherCollection(owner.name); continue
                    }
                    guard options.relocateArchived else { entry.status = .archivedElsewhere(sourceDirectory); continue }
                }
                // primary == 이 모음: 이 모음의 파일이 폴더 밖에 있다 — 옵션과 상관없이 모음 폴더로 정리한다.
            }
            let relocating = record.lifecycle == .archived
            let name = availableName(currentName, in: destination, reserved: &reserved, fileExists: fileExists, isDirectory: record.isDirectory)
            if name != currentName {
                let existing = (destination as NSString).appendingPathComponent(currentName)
                if let sha = record.sha256, fileExists(existing), contentHash(existing) == sha {
                    reserved[destination]?.remove(name.lowercased())
                    entry.status = .duplicate(existing); continue
                }
                entry.destinationName = name
                entry.status = relocating ? .relocateRename(name) : .rename(name)
            } else {
                entry.status = relocating ? .relocate : .move
            }
        }
        return plan
    }

    static func directory(for record: ArchiveFileRecord, folderPath: String, dateSubfolders: Bool, calendar: Calendar) -> String {
        guard dateSubfolders else { return folderPath }
        let date = record.metadata.captureDate ?? record.receivedAt
        let parts = calendar.dateComponents([.year, .month], from: date)
        return (folderPath as NSString).appendingPathComponent(String(format: "%04d/%02d", parts.year ?? 0, parts.month ?? 0))
    }

    /// 이동기(`BridgeStaging.uniqueURL`)와 같은 이름 규칙 — 디스크와 이번 계획에서 먼저 차지한 이름을 모두 피한다.
    static func availableName(_ fileName: String, in directory: String, reserved: inout [String: Set<String>],
                              fileExists: (String) -> Bool, isDirectory: Bool = false) -> String {
        var taken = reserved[directory] ?? []
        func free(_ name: String) -> Bool {
            !taken.contains(name.lowercased()) && !fileExists((directory as NSString).appendingPathComponent(name))
        }
        var candidate = fileName
        if !free(candidate) {
            var index = 1
            repeat {
                candidate = ArchiveTree.numbered(fileName, index, isDirectory: isDirectory)
                index += 1
            } while !free(candidate)
        }
        taken.insert(candidate.lowercased())
        reserved[directory] = taken
        return candidate
    }
}

// MARK: - Finder 대상

nonisolated enum ArchiveFinderTarget: Equatable, Sendable {
    /// 이 폴더를 연다.
    case folder(String)
    /// 폴더가 여럿이거나 정해지지 않았다 — 이 파일들을 Finder에서 선택해 보인다.
    case files([String])
    /// 아직 보관한 파일이 없는 모음(가상 그룹) — 열 폴더가 없다.
    case notArchived
    /// 보관 위치가 없다(삭제·이동·외장 디스크 분리) — 다른 폴더를 대신 열지 않는다.
    case rootMissing(String)
    /// 기록된 보관 파일이 모두 없다.
    case missing

    var message: String? {
        switch self {
        case .folder, .files: return nil
        case .notArchived: return "아직 보관한 파일이 없습니다 — 보관 계획에서 보관하면 폴더가 생깁니다"
        case .rootMissing(let path): return "보관 위치를 찾을 수 없습니다: \((path as NSString).abbreviatingWithTildeInPath) — 위치를 다시 지정하세요"
        case .missing: return "보관된 파일을 기록된 위치에서 찾을 수 없습니다 — 파일 상세에서 위치를 다시 확인하세요"
        }
    }
}

nonisolated enum ArchiveFinder {
    static let revealLimit = 50

    static func collectionTarget(_ collection: ArchiveCollection, members: [ArchiveFileRecord], root: String,
                                 fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveFinderTarget {
        let archived = members.filter { $0.lifecycle == .archived }.compactMap(\.currentPath)
        guard !archived.isEmpty else { return .notArchived }
        guard fileExists(root) else { return .rootMissing(root) }
        let present = archived.filter(fileExists)
        guard !present.isEmpty else { return .missing }
        if let folder = collection.archiveFolder {
            let folderPath = (root as NSString).appendingPathComponent(folder)
            if fileExists(folderPath), present.allSatisfy({ $0.hasPrefix(folderPath + "/") }) { return .folder(folderPath) }
        }
        let directories = Set(present.map { ($0 as NSString).deletingLastPathComponent })
        if directories.count == 1, let only = directories.first { return .folder(only) }
        return .files(Array(present.prefix(revealLimit)))
    }

    static func rootTarget(_ root: String, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveFinderTarget {
        fileExists(root) ? .folder(root) : .rootMissing(root)
    }

    static func itemTarget(_ record: ArchiveFileRecord, root: String,
                           fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveFinderTarget {
        guard let path = record.currentPath, fileExists(path) else {
            return record.lifecycle == .archived && !fileExists(root) ? .rootMissing(root) : .missing
        }
        return .files([path])
    }
}
