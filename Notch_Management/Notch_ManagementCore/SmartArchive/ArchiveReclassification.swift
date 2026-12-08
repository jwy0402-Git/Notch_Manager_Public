import Darwin
import Foundation

// MARK: - Smart Archive — 재분류 계획(Dry Run) · 폴더 규칙 · 빈 폴더 정리 (v0.1.2_B3 동일 빌드 수리)
//
// 이동(Move)·합치기(Merge)·나누기(Split)·이름 바꾸기(Rename)를 하나의 계획으로 만든다. 계획은 파일 시스템을 바꾸지 않는다.
//   이동 = 대상 모음으로 실제 파일 이동 + 소속 이동(원래 모음은 빼고 제외 기록) — 이미 대상 폴더에 있으면 소속만.
//   이름 바꾸기 = 이 모음에 실제로 보관된 파일만 새 이름의 폴더로(같은 폴더의 다른 파일은 건드리지 않음).
// 실행은 기존 저널 이동기 하나뿐이다(복사·SHA-256·확정·DB·원본 재검증·정리, 복구, Undo, 덮어쓰기 없음).
// 충돌: 같은 이름·같은 내용(중복)은 기본 건너뜀, 같은 이름·다른 내용은 기본 "둘 다 보관(새 이름)" — 둘 다 사용자가 바꿀 수 있다.

nonisolated enum ArchiveFolderRules {
    /// 다른 모음 폴더와 겹치는지(한쪽이 다른 쪽 안) — 예: 새 모음 "사진" vs 이전 보관 "사진/2026/2026-09".
    static func nestedOwner(of folder: String, otherFolders: [String: String]) -> String? {
        let key = ArchiveCollectionName.folderKey(folder)
        return otherFolders.first { other in other.key.hasPrefix(key + "/") || key.hasPrefix(other.key + "/") }?.value
    }

    static func nestedMessage(folder: String, owner: String) -> String {
        "보관 폴더 '\(folder)'가 다른 모음('\(owner)')의 폴더와 겹칩니다 — 다른 이름을 쓰세요"
    }

    /// 경로가 루트 안(루트 자체 제외)인지 — 대소문자·NFC 무시.
    static func isInside(_ path: String, root: String) -> Bool {
        let rootKey = ArchiveCollectionName.key(root.hasSuffix("/") ? String(root.dropLast()) : root)
        return ArchiveCollectionName.key(path).hasPrefix(rootKey + "/")
    }
}

// MARK: - 계획 모델

nonisolated enum ArchiveReclassifyMode: Equatable, Sendable {
    /// 고른 파일을 대상 모음으로 옮긴다(이동 · 합치기 · 나누기). sources = 파일이 빠질 원래 모음(들).
    case move(sources: [String])
    /// 모음 이름과 실제 보관 폴더를 바꾼다.
    case rename(newName: String)
}

nonisolated enum ArchiveConflictPolicy: String, CaseIterable, Sendable {
    case keepBoth, skip

    var label: String { self == .keepBoth ? "둘 다 보관(새 이름)" : "건너뜀(원래 자리에 둠)" }
}

nonisolated struct ArchiveReclassifyOptions: Equatable, Sendable {
    var dateSubfolders = false
    /// 같은 이름·다른 내용.
    var nameConflict: ArchiveConflictPolicy = .keepBoth
    /// 같은 이름·같은 내용(중복).
    var duplicate: ArchiveConflictPolicy = .skip
    /// 사용자가 계획에서 뺀 파일.
    var excluded: Set<String> = []
    /// 옮긴 뒤 비게 된 원래 폴더(보관 위치 안)를 지운다 — 완전히 빈 폴더만(POSIX rmdir).
    var cleanEmptyFolders = true
}

