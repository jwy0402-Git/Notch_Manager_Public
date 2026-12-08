import Foundation

// MARK: - Smart Archive — 모음 Auto-Review 상태 · 완전 동일 중복 정리 (v0.1.2_B3 동일 빌드 수리 2차)
//
// Auto-Review는 사용자가 정한 최상위 모음을 다시 정하지 않는다. 모음 안에서 (1) 완전 동일 중복을 격리하고 (2) 유사 사진을 검토에 올리고
// (3) 세부 분류안을 제안한다. 보관 작업이 끝난 뒤 백그라운드로 돌며, 실패해도 이미 끝난 보관은 되돌리지 않는다.
// 자동 실행은 이 빌드 이후 완료된 보관 작업에만 — 기존 모음은 NOT_ANALYZED로 두고 사용자가 시작한다(대량 무승인 이동 방지).
//
// 완전 동일 = 전체 내용 SHA-256 일치(파일 크기로 후보를 좁힌 뒤 결정 시점에 다시 계산). 이름·촬영일이 같다는 이유로는 판단하지 않는다.
// 대표본 우선순위: ① 사용자 보존 고정 ② 보관 완료·위치 검증 ③ 이 모음 폴더(물리 모음)에 있음 ④ 소속·태그가 많음
//   ⑤ 먼저 수신함에 들어온 파일(재전송본보다 원본) ⑥ 이름에 충돌 접미사(" (1)", " 2")가 없는 파일 ⑦ 파일 ID 순(결정적).
// 내용이 같으므로 화질·용량으로 우열을 가리지 않는다. 다음은 자동 격리하지 않고 검토로 남긴다:
//   대표본/후보 경로 없음 · 해시 불일치(변경 감지) · 심볼릭 링크 · 진행 중인 다른 작업에 포함 · Finder 태그가 대표본과 다름 · 보존 고정.

nonisolated enum ArchiveReviewState: String, Sendable, CaseIterable {
    case notAnalyzed = "NOT_ANALYZED"
    case queued = "QUEUED"
    case analyzing = "ANALYZING"
    case suggestionsReady = "SUGGESTIONS_READY"
    case reviewed = "REVIEWED"
    case applied = "APPLIED"
    case failed = "FAILED"

    var label: String {
        switch self {
        case .notAnalyzed: return "분석 전"
        case .queued: return "분석 대기"
        case .analyzing: return "분석 중"
        case .suggestionsReady: return "제안 준비됨"
        case .reviewed: return "검토함"
        case .applied: return "적용함"
        case .failed: return "분석 실패"
        }
    }
}

/// Auto-Review 요약 — 화면에는 실제 계산 결과만 보인다.
nonisolated struct ArchiveReviewSummary: Codable, Equatable, Sendable {
    var analyzedFiles = 0
    var newFiles = 0
    var exactGroups = 0
    var exactQuarantined = 0
    var exactHeld = 0
    var exactBytes: Int64 = 0
    var similarGroups = 0
    var subgroupMethods = 0
    var notes: [String] = []
}

nonisolated struct ArchiveCollectionReview: Equatable, Sendable {
    var collectionID: String
    var state: ArchiveReviewState
    var trigger: String
    var algorithmVersion: Int
    var requestedAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var error: String?
    var summary: ArchiveReviewSummary?
}

