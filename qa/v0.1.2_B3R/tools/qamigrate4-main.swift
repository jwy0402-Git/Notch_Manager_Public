import CryptoKit
import Foundation

// v0.1.2_B3 수리 후보 — 실사용 DB "사본"으로 v3 → v4 마이그레이션과 물리 모음 채우기를 점검한다(실제 파일은 읽기만, 이동·삭제 없음).
//   qamigrate4 <사본 DB 경로> <보관 위치>
// 출력은 건수·해시만(파일 이름·모음 이름 없음).

let args = CommandLine.arguments
let dbURL = URL(fileURLWithPath: args[1])
let root = args[2]

func snapshot(_ store: ArchiveStore) throws -> String {
    let rows = try store.db.perform { try $0.query("SELECT id, COALESCE(current_path,'') AS p, lifecycle FROM file_records ORDER BY id") }
    var hasher = SHA256()
    for row in rows { hasher.update(data: Data("\(row.string("id") ?? "")|\(row.string("p") ?? "")|\(row.string("lifecycle") ?? "")\n".utf8)) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(16).description
}

func rawVersion(_ url: URL) throws -> Int {
    let db = try ArchiveDatabase(url: url)
    return try db.perform { $0.userVersion }
}

let before = try rawVersion(dbURL)
print("before user_version \(before)")
let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))     // 여기서 v4로 올라간다(v3-backup 생성)
let after = try store.db.perform { $0.userVersion }
let integrity = try store.db.perform { try $0.query("PRAGMA integrity_check") }.first?.string("integrity_check") ?? "?"
let backup = dbURL.deletingLastPathComponent().appendingPathComponent("\(dbURL.lastPathComponent).v\(before)-backup")
print("after user_version \(after) · integrity \(integrity) · v\(before)-backup \(FileManager.default.fileExists(atPath: backup.path))")
let snapBefore = try snapshot(store)
let linked = try store.linkLegacyArchiveFolders(root: root)
let assigned = try store.backfillPrimaryCollections(root: root)
let again = try store.backfillPrimaryCollections(root: root)
let snapAfter = try snapshot(store)
print("legacy link (again) \(linked) · primary assigned \(assigned) · second run \(again)")
print("path snapshot before \(snapBefore) · after \(snapAfter) · \(snapBefore == snapAfter ? "SAME" : "CHANGED")")
let counts = try store.db.perform { db in
    try ["file_records", "transfer_items", "archive_operations", "collections", "collection_members", "collection_exclusions", "archive_rules"]
        .map { "\($0) \(try db.scalarInt("SELECT COUNT(*) FROM \($0)"))" }
}
print(counts.joined(separator: " · "))
let primary = try store.primaryCollectionIDs()
for c in try store.collections().sorted(by: { $0.createdAt < $1.createdAt }) {
    let members = try store.members(of: c.id)
    let stored = members.filter { primary[$0.id] == c.id }
    let onDisk = stored.filter { FileManager.default.fileExists(atPath: $0.currentPath ?? "") }.count
    print("collection origin=\(c.origin.rawValue) folder=\(c.archiveFolder == nil ? "nil" : "set") members \(members.count) · stored(primary) \(stored.count) · stored on disk \(onDisk)")
}
let archived = try store.files(where: "lifecycle = 'ARCHIVED'")
print("archived \(archived.count) · with primary \(archived.filter { primary[$0.id] != nil }.count) · non-archived with primary \(primary.count - archived.filter { primary[$0.id] != nil }.count)")
print("active operations \(try store.hasActiveOperations())")
