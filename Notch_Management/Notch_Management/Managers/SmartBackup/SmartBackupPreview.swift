import Foundation

// MARK: - 백업 전 미리보기 수치(지시서 §7·§7.1)
//
// 두 축을 섞어 더하지 않는다.
//   계획 축(논리 항목 기준, 서로 겹치지 않음): 새 파일 + 변경 + 기존 백업과 동일(재사용) + 복구 + 건너뜀 = 논리 항목.
//   중복 축(포함 관계): 고유 콘텐츠 ≤ 고유 원본 파일 ≤ 논리 항목.
//     같은 원본 중복 참조(TYPE 1) = 논리 항목 − 고유 원본 파일(같은 실제 파일을 여러 위치에 고른 추가 참조 수).
//     다른 경로 같은 내용(TYPE 2) = 내용 그룹마다 (실제 파일 수 − 1)의 합(남는 한 개를 뺀 추가 실제 파일 수).
//   확인 불가 = 스냅샷에서 뺀 원본(논리 항목이 아님) + 해시하지 못한 논리 항목 — 따로 센다.
//   예상 기록 용량 = 계획의 복사 바이트 − "변경됨이지만 내용이 대상과 같은"(TYPE 4, 실행 때 재사용) 항목 바이트.

nonisolated struct BackupPreviewSummary: Equatable, Sendable {
    // 계획 축
    var logicalEntries: Int
    var newFiles: Int
    var changedFiles: Int
    /// 변경됨 중 내용이 대상의 같은 경로와 같은 것(실행 때 다시 복사하지 않음 — 변경 수에 포함).
    var changedSameContent: Int
    var alreadyBackedUp: Int
    var repairFiles: Int
    var skippedFiles: Int
    var skippedReasons: [String: Int]
    // 중복 축
    var uniqueSourceFiles: Int
    var uniqueContent: Int
    var duplicateContentGroups: Int
    var duplicateReferences: Int
    var sameContentDifferentPath: Int
    /// 같은 내용이 여러 그룹에 걸친 바이트(남는 한 개 제외) — 정보용, 실제 절감 용량이 아니다(모음별 사본은 의도된 것).
    var duplicateLogicalBytes: Int64
    var filenameCollisionGroups: Int
    // 확인 불가
    var excludedSources: Int
    var excludedReasons: [String: Int]
    var unverifiedEntries: Int
    // 용량
    var totalLogicalBytes: Int64
    var estimatedBytesToWrite: Int64
    var plannedBytesToWrite: Int64
    var destinationFreeBytes: Int64?
    var verificationFiles: Int
    var verificationBytes: Int64

    var inaccessible: Int { excludedSources + unverifiedEntries }
    var expectedCopies: Int { newFiles + changedFiles - changedSameContent + repairFiles }
    /// 계획 축 합계가 논리 항목과 같은지(화면·시험의 일관성 확인).
    var planAxisConsistent: Bool { newFiles + changedFiles + alreadyBackedUp + repairFiles + skippedFiles == logicalEntries }

    /// 같은 실제 파일 판단 키 — 분석기와 같은 규칙(식별자 + 크기 + 수정 시각, 없으면 경로).
    static func physicalKey(path: String, fileIdentity: String?, size: Int64, modifiedNs: Int64) -> String {
        if let fileIdentity { return "id:\(fileIdentity)|\(size)|\(modifiedNs)" }
        return "path:" + path
    }

    static func make(snapshot: BackupSourceSnapshot, plan: BackupPlan, report: DuplicateScanReport) -> BackupPreviewSummary {
        let items = snapshot.items
        let uniqueSources = Set(items.map { physicalKey(path: $0.sourcePath, fileIdentity: $0.fingerprint.fileIdentity,
                                                         size: $0.fingerprint.size, modifiedNs: $0.fingerprint.modifiedNs) }).count
        let contentGroups = report.groups.filter { !$0.sha256.isEmpty }
        var sameContentExtra = 0
        var duplicateGroups = 0
        var duplicateBytes: Int64 = 0
        for group in contentGroups {
            let physical = Set(group.members.map { physicalKey(path: $0.item.path, fileIdentity: $0.item.fileIdentity,
                                                                size: $0.item.size, modifiedNs: $0.item.modifiedNs) }).count
            if physical >= 2 { sameContentExtra += physical - 1 }
            if group.members.count >= 2 {
                duplicateGroups += 1
                duplicateBytes += group.duplicateLogicalBytes
            }
        }
        // TYPE 4: 대상의 같은 논리 경로에 같은 내용 — 계획이 "변경"으로 본 항목 중 실행 때 재사용될 것.
        var changedPaths: [String: Int64] = [:]
        var skippedReasons: [String: Int] = [:]
        for planned in plan.items {
            switch planned.action {
            case .copyChanged: changedPaths[planned.item.logicalPath] = planned.item.fingerprint.size
            case .skipped(let reason): skippedReasons[reason, default: 0] += 1
            default: break
            }
        }
        var sameContentPaths = Set<String>()
        for group in contentGroups where group.kinds.contains(.existingDestinationCopy) {
            for member in group.members where changedPaths[member.item.relativePath] != nil { sameContentPaths.insert(member.item.relativePath) }
        }
        let sameContentBytes = sameContentPaths.reduce(Int64(0)) { $0 + (changedPaths[$1] ?? 0) }
        var excludedReasons: [String: Int] = [:]
        for e in snapshot.excluded { excludedReasons[e.reason, default: 0] += 1 }
        let estimated = max(0, plan.bytesToWrite - sameContentBytes)
        return BackupPreviewSummary(
            logicalEntries: items.count, newFiles: plan.newCount, changedFiles: plan.changedCount, changedSameContent: sameContentPaths.count,
            alreadyBackedUp: plan.reuseCount, repairFiles: plan.repairCount, skippedFiles: plan.skippedCount, skippedReasons: skippedReasons,
            uniqueSourceFiles: uniqueSources, uniqueContent: min(report.uniqueContentCount, uniqueSources), duplicateContentGroups: duplicateGroups,
            duplicateReferences: max(0, items.count - uniqueSources), sameContentDifferentPath: sameContentExtra, duplicateLogicalBytes: duplicateBytes,
            filenameCollisionGroups: report.filenameCollisions.count, excludedSources: snapshot.excluded.count, excludedReasons: excludedReasons,
            unverifiedEntries: report.unverified.count, totalLogicalBytes: items.reduce(Int64(0)) { $0 + $1.fingerprint.size },
            estimatedBytesToWrite: estimated, plannedBytesToWrite: plan.bytesToWrite, destinationFreeBytes: plan.availableBytes,
            verificationFiles: plan.newCount + plan.changedCount - sameContentPaths.count + plan.repairCount, verificationBytes: estimated)
    }
}

