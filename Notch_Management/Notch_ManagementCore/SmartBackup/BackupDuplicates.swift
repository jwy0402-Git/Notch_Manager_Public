import Foundation

// MARK: - Smart Backup 통합 중복 분석 (v0.1.3 B7, 지시서 §6)
//
// 백업 전 검사(Mode A)와 기존 저장소 검사(Mode B)가 같은 엔진을 쓴다. 해시는 `BackupHasher` 하나(캐시·변경 감지 포함).
// 순서: 같은 실제 파일 묶기(TYPE 1, 해시 없음) → 크기 후보(크기가 유일한 파일은 해시하지 않음 — TYPE 4 비교만 예외)
//       → 제한된 동시 읽기로 SHA-256 → 내용 그룹(TYPE 2·3·4·5) → 이름 충돌(TYPE 6) → 확인 불가(TYPE 7, 그룹에 넣지 않음) → 정리 안전 분류.
// 계약 해석(BackupContracts.swift를 바꾸지 않고 정한 것):
// - `fileCount`·`totalBytes`는 논리 항목 기준(같은 파일을 두 번 고르면 두 번 센다).
// - 해시하지 않은 TYPE 1 그룹(크기가 유일한 실제 파일을 여러 번 고름)은 `sha256 == ""`(식별자로 증명, 내용 미확인), id = "ref:<dev:ino 또는 경로>".
// - 대상에만 같은 사본이 있는 TYPE 4는 구성원 1명 그룹(`duplicateLogicalBytes == 0`), id = "sha:<SHA-256>".
// - 0바이트 파일은 내용 그룹에 넣지 않는다(정리해도 공간이 없고 자리표시 파일이 많다) — 고유 콘텐츠로는 1개로 센다.

nonisolated enum DuplicateAnalysisMode: Hashable, Sendable {
    /// 백업 전 검사 — 정리하지 않는다(안전 분류는 정보용).
    case preBackup
    /// 기존 저장소 검사. managed = 매니페스트가 있는 Smart Backup 루트(검사 루트 = 백업 루트).
    case storageAudit(managed: Bool)
}

/// 매니페스트의 추적 객체(관리형 검사) — objectID → 정보.
nonisolated struct DuplicateTrackedObject: Hashable, Sendable {
    /// 매니페스트에 기록된 SHA-256(검사에서 새로 계산한 값과 같아야 "검증된 사본"이다).
    var sha256: String
    /// 이 객체를 가리키는 세대 순번들.
    var generations: [Int]
    /// 이 객체가 채우는 논리 경로들.
    var logicalPaths: [String]
    /// 모음 트리 안의 경로들(백업 루트 기준) — 검사 항목의 relativePath가 여기 있으면 모음 구조 보존.
    var collectionPaths: [String]
    /// 백업 루트 기준 실제 경로. 있으면 objectID 없는 검사 항목(열거 결과)을 relativePath로 이어 붙인다.
    var physicalPath: String? = nil
}

nonisolated struct DuplicateAnalysisProgress: Hashable, Sendable {
    nonisolated enum Phase: String, Hashable, Sendable { case enumerating, grouping, hashing, classifying, done }
    var phase: Phase
    var completedFiles: Int
    /// 0 = 아직 모름(열거 중).
    var totalFiles: Int
    var completedBytes: Int64
    var totalBytes: Int64
}

nonisolated struct DuplicateAnalysisContext: Sendable {
    var mode: DuplicateAnalysisMode
    var rootPath: String
    /// objectID → 추적 정보(관리형 검사).
    var trackedObjects: [String: DuplicateTrackedObject] = [:]
    /// TYPE 4 — 대상의 논리 경로 → 검증된 SHA-256. 검사 항목의 `relativePath`(논리 경로)로 찾는다.
    var existingDestination: [String: String] = [:]
    /// 신뢰 캐시 사용(정리 실행 직전 재검증은 false).
    var useCache = true
    /// 열거 결과(analyze 단독 호출일 때 호출자가 넘긴다 — `audit`은 자동).
    var folderCount = 0
    var scanErrors: [DuplicateScanError] = []
    var reportID = UUID().uuidString
    var startedAt: Date? = nil

    var isManagedAudit: Bool { mode == .storageAudit(managed: true) }
}

// MARK: 분석기