nonisolated extension ArchiveStore {
    func collectionReview(_ collectionID: String) throws -> ArchiveCollectionReview? {
        try db.perform { try $0.query("SELECT * FROM collection_reviews WHERE collection_id = ?", [.text(collectionID)]) }.first.map { row in
            ArchiveCollectionReview(
                collectionID: row.string("collection_id") ?? collectionID,
                state: ArchiveReviewState(rawValue: row.string("state") ?? "") ?? .notAnalyzed, trigger: row.string("trigger") ?? "",
                algorithmVersion: Int(row.int("algorithm_version") ?? 0), requestedAt: row.date("requested_at") ?? Date(),
                startedAt: row.date("started_at"), finishedAt: row.date("finished_at"), error: row.string("error"),
                summary: row.string("summary_json").flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(ArchiveReviewSummary.self, from: $0) })
        }
    }

    func collectionReviews() throws -> [String: ArchiveCollectionReview] {
        var result: [String: ArchiveCollectionReview] = [:]
        for row in try db.perform({ try $0.query("SELECT collection_id FROM collection_reviews") }) {
            if let id = row.string("collection_id"), let review = try collectionReview(id) { result[id] = review }
        }
        return result
    }

    /// 상태를 적는다(없으면 만든다). 요약·오류는 넘긴 값으로 바꾼다.
    func setReviewState(_ collectionID: String, _ state: ArchiveReviewState, trigger: String? = nil, version: Int? = nil,
                        summary: ArchiveReviewSummary? = nil, error: String? = nil, now: Date = Date()) throws {
        let json = summary.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        try db.perform { db in
            try db.execute("""
                INSERT INTO collection_reviews (collection_id, state, trigger, algorithm_version, requested_at, started_at, finished_at, error, summary_json)
                VALUES (?,?,?,?,?,?,?,?,?)
                ON CONFLICT(collection_id) DO UPDATE SET state = excluded.state,
                    trigger = COALESCE(?, collection_reviews.trigger),
                    algorithm_version = COALESCE(?, collection_reviews.algorithm_version),
                    requested_at = CASE WHEN excluded.state = 'QUEUED' THEN excluded.requested_at ELSE collection_reviews.requested_at END,
                    started_at = CASE WHEN excluded.state = 'ANALYZING' THEN excluded.started_at ELSE collection_reviews.started_at END,
                    finished_at = CASE WHEN excluded.state IN ('SUGGESTIONS_READY','FAILED') THEN excluded.finished_at ELSE collection_reviews.finished_at END,
                    error = excluded.error,
                    summary_json = COALESCE(excluded.summary_json, collection_reviews.summary_json)
                """, [.text(collectionID), .text(state.rawValue), .text(trigger ?? "manual"), .int(Int64(version ?? 0)), ArchiveSQLValue(now),
                      ArchiveSQLValue(now), ArchiveSQLValue(now), ArchiveSQLValue(error), ArchiveSQLValue(json),
                      ArchiveSQLValue(trigger), ArchiveSQLValue(version.map(Int64.init))])
        }
    }

    /// 앱이 분석 중에 꺼졌으면 다시 대기열로(재개). 끝난 상태는 그대로.
    @discardableResult
    func requeueInterruptedReviews(now: Date = Date()) throws -> [String] {
        let ids = try db.perform { try $0.query("SELECT collection_id FROM collection_reviews WHERE state IN ('QUEUED','ANALYZING')") }.compactMap { $0.string("collection_id") }
        for id in ids { try setReviewState(id, .queued, now: now) }
        return ids
    }

    // MARK: 보존 고정

    func setKeepPinned(_ fileIDs: [String], _ pinned: Bool) throws {
        try db.transaction { db in
            for id in fileIDs { try db.execute("UPDATE file_records SET keep_pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .text(id)]) }
        }
    }

    func keepPinnedIDs() throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT id FROM file_records WHERE keep_pinned = 1") }.compactMap { $0.string("id") })
    }

    /// 진행 중(끝나지 않은) 작업에 포함된 파일.
    func activeOperationFileIDs() throws -> Set<String> {
        try Set(db.perform { try $0.query("SELECT file_id FROM archive_operations WHERE state NOT IN (\(ArchiveOperationState.terminalRaw))") }
            .compactMap { $0.string("file_id") })
    }

    /// 파일별 소속 수.
    func membershipCounts() throws -> [String: Int] {
        var result: [String: Int] = [:]
        for row in try db.perform({ try $0.query("SELECT file_id, COUNT(*) AS n FROM collection_members GROUP BY file_id") }) {
            if let id = row.string("file_id") { result[id] = Int(row.int("n") ?? 0) }
        }
        return result
    }
}

// MARK: - 완전 동일 중복

nonisolated struct ArchiveExactGroup: Equatable, Sendable, Identifiable {
    var id: String { sha256 }
    var sha256: String
    var representativeID: String
    var duplicateIDs: [String]
    var held: [ArchiveHeldDuplicate]
    var size: Int64
}

nonisolated struct ArchiveHeldDuplicate: Equatable, Sendable {
    var fileID: String
    var reason: String
}

nonisolated struct ArchiveExactPlan: Equatable, Sendable {
    var groups: [ArchiveExactGroup] = []
    /// 그룹에 들지 못하고 검토로 남은 파일(해시 불일치·경로 없음 등).
    var held: [ArchiveHeldDuplicate] = []
    var candidates = 0
    var hashed = 0

    var quarantineCount: Int { groups.reduce(0) { $0 + $1.duplicateIDs.count } }
    var heldCount: Int { held.count + groups.reduce(0) { $0 + $1.held.count } }
    var potentialSavings: Int64 { groups.reduce(0) { $0 + $1.size * Int64($1.duplicateIDs.count) } }
}

