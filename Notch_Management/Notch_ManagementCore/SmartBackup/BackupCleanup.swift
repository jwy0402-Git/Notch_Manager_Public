import Foundation

// MARK: - 안전한 정리(v0.1.3 B7, 지시서 §11, 구조 문서 §4)
//
// 계획(미리 보기) → 명시적 승인 → 실행(§11.6 순서) → 복구. 정리는 휴지통으로만 옮긴다 — 휴지통을 쓸 수 없으면 원본을 그대로 두고
// "미지원"으로 남긴다(영구 삭제로 바꾸지 않는다). 휴지통으로 옮긴 논리 용량을 확보한 공간으로 표시하지 않는다(비우기 전까지 0).
// 관리형: 추적 객체는 절대 실행 대상이 아니다(세대·모음 복원에 필요). 실행 대상은 "매니페스트가 모르는 파일 + 같은 내용의 검증된
// 보존 추적 사본이 남는 것"뿐. 관리 안 됨: 모두 REQUIRES_REVIEW — 선택 전체를 뺀 뒤에도 검사 루트 안에 검증된 다른 사본이 남을 때만
// 사용자가 직접 휴지통으로 보낼 수 있다. 어떤 경우에도 한 내용의 모든 사본을 고를 수 없다.
// 작업 기록: 관리형 = 매체의 `BackupMetadata/history/cleanup-<id>.json`(+ DB 행), 관리 안 됨 = DB 행만(사용자 폴더에 메타데이터를 만들지 않는다).

nonisolated enum BackupTrashSupport: String, Codable, Hashable, Sendable {
    /// 이 볼륨의 휴지통 위치를 찾았다.
    case available
    /// 위치를 아직 찾지 못함(새 매체는 `.Trashes/<uid>`가 없다) — 실행 때 시도하고, 안 되면 원본을 유지한다.
    case unknown
    /// 읽기 전용 볼륨 — 옮길 수 없다.
    case unsupported
}

/// 선택한 파일 하나의 계획.
nonisolated struct BackupCleanupCandidate: Codable, Hashable, Sendable {
    var path: String
    var relativePath: String
    var size: Int64
    /// 검사에서 계산한 SHA-256(없으면 실행 불가).
    var sha256: String?
    /// 검사 때 지문(실행 직전 다시 비교).
    var fingerprint: BackupSourceFingerprint
    var objectID: String?
    var safety: CleanupSafety
    var executable: Bool
    var reasons: [String]
    /// 실행 뒤에도 남는 같은 내용의 사본(절대 경로, 남길 순서). 실행 때 이 중 하나를 다시 해시해 확인한다.
    var keeperPaths: [String]
    var generations: [Int]
    var collections: [String]
}

/// 승인 화면(지시서 §11.2).
nonisolated struct BackupCleanupPreview: Codable, Hashable, Sendable {
    var scanID: String
    var rootPath: String
    var managed: Bool
    var backupRootID: String?
    var volumeUUID: String?
    var candidates: [BackupCleanupCandidate]
    /// 검사 결과(중복 그룹·확인 불가)에 없는 선택 — 실행하지 않는다.
    var unknownPaths: [String]
    var selectedCount: Int
    var selectedLogicalBytes: Int64
    var executableCount: Int
    var executableLogicalBytes: Int64
    var affectedGenerations: [Int]
    var affectedCollections: [String]
    /// 예상 확보 공간 — 휴지통을 비우기 전까지 0.
    var expectedFreedBytes: Int64
    var freedSpaceNote: String
    var trashSupport: BackupTrashSupport
    var trashUnsupportedPaths: [String]
    var unverifiedPaths: [String]
    var preservationRisks: [String]
    /// 전체를 막는 문제(관리형 하위 폴더·손상된 매니페스트·중단된 검사·루트 불일치).
    var blockingProblem: String?
    var createdAt: Date
}

// MARK: 계획

