import Foundation

// MARK: - Smart Archive — 폴더를 아는 세부 분류: 분석 · 후보 · 계획 · 적용 · 되돌리기 (v0.1.3 B9)
//
// B8까지 세부 분류는 "이 모음 폴더에 보관된 낱개 파일"만 후보로 삼고, 적용은 항상 하위 폴더로 옮기는 것이었다.
// 그래서 폴더 항목이 든 모음은 폴더 안 파일 수와 무관하게 "세부 분류할 후보가 없습니다"가 됐고, 보관 계획의 "이동 0"과 함께
// 아무 일도 할 수 없었다. B9:
//   1) 분석: 모음의 폴더 항목을 재귀로 읽어 안의 파일(중첩 항목)의 촬영일·위치·종류를 캐시한다(읽기 전용).
//   2) 후보: 낱개 파일 + 중첩 항목을 같은 엔진(`ArchiveSubgroupEngine`)에 넣는다 — 보관 여부와 무관.
//   3) 적용 방식 둘:
//        논리(기본)  — 파일을 옮기지 않고 세부 모음 소속만 만든다. 낱개 파일은 `collection_members`(저널 reassign),
//                      폴더 안 파일은 `nested_members`. 원본 경로·폴더 구조는 그대로다.
//        물리        — 낱개 파일은 B8의 하위 폴더 이동(저널·되돌리기). 폴더 안 파일은 폴더를 흩지 않으려고 이 방식에서도 논리 소속만 만든다.
//   4) 되돌리기: 적용 한 번(`classification_applications`)이 만든 관계만 되돌린다 — 그 전부터 있던 소속은 건드리지 않는다.
// 같은 분류를 다시 적용해도 소속이 늘지 않는다(이미 분류된 항목은 후보에서 빠지고, 소속 표의 기본 키가 중복을 막는다).

nonisolated enum ArchiveClassificationMode: String, Sendable, CaseIterable {
    /// 파일을 옮기지 않는다(원본 폴더 구조 보존).
    case logical
    /// 낱개 파일을 세부 폴더로 옮긴다.
    case physical

    var label: String { self == .logical ? "소속만 분류(파일 이동 없음)" : "세부 폴더로 옮기기" }
}

/// 분류 화면에 보일 항목 하나 — 낱개 파일(레코드) 또는 폴더 안 파일(중첩 항목).
nonisolated struct ArchiveClassificationItem: Equatable, Sendable, Identifiable {
    var id: String
    var fileName: String
    /// 지금 실제 경로(폴더 레코드의 현재 경로 + 상대 경로). 풀 수 없으면 nil.
    var path: String?
    var captureDate: Date?
    var captureSource: ArchiveCaptureSource = .unknown
    var kind: ArchiveFileKind = .other
    var size: Int64 = 0
    var folderID: String?
    var relativePath: String?
    /// "폴더/하위 폴더"(중첩 항목만).
    var sourceGroup: String?

    var isNested: Bool { folderID != nil }

    /// 날짜 근거 — 수정일을 촬영일로 쓰지 않는다.
    var dateEvidence: String {
        switch captureSource {
        case .exifWithOffset, .exifLocal, .quickTime: return "메타데이터 확인"
        case .filename: return "파일명에서 추출"
        case .unknown: return "날짜 확인 불가"
        }
    }
}

nonisolated struct ArchiveClassificationCounts: Equatable, Sendable {
    /// 모음의 최상위 항목(낱개 파일 + 폴더 항목).
    var topLevelItems = 0
    var rootFolders = 0
    var nestedFolders = 0
    /// 낱개 파일 + 폴더 안 파일(분석된 것).
    var physicalFiles = 0
    var nestedFiles = 0
    var eligible = 0
    var alreadyClassified = 0
    var excluded = 0
    var scanErrors = 0
    var missingDate = 0
    /// 내용이 같은 파일 묶음 수와 그 여분 사본 수(SHA-256 — 크기가 같은 파일만 비교). 지우거나 합치지 않는다.
    var duplicateGroups = 0
    var duplicateCopies = 0
    var unscannedFolders = 0
    var missingFolders = 0
    /// 낱개 파일인데 경로를 알 수 없는 것(사라짐).
    var missingFiles = 0
    /// 논리 소속은 있는데 원본을 찾을 수 없는 폴더 안 파일.
    var orphanedMembers = 0
}

nonisolated struct ArchiveClassificationFolder: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var path: String?
    var scan: ArchiveNestedScan
}

