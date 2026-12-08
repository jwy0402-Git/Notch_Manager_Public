// v0.1.2_B3 실사용 DB 마이그레이션 점검 — 백업 사본만 연다. 보관 파일은 존재 여부만 확인. 파일 이름은 출력하지 않는다.
import Foundation
let dbURL = URL(fileURLWithPath: CommandLine.arguments[1])
let root = CommandLine.arguments[2]
func version(_ url: URL) throws -> Int { try ArchiveDatabase(url: url).perform { $0.userVersion } }
print("before user_version:", try version(dbURL))
let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
print("after  user_version:", try store.db.perform { $0.userVersion })
let backup = dbURL.deletingLastPathComponent().appendingPathComponent(dbURL.lastPathComponent + ".v2-backup")
print("pre-migration backup:", FileManager.default.fileExists(atPath: backup.path) ? "있음 (user_version \(try version(backup)))" : "없음")
let counts = try store.db.perform { db in try ["file_records", "transfer_items", "archive_operations", "archive_rules"].map { "\($0) \(try db.scalarInt("SELECT COUNT(*) FROM \($0)"))" } }
print("보존:", counts.joined(separator: " · "))
print("이전 보관 연결:", try store.linkLegacyArchiveFolders(root: root), "개 모음")
for s in try store.collectionSummaries().sorted(by: { $0.collection.name < $1.collection.name }) {
    print(" -", s.collection.name, "· 파일", s.count, "· 보관됨", s.archivedCount, "· 출처", s.sources.map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ","), "· origin", s.collection.origin.rawValue)
}
print("재실행 연결:", try store.linkLegacyArchiveFolders(root: root), "· 파일 레코드 경로 변경 없음:",
      try store.files(where: "lifecycle = 'ARCHIVED'").allSatisfy { $0.currentPath == $0.archivePath })
// 가상의 모음(이전 보관 46장 전체)으로 계획만 — 이동 안 함
let archivedIDs = try store.files(where: "lifecycle = 'ARCHIVED'").map(\.id)
let probe = ArchiveCollection(id: "probe", name: "주말 소풍", note: nil, coverFileID: nil, archiveFolder: nil, dateSubfolders: false, origin: .user, createdAt: Date(), updatedAt: Date())
let members = try store.files(where: "lifecycle = 'ARCHIVED'")
for relocate in [false, true] {
    let plan = ArchiveCollectionPlanner.plan(collection: probe, members: members, root: root, options: .init(relocateArchived: relocate), otherFolders: [:],
                                             contentHash: { _ in nil })
    print("계획(재배치 \(relocate ? "켬" : "끔")): 대상 \(archivedIDs.count) · 이동 \(plan.moving.count) · 그대로 \(plan.keptCount) · 확인 필요 \(plan.reviewCount) · 폴더 \(plan.expectedFolders) · 막힘 \(plan.blockingIssue ?? "없음")")
}