nonisolated enum BackupCleanupPlanner {
    static func preview(selectedPaths: [String], report: DuplicateScanReport, root: URL, activeBackupJob: Bool = false,
                        graph: BackupDependencyGraph? = nil, now: Date = Date()) -> BackupCleanupPreview {
        let graph = graph ?? BackupDependencyGraph.load(root: root)
        let index = BackupReportIndex(report)
        var blocking = graph.blockingProblem
        if blocking == nil, report.cancelled { blocking = "검사가 끝나지 않았습니다 — 다시 검사하십시오" }
        if blocking == nil, report.rootPath != root.path { blocking = "검사한 루트와 정리할 루트가 다릅니다" }
        if blocking == nil, report.managed != graph.managed { blocking = "검사 뒤 매니페스트 상태가 바뀌었습니다 — 다시 검사하십시오" }

        var seen: Set<String> = []
        var items: [DuplicateScanItem] = []
        var unknown: [String] = []
        for selected in selectedPaths {
            guard let item = index.item(selected) else { unknown.append(selected); continue }
            if seen.insert(item.path).inserted { items.append(item) }
        }
        let selectedSet = seen

        // 그룹마다: 선택을 모두 뺀 뒤에도 사본이 남아야 한다. 모두 골랐으면 남길 사본 하나를 실행에서 뺀다.
        var forcedKeepers: Set<String> = []
        var remainingByGroup: [Int: [DuplicateMember]] = [:]
        for item in items {
            guard let g = index.locate(item.path)?.group, remainingByGroup[g] == nil else { continue }
            let group = report.groups[g]
            var remaining = group.members.filter { !selectedSet.contains($0.item.path) }
            if remaining.isEmpty, let keeper = group.members.first(where: \.keepRecommended) ?? group.members.first {
                forcedKeepers.insert(keeper.item.path)
                remaining = [keeper]
            }
            remainingByGroup[g] = remaining
        }

        var candidates: [BackupCleanupCandidate] = []
        var risks: [String] = []
        for item in items {
            let dependency = graph.dependencies(of: item, in: index, activeBackupJob: activeBackupJob, liveCheck: true)
            let located = index.locate(item.path)
            let group = located.map { report.groups[$0.group] }
            let sha = (group?.sha256).flatMap { $0.isEmpty ? nil : $0 }
            var candidate = BackupCleanupCandidate(
                path: item.path, relativePath: item.relativePath, size: item.size, sha256: sha,
                fingerprint: BackupSourceFingerprint(size: item.size, modifiedNs: item.modifiedNs, fileIdentity: item.fileIdentity),
                objectID: dependency.objectID, safety: dependency.safety, executable: false, reasons: [], keeperPaths: [],
                generations: dependency.generations, collections: dependency.collections)
            if let blocking {
                candidate.reasons.append(blocking)
            } else if dependency.safety == .unverified {
                candidate.reasons.append(dependency.reason)
            } else if group == nil || sha == nil || (group?.members.count ?? 0) < 2 {
                candidate.reasons.append("같은 내용의 다른 검증된 사본이 없음 — 정리 대상 아님")
            } else if forcedKeepers.contains(item.path) {
                candidate.reasons.append("한 내용의 모든 사본을 고를 수 없음 — 이 사본은 남김")
                risks.append("\(item.relativePath): 같은 내용의 모든 사본을 골라 이 사본을 실행에서 뺐습니다")
            } else if graph.managed {
                if dependency.objectID != nil {
                    candidate.reasons.append("추적 객체 — 백업 복원에 필요(보호): \(dependency.reason)")
                    risks.append("\(item.relativePath): 추적 객체(세대 \(dependency.generations.map(String.init).joined(separator: ", "))) — 실행에서 제외")
                } else if dependency.safety == .safeCandidate, let group, let sha {
                    let keepers = group.members.filter { m in
                        guard let id = m.item.objectID, let object = graph.objects[id] else { return false }
                        return object.sha256 == sha && (m.safety == .preserveCollectionStructure || m.safety == .preserveBackupGeneration)
                    }
                    if keepers.isEmpty {
                        candidate.reasons.append("검증된 보존 추적 사본을 찾지 못함")
                    } else {
                        candidate.executable = true
                        candidate.keeperPaths = keepers.map(\.item.path)
                        candidate.reasons.append(dependency.reason)
                    }
                } else {
                    candidate.reasons.append(dependency.reason)
                }
            } else {
                // 관리 안 됨: 매니페스트 없음 외의 이유(변경·접근 불가·오프라인·진행 중 작업)가 있으면 막는다.
                let blockingConcerns = dependency.concerns.filter { $0 != .manifestMissing && $0 != .uniqueCopyNotVerified }
                let remaining = located.flatMap { remainingByGroup[$0.group] } ?? []
                if !blockingConcerns.isEmpty {
                    candidate.reasons.append(blockingConcerns.map(\.message).joined(separator: "; "))
                } else if remaining.isEmpty {
                    candidate.reasons.append("선택을 모두 빼면 남는 검증된 사본이 없음")
                } else {
                    candidate.executable = true
                    candidate.safety = .requiresReview
                    candidate.keeperPaths = remaining.sorted { DuplicateSafetyClassifier.keepPrecedes($0.item, $1.item) }.map(\.item.path)
                    candidate.reasons.append("관리 안 된 저장소 — 직접 확인 후 휴지통으로(남는 사본: \(remaining.map(\.item.relativePath).sorted().joined(separator: ", ")))")
                }
            }
            candidates.append(candidate)
        }
        if !graph.managed && candidates.contains(where: \.executable) {
            risks.append("관리 안 된 저장소 — 앱은 모음·복원 세대 관계를 알지 못합니다. 남는 사본을 직접 확인하십시오")
        }
        let executable = candidates.filter(\.executable)
        let support = trashSupport(for: root)
        let logical = executable.reduce(Int64(0)) { $0 + $1.size }
        let values = try? root.resourceValues(forKeys: [.volumeUUIDStringKey])
        return BackupCleanupPreview(
            scanID: report.id, rootPath: root.path, managed: graph.managed, backupRootID: graph.backupRootID, volumeUUID: values?.volumeUUIDString,
            candidates: candidates, unknownPaths: unknown, selectedCount: candidates.count + unknown.count,
            selectedLogicalBytes: candidates.reduce(Int64(0)) { $0 + $1.size }, executableCount: executable.count, executableLogicalBytes: logical,
            affectedGenerations: Array(Set(executable.flatMap(\.generations))).sorted(),
            affectedCollections: Array(Set(executable.flatMap(\.collections))).sorted(),
            expectedFreedBytes: 0,
            freedSpaceNote: "휴지통으로 옮긴 \(logical)바이트는 휴지통을 비우기 전까지 공간을 차지합니다(외장 볼륨은 그 볼륨의 휴지통에 남음). 예상 확보 공간은 지금 0입니다.",
            trashSupport: support, trashUnsupportedPaths: support == .available ? [] : executable.map(\.path),
            unverifiedPaths: candidates.filter { $0.safety == .unverified }.map(\.path), preservationRisks: risks,
            blockingProblem: blocking, createdAt: now)
    }

    /// 휴지통 위치 확인(만들지 않는다 — create: false).
    static func trashSupport(for root: URL) -> BackupTrashSupport {
        if (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: root, create: false)) != nil { return .available }
        if (try? root.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return .unsupported }
        return .unknown
    }
}