nonisolated struct ArchiveClassificationAnalysis: Equatable, Sendable {
    var suggestions: [ArchiveSubgroupSuggestion] = []
    var items: [String: ArchiveClassificationItem] = [:]
    var counts = ArchiveClassificationCounts()
    var folders: [ArchiveClassificationFolder] = []
    var existing: [ArchiveCollection] = []
    /// 제외한 항목과 사유(화면에는 앞부분만).
    var exclusions: [String: Int] = [:]

    /// 후보·추천이 없을 때의 설명(추천이 있으면 nil) — 화면이 빈 채로 끝나지 않게.
    var emptyReason: String? {
        guard suggestions.isEmpty else { return nil }
        if counts.topLevelItems == 0 { return "모음이 비어 있습니다." }
        var parts: [String] = []
        if counts.unscannedFolders > 0 { parts.append("폴더 \(counts.unscannedFolders)개는 아직 분석하지 않았습니다 — '분석'을 누르면 안의 파일을 읽습니다") }
        if counts.missingFolders > 0 { parts.append("폴더 \(counts.missingFolders)개를 기록된 위치에서 찾을 수 없습니다") }
        if counts.alreadyClassified > 0 { parts.append("이미 세부 모음에 있음 \(counts.alreadyClassified)개") }
        if counts.excluded > 0 { parts.append("제외 \(counts.excluded)개(숨김·링크·패키지 등)") }
        if counts.eligible > 0 { parts.append("후보 \(counts.eligible)개는 촬영일·위치·폴더·종류로 나눌 근거가 부족합니다(그룹 2개 이상이 되어야 추천)") }
        return parts.isEmpty ? "분류할 파일이 없습니다." : "지금 추천할 분류 방법이 없습니다 — " + parts.joined(separator: " · ")
    }
}

// MARK: - 분석(폴더 안 파일 읽기)

nonisolated struct ArchiveNestedAnalysisReport: Equatable, Sendable {
    var folders = 0
    var unchanged = 0
    var added = 0
    var modified = 0
    var missing = 0
    var excluded = 0
    var hashed = 0
    var cancelled = false
    var failedFolders = 0
}

nonisolated enum ArchiveNestedAnalyzer {
    struct Options: Sendable {
        /// 이 폴더 항목만(nil이면 모음의 폴더 전부).
        var folderIDs: Set<String>? = nil
        /// 실패·일부만 분석된 폴더만 다시.
        var failedOnly = false
        /// 캐시를 믿지 않고 전부 다시 읽는다.
        var full = false
        /// 크기가 같은 파일끼리 내용을 비교한다(SHA-256).
        var findDuplicates = true
        var cancelled: @Sendable () -> Bool = { false }
        var progress: @Sendable (_ done: Int, _ total: Int, _ folder: String) -> Void = { _, _, _ in }
        var extract: @Sendable (URL) async -> ArchiveMetadata = { await ArchiveMetadataExtractor.extract(from: $0) }
        var now: @Sendable () -> Date = { Date() }
    }

    /// 모음의 폴더 항목을 읽어 중첩 항목 캐시를 고친다. 크기·수정 시각이 같은 파일은 다시 읽지 않는다(증분).
    /// 파일시스템은 읽기만 한다. 폴더가 없으면 상태만 바꾸고 이전 분석 결과·소속은 그대로 둔다.
    @discardableResult
    static func analyze(collectionID: String, store: ArchiveStore, options: Options = Options()) async throws -> ArchiveNestedAnalysisReport {
        var report = ArchiveNestedAnalysisReport()
        var folders = try store.members(of: collectionID).filter(\.isDirectory)
        if let wanted = options.folderIDs { folders = folders.filter { wanted.contains($0.id) } }
        if options.failedOnly {
            let scans = try store.nestedScans(folderIDs: folders.map(\.id))
            folders = folders.filter { [.failed, .partial, .permissionRequired, .sourceMissing, .notScanned].contains(scans[$0.id]?.state ?? .notScanned) }
        }
        for folder in folders {
            if options.cancelled() { report.cancelled = true; break }
            report.folders += 1
            guard let root = folder.currentPath else {
                try store.setNestedScanState(folderID: folder.id, .sourceMissing)
                report.failedFolders += 1
                continue
            }
            try store.setNestedScanState(folderID: folder.id, .scanning)
            let listing = ArchiveNestedScanner.scan(root: root, cancelled: options.cancelled)
            if let state = listing.rootState {
                try store.setNestedScanState(folderID: folder.id, state, error: listing.rootError)
                report.failedFolders += 1
                continue
            }
            let cached = Dictionary(try store.nestedEntries(folderID: folder.id, includeExcluded: true).map { ($0.relativePath, $0) }, uniquingKeysWith: { a, _ in a })
            var entries: [ArchiveNestedEntry] = []
            var interrupted = listing.cancelled
            for (index, file) in listing.files.enumerated() {
                let old = cached[file.relativePath]
                let fresh = old.map { $0.exclusion == nil && $0.size == file.size && $0.modifiedNS == file.modifiedNS } ?? false
                if fresh, !options.full, let old {
                    entries.append(old)
                    report.unchanged += 1
                } else if interrupted || options.cancelled() {
                    interrupted = true
                    if let old, old.exclusion == nil { entries.append(old) }   // 읽지 못한 새 파일은 다음 분석에서
                } else {
                    let url = URL(fileURLWithPath: root).appendingPathComponent(file.relativePath)
                    let metadata = await options.extract(url)
                    entries.append(ArchiveNestedEntry(folderID: folder.id, relativePath: file.relativePath, size: file.size, modifiedNS: file.modifiedNS,
                                                      ext: (file.relativePath as NSString).pathExtension.lowercased(), captureDate: metadata.captureDate,
                                                      captureSource: metadata.captureSource,
                                                      latitude: metadata.hasGPS ? metadata.latitude : nil, longitude: metadata.hasGPS ? metadata.longitude : nil))
                    if old == nil || old?.exclusion != nil { report.added += 1 } else { report.modified += 1 }
                }
                options.progress(index + 1, listing.files.count, folder.fileName)
            }
            let present = Set(listing.files.map(\.relativePath))
            report.missing += cached.values.filter { $0.exclusion == nil && !present.contains($0.relativePath) }.count
            report.excluded += listing.excluded.count
            entries += listing.excluded.map { ArchiveNestedEntry(folderID: folder.id, relativePath: $0.relativePath, exclusion: $0.reason) }
            try store.replaceNestedEntries(folderID: folder.id, entries, now: options.now())
            let unreadable = listing.excluded.contains { $0.reason == .unreadable || $0.reason == .limit }
            try store.saveNestedScan(ArchiveNestedScan(
                folderID: folder.id, state: interrupted || unreadable ? .partial : .scanned, rootPath: root, fileCount: listing.files.count,
                folderCount: listing.folderCount, totalBytes: listing.files.reduce(0) { $0 + $1.size }, excludedCount: listing.excluded.count,
                error: interrupted ? "중단됨 — 다시 분석하면 이어서 읽습니다" : nil, scannedAt: options.now()))
            if interrupted { report.cancelled = true; break }
        }
        if options.findDuplicates, !report.cancelled {
            report.hashed = try hashSizeCollisions(collectionID: collectionID, store: store, cancelled: options.cancelled)
        }
        return report
    }

    /// 크기가 같은 파일이 둘 이상일 때만 내용 해시를 계산해 캐시한다(낱개 파일의 해시는 레코드에 이미 있다). 새로 계산한 수.
    static func hashSizeCollisions(collectionID: String, store: ArchiveStore, cancelled: () -> Bool = { false }) throws -> Int {
        let members = try store.members(of: collectionID)
        var bySize: [Int64: Int] = [:]
        for record in members where !record.isDirectory { bySize[record.size, default: 0] += 1 }
        var nested: [(root: String, entry: ArchiveNestedEntry)] = []
        for folder in members where folder.isDirectory {
            guard let root = folder.currentPath else { continue }
            for entry in try store.nestedEntries(folderID: folder.id) {
                bySize[entry.size, default: 0] += 1
                nested.append((root, entry))
            }
        }
        var computed = 0
        for (root, entry) in nested where entry.sha256 == nil && entry.size > 0 && (bySize[entry.size] ?? 0) > 1 {
            if cancelled() { break }
            let url = URL(fileURLWithPath: root).appendingPathComponent(entry.relativePath)
            guard let sha = try? ArchiveHashing.sha256(of: url, cancelled: cancelled) else { continue }
            try store.setNestedSHA(folderID: entry.folderID, relativePath: entry.relativePath, sha256: sha)
            computed += 1
        }
        return computed
    }
}

