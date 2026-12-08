import Foundation

// MARK: - Smart Backup 복원(지시서 §13) — 목록 · 계획(미리보기) · 실행 · 모음 재구성
//
// 기준은 외장 매체의 매니페스트·세대 파일뿐이다(Mac DB가 비어 있어도, 다른 Mac에서도 복원). 매체는 읽기만 한다 —
// 복구(BackupRecovery)·검증 쓰기·매니페스트 저장을 부르지 않고, 복원 위치가 백업 루트 안이면 거부한다.
// 읽기는 객체의 실제 경로(이전 세대는 Versions/, 충돌로 바뀐 이름), 놓을 이름은 논리 경로에서. 확정 전 SHA-256을 두 번(복사하며·다시 읽어) 비교한다.
// 기존 파일은 덮어쓰지 않는다: 기본은 새 별도 폴더. 명시적 덮어쓰기는 검증이 끝난 뒤 기존 파일을 휴지통으로 옮기고 놓는다(영구 삭제 없음).
// 앱 타깃에 작업 공간 복원(`RestorePlan`·`RestoreEngine`…)이 함께 컴파일되므로 이 파일의 이름은 모두 `BackupRestore…`/`BackupCollectionReconstruct…`로 시작한다.

// MARK: 경로 규칙(논리 경로 = 백업 루트 기준, NFC, `/`)

nonisolated enum BackupRestorePath {
    /// 안전한 상대 경로인지(절대 경로·빈 칸·`.`·`..` 거부) — 손으로 고친 매니페스트가 복원 위치 밖에 쓰지 못하게.
    static func isSafeRelative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func parent(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return "" }
        return String(path[..<i])
    }

    static func name(_ path: String) -> String {
        guard let i = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: i)...])
    }

    static func join(_ a: String, _ b: String) -> String { a.isEmpty ? b : (b.isEmpty ? a : a + "/" + b) }

    static func componentCount(_ path: String) -> Int { path.isEmpty ? 0 : path.split(separator: "/", omittingEmptySubsequences: false).count }

    static func dropComponents(_ path: String, _ count: Int) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).dropFirst(count).joined(separator: "/")
    }

    /// 대소문자·NFC 무시로 `path`가 `prefix`이거나 그 아래인지("" = 모두).
    static func isUnder(_ path: String, _ prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        let p = BackupPathKey.fold(path), q = BackupPathKey.fold(prefix)
        return p == q || p.hasPrefix(q + "/")
    }
}

// MARK: 목록(세대·트리) — 매체만으로

nonisolated struct BackupRestoreGenerationInfo: Codable, Hashable, Sendable, Identifiable {
    var sequence: Int
    var generationID: String
    var createdAt: Date
    var complete: Bool
    var entryCount: Int
    var totalBytes: Int64
    /// 세대 파일이 매체에 있는지(없으면 이 세대는 복원할 수 없다 — 목록에는 남긴다).
    var fileAvailable: Bool
    var id: Int { sequence }
}

nonisolated enum BackupRestoreNodeKind: String, Codable, Sendable { case group, collection, folder, file }

/// 복원 화면의 탐색 트리 한 칸. `logicalPath`가 그대로 선택 값이 된다(파일·폴더), 모음은 `collectionID`.
nonisolated struct BackupRestoreTreeNode: Codable, Hashable, Sendable, Identifiable {
    var kind: BackupRestoreNodeKind
    /// 화면 이름(모음은 모음 이름, 나머지는 매체의 폴더·파일 이름).
    var name: String
    /// 백업 루트 기준 논리 경로("" = 세대 전체).
    var logicalPath: String
    var collectionID: String?
    /// 백업할 때 이름을 바꿨으면 원래 이름(파일).
    var originalName: String?
    var fileCount: Int
    var totalBytes: Int64
    /// 매니페스트 기준으로 복원할 수 없는 파일 수(객체 없음·휴지통·손상·없음) — 실제 파일 확인은 미리보기에서.
    var unavailableCount: Int
    var children: [BackupRestoreTreeNode]
    var id: String { logicalPath }
}

