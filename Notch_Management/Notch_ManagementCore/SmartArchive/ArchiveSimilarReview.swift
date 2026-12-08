import Foundation

// MARK: - Smart Archive — 유사 사진 연속 검토 모델 (v0.1.2 Build 4, 스키마 v6)
//
// 사진마다 선택은 정확히 하나: 보존(keep) · 격리 대상(quarantine) · 미결정(undecided). 추천 보존본은 선택과 분리된 정보다
// (처음에는 추천본만 "보존"으로 제안, 나머지는 미결정 — 추천이 보존을 강제하지 않는다). 여러 장을 보존할 수 있다.
// 그룹 상태: 미검토 · 검토 완료(reviewed) · 건너뜀(skipped). 검토 확정은 상태만 기록한다 — 파일은 옮기지 않는다.
//   확정 규칙: 미결정은 "보존"으로 바꿔 기록하고(확정 뒤 모든 사진은 보존 또는 격리 대상), 보존이 최소 1장이어야 한다.
//   건너뜀은 아무것도 바꾸지 않고 파일도 옮기지 않는다. 재검토는 상태만 지우고 선택은 그대로 복원한다.
// 실제 격리는 "선택한 격리 대상 일괄 적용"(사용자 승인) 때만 — 그룹마다 존재하는 보존본을 대표본으로 다시 확인한 뒤 기존 격리 엔진(저널)으로.
// 선택은 (모음, 파일) 단위라 재분석으로 그룹 구성이 바뀌어도 남는다. 그룹 상태는 그룹 키(구성 해시) 단위 — 구성이 바뀐 그룹은 다시 확정한다.
// 예전 화면의 결정(review_decisions: keepAll/skip/quarantine)은 그룹 키가 같을 때 이어받는다(keepAll → 검토 완료·모두 보존 등).

nonisolated enum ArchiveReviewSelection: String, Sendable, CaseIterable {
    case keep, quarantine, undecided

    var label: String {
        switch self {
        case .keep: return "보존"
        case .quarantine: return "격리 대상"
        case .undecided: return "미결정"
        }
    }
}

nonisolated enum ArchiveGroupReviewStatus: String, Sendable {
    case unreviewed, reviewed, skipped
}

/// 사진의 실제 파일 상태(선택과 별개) — 격리 예정(선택만)과 격리 완료를 구분해 보인다.
nonisolated enum ArchiveReviewFileStatus: Equatable, Sendable {
    case archived, quarantined, restored, deleted, missing, failed(String)

    var label: String? {
        switch self {
        case .archived: return nil
        case .quarantined: return "격리됨"
        case .restored: return "복원됨"
        case .deleted: return "삭제됨"
        case .missing: return "파일 없음"
        case .failed: return "격리 실패"
        }
    }

    /// 모음에 실제로 있는 사진(보관·복원됨·격리 실패) — 선택·집계·확정·격리 계획이 모두 같은 기준을 쓴다.
    var isPresent: Bool {
        switch self {
        case .archived, .restored, .failed: return true
        case .quarantined, .deleted, .missing: return false
        }
    }
}

nonisolated struct ArchiveReviewFile: Equatable, Sendable, Identifiable {
    var id: String { fileID }
    var fileID: String
    var fileName: String
    var path: String?
    var size: Int64
    var captureDate: Date?
    var width: Int?
    var height: Int?
    var selection: ArchiveReviewSelection
    var status: ArchiveReviewFileStatus
}

nonisolated struct ArchiveReviewGroup: Equatable, Sendable, Identifiable {
    var id: String { key }
    var key: String
    var ordinal: Int
    var kind: ArchiveSimilarKind
    var recommendedID: String?
    var reasons: [String]
    var files: [ArchiveReviewFile]
    var status: ArchiveGroupReviewStatus

    var keepCount: Int { files.filter { $0.selection == .keep && $0.status.isPresent }.count }
    var plannedCount: Int { files.filter { $0.selection == .quarantine && $0.status.isPresent }.count }
    var undecidedCount: Int { files.filter { $0.selection == .undecided && $0.status.isPresent }.count }
    var quarantinedCount: Int { files.filter { $0.status == .quarantined }.count }
    var firstCapture: Date? { files.compactMap(\.captureDate).min() }
}

nonisolated struct ArchiveReviewProgress: Equatable, Sendable {
    var total = 0
    var reviewed = 0
    var skipped = 0
    var planned = 0
    var quarantined = 0
    var unreviewed: Int { total - reviewed - skipped }
}