// MARK: - 후보 · 추천

nonisolated enum ArchiveCollectionClassifier {
    /// 분류 화면의 전부 — 추천 방법, 항목, 집계, 폴더 상태. DB와 캐시만 읽는다(폴더를 다시 읽지 않는다 — 그건 `ArchiveNestedAnalyzer`).
    /// 후보: 아직 이 모음의 세부 모음에 들지 않은 낱개 파일(경로가 있는 것)과 폴더 안 파일. 보관 여부는 조건이 아니다.
    /// `folderIDs`: 이 폴더 항목 안의 파일만 후보로(선택한 폴더만 분류). nil이면 모음 전체.
    static func analysis(collectionID: String, store: ArchiveStore, folderIDs: Set<String>? = nil,
                         fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> ArchiveClassificationAnalysis {
        var result = ArchiveClassificationAnalysis()
        let subs = try store.subgroups(of: collectionID)
        result.existing = subs
        let subIDs = Set(subs.map(\.id))
        let primary = try store.primaryCollectionIDs()
        let members = try store.members(of: collectionID)
        result.counts.topLevelItems = members.count

        // 낱개 파일 가운데 이미 세부 모음에 든 것(물리 모음이 세부 모음이거나, 세부 모음 소속이 있다).
        var inSub: [String: String] = [:]
        var subDates: [String: [Date]] = [:], subPrints: [String: [Data]] = [:]
        for sub in subs {
            for record in try store.members(of: sub.id) {
                inSub[record.id] = sub.id
                if let date = record.metadata.captureDate { subDates[sub.id, default: []].append(date) }
                if (subPrints[sub.id]?.count ?? 0) < 20, let print = try store.cachedFeatures(fileID: record.id, contentSHA: record.sha256)?.featurePrint {
                    subPrints[sub.id, default: []].append(print)
                }
            }
        }
        for (file, collection) in primary where subIDs.contains(collection) { inSub[file] = collection }
        let nestedAssigned = Dictionary(try store.nestedMembers(parentID: collectionID).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var inputs: [ArchiveSubgroupInput] = []
        var shaGroups: [String: Int] = [:]
        for record in members where !record.isDirectory {
            result.counts.physicalFiles += 1
            if let sha = record.sha256 { shaGroups[sha, default: 0] += 1 }
            if inSub[record.id] != nil { result.counts.alreadyClassified += 1; continue }
            guard let path = record.currentPath else { result.counts.missingFiles += 1; continue }
            guard folderIDs == nil else { continue }
            let kind = ArchiveFileKind.of(ext: record.metadata.ext.isEmpty ? (record.fileName as NSString).pathExtension : record.metadata.ext)
            result.items[record.id] = ArchiveClassificationItem(id: record.id, fileName: record.fileName, path: path, captureDate: record.metadata.captureDate,
                                                                captureSource: record.metadata.captureSource, kind: kind, size: record.size)
            inputs.append(ArchiveSubgroupInput(fileID: record.id, fileName: record.fileName, captureDate: record.metadata.captureDate,
                                               latitude: record.metadata.latitude, longitude: record.metadata.longitude, sessionID: record.sessionID,
                                               receivedAt: record.receivedAt,
                                               featurePrint: try store.cachedFeatures(fileID: record.id, contentSHA: record.sha256)?.featurePrint, kind: kind))
        }

        var seenNested = Set<String>()
        for folder in members where folder.isDirectory {
            result.counts.rootFolders += 1
            var scan = try store.nestedScan(folderID: folder.id) ?? ArchiveNestedScan(folderID: folder.id, state: .notScanned)
            let root = folder.currentPath
            if root == nil || !fileExists(root!) {
                scan.state = .sourceMissing
                result.counts.missingFolders += 1
            } else if scan.state == .notScanned || scan.scannedAt == nil {
                result.counts.unscannedFolders += 1
            } else if scan.state == .scanned, let scannedAt = scan.scannedAt, let root,
                      let modified = (try? FileManager.default.attributesOfItem(atPath: root))?[.modificationDate] as? Date, modified > scannedAt {
                scan.state = .changedSinceScan   // 폴더 바로 아래가 바뀌었다(깊은 곳의 변경은 다시 분석해야 안다)
            }
            if scan.state == .failed || scan.state == .partial || scan.state == .permissionRequired { result.counts.scanErrors += 1 }
            result.folders.append(ArchiveClassificationFolder(id: folder.id, name: folder.fileName, path: root, scan: scan))
            result.counts.nestedFolders += scan.folderCount
            let wanted = folderIDs?.contains(folder.id) ?? true
            for entry in try store.nestedEntries(folderID: folder.id, includeExcluded: true) {
                if let reason = entry.exclusion {
                    result.counts.excluded += 1
                    result.exclusions[reason.label, default: 0] += 1
                    continue
                }
                result.counts.nestedFiles += 1
                result.counts.physicalFiles += 1
                seenNested.insert(entry.id)
                if let sha = entry.sha256 { shaGroups[sha, default: 0] += 1 }
                let group = entry.parentRelative.isEmpty ? folder.fileName : folder.fileName + "/" + entry.parentRelative
                let path = scan.state == .sourceMissing ? nil : root.map { ($0 as NSString).appendingPathComponent(entry.relativePath) }
                let item = ArchiveClassificationItem(id: entry.id, fileName: entry.fileName, path: path, captureDate: entry.captureDate,
                                                     captureSource: entry.captureSource, kind: entry.kind, size: entry.size, folderID: folder.id,
                                                     relativePath: entry.relativePath, sourceGroup: group)
                if let assigned = nestedAssigned[entry.id] {
                    result.counts.alreadyClassified += 1
                    if let date = entry.captureDate { subDates[assigned.collectionID, default: []].append(date) }
                    continue
                }
                guard wanted, scan.state != .sourceMissing else { continue }
                result.items[entry.id] = item
                inputs.append(ArchiveSubgroupInput(fileID: entry.id, fileName: entry.fileName, captureDate: entry.captureDate, latitude: entry.latitude,
                                                   longitude: entry.longitude, sessionID: nil, receivedAt: folder.receivedAt, featurePrint: nil,
                                                   sourceGroup: group, kind: entry.kind))
            }
        }
        result.counts.orphanedMembers = nestedAssigned.keys.filter { !seenNested.contains($0) }.count
        result.counts.eligible = inputs.count
        result.counts.missingDate = inputs.filter { $0.captureDate == nil }.count
        result.counts.duplicateGroups = shaGroups.values.filter { $0 > 1 }.count
        result.counts.duplicateCopies = shaGroups.values.filter { $0 > 1 }.reduce(0) { $0 + $1 - 1 }

        let existing = subs.map { ArchiveExistingSubgroup(collectionID: $0.id, name: $0.displayName, memberDates: subDates[$0.id] ?? [], memberPrints: subPrints[$0.id] ?? []) }
        result.suggestions = ArchiveSubgroupEngine.suggestions(inputs, existing: existing, alreadyClassified: result.counts.alreadyClassified,
                                                               distance: ArchiveImageAnalyzer.memoizedDistance())
        return result
    }
}

// MARK: - 계획(Dry Run)

nonisolated enum ArchiveClassificationEntryStatus: Equatable, Sendable {
    /// 세부 모음 소속을 만든다(파일 이동 없음).
    case assign
    /// 세부 폴더로 옮긴다(물리 방식의 낱개 파일).
    case move
    case alreadyAssigned
    case missing
    case notInCollection
    /// 물리 방식인데 이 모음 폴더에 보관된 파일이 아니다 — 옮기지 않는다.
    case notStoredHere

    var label: String {
        switch self {
        case .assign: return "소속 추가(이동 없음)"
        case .move: return "세부 폴더로 옮김"
        case .alreadyAssigned: return "이미 분류됨(건너뜀)"
        case .missing: return "원본 없음(건너뜀)"
        case .notInCollection: return "이 모음의 항목이 아님(건너뜀)"
        case .notStoredHere: return "이 모음 폴더에 보관된 파일이 아님(건너뜀)"
        }
    }
    var applies: Bool { self == .assign || self == .move }
}

nonisolated struct ArchiveClassificationEntry: Equatable, Sendable, Identifiable {
    var id: String
    var fileName: String
    var draftID: String
    var status: ArchiveClassificationEntryStatus
    /// 물리 방식에서 옮겨 갈 경로.
    var destination: String?
}

nonisolated struct ArchiveClassificationPlan: Equatable, Sendable {
    var parentID: String
    var mode: ArchiveClassificationMode
    var drafts: [ArchiveSubgroupDraft]
    var entries: [ArchiveClassificationEntry]
    var issues: [String]
    /// 물리 방식의 낱개 파일 이동 계획(B8 계획기 그대로).
    var physical: ArchiveSubgroupPlan?

    var assigning: [ArchiveClassificationEntry] { entries.filter { $0.status == .assign } }
    var moving: [ArchiveClassificationEntry] { entries.filter { $0.status == .move } }
    var skipped: [ArchiveClassificationEntry] { entries.filter { !$0.status.applies } }
    var newSubgroups: Int { drafts.filter { d in d.existingCollectionID == nil && entries.contains { $0.draftID == d.id && $0.status.applies } }.count }
    /// 보관 계획의 "이동 0"과 무관하다 — 소속을 만들 항목이 하나라도 있으면 실행할 수 있다.
    var canExecute: Bool { issues.isEmpty && entries.contains { $0.status.applies } }
}

nonisolated enum ArchiveClassificationPlanner {
    static func plan(parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], mode: ArchiveClassificationMode, store: ArchiveStore, root: String,
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) throws -> ArchiveClassificationPlan {
        var issues: [String] = []
        let subs = try store.subgroups(of: parent.id)
        let subIDs = Set(subs.map(\.id))
        var seenNames = Set(subs.map { ArchiveCollectionName.key($0.displayName) })
        for draft in drafts {
            if let existing = draft.existingCollectionID {
                if !subIDs.contains(existing) { issues.append("'\(draft.name)': 이 모음의 세부 모음이 아닙니다") }
                continue
            }
            guard let name = ArchiveCollectionName.normalize(draft.name) else { issues.append("이름이 빈 세부 모음이 있습니다"); continue }
            // 이름이 같다고 기존 세부 모음에 합치지 않는다 — 사용자가 "기존 세부 모음에 추가"를 골라야 한다.
            if !seenNames.insert(ArchiveCollectionName.key(name)).inserted {
                issues.append("세부 모음 이름 '\(name)'이 겹칩니다 — 이름을 바꾸거나 '기존 세부 모음에 추가'를 고르세요")
            }
        }
        let memberIDs = Set(try store.members(of: parent.id).map(\.id))
        let nestedAssigned = Set(try store.nestedMembers(parentID: parent.id).map(\.id))
        var directInSub = Set<String>()
        for sub in subs { directInSub.formUnion(try store.members(of: sub.id).map(\.id)) }
        let primary = try store.primaryCollectionIDs()

        var physical: ArchiveSubgroupPlan?
        var physicalStatus: [String: ArchiveSubgroupEntry] = [:]
        if mode == .physical {
            let direct = drafts.map { d in ArchiveSubgroupDraft(id: d.id, name: d.name, fileIDs: d.fileIDs.filter { !ArchiveNestedID.isNested($0) }, existingCollectionID: d.existingCollectionID) }
                .filter { !$0.fileIDs.isEmpty }
            if !direct.isEmpty {
                let records = Dictionary(try direct.flatMap(\.fileIDs).compactMap { try store.file(id: $0) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let folders = Dictionary(subs.compactMap { c in c.archiveFolder.map { (c.id, $0) } }, uniquingKeysWith: { a, _ in a })
                let p = ArchiveSubgroupPlanner.plan(parent: parent, drafts: direct, records: records, primaryByFile: primary, existingFolders: folders,
                                                    root: root, fileExists: fileExists)
                issues += p.issues.filter { !issues.contains($0) }
                physical = p
                physicalStatus = Dictionary(p.entries.map { ($0.fileID, $0) }, uniquingKeysWith: { a, _ in a })
            }
        }

        var entries: [ArchiveClassificationEntry] = []
        var seen = Set<String>()
        for draft in drafts {
            for id in draft.fileIDs where seen.insert(id).inserted {
                if let (folderID, relative) = ArchiveNestedID.parse(id) {
                    let name = (relative as NSString).lastPathComponent
                    var status: ArchiveClassificationEntryStatus = .assign
                    if !memberIDs.contains(folderID) { status = .notInCollection }
                    else if nestedAssigned.contains(id) { status = .alreadyAssigned }
                    else if let folder = try store.file(id: folderID), let base = folder.currentPath,
                            fileExists((base as NSString).appendingPathComponent(relative)) { status = .assign }
                    else { status = .missing }
                    entries.append(ArchiveClassificationEntry(id: id, fileName: name, draftID: draft.id, status: status))
                    continue
                }
                guard let record = try store.file(id: id), memberIDs.contains(id) else {
                    entries.append(ArchiveClassificationEntry(id: id, fileName: id, draftID: draft.id, status: .notInCollection)); continue
                }
                var status: ArchiveClassificationEntryStatus = .assign
                var destination: String?
                if directInSub.contains(id) || primary[id].map(subIDs.contains) == true { status = .alreadyAssigned }
                else if record.currentPath == nil || !fileExists(record.currentPath!) { status = .missing }
                else if mode == .physical {
                    switch physicalStatus[id]?.status {
                    case .move?, .renamed?: status = .move; destination = physicalStatus[id]?.destination
                    case .alreadyThere?: status = .assign
                    case .missing?: status = .missing
                    case .notStoredHere?, nil: status = .notStoredHere
                    }
                }
                entries.append(ArchiveClassificationEntry(id: id, fileName: record.fileName, draftID: draft.id, status: status, destination: destination))
            }
        }
        return ArchiveClassificationPlan(parentID: parent.id, mode: mode, drafts: drafts, entries: entries, issues: issues, physical: physical)
    }
}

// MARK: - 적용 기록 · 적용 · 되돌리기

nonisolated struct ArchiveClassificationApplication: Equatable, Sendable, Identifiable {
    var id: String
    var parentCollectionID: String
    var mode: ArchiveClassificationMode
    var method: String?
    var batchID: String?
    var created: [String]
    var nestedCount: Int
    var directCount: Int
    var createdAt: Date
    var undoneAt: Date?
}

nonisolated struct ArchiveClassificationResult: Equatable, Sendable {
    var applicationID: String
    var mode: ArchiveClassificationMode
    var created: [String] = []
    /// 논리 소속을 만든 폴더 안 파일 수.
    var nestedAssigned = 0
    /// 논리 소속을 만든 낱개 파일 수.
    var directAssigned = 0
    /// 세부 폴더로 옮긴 낱개 파일 수(물리 방식).
    var moved = 0
    var skipped = 0
    var failures: [String] = []
    /// 적용 뒤 DB를 다시 읽어 확인했다.
    var verified = false

    var applied: Int { nestedAssigned + directAssigned + moved }
}

nonisolated struct ArchiveClassificationUndoResult: Equatable, Sendable {
    var removedNested = 0
    var restoredDirect = 0
    var removedSubgroups = 0
    var failures: [String] = []
}

nonisolated extension ArchiveStore {
    func classificationApplications(parentID: String) throws -> [ArchiveClassificationApplication] {
        try db.perform { try $0.query("SELECT * FROM classification_applications WHERE parent_collection_id = ? ORDER BY created_at DESC, rowid DESC",
                                      [.text(parentID)]) }.map(Self.application(from:))
    }

    func classificationApplication(id: String) throws -> ArchiveClassificationApplication? {
        try db.perform { try $0.query("SELECT * FROM classification_applications WHERE id = ?", [.text(id)]) }.first.map(Self.application(from:))
    }

    /// 되돌릴 수 있는 가장 최근 적용.
    func lastClassificationApplication(parentID: String) throws -> ArchiveClassificationApplication? {
        try classificationApplications(parentID: parentID).first { $0.undoneAt == nil }
    }

    static func application(from row: ArchiveRow) -> ArchiveClassificationApplication {
        let created = (row.string("created_json")?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        return ArchiveClassificationApplication(
            id: row.string("id") ?? "", parentCollectionID: row.string("parent_collection_id") ?? "",
            mode: ArchiveClassificationMode(rawValue: row.string("mode") ?? "") ?? .logical, method: row.string("method"), batchID: row.string("batch_id"),
            created: created, nestedCount: Int(row.int("nested_count") ?? 0), directCount: Int(row.int("direct_count") ?? 0),
            createdAt: row.date("created_at") ?? Date(), undoneAt: row.date("undone_at"))
    }

    /// 세부 모음을 폴더 없이 만든다(논리 전용 — 파일을 옮기지 않으므로 보관 폴더가 없다).
    func createLogicalSubgroup(parent: ArchiveCollection, name rawName: String, now: Date = Date()) throws -> ArchiveCollection {
        guard let name = ArchiveCollectionName.normalize(rawName) else { throw ArchiveCollectionError.emptyName }
        return try db.transaction { db in
            let created = try self.createCollection(name: "\(parent.name) · \(name)", now: now)
            try db.execute("UPDATE collections SET parent_id = ? WHERE id = ?", [.text(parent.id), .text(created.id)])
            return try self.collection(id: created.id) ?? created
        }
    }

    /// 소속도, 실제 보관 파일도, 폴더 안 파일의 논리 소속도 없는 모음인가.
    func isEmptyCollection(_ id: String) throws -> Bool {
        try db.perform { db in
            try db.scalarInt("SELECT COUNT(*) FROM collection_members WHERE collection_id = ?", [.text(id)]) == 0
                && db.scalarInt("SELECT COUNT(*) FROM nested_members WHERE collection_id = ?", [.text(id)]) == 0
                && db.scalarInt("SELECT COUNT(*) FROM file_records WHERE primary_collection_id = ?", [.text(id)]) == 0
        }
    }
}

nonisolated enum ArchiveClassificationExecutor {
    /// 승인한 초안을 적용한다. 계획을 지금 상태로 다시 만들어(원본·기존 소속 재확인) 그 결과만 실행한다.
    /// 논리 소속은 한 트랜잭션으로 쓴다(중간에 꺼지면 아무것도 남지 않는다). 낱개 파일의 변경은 저널(`archive_operations`)을 탄다.
    static func apply(parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], mode: ArchiveClassificationMode, method: String? = nil,
                      store: ArchiveStore, mover: ArchiveMover, root: String, applicationID: String = UUID().uuidString, now: Date = Date(),
                      fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveClassificationResult {
        var result = ArchiveClassificationResult(applicationID: applicationID, mode: mode)
        let plan: ArchiveClassificationPlan
        do {
            plan = try ArchiveClassificationPlanner.plan(parent: parent, drafts: drafts, mode: mode, store: store, root: root, fileExists: fileExists)
        } catch {
            result.failures.append("계획을 만들지 못했습니다: \(error)")
            return result
        }
        guard plan.canExecute else {
            result.failures = plan.issues.isEmpty ? ["적용할 항목이 없습니다"] : plan.issues
            result.skipped = plan.skipped.count
            return result
        }
        result.skipped = plan.skipped.count
        var targets: [String: String] = [:]   // draftID → 세부 모음
        for draft in drafts { if let existing = draft.existingCollectionID { targets[draft.id] = existing } }

        // 1) 물리 방식: 낱개 파일을 세부 폴더로(B8 실행기 — 저널·되돌리기). 세부 모음(폴더 있음)은 실행기가 만든다.
        if mode == .physical, let physical = plan.physical, !physical.moving.isEmpty {
            let moved = ArchiveSubgroupExecutor.execute(physical, parent: parent, store: store, mover: mover, batchID: applicationID, now: now)
            result.moved = moved.moved
            result.failures += moved.failures
            result.created += moved.created
            for (draft, collection) in moved.targets { targets[draft] = collection }
        }

        // 2) 논리 소속: 세부 모음(폴더 없음) 만들기 + 폴더 안 파일 소속 + 적용 기록 — 한 트랜잭션.
        let logical = plan.entries.filter { $0.status == .assign }
        let nested = logical.filter { ArchiveNestedID.isNested($0.id) }
        let direct = logical.filter { !ArchiveNestedID.isNested($0.id) }
        do {
            try store.db.transaction { db in
                for draft in drafts where targets[draft.id] == nil && logical.contains(where: { $0.draftID == draft.id }) {
                    let created = try store.createLogicalSubgroup(parent: parent, name: draft.name, now: now)
                    targets[draft.id] = created.id
                    result.created.append(created.id)
                }
                let createdJSON = String(data: try JSONEncoder().encode(result.created), encoding: .utf8)
                try db.execute("""
                    INSERT INTO classification_applications (id, parent_collection_id, mode, method, batch_id, created_json, nested_count, direct_count, created_at)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """, [.text(applicationID), .text(parent.id), .text(mode.rawValue), ArchiveSQLValue(method), .text(applicationID),
                          ArchiveSQLValue(createdJSON), .int(Int64(nested.count)), .int(Int64(direct.count + result.moved)), ArchiveSQLValue(now)])
                for entry in nested {
                    guard let target = targets[entry.draftID], let (folderID, relative) = ArchiveNestedID.parse(entry.id) else { continue }
                    try db.execute("""
                        INSERT OR IGNORE INTO nested_members (parent_collection_id, folder_file_id, relative_path, collection_id, application_id, created_at)
                        VALUES (?,?,?,?,?,?)
                        """, [.text(parent.id), .text(folderID), .text(relative), .text(target), .text(applicationID), ArchiveSQLValue(now)])
                }
            }
            result.nestedAssigned = nested.count
        } catch {
            result.failures.append("분류를 기록하지 못했습니다(아무것도 바뀌지 않음): \(error)")
            // 물리 이동이 이미 됐다면 그 저널 묶음은 남아 있다 — 이동 기록에서 되돌릴 수 있다.
            return result
        }

        // 3) 낱개 파일의 논리 소속(저널 reassign — 같은 묶음 ID라 한 번에 되돌린다).
        var changes: [(fileID: String, change: ArchiveAssignmentChange)] = []
        for entry in direct {
            guard let target = targets[entry.draftID], let before = try? store.assignmentSnapshot(fileID: entry.id, collectionIDs: [target]) else { continue }
            var after = before
            after.memberships = [ArchiveMembershipState(collectionID: target, source: ArchiveMembershipSource.user.rawValue, excluded: false)]
            changes.append((entry.id, ArchiveAssignmentChange(before: before, after: after)))
        }
        for outcome in mover.reassign(changes, batchID: applicationID) {
            if let error = outcome.error { result.failures.append("\((try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID): \(error.description)") }
            else { result.directAssigned += 1 }
        }

        // 4) 다시 읽어 확인 — 기록한 소속 수가 DB와 같은가. 아무것도 들지 못한 새 세부 모음은 지운다.
        let written = (try? store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM nested_members WHERE application_id = ?", [.text(applicationID)]) }) ?? -1
        let directWritten = direct.filter { e in targets[e.draftID].map { ((try? store.membershipSources(of: $0)) ?? [:])[e.id] != nil } ?? false }.count
        result.verified = Int(written) == result.nestedAssigned && directWritten == result.directAssigned
        for id in result.created where (try? store.isEmptyCollection(id)) == true {
            try? store.deleteCollection(id: id)
            result.created.removeAll { $0 == id }
        }
        if let json = String(data: (try? JSONEncoder().encode(result.created)) ?? Data("[]".utf8), encoding: .utf8) {
            try? store.db.perform { try $0.execute("UPDATE classification_applications SET created_json = ?, direct_count = ? WHERE id = ?",
                                                   [.text(json), .int(Int64(result.directAssigned + result.moved)), .text(applicationID)]) }
        }
        return result
    }

    /// 적용 한 번을 되돌린다 — 그 적용이 만든 소속만 지우고, 그 적용이 만든 세부 모음이 비면 지운다.
    /// 그 전부터 있던 소속·사용자가 직접 넣은 소속·다른 적용의 결과는 건드리지 않는다. 물리 방식으로 옮긴 파일은 저널로 제자리에 돌린다.
    static func undo(applicationID: String, store: ArchiveStore, mover: ArchiveMover, root: String, now: Date = Date()) -> ArchiveClassificationUndoResult {
        var result = ArchiveClassificationUndoResult()
        guard let application = try? store.classificationApplication(id: applicationID) else {
            result.failures.append("분류 적용 기록을 찾을 수 없습니다")
            return result
        }
        guard application.undoneAt == nil else {
            result.failures.append("이미 되돌린 적용입니다")
            return result
        }
        do {
            try store.db.transaction { db in
                result.removedNested = Int(try db.scalarInt("SELECT COUNT(*) FROM nested_members WHERE application_id = ?", [.text(applicationID)]))
                try db.execute("DELETE FROM nested_members WHERE application_id = ?", [.text(applicationID)])
                try db.execute("UPDATE classification_applications SET undone_at = ? WHERE id = ?", [ArchiveSQLValue(now), .text(applicationID)])
            }
        } catch {
            result.failures.append("되돌리지 못했습니다: \(error)")
            return result
        }
        if let batch = application.batchID {
            for outcome in mover.undo(batchID: batch) {
                if let error = outcome.error {
                    if error != .nothingToUndo { result.failures.append("\((try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID): \(error.description)") }
                } else { result.restoredDirect += 1 }
            }
        }
        var folders: [String] = []
        for id in application.created {
            guard let collection = try? store.collection(id: id), (try? store.isEmptyCollection(id)) == true else { continue }
            if (try? store.deleteCollection(id: id)) != nil {
                result.removedSubgroups += 1
                if let folder = collection.archiveFolder { folders.append((root as NSString).appendingPathComponent(folder)) }
            }
        }
        _ = ArchiveFolderCleanup.removeEmptyFolders(folders, root: root)
        if ((try? store.subgroups(of: application.parentCollectionID)) ?? []).isEmpty,
           (try? store.collectionReview(application.parentCollectionID))??.state == .applied {
            try? store.setReviewState(application.parentCollectionID, .suggestionsReady)
        }
        return result
    }
}