// MARK: 작업 기록(지시서 §11.5 CleanupOperation)

nonisolated enum BackupCleanupEntryState: String, Codable, Hashable, Sendable {
    /// 기록됨, 아직 옮기지 않음.
    case pending
    case trashed
    /// 실행 전 재확인에서 뺌(변경·남길 사본 불일치·의존 관계).
    case skipped
    /// 휴지통을 쓸 수 없음 — 원본 유지.
    case trashUnsupported
    /// 옮기기 실패 — 원본 유지(또는 확인 필요).
    case failed
    /// 중단된 작업의 복구에서 원래 자리에 그대로 있음을 확인.
    case interrupted
}

nonisolated struct BackupCleanupEntry: Codable, Hashable, Sendable {
    var path: String
    var relativePath: String
    var size: Int64
    var sha256: String
    var scanFingerprint: BackupSourceFingerprint
    var keeperPath: String?
    var keeperSHA256: String?
    var state: BackupCleanupEntryState
    var reason: String?
    var trashedTo: String?
}

nonisolated struct BackupCleanupValidation: Codable, Hashable, Sendable {
    var checkedAt: Date
    var rootIdentityMatched: Bool
    var volumeUUID: String?
    var validatedCount: Int
    var skippedCount: Int
}

nonisolated struct BackupCleanupTrashResult: Codable, Hashable, Sendable {
    var trashed = 0
    var skipped = 0
    var unsupported = 0
    var failed = 0
    var interrupted = 0

    init(_ entries: [BackupCleanupEntry]) {
        for entry in entries {
            switch entry.state {
            case .trashed: trashed += 1
            case .skipped: skipped += 1
            case .trashUnsupported: unsupported += 1
            case .failed: failed += 1
            case .interrupted: interrupted += 1
            case .pending: break
            }
        }
    }
}