// MARK: - 백업 전 분석 입력(스냅샷 → 중복 검사 항목, 대상 최신 세대 → TYPE 4 사전)

nonisolated enum BackupPreAnalysis {
    /// 스냅샷 항목 → 검사 항목(relativePath = 논리 경로 — TYPE 4 사전과 같은 키).
    static func scanItems(_ snapshot: BackupSourceSnapshot) -> [DuplicateScanItem] {
        snapshot.items.enumerated().map { index, item in
            DuplicateScanItem(id: "\(index)", path: item.sourcePath, relativePath: item.logicalPath, size: item.fingerprint.size,
                              modifiedNs: item.fingerprint.modifiedNs, fileIdentity: item.fingerprint.fileIdentity,
                              collectionIDs: item.collectionIDs, sourceRecordID: item.sourceRecordID)
        }
    }

    /// 논리 경로 → (지금 있는) 객체 SHA-256 — 모든 세대를 겹친 가장 최근 항목(엔진 계획과 같은 규칙: 일부 세대가 앞선 항목을 가리지 않는다).
    /// 매니페스트가 없으면 빈 사전(첫 백업).
    static func existingDestination(root: URL) -> [String: String] {
        guard let manifest = try? BackupManifestStore.load(root: root)?.manifest else { return [:] }
        var map: [String: String] = [:]
        for entry in BackupEngine.latestEntries(root: root, manifest: manifest).values {
            guard let object = manifest.objects[entry.objectID], object.state == .present else { continue }
            map[entry.logicalPath] = object.sha256
        }
        return map
    }

    /// 재사용 항목은 세대에 기록된 SHA-256을 신뢰 캐시로 미리 넣는다(같은 경로·크기·시각·식별자) — 바뀌지 않은 원본을 다시 읽지 않는다.
    static func seededHashes(plan: BackupPlan, root: URL) -> [BackupHashCacheKey: String] {
        guard let manifest = try? BackupManifestStore.load(root: root)?.manifest else { return [:] }
        var seeded: [BackupHashCacheKey: String] = [:]
        for planned in plan.items {
            guard case .reuse(let objectID) = planned.action, let object = manifest.objects[objectID] else { continue }
            let fp = planned.item.fingerprint
            seeded[BackupHashCacheKey(path: planned.item.sourcePath, size: fp.size, modifiedNs: fp.modifiedNs, fileIdentity: fp.fileIdentity)] = object.sha256
        }
        return seeded
    }

    /// 실행 직전 비교 — 논리 경로·원본 경로·지문·제외 목록이 모두 같으면 같은 스냅샷.
    static func sameSources(_ a: BackupSourceSnapshot, _ b: BackupSourceSnapshot) -> Bool {
        func key(_ s: BackupSourceSnapshot) -> [String] {
            s.items.map { "\($0.logicalPath)\u{1}\($0.sourcePath)\u{1}\($0.fingerprint.size)\u{1}\($0.fingerprint.modifiedNs)\u{1}\($0.fingerprint.fileIdentity ?? "")" }.sorted()
        }
        func excluded(_ s: BackupSourceSnapshot) -> [String] { s.excluded.map { "\($0.path)\u{1}\($0.reason)" }.sorted() }
        return key(a) == key(b) && excluded(a) == excluded(b) && a.emptyDirectories.sorted() == b.emptyDirectories.sorted()
    }

    /// 계획의 동작 분포가 같은지(대상 쪽 변화 — 사본 사라짐·다른 작업이 쓴 세대).
    static func samePlanShape(_ a: BackupPlan, _ b: BackupPlan) -> Bool {
        a.latestSequence == b.latestSequence && a.items.map(\.action) == b.items.map(\.action) && a.bytesToWrite == b.bytesToWrite
    }

    /// 겹침 검사용 원본 위치: 파일의 부모 폴더 + 선택한 실제 폴더의 뿌리(폴더 안 상대 경로를 뺀 경로). 중복 제거.
    static func overlapSources(_ snapshot: BackupSourceSnapshot, extra: [URL]) -> [URL] {
        var paths = Set<String>()
        for item in snapshot.items {
            let url = URL(fileURLWithPath: item.sourcePath)
            paths.insert(url.deletingLastPathComponent().path)
            if let rel = item.originalRelativePath, !rel.isEmpty {
                let depth = rel.split(separator: "/").count
                var root = url
                for _ in 0..<depth { root.deleteLastPathComponent() }
                paths.insert(root.path)
            }
        }
        for url in extra { paths.insert(url.path) }
        return paths.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
