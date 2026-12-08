import Foundation

// MARK: - 기존 저장소 검사 · 의존 관계 (v0.1.3 B7, 지시서 §9·§10, 구조 문서 §4)
//
// 검사는 완전한 읽기 전용이다: 열거·lstat·읽기(해시)·매니페스트/세대/루트 id 파일 읽기만 한다. 지우기·이름 바꾸기·옮기기·덮어쓰기·
// 매니페스트 다시 쓰기·메타데이터 폴더 만들기를 하지 않는다(시험이 목록·크기·mtime·ctime·xattr로 확인).
// 관리형 = 검사 루트에 매니페스트가 있다. 관리 안 됨 = 없다(모음·세대·백업 목적을 추측하지 않는다).
// 같은 내용이 여러 곳에 있다는 사실만으로 정리 가능하다고 보지 않는다 — 확실히 안전하다고 검증되지 않으면 REQUIRES_REVIEW.

/// 자동 추천을 막는 이유(지시서 §10.3). 하나라도 있으면 SAFE_CANDIDATE가 아니다.
nonisolated enum BackupDependencyConcern: String, Codable, Hashable, Sendable, CaseIterable {
    case manifestMissing
    case insideManagedRoot
    case relationshipUnknown
    case generationUncertain
    case uniqueCopyNotVerified
    case inaccessible
    case changedSinceScan
    case pathIdentityChanged
    case destinationOffline
    case activeBackupJob

    var message: String {
        switch self {
        case .manifestMissing: return "매니페스트 없음 — 모음·복원 세대 관계를 알 수 없음"
        case .insideManagedRoot: return "관리형 백업 루트의 하위 폴더 — 백업 루트 전체를 검사해야 관계를 알 수 있음"
        case .relationshipUnknown: return "모음·세대 관계를 확인하지 못함"
        case .generationUncertain: return "세대 기록이 불완전함(세대 파일 누락·매니페스트 손상)"
        case .uniqueCopyNotVerified: return "같은 내용의 다른 검증된 사본이 없음"
        case .inaccessible: return "파일에 접근할 수 없음"
        case .changedSinceScan: return "검사 뒤 파일이 바뀌었거나 사라짐"
        case .pathIdentityChanged: return "같은 경로에 다른 파일이 놓임(파일 식별자 변경)"
        case .destinationOffline: return "검사 루트(저장매체)에 연결되어 있지 않음"
        case .activeBackupJob: return "진행 중이거나 끝나지 않은 백업 작업이 있음"
        }
    }
}

/// 검사 항목 하나의 의존 관계(지시서 §10 — 의존 관계 보기).
nonisolated struct BackupDependencyInfo: Codable, Hashable, Sendable {
    var path: String
    var relativePath: String
    var managed: Bool
    var objectID: String?
    var objectState: BackupObjectState?
    var manifestSHA256: String?
    /// 이 객체를 가리키는 세대 순번들.
    var generations: [Int]
    /// 이 객체가 채우는 논리 경로들(세대 항목).
    var logicalPaths: [String]
    var collectionIDs: [String]
    /// 모음 이름(매니페스트의 모음 노드 folderPath — 없으면 모음 폴더 경로).
    var collections: [String]
    /// 검사에서 계산한 SHA-256(해시하지 않았거나 확인 불가면 nil).
    var contentSHA256: String?
    /// 같은 내용의 다른 검증된 사본(검사 루트 안, `.Trashes` 밖 — 열거가 `.Trashes`를 건너뛴다).
    var otherVerifiedCopies: [String]
    /// 이 내용의 마지막 검증된 사본인가(확인 불가·해시 안 함도 "마지막"으로 본다 — 보수적).
    var isLastVerifiedCopy: Bool
    var safety: CleanupSafety
    var concerns: [BackupDependencyConcern]
    var reason: String
}

