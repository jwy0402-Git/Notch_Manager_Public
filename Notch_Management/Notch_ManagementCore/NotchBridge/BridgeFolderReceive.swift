import Foundation

// MARK: - 폴더 받기 — 임시 트리 · 한 번에 반영 (v0.1.3 Build 4, 계약 §4)
//
// 확인된 파일은 `<받는 폴더>/.notchbridge-incoming-<이 Mac이 만든 세션 ID>/<루트>/…`로 옮긴다(보낸 쪽의 batchId는
// 경로에 쓰지 않는다 — 계약 보안 수정). 모든 폴더 파일이 확인되면 루트마다 받는 폴더 안의 겹치지 않는 이름
// (`Root`, `Root (1)`… 대소문자 무시)으로 rename(RENAME_EXCL)해 한 번에 나타나게 한다. 실패·취소·시간 초과면 임시 트리를
// 지우고 최종 폴더를 만들지 않는다(이미 옮긴 루트도 되돌린다). 임시 트리는 숨김 이름이라 File Tray 스캔에 보이지 않는다.
// Mac의 "받는 폴더"는 낱개 수신 파일과 같은 File Tray 날짜 폴더다 — 트레이 루트 바로 아래 폴더는 날짜 폴더로 읽히기 때문이다.

nonisolated final class BridgeFolderReceiver: @unchecked Sendable {
    static let tempPrefix = ".notchbridge-incoming-"

    let plan: BridgeFolderPlan
    let receivingDirectory: URL
    let tempRoot: URL
    private let lock = NSLock()
    private var remaining: Set<String>
    private var finished = false

    init(plan: BridgeFolderPlan, receivingDirectory: URL, sessionID: String) {
        self.plan = plan
        self.receivingDirectory = receivingDirectory
        let safe = sessionID.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(String.init).joined()
        tempRoot = receivingDirectory.appendingPathComponent(Self.tempPrefix + (safe.isEmpty ? UUID().uuidString : safe), isDirectory: true)
        remaining = Set(plan.files.keys)
    }

    /// 임시 트리와 루트·빈 폴더를 만든다(수락 직후).
    func prepare() throws {
        let fm = FileManager.default
        try? fm.removeItem(at: tempRoot)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        for root in plan.roots { try fm.createDirectory(at: url(for: root), withIntermediateDirectories: true) }
        for directory in plan.directories { try fm.createDirectory(at: url(for: directory), withIntermediateDirectories: true) }
    }

    func contains(_ fileID: String) -> Bool { plan.files[fileID] != nil }

    /// 검증된 파일을 임시 트리 안의 자기 자리로 옮긴다. 이 파일로 폴더 파일이 모두 모였으면 true(→ commit).
    func place(_ writer: BridgeIncomingWriter, fileID: String, staging: BridgeStaging, sourceAlias: String) throws -> Bool {
        guard let relative = plan.files[fileID] else { throw BridgeError(.protocolIncompatible, detail: "not a folder file") }
        let target = url(for: relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try staging.place(writer, at: target, sourceAlias: sourceAlias)
        lock.lock(); defer { lock.unlock() }
        remaining.remove(fileID)
        return remaining.isEmpty && !finished
    }

    /// 루트마다 최종 이름으로 rename. 하나라도 실패하면 이미 옮긴 루트를 지우고 임시 트리도 지운 뒤 던진다.
    func commit(sourceAlias: String) throws -> [(root: String, url: URL)] {
        lock.lock()
        guard !finished, remaining.isEmpty else { lock.unlock(); throw BridgeError(.transferInterrupted, detail: "folder incomplete") }
        finished = true
        lock.unlock()
        var committed: [(root: String, url: URL)] = []
        do {
            for root in plan.roots {
                let source = url(for: root)
                setxattr(source.path, BridgeStaging.originAttribute, sourceAlias, sourceAlias.utf8.count, 0, 0)
                committed.append((root, try Self.renameExclusive(source, toUniqueNameIn: receivingDirectory, name: root)))
            }
        } catch {
            committed.forEach { try? FileManager.default.removeItem(at: $0.url) }
            try? FileManager.default.removeItem(at: tempRoot)
            throw error
        }
        try? FileManager.default.removeItem(at: tempRoot)
        return committed
    }

    /// 끝나지 않은 폴더를 버린다(실패·취소·시간 초과·세션 종료). 이미 반영했으면 아무것도 하지 않는다.
    func discard() {
        lock.lock()
        let shouldRemove = !finished
        finished = true
        lock.unlock()
        if shouldRemove { try? FileManager.default.removeItem(at: tempRoot) }
    }

    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finished }

    private func url(for relative: String) -> URL {
        BridgeFolderPath.components(relative).reduce(tempRoot) { $0.appendingPathComponent($1) }
    }

    /// 겹치지 않는 이름(대소문자·NFC 무시)으로 옮긴다 — 그사이에 같은 이름이 생기면(EEXIST) 다음 번호로 다시.
    static func renameExclusive(_ source: URL, toUniqueNameIn directory: URL, name: String) throws -> URL {
        for _ in 0..<8 {
            let target = directory.appendingPathComponent(uniqueName(name, in: directory), isDirectory: true)
            if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            guard code == EEXIST || code == ENOTEMPTY else {
                throw BridgeError(.storageInsufficient, detail: "rename failed errno \(code)")
            }
        }
        throw BridgeError(.storageInsufficient, detail: "no free folder name")
    }

    /// `Root`, `Root (1)`, `Root (2)`… — 폴더는 확장자를 나누지 않는다(`Project.v2 (1)`).
    static func uniqueName(_ name: String, in directory: URL) -> String {
        let existing = Set(((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .map { BridgeFolderPath.nfc($0).lowercased() })
        func free(_ candidate: String) -> Bool {
            !existing.contains(BridgeFolderPath.nfc(candidate).lowercased())
                && !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path)
        }
        if free(name) { return name }
        var index = 1
        while !free("\(name) (\(index))") { index += 1 }
        return "\(name) (\(index))"
    }

    /// 앱이 받는 중에 끝나 남은 임시 트리를 지운다(자기 접두사만) — 받는 폴더(트레이 루트와 그 아래 날짜 폴더).
    static func cleanupLeftovers(in destinationRoot: URL) {
        let fm = FileManager.default
        func subdirectories(of url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && !$0.lastPathComponent.hasPrefix(tempPrefix) }
        }
        // 임시 트리는 받는 날짜 폴더 안에 생긴다: 이전 빌드 `<루트>/<날짜>/`, B6부터 `<루트>/받은 파일/<날짜>/`.
        var directories = [destinationRoot] + subdirectories(of: destinationRoot)
        directories += subdirectories(of: TrayLayout.receivedRoot(root: destinationRoot))
        for directory in directories {
            for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(tempPrefix) {
                try? fm.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}
