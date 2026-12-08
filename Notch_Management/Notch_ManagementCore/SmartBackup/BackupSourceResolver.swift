import Foundation

// MARK: - 원본 스냅샷(지시서 §4) — 선반의 선택(파일·실제 폴더·모음)을 논리 경로 목록으로
//
// - 모음은 `parent_id`를 따라 깊이 제한 없이 포함, 폴더 경로는 조상 이름 전체("Collections/가족 기록/어린이집/…").
// - 같은 파일이 상위와 하위 모음에 모두 속하면 가장 깊은 하위 모음 한 곳에만 둔다. 서로 관계없는 모음이면 각 모음 폴더에 따로.
// - 실제 폴더는 하위 구조 그대로(심볼릭 링크는 따라가지 않음, 빈 폴더 기록, 시스템 파일 제외). 원본은 읽기만 한다.

nonisolated struct BackupSourceResolver {
    let store: ArchiveStore
    var now: () -> Date = Date.init

    func resolve(_ selection: BackupSelection) throws -> BackupSourceSnapshot {
        var builder = Builder()
        let all = try store.collections()
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var children: [String: [ArchiveCollection]] = [:]
        for c in all { if let p = c.parentID { children[p, default: []].append(c) } }

        // 모음: 고른 모음과 그 모든 하위 모음(순환 방지).
        var included: [String] = []
        var seen = Set<String>()
        func walk(_ id: String) {
            guard seen.insert(id).inserted, byID[id] != nil else { return }
            included.append(id)
            for child in (children[id] ?? []).sorted(by: { $0.name < $1.name }) { walk(child.id) }
        }
        for id in selection.collectionIDs { walk(id) }

        // 모음 폴더 경로: 조상 이름 전체(정리한 이름, 같은 부모 안에서 대소문자 무시로 겹치지 않게).
        var folderOf: [String: String] = [:]
        func folderPath(_ id: String, depth: Int = 0) -> String {
            if let known = folderOf[id] { return known }
            guard let c = byID[id], depth < 64 else { return "_" }
            let parentPath = c.parentID.flatMap { byID[$0] != nil ? folderPath($0, depth: depth + 1) : nil }
            let dir = BackupLayout.collectionsFolder + (parentPath.map { "/" + $0 } ?? "")
            let name = builder.allocate(BackupPathKey.sanitize(c.displayName), in: dir)
            let path = (parentPath.map { $0 + "/" } ?? "") + name
            folderOf[id] = path
            return path
        }
        var nodes: [BackupCollectionNode] = []
        for id in included {
            guard let c = byID[id] else { continue }
            nodes.append(BackupCollectionNode(id: id, name: c.displayName, parentID: c.parentID, folderPath: folderPath(id)))
        }

        // 파일 → 그 파일이 속한(고른 트리 안의) 모음들. 상위·하위에 모두 속하면 하위만.
        var memberships: [String: Set<String>] = [:]
        var records: [String: ArchiveFileRecord] = [:]
        for id in included {
            for r in try store.members(of: id) {
                memberships[r.id, default: []].insert(id)
                records[r.id] = r
            }
        }
        func isAncestor(_ a: String, of b: String) -> Bool {
            var cursor = byID[b]?.parentID
            var hops = 0
            while let p = cursor, hops < 64 {
                if p == a { return true }
                cursor = byID[p]?.parentID
                hops += 1
            }
            return false
        }
        for (fileID, cols) in memberships.sorted(by: { $0.key < $1.key }) {
            guard let r = records[fileID] else { continue }
            let deepest = cols.filter { c in !cols.contains { $0 != c && isAncestor(c, of: $0) } }
            for col in deepest.sorted() {
                let base = BackupLayout.collectionsFolder + "/" + folderPath(col)
                // 배치한 모음이 먼저, 이어서 그 파일이 속한 조상 모음들 — 복원 때 모든 소속을 되살린다(지시서 §13.6).
                let ancestors = cols.filter { $0 != col && isAncestor($0, of: col) }.sorted()
                builder.add(record: r, under: base, type: .collectionMember, collectionIDs: [col] + ancestors, resolver: self)
            }
        }

        // 낱개 파일·실제 폴더 → Files/
        for id in selection.fileIDs + selection.folderIDs {
            guard let r = try store.file(id: id) else { builder.excluded.append(BackupExcludedSource(path: id, reason: "missing")); continue }
            builder.add(record: r, under: BackupLayout.filesFolder, type: r.isDirectory ? .folderMember : .file, collectionIDs: [], resolver: self)
        }

        return BackupSourceSnapshot(id: UUID().uuidString, createdAt: now(), items: builder.items, emptyDirectories: builder.emptyDirectories,
                                    excluded: builder.excluded, collections: nodes)
    }

    /// 레코드의 실제 위치: 보관된 파일은 보관 경로, 아니면 현재(또는 마지막으로 알려진) 경로.
    static func location(of r: ArchiveFileRecord) -> String? {
        let fm = FileManager.default
        for candidate in [r.archivePath, r.currentPath, r.lastKnownPath].compactMap({ $0 }) where fm.fileExists(atPath: candidate) {
            return candidate
        }
        return nil
    }

    nonisolated struct Builder {
        var items: [BackupSourceItem] = []
        var emptyDirectories: [String] = []
        var excluded: [BackupExcludedSource] = []
        /// 디렉터리(논리 경로) → 이미 쓴 이름(대소문자 무시 키).
        private var taken: [String: Set<String>] = [:]
        /// 같은 원본을 같은 논리 위치에 두 번 넣지 않는다.
        private var placed = Set<String>()

        /// 겹치지 않는 이름: "이름 (1).확장자", "(2)"…
        mutating func allocate(_ name: String, in directory: String) -> String {
            let dirKey = BackupPathKey.fold(directory)
            var used = taken[dirKey] ?? []
            let (stem, ext) = BackupNames.splitExtension(name)
            var candidate = name
            var n = 1
            while used.contains(BackupPathKey.fold(candidate)) {
                // " (n)"을 붙여도 이름 길이 한도를 넘지 않게 앞부분을 줄인다.
                candidate = BackupNames.fitted(stem: stem, suffix: " (\(n))", ext: ext)
                n += 1
            }
            used.insert(BackupPathKey.fold(candidate))
            taken[dirKey] = used
            return candidate
        }

        mutating func add(record r: ArchiveFileRecord, under base: String, type: BackupSourceType, collectionIDs: [String], resolver: BackupSourceResolver) {
            guard let path = BackupSourceResolver.location(of: r) else {
                excluded.append(BackupExcludedSource(path: r.bestPath, reason: "missing"))
                return
            }
            let key = path + "\u{1}" + base
            guard placed.insert(key).inserted else { return }
            let url = URL(fileURLWithPath: path)
            var st = stat()
            guard lstat(path, &st) == 0 else { excluded.append(BackupExcludedSource(path: path, reason: "unreadable")); return }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK { excluded.append(BackupExcludedSource(path: path, reason: "symlink")); return }
            let name = allocate(BackupPathKey.sanitize(url.lastPathComponent), in: base)
            if kind == S_IFDIR {
                walkFolder(url, logical: base + "/" + name, root: url, type: type == .file ? .folderMember : type, recordID: r.id, collectionIDs: collectionIDs)
            } else if kind == S_IFREG {
                guard let fp = BackupFileIO.fingerprint(of: url) else { excluded.append(BackupExcludedSource(path: path, reason: "unreadable")); return }
                items.append(BackupSourceItem(sourceRecordID: r.id, sourceType: type, sourcePath: path, logicalPath: base + "/" + name,
                                              collectionIDs: collectionIDs, originalRelativePath: nil, fingerprint: fp))
            } else {
                excluded.append(BackupExcludedSource(path: path, reason: "special"))
            }
        }

        /// 실제 폴더를 재귀로(링크는 따라가지 않고 제외 사유로, 루트 밖으로 나가지 않음, 빈 폴더 기록).
        private mutating func walkFolder(_ dir: URL, logical: String, root: URL, type: BackupSourceType, recordID: String, collectionIDs: [String], depth: Int = 0) {
            guard depth < 256 else { excluded.append(BackupExcludedSource(path: dir.path, reason: "too-deep")); return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                excluded.append(BackupExcludedSource(path: dir.path, reason: "unreadable"))
                return
            }
            let visible = names.filter { !BackupLayout.isIgnored($0) }.sorted()
            if visible.isEmpty { emptyDirectories.append(logical); return }
            for raw in visible {
                let child = dir.appendingPathComponent(raw)
                var st = stat()
                guard lstat(child.path, &st) == 0 else { excluded.append(BackupExcludedSource(path: child.path, reason: "unreadable")); continue }
                let kind = st.st_mode & S_IFMT
                let name = allocate(BackupPathKey.sanitize(raw), in: logical)
                let rel = String(child.path.dropFirst(root.path.count + 1)).precomposedStringWithCanonicalMapping
                switch kind {
                case S_IFLNK: excluded.append(BackupExcludedSource(path: child.path, reason: "symlink"))
                case S_IFDIR: walkFolder(child, logical: logical + "/" + name, root: root, type: type, recordID: recordID, collectionIDs: collectionIDs, depth: depth + 1)
                case S_IFREG:
                    guard let fp = BackupFileIO.fingerprint(of: child) else { excluded.append(BackupExcludedSource(path: child.path, reason: "unreadable")); continue }
                    items.append(BackupSourceItem(sourceRecordID: recordID, sourceType: type, sourcePath: child.path, logicalPath: logical + "/" + name,
                                                  collectionIDs: collectionIDs, originalRelativePath: rel, fingerprint: fp))
                default: excluded.append(BackupExcludedSource(path: child.path, reason: "special"))
                }
            }
        }
    }
}