nonisolated enum ArchiveReviewError: Error, Equatable, CustomStringConvertible {
    case groupNotFound
    case noKeeper
    case lastKeeper

    var description: String {
        switch self {
        case .groupNotFound: return "검토할 그룹을 찾을 수 없습니다(다시 분석되었을 수 있음)"
        case .noKeeper: return "최소 1장은 보존해야 합니다 — 보존할 사진을 고르세요"
        case .lastKeeper: return "그룹의 마지막 보존 사진입니다 — 다른 사진을 먼저 보존으로 고르세요"
        }
    }
}

/// 일괄 격리 계획 — 그룹마다 대표본(존재하는 보존본)과 격리할 사진.
nonisolated struct ArchiveSimilarApplyPlan: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var groupKey: String
        var keeperID: String
        var fileIDs: [String]
    }
    var items: [Item] = []
    var skipped: [(groupKey: String, reason: String)] = []
    var fileCount: Int { items.reduce(0) { $0 + $1.fileIDs.count } }
    var bytes: Int64 = 0

    static func == (a: ArchiveSimilarApplyPlan, b: ArchiveSimilarApplyPlan) -> Bool {
        a.items == b.items && a.skipped.map(\.groupKey) == b.skipped.map(\.groupKey) && a.bytes == b.bytes
    }
}