nonisolated struct BackupRestoreCatalog: Sendable {
    var root: URL
    var backupRootID: String
    var manifest: BackupManifest
    var manifestRecoveredFrom: String?
    /// 최신 세대가 먼저.
    var generations: [BackupRestoreGenerationInfo]
    var warnings: [String]

    /// 매체의 매니페스트를 읽는다(쓰지 않는다). 루트 id 파일이 있으면 매니페스트의 루트 id와 같아야 한다.
    static func load(root: URL) throws -> BackupRestoreCatalog {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { throw BackupError.destinationOffline }
        guard let loaded = try BackupManifestStore.load(root: root) else {
            throw BackupError.manifestInvalid("관리형 백업이 아닙니다(매니페스트 없음)")
        }
        let manifest = loaded.manifest
        var warnings: [String] = []
        if let identity = readIdentity(root) {
            guard identity.backupRootID == manifest.backupRootID else {
                throw BackupError.identityMismatch(expected: manifest.backupRootID, found: identity.backupRootID)
            }
        } else {
            warnings.append("루트 id 파일이 없습니다 — 매니페스트만으로 복원합니다")
        }
        if let from = loaded.recoveredFrom { warnings.append("매니페스트를 보관본(\(from))에서 읽었습니다") }
        if !BackupJournal.pending(root: root).isEmpty {
            warnings.append("끝나지 않은 백업 작업이 있습니다 — 마지막 세대에 빠진 파일이 있을 수 있습니다(복원은 매체를 고치지 않습니다)")
        }
        let infos = manifest.generations.sorted { $0.sequence > $1.sequence }.map { g in
            BackupRestoreGenerationInfo(sequence: g.sequence, generationID: g.generationID, createdAt: g.createdAt, complete: g.complete,
                                        entryCount: g.entryCount, totalBytes: g.totalBytes,
                                        fileAvailable: fm.fileExists(atPath: BackupManifestStore.generationURL(root, sequence: g.sequence).path))
        }
        return BackupRestoreCatalog(root: root, backupRootID: manifest.backupRootID, manifest: manifest, manifestRecoveredFrom: loaded.recoveredFrom,
                                    generations: infos, warnings: warnings)
    }

    static func readIdentity(_ root: URL) -> BackupRootIdentity? {
        let url = BackupManifestStore.metadataURL(root).appendingPathComponent(BackupLayout.rootIdentityFile)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? BackupManifestStore.decoder.decode(BackupRootIdentity.self, from: data)
    }

    /// 세대 파일(이 백업의 것인지·순번이 맞는지 확인).
    func generation(_ sequence: Int) throws -> BackupGenerationFile {
        guard manifest.generations.contains(where: { $0.sequence == sequence }) else {
            throw BackupError.manifestInvalid("세대 \(sequence)이(가) 매니페스트에 없습니다")
        }
        let file: BackupGenerationFile
        do { file = try BackupManifestStore.loadGeneration(root: root, sequence: sequence) } catch {
            throw BackupError.manifestInvalid("세대 파일을 읽지 못했습니다: \(sequence)")
        }
        guard file.sequence == sequence, file.backupRootID == manifest.backupRootID, file.schemaVersion <= BackupLayout.schemaVersion else {
            throw BackupError.manifestInvalid("세대 파일이 이 백업의 것이 아닙니다: \(sequence)")
        }
        return file
    }

    func tree(sequence: Int) throws -> BackupRestoreTreeNode { Self.tree(of: try generation(sequence), objects: manifest.objects) }

    /// 세대 하나의 트리: Collections/(모음 노드)·Files/·폴더·빈 폴더·파일.
    static func tree(of generation: BackupGenerationFile, objects: [String: BackupObject]) -> BackupRestoreTreeNode {
        let top = BackupRestoreTreeBuilder(kind: .group, name: "세대 \(generation.sequence)", logicalPath: "")
        func folder(_ path: String) -> BackupRestoreTreeBuilder {
            var node = top
            for part in path.split(separator: "/") { node = node.child(String(part), kind: node === top ? .group : .folder) }
            return node
        }
        for dir in generation.emptyDirectories where BackupRestorePath.isSafeRelative(dir) { _ = folder(dir) }
        for c in generation.collections where BackupRestorePath.isSafeRelative(c.folderPath) {
            let node = folder(BackupLayout.collectionsFolder + "/" + c.folderPath)
            node.kind = .collection
            node.collectionID = c.id
            node.name = c.name
        }
        for e in generation.entries where BackupRestorePath.isSafeRelative(e.logicalPath) {
            let leaf = folder(BackupRestorePath.parent(e.logicalPath)).child(BackupRestorePath.name(e.logicalPath), kind: .file)
            let object = objects[e.objectID]
            leaf.size = object?.size ?? 0
            leaf.unavailable = object?.state != .present
            leaf.originalName = e.originalName
        }
        return top.freeze()
    }
}