nonisolated enum ArchiveReclassifyStatus: Equatable, Sendable {
    case archive
    case relocate
    case reassign
    case excluded
    case skipDuplicate(String)
    case skipConflict(String)
    case sourceMissing
    case busy
    case directory
    case symlink
    case notRegularFile

    var moves: Bool { self == .archive || self == .relocate }
    var changes: Bool { moves || self == .reassign }
    var needsReview: Bool {
        switch self {
        case .sourceMissing, .busy, .symlink, .notRegularFile: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .archive: return "보관 전 → 모음 폴더로 보관"
        case .relocate: return "보관 폴더 → 모음 폴더로 이동"
        case .reassign: return "이미 대상 폴더 — 모음만 바꿈"
        case .excluded: return "계획에서 뺌"
        case .skipDuplicate: return "같은 내용이 대상 폴더에 있음 — 건너뜀"
        case .skipConflict: return "같은 이름의 다른 파일 — 건너뜀"
        case .sourceMissing: return "원본을 찾을 수 없음 — 확인 필요"
        case .busy: return "다른 작업 중 — 건너뜀"
        case .directory: return "폴더 안을 읽을 수 없거나 대상이 이 폴더 안 — 옮기지 않음"
        case .symlink: return "심볼릭 링크 — 옮기지 않음"
        case .notRegularFile: return "일반 파일 아님 — 옮기지 않음"
        }
    }
}

nonisolated struct ArchiveReclassifyEntry: Equatable, Sendable, Identifiable {
    var fileID: String
    var fileName: String
    var sourcePath: String?
    var destinationDirectory: String
    var destinationName: String
    var status: ArchiveReclassifyStatus
    var size: Int64
    /// 이름이 겹쳐 새 이름으로 보관한다.
    var renamed = false
    /// 다른 이름이지만 같은 내용이 대상 폴더에 이미 있다(알림만).
    var sameContentAs: String?
    /// 지금 실제로 들어 있는 모음 이름(있으면).
    var currentPrimaryName: String?
    var crossVolume = false

    var id: String { fileID }
    var destinationPath: String { (destinationDirectory as NSString).appendingPathComponent(destinationName) }
}

nonisolated struct ArchiveReclassifyPlan: Equatable, Sendable {
    var mode: ArchiveReclassifyMode
    /// 대상 모음(nil이면 실행할 때 새로 만든다 — 나누기·새 모음).
    var targetCollectionID: String?
    var targetName: String
    /// 이름 바꾸기 전 이름.
    var previousName: String?
    var root: String
    var folder: String
    /// 이름 바꾸기 전 실제 폴더(상대).
    var previousFolder: String?
    var options: ArchiveReclassifyOptions
    var entries: [ArchiveReclassifyEntry] = []
    var blockingIssues: [String] = []
    var warnings: [String] = []
    var availableBytes: Int64?

    var folderPath: String { (root as NSString).appendingPathComponent(folder) }
    var moving: [ArchiveReclassifyEntry] { entries.filter { $0.status.moves } }
    var reassigning: [ArchiveReclassifyEntry] { entries.filter { $0.status == .reassign } }
    var changing: [ArchiveReclassifyEntry] { entries.filter { $0.status.changes } }
    var movingBytes: Int64 { moving.reduce(0) { $0 + $1.size } }
    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.size } }
    var crossVolumeBytes: Int64 { moving.filter(\.crossVolume).reduce(0) { $0 + $1.size } }
    var renamedCount: Int { moving.filter(\.renamed).count }
    var skippedCount: Int { entries.filter { if case .skipDuplicate = $0.status { return true }; if case .skipConflict = $0.status { return true }; return false }.count }
    var reviewCount: Int { entries.filter(\.status.needsReview).count }
    var excludedCount: Int { entries.filter { $0.status == .excluded }.count }
    /// 이름만 바꾸면 되는 이름 변경(옮길 파일 없음, 폴더도 같음).
    var isNameOnly: Bool {
        if case .rename = mode { return changing.isEmpty }
        return false
    }
    var canExecute: Bool { blockingIssues.isEmpty && (!changing.isEmpty || isNameOnly) }
    /// 예상 폴더(상대) — 연/월 하위 폴더를 켜면 여러 줄.
    var expectedFolders: [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return Array(Set(changing.map { $0.destinationDirectory.replacingOccurrences(of: prefix, with: "") })).sorted()
    }
    /// 파일이 빠져나갈 보관 폴더(보관 위치 안만) — 빈 폴더 정리 후보.
    var sourceFolders: [String] {
        Array(Set(moving.filter { $0.status == .relocate }.compactMap { $0.sourcePath.map { ($0 as NSString).deletingLastPathComponent } }
            .filter { ArchiveFolderRules.isInside($0, root: root) })).sorted()
    }

    func requests(targetID: String, change: (ArchiveReclassifyEntry) -> ArchiveAssignmentChange?) -> [ArchiveMoveRequest] {
        moving.map { ArchiveMoveRequest(fileID: $0.fileID, destinationDirectory: $0.destinationDirectory, relocateArchived: $0.status == .relocate,
                                        change: change($0)) }
    }
}

