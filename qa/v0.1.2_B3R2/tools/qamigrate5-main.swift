import CryptoKit
import Foundation

// v0.1.2_B3 수리 2차 — 실사용 DB "사본"으로 v4 → v5 마이그레이션 점검 + 모음별 완전 동일 중복 "계획만"(실제 파일은 읽기만, 이동·격리·삭제 없음).
//   qamigrate5 <사본 DB 경로> <보관 위치>
// 출력은 건수·해시만(파일 이름·모음 이름 없음 — 모음은 순번으로).

let args = CommandLine.arguments
let dbURL = URL(fileURLWithPath: args[1])
let root = args[2]

func snapshot(_ store: ArchiveStore) throws -> String {
    let rows = try store.db.perform { try $0.query("SELECT id, COALESCE(current_path,'') AS p, lifecycle, COALESCE(primary_collection_id,'') AS c FROM file_records ORDER BY id") }
    var hasher = SHA256()
    for row in rows { hasher.update(data: Data("\(row.string("id") ?? "")|\(row.string("p") ?? "")|\(row.string("lifecycle") ?? "")|\(row.string("c") ?? "")\n".utf8)) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(16).description
}
func counts(_ db: ArchiveDatabase) throws -> String {
    let lifecycles = try db.perform { try $0.query("SELECT lifecycle, COUNT(*) AS n FROM file_records GROUP BY lifecycle ORDER BY lifecycle") }
        .map { "\($0.string("lifecycle") ?? "")=\($0.int("n") ?? 0)" }.joined(separator: " ")
    let members = try db.perform { try $0.scalarInt("SELECT COUNT(*) FROM collection_members") }
    let collections = try db.perform { try $0.scalarInt("SELECT COUNT(*) FROM collections") }
    let ops = try db.perform { try $0.scalarInt("SELECT COUNT(*) FROM archive_operations") }
    return "\(lifecycles) · collections \(collections) · members \(members) · ops \(ops)"
}

let raw = try ArchiveDatabase(url: dbURL)
let before = try raw.perform { $0.userVersion }
let beforeCounts = try counts(raw)
print("before user_version \(before) · \(beforeCounts)")
let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))     // 여기서 v5로 올라간다(v4-backup 생성)
let after = try store.db.perform { $0.userVersion }
let integrity = try store.db.perform { try $0.query("PRAGMA integrity_check") }.first?.string("integrity_check") ?? "?"
let backup = dbURL.deletingLastPathComponent().appendingPathComponent("\(dbURL.lastPathComponent).v\(before)-backup")
let afterCounts = try counts(store.db)
print("after user_version \(after) · integrity \(integrity) · v\(before)-backup \(FileManager.default.fileExists(atPath: backup.path))")
print("after \(afterCounts) · counts unchanged \(beforeCounts == afterCounts)")
print("record snapshot \(try snapshot(store))")
print("hidden \(try store.hiddenInboxPaths().count) · pinned \(try store.keepPinnedIDs().count) · reviews \(try store.collectionReviews().count) · quarantine \(try store.quarantineEntries(states: [.pending, .quarantined, .restored, .deleted]).count)")
// 다시 열어도 같은 결과(멱등)
let again = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
print("reopen user_version \(try again.db.perform { $0.userVersion }) · snapshot \(try snapshot(again))")
// 파일 없는 소속 · 완전 동일 계획(읽기만)
let start = Date()
for (index, c) in try store.collections().sorted(by: { $0.createdAt < $1.createdAt }).enumerated() {
    let members = try store.members(of: c.id)
    let missing = try store.missingMembers(of: c.id)
    let context = ArchiveDuplicateContext(collectionID: c.id, pinned: [], primaryByFile: try store.primaryCollectionIDs(),
                                          activeFileIDs: try store.activeOperationFileIDs(), membershipCounts: try store.membershipCounts())
    let plan = ArchiveDuplicateDetector.exactPlan(members: members, context: context)
    print("collection#\(index + 1) members \(members.count) · missing \(missing.count) (twin in collection \(missing.filter(\.twinInCollection).count)) · candidates \(plan.candidates) · hashed \(plan.hashed) · exact groups \(plan.groups.count) · would quarantine \(plan.quarantineCount) · held \(plan.heldCount) · potential \(plan.potentialSavings) B")
}
print(String(format: "plan time %.1fs", Date().timeIntervalSince(start)))
