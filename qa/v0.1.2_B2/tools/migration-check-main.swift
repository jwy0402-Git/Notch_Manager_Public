// v0.1.2_B2 실사용 DB 마이그레이션 점검 — 백업 사본만 연다. 트레이 파일은 메타데이터만 읽는다. 파일 이름은 출력하지 않는다.
import Foundation
let dbURL = URL(fileURLWithPath: CommandLine.arguments[1])
let root = CommandLine.arguments[2]
func version(_ url: URL) throws -> Int { try ArchiveDatabase(url: url).perform { $0.userVersion } }
let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
print("before user_version:", try version(dbURL))
let store = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
print("after  user_version:", try store.db.perform { $0.userVersion })
let backup = dbURL.deletingLastPathComponent().appendingPathComponent(dbURL.lastPathComponent + ".v1-backup")
print("pre-migration backup:", FileManager.default.fileExists(atPath: backup.path) ? "있음 (user_version \(try version(backup)))" : "없음")
let before = try store.files().filter { $0.inboxEnteredAt == nil }.count
let filled = try store.backfillInboxEntries(root: root) { path in
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
}
print("SQL 단계 후 비어 있던 레코드:", before, "· 앱 채우기:", filled)
let cal = Calendar.current
for r in try store.files(orderBy: "received_at ASC") {
    let entered = r.inboxEnteredAt
    let b1Days = cal.dateComponents([.day], from: r.receivedAt, to: Date()).day ?? 0
    let b2Days = entered.map { cal.dateComponents([.day], from: $0, to: Date()).day ?? 0 }
    print(String(format: "%-5@ %-11@ source=%-15@ entered=%@  B1기준(생성일)=%@ %d일→%@  B2기준 %@일→%@",
                 (r.metadata.ext.isEmpty ? "-" : r.metadata.ext) as NSString, r.lifecycle.rawValue as NSString,
                 (r.inboxEnteredSource?.rawValue ?? "nil") as NSString, entered.map(f.string) ?? "nil",
                 f.string(from: r.receivedAt), b1Days, ArchiveRetentionTier.of(ageDays: b1Days).label,
                 b2Days.map(String.init) ?? "-", b2Days.map { ArchiveRetentionTier.of(ageDays: $0).label } ?? "-"))
}
let s = try store.retentionSummary()
print("B2 보관 알림:", s.tier.label, "· 대상", s.pendingCount, "· visible", s.visible)
// 재실행(재시작) — 값이 바뀌지 않아야 한다
let again = try ArchiveStore(database: ArchiveDatabase(url: dbURL))
let refill = try again.backfillInboxEntries(root: root) { _ in Date() }
print("재실행: 추가 채움", refill, "· user_version", try again.db.perform { $0.userVersion })