// MARK: - 계획기

nonisolated struct ArchiveReclassifyContext: Sendable {
    var root: String
    var files: [ArchiveFileRecord]
    var primaryByFile: [String: String] = [:]
    /// 모음 ID → 이름(모든 모음).
    var collectionNames: [String: String] = [:]
    /// 모든 모음의 실제 폴더(이전 보관 폴더 포함).
    var physicalFolders: [ArchivePhysicalFolder] = []
    /// 대상 폴더에 이미 보관된 파일의 SHA-256 → 경로(다른 이름 같은 내용 알림).
    var knownContent: [String: String] = [:]
}

nonisolated enum ArchiveReclassifyPlanner {
    /// - target: 대상 모음(이동) 또는 이름을 바꿀 모음. nil이면 `newName`으로 새 모음(나누기·새 모음 만들기).
    static func plan(mode: ArchiveReclassifyMode, target: ArchiveCollection?, newName: String? = nil,
                     context: ArchiveReclassifyContext, options: ArchiveReclassifyOptions,
                     calendar: Calendar = Calendar(identifier: .gregorian),
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                     contentHash: (String) -> String? = { try? ArchiveHashing.sha256(of: URL(fileURLWithPath: $0)) },
                     fileType: (String) -> FileAttributeType? = { try? FileManager.default.attributesOfItem(atPath: $0)[.type] as? FileAttributeType },
                     folderEntries: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
                     capacity: (String) -> Int64? = { ArchiveVolumes.availableCapacity(at: URL(fileURLWithPath: $0)) },
                     writable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) },
                     sameVolume: (String, String) -> Bool = { ArchiveVolumes.isSameVolume(URL(fileURLWithPath: $0), URL(fileURLWithPath: $1)) })
        -> ArchiveReclassifyPlan {
        let rootPath = context.root.hasSuffix("/") ? String(context.root.dropLast()) : context.root
        let physical = Dictionary(context.physicalFolders.map { ($0.collectionID, $0.folder) }, uniquingKeysWith: { a, _ in a })
        var issues: [String] = []
        var warnings: [String] = []

        // 대상 이름·폴더
        let targetName: String
        let folder: String
        var previousFolder: String?
        switch mode {
        case .move:
            if let target {
                targetName = target.name
                folder = physical[target.id] ?? ArchiveCollectionName.folderName(target.name)
            } else {
                targetName = ArchiveCollectionName.normalize(newName ?? "") ?? ""
                folder = ArchiveCollectionName.folderName(targetName)
                issues += nameIssues(targetName, excluding: nil, names: context.collectionNames)
            }
        case .rename(let raw):
            targetName = ArchiveCollectionName.normalize(raw) ?? ""
            issues += nameIssues(targetName, excluding: target?.id, names: context.collectionNames)
            previousFolder = target.flatMap { physical[$0.id] }
            // 세부 모음(수리 2차)은 상위 모음 폴더 안에서만 이름을 바꾼다(저장 이름 "상위 · 세부"의 세부 부분이 폴더 이름).
            let candidate: String
            if let parentID = target?.parentID, let parentFolder = physical[parentID] {
                let leaf = targetName.range(of: " · ", options: .backwards).map { String(targetName[$0.upperBound...]) } ?? targetName
                candidate = ArchiveSubgroupPlanner.folder(parentFolder: parentFolder, name: leaf)
            } else {
                candidate = ArchiveCollectionName.folderName(targetName)
            }
            // 대소문자만 다른 이름(같은 폴더 키)은 폴더를 그대로 쓴다(APFS는 대소문자를 구분하지 않는다).
            if let previousFolder, ArchiveCollectionName.folderKey(previousFolder) == ArchiveCollectionName.folderKey(candidate) {
                folder = previousFolder
            } else {
                folder = candidate
            }
        }
        var plan = ArchiveReclassifyPlan(mode: mode, targetCollectionID: target?.id, targetName: targetName, previousName: target?.name,
                                         root: rootPath, folder: folder, previousFolder: previousFolder, options: options)

        // 폴더 충돌 — 다른 모음 폴더와 같거나 겹치면 막는다(이전 보관 폴더 포함).
        let others = context.physicalFolders.conflictMap(excluding: target?.id, parentID: target?.parentID)
        if let owner = others[ArchiveCollectionName.folderKey(folder)] {
            issues.append(ArchiveCollectionError.folderInUse(owner).description)
        } else if let owner = ArchiveFolderRules.nestedOwner(of: folder, otherFolders: others) {
            issues.append(ArchiveFolderRules.nestedMessage(folder: folder, owner: owner))
        }
        if !fileExists(rootPath) {
            issues.append("보관 위치를 찾을 수 없습니다: \(rootPath)")
        } else if !writable(rootPath) {
            issues.append("보관 위치에 쓸 수 없습니다(권한): \(rootPath)")
        }
        let folderPath = plan.folderPath
        guard ArchiveFolderRules.isInside(folderPath, root: rootPath) else {
            plan.blockingIssues = issues + ["보관 폴더가 보관 위치 밖을 가리킵니다"]
            return plan
        }

        // 파일별
        var reserved: [String: Set<String>] = [:]
        var seen = Set<String>()
        for record in context.files where seen.insert(record.id).inserted {
            let destination = ArchiveCollectionPlanner.directory(for: record, folderPath: folderPath, dateSubfolders: options.dateSubfolders, calendar: calendar)
            let currentName = record.currentPath.map { ($0 as NSString).lastPathComponent } ?? record.fileName
            var entry = ArchiveReclassifyEntry(fileID: record.id, fileName: currentName, sourcePath: record.currentPath,
                                               destinationDirectory: destination, destinationName: currentName, status: .archive, size: record.size,
                                               currentPrimaryName: context.primaryByFile[record.id].flatMap { context.collectionNames[$0] })
            defer { plan.entries.append(entry) }
            if options.excluded.contains(record.id) { entry.status = .excluded; continue }
            if record.lifecycle.isMoving { entry.status = .busy; continue }
            guard let source = record.currentPath, fileExists(source) else { entry.status = .sourceMissing; continue }
            switch fileType(source) {
            case .typeSymbolicLink?: entry.status = .symlink; continue
            case .typeRegular?, nil: break
            case .typeDirectory? where record.isDirectory:
                // 폴더 항목(v0.1.3 B8): 통째로 옮긴다 — 크기는 안의 파일 합. 다 읽지 못하거나 대상이 폴더 안이면 옮기지 않는다.
                guard let summary = ArchiveTree.measure(source), !ArchiveTree.isSameOrInside(destination, source) else { entry.status = .directory; continue }
                entry.size = summary.bytes
            default: entry.status = .notRegularFile; continue
            }
            let sourceKey = ArchiveCollectionName.key((source as NSString).deletingLastPathComponent)
            let folderKey = ArchiveCollectionName.key(folderPath)
            let archived = record.lifecycle == .archived
            if archived && (sourceKey == folderKey || sourceKey.hasPrefix(folderKey + "/")) {
                entry.status = .reassign
                entry.destinationDirectory = (source as NSString).deletingLastPathComponent
                continue
            }
            entry.status = archived ? .relocate : .archive
            entry.crossVolume = !sameVolume(source, rootPath)
            if let sha = record.sha256, let known = context.knownContent[sha], ArchiveCollectionName.key(known) != ArchiveCollectionName.key(source) {
                entry.sameContentAs = known
            }
            let name = ArchiveCollectionPlanner.availableName(currentName, in: destination, reserved: &reserved, fileExists: fileExists,
                                                              isDirectory: record.isDirectory)
            guard name != currentName else { continue }
            let existing = (destination as NSString).appendingPathComponent(currentName)
            let duplicate = fileExists(existing) && (record.sha256 ?? contentHash(source)).map { $0 == contentHash(existing) } == true
            let policy = duplicate ? options.duplicate : options.nameConflict
            if policy == .skip {
                reserved[destination]?.remove(name.lowercased())
                entry.status = duplicate ? .skipDuplicate(existing) : .skipConflict(existing)
            } else {
                entry.destinationName = name
                entry.renamed = true
            }
        }

        // 대상 폴더에 이미 있는 다른 파일 — 그대로 둔다(알림).
        if fileExists(folderPath) {
            let planned = Set(plan.entries.compactMap { $0.sourcePath.map { ArchiveCollectionName.key($0) } })
            let foreign = folderEntries(folderPath).filter { $0 != ".DS_Store" && !$0.hasPrefix(".notchmanager-archive-") }
                .filter { !planned.contains(ArchiveCollectionName.key((folderPath as NSString).appendingPathComponent($0))) }
            if !foreign.isEmpty {
                warnings.append("대상 폴더에 이미 항목 \(foreign.count)개가 있습니다 — 그대로 두고, 이름이 겹치면 위 정책을 따릅니다")
            }
        }
        // 공간 — 다른 볼륨으로 복사하는 크기만(같은 볼륨은 이름 바꾸기).
        plan.availableBytes = capacity(fileExists(folderPath) ? folderPath : rootPath)
        let needed = plan.crossVolumeBytes
        if needed > 0, let available = plan.availableBytes, available < needed + ArchiveMover.capacityMargin {
            issues.append("목적지 공간이 부족합니다(필요 \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)), 남음 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)))")
        }
        if case .rename = mode, plan.changing.isEmpty, previousFolder != nil, folder != previousFolder {
            warnings.append("이 모음 폴더에 실제로 보관된 파일이 없어 이름만 바꿉니다")
        }
        plan.blockingIssues = issues
        plan.warnings = warnings
        return plan
    }

    static func nameIssues(_ name: String, excluding id: String?, names: [String: String]) -> [String] {
        guard !name.isEmpty else { return [ArchiveCollectionError.emptyName.description] }
        let key = ArchiveCollectionName.key(name)
        if let clash = names.first(where: { $0.key != id && ArchiveCollectionName.key($0.value) == key }) {
            return [ArchiveCollectionError.duplicateName(clash.value).description]
        }
        return []
    }
}