private nonisolated final class BackupRestoreTreeBuilder {
    var kind: BackupRestoreNodeKind
    var name: String
    let logicalPath: String
    var collectionID: String?
    var originalName: String?
    var size: Int64 = 0
    var unavailable = false
    var children: [String: BackupRestoreTreeBuilder] = [:]

    init(kind: BackupRestoreNodeKind, name: String, logicalPath: String) {
        self.kind = kind
        self.name = name
        self.logicalPath = logicalPath
    }

    func child(_ name: String, kind: BackupRestoreNodeKind) -> BackupRestoreTreeBuilder {
        let key = BackupPathKey.fold(name)
        if let existing = children[key] { return existing }
        let node = BackupRestoreTreeBuilder(kind: kind, name: name, logicalPath: BackupRestorePath.join(logicalPath, name))
        children[key] = node
        return node
    }

    func freeze() -> BackupRestoreTreeNode {
        if kind == .file {
            return BackupRestoreTreeNode(kind: .file, name: name, logicalPath: logicalPath, collectionID: nil, originalName: originalName,
                                         fileCount: 1, totalBytes: size, unavailableCount: unavailable ? 1 : 0, children: [])
        }
        let frozen = children.values.map { $0.freeze() }.sorted { a, b in
            if (a.kind == .file) != (b.kind == .file) { return a.kind != .file }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return BackupRestoreTreeNode(kind: kind, name: name, logicalPath: logicalPath, collectionID: collectionID, originalName: nil,
                                     fileCount: frozen.reduce(0) { $0 + $1.fileCount }, totalBytes: frozen.reduce(0) { $0 + $1.totalBytes },
                                     unavailableCount: frozen.reduce(0) { $0 + $1.unavailableCount }, children: frozen)
    }
}

// MARK: 선택 · 정책 · 계획(미리보기)

nonisolated enum BackupRestoreSelection: Codable, Hashable, Sendable {
    /// 파일 하나(논리 경로) → 복원 위치에 파일 이름으로.
    case file(logicalPath: String)
    /// 폴더(논리 경로 접두사) → 복원 위치에 그 폴더 이름부터 하위 구조 그대로.
    case folder(logicalPath: String)
    /// 모음 하나 이상(하위 모음 포함) → 고른 맨 위 모음 폴더 이름부터.
    case collections([String])
    /// 세대 전체 → `Collections/`·`Files/` 구조 그대로.
    case generation
}

nonisolated enum BackupRestoreCollisionPolicy: String, Codable, Sendable, CaseIterable {
    /// 새 별도 폴더에 복원(기본 — 기존 파일과 겹치지 않는다).
    case separateFolder
    /// 겹치면 "이름 (1).확장자".
    case newName
    /// 겹치면 건너뜀(기존 파일 유지).
    case skipExisting
    /// 명시적 덮어쓰기: 검증이 끝난 뒤 기존 파일을 휴지통으로 옮기고 그 자리에 둔다(휴지통 실패 → 건너뜀).
    case overwrite
}

nonisolated enum BackupRestoreItemAction: String, Codable, Sendable {
    case place, placeRenamed, skipExisting, overwrite
}

nonisolated struct BackupRestoreItem: Codable, Hashable, Sendable {
    var logicalPath: String
    /// 복원 위치(`restoreRoot`) 기준 상대 경로(겹침을 피한 이름 — 실행 때 다시 확인한다).
    var relativePath: String
    var objectID: String
    /// 매체에서 읽을 실제 경로(백업 루트 기준 — 이전 세대는 Versions/ 아래).
    var physicalPath: String
    var size: Int64
    var sha256: String
    var collectionIDs: [String]
    var sourceRecordID: String?
    var sourcePath: String
    var originalName: String?
    var action: BackupRestoreItemAction
    /// 겹친 기존 항목(복원 위치 기준).
    var conflictWith: String?
}

nonisolated struct BackupRestoreConflict: Codable, Hashable, Sendable {
    var logicalPath: String
    /// 원래 두려던 자리(복원 위치 기준).
    var targetRelativePath: String
    /// 그 자리에 이미 있는 항목(대소문자·NFC 무시로 겹침, 실제 이름).
    var existingRelativePath: String
    var resolution: BackupRestoreItemAction
}

nonisolated struct BackupRestoreUnrestorable: Codable, Hashable, Sendable {
    var logicalPath: String
    var objectID: String?
    /// "object-unknown" | "object-trashed" | "object-missing" | "object-corrupted" | "physical-missing" | "physical-not-file" | "size-mismatch"
    /// | "invalid-path" | "destination-blocked" | "destination-inside-backup" | "existing-not-file"
    var reason: String
}

nonisolated struct BackupRestorePlan: Codable, Hashable, Sendable {
    var sourceRoot: URL
    var backupRootID: String
    var generationSequence: Int
    var generationCreatedAt: Date
    var generationComplete: Bool
    var selection: BackupRestoreSelection
    var collision: BackupRestoreCollisionPolicy
    /// 사용자가 고른 위치.
    var destination: URL
    /// 실제로 파일을 둘 폴더(별도 폴더 정책이면 `destination` 아래 새 폴더 — 실행 때 만든다).
    var restoreRoot: URL
    var separateFolderName: String?
    var items: [BackupRestoreItem]
    /// 만들 폴더(빈 폴더·모음 폴더 — 복원 위치 기준).
    var directories: [String]
    /// 미리보기: 복원 뒤 폴더 구조(복원 위치 기준, 정렬).
    var folders: [String]
    /// 미리보기: 복원할 모음 구조(세대의 노드 그대로).
    var collections: [BackupCollectionNode]
    var conflicts: [BackupRestoreConflict]
    var unrestorable: [BackupRestoreUnrestorable]
    var warnings: [String]
    /// 실행을 막는 문제(비어 있어야 실행).
    var blockingProblems: [String]
    var availableBytes: Int64?

    var createsRestoreRoot: Bool { separateFolderName != nil }
    var placed: [BackupRestoreItem] { items.filter { $0.action != .skipExisting } }
    var fileCount: Int { placed.count }
    var totalBytes: Int64 { placed.reduce(0) { $0 + $1.size } }
    var expectedRestored: Int { fileCount }
    var expectedSkipped: Int { items.count - placed.count }
    var expectedRenamed: Int { items.filter { $0.action == .placeRenamed }.count }
    var expectedOverwritten: Int { items.filter { $0.action == .overwrite }.count }
    var expectedUnrestorable: Int { unrestorable.count }
}

nonisolated enum BackupRestorePlanner {
    /// 공간 여유(엔진과 같은 64MB).
    static let spaceMargin: Int64 = 64 << 20

    /// 매체만 읽어 미리보기를 만든다(아무것도 쓰지 않는다 — 별도 폴더도 실행 때 만든다).
    static func plan(root: URL, generation sequence: Int, selection: BackupRestoreSelection, destination: URL,
                     collision: BackupRestoreCollisionPolicy = .separateFolder, now: Date = Date()) throws -> BackupRestorePlan {
        let catalog = try BackupRestoreCatalog.load(root: root)
        let gen = try catalog.generation(sequence)
        let picked = select(selection, in: gen)
        var problems: [String] = []
        var warnings = catalog.warnings
        if !gen.complete { warnings.append("세대 \(sequence)은(는) 완전하지 않습니다(중단·일부 실패로 끝남) — 기록된 항목만 복원합니다") }
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir) || !isDir.boolValue {
            problems.append("복원 위치가 없거나 폴더가 아닙니다")
        }
        if isInsideBackup(destination, root: root) { problems.append("복원 위치가 백업 폴더 안입니다 — 백업 매체는 바꾸지 않습니다") }
        if picked.entries.isEmpty && picked.directories.isEmpty { problems.append("선택한 항목이 이 세대에 없습니다") }

        let separateName = collision == .separateFolder ? freeName(in: destination, base: separateFolderName(sequence: sequence, now: now)) : nil
        let restoreRoot = separateName.map { destination.appendingPathComponent($0, isDirectory: true) } ?? destination
        var lister = BackupRestoreLister(base: restoreRoot, fresh: separateName != nil, backupRoot: root)
        var items: [BackupRestoreItem] = []
        var conflicts: [BackupRestoreConflict] = []
        var unrestorable: [BackupRestoreUnrestorable] = []
        for (e, relative) in picked.entries {
            let blocked = lister.blockReason(BackupRestorePath.parent(relative))
            if let reason = problem(of: e, relative: relative, objects: catalog.manifest.objects, root: root) ?? blocked {
                unrestorable.append(BackupRestoreUnrestorable(logicalPath: e.logicalPath, objectID: e.objectID, reason: reason))
                continue
            }
            let object = catalog.manifest.objects[e.objectID]!
            var item = BackupRestoreItem(logicalPath: e.logicalPath, relativePath: relative, objectID: e.objectID, physicalPath: object.physicalPath,
                                         size: object.size, sha256: object.sha256, collectionIDs: e.collectionIDs, sourceRecordID: e.sourceRecordID,
                                         sourcePath: e.sourcePath, originalName: e.originalName, action: .place, conflictWith: nil)
            let dir = BackupRestorePath.parent(relative)
            let name = BackupRestorePath.name(relative)
            if let existing = lister.existing(dir, name) {
                switch collision {
                case .skipExisting:
                    item.action = .skipExisting
                case .overwrite:
                    guard existing.isRegularFile else {
                        unrestorable.append(BackupRestoreUnrestorable(logicalPath: e.logicalPath, objectID: e.objectID, reason: "existing-not-file"))
                        continue
                    }
                    item.action = .overwrite
                case .separateFolder, .newName:
                    item.action = .placeRenamed
                    item.relativePath = BackupRestorePath.join(dir, lister.freeName(dir, name))
                }
                item.conflictWith = BackupRestorePath.join(dir, existing.name)
                conflicts.append(BackupRestoreConflict(logicalPath: e.logicalPath, targetRelativePath: relative,
                                                       existingRelativePath: item.conflictWith!, resolution: item.action))
            } else if lister.isTaken(dir, name) {
                // 고른 항목끼리 겹침(예: 다른 상위 아래 같은 이름의 모음 둘) — 기존 파일이 아니므로 정책과 관계없이 새 이름.
                item.action = .placeRenamed
                item.relativePath = BackupRestorePath.join(dir, lister.freeName(dir, name))
            }
            if item.action != .skipExisting { lister.take(dir, BackupRestorePath.name(item.relativePath)) }
            items.append(item)
        }
        var directories: [String] = []
        for dir in picked.directories {
            if let reason = BackupRestorePath.isSafeRelative(dir) ? lister.blockReason(dir) : "invalid-path" {
                unrestorable.append(BackupRestoreUnrestorable(logicalPath: dir, objectID: nil, reason: reason))
            } else {
                directories.append(dir)
            }
        }
        var seen = Set<String>()
        var folders: [String] = []
        for start in items.map({ BackupRestorePath.parent($0.relativePath) }) + directories {
            var p = start
            while !p.isEmpty, seen.insert(BackupPathKey.fold(p)).inserted {
                folders.append(p)
                p = BackupRestorePath.parent(p)
            }
        }
        let bytes = items.filter { $0.action != .skipExisting }.reduce(Int64(0)) { $0 + $1.size }
        let available = BackupFileIO.freeSpace(at: destination)
        if let available, bytes + spaceMargin > available {
            problems.append("저장 공간이 부족합니다 — 필요 \(bytes + spaceMargin)바이트, 남은 공간 \(available)바이트")
        }
        return BackupRestorePlan(sourceRoot: root, backupRootID: catalog.backupRootID, generationSequence: sequence, generationCreatedAt: gen.createdAt,
                                 generationComplete: gen.complete, selection: selection, collision: collision, destination: destination,
                                 restoreRoot: restoreRoot, separateFolderName: separateName, items: items, directories: directories,
                                 folders: folders.sorted(), collections: picked.collections, conflicts: conflicts, unrestorable: unrestorable,
                                 warnings: warnings, blockingProblems: problems, availableBytes: available)
    }

    /// 별도 폴더 이름: "NotchManager 복원 2026-11-18 1530 (v2)".
    static func separateFolderName(sequence: Int, now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return "NotchManager 복원 \(f.string(from: now)) (v\(sequence))"
    }

    /// `base`가 없으면 그대로, 있으면 "base (2)", "(3)"… — 대소문자·NFC 무시(이미 있는 폴더에 쓰지 않는다).
    static func freeName(in parent: URL, base: String) -> String {
        let names = listing(parent)
        var candidate = base
        var n = 2
        while names[BackupPathKey.fold(candidate)] != nil {
            candidate = "\(base) (\(n))"
            n += 1
        }
        return candidate
    }

    /// 폴더 안 이름(접은 키 → 실제 이름). 폴더가 없으면 빈 사전.
    static func listing(_ dir: URL) -> [String: String] {
        var out: [String: String] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] { out[BackupPathKey.fold(name)] = name }
        return out
    }

    /// realpath 기준으로 백업 루트이거나 그 안인지(대소문자·NFC 무시).
    static func isInsideBackup(_ url: URL, root: URL) -> Bool {
        let r = BackupPathKey.fold(BackupRealPath.resolve(root)), p = BackupPathKey.fold(BackupRealPath.resolve(url))
        return p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// 매체의 실제 파일 확인(일반 파일·크기). 문제가 없으면 nil.
    static func physicalProblem(_ url: URL, size: Int64) -> String? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return "physical-missing" }
        guard st.st_mode & S_IFMT == S_IFREG else { return "physical-not-file" }
        return Int64(st.st_size) == size ? nil : "size-mismatch"
    }

    private static func problem(of e: BackupGenerationEntry, relative: String, objects: [String: BackupObject], root: URL) -> String? {
        guard BackupRestorePath.isSafeRelative(e.logicalPath), BackupRestorePath.isSafeRelative(relative) else { return "invalid-path" }
        guard let object = objects[e.objectID] else { return "object-unknown" }
        guard object.state == .present else { return "object-\(object.state.rawValue)" }
        guard BackupRestorePath.isSafeRelative(object.physicalPath) else { return "invalid-path" }
        return physicalProblem(root.appendingPathComponent(object.physicalPath), size: object.size)
    }

    /// 선택 → (항목, 복원 위치 기준 상대 경로), 만들 폴더, 모음 노드.
    static func select(_ selection: BackupRestoreSelection, in gen: BackupGenerationFile)
        -> (entries: [(BackupGenerationEntry, String)], directories: [String], collections: [BackupCollectionNode]) {
        let collectionDirs = gen.collections.map { (node: $0, path: BackupLayout.collectionsFolder + "/" + $0.folderPath) }
        func uniqueDirs(_ dirs: [String]) -> [String] {
            var seen = Set<String>()
            return dirs.filter { seen.insert(BackupPathKey.fold($0)).inserted }
        }
        switch selection {
        case .generation:
            return (gen.entries.map { ($0, $0.logicalPath) }, uniqueDirs(gen.emptyDirectories + collectionDirs.map { $0.path }), gen.collections)
        case .file(let path):
            let matched = gen.entries.filter { BackupPathKey.fold($0.logicalPath) == BackupPathKey.fold(path) }
            let ids = Set(matched.flatMap(\.collectionIDs))
            return (matched.map { ($0, BackupRestorePath.name($0.logicalPath)) }, [], gen.collections.filter { ids.contains($0.id) })
        case .folder(let raw):
            var prefix = raw
            while prefix.hasSuffix("/") { prefix.removeLast() }
            let drop = BackupRestorePath.componentCount(BackupRestorePath.parent(prefix))
            let entries = gen.entries.filter { BackupRestorePath.isUnder($0.logicalPath, prefix) }
            let dirs = (gen.emptyDirectories + collectionDirs.map { $0.path }).filter { BackupRestorePath.isUnder($0, prefix) }
            let ids = Set(entries.flatMap(\.collectionIDs))
            let nodes = collectionDirs.filter { ids.contains($0.node.id) || BackupRestorePath.isUnder($0.path, prefix) }.map { $0.node }
            return (entries.map { ($0, BackupRestorePath.dropComponents($0.logicalPath, drop)) },
                    uniqueDirs(dirs.map { BackupRestorePath.dropComponents($0, drop) }), nodes)
        case .collections(let ids):
            var children: [String: [String]] = [:]
            for c in gen.collections { if let p = c.parentID { children[p, default: []].append(c.id) } }
            let known = Set(gen.collections.map(\.id))
            var selected = Set<String>()
            var stack = ids.filter { known.contains($0) }
            while let id = stack.popLast() { if selected.insert(id).inserted { stack += children[id] ?? [] } }
            let roots = collectionDirs.filter { selected.contains($0.node.id) && !($0.node.parentID.map(selected.contains) ?? false) }.map { $0.path }
            func relative(_ path: String) -> String? {
                guard let root = roots.first(where: { BackupRestorePath.isUnder(path, $0) }) else { return nil }
                return BackupRestorePath.dropComponents(path, BackupRestorePath.componentCount(BackupRestorePath.parent(root)))
            }
            var entries: [(BackupGenerationEntry, String)] = []
            for e in gen.entries {
                if let rel = relative(e.logicalPath) { entries.append((e, rel)) }
                else if !selected.isDisjoint(with: e.collectionIDs) { entries.append((e, e.logicalPath)) }
            }
            let dirs = (gen.emptyDirectories + collectionDirs.filter { selected.contains($0.node.id) }.map { $0.path }).compactMap(relative)
            return (entries, uniqueDirs(dirs), gen.collections.filter { selected.contains($0.id) })
        }
    }
}