/// 공간(지시서 §11.4) — 휴지통 이동량과 실제 여유 공간 변화를 따로 둔다.
nonisolated struct BackupCleanupSpace: Codable, Hashable, Sendable {
    var logicalBytesTrashed: Int64 = 0
    var freeBytesBefore: Int64?
    var freeBytesAfter: Int64?
    /// 지금 확보된 것으로 보는 공간 — 휴지통을 비우기 전까지 0.
    var expectedFreedNow: Int64 = 0
    var actualFreeDelta: Int64? {
        guard let freeBytesBefore, let freeBytesAfter else { return nil }
        return freeBytesAfter - freeBytesBefore
    }
}

nonisolated struct BackupCleanupJournal: Codable, Hashable, Sendable {
    var schemaVersion = 1
    var operationID: String
    var scanID: String
    var destinationID: String?
    var backupRootID: String?
    var rootPath: String
    var managed: Bool
    var volumeUUID: String?
    var selectedEntries: [BackupCleanupEntry]
    var validation: BackupCleanupValidation
    var approvedAt: Date?
    var startedAt: Date
    var completedAt: Date?
    /// "running" | "reconcilePending" | "completed" | "partial" | "failed" | "recovered"
    var result: String
    var trashResult: BackupCleanupTrashResult?
    var manifestUpdateResult: String?
    var space: BackupCleanupSpace
    var problems: [String] = []
}

nonisolated struct BackupCleanupOutcome: Codable, Hashable, Sendable {
    var operationID: String
    var state: BackupJobState
    var entries: [BackupCleanupEntry]
    var space: BackupCleanupSpace
    var manifestUpdated: Bool
    /// 실행 뒤 남긴 사본을 다시 해시해 확인했다.
    var keepersVerified: Bool
    var problems: [String]
    /// 매체에 남긴 기록(관리형만).
    var journalPath: String?
}

nonisolated enum BackupCleanupError: Error, Equatable, Sendable {
    case scanMismatch(String)
    case destinationOffline
    case identityMismatch(String)
    case activeBackupJob
    case nothingExecutable
    case notApproved
    /// 관리 안 된 루트는 DB에만 기록한다 — DB가 없으면 기록 없이 옮기지 않는다.
    case journalUnavailable
    /// 끝나지 않은(복구 전) 정리 기록이 있다 — 먼저 `BackupCleanupRecovery.recover`(같은 파일을 두 기록이 함께 주장하지 않게).
    case recoveryRequired
}

// MARK: 기록 저장(매체 history 파일 + DB 행)