// MARK: - 빈 폴더 정리

nonisolated enum ArchiveFolderCleanup {
    struct Result: Equatable, Sendable {
        var removed: [String] = []
        /// `.DS_Store`만 남아 지우지 않은 폴더(Finder 보기 설정 파일도 지우지 않는다).
        var keptDSStoreOnly: [String] = []
    }

    /// 이번 작업으로 파일이 빠져나간 폴더 중 완전히 빈 것만 지우고, 보관 위치(루트) 직전까지 위로 올라간다.
    /// POSIX `rmdir`만 쓴다 — 비어 있지 않으면 실패하므로 파일을 지울 수 없다. 심볼릭 링크 폴더는 건드리지 않는다.
    static func removeEmptyFolders(_ directories: [String], root: String) -> Result {
        var result = Result()
        let fm = FileManager.default
        for start in directories.sorted(by: { $0.count > $1.count }) {
            var directory = start
            while ArchiveFolderRules.isInside(directory, root: root) {
                guard (try? fm.attributesOfItem(atPath: directory)[.type] as? FileAttributeType) == .typeDirectory,
                      let contents = try? fm.contentsOfDirectory(atPath: directory) else { break }
                if contents.isEmpty, Darwin.rmdir(directory) == 0 {
                    result.removed.append(directory)
                    directory = (directory as NSString).deletingLastPathComponent
                    continue
                }
                if contents == [".DS_Store"], !result.keptDSStoreOnly.contains(directory) { result.keptDSStoreOnly.append(directory) }
                break
            }
        }
        return result
    }
}