/// 미리보기용 폴더 목록(실제 디스크 + 계획 안에서 이미 쓴 이름). 별도 폴더(새 폴더)면 디스크는 비어 있다고 본다.
private nonisolated struct BackupRestoreLister {
    let base: URL
    let fresh: Bool
    let backupRoot: URL
    private var disk: [String: [String: String]] = [:]
    private var taken: [String: Set<String>] = [:]
    private var blocked: [String: String?] = [:]

    init(base: URL, fresh: Bool, backupRoot: URL) {
        self.base = base
        self.fresh = fresh
        self.backupRoot = backupRoot
    }

    private func url(_ dir: String) -> URL { dir.isEmpty ? base : base.appendingPathComponent(dir, isDirectory: true) }

    mutating func names(_ dir: String) -> [String: String] {
        if fresh { return [:] }
        if let cached = disk[dir] { return cached }
        let names = BackupRestorePlanner.listing(url(dir))
        disk[dir] = names
        return names
    }

    mutating func existing(_ dir: String, _ name: String) -> (name: String, isRegularFile: Bool, isDirectory: Bool)? {
        guard let actual = names(dir)[BackupPathKey.fold(name)] else { return nil }
        var st = stat()
        guard lstat(url(dir).appendingPathComponent(actual).path, &st) == 0 else { return (actual, false, false) }
        let kind = st.st_mode & S_IFMT
        return (actual, kind == S_IFREG, kind == S_IFDIR)
    }

    func isTaken(_ dir: String, _ name: String) -> Bool { taken[BackupPathKey.fold(dir)]?.contains(BackupPathKey.fold(name)) == true }

    mutating func take(_ dir: String, _ name: String) { taken[BackupPathKey.fold(dir), default: []].insert(BackupPathKey.fold(name)) }

    mutating func freeName(_ dir: String, _ name: String) -> String {
        var n = 1
        var candidate: String
        repeat {
            candidate = BackupEngine.numbered(name, n)
            n += 1
        } while names(dir)[BackupPathKey.fold(candidate)] != nil || isTaken(dir, candidate)
        return candidate
    }

    /// 이 폴더에 둘 수 없는 이유: 경로 중간에 폴더가 아닌 것이 있음, 또는 백업 루트 안. 없으면 nil.
    mutating func blockReason(_ dir: String) -> String? {
        if let cached = blocked[dir] { return cached }
        var reason: String?
        if BackupRestorePlanner.isInsideBackup(url(dir), root: backupRoot) {
            reason = "destination-inside-backup"
        } else if !fresh {
            var parent = ""
            for part in dir.split(separator: "/").map(String.init) {
                guard let e = existing(parent, part) else { break }
                if !e.isDirectory { reason = "destination-blocked"; break }
                parent = BackupRestorePath.join(parent, e.name)
            }
        }
        blocked[dir] = .some(reason)
        return reason
    }
}