/// 매니페스트·세대에서 읽은 관계(읽기 전용). 검사·의존 관계 보기·정리 계획·실행 재확인이 같은 그래프를 쓴다.
nonisolated struct BackupDependencyGraph: Sendable {
    var rootPath: String
    var managed: Bool
    var backupRootID: String?
    var manifestSequence: Int?
    /// 세대 파일 누락·.bak 복구·손상 — 비어 있지 않으면 세대 관계가 불확실하다.
    var manifestProblems: [String] = []
    /// 검사 루트가 관리형 백업 루트의 하위 폴더면 그 루트(이때는 아무것도 정리할 수 없다).
    var enclosingManagedRoot: String?
    var objects: [String: BackupObject] = [:]
    var references: [String: [Int]] = [:]
    var entries: [String: [BackupGenerationEntry]] = [:]
    var collections: [String: BackupCollectionNode] = [:]
    var objectByPhysical: [String: String] = [:]
    /// 끝나지 않은 백업 저널 수(진행 중·중단된 백업).
    var pendingBackupJournals = 0

    /// 정리 실행을 막는 그래프 수준 이유(관리형 루트 하위 폴더·손상된 매니페스트).
    var blockingProblem: String? {
        if let enclosingManagedRoot { return "관리형 백업 루트(\(enclosingManagedRoot))의 하위 폴더입니다 — 백업 루트 전체를 검사하십시오" }
        if !managed, !manifestProblems.isEmpty { return manifestProblems.joined(separator: "; ") }
        return nil
    }

    static func load(root: URL) -> BackupDependencyGraph {
        var graph = BackupDependencyGraph(rootPath: root.path, managed: false)
        graph.enclosingManagedRoot = enclosingManagedRoot(of: root)
        let loaded: BackupManifestStore.LoadResult?
        do { loaded = try BackupManifestStore.load(root: root) } catch {
            // 매니페스트 파일은 있는데 모두 손상 — 관리형 루트이지만 관계를 모른다(정리 금지).
            graph.manifestProblems.append("매니페스트를 읽을 수 없음: \(error)")
            return graph
        }
        guard let loaded else { return graph }
        let manifest = loaded.manifest
        graph.managed = true
        graph.backupRootID = manifest.backupRootID
        graph.manifestSequence = manifest.sequence
        if let tag = loaded.recoveredFrom { graph.manifestProblems.append("매니페스트를 \(tag) 사본에서 읽음(마지막 쓰기가 끊김)") }
        if let identity = BackupRootIdentityStore.read(at: root), identity.backupRootID != manifest.backupRootID {
            graph.manifestProblems.append("루트 id 파일과 매니페스트의 루트 id가 다름")
        }
        let (generations, missing) = BackupManifestStore.loadGenerations(root: root, manifest: manifest)
        if !missing.isEmpty { graph.manifestProblems.append("세대 파일 없음: \(missing.map(String.init).joined(separator: ", "))") }
        graph.objects = manifest.objects
        graph.references = BackupManifestStore.references(in: generations)
        for generation in generations {
            for entry in generation.entries { graph.entries[entry.objectID, default: []].append(entry) }
            for node in generation.collections { graph.collections[node.id] = node }
        }
        for node in manifest.collections { graph.collections[node.id] = node }
        for (id, object) in manifest.objects where object.state == .present || object.state == .corrupted {
            graph.objectByPhysical[object.physicalPath] = id
        }
        graph.pendingBackupJournals = BackupJournal.pending(root: root).count
        return graph
    }

    /// 조상 폴더 중 관리형 백업 루트(루트 id 파일 또는 매니페스트가 있는 곳). 자기 자신은 제외.
    static func enclosingManagedRoot(of root: URL) -> String? {
        // standardizedFileURL은 /private를 떼어 경로가 검사 루트와 달라진다 — 받은 경로 그대로 올라간다.
        var current = URL(fileURLWithPath: root.path, isDirectory: true).deletingLastPathComponent()
        while current.path != "/" && !current.path.isEmpty {
            let metadata = current.appendingPathComponent(BackupLayout.metadataFolder, isDirectory: true)
            for marker in [BackupLayout.rootIdentityFile, BackupLayout.manifestFile] {
                if FileManager.default.fileExists(atPath: metadata.appendingPathComponent(marker).path) { return current.path }
            }
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    /// 분석기에 넘기는 추적 객체(지금 있는 객체·손상 객체만 — 휴지통·없음 상태는 디스크에 없다).
    func trackedObjects() -> [String: DuplicateTrackedObject] {
        var out: [String: DuplicateTrackedObject] = [:]
        for (id, object) in objects where object.state == .present || object.state == .corrupted {
            let logical = Array(Set((entries[id] ?? []).map(\.logicalPath))).sorted()
            out[id] = DuplicateTrackedObject(sha256: object.sha256, generations: Array(Set(references[id] ?? [])).sorted(), logicalPaths: logical,
                                             collectionPaths: logical.filter { $0.hasPrefix(BackupLayout.collectionsFolder + "/") },
                                             physicalPath: object.physicalPath)
        }
        return out
    }

    /// 항목 하나의 의존 관계. `liveCheck`면 지금 lstat해서 검사 뒤 변경·식별자 변경을 본다(읽기만).
    func dependencies(of item: DuplicateScanItem, in index: BackupReportIndex, activeBackupJob: Bool = false, liveCheck: Bool = true) -> BackupDependencyInfo {
        let located = index.locate(item.path)
        let group = located.map { index.report.groups[$0.group] }
        let member = located.map { index.report.groups[$0.group].members[$0.member] }
        let objectID = member?.item.objectID ?? item.objectID ?? objectByPhysical[item.relativePath]
        let object = objectID.flatMap { objects[$0] }
        let unverifiedReason = index.unverifiedReason(item.path)
        let contentSHA = (group?.sha256).flatMap { $0.isEmpty ? nil : $0 }
        let others = group.map { g in g.members.filter { $0.item.path != item.path }.map(\.item.relativePath) } ?? []
        let verifiedOthers = contentSHA == nil ? [] : others
        let generationList = Array(Set((objectID.flatMap { references[$0] } ?? []) + item.generations)).sorted()
        let collectionIDs = Array(Set((objectID.flatMap { entries[$0] } ?? []).flatMap(\.collectionIDs) + item.collectionIDs)).sorted()
        var collectionNames = collectionIDs.map { collections[$0]?.folderPath ?? $0 }
        if collectionNames.isEmpty { collectionNames = DuplicateAnalyzer.collectionKeys(item).map { $0.hasPrefix("folder:") ? String($0.dropFirst(7)) : $0 } }

        var concerns: [BackupDependencyConcern] = []
        if enclosingManagedRoot != nil { concerns.append(.insideManagedRoot) }
        if !managed { concerns.append(.manifestMissing) }
        if managed && !manifestProblems.isEmpty { concerns.append(.generationUncertain) }
        if managed {
            if let objectID {
                if objects[objectID] == nil || (generationList.isEmpty && !DuplicateSafetyClassifier.isInCollectionTree(item, tracked: nil)) {
                    concerns.append(.relationshipUnknown)
                }
            } else if member?.safety != .safeCandidate {
                concerns.append(.relationshipUnknown)
            }
        }
        if verifiedOthers.isEmpty { concerns.append(.uniqueCopyNotVerified) }
        if let unverifiedReason {
            concerns.append(unverifiedReason.hasPrefix("changed") || unverifiedReason == "missing" ? .changedSinceScan : .inaccessible)
        }
        if !FileManager.default.fileExists(atPath: rootPath) {
            concerns.append(.destinationOffline)
        } else if liveCheck {
            if let current = BackupFileIO.fingerprint(of: URL(fileURLWithPath: item.path)) {
                if current.size != item.size || current.modifiedNs != item.modifiedNs { concerns.append(.changedSinceScan) }
                else if let identity = item.fileIdentity, current.fileIdentity != identity { concerns.append(.pathIdentityChanged) }
            } else {
                concerns.append(.changedSinceScan)
            }
        }
        if activeBackupJob || pendingBackupJournals > 0 { concerns.append(.activeBackupJob) }

        let safety: CleanupSafety
        let reason: String
        if unverifiedReason != nil {
            safety = .unverified
            reason = "확인 불가 — " + (concerns.first { $0 == .inaccessible || $0 == .changedSinceScan }?.message ?? "해시 실패")
        } else if group == nil || (group?.members.count ?? 0) < 2 {
            safety = .notDuplicate
            reason = "다른 사본 없음(정리 대상 아님)"
        } else if let member, member.safety == .preserveCollectionStructure || member.safety == .preserveBackupGeneration {
            safety = member.safety
            reason = member.reason
        } else if let member, member.safety == .safeCandidate, concerns.isEmpty {
            safety = .safeCandidate
            reason = member.reason
        } else {
            safety = .requiresReview
            reason = concerns.isEmpty ? (member?.reason ?? "확인 필요") : concerns.map(\.message).joined(separator: "; ")
        }
        return BackupDependencyInfo(path: item.path, relativePath: item.relativePath, managed: managed, objectID: objectID, objectState: object?.state,
                                    manifestSHA256: object?.sha256, generations: generationList,
                                    logicalPaths: Array(Set((objectID.flatMap { entries[$0] } ?? []).map(\.logicalPath))).sorted(),
                                    collectionIDs: collectionIDs, collections: collectionNames, contentSHA256: contentSHA,
                                    otherVerifiedCopies: verifiedOthers, isLastVerifiedCopy: verifiedOthers.isEmpty,
                                    safety: safety, concerns: concerns, reason: reason)
    }
}

/// 보고서 조회 색인(경로 → 그룹·구성원, 확인 불가 이유).
nonisolated struct BackupReportIndex: Sendable {
    let report: DuplicateScanReport
    private var byPath: [String: (group: Int, member: Int)] = [:]
    private var unverified: [String: String] = [:]
    private var items: [String: DuplicateScanItem] = [:]

    init(_ report: DuplicateScanReport) {
        self.report = report
        for (g, group) in report.groups.enumerated() {
            for (m, member) in group.members.enumerated() {
                byPath[member.item.path] = (g, m)
                items[member.item.path] = member.item
                items[member.item.relativePath] = member.item
            }
        }
        let reasons = Dictionary(report.errors.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
        for item in report.unverified {
            unverified[item.path] = reasons[item.path] ?? "unverified"
            items[item.path] = item
            items[item.relativePath] = item
        }
    }

    func locate(_ path: String) -> (group: Int, member: Int)? { byPath[path] }
    func unverifiedReason(_ path: String) -> String? { unverified[path] }
    /// 그룹·확인 불가 목록에 있는 항목(절대 경로 또는 상대 경로). 그룹 밖의 고유 파일은 보고서에 없다.
    func item(_ pathOrRelative: String) -> DuplicateScanItem? { items[pathOrRelative] }
}

// MARK: 검사 요약(지시서 §9.4)

nonisolated struct BackupAuditSummary: Codable, Hashable, Sendable {
    var scanID: String
    var scannedRoot: String
    var volumeName: String?
    var volumeUUID: String?
    var managed: Bool
    var backupRootID: String?
    var manifestSequence: Int?
    var manifestProblems: [String]
    var enclosingManagedRoot: String?
    var fileCount: Int
    var folderCount: Int
    var totalLogicalBytes: Int64
    var uniqueContentCount: Int
    /// 사본이 둘 이상인 내용 그룹 수.
    var duplicateGroupCount: Int
    /// 남는 사본 하나를 뺀 사본 수.
    var duplicateCopyCount: Int
    var duplicateLogicalBytes: Int64
    var safelyActionableCount: Int
    var safelyActionableBytes: Int64
    var protectedDuplicateCount: Int
    var requiresReviewCount: Int
    var unverifiedCount: Int
    var scanErrorCount: Int
    var cancelled: Bool
    /// 확보된 공간 — 검사는 아무것도 옮기지 않으므로 항상 0(휴지통으로 옮겨도 비우기 전까지 0).
    var freedBytes: Int64 = 0
}

nonisolated struct BackupAuditResult: Sendable {
    var report: DuplicateScanReport
    var summary: BackupAuditSummary
    var graph: BackupDependencyGraph
    /// DB 저장 실패(검사 결과는 그대로 쓸 수 있다).
    var persistenceError: String?

    func dependencies(of item: DuplicateScanItem, activeBackupJob: Bool = false, liveCheck: Bool = true) -> BackupDependencyInfo {
        graph.dependencies(of: item, in: BackupReportIndex(report), activeBackupJob: activeBackupJob, liveCheck: liveCheck)
    }
}

// MARK: 검사기

nonisolated struct BackupAuditor: Sendable {
    var store: BackupStore?
    var hasher = BackupHasher(cache: nil)
    var maxConcurrentReads = 1

    /// 지정한 루트와 하위 전체를 읽기 전용으로 검사한다. 결과 요약을 DB(`backup_scans`)에 남긴다(매체에는 아무것도 쓰지 않는다).
    func audit(root: URL, destinationID: String? = nil, scanID: String = UUID().uuidString, activeBackupJob: Bool = false,
               progress: @Sendable (DuplicateAnalysisProgress) -> Void = { _ in }, cancelled: @Sendable () -> Bool = { false }) -> BackupAuditResult {
        let startedAt = Date()
        let graph = BackupDependencyGraph.load(root: root)
        var context = DuplicateAnalysisContext(mode: .storageAudit(managed: graph.managed), rootPath: root.path, trackedObjects: graph.trackedObjects())
        context.reportID = scanID
        context.startedAt = startedAt
        var report = DuplicateAnalyzer.audit(root: root, context: context, hasher: hasher, maxConcurrentReads: maxConcurrentReads,
                                             progress: progress, cancelled: cancelled)
        // 그래프 수준의 불확실성(세대 누락·진행 중 백업·관리형 하위 폴더)이 있으면 SAFE를 남기지 않는다.
        var blockers: [BackupDependencyConcern] = []
        if graph.managed && !graph.manifestProblems.isEmpty { blockers.append(.generationUncertain) }
        if activeBackupJob || graph.pendingBackupJournals > 0 { blockers.append(.activeBackupJob) }
        if graph.enclosingManagedRoot != nil { blockers.append(.insideManagedRoot) }
        if !blockers.isEmpty { report = Self.downgradeSafeCandidates(report, because: blockers) }

        let values = try? root.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey])
        let summary = Self.summarize(report, graph: graph, volumeName: values?.volumeName, volumeUUID: values?.volumeUUIDString)
        var persistenceError: String?
        if let store {
            do {
                try store.save(BackupScanRecord(id: report.id, rootPath: report.rootPath, destinationID: destinationID, managed: report.managed,
                                                state: report.cancelled ? .cancelled : .completed, startedAt: report.startedAt,
                                                completedAt: report.completedAt, report: report))
            } catch { persistenceError = String(describing: error) }
        }
        return BackupAuditResult(report: report, summary: summary, graph: graph, persistenceError: persistenceError)
    }

    static func downgradeSafeCandidates(_ report: DuplicateScanReport, because concerns: [BackupDependencyConcern]) -> DuplicateScanReport {
        var report = report
        let why = concerns.map(\.message).joined(separator: "; ")
        for g in report.groups.indices {
            for m in report.groups[g].members.indices where report.groups[g].members[m].safety == .safeCandidate {
                report.groups[g].members[m].safety = .requiresReview
                report.groups[g].members[m].reason = "확인 필요 — \(why)"
            }
        }
        return report
    }

    static func summarize(_ report: DuplicateScanReport, graph: BackupDependencyGraph, volumeName: String?, volumeUUID: String?) -> BackupAuditSummary {
        let duplicateGroups = report.groups.filter { $0.members.count >= 2 }
        let members = duplicateGroups.flatMap { g in g.members.map { (g, $0) } }
        let safe = members.filter { $0.1.safety == .safeCandidate }
        return BackupAuditSummary(
            scanID: report.id, scannedRoot: report.rootPath, volumeName: volumeName, volumeUUID: volumeUUID, managed: report.managed,
            backupRootID: graph.backupRootID, manifestSequence: graph.manifestSequence, manifestProblems: graph.manifestProblems,
            enclosingManagedRoot: graph.enclosingManagedRoot, fileCount: report.fileCount, folderCount: report.folderCount,
            totalLogicalBytes: report.totalBytes, uniqueContentCount: report.uniqueContentCount, duplicateGroupCount: duplicateGroups.count,
            duplicateCopyCount: duplicateGroups.reduce(0) { $0 + $1.members.count - 1 },
            duplicateLogicalBytes: duplicateGroups.reduce(Int64(0)) { $0 + $1.duplicateLogicalBytes },
            safelyActionableCount: safe.count, safelyActionableBytes: safe.reduce(Int64(0)) { $0 + $1.0.size },
            protectedDuplicateCount: members.filter { $0.1.safety == .preserveCollectionStructure || $0.1.safety == .preserveBackupGeneration }.count,
            requiresReviewCount: members.filter { $0.1.safety == .requiresReview }.count, unverifiedCount: report.unverified.count,
            scanErrorCount: report.errors.count, cancelled: report.cancelled)
    }
}