nonisolated enum DuplicateAnalyzer {
    /// 동시 읽기 상한(HDD 탐색 부하 방지 — 무제한 병렬 해시 금지).
    static let maxConcurrentReadsLimit = 8

    /// 검사 루트를 열거하고 분석한다(Mode B 편의 함수 — 열거 오류·폴더 수·중단을 보고서에 합친다).
    static func audit(root: URL, context: DuplicateAnalysisContext, hasher: BackupHasher, maxConcurrentReads: Int = 1,
                      progress: @Sendable (DuplicateAnalysisProgress) -> Void = { _ in },
                      cancelled: @Sendable () -> Bool = { false }) -> DuplicateScanReport {
        var context = context
        context.startedAt = context.startedAt ?? Date()
        let scan = BackupTreeScanner.scan(root: root, cancelled: cancelled, progress: progress)
        context.folderCount = scan.folderCount
        context.scanErrors += scan.errors
        return analyze(items: scan.items, context: context, hasher: hasher, maxConcurrentReads: maxConcurrentReads,
                       progress: progress, cancelled: cancelled)
    }

    static func analyze(items input: [DuplicateScanItem], context: DuplicateAnalysisContext, hasher: BackupHasher,
                        maxConcurrentReads: Int = 1,
                        progress: @Sendable (DuplicateAnalysisProgress) -> Void = { _ in },
                        cancelled: @Sendable () -> Bool = { false }) -> DuplicateScanReport {
        let startedAt = context.startedAt ?? Date()
        let items = context.isManagedAudit ? attachTracked(input, context.trackedObjects) : input
        let totalBytes = items.reduce(Int64(0)) { $0 + $1.size }
        progress(DuplicateAnalysisProgress(phase: .grouping, completedFiles: 0, totalFiles: items.count, completedBytes: 0, totalBytes: totalBytes))

        // 1) 같은 실제 파일(TYPE 1) — 식별자 또는 같은 경로. 해시는 실제 파일당 한 번만.
        let physicals = partition(items)
        // 2) 크기 후보. 크기가 유일한 파일은 해시하지 않는다(대상 비교가 필요한 TYPE 4만 예외).
        var sizeCount: [Int64: Int] = [:]
        for p in physicals where p.size > 0 { sizeCount[p.size, default: 0] += 1 }
        let destination = context.existingDestination
        let order = physicals.indices.filter { index in
            let p = physicals[index]
            guard p.size > 0 else { return false }
            return (sizeCount[p.size] ?? 0) >= 2 || (!destination.isEmpty && p.refs.contains { destination[items[$0].relativePath] != nil })
        }.sorted { items[physicals[$0].rep].path < items[physicals[$1].rep].path }  // 폴더 순서로 읽는다(HDD 탐색 감소)

        // 3) 해시(제한된 동시 읽기).
        let outcomes = hashCandidates(order: order, physicals: physicals, items: items, useCache: context.useCache, hasher: hasher,
                                      workers: max(1, min(maxConcurrentReads, maxConcurrentReadsLimit)), progress: progress, cancelled: cancelled)
        progress(DuplicateAnalysisProgress(phase: .classifying, completedFiles: order.count, totalFiles: order.count, completedBytes: 0, totalBytes: 0))

        // 4) 내용 그룹 · 확인 불가.
        var byHash: [String: [Int]] = [:]
        var failed: [(Int, BackupHashError)] = []
        var wasCancelled = context.scanErrors.contains { $0.reason == "cancelled" }
        for index in physicals.indices {
            switch outcomes[index] {
            case .hashed(let sha)?: byHash[sha, default: []].append(index)
            case .failed(let error)?:
                if error == .cancelled { wasCancelled = true }
                failed.append((index, error))
            case nil: break
            }
        }
        var groups: [DuplicateGroup] = []
        for (sha, members) in byHash {
            let refs = members.flatMap { physicals[$0].refs }.map { items[$0] }
            let destinationMatch = refs.contains { destination[$0.relativePath] == sha }
            guard members.count >= 2 || refs.count >= 2 || destinationMatch else { continue }
            groups.append(makeGroup(id: "sha:" + sha, sha: sha, size: physicals[members[0]].size, refs: refs,
                                    physicalCount: members.count, context: context))
        }
        // 해시하지 않은 TYPE 1(같은 실제 파일을 여러 번 고름, 크기 유일): 계약 결정 — `sha256 == ""`(식별자로 증명, 내용 미확인).
        // 소비자는 빈 SHA 그룹을 내용 검증 근거로 쓰지 않는다(정리 안전 분류는 이 그룹에 SAFE_CANDIDATE를 주지 않는다).
        for index in physicals.indices where outcomes[index] == nil && physicals[index].refs.count >= 2 {
            let p = physicals[index]
            let rep = items[p.rep]
            groups.append(makeGroup(id: "ref:" + (rep.fileIdentity ?? rep.path), sha: "", size: p.size,
                                    refs: p.refs.map { items[$0] }, physicalCount: 1, context: context))
        }
        groups.sort { $0.duplicateLogicalBytes != $1.duplicateLogicalBytes ? $0.duplicateLogicalBytes > $1.duplicateLogicalBytes : $0.id < $1.id }

        var unverifiedItem = [Bool](repeating: false, count: items.count)
        var unverified: [DuplicateScanItem] = []
        var errors = context.scanErrors
        for (index, error) in failed {
            for ref in physicals[index].refs { unverifiedItem[ref] = true; unverified.append(items[ref]) }
            if error != .cancelled { errors.append(DuplicateScanError(path: items[physicals[index].rep].path, reason: error.reason)) }
        }
        unverified.sort { $0.relativePath < $1.relativePath }

        // 5) 이름 충돌(TYPE 6) — 크기가 다르면 해시 없이 다른 내용, 같으면 해시 비교. 확인 불가 항목은 뺀다.
        let collisions = filenameCollisions(items: items, physicals: physicals, outcomes: outcomes, excluded: unverifiedItem)

        let emptyContent = physicals.contains { $0.size == 0 } ? 1 : 0
        let uniqueUnhashed = physicals.indices.filter { physicals[$0].size > 0 && outcomes[$0] == nil }.count
        progress(DuplicateAnalysisProgress(phase: .done, completedFiles: items.count, totalFiles: items.count, completedBytes: totalBytes, totalBytes: totalBytes))
        return DuplicateScanReport(id: context.reportID, rootPath: context.rootPath, managed: context.isManagedAudit, startedAt: startedAt,
                                   completedAt: Date(), fileCount: items.count, folderCount: context.folderCount, totalBytes: totalBytes,
                                   uniqueContentCount: byHash.count + uniqueUnhashed + emptyContent, groups: groups,
                                   filenameCollisions: collisions, unverified: unverified, errors: errors, cancelled: wasCancelled)
    }

    // MARK: 그룹 종류

    /// 그룹 구성원(논리 항목들)에서 종류를 정한다 — `DuplicateKind.allCases` 순서.
    static func kinds(refs: [DuplicateScanItem], physicalCount: Int, sha: String, existingDestination: [String: String]) -> [DuplicateKind] {
        var kinds: Set<DuplicateKind> = []
        if refs.count > physicalCount { kinds.insert(.sameSourceReference) }
        if physicalCount >= 2 { kinds.insert(.sameContentDifferentPath) }
        if Set(refs.flatMap(collectionKeys)).count >= 2 { kinds.insert(.duplicateCollectionMembership) }
        if !sha.isEmpty, refs.contains(where: { existingDestination[$0.relativePath] == sha }) { kinds.insert(.existingDestinationCopy) }
        if Set(refs.filter { !$0.generations.isEmpty }.map { Set($0.generations) }).count >= 2 { kinds.insert(.crossGeneration) }
        return DuplicateKind.allCases.filter(kinds.contains)
    }

    /// TYPE 3 판정용 모음 키: 항목을 배치한 모음(collectionIDs의 첫 값 — 뒤는 같은 사본이 속한 조상 모음이라 "다른 모음"이 아니다),
    /// 없으면(열거 결과) 모음 트리 안의 부모 폴더 경로.
    static func collectionKeys(_ item: DuplicateScanItem) -> [String] {
        if let placed = item.collectionIDs.first { return [placed] }
        let prefix = BackupLayout.collectionsFolder + "/"
        guard item.relativePath.hasPrefix(prefix), let slash = item.relativePath.lastIndex(of: "/") else { return [] }
        let folder = String(item.relativePath[..<slash])
        return folder.count > prefix.count - 1 ? ["folder:" + folder] : []
    }

    // MARK: 내부

    private struct Physical: Sendable {
        var rep: Int
        var refs: [Int]
        var size: Int64
    }

    private enum HashOutcome: Equatable, Sendable {
        case hashed(String)
        case failed(BackupHashError)
    }

    private static func makeGroup(id: String, sha: String, size: Int64, refs: [DuplicateScanItem], physicalCount: Int,
                                  context: DuplicateAnalysisContext) -> DuplicateGroup {
        DuplicateGroup(id: id, sha256: sha, size: size,
                       kinds: kinds(refs: refs, physicalCount: physicalCount, sha: sha, existingDestination: context.existingDestination),
                       members: DuplicateSafetyClassifier.classify(refs, sha256: sha, mode: context.mode, trackedObjects: context.trackedObjects))
    }

    /// 관리형 검사: objectID 없는 열거 항목을 추적 객체의 physicalPath(= relativePath)로 이어 붙인다.
    private static func attachTracked(_ items: [DuplicateScanItem], _ tracked: [String: DuplicateTrackedObject]) -> [DuplicateScanItem] {
        var byPath: [String: String] = [:]
        for (objectID, object) in tracked { if let path = object.physicalPath { byPath[path] = objectID } }
        guard !byPath.isEmpty else { return items }
        return items.map { item in
            guard item.objectID == nil, let objectID = byPath[item.relativePath], let object = tracked[objectID] else { return item }
            var item = item
            item.objectID = objectID
            if item.generations.isEmpty { item.generations = object.generations.sorted() }
            return item
        }
    }

    /// 식별자(dev:ino + 크기 + 수정 시각) 또는 같은 경로로 묶는다(union-find). 대표 = 처음 나온 항목. 경로는 문자열 그대로 비교한다
    /// (Swift `String`은 정규 등가 비교라 NFC/NFD가 같다 — 파일 입출력 없음).
    private static func partition(_ items: [DuplicateScanItem]) -> [Physical] {
        var parent = Array(items.indices)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
        }
        var byIdentity: [String: Int] = [:]
        var byPath: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            // FAT32·exFAT(FSKit 포함)는 dev:ino 고유성을 보장하지 않는다 — 진짜 하드 링크는 크기·수정 시각도 같으므로 셋이 모두 같을 때만 묶는다.
            if let identity = item.fileIdentity {
                let key = "\(identity)|\(item.size)|\(item.modifiedNs)"
                if let other = byIdentity[key] { union(index, other) } else { byIdentity[key] = index }
            }
            if let other = byPath[item.path] { union(index, other) } else { byPath[item.path] = index }
        }
        var physicalOfRoot: [Int: Int] = [:]
        var physicals: [Physical] = []
        for index in items.indices {
            let root = find(index)
            if let p = physicalOfRoot[root] { physicals[p].refs.append(index); continue }
            physicalOfRoot[root] = physicals.count
            physicals.append(Physical(rep: index, refs: [index], size: items[index].size))
        }
        return physicals
    }

    /// 작업자 수만큼만 동시에 읽는다(concurrentPerform 반복 수 = 작업자 수, 각자 공용 커서에서 다음 파일을 가져감).
    private static func hashCandidates(order: [Int], physicals: [Physical], items: [DuplicateScanItem], useCache: Bool, hasher: BackupHasher,
                                       workers: Int, progress: @Sendable (DuplicateAnalysisProgress) -> Void,
                                       cancelled: @Sendable () -> Bool) -> [HashOutcome?] {
        let run = HashRun(order: order, slots: physicals.count, totalBytes: order.reduce(Int64(0)) { $0 + physicals[$1].size })
        DispatchQueue.concurrentPerform(iterations: min(workers, max(1, order.count))) { _ in
            while let index = run.next() {
                let p = physicals[index]
                let rep = items[p.rep]
                let outcome: HashOutcome
                if cancelled() {
                    outcome = .failed(.cancelled)
                } else {
                    do {
                        let fingerprint = BackupSourceFingerprint(size: rep.size, modifiedNs: rep.modifiedNs, fileIdentity: rep.fileIdentity)
                        outcome = .hashed(try hasher.sha256(path: rep.path, fingerprint: fingerprint, useCache: useCache, cancelled: cancelled))
                    } catch let error as BackupHashError {
                        outcome = .failed(error)
                    } catch {
                        outcome = .failed(.unreadable(path: rep.path, detail: String(describing: error)))
                    }
                }
                run.finish(index, outcome, size: p.size, report: progress)
            }
        }
        return run.outcomes
    }

    private final class HashRun: @unchecked Sendable {
        private let lock = NSLock()
        private let order: [Int]
        private let totalBytes: Int64
        private var cursor = 0
        private var completed = 0
        private var completedBytes: Int64 = 0
        private(set) var outcomes: [HashOutcome?]

        init(order: [Int], slots: Int, totalBytes: Int64) {
            self.order = order
            self.totalBytes = totalBytes
            outcomes = Array(repeating: nil, count: slots)
        }

        func next() -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard cursor < order.count else { return nil }
            cursor += 1
            return order[cursor - 1]
        }

        /// 진행 보고도 잠금 안에서 — 여러 작업자여도 값이 거꾸로 가지 않는다.
        func finish(_ index: Int, _ outcome: HashOutcome, size: Int64, report: (DuplicateAnalysisProgress) -> Void) {
            lock.lock(); defer { lock.unlock() }
            outcomes[index] = outcome
            completed += 1
            completedBytes += size
            report(DuplicateAnalysisProgress(phase: .hashing, completedFiles: completed, totalFiles: order.count,
                                             completedBytes: completedBytes, totalBytes: totalBytes))
        }
    }

    /// 같은 이름(NFC·대소문자 무시 — 세 파일시스템 모두 대소문자 무시)인데 내용이 둘 이상인 묶음.
    /// 내용 키: 해시했으면 SHA, 0바이트면 "empty", 해시 안 함(크기 유일)이면 실제 파일 번호(다른 모든 파일과 내용이 다름).
    private static func filenameCollisions(items: [DuplicateScanItem], physicals: [Physical], outcomes: [HashOutcome?],
                                           excluded: [Bool]) -> [[DuplicateScanItem]] {
        var physicalOf = [Int](repeating: 0, count: items.count)
        for (p, physical) in physicals.enumerated() { for ref in physical.refs { physicalOf[ref] = p } }
        var byName: [String: [Int]] = [:]
        for (index, item) in items.enumerated() where !excluded[index] {
            let source = item.relativePath.isEmpty ? item.path : item.relativePath
            let name = source.split(separator: "/").last.map(String.init) ?? source
            byName[name.lowercased(), default: []].append(index)
        }
        var result: [[DuplicateScanItem]] = []
        for indices in byName.values where indices.count >= 2 {
            let contents = Set(indices.map { index -> String in
                let p = physicalOf[index]
                if case .hashed(let sha)? = outcomes[p] { return "sha:" + sha }
                return physicals[p].size == 0 ? "empty" : "physical:\(p)"
            })
            guard contents.count >= 2 else { continue }
            result.append(indices.map { items[$0] }.sorted { $0.relativePath < $1.relativePath })
        }
        return result.sorted { ($0.first?.relativePath ?? "") < ($1.first?.relativePath ?? "") }
    }
}