// MARK: 실행

nonisolated struct BackupRestoredFile: Codable, Hashable, Sendable {
    var logicalPath: String
    /// 복원한 파일의 절대 경로.
    var path: String
    var size: Int64
    var sha256: String
    var collectionIDs: [String]
    var sourceRecordID: String?
    var sourcePath: String
}

nonisolated struct BackupRestoreFailure: Codable, Hashable, Sendable {
    var logicalPath: String
    var reason: String
}

nonisolated struct BackupRestoreSkip: Codable, Hashable, Sendable {
    var logicalPath: String
    /// "existing"(정책대로) | "existing-not-file" | "trash-failed: …"
    var reason: String
    /// 사용자가 고른 정책대로 건너뜀(결과를 일부 성공으로 낮추지 않는다).
    var planned: Bool
}

nonisolated struct BackupRestoreTrashed: Codable, Hashable, Sendable {
    var originalPath: String
    var trashedTo: String?
}

nonisolated struct BackupRestoreResult: Codable, Hashable, Sendable {
    /// completed | partial | failed | cancelled
    var state: BackupJobState
    /// 실제로 쓴 폴더(별도 폴더가 그사이 생겼으면 "… (2)").
    var restoreRoot: URL
    var restored: [BackupRestoredFile]
    var skipped: [BackupRestoreSkip]
    var failed: [BackupRestoreFailure]
    /// 미리보기에서 복원할 수 없던 항목(그대로 옮겨 적는다 — 결과를 완료로 표시하지 않는다).
    var unrestorable: [BackupRestoreUnrestorable]
    var trashed: [BackupRestoreTrashed]
    /// 미리보기 뒤 생긴 파일과 겹쳐 실행 때 새 이름으로 둔 수.
    var renamedAtRun: Int
    var bytes: Int64
    var directoriesCreated: Int
    /// 취소·매체 분리로 시도하지 않은 항목 수.
    var notAttempted: Int
    var sourceOffline: Bool
    var fsyncFallbacks: Int
    var restoredCount: Int { restored.count }
}

