import Foundation
// 마이그레이션 검증 도구 — 실제 엔진 기록 사본 + 실제 트레이 목록(메타데이터만)으로 scratch DB를 만들고 건수를 비교한다.
let args = CommandLine.arguments
let jsonURL = URL(fileURLWithPath: args[1]), trayRoot = URL(fileURLWithPath: args[2], isDirectory: true), dbURL = URL(fileURLWithPath: args[3])
let records = try BridgeJSON.decoder().decode([BridgeTransferRecord].self, from: Data(contentsOf: jsonURL))
func listing() -> [ArchiveInboxFile] {
    var files: [ArchiveInboxFile] = []
    let fm = FileManager.default
    for dir in (try? fm.contentsOfDirectory(at: trayRoot, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] {
        let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        let entries = isDir ? ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []) : [dir]
        for url in entries {
            let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .isDirectoryKey])
            files.append(ArchiveInboxFile(path: ArchivePaths.canonical(url), name: url.lastPathComponent, size: Int64(rv?.fileSize ?? 0),
                                          addedAt: rv?.creationDate ?? Date(), origin: BridgeStaging.origin(of: url), isDirectory: rv?.isDirectory ?? false))
        }
    }
    return files
}
for run in 1...2 {
    let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))   // 2회차 = 재시작(다시 열기)
    let files = listing()
    let sync = try store.syncInbox(files, root: ArchivePaths.directory(trayRoot))
    let canon = records.map { r -> BridgeTransferRecord in
        var c = r
        for i in c.files.indices { if let p = c.files[i].path { c.files[i].path = ArchivePaths.canonical(URL(fileURLWithPath: p)) } }
        return c
    }
    let imported = try store.importLegacyHistory(canon, localDevice: "Mac")
    let count = { (sql: String) in try store.db.perform { try $0.scalarInt(sql) } }
    print("run \(run): schema v\(try store.db.perform { $0.userVersion }) | legacy records \(records.count) (terminal \(records.filter { ArchiveStore.result(of: $0.state) != nil }.count)) imported \(imported.imported) skipped \(imported.skipped) marker \(try store.setting(ArchiveStore.legacyImportKey) ?? "-")")
    print("       tray listing \(files.count) | sync \(sync) | file_records \(try count("SELECT COUNT(*) FROM file_records")) inbox \(try store.inboxFiles().count)")
    print("       sessions \(try count("SELECT COUNT(*) FROM transfer_sessions")) items \(try count("SELECT COUNT(*) FROM transfer_items")) linked items \(try count("SELECT COUNT(*) FROM transfer_items WHERE file_id IS NOT NULL")) fts \(try count("SELECT COUNT(*) FROM history_fts"))")
    let big = try store.files(where: "size > 2000000000")
    print("       >2GB records: \(big.map { "\($0.metadata.ext) \($0.size) \($0.lifecycle.rawValue) source=\($0.source.rawValue) sha=\($0.sha256 == nil ? "nil" : "transfer")" })")
    print("       received records with transfer SHA: \(try count("SELECT COUNT(*) FROM file_records WHERE source = 'received' AND sha256 IS NOT NULL"))")
}