// MARK: 정리 안전 분류(순수 함수)

nonisolated enum DuplicateSafetyClassifier {
    /// 그룹 밖 항목: 확인됐으면 NOT_DUPLICATE, 확인 불가(TYPE 7)면 UNVERIFIED.
    static func ungroupedSafety(verified: Bool) -> CleanupSafety { verified ? .notDuplicate : .unverified }

    /// 한 그룹의 구성원 분류. 결과는 남길 사본 순위대로이며, 남길 사본(keepRecommended)이 최소 하나 있다.
    /// - preBackup: 정보용 — 다른 사본이 없으면 NOT_DUPLICATE, 있으면 REQUIRES_REVIEW. 백업 전 검사는 아무것도 정리하지 않으므로 모두 남긴다.
    /// - 관리 안 된 저장소: 모두 REQUIRES_REVIEW, 남길 사본 하나(얕은 경로 → 오래된 수정 시각 → 경로).
    /// - 관리형 저장소: 추적 객체가 모음 트리 안(`Collections/` 또는 collectionPaths)이면 PRESERVE_COLLECTION_STRUCTURE,
    ///   아니고 세대가 가리키면 PRESERVE_BACKUP_GENERATION(모든 추적 객체는 어떤 세대가 가리키므로 모음 판정을 먼저 한다).
    ///   매니페스트가 모르는 파일은 같은 그룹에 "검증된 보존 추적 사본"(새로 계산한 SHA = 매니페스트 SHA)이 있을 때만 SAFE_CANDIDATE.
    static func classify(_ items: [DuplicateScanItem], sha256: String, mode: DuplicateAnalysisMode,
                         trackedObjects: [String: DuplicateTrackedObject] = [:]) -> [DuplicateMember] {
        let ranked = items.sorted(by: keepPrecedes)
        if ranked.count <= 1 {
            return ranked.map { DuplicateMember(item: $0, safety: .notDuplicate, keepRecommended: true, reason: "다른 사본 없음(정보)") }
        }
        switch mode {
        case .preBackup:
            return ranked.map {
                DuplicateMember(item: $0, safety: .requiresReview, keepRecommended: true, reason: "백업 전 검사(정보용) — 같은 내용이 여러 항목에 있음, 정리하지 않음")
            }
        case .storageAudit(managed: false):
            return ranked.enumerated().map { offset, item in
                DuplicateMember(item: item, safety: .requiresReview, keepRecommended: offset == 0,
                                reason: offset == 0 ? "관리 안 된 저장소 — 확인 필요(남길 사본으로 권장)" : "관리 안 된 저장소 — 확인 필요")
            }
        case .storageAudit(managed: true):
            var members = ranked.map { managedMember($0, ranked: ranked, sha256: sha256, tracked: trackedObjects) }
            if !members.contains(where: \.keepRecommended),
               let index = members.firstIndex(where: { $0.safety != .safeCandidate }) ?? members.indices.first {
                members[index].keepRecommended = true
            }
            return members
        }
    }

    /// 남길 사본 순위: 경로 깊이가 얕은 것 → 수정 시각이 오래된 것 → 경로.
    static func keepPrecedes(_ a: DuplicateScanItem, _ b: DuplicateScanItem) -> Bool {
        let da = depth(a), db = depth(b)
        if da != db { return da < db }
        if a.modifiedNs != b.modifiedNs { return a.modifiedNs < b.modifiedNs }
        if a.relativePath != b.relativePath { return a.relativePath < b.relativePath }
        return a.path < b.path
    }

    static func isInCollectionTree(_ item: DuplicateScanItem, tracked: DuplicateTrackedObject?) -> Bool {
        item.relativePath.hasPrefix(BackupLayout.collectionsFolder + "/") || (tracked?.collectionPaths.contains(item.relativePath) ?? false)
    }

    private static func depth(_ item: DuplicateScanItem) -> Int {
        (item.relativePath.isEmpty ? item.path : item.relativePath).reduce(0) { $1 == "/" ? $0 + 1 : $0 }
    }

    /// 추적 객체이면서 보존 대상(모음 트리 또는 세대)이고 내용이 매니페스트와 같은가.
    private static func preservedTrackedCopy(_ item: DuplicateScanItem, sha256: String, tracked: [String: DuplicateTrackedObject]) -> Bool {
        guard !sha256.isEmpty, let objectID = item.objectID, let object = tracked[objectID], object.sha256 == sha256 else { return false }
        return isInCollectionTree(item, tracked: object) || !(item.generations.isEmpty && object.generations.isEmpty)
    }

    private static func managedMember(_ item: DuplicateScanItem, ranked: [DuplicateScanItem], sha256: String,
                                      tracked: [String: DuplicateTrackedObject]) -> DuplicateMember {
        if let objectID = item.objectID {
            guard let object = tracked[objectID] else {
                return DuplicateMember(item: item, safety: .requiresReview, keepRecommended: false, reason: "매니페스트에 없는 객체 id(\(objectID)) — 확인 필요")
            }
            if !sha256.isEmpty && object.sha256 != sha256 {
                return DuplicateMember(item: item, safety: .requiresReview, keepRecommended: false, reason: "매니페스트 기록과 실제 내용이 다름(손상 의심) — 확인 필요")
            }
            if isInCollectionTree(item, tracked: object) {
                return DuplicateMember(item: item, safety: .preserveCollectionStructure, keepRecommended: true, reason: "모음 구조 보존 — 추적 객체 \(objectID)")
            }
            let generations = Set(item.generations + object.generations).sorted()
            if !generations.isEmpty {
                return DuplicateMember(item: item, safety: .preserveBackupGeneration, keepRecommended: true,
                                       reason: "백업 세대 보존 — 세대 \(generations.map(String.init).joined(separator: ", "))")
            }
            return DuplicateMember(item: item, safety: .requiresReview, keepRecommended: false, reason: "추적 객체이지만 어느 세대도 가리키지 않음 — 확인 필요")
        }
        if let anchor = ranked.first(where: { $0.path != item.path && preservedTrackedCopy($0, sha256: sha256, tracked: tracked) }) {
            return DuplicateMember(item: item, safety: .safeCandidate, keepRecommended: false,
                                   reason: "매니페스트가 모르는 파일 — 같은 내용(SHA-256 검증)이 추적 객체 \(anchor.objectID ?? "")로 남아 있음: \(anchor.relativePath)")
        }
        return DuplicateMember(item: item, safety: .requiresReview, keepRecommended: false,
                               reason: sha256.isEmpty ? "같은 실제 파일(하드 링크) — 내용 미확인, 확인 필요" : "매니페스트가 모르는 파일 — 검증된 추적 사본 없음, 확인 필요")
    }
}