nonisolated struct BackupRestorer: Sendable {
    var trash: any BackupTrash = SystemBackupTrash()

    init(trash: any BackupTrash = SystemBackupTrash()) { self.trash = trash }

    /// 항목마다: 매체의 실제 파일 → 대상 옆 임시 파일(`.nmbk-<id>.part`) 스트리밍 복사·SHA-256 → 매니페스트 해시와 비교 → 다시 읽어 비교 →
    /// (덮어쓰기면 기존 파일을 휴지통으로) → 겹치지 않을 때만 제자리로. 불일치는 실패(완료로 세지 않음). 취소해도 이미 복원한 파일은 남긴다.
    func run(_ plan: BackupRestorePlan, faults: BackupFaults = .none, progress: (BackupProgress) -> Void = { _ in },
             cancelled: () -> Bool = { false }) throws -> BackupRestoreResult {
        guard plan.blockingProblems.isEmpty else { throw BackupError.io("복원을 시작할 수 없습니다: " + plan.blockingProblems.joined(separator: " · ")) }
        try checkSource(plan)
        let restoreRoot = try prepareRestoreRoot(plan)
        var result = BackupRestoreResult(state: .copying, restoreRoot: restoreRoot, restored: [], skipped: [], failed: [], unrestorable: plan.unrestorable,
                                         trashed: [], renamedAtRun: 0, bytes: 0, directoriesCreated: 0, notAttempted: 0, sourceOffline: false,
                                         fsyncFallbacks: 0)
        let total = plan.items.count
        let bytesTotal = plan.totalBytes
        var bytesDone: Int64 = 0
        var wasCancelled = false
        for (index, item) in plan.items.enumerated() {
            if cancelled() { wasCancelled = true; result.notAttempted = total - index; break }
            progress(BackupProgress(phase: .copying, filesDone: index, filesTotal: total, bytesDone: bytesDone, bytesTotal: bytesTotal, current: item.logicalPath))
            do {
                let done = bytesDone
                let outcome = try restoreOne(item, plan: plan, restoreRoot: restoreRoot, faults: faults, cancelled: cancelled) { written in
                    progress(BackupProgress(phase: .copying, filesDone: index, filesTotal: total, bytesDone: done + written, bytesTotal: bytesTotal, current: item.logicalPath))
                }
                switch outcome {
                case .restored(let file, let renamed, let trashed, let fullFsync):
                    result.restored.append(file)
                    result.bytes += file.size
                    bytesDone += file.size
                    if renamed { result.renamedAtRun += 1 }
                    if let trashed { result.trashed.append(trashed) }
                    if !fullFsync { result.fsyncFallbacks += 1 }
                case .skipped(let skip):
                    result.skipped.append(skip)
                }
            } catch BackupError.cancelled {
                wasCancelled = true
                result.notAttempted = total - index
                break
            } catch let crash as BackupSimulatedCrash {
                throw crash
            } catch {
                result.failed.append(BackupRestoreFailure(logicalPath: item.logicalPath, reason: BackupEngine.describe(error)))
                // 매체가 사라졌으면 더 읽지 않는다(이미 복원한 파일은 남는다).
                if !FileManager.default.fileExists(atPath: BackupManifestStore.metadataURL(plan.sourceRoot).path) {
                    result.sourceOffline = true
                    result.notAttempted = total - index - 1
                    break
                }
            }
        }
        if !wasCancelled && !result.sourceOffline { createDirectories(plan, restoreRoot: restoreRoot, result: &result) }
        result.state = Self.finalState(result, cancelled: wasCancelled)
        progress(BackupProgress(phase: result.state, filesDone: result.restored.count, filesTotal: total, bytesDone: bytesDone, bytesTotal: bytesTotal, current: nil))
        return result
    }

    /// 완료는 실패·계획 밖 건너뜀·복원 불가 항목이 하나도 없을 때만. 아무것도 복원하지 못했으면 실패.
    static func finalState(_ r: BackupRestoreResult, cancelled: Bool) -> BackupJobState {
        if cancelled { return .cancelled }
        if r.failed.isEmpty && !r.skipped.contains(where: { !$0.planned }) && r.unrestorable.isEmpty && !r.sourceOffline { return .completed }
        return r.restored.isEmpty ? .failed : .partial
    }

    /// 끊긴 복원이 남긴 임시 파일(`.nmbk-*.part`)만 지운다 — `directory` 안에서만, 백업 루트 안은 건너뛴다(매체는 바꾸지 않는다).
    @discardableResult
    static func removeTempFiles(under directory: URL, sourceRoot: URL) -> Int {
        let fm = FileManager.default
        guard !BackupRestorePlanner.isInsideBackup(directory, root: sourceRoot),
              let walker = fm.enumerator(at: directory, includingPropertiesForKeys: nil, options: []) else { return 0 }
        var removed = 0
        for case let url as URL in walker {
            if BackupRestorePlanner.isInsideBackup(url, root: sourceRoot) { walker.skipDescendants(); continue }
            let name = url.lastPathComponent
            if name.hasPrefix(BackupLayout.tempPrefix), name.hasSuffix(".part"), (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    private nonisolated enum Outcome {
        case restored(BackupRestoredFile, renamed: Bool, trashed: BackupRestoreTrashed?, fullFsync: Bool)
        case skipped(BackupRestoreSkip)
    }

    private func checkSource(_ plan: BackupRestorePlan) throws {
        guard FileManager.default.fileExists(atPath: plan.sourceRoot.path) else { throw BackupError.destinationOffline }
        if let identity = BackupRestoreCatalog.readIdentity(plan.sourceRoot), identity.backupRootID != plan.backupRootID {
            throw BackupError.identityMismatch(expected: plan.backupRootID, found: identity.backupRootID)
        }
    }

    /// 별도 폴더는 지금 만든다 — 그사이 같은 이름이 생겼으면 "… (2)"(이미 있는 폴더에 쓰지 않는다, mkdir은 있으면 실패).
    private func prepareRestoreRoot(_ plan: BackupRestorePlan) throws -> URL {
        guard let base = plan.separateFolderName else { return plan.restoreRoot }
        let fm = FileManager.default
        var candidate = plan.restoreRoot
        var n = 2
        while true {
            do {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch {
                guard fm.fileExists(atPath: candidate.path), n < 1000 else { throw error }
                candidate = plan.destination.appendingPathComponent("\(base) (\(n))", isDirectory: true)
                n += 1
            }
        }
    }

    private func restoreOne(_ item: BackupRestoreItem, plan: BackupRestorePlan, restoreRoot: URL, faults: BackupFaults,
                            cancelled: () -> Bool, progress: (Int64) -> Void) throws -> Outcome {
        let fm = FileManager.default
        guard BackupRestorePath.isSafeRelative(item.relativePath), BackupRestorePath.isSafeRelative(item.physicalPath) else {
            throw BackupError.io("invalid-path")
        }
        let dirRel = BackupRestorePath.parent(item.relativePath)
        let dir = dirRel.isEmpty ? restoreRoot : restoreRoot.appendingPathComponent(dirRel, isDirectory: true)
        guard !BackupRestorePlanner.isInsideBackup(dir, root: plan.sourceRoot) else { throw BackupError.io("destination-inside-backup") }
        let source = plan.sourceRoot.appendingPathComponent(item.physicalPath)
        if let reason = BackupRestorePlanner.physicalProblem(source, size: item.size) { throw BackupError.io(reason) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 실행 때 다시 확인: 미리보기 뒤 생긴 파일은 건드리지 않는다(덮어쓰기 정책이어도 미리보기에서 승인한 항목만 휴지통으로).
        let originalName = BackupRestorePath.name(item.relativePath)
        var name = originalName
        var renamed = false
        var overwriteTarget: URL?
        let names = BackupRestorePlanner.listing(dir)
        if let existing = names[BackupPathKey.fold(name)] {
            let existingURL = dir.appendingPathComponent(existing)
            switch item.action {
            case .skipExisting:
                return .skipped(BackupRestoreSkip(logicalPath: item.logicalPath, reason: "existing", planned: true))
            case .overwrite:
                var st = stat()
                guard lstat(existingURL.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                    return .skipped(BackupRestoreSkip(logicalPath: item.logicalPath, reason: "existing-not-file", planned: false))
                }
                overwriteTarget = existingURL
            case .place, .placeRenamed:
                if plan.collision == .skipExisting {
                    return .skipped(BackupRestoreSkip(logicalPath: item.logicalPath, reason: "existing", planned: true))
                }
                var n = 1
                repeat {
                    name = BackupEngine.numbered(originalName, n)
                    n += 1
                } while names[BackupPathKey.fold(name)] != nil
                renamed = true
            }
        }
        let target = dir.appendingPathComponent(name)
        let temp = dir.appendingPathComponent("\(BackupLayout.tempPrefix)\(UUID().uuidString).part")
        let copy = try BackupFileIO.copyStreaming(from: source, to: temp, progress: progress, cancelled: cancelled)
        do {
            guard copy.bytes == item.size, copy.sha256 == item.sha256 else { throw BackupError.checksumMismatch(path: item.logicalPath) }
            guard try BackupFileIO.sha256(of: temp, cancelled: cancelled) == item.sha256 else { throw BackupError.checksumMismatch(path: item.logicalPath) }
            try faults.check(.beforeRestoreCommit)
        } catch let crash as BackupSimulatedCrash {
            throw crash
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        // 검증이 끝난 뒤에만 기존 파일을 휴지통으로 — 손상된 백업 때문에 사용자 파일을 치우지 않는다.
        var trashed: BackupRestoreTrashed?
        if let existing = overwriteTarget {
            do {
                let location = try trash.trash(existing)
                trashed = BackupRestoreTrashed(originalPath: existing.path, trashedTo: location?.path)
            } catch {
                try? fm.removeItem(at: temp)
                return .skipped(BackupRestoreSkip(logicalPath: item.logicalPath, reason: "trash-failed: \(BackupEngine.describe(error))", planned: false))
            }
        }
        do {
            try BackupFileIO.moveNoReplace(temp, to: target)
        } catch {
            try? fm.removeItem(at: temp)
            guard let trashed else { throw error }
            throw BackupError.io("move-failed-after-trash(기존 파일은 휴지통: \(trashed.trashedTo ?? trashed.originalPath)): \(BackupEngine.describe(error))")
        }
        let file = BackupRestoredFile(logicalPath: item.logicalPath, path: target.path, size: item.size, sha256: item.sha256,
                                      collectionIDs: item.collectionIDs, sourceRecordID: item.sourceRecordID, sourcePath: item.sourcePath)
        return .restored(file, renamed: renamed, trashed: trashed, fullFsync: copy.fullFsync)
    }

    private func createDirectories(_ plan: BackupRestorePlan, restoreRoot: URL, result: inout BackupRestoreResult) {
        let fm = FileManager.default
        for rel in plan.directories {
            let url = restoreRoot.appendingPathComponent(rel, isDirectory: true)
            guard BackupRestorePath.isSafeRelative(rel), !BackupRestorePlanner.isInsideBackup(url, root: plan.sourceRoot) else {
                result.failed.append(BackupRestoreFailure(logicalPath: rel, reason: "invalid-path"))
                continue
            }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                if !isDir.boolValue { result.failed.append(BackupRestoreFailure(logicalPath: rel, reason: "destination-blocked")) }
                continue
            }
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
                result.directoriesCreated += 1
            } catch {
                result.failed.append(BackupRestoreFailure(logicalPath: rel, reason: BackupEngine.describe(error)))
            }
        }
    }
}

// MARK: 모음 재구성(지시서 §13.6) — 선반 DB에 모음 트리·파일 레코드·소속을 새로 만든다

nonisolated struct BackupCollectionReconstructionReport: Codable, Hashable, Sendable {
    nonisolated struct Mapping: Codable, Hashable, Sendable {
        var oldID: String
        var newID: String
        /// 백업에 적힌 이름(세부 모음은 세부 이름).
        var requestedName: String
        /// 실제로 저장된 이름(세부 모음은 "상위 · 세부").
        var finalName: String
        var newParentID: String?
        /// 같은 이름이 있어 "(복원)"을 붙였다.
        var renamed: Bool
    }

    var collections: [Mapping] = []
    var recordsCreated = 0
    var recordsReused = 0
    /// 복원 파일 경로 → 연결한 파일 레코드 id.
    var fileRecords: [String: String] = [:]
    /// (모음, 파일) 소속 수.
    var membershipsAdded = 0
    /// 같은 원본 파일이 관계없는 모음 폴더마다 따로 복원된 사본 — 레코드 하나에 모든 소속을 모으고, 이 사본은 레코드 없이 남는다.
    var extraCopies: [String] = []
    /// 파일이 가리키는데 노드가 없는 모음 id(소속을 만들지 않음).
    var unknownCollectionIDs: [String] = []
    var problems: [String] = []

    var idMap: [String: String] { Dictionary(collections.map { ($0.oldID, $0.newID) }, uniquingKeysWith: { a, _ in a }) }
}

nonisolated struct BackupCollectionReconstructor {
    let store: ArchiveStore
    var now: () -> Date

    init(store: ArchiveStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    /// 한 트랜잭션: 모음은 항상 새 id(백업의 id를 다시 쓰지 않는다), 같은 이름이 있으면 "이름 (복원)", 부모 먼저.
    /// 파일 레코드는 경로로 찾고 없으면 만든다. 같은 원본(레코드 id + 원본 경로 + 해시)의 사본들은 레코드 하나로 모아 소속을 모두 준다.
    func reconstruct(files: [BackupRestoredFile], collections nodes: [BackupCollectionNode]) throws -> BackupCollectionReconstructionReport {
        try store.db.transaction { _ in try self.apply(files: files, nodes: nodes) }
    }

    private func apply(files: [BackupRestoredFile], nodes: [BackupCollectionNode]) throws -> BackupCollectionReconstructionReport {
        var report = BackupCollectionReconstructionReport()
        let stamp = now()
        var byID: [String: BackupCollectionNode] = [:]
        for node in nodes where byID[node.id] == nil { byID[node.id] = node }
        var created: [String: ArchiveCollection] = [:]
        var failed = Set<String>()
        var pending = byID.values.sorted { ($0.folderPath, $0.id) < ($1.folderPath, $1.id) }
        while !pending.isEmpty {
            var rest: [BackupCollectionNode] = []
            var progressed = false
            for node in pending {
                if let pid = node.parentID, byID[pid] != nil, created[pid] == nil {
                    if failed.contains(pid) {
                        failed.insert(node.id)
                        report.problems.append("\(node.name): 상위 모음을 만들지 못했습니다")
                        progressed = true
                    } else {
                        rest.append(node)
                    }
                    continue
                }
                make(node, parent: node.parentID.flatMap { created[$0] }, now: stamp, created: &created, failed: &failed, report: &report)
                progressed = true
            }
            // 부모 관계가 순환하면(손상된 매니페스트) 남은 첫 노드를 맨 위 모음으로 만든다.
            if !progressed, let first = rest.first {
                make(first, parent: nil, now: stamp, created: &created, failed: &failed, report: &report)
                rest.removeFirst()
            }
            pending = rest
        }

        var groups: [String: [BackupRestoredFile]] = [:]
        var order: [String] = []
        for f in files.sorted(by: { $0.logicalPath < $1.logicalPath }) {
            let key = f.sourcePath.isEmpty ? "path\u{1}\(f.path)" : "\(f.sourceRecordID ?? "")\u{1}\(f.sourcePath)\u{1}\(f.sha256)"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(f)
        }
        var members: [String: Set<String>] = [:]
        var unknown = Set<String>()
        for key in order {
            let group = groups[key] ?? []
            guard let first = group.first else { continue }
            var primary = first
            var recordID: String?
            for f in group {
                if let existing = try store.file(atPath: f.path) { primary = f; recordID = existing.id; break }
            }
            if let recordID {
                report.recordsReused += 1
                report.fileRecords[primary.path] = recordID
            } else {
                var record = ArchiveStore.newRecord(for: ArchiveInboxFile(path: first.path, name: (first.path as NSString).lastPathComponent, size: first.size,
                                                                          addedAt: stamp, origin: nil, isDirectory: false), now: stamp)
                record.sha256 = first.sha256
                try store.insert(record)
                report.recordsCreated += 1
                report.fileRecords[first.path] = record.id
                recordID = record.id
            }
            for f in group where f.path != primary.path { report.extraCopies.append(f.path) }
            for old in Set(group.flatMap(\.collectionIDs)) {
                if let new = created[old]?.id { members[new, default: []].insert(recordID!) } else if byID[old] == nil { unknown.insert(old) }
            }
        }
        for (collectionID, fileIDs) in members.sorted(by: { $0.key < $1.key }) {
            try store.addMembers(collectionID: collectionID, fileIDs: fileIDs.sorted(), source: .user, reason: "백업에서 복원", now: stamp)
            report.membershipsAdded += fileIDs.count
        }
        report.unknownCollectionIDs = unknown.sorted()
        return report
    }

    private func make(_ node: BackupCollectionNode, parent: ArchiveCollection?, now: Date, created: inout [String: ArchiveCollection],
                      failed: inout Set<String>, report: inout BackupCollectionReconstructionReport) {
        do {
            let (collection, renamed) = try create(node, parent: parent, now: now)
            created[node.id] = collection
            report.collections.append(.init(oldID: node.id, newID: collection.id, requestedName: node.name, finalName: collection.name,
                                            newParentID: parent?.id, renamed: renamed))
        } catch {
            failed.insert(node.id)
            report.problems.append("\(node.name): \(error)")
        }
    }

    /// 맨 위 모음은 보관 폴더 없이(아직 보관 전 — 파일은 복원 위치에 있다), 세부 모음은 상위 모음 폴더 아래 폴더 이름으로(세부 모음 규칙).
    private func create(_ node: BackupCollectionNode, parent: ArchiveCollection?, now: Date) throws -> (ArchiveCollection, Bool) {
        let base = ArchiveCollectionName.normalize(node.name) ?? "복원된 모음"
        var lastError: Error = ArchiveCollectionError.emptyName
        for attempt in 0..<100 {
            let name = Self.candidate(base, attempt: attempt, reserve: parent.map { $0.name.count + 3 } ?? 0)
            do {
                if let parent {
                    let folder = ArchiveSubgroupPlanner.folder(parentFolder: parent.archiveFolder ?? ArchiveCollectionName.folderName(parent.name), name: name)
                    return (try store.createSubgroup(parent: parent, name: name, folder: folder, now: now), attempt > 0)
                }
                return (try store.createCollection(name: name, now: now), attempt > 0)
            } catch let error as ArchiveCollectionError {
                guard case .duplicateName = error else { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    /// 0: 원래 이름, 1: "이름 (복원)", 2…: "이름 (복원 2)". 이름 한도(60자) 안에서 접미사가 잘리지 않게 앞부분을 줄인다.
    static func candidate(_ base: String, attempt: Int, reserve: Int) -> String {
        guard attempt > 0 else { return base }
        let suffix = attempt == 1 ? " (복원)" : " (복원 \(attempt))"
        let room = max(1, ArchiveCollectionName.maxLength - reserve - suffix.count)
        return String(base.prefix(room)).trimmingCharacters(in: .whitespaces) + suffix
    }
}
