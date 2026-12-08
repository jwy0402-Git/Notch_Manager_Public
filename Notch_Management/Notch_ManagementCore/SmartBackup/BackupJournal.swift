import Foundation

// MARK: - 작업 저널(매체의 `BackupJournal/<작업 id>.jsonl`, 줄 단위 추가)
//
// 확정 의도(intent) → 이름 바꾸기 → 확정(committed) 순서로 적는다. 앱 종료·매체 분리 뒤 복구(`BackupRecovery`)가
// 끝나지 않은 저널을 읽어, 확정된 파일만 세대·매니페스트에 넣고 남은 임시 파일을 지운다.

nonisolated struct BackupJournalLine: Codable, Hashable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable {
        case begin, reuse, commitIntent, committed, displaceIntent, displaced, itemFailed, finish
    }
    var kind: Kind
    var at: Date
    // begin
    var sessionID: String?
    var generationSequence: Int?
    var profileID: String?
    var profileRevision: Int?
    var profileName: String?
    var collections: [BackupCollectionNode]?
    var emptyDirectories: [String]?
    // 파일
    var entry: BackupGenerationEntry?
    var object: BackupObject?
    var tempPath: String?
    var targetPath: String?
    var displacedObjectID: String?
    var displacedFrom: String?
    var displacedTo: String?
    var reason: String?
    // finish
    var state: BackupJobState?
}

nonisolated final class BackupJournal: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()

    static func folder(_ root: URL) -> URL { root.appendingPathComponent(BackupLayout.journalFolder, isDirectory: true) }

    init(root: URL, sessionID: String) throws {
        let dir = Self.folder(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("\(sessionID).jsonl")
    }

    init(url: URL) { self.url = url }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    /// 한 줄 추가. `durable`이면 매체까지 동기화(확정 의도·확정·밀어내기 줄).
    func append(_ line: BackupJournalLine, durable: Bool = true) throws {
        lock.lock(); defer { lock.unlock() }
        var data = try Self.encoder.encode(line)
        data.append(0x0A)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { throw BackupError.io("저널을 쓸 수 없습니다(errno \(errno))") }
        defer { close(fd) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else { throw BackupError.io("저널 쓰기 실패(errno \(errno))") }
        if durable { try BackupFileIO.sync(fd) }
    }

    /// 읽을 수 있는 줄만(마지막 줄이 쓰다 끊겼으면 버린다).
    static func read(_ url: URL) -> [BackupJournalLine] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return text.split(separator: "\n").compactMap { try? decoder.decode(BackupJournalLine.self, from: Data($0.utf8)) }
    }

    /// 끝나지 않은(finish 줄이 없는) 저널.
    static func pending(root: URL) -> [URL] {
        let dir = folder(root)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jsonl" && !read($0).contains { $0.kind == .finish } }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
