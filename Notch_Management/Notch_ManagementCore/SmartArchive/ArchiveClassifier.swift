import CryptoKit
import Foundation

// MARK: - Smart Archive — 분류 제안
//
// 순서: 완전 중복(SHA-256) → 사용자 규칙(우선순위) → 같은 수신 세션 → 같은 시간대(장소) 묶음 → 연속 파일명 → 형식별.
// 앞 단계에 들어간 파일은 뒤 단계에 다시 넣지 않는다. 결과는 근거(evidence)와 신뢰 구간만 보인다 — 확률 수치는 쓰지 않는다.
// 시간대 묶음 기준은 Travel Atlas clusterMedia를 옮겼다: 날짜가 바뀜, 40분 넘게 비어 있음, 마지막 GPS에서 400m 넘게 떨어짐.

nonisolated enum ArchiveProposalKind: String, Sendable, CaseIterable {
    case duplicate, rule, batch, moment, filename, type
}

nonisolated enum ArchiveConfidence: String, Sendable, CaseIterable, Comparable {
    case high, medium, low, review

    var label: String {
        switch self {
        case .high: return "높음"
        case .medium: return "중간"
        case .low: return "낮음"
        case .review: return "검토 필요"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

nonisolated struct ArchiveProposalItem: Equatable, Sendable {
    var fileID: String
    var destinationDirectory: String
    /// 일치했지만 우선순위에서 밀린 규칙 이름.
    var alternatives: [String] = []
    /// 완전 중복이면 이미 있는 파일의 경로.
    var duplicateOf: String?
    /// 완전 중복이면 짝 파일의 ID(보관본, 또는 수신함에서 먼저 받은 사본) — 검토 화면의 짝 표시와 정리 직전 재확인에 쓴다.
    var duplicateOfID: String? = nil
}

nonisolated struct ArchiveProposal: Equatable, Sendable, Identifiable {
    var key: String
    var kind: ArchiveProposalKind
    var title: String
    var category: String
    var items: [ArchiveProposalItem]
    var evidence: [String]
    var confidence: ArchiveConfidence
    var totalBytes: Int64
    /// 규칙이 모음을 대상으로 하면 "모음에 추가" 제안(이동 없음).
    var targetCollectionID: String? = nil

    var id: String { key }
    /// 분류 방식 — 검토 화면의 근거 머리말.
    var kindLabel: String {
        switch kind {
        case .duplicate: return "완전 중복(SHA-256)"
        case .rule: return targetCollectionID == nil ? "사용자 규칙" : "사용자 규칙 → 모음 추가"
        case .batch: return "같은 수신 세션"
        case .moment: return "촬영 시각·장소 묶음(EXIF)"
        case .filename: return "연속 파일명"
        case .type: return "형식·날짜(대안)"
        }
    }
    var fileIDs: [String] { items.map(\.fileID) }
}

nonisolated struct ArchiveClassifierInput: Sendable {
    var inbox: [ArchiveFileRecord]
    var archived: [ArchiveFileRecord] = []
    var rules: [ArchiveRule] = []
    var root: String
    var dismissed: Set<String> = []
    var calendar = Calendar(identifier: .gregorian)
    /// 사용자 결정(직접 지정·규칙 승인)으로 모음에 든 파일 — 자동 묶음 제안에서 뺀다(사용자 지정 우선, v0.1.2_B3).
    var assigned: Set<String> = []
    /// 규칙의 대상 모음 이름(id → 이름)과 모음별 제외(사용자가 뺀 파일).
    var collectionNames: [String: String] = [:]
    var exclusions: [String: Set<String>] = [:]
}

nonisolated enum ArchiveClassifier {
    static let momentGap: TimeInterval = 40 * 60
    static let momentDistance: Double = 400

    static func propose(_ input: ArchiveClassifierInput) -> [ArchiveProposal] {
        // 1순위: 사용자가 이미 모음에 넣은 파일은 자동 묶음으로 다시 나누지 않는다.
        var remaining = input.inbox.filter { !$0.isDirectory && $0.lifecycle.isInInbox && !input.assigned.contains($0.id) }
        var proposals: [ArchiveProposal] = []
        let sizes = Dictionary(remaining.map { ($0.id, $0.size) }, uniquingKeysWith: { a, _ in a })
        func take(_ ids: Set<String>) { remaining.removeAll { ids.contains($0.id) } }
        func add(_ proposal: ArchiveProposal?) {
            guard var proposal, !proposal.items.isEmpty, !input.dismissed.contains(proposal.key) else { return }
            proposal.totalBytes = proposal.items.reduce(0) { $0 + (sizes[$1.fileID] ?? 0) }
            proposals.append(proposal)
        }

        let duplicates = duplicateProposal(remaining, archived: input.archived)
        add(duplicates)
        take(Set(duplicates?.fileIDs ?? []))

        for proposal in ruleProposals(remaining, input: input) {
            add(proposal)
            take(Set(proposal.fileIDs))
        }
        for proposal in batchProposals(remaining, input: input) {
            add(proposal)
            take(Set(proposal.fileIDs))
        }
        for proposal in momentProposals(remaining, input: input) {
            add(proposal)
            take(Set(proposal.fileIDs))
        }
        for proposal in filenameProposals(remaining, input: input) {
            add(proposal)
            take(Set(proposal.fileIDs))
        }
        for proposal in typeProposals(remaining, input: input) { add(proposal) }
        return proposals
    }

    // MARK: 단계

    /// 완전 중복 — 보관함(아카이브)에 같은 SHA-256이 있거나, 수신함 안에서 같은 SHA-256이 둘 이상.
    static func duplicateProposal(_ files: [ArchiveFileRecord], archived: [ArchiveFileRecord]) -> ArchiveProposal? {
        let archivedBySHA = Dictionary(archived.compactMap { r in r.sha256.map { ($0, (id: r.id, path: r.bestPath)) } }, uniquingKeysWith: { a, _ in a })
        var items: [ArchiveProposalItem] = []
        var firstInInbox: [String: (id: String, path: String)] = [:]
        for file in files.sorted(by: { $0.receivedAt < $1.receivedAt }) {
            guard let sha = file.sha256 else { continue }
            if let existing = archivedBySHA[sha] {
                items.append(ArchiveProposalItem(fileID: file.id, destinationDirectory: "", duplicateOf: existing.path, duplicateOfID: existing.id))
            } else if let earlier = firstInInbox[sha] {
                items.append(ArchiveProposalItem(fileID: file.id, destinationDirectory: "", duplicateOf: earlier.path, duplicateOfID: earlier.id))
            } else {
                firstInInbox[sha] = (file.id, file.bestPath)
            }
        }
        guard !items.isEmpty else { return nil }
        return ArchiveProposal(key: key(.duplicate, items.map(\.fileID)), kind: .duplicate, title: "이미 있는 파일 \(items.count)개",
                               category: "중복", items: items,
                               evidence: ["SHA-256 동일 — 이름이 달라도 내용(바이트)이 완전히 같습니다", "자동으로 지우지 않습니다 — 아래에서 처리 방법을 고르세요"],
                               confidence: .high, totalBytes: 0)
    }

    static func ruleProposals(_ files: [ArchiveFileRecord], input: ArchiveClassifierInput) -> [ArchiveProposal] {
        let rules = input.rules.filter(\.enabled).sorted { ($0.priority, $0.createdAt) < ($1.priority, $1.createdAt) }
        guard !rules.isEmpty else { return [] }
        var grouped: [String: (rule: ArchiveRule, items: [ArchiveProposalItem], evidence: [String: Int], conflicts: Int)] = [:]
        for file in files {
            let matches = rules.compactMap { rule -> (ArchiveRule, [String])? in
                if let target = rule.targetCollectionID {
                    guard input.collectionNames[target] != nil, !(input.exclusions[target]?.contains(file.id) ?? false) else { return nil }
                }
                return rule.match(file).map { (rule, $0) }
            }
            guard let (winner, evidence) = matches.first else { continue }
            let destination = winner.targetCollectionID != nil ? "" : ArchiveTemplate.render(
                winner.template, root: input.root, category: winner.category, record: file, calendar: input.calendar)
            var entry = grouped[winner.id] ?? (winner, [], [:], 0)
            entry.items.append(ArchiveProposalItem(fileID: file.id, destinationDirectory: destination,
                                                   alternatives: matches.dropFirst().map(\.0.name)))
            evidence.forEach { entry.evidence[$0, default: 0] += 1 }
            if matches.count > 1 { entry.conflicts += 1 }
            grouped[winner.id] = entry
        }
        return rules.compactMap { rule in
            guard let entry = grouped[rule.id] else { return nil }
            var evidence = ["사용자 규칙 '\(rule.name)'과 일치"] + entry.evidence.keys.sorted()
            if entry.conflicts > 0 { evidence.append("\(entry.conflicts)개는 다른 규칙과도 일치 — 우선순위로 '\(rule.name)' 적용") }
            let target = rule.targetCollectionID.flatMap { input.collectionNames[$0] }
            if let target { evidence.insert("모음 '\(target)'에 추가 제안 — 승인해야 추가되고 파일은 옮기지 않습니다", at: 1) }
            return ArchiveProposal(key: key(.rule, entry.items.map(\.fileID), salt: rule.id), kind: .rule,
                                   title: target.map { "'\($0)'에 추가 — \(rule.name)" } ?? rule.name,
                                   category: rule.category, items: entry.items, evidence: evidence,
                                   confidence: rule.conditions.count >= 2 ? .high : .medium, totalBytes: 0,
                                   targetCollectionID: rule.targetCollectionID)
        }
    }

    /// 같은 수신 세션으로 들어온 파일(2개 이상).
    static func batchProposals(_ files: [ArchiveFileRecord], input: ArchiveClassifierInput) -> [ArchiveProposal] {
        let groups = Dictionary(grouping: files.filter { $0.sessionID != nil }, by: { $0.sessionID ?? "" }).filter { $0.value.count >= 2 }
        return groups.values.sorted { $0[0].receivedAt > $1[0].receivedAt }.map { group in
            let category = dominantKind(group).label
            var evidence = ["동일 수신 세션 — \(group[0].sourceDevice ?? "기기"), \(format(group[0].receivedAt, "M/d HH:mm")), \(group.count)개"]
            evidence += describe(group, calendar: input.calendar)
            return ArchiveProposal(key: key(.batch, group.map(\.id)), kind: .batch, title: "\(group[0].sourceDevice ?? "기기")에서 받은 \(category) \(group.count)개",
                                   category: category, items: items(group, category: category, input: input), evidence: evidence,
                                   confidence: confidence(group, calendar: input.calendar), totalBytes: 0)
        }
    }

    /// 같은 시간대(같은 날, 40분 이내, 400m 이내)에 찍은 파일 묶음(2개 이상).
    static func momentProposals(_ files: [ArchiveFileRecord], input: ArchiveClassifierInput) -> [ArchiveProposal] {
        moments(files, calendar: input.calendar).filter { $0.count >= 2 }.map { group in
            let category = dominantKind(group).label
            return ArchiveProposal(key: key(.moment, group.map(\.id)), kind: .moment,
                                   title: "\(format(group[0].metadata.captureDate ?? group[0].receivedAt, "M월 d일 HH:mm")) 무렵 \(category) \(group.count)개",
                                   category: category, items: items(group, category: category, input: input),
                                   evidence: describe(group, calendar: input.calendar), confidence: confidence(group, calendar: input.calendar),
                                   totalBytes: 0)
        }
    }

    /// 촬영일 없이 같은 접두어의 연속 번호(3개 이상).
    static func filenameProposals(_ files: [ArchiveFileRecord], input: ArchiveClassifierInput) -> [ArchiveProposal] {
        let hinted = files.compactMap { file -> (ArchiveFileRecord, String, Int)? in
            let hint = ArchiveFilenameHint.parse(file.fileName)
            guard let prefix = hint.sequencePrefix, let number = hint.sequenceNumber else { return nil }
            return (file, prefix, number)
        }
        return Dictionary(grouping: hinted, by: \.1).values.filter { $0.count >= 3 }.map { group in
            let sorted = group.sorted { $0.2 < $1.2 }
            let records = sorted.map(\.0)
            let category = dominantKind(records).label
            return ArchiveProposal(key: key(.filename, records.map(\.id)), kind: .filename,
                                   title: "연속 파일명 \(sorted[0].0.fileName) 외 \(records.count - 1)개", category: category,
                                   items: items(records, category: category, input: input),
                                   evidence: ["연속 파일명 \(sorted[0].1)\(sorted[0].2)–\(sorted[sorted.count - 1].2)"] + describe(records, calendar: input.calendar),
                                   confidence: .low, totalBytes: 0)
        }
    }

    /// 남은 파일 — 형식별 기본 폴더(검토 필요).
    static func typeProposals(_ files: [ArchiveFileRecord], input: ArchiveClassifierInput) -> [ArchiveProposal] {
        Dictionary(grouping: files, by: { kind(of: $0) }).sorted { $0.key.rawValue < $1.key.rawValue }.map { kind, group in
            ArchiveProposal(key: key(.type, group.map(\.id)), kind: .type, title: "\(kind.label) \(group.count)개 — 형식별 정리",
                            category: kind.label, items: items(group, category: kind.label, input: input),
                            evidence: ["뚜렷한 묶음 근거 없음 — 형식과 날짜로만 제안"] + describe(group, calendar: input.calendar),
                            confidence: .review, totalBytes: 0)
        }
    }

    // MARK: 묶음 계산

    /// Travel Atlas clusterMedia — 촬영 시각순, 날짜 변경·40분 초과·마지막 GPS에서 400m 초과면 새 묶음. 촬영일 없는 파일은 넣지 않는다.
    static func moments(_ files: [ArchiveFileRecord], calendar: Calendar) -> [[ArchiveFileRecord]] {
        let dated = files.filter { $0.metadata.captureDate != nil }.sorted { ($0.metadata.captureDate!, $0.id) < ($1.metadata.captureDate!, $1.id) }
        var groups: [[ArchiveFileRecord]] = []
        var lastPoint: (lat: Double, lon: Double)?
        for file in dated {
            let date = file.metadata.captureDate!
            let point = file.metadata.hasGPS ? (file.metadata.latitude!, file.metadata.longitude!) : nil
            if let previous = groups.last?.last?.metadata.captureDate,
               calendar.isDate(previous, inSameDayAs: date), date.timeIntervalSince(previous) <= momentGap,
               !(point != nil && lastPoint != nil && ArchiveGeo.distance(lastPoint!, point!) > momentDistance) {
                groups[groups.count - 1].append(file)
            } else {
                groups.append([file])
                lastPoint = nil
            }
            if let point { lastPoint = point }
        }
        return groups
    }

    /// 근거 문장 — 촬영 시간대, 같은 장소, 촬영일 없음.
    static func describe(_ group: [ArchiveFileRecord], calendar: Calendar) -> [String] {
        var evidence: [String] = []
        let dates = group.compactMap(\.metadata.captureDate).sorted()
        if let first = dates.first, let last = dates.last {
            evidence.append(calendar.isDate(first, inSameDayAs: last)
                ? "촬영 시간대 \(format(first, "yyyy-MM-dd HH:mm"))–\(format(last, "HH:mm"))"
                : "촬영 기간 \(format(first, "yyyy-MM-dd"))~\(format(last, "yyyy-MM-dd"))")
        }
        let points = group.filter(\.metadata.hasGPS).map { ($0.metadata.latitude!, $0.metadata.longitude!) }
        if let center = median(points), points.count >= 2 {
            let near = points.filter { ArchiveGeo.distance(center, $0) <= momentDistance }.count
            if Double(near) >= Double(points.count) * 0.8 { evidence.append("동일 장소에서 촬영 — \(near)개, 반경 \(Int(momentDistance))m") }
        }
        let undated = group.count - dates.count
        if undated > 0 { evidence.append("촬영일 없음 \(undated)개 — 수신일 기준으로 폴더를 정함") }
        return evidence
    }

    static func confidence(_ group: [ArchiveFileRecord], calendar: Calendar) -> ArchiveConfidence {
        let datedRatio = Double(group.filter { $0.metadata.captureDate != nil }.count) / Double(max(group.count, 1))
        let momentCount = moments(group, calendar: calendar).count
        if datedRatio >= 0.8 && momentCount <= 3 { return .high }
        if datedRatio >= 0.5 { return .medium }
        return .low
    }

    static func items(_ group: [ArchiveFileRecord], category: String, input: ArchiveClassifierInput) -> [ArchiveProposalItem] {
        group.map { file in
            ArchiveProposalItem(fileID: file.id, destinationDirectory: ArchiveTemplate.render(
                ArchiveTemplate.defaultTemplate, root: input.root, category: category, record: file, calendar: input.calendar))
        }
    }

    static func kind(of file: ArchiveFileRecord) -> ArchiveFileKind {
        ArchiveFileKind.of(ext: file.metadata.ext.isEmpty ? (file.fileName as NSString).pathExtension : file.metadata.ext)
    }

    static func dominantKind(_ group: [ArchiveFileRecord]) -> ArchiveFileKind {
        Dictionary(grouping: group, by: kind(of:)).max { ($0.value.count, $1.key.rawValue) < ($1.value.count, $0.key.rawValue) }?.key ?? .other
    }

    static func median(_ points: [(Double, Double)]) -> (lat: Double, lon: Double)? {
        guard !points.isEmpty else { return nil }
        func med(_ xs: [Double]) -> Double {
            let s = xs.sorted()
            return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        return (med(points.map(\.0)), med(points.map(\.1)))
    }

    static func key(_ kind: ArchiveProposalKind, _ ids: [String], salt: String = "") -> String {
        let digest = SHA256.hash(data: Data((kind.rawValue + salt + ids.sorted().joined(separator: ",")).utf8))
        return kind.rawValue + "-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