// MARK: - 실행 (승인 후)

nonisolated struct ArchiveReclassifyResult: Equatable, Sendable {
    var batchID: String
    var targetCollectionID: String?
    var outcomes: [ArchiveMoveOutcome] = []
    var cleanup = ArchiveFolderCleanup.Result()
    var renamedOnly = false

    var succeeded: [ArchiveMoveOutcome] { outcomes.filter { $0.error == nil } }
    var failures: [ArchiveMoveOutcome] { outcomes.filter { $0.error != nil } }
}

nonisolated enum ArchiveReclassifyError: Error, Equatable, CustomStringConvertible {
    case blocked([String])
    case notFound

    var description: String {
        switch self {
        case .blocked(let issues): return issues.joined(separator: " · ")
        case .notFound: return "모음을 찾을 수 없습니다"
        }
    }
}

/// 계획 실행 — 화면(승인)과 테스트가 같은 경로를 쓴다. 파일 시스템은 저널 이동기로만 바꾼다.
/// 순서: 대상 모음 준비 → 파일별 전·후 상태(소속·물리 모음·이름/폴더)를 먼저 모두 적음(하나라도 실패하면 아무것도 옮기지 않음)
/// → 이동(확정 트랜잭션에서 상태 적용) · 소속만 바꾸기 → 비게 된 원래 폴더 정리(rmdir).
nonisolated enum ArchiveReclassifyExecutor {
    static func execute(_ plan: ArchiveReclassifyPlan, store: ArchiveStore, mover: ArchiveMover,
                        batchID: String = UUID().uuidString) throws -> ArchiveReclassifyResult {
        guard plan.canExecute else { throw ArchiveReclassifyError.blocked(plan.blockingIssues.isEmpty ? ["옮길 파일이 없습니다"] : plan.blockingIssues) }
        var result = ArchiveReclassifyResult(batchID: batchID, targetCollectionID: plan.targetCollectionID)
        var changes: [String: ArchiveAssignmentChange] = [:]
        switch plan.mode {
        case .move(let sources):
            let targetID: String
            if let id = plan.targetCollectionID {
                guard let target = try store.collection(id: id) else { throw ArchiveReclassifyError.notFound }
                if target.archiveFolder == nil && target.origin == .user { try store.setArchiveFolder(id: id, plan.folder) }
                targetID = id
            } else {
                targetID = try store.createCollection(name: plan.targetName, archiveFolder: plan.folder).id
            }
            result.targetCollectionID = targetID
            for entry in plan.changing {
                changes[entry.fileID] = try store.moveChange(fileID: entry.fileID, target: targetID, sources: sources, physical: true)
            }
        case .rename:
            guard let id = plan.targetCollectionID, let collection = try store.collection(id: id) else { throw ArchiveReclassifyError.notFound }
            if plan.isNameOnly {
                try store.renameCollection(id: id, to: plan.targetName)
                if collection.origin == .user, let previous = plan.previousFolder, try store.storedFileIDs(in: id).isEmpty,
                   ArchiveCollectionName.folderKey(previous) != ArchiveCollectionName.folderKey(plan.folder) {
                    try store.clearArchiveFolder(id: id)
                }
                result.renamedOnly = true
                return result
            }
            for entry in plan.changing {
                changes[entry.fileID] = try store.renameChange(fileID: entry.fileID, collectionID: id, newName: plan.targetName, newFolder: plan.folder)
            }
        }
        let requests = plan.moving.map { entry in
            ArchiveMoveRequest(fileID: entry.fileID, destinationDirectory: entry.destinationDirectory, relocateArchived: entry.status == .relocate,
                               change: changes[entry.fileID])
        }
        result.outcomes = mover.archive(requests, batchID: batchID)
        result.outcomes += mover.reassign(plan.reassigning.compactMap { e in changes[e.fileID].map { (fileID: e.fileID, change: $0) } }, batchID: batchID)
        if plan.options.cleanEmptyFolders {
            let left = Set(result.succeeded.map(\.fileID))
            let folders = plan.sourceFolders.filter { folder in
                plan.moving.contains { left.contains($0.fileID) && ($0.sourcePath as NSString?)?.deletingLastPathComponent == folder }
            }
            result.cleanup = ArchiveFolderCleanup.removeEmptyFolders(folders, root: plan.root)
        }
        // 새로 만든 모음인데 하나도 옮기지 못했으면 빈 모음을 남기지 않는다.
        if plan.targetCollectionID == nil, result.succeeded.isEmpty, let id = result.targetCollectionID {
            try? store.deleteCollection(id: id)
            result.targetCollectionID = nil
        }
        return result
    }

    /// 모음 "보관하기"(B3 계획) — 물리 모음 = 이 모음을 같은 확정 트랜잭션에서 기록한다.
    static func store(_ plan: ArchiveCollectionPlan, collection: ArchiveCollection, store: ArchiveStore, mover: ArchiveMover,
                      batchID: String = UUID().uuidString) throws -> [ArchiveMoveOutcome] {
        guard plan.blockingIssue == nil else { throw ArchiveReclassifyError.blocked([plan.blockingIssue!]) }
        if collection.archiveFolder == nil && collection.origin == .user { try store.setArchiveFolder(id: collection.id, plan.folder) }
        var changes: [String: ArchiveAssignmentChange] = [:]
        for entry in plan.moving { changes[entry.fileID] = try store.storeChange(fileID: entry.fileID, collectionID: collection.id) }
        return mover.archive(plan.requests(change: { changes[$0] }), batchID: batchID)
    }
}