nonisolated enum BackupCleanupJournalStore {
    static func fileURL(root: URL, operationID: String) -> URL {
        BackupManifestStore.historyURL(root).appendingPathComponent("cleanup-\(operationID).json")
    }

    static func write(_ journal: BackupCleanupJournal, root: URL, store: BackupStore?) throws {
        if journal.managed {
            try BackupFileIO.writeSmallFile(try BackupManifestStore.encoder.encode(journal), to: fileURL(root: root, operationID: journal.operationID))
        }
        if let store {
            let state = journal.completedAt == nil ? "running" : journal.result
            try store.saveCleanup(id: journal.operationID, scanID: journal.scanID, destinationID: journal.destinationID, backupRootID: journal.backupRootID,
                                  state: state, approvedAt: journal.approvedAt, startedAt: journal.startedAt, completedAt: journal.completedAt,
                                  entriesJSON: json(journal.selectedEntries), validationJSON: json(journal.validation), resultJSON: json(journal))
        }
    }

    /// 끝나지 않은 기록(매체 파일 우선, 그다음 같은 루트의 DB 행).
    static func pending(root: URL, store: BackupStore?) -> [BackupCleanupJournal] {
        var found: [String: BackupCleanupJournal] = [:]
        let dir = BackupManifestStore.historyURL(root)
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        where name.hasPrefix("cleanup-") && name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let journal = try? BackupManifestStore.decoder.decode(BackupCleanupJournal.self, from: data), journal.completedAt == nil else { continue }
            found[journal.operationID] = journal
        }
        for row in (try? store?.cleanupRows(limit: 1_000)) ?? [] {
            guard let text = row.string("result_json"), let data = text.data(using: .utf8),
                  let journal = try? BackupManifestStore.decoder.decode(BackupCleanupJournal.self, from: data),
                  journal.completedAt == nil, journal.rootPath == root.path, found[journal.operationID] == nil else { continue }
            found[journal.operationID] = journal
        }
        return found.values.sorted { $0.startedAt < $1.startedAt }
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? BackupManifestStore.encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

// MARK: 실행(지시서 §11.6)

nonisolated struct BackupCleanupExecutor: Sendable {
    var store: BackupStore?
    var trash: BackupTrash = SystemBackupTrash()
    var faults: BackupFaults = .none
    var destinationID: String?
    /// 앱의 작업 큐에 진행 중인 백업이 있는지.
    var activeBackupJob: @Sendable () -> Bool = { false }
    var now: @Sendable () -> Date = { Date() }

    /// 1 검사 결과 확인 → 2 볼륨·루트 재확인 → 3 파일 식별자 재확인 → 4 새 SHA-256(캐시 없음, 파일·남길 사본) → 5 의존 관계 재확인
    /// → 6 승인 확인 → 7 기록 → 8 휴지통 → 9 원래 위치 확인 → 10 매니페스트 맞춤 → 11 남긴 사본 재확인 → 12 기록 확정.
    /// 1·2·6·7에서 막히면 던진다(아무것도 옮기지 않음). 파일 단위 재확인 실패는 그 파일만 뺀다(skipped).
    func execute(_ preview: BackupCleanupPreview, report: DuplicateScanReport, root: URL, approved: Bool, approvedAt: Date? = nil,
                 operationID: String = UUID().uuidString, cancelled: @Sendable () -> Bool = { false }) throws -> BackupCleanupOutcome {
        // 1) 검사 결과
        guard preview.scanID == report.id, preview.rootPath == report.rootPath, report.rootPath == root.path else {
            throw BackupCleanupError.scanMismatch("미리 보기·검사·루트가 서로 맞지 않습니다")
        }
        guard !report.cancelled else { throw BackupCleanupError.scanMismatch("검사가 끝나지 않았습니다") }
        if let blocking = preview.blockingProblem { throw BackupCleanupError.scanMismatch(blocking) }
        let selected = preview.candidates.filter { $0.executable && $0.sha256 != nil }
        guard !selected.isEmpty else { throw BackupCleanupError.nothingExecutable }

        // 2) 볼륨·루트
        guard FileManager.default.fileExists(atPath: root.path) else { throw BackupCleanupError.destinationOffline }
        let graph = BackupDependencyGraph.load(root: root)
        if let problem = graph.blockingProblem { throw BackupCleanupError.identityMismatch(problem) }
        guard graph.managed == preview.managed else { throw BackupCleanupError.identityMismatch("검사 뒤 관리형 여부가 바뀌었습니다") }
        let volumeUUID = (try? root.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString
        if graph.managed {
            let identity = BackupRootIdentityStore.read(at: root)?.backupRootID
            guard let expected = preview.backupRootID, identity == expected, graph.backupRootID == expected else {
                throw BackupCleanupError.identityMismatch("백업 루트 id가 검사 때와 다릅니다")
            }
            guard graph.manifestProblems.isEmpty else { throw BackupCleanupError.identityMismatch(graph.manifestProblems.joined(separator: "; ")) }
        } else if let expected = preview.volumeUUID, volumeUUID != expected {
            throw BackupCleanupError.identityMismatch("볼륨 UUID가 검사 때와 다릅니다")
        }
        if activeBackupJob() || graph.pendingBackupJournals > 0 { throw BackupCleanupError.activeBackupJob }
        guard BackupCleanupJournalStore.pending(root: root, store: store).isEmpty else { throw BackupCleanupError.recoveryRequired }

        // 3·4·5) 파일 단위 재확인(읽기만)
        let index = BackupReportIndex(report)
        let hasher = BackupHasher(cache: nil)
        var keeperHashes: [String: String?] = [:]
        var entries = selected.map { validate($0, graph: graph, index: index, hasher: hasher, keeperHashes: &keeperHashes, cancelled: cancelled) }

        // 6) 승인
        guard approved else { throw BackupCleanupError.notApproved }

        // 7) 기록
        if !graph.managed && store == nil { throw BackupCleanupError.journalUnavailable }
        let startedAt = now()
        var journal = BackupCleanupJournal(
            operationID: operationID, scanID: report.id, destinationID: destinationID, backupRootID: graph.backupRootID, rootPath: root.path,
            managed: graph.managed, volumeUUID: volumeUUID, selectedEntries: entries,
            validation: BackupCleanupValidation(checkedAt: startedAt, rootIdentityMatched: true, volumeUUID: volumeUUID,
                                                validatedCount: entries.filter { $0.state == .pending }.count,
                                                skippedCount: entries.filter { $0.state == .skipped }.count),
            approvedAt: approvedAt ?? startedAt, startedAt: startedAt, completedAt: nil, result: "running", trashResult: nil,
            manifestUpdateResult: nil, space: BackupCleanupSpace(freeBytesBefore: BackupFileIO.freeSpace(at: root)))
        try BackupCleanupJournalStore.write(journal, root: root, store: store)

        // 8·9) 휴지통 → 원래 위치 확인
        for i in entries.indices where entries[i].state == .pending {
            if cancelled() { entries[i].state = .skipped; entries[i].reason = "취소"; continue }
            let url = URL(fileURLWithPath: entries[i].path)
            try faults.check(.beforeTrash)
            let moved: URL?
            do { moved = try trash.trash(url) } catch let crash as BackupSimulatedCrash { throw crash } catch {
                let unsupported = Self.isUnsupported(error)
                entries[i].state = unsupported ? .trashUnsupported : .failed
                entries[i].reason = (unsupported ? "휴지통을 쓸 수 없음 — 원본 유지: " : "휴지통으로 옮기지 못함 — 원본 유지: ") + String(describing: error)
                continue
            }
            try faults.check(.afterTrash)
            if BackupFileIO.fingerprint(of: url) == nil {
                entries[i].state = .trashed
                entries[i].trashedTo = moved?.path
            } else {
                entries[i].state = .failed
                entries[i].reason = "휴지통 이동 뒤에도 원래 위치에 파일이 있음 — 확인 필요"
            }
        }
        journal.selectedEntries = entries
        journal.space.logicalBytesTrashed = entries.filter { $0.state == .trashed }.reduce(Int64(0)) { $0 + $1.size }

        // 10) 매니페스트 맞춤(관리형 — 과거 이력은 지우지 않고 정리 기록을 덧붙인다)
        var manifestUpdated = false
        var problems: [String] = []
        if graph.managed, entries.contains(where: { $0.state == .trashed }) {
            do {
                manifestUpdated = try Self.appendCleanupRecord(root: root, journal: journal, at: now(), faults: faults)
                journal.manifestUpdateResult = "정리 기록 추가"
            } catch let crash as BackupSimulatedCrash {
                throw crash
            } catch {
                journal.manifestUpdateResult = "실패: \(error)"
                problems.append("매니페스트에 정리 기록을 넣지 못함 — 복구 때 다시 시도: \(error)")
            }
        }

        // 11) 남긴 사본 재확인(옮긴 뒤 다시 해시)
        var keepersVerified = true
        var reverified: [String: Bool] = [:]
        for entry in entries where entry.state == .trashed {
            guard let keeper = entry.keeperPath else { keepersVerified = false; continue }
            if reverified[keeper] == nil {
                let current = BackupFileIO.fingerprint(of: URL(fileURLWithPath: keeper))
                let fresh = current.flatMap { try? hasher.sha256(path: keeper, fingerprint: $0, useCache: false) }
                reverified[keeper] = fresh == entry.sha256
            }
            if reverified[keeper] != true {
                keepersVerified = false
                problems.append("남긴 사본을 다시 확인하지 못함: \(keeper) — 휴지통에서 \(entry.relativePath)를 되살리십시오")
            }
        }

        // 12) 기록 확정(매니페스트 맞춤이 실패했으면 확정하지 않는다 — 복구가 다시 맞춘다)
        journal.space.freeBytesAfter = BackupFileIO.freeSpace(at: root)
        journal.trashResult = BackupCleanupTrashResult(entries)
        journal.problems = problems
        let trashed = journal.trashResult?.trashed ?? 0
        let state: BackupJobState = trashed == entries.count && keepersVerified ? .completed : (trashed > 0 ? .partial : .failed)
        if graph.managed && trashed > 0 && !manifestUpdated {
            journal.result = "reconcilePending"
        } else {
            journal.result = state.rawValue
            journal.completedAt = now()
        }
        try BackupCleanupJournalStore.write(journal, root: root, store: store)
        return BackupCleanupOutcome(operationID: operationID, state: state, entries: entries, space: journal.space, manifestUpdated: manifestUpdated,
                                    keepersVerified: keepersVerified, problems: problems,
                                    journalPath: graph.managed ? BackupCleanupJournalStore.fileURL(root: root, operationID: operationID).path : nil)
    }

    /// 3) 지문 4) 새 SHA-256(파일·남길 사본, 캐시 없음) 5) 의존 관계.
    private func validate(_ candidate: BackupCleanupCandidate, graph: BackupDependencyGraph, index: BackupReportIndex, hasher: BackupHasher,
                          keeperHashes: inout [String: String?], cancelled: () -> Bool) -> BackupCleanupEntry {
        let sha = candidate.sha256 ?? ""
        var entry = BackupCleanupEntry(path: candidate.path, relativePath: candidate.relativePath, size: candidate.size, sha256: sha,
                                       scanFingerprint: candidate.fingerprint, keeperPath: nil, keeperSHA256: nil, state: .skipped, reason: nil, trashedTo: nil)
        guard let current = BackupFileIO.fingerprint(of: URL(fileURLWithPath: candidate.path)),
              BackupFingerprinter.matches(current, expected: candidate.fingerprint) else {
            entry.reason = "검사 뒤 파일이 바뀌었거나 사라짐 — 다시 검사하십시오"
            return entry
        }
        do {
            guard try hasher.sha256(path: candidate.path, fingerprint: candidate.fingerprint, useCache: false, cancelled: cancelled) == sha else {
                entry.reason = "내용(SHA-256)이 검사 때와 다름"
                return entry
            }
        } catch {
            entry.reason = "다시 해시하지 못함: \((error as? BackupHashError)?.reason ?? String(describing: error))"
            return entry
        }
        if graph.managed && graph.objectByPhysical[candidate.relativePath] != nil {
            entry.reason = "검사 뒤 추적 객체가 됨 — 보호"
            return entry
        }
        for keeper in candidate.keeperPaths {
            guard let item = index.item(keeper) else { continue }
            if graph.managed {
                guard let id = graph.objectByPhysical[item.relativePath], let object = graph.objects[id], object.sha256 == sha,
                      !(graph.references[id] ?? []).isEmpty || DuplicateSafetyClassifier.isInCollectionTree(item, tracked: nil) else { continue }
            }
            if keeperHashes[keeper] == nil {
                let fingerprint = BackupSourceFingerprint(size: item.size, modifiedNs: item.modifiedNs, fileIdentity: item.fileIdentity)
                keeperHashes[keeper] = try? hasher.sha256(path: keeper, fingerprint: fingerprint, useCache: false, cancelled: cancelled)
            }
            if let hashed = keeperHashes[keeper] ?? nil, hashed == sha {
                entry.keeperPath = keeper
                entry.keeperSHA256 = hashed
                entry.state = .pending
                return entry
            }
        }
        entry.reason = "남길 사본이 검사 뒤 바뀌었거나 확인되지 않음 — 옮기지 않음"
        return entry
    }

    static func isUnsupported(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && (ns.code == CocoaError.featureUnsupported.rawValue || ns.code == CocoaError.fileWriteVolumeReadOnly.rawValue)
    }

    /// 매니페스트에 정리 기록을 덧붙인다(이미 있으면 그대로). 객체 색인·세대는 바꾸지 않는다 — 실행 대상은 추적되지 않은 파일뿐.
    static func appendCleanupRecord(root: URL, journal: BackupCleanupJournal, at date: Date, faults: BackupFaults = .none) throws -> Bool {
        guard var manifest = try BackupManifestStore.load(root: root)?.manifest, manifest.backupRootID == journal.backupRootID else {
            throw BackupError.manifestInvalid("정리 기록을 넣을 매니페스트를 찾지 못했습니다")
        }
        if manifest.cleanups.contains(where: { $0.operationID == journal.operationID }) { return true }
        let trashed = journal.selectedEntries.filter { $0.state == .trashed }
        manifest.cleanups.append(BackupCleanupRecord(operationID: journal.operationID, completedAt: date, objectIDs: [],
                                                     untrackedPaths: trashed.map(\.relativePath), trashedBytes: trashed.reduce(Int64(0)) { $0 + $1.size }))
        try BackupManifestStore.save(manifest, root: root, now: date, faults: faults)
        return true
    }
}

// MARK: 복구(앱 종료·매체 분리 뒤)

nonisolated enum BackupCleanupRecovery {
    /// 끝나지 않은 정리 기록을 마친다: 기록됨(pending) 항목마다 원래 자리를 본다 — 없으면 옮겨진 것(trashed), 검사 때 그대로면 옮기지 않은 것
    /// (interrupted), 다른 파일이면 skipped. 관리형은 매니페스트에 정리 기록이 없으면 덧붙인다. 루트가 없거나 루트 id가 다르면 건드리지 않는다.
    static func recover(root: URL, store: BackupStore?, now: @Sendable () -> Date = { Date() }) throws -> [BackupCleanupJournal] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        var finished: [BackupCleanupJournal] = []
        for var journal in BackupCleanupJournalStore.pending(root: root, store: store) {
            if journal.managed {
                guard let identity = BackupRootIdentityStore.read(at: root), identity.backupRootID == journal.backupRootID else { continue }
            }
            for i in journal.selectedEntries.indices where journal.selectedEntries[i].state == .pending {
                let entry = journal.selectedEntries[i]
                switch BackupFileIO.fingerprint(of: URL(fileURLWithPath: entry.path)) {
                case nil:
                    journal.selectedEntries[i].state = .trashed
                    journal.selectedEntries[i].reason = "복구: 원래 위치에 없음 — 옮겨진 것으로 확인"
                case let current? where BackupFingerprinter.matches(current, expected: entry.scanFingerprint):
                    journal.selectedEntries[i].state = .interrupted
                    journal.selectedEntries[i].reason = "복구: 원래 위치에 그대로 — 옮기지 않음"
                default:
                    journal.selectedEntries[i].state = .skipped
                    journal.selectedEntries[i].reason = "복구: 원래 위치에 다른 파일이 있음 — 건드리지 않음"
                }
            }
            journal.space.logicalBytesTrashed = journal.selectedEntries.filter { $0.state == .trashed }.reduce(Int64(0)) { $0 + $1.size }
            if journal.managed, journal.selectedEntries.contains(where: { $0.state == .trashed }) {
                _ = try BackupCleanupExecutor.appendCleanupRecord(root: root, journal: journal, at: now())
                journal.manifestUpdateResult = "복구: 정리 기록 확인·추가"
            }
            journal.trashResult = BackupCleanupTrashResult(journal.selectedEntries)
            journal.space.freeBytesAfter = BackupFileIO.freeSpace(at: root)
            journal.result = "recovered"
            journal.completedAt = now()
            try BackupCleanupJournalStore.write(journal, root: root, store: store)
            finished.append(journal)
        }
        return finished
    }
}