nonisolated extension ArchiveStore {
    // MARK: 그룹 목록(분석 시점)

    /// 분석한 그룹 목록을 저장한다(이 모음의 이전 목록을 바꾼다). 선택·상태는 건드리지 않는다.
    func saveSimilarGroups(_ groups: [ArchiveSimilarGroup], collectionID: String, firstCapture: [String: Date] = [:], now: Date = Date()) throws {
        try db.transaction { db in
            try db.execute("DELETE FROM similar_groups WHERE collection_id = ?", [.text(collectionID)])
            for (index, g) in groups.enumerated() {
                let files = String(data: try JSONEncoder().encode(g.fileIDs), encoding: .utf8) ?? "[]"
                let reasons = String(data: try JSONEncoder().encode(g.reasons), encoding: .utf8) ?? "[]"
                try db.execute("""
                    INSERT INTO similar_groups (collection_id, group_key, ordinal, kind, file_ids, recommended_id, reasons, first_capture, analyzed_at)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """, [.text(collectionID), .text(g.key), .int(Int64(index)), .text(g.kind.rawValue), .text(files), .text(g.recommendedKeeperID),
                          .text(reasons), ArchiveSQLValue(firstCapture[g.key]), ArchiveSQLValue(now)])
            }
        }
    }

    func similarGroupSnapshot(collectionID: String) throws -> [ArchiveSimilarGroup] {
        try db.perform { try $0.query("SELECT * FROM similar_groups WHERE collection_id = ? ORDER BY ordinal", [.text(collectionID)]) }.map { row in
            let files = (row.string("file_ids")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            let reasons = (row.string("reasons")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            return ArchiveSimilarGroup(key: row.string("group_key") ?? "", kind: ArchiveSimilarKind(rawValue: row.string("kind") ?? "") ?? .similarScene,
                                       fileIDs: files, recommendedKeeperID: row.string("recommended_id") ?? files.first ?? "", reasons: reasons)
        }
    }

    // MARK: 선택

    func similarSelections(collectionID: String) throws -> [String: (selection: ArchiveReviewSelection, error: String?)] {
        var result: [String: (ArchiveReviewSelection, String?)] = [:]
        for row in try db.perform({ try $0.query("SELECT file_id, selection, apply_error FROM similar_selections WHERE collection_id = ?", [.text(collectionID)]) }) {
            if let id = row.string("file_id") { result[id] = (ArchiveReviewSelection(rawValue: row.string("selection") ?? "") ?? .undecided, row.string("apply_error")) }
        }
        return result
    }

    func setSimilarSelection(collectionID: String, fileIDs: [String], _ selection: ArchiveReviewSelection, now: Date = Date()) throws {
        try db.transaction { db in
            for id in fileIDs {
                try db.execute("""
                    INSERT INTO similar_selections (collection_id, file_id, selection, apply_error, updated_at) VALUES (?,?,?,NULL,?)
                    ON CONFLICT(collection_id, file_id) DO UPDATE SET selection = excluded.selection, apply_error = NULL, updated_at = excluded.updated_at
                    """, [.text(collectionID), .text(id), .text(selection.rawValue), ArchiveSQLValue(now)])
            }
        }
    }

    func setSimilarApplyError(collectionID: String, fileID: String, _ error: String?, now: Date = Date()) throws {
        try db.perform { try $0.execute("UPDATE similar_selections SET apply_error = ?, updated_at = ? WHERE collection_id = ? AND file_id = ?",
                                        [ArchiveSQLValue(error), ArchiveSQLValue(now), .text(collectionID), .text(fileID)]) }
    }

    // MARK: 검토 화면 상태

    /// 화면용 그룹 목록 — 저장된 선택이 없으면 추천본만 "보존", 나머지는 "미결정". 예전 결정은 같은 그룹 키면 이어받는다.
    func similarReview(collectionID: String, keys: Set<String>? = nil) throws -> [ArchiveReviewGroup] {
        // 순번은 전체 목록 기준(일부 그룹만 다시 읽어도 "그룹 N"이 바뀌지 않게)
        let all = try similarGroupSnapshot(collectionID: collectionID)
        let ordinals = Dictionary(all.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        let snapshot = all.filter { keys?.contains($0.key) ?? true }
        guard !snapshot.isEmpty else { return [] }
        var selections = try similarSelections(collectionID: collectionID)
        let decisions = try db.perform { try $0.query("SELECT group_key, decision, keeper_id FROM review_decisions WHERE collection_id = ?", [.text(collectionID)]) }
        var status: [String: ArchiveGroupReviewStatus] = [:]
        var legacy: [String: (decision: String, keeper: String?)] = [:]
        for row in decisions {
            guard let key = row.string("group_key"), let d = row.string("decision") else { continue }
            switch d {
            case "reviewed", "keepAll", "quarantine": status[key] = .reviewed
            case "skipped", "skip": status[key] = .skipped
            default: break
            }
            if ["keepAll", "quarantine", "skip"].contains(d) { legacy[key] = (d, row.string("keeper_id")) }
        }
        let ids = Array(Set(snapshot.flatMap(\.fileIDs)))
        var records: [String: ArchiveFileRecord] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
            let marks = chunk.map { _ in "?" }.joined(separator: ",")
            for r in try files(where: "id IN (\(marks))", chunk.map { .text($0) }) { records[r.id] = r }
        }
        let quarantine = Dictionary(try quarantineEntries(states: [.quarantined, .restored, .deleted], collectionID: collectionID).map { ($0.fileID, $0.state) },
                                    uniquingKeysWith: { a, _ in a })
        // 예전 결정 이어받기(선택이 아직 없을 때만): keepAll → 모두 보존, quarantine → 보존본 외 격리 대상(이미 격리된 파일은 상태로 보임)
        var adopted: [String: ArchiveReviewSelection] = [:]
        for g in snapshot {
            guard let old = legacy[g.key] else { continue }
            for id in g.fileIDs where selections[id] == nil {
                switch old.decision {
                case "keepAll": adopted[id] = .keep
                case "quarantine": adopted[id] = id == (old.keeper ?? g.recommendedKeeperID) ? .keep : .quarantine
                default: break
                }
            }
        }
        if !adopted.isEmpty {
            for (selection, group) in Dictionary(grouping: adopted.keys, by: { adopted[$0]! }) {
                try setSimilarSelection(collectionID: collectionID, fileIDs: group, selection)
                group.forEach { selections[$0] = (selection, nil) }
            }
        }
        return snapshot.enumerated().map { index, g in
            let files = g.fileIDs.map { id -> ArchiveReviewFile in
                let r = records[id]
                let stored = selections[id]
                let selection = stored?.selection ?? (id == g.recommendedKeeperID ? .keep : .undecided)
                var fileStatus: ArchiveReviewFileStatus
                switch r?.lifecycle {
                case .quarantined?: fileStatus = .quarantined
                case .deleted?: fileStatus = .deleted
                case .archived?:
                    fileStatus = quarantine[id] == .restored ? .restored : .archived
                    if fileStatus == .archived, !(r?.currentPath.map { FileManager.default.fileExists(atPath: $0) } ?? false) { fileStatus = .missing }
                default: fileStatus = .missing
                }
                if let error = stored?.error, fileStatus == .archived { fileStatus = .failed(error) }
                return ArchiveReviewFile(fileID: id, fileName: r?.fileName ?? id, path: r?.currentPath, size: r?.size ?? 0, captureDate: r?.metadata.captureDate,
                                         width: r?.metadata.width, height: r?.metadata.height, selection: selection, status: fileStatus)
            }
            return ArchiveReviewGroup(key: g.key, ordinal: ordinals[g.key] ?? index, kind: g.kind, recommendedID: g.recommendedKeeperID, reasons: g.reasons, files: files,
                                      status: status[g.key] ?? .unreviewed)
        }
    }

    static func reviewProgress(_ groups: [ArchiveReviewGroup]) -> ArchiveReviewProgress {
        var p = ArchiveReviewProgress()
        p.total = groups.count
        p.reviewed = groups.filter { $0.status == .reviewed }.count
        p.skipped = groups.filter { $0.status == .skipped }.count
        p.planned = groups.filter { $0.status == .reviewed }.reduce(0) { $0 + $1.plannedCount }
        p.quarantined = groups.reduce(0) { $0 + $1.quarantinedCount }
        return p
    }

    // MARK: 확정 · 건너뛰기 · 재검토 (파일은 옮기지 않는다)

    /// 사진 하나의 선택을 바꾼다. 확정된 그룹의 마지막 보존본을 격리 대상으로 바꾸는 것은 막는다(미결정이 남아 있으면 허용 — 확정 때 보존이 된다).
    func setReviewSelection(collectionID: String, group: ArchiveReviewGroup, fileID: String, _ selection: ArchiveReviewSelection, now: Date = Date()) throws {
        if selection == .quarantine {
            let others = group.files.filter { $0.fileID != fileID && $0.status.isPresent }
            if !others.contains(where: { $0.selection == .keep || $0.selection == .undecided }) { throw ArchiveReviewError.lastKeeper }
        }
        try setSimilarSelection(collectionID: collectionID, fileIDs: [fileID], selection, now: now)
    }

    /// 검토 확정 — 미결정은 보존으로 기록하고, 보존이 최소 1장인지 확인한 뒤 그룹을 "검토 완료"로. 파일은 옮기지 않는다.
    func confirmReview(collectionID: String, group: ArchiveReviewGroup, now: Date = Date()) throws {
        let active = group.files.filter(\.status.isPresent)
        let undecided = active.filter { $0.selection == .undecided }.map(\.fileID)
        let keeps = active.filter { $0.selection == .keep }.count + undecided.count
        guard keeps >= 1 || active.isEmpty else { throw ArchiveReviewError.noKeeper }
        try db.transaction { _ in
            if !undecided.isEmpty { try self.setSimilarSelection(collectionID: collectionID, fileIDs: undecided, .keep, now: now) }
            // 아직 저장되지 않은 기본값(추천본 보존 등)도 확정 시점 값으로 남긴다.
            let unsaved = try self.similarSelections(collectionID: collectionID)
            for f in active where unsaved[f.fileID] == nil {
                try self.setSimilarSelection(collectionID: collectionID, fileIDs: [f.fileID], f.selection == .undecided ? .keep : f.selection, now: now)
            }
            try self.setReviewDecision(collectionID: collectionID, groupKey: group.key, kind: group.kind.rawValue, decision: "reviewed", keeperID: group.recommendedID, now: now)
        }
    }

    func skipReview(collectionID: String, group: ArchiveReviewGroup, now: Date = Date()) throws {
        try setReviewDecision(collectionID: collectionID, groupKey: group.key, kind: group.kind.rawValue, decision: "skipped", keeperID: nil, now: now)
    }

    /// 재검토 — 상태만 지운다(선택은 그대로 복원된다). 다른 그룹은 건드리지 않는다.
    func reopenReview(collectionID: String, groupKey: String) throws {
        try db.perform { try $0.execute("DELETE FROM review_decisions WHERE collection_id = ? AND group_key = ?", [.text(collectionID), .text(groupKey)]) }
    }

    /// 모두 보존 — 그룹의 모든 사진을 보존으로(확정은 따로).
    func keepAllInReview(collectionID: String, group: ArchiveReviewGroup, now: Date = Date()) throws {
        try setSimilarSelection(collectionID: collectionID, fileIDs: group.files.filter(\.status.isPresent).map(\.fileID), .keep, now: now)
    }

    // MARK: 일괄 격리 계획

    /// 검토 완료 그룹의 격리 대상(아직 보관 상태)만 — 대표본은 실제로 있는 보존본. 보존본이 없으면 그 그룹은 건너뛴다.
    func similarApplyPlan(collectionID: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> ArchiveSimilarApplyPlan {
        var plan = ArchiveSimilarApplyPlan()
        for g in try similarReview(collectionID: collectionID) where g.status == .reviewed {
            let targets = g.files.filter { $0.selection == .quarantine && $0.status.isPresent }
            guard !targets.isEmpty else { continue }
            let keepers = g.files.filter { $0.selection == .keep && $0.status != .quarantined && $0.status != .deleted && ($0.path.map(exists) ?? false) }
            guard let keeper = keepers.first(where: { $0.fileID == g.recommendedID }) ?? keepers.first else {
                plan.skipped.append((g.key, "실제로 있는 보존 사진이 없어 이 그룹은 격리하지 않음"))
                continue
            }
            plan.items.append(.init(groupKey: g.key, keeperID: keeper.fileID, fileIDs: targets.map(\.fileID)))
            plan.bytes += targets.reduce(0) { $0 + $1.size }
        }
        return plan
    }

    // MARK: 검토 위치(재시작 복원)

    func reviewAnchor(collectionID: String) throws -> String? { try setting("review.anchor.\(collectionID)") }
    func setReviewAnchor(collectionID: String, groupKey: String?) throws {
        try setSetting("review.anchor.\(collectionID)", groupKey ?? "")
    }
}

nonisolated enum ArchiveSimilarApplyExecutor {
    /// 승인한 일괄 격리 — 그룹마다 대표본(보존본)을 다시 확인하고 기존 격리 엔진(저널·소속 정리·복원 가능)으로 옮긴다. 실패는 사진별로 남긴다.
    static func apply(_ plan: ArchiveSimilarApplyPlan, collectionID: String, root: String, store: ArchiveStore, mover: ArchiveMover,
                      batchID: String = UUID().uuidString) -> ArchiveQuarantineRunResult {
        let groups = plan.items.map { ArchiveExactGroup(sha256: "", representativeID: $0.keeperID, duplicateIDs: $0.fileIDs, held: [], size: 0) }
        let result = ArchiveDuplicateExecutor.quarantine(groups: groups, reason: "similar", collectionID: collectionID, root: root, store: store, mover: mover,
                                                         verifyRepresentative: { rep, _ in rep.currentPath.map { FileManager.default.fileExists(atPath: $0) } ?? false },
                                                         batchID: batchID)
        for failure in result.failed { try? store.setSimilarApplyError(collectionID: collectionID, fileID: failure.fileID, failure.reason) }
        return result
    }
}

// MARK: - 완전 동일 탭(그룹 요약 · 이력)

nonisolated struct ArchiveExactReviewGroup: Equatable, Sendable, Identifiable {
    var id: String { representativeID }
    var representativeID: String
    var representativeName: String
    var representativeExists: Bool
    var quarantined: Int
    var restored: Int
    var deleted: Int
    var bytes: Int64
    var lastAt: Date
    var memberCount: Int { 1 + quarantined + restored + deleted }
}

nonisolated extension ArchiveStore {
    /// 완전 동일(SHA-256) 중복 그룹 — 대표본별로 묶는다. 이미 자동 격리한 그룹도 보인다(0건으로 오인하지 않게), 복원·삭제는 이력으로.
    func exactReviewGroups(collectionID: String) throws -> [ArchiveExactReviewGroup] {
        let entries = try quarantineEntries(states: [.quarantined, .restored, .deleted], collectionID: collectionID).filter { $0.reason == "exact" }
        let grouped = Dictionary(grouping: entries) { $0.representativeID ?? $0.fileID }
        return try grouped.map { rep, items in
            let record = try file(id: rep)
            return ArchiveExactReviewGroup(
                representativeID: rep, representativeName: record?.fileName ?? items.first?.fileName ?? rep,
                representativeExists: record?.currentPath.map { FileManager.default.fileExists(atPath: $0) } ?? false,
                quarantined: items.filter { $0.state == .quarantined }.count, restored: items.filter { $0.state == .restored }.count,
                deleted: items.filter { $0.state == .deleted }.count, bytes: items.filter { $0.state == .quarantined }.reduce(0) { $0 + $1.size },
                lastAt: items.map(\.quarantinedAt).max() ?? Date.distantPast)
        }.sorted { $0.lastAt > $1.lastAt }
    }

    /// 격리본을 복원하면 유사 사진 검토의 "격리 대상" 선택을 "보존"으로 되돌린다(다시 격리 대상으로 남지 않게).
    func keepAfterRestore(fileIDs: [String], now: Date = Date()) throws {
        try db.transaction { db in
            for id in fileIDs {
                try db.execute("UPDATE similar_selections SET selection = 'keep', apply_error = NULL, updated_at = ? WHERE file_id = ? AND selection = 'quarantine'",
                               [ArchiveSQLValue(now), .text(id)])
            }
        }
    }
}