nonisolated struct ArchiveDuplicateContext {
    var collectionID: String
    var exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    var isSymlink: (String) -> Bool = { (try? FileManager.default.attributesOfItem(atPath: $0)[.type] as? FileAttributeType) == .typeSymbolicLink }
    var hash: (String) throws -> String = { try ArchiveHashing.sha256(of: URL(fileURLWithPath: $0)) }
    /// 지금 디스크의 크기(DB 기록이 아니라) — 후보 묶기에 쓴다.
    var fileSize: (String) -> Int64? = { (try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber)?.int64Value }
    var finderTags: (String) -> Set<String> = { Set((try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []) }
    var pinned: Set<String> = []
    var primaryByFile: [String: String] = [:]
    var activeFileIDs: Set<String> = []
    var membershipCounts: [String: Int] = [:]
    var cancelled: () -> Bool = { false }
}

nonisolated enum ArchiveDuplicateDetector {
    /// 모음 소속 파일에서 완전 동일 그룹과 대표본·격리 후보를 정한다. 파일은 옮기지 않는다(계획만).
    static func exactPlan(members: [ArchiveFileRecord], context: ArchiveDuplicateContext) -> ArchiveExactPlan {
        var plan = ArchiveExactPlan()
        var sizes: [String: Int64] = [:]
        let usable = members.filter { r in
            guard r.lifecycle == .archived, !r.isDirectory, let path = r.currentPath, context.exists(path),
                  let size = context.fileSize(path), size > 0 else { return false }
            sizes[r.id] = size
            return true
        }
        plan.candidates = usable.count
        for sameSize in Dictionary(grouping: usable, by: { sizes[$0.id] ?? 0 }).values where sameSize.count > 1 {
            if context.cancelled() { break }
            var byHash: [String: [ArchiveFileRecord]] = [:]
            for record in sameSize {
                guard let path = record.currentPath else { continue }
                if context.isSymlink(path) { plan.held.append(.init(fileID: record.id, reason: "심볼릭 링크")); continue }
                guard let current = try? context.hash(path) else { plan.held.append(.init(fileID: record.id, reason: "해시를 계산하지 못함(접근 권한·읽기 오류)")); continue }
                plan.hashed += 1
                if let stored = record.sha256, stored != current {
                    plan.held.append(.init(fileID: record.id, reason: "저장된 해시와 현재 내용이 다름(변경 감지)"))
                    continue
                }
                byHash[current, default: []].append(record)
            }
            for (sha, group) in byHash where group.count > 1 {
                var made = makeGroup(sha: sha, records: group, context: context)
                made.size = sizes[made.representativeID] ?? made.size
                plan.groups.append(made)
            }
        }
        plan.groups.sort { $0.representativeID < $1.representativeID }
        return plan
    }

    static func makeGroup(sha: String, records: [ArchiveFileRecord], context: ArchiveDuplicateContext) -> ArchiveExactGroup {
        let ranked = records.sorted { a, b in
            let ra = rank(a, context), rb = rank(b, context)
            return ra != rb ? rb.lexicographicallyPrecedes(ra) : a.id < b.id
        }
        let representative = ranked[0]
        let repTags = representative.currentPath.map(context.finderTags) ?? []
        var duplicates: [String] = []
        var held: [ArchiveHeldDuplicate] = []
        for record in ranked.dropFirst() {
            if context.pinned.contains(record.id) { held.append(.init(fileID: record.id, reason: "보존 고정")); continue }
            if context.activeFileIDs.contains(record.id) || context.activeFileIDs.contains(representative.id) {
                held.append(.init(fileID: record.id, reason: "진행 중인 다른 작업에 포함")); continue
            }
            let tags = record.currentPath.map(context.finderTags) ?? []
            if !tags.isSubset(of: repTags) { held.append(.init(fileID: record.id, reason: "Finder 태그가 대표본과 다름(\(tags.subtracting(repTags).sorted().joined(separator: ", ")))")); continue }
            duplicates.append(record.id)
        }
        return ArchiveExactGroup(sha256: sha, representativeID: representative.id, duplicateIDs: duplicates, held: held, size: representative.size)
    }

    /// 대표본 점수(높을수록 우선) — 문서화된 우선순위 그대로.
    static func rank(_ r: ArchiveFileRecord, _ c: ArchiveDuplicateContext) -> [Int] {
        [c.pinned.contains(r.id) ? 1 : 0,
         (r.lifecycle == .archived && r.locationStatus == .verified) ? 1 : 0,
         c.primaryByFile[r.id] == c.collectionID ? 1 : 0,
         (c.membershipCounts[r.id] ?? 0) + r.tags.count,
         -Int((r.inboxEnteredAt ?? r.receivedAt).timeIntervalSince1970),
         hasCollisionSuffix(((r.currentPath ?? r.fileName) as NSString).lastPathComponent) ? 0 : 1]
    }

    /// 같은 이름이 있어 붙은 접미사 — "이름 (1).jpg"(트레이·계획) 또는 "이름 2.jpg"(이동기).
    static func hasCollisionSuffix(_ fileName: String) -> Bool {
        let base = (fileName as NSString).deletingPathExtension
        return base.range(of: #" \(\d+\)$| \d{1,3}$"#, options: .regularExpression) != nil
    }

}

// MARK: - 격리 실행

nonisolated struct ArchiveQuarantineRunResult: Equatable, Sendable {
    var batchID: String
    var quarantined: [String] = []
    var failed: [ArchiveHeldDuplicate] = []
}

nonisolated enum ArchiveDuplicateExecutor {
    /// 계획의 격리 후보를 보관함으로 옮긴다. 중복본의 소속(다른 모음 포함)은 대표본으로 옮기고(가상 소속), 중복본은 소속·물리 모음에서 뺀다.
    /// 그룹마다: 대표본을 다시 확인(존재·해시) → 중복본 격리 → 성공한 만큼 대표본 소속 보강(reassign). 한 묶음(batch)이라 함께 복원된다.
    static func quarantine(groups: [ArchiveExactGroup], reason: String, collectionID: String, root: String, store: ArchiveStore, mover: ArchiveMover,
                           verifyRepresentative: (ArchiveFileRecord, String) -> Bool, batchID: String = UUID().uuidString) -> ArchiveQuarantineRunResult {
        var result = ArchiveQuarantineRunResult(batchID: batchID)
        for group in groups where !group.duplicateIDs.isEmpty {
            guard let rep = try? store.file(id: group.representativeID), rep.lifecycle == .archived, verifyRepresentative(rep, group.sha256) else {
                result.failed += group.duplicateIDs.map { .init(fileID: $0, reason: "대표본을 다시 확인하지 못해 격리하지 않음") }
                continue
            }
            let repMembers = Set(((try? store.collectionIDs(ofFile: rep.id)) ?? []))
            var items: [(fileID: String, info: ArchiveQuarantineInfo, change: ArchiveAssignmentChange?)] = []
            var carried: [String: String] = [:]   // collection → source(대표본에 없던 소속)
            for id in group.duplicateIDs {
                let collections = (try? store.collectionIDs(ofFile: id)) ?? []
                guard let before = try? store.assignmentSnapshot(fileID: id, collectionIDs: collections) else { continue }
                var after = before
                after.memberships = before.memberships.map { ArchiveMembershipState(collectionID: $0.collectionID, source: nil, excluded: false) }
                after.primaryCollectionID = nil
                for m in before.memberships where !repMembers.contains(m.collectionID) { carried[m.collectionID] = m.source ?? ArchiveMembershipSource.user.rawValue }
                items.append((id, ArchiveQuarantineInfo(representativeID: rep.id, collectionID: collectionID, reason: reason),
                              ArchiveAssignmentChange(before: before, after: after)))
            }
            let outcomes = mover.quarantine(items, root: root, batchID: batchID)
            for outcome in outcomes {
                if let error = outcome.error { result.failed.append(.init(fileID: outcome.fileID, reason: error.description)) } else { result.quarantined.append(outcome.fileID) }
            }
            if outcomes.contains(where: { $0.error == nil }), !carried.isEmpty,
               let before = try? store.assignmentSnapshot(fileID: rep.id, collectionIDs: Array(carried.keys).sorted()) {
                var after = before
                after.memberships = before.memberships.map { ArchiveMembershipState(collectionID: $0.collectionID, source: carried[$0.collectionID], excluded: false) }
                _ = mover.reassign([(rep.id, ArchiveAssignmentChange(before: before, after: after))], batchID: batchID)
            }
        }
        return result
    }
}

nonisolated extension ArchiveStore {
    /// 파일이 속한 모음 ID(소속만, 제외 제외).
    func collectionIDs(ofFile fileID: String) throws -> [String] {
        try db.perform { try $0.query("SELECT collection_id FROM collection_members WHERE file_id = ? ORDER BY collection_id", [.text(fileID)]) }
            .compactMap { $0.string("collection_id") }
    }
}
