import Foundation

// MARK: - Smart Archive — 세부 분류 추천 · 세부 모음(하위 폴더) 적용 (v0.1.2_B3 동일 빌드 수리 2차)
//
// 최상위 모음 안에서 "어떻게 나누면 좋을지" 여러 방법을 계산해 순위를 매긴다. 사용자가 고르고 고친 뒤 승인해야 실제 폴더가 바뀐다.
// 방법: 활동(촬영 시간 간격) · 날짜 · 장소(GPS 근접) · 시간+장소 · 전송 세션 · 파일명 패턴 · 유사 장면(feature print) · 월(여러 달일 때만)
//       · 기존 세부 모음에 이어 붙이기(증분 — 이미 승인된 세부 모음과 시간·장면이 가까운 새 파일).
// 메타데이터가 없다는 이유로 같은 활동으로 묶지 않는다(촬영일 없는 파일은 시간 방법에서 "미분류").
// 이미 세부 모음에 들어간 파일(사용자가 승인한 분류)은 다시 나누지 않는다 — 입력에서 빼고 "이미 분류됨"으로 센다.
//
// 순위 점수(문서화된 휴리스틱 — 실제 사용자 데이터로 가중치를 검증하지 않았다):
//   score = 0.45·적용률 + 0.25·균형(1 − 최대 그룹 비율) + 0.15·(1 − 1장 그룹 비율) + 0.15·근거 신뢰도(높음 1 · 보통 0.6 · 낮음 0.3)
//   제외: 그룹 2개 미만 · 30개 초과 · 적용률 30% 미만 · 같은 분할을 낸 더 높은 순위 방법이 있음.
// 한 파일의 실제 위치는 하나다: 세부 모음(물리) = 하위 폴더, 다른 세부 모음 소속은 가상. 상위 모음 소속은 유지한다.

nonisolated enum ArchiveSubgroupMethod: String, Sendable, CaseIterable {
    case existing, activity, day, location, timeLocation, session, filename, visual, month
    /// v0.1.3 B9 — 받은 폴더 구조 · 파일 종류 · 연도.
    case folder, kind, year

    var label: String {
        switch self {
        case .existing: return "기존 세부 모음에 추가"
        case .activity: return "촬영 시간대(활동)별"
        case .day: return "촬영일별"
        case .location: return "장소별"
        case .timeLocation: return "촬영 시간 + 장소"
        case .session: return "전송 묶음별"
        case .filename: return "파일 이름 유형별"
        case .visual: return "유사 장면별"
        case .month: return "월별"
        case .folder: return "받은 폴더별"
        case .kind: return "파일 종류별"
        case .year: return "연도별"
        }
    }
}

nonisolated struct ArchiveSubgroupInput: Equatable, Sendable {
    var fileID: String
    var fileName: String
    var captureDate: Date?
    var latitude: Double?
    var longitude: Double?
    var sessionID: String?
    var receivedAt: Date
    var featurePrint: Data?
    /// 폴더 항목 안 파일이면 그 폴더와 하위 폴더("폴더/하위") — 받은 폴더 구조로 나누는 근거(B9). 낱개 파일은 nil.
    var sourceGroup: String? = nil
    /// 파일 종류(B9). nil이면 종류 방법에 쓰지 않는다.
    var kind: ArchiveFileKind? = nil
}

nonisolated struct ArchiveExistingSubgroup: Equatable, Sendable {
    var collectionID: String
    var name: String
    var memberDates: [Date]
    var memberPrints: [Data]
}

nonisolated struct ArchiveSubgroupCandidate: Equatable, Sendable, Identifiable {
    var id: String { name + "|" + (fileIDs.first ?? "") }
    var name: String
    var fileIDs: [String]
    var evidence: String
    /// 기존 세부 모음에 추가하는 경우 그 모음.
    var existingCollectionID: String? = nil
}

nonisolated enum ArchiveReliability: String, Sendable {
    case high = "높음", medium = "보통", low = "낮음"
    var weight: Double { self == .high ? 1 : self == .medium ? 0.6 : 0.3 }
}

nonisolated struct ArchiveSubgroupSuggestion: Equatable, Sendable, Identifiable {
    var id: String { method.rawValue }
    var method: ArchiveSubgroupMethod
    var groups: [ArchiveSubgroupCandidate]
    var unclassified: [String]
    var total: Int
    /// 이 방법에 필요한 메타데이터가 있는 파일 비율(0…1).
    var metadataCoverage: Double
    var alreadyClassified: Int
    var reliability: ArchiveReliability
    var evidence: String
    var score: Double

    var applicable: Int { groups.reduce(0) { $0 + $1.fileIDs.count } }
    var sizes: (min: Int, median: Int, max: Int) {
        let s = groups.map(\.fileIDs.count).sorted()
        return (s.first ?? 0, s.isEmpty ? 0 : s[s.count / 2], s.last ?? 0)
    }
}

nonisolated enum ArchiveSubgroupEngine {
    static let activityGap: TimeInterval = 3 * 3600
    static let locationRadiusKm = 1.0
    static let visualDistance: Float = 0.35

    static func suggestions(_ inputs: [ArchiveSubgroupInput], existing: [ArchiveExistingSubgroup] = [], alreadyClassified: Int = 0,
                            calendar: Calendar = .current,
                            distance: (Data?, Data?) -> Float? = ArchiveImageAnalyzer.distance) -> [ArchiveSubgroupSuggestion] {
        guard !inputs.isEmpty else { return [] }
        let total = inputs.count
        let dated = inputs.filter { $0.captureDate != nil }
        let located = inputs.filter { ArchiveGeo.isValid(latitude: $0.latitude, longitude: $0.longitude) }
        var raw: [(ArchiveSubgroupMethod, [ArchiveSubgroupCandidate], Double, ArchiveReliability, String)] = []
        if !existing.isEmpty {
            raw.append((.existing, existingMatches(inputs, existing, distance: distance), 1, .high, "이미 승인한 세부 모음과 촬영 시각(3시간 이내) 또는 장면이 가까운 파일"))
        }
        raw.append((.activity, activity(dated, calendar: calendar), ratio(dated.count, total), .high, "촬영 시각 사이 간격이 3시간을 넘으면 다른 활동으로 나눔"))
        raw.append((.day, byKey(dated, calendar: calendar) { dayName($0.captureDate!, calendar) }, ratio(dated.count, total), .high, "촬영일(EXIF·파일 정보)"))
        raw.append((.location, location(located), ratio(located.count, total), .high, "GPS 좌표가 1km 안에 모인 곳끼리"))
        raw.append((.timeLocation, timeLocation(dated, calendar: calendar), ratio(dated.count, total), .medium, "활동(시간) 묶음을 장소로 한 번 더 나눔(GPS 없는 파일은 시간 묶음 그대로)"))
        let sessions = inputs.filter { $0.sessionID != nil }
        raw.append((.session, sessionGroups(sessions, calendar: calendar), ratio(sessions.count, total), .medium, "같은 전송으로 받은 파일"))
        raw.append((.filename, byKey(inputs, calendar: calendar) { pattern($0.fileName) }, 1, .low, "파일 이름 앞부분 유형(예: KakaoTalk_, IMG_, Screenshot)"))
        let printed = inputs.filter { $0.featurePrint != nil }
        raw.append((.visual, visual(printed, distance: distance), ratio(printed.count, total), .medium, "이미지 특징(Vision feature print)이 비슷한 사진끼리 — 휴리스틱"))
        let months = Set(dated.map { calendar.dateComponents([.year, .month], from: $0.captureDate!) })
        if months.count > 1 {
            raw.append((.month, byKey(dated, calendar: calendar) { monthName($0.captureDate!, calendar) }, ratio(dated.count, total), .high, "촬영 월"))
        }
        let years = Set(dated.map { calendar.component(.year, from: $0.captureDate!) })
        if years.count > 1 {
            raw.append((.year, byKey(dated, calendar: calendar) { "\(calendar.component(.year, from: $0.captureDate!))년" }, ratio(dated.count, total), .high, "촬영 연도"))
        }
        let grouped = inputs.filter { $0.sourceGroup != nil }
        if !grouped.isEmpty {
            raw.append((.folder, byKey(grouped, calendar: calendar) { $0.sourceGroup! }, ratio(grouped.count, total), .high, "받은 폴더와 그 안의 하위 폴더 구조 그대로"))
        }
        let kinded = inputs.filter { $0.kind != nil }
        if !kinded.isEmpty {
            raw.append((.kind, byKey(kinded, calendar: calendar) { $0.kind!.label }, ratio(kinded.count, total), .medium, "파일 종류(사진·동영상·문서 등 — 확장자 기준)"))
        }
        var result: [ArchiveSubgroupSuggestion] = []
        for (method, groups, coverage, reliability, evidence) in raw {
            let kept = groups.filter { !$0.fileIDs.isEmpty }
            let classified = Set(kept.flatMap(\.fileIDs))
            let applicable = classified.count
            let minimumGroups = method == .existing ? 1 : 2
            guard kept.count >= minimumGroups, kept.count <= 30, Double(applicable) / Double(total) >= 0.3 else { continue }
            guard !kept.allSatisfy({ $0.fileIDs.count == 1 }) else { continue }
            let maxShare = Double(kept.map(\.fileIDs.count).max() ?? 0) / Double(max(applicable, 1))
            let singles = Double(kept.filter { $0.fileIDs.count == 1 }.count) / Double(kept.count)
            let balance = method == .existing ? 1 : 1 - maxShare
            let score = 0.45 * Double(applicable) / Double(total) + 0.25 * balance + 0.15 * (1 - singles) + 0.15 * reliability.weight
            result.append(ArchiveSubgroupSuggestion(method: method, groups: kept, unclassified: inputs.map(\.fileID).filter { !classified.contains($0) },
                                                    total: total, metadataCoverage: coverage, alreadyClassified: alreadyClassified,
                                                    reliability: reliability, evidence: evidence, score: score))
        }
        result.sort { $0.score != $1.score ? $0.score > $1.score : $0.method.rawValue < $1.method.rawValue }
        // 같은 분할(그룹 구성)을 낸 방법은 더 높은 순위 하나만 — 단순 연/월 분류가 반복 제안되지 않게.
        var seen = Set<String>()
        return result.filter { s in
            let signature = s.groups.map { $0.fileIDs.sorted().joined(separator: ",") }.sorted().joined(separator: "|")
            return seen.insert(signature).inserted
        }
    }

    // MARK: 방법별

    static func activity(_ items: [ArchiveSubgroupInput], calendar: Calendar) -> [ArchiveSubgroupCandidate] {
        let sorted = items.sorted { $0.captureDate! < $1.captureDate! }
        var clusters: [[ArchiveSubgroupInput]] = []
        for item in sorted {
            if let last = clusters.last?.last, item.captureDate!.timeIntervalSince(last.captureDate!) <= activityGap {
                clusters[clusters.count - 1].append(item)
            } else {
                clusters.append([item])
            }
        }
        return clusters.map { c in
            ArchiveSubgroupCandidate(name: rangeName(c.first!.captureDate!, c.last!.captureDate!, calendar), fileIDs: c.map(\.fileID),
                                     evidence: "\(c.count)장 · \(rangeName(c.first!.captureDate!, c.last!.captureDate!, calendar))")
        }
    }

    static func location(_ items: [ArchiveSubgroupInput]) -> [ArchiveSubgroupCandidate] {
        var clusters: [(lat: Double, lon: Double, items: [ArchiveSubgroupInput])] = []
        for item in items {
            guard let lat = item.latitude, let lon = item.longitude else { continue }
            if let index = clusters.firstIndex(where: { km($0.lat, $0.lon, lat, lon) <= locationRadiusKm }) {
                let n = Double(clusters[index].items.count)
                clusters[index].lat = (clusters[index].lat * n + lat) / (n + 1)
                clusters[index].lon = (clusters[index].lon * n + lon) / (n + 1)
                clusters[index].items.append(item)
            } else {
                clusters.append((lat, lon, [item]))
            }
        }
        return clusters.sorted { $0.items.count > $1.items.count }.enumerated().map { index, c in
            ArchiveSubgroupCandidate(name: "장소 \(index + 1)", fileIDs: c.items.map(\.fileID),
                                     evidence: String(format: "%d장 · 위도 %.3f, 경도 %.3f 근처(반경 1km)", c.items.count, c.lat, c.lon))
        }
    }

    static func timeLocation(_ items: [ArchiveSubgroupInput], calendar: Calendar) -> [ArchiveSubgroupCandidate] {
        let byID = Dictionary(items.map { ($0.fileID, $0) }, uniquingKeysWith: { a, _ in a })
        var places: [String: String] = [:]
        for place in location(items.filter { ArchiveGeo.isValid(latitude: $0.latitude, longitude: $0.longitude) }) {
            for id in place.fileIDs { places[id] = place.name }
        }
        return activity(items, calendar: calendar).flatMap { group -> [ArchiveSubgroupCandidate] in
            let split = Dictionary(grouping: group.fileIDs) { places[$0] ?? "" }
            guard split.count > 1 else { return [group] }
            return split.sorted { $0.key < $1.key }.map { place, ids in
                let dates = ids.compactMap { byID[$0]?.captureDate }.sorted()
                let name = rangeName(dates.first!, dates.last!, calendar) + (place.isEmpty ? " · 위치 없음" : " · \(place)")
                return ArchiveSubgroupCandidate(name: name, fileIDs: ids, evidence: "\(ids.count)장 · \(name)")
            }
        }
    }

    static func sessionGroups(_ items: [ArchiveSubgroupInput], calendar: Calendar) -> [ArchiveSubgroupCandidate] {
        Dictionary(grouping: items) { $0.sessionID ?? "" }.values.map { group in
            let first = group.map(\.receivedAt).min() ?? Date()
            return ArchiveSubgroupCandidate(name: "전송 \(shortTime(first, calendar))", fileIDs: group.map(\.fileID).sorted(), evidence: "\(group.count)개 · 같은 전송")
        }.sorted { $0.name < $1.name }
    }

    static func visual(_ items: [ArchiveSubgroupInput], distance: (Data?, Data?) -> Float?) -> [ArchiveSubgroupCandidate] {
        var clusters: [(seed: Data, ids: [String])] = []
        for item in items {
            guard let print = item.featurePrint else { continue }
            if let index = clusters.firstIndex(where: { (distance($0.seed, print) ?? 9) <= visualDistance }) {
                clusters[index].ids.append(item.fileID)
            } else {
                clusters.append((print, [item.fileID]))
            }
        }
        return clusters.sorted { $0.ids.count > $1.ids.count }.enumerated().map { index, c in
            ArchiveSubgroupCandidate(name: "유사 장면 \(index + 1)", fileIDs: c.ids, evidence: "\(c.ids.count)장 · 이미지 특징이 비슷함")
        }
    }

    static func existingMatches(_ items: [ArchiveSubgroupInput], _ existing: [ArchiveExistingSubgroup],
                                distance: (Data?, Data?) -> Float?) -> [ArchiveSubgroupCandidate] {
        var assigned: [String: [String]] = [:]
        for item in items {
            let match = existing.first { sub in
                if let date = item.captureDate, sub.memberDates.contains(where: { abs($0.timeIntervalSince(date)) <= activityGap }) { return true }
                if let print = item.featurePrint, sub.memberPrints.prefix(20).contains(where: { (distance($0, print) ?? 9) <= visualDistance }) { return true }
                return false
            }
            if let match { assigned[match.collectionID, default: []].append(item.fileID) }
        }
        return existing.compactMap { sub in
            guard let ids = assigned[sub.collectionID] else { return nil }
            return ArchiveSubgroupCandidate(name: sub.name, fileIDs: ids, evidence: "\(ids.count)장 · 기존 세부 모음 '\(sub.name)'과 가까움", existingCollectionID: sub.collectionID)
        }
    }

    static func byKey(_ items: [ArchiveSubgroupInput], calendar: Calendar, key: (ArchiveSubgroupInput) -> String) -> [ArchiveSubgroupCandidate] {
        Dictionary(grouping: items, by: key).map { name, group in
            ArchiveSubgroupCandidate(name: name, fileIDs: group.map(\.fileID).sorted(), evidence: "\(group.count)개 · \(name)")
        }.sorted { $0.name < $1.name }
    }

    // MARK: 이름 · 거리

    static func pattern(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let lower = base.lowercased()
        if lower.hasPrefix("kakaotalk") { return "카카오톡" }
        if lower.hasPrefix("screenshot") || lower.hasPrefix("스크린샷") { return "스크린샷" }
        if lower.hasPrefix("img_") || lower.hasPrefix("img-") { return "카메라(IMG_)" }
        if lower.hasPrefix("dsc") { return "카메라(DSC)" }
        if lower.hasPrefix("vid") || lower.hasPrefix("mov") { return "동영상" }
        if base.range(of: #"^\d{8}_\d{6}"#, options: .regularExpression) != nil { return "휴대폰 카메라(날짜형)" }
        if base.range(of: #"^\d{10,}$"#, options: .regularExpression) != nil { return "숫자형(앱 저장)" }
        let prefix = base.prefix { !$0.isNumber && $0 != "_" && $0 != "-" && $0 != " " }
        return prefix.isEmpty ? "기타" : String(prefix.prefix(20))
    }

    static func km(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0, dLat = (lat2 - lat1) * .pi / 180, dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    static func ratio(_ n: Int, _ total: Int) -> Double { total == 0 ? 0 : Double(n) / Double(total) }

    static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = format
        return f
    }
    static func dayName(_ d: Date, _ c: Calendar) -> String { formatter("yyyy-MM-dd (E)", c).string(from: d) }
    static func monthName(_ d: Date, _ c: Calendar) -> String { formatter("yyyy년 M월", c).string(from: d) }
    static func shortTime(_ d: Date, _ c: Calendar) -> String { formatter("M월 d일 HH:mm", c).string(from: d) }
    static func rangeName(_ a: Date, _ b: Date, _ c: Calendar) -> String {
        let day = formatter("M월 d일", c), hour = formatter("HH:mm", c)
        if c.isDate(a, inSameDayAs: b) { return "\(day.string(from: a)) \(hour.string(from: a))–\(hour.string(from: b))" }
        return "\(day.string(from: a))–\(day.string(from: b))"
    }
}

// MARK: - 세부 모음 저장 · 적용 계획

nonisolated struct ArchiveSubgroupDraft: Equatable, Sendable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var fileIDs: [String]
    var existingCollectionID: String? = nil
}

nonisolated enum ArchiveSubgroupEntryStatus: Equatable, Sendable {
    case move, alreadyThere, renamed, missing, notStoredHere

    var label: String {
        switch self {
        case .move: return "옮김"
        case .alreadyThere: return "이미 그 폴더"
        case .renamed: return "같은 이름 있음 → 새 이름"
        case .missing: return "파일 없음(건너뜀)"
        case .notStoredHere: return "이 모음 폴더에 없음(건너뜀)"
        }
    }
    var willMove: Bool { self == .move || self == .renamed }
}

nonisolated struct ArchiveSubgroupEntry: Equatable, Sendable, Identifiable {
    var id: String { fileID }
    var fileID: String
    var fileName: String
    var draftID: String
    var source: String
    var destination: String
    var status: ArchiveSubgroupEntryStatus
}

nonisolated struct ArchiveSubgroupPlan: Equatable, Sendable {
    var parentID: String
    var root: String
    var drafts: [ArchiveSubgroupDraft]
    var folders: [String: String]   // draftID → 상대 폴더
    var entries: [ArchiveSubgroupEntry]
    var issues: [String]

    var moving: [ArchiveSubgroupEntry] { entries.filter(\.status.willMove) }
    var canExecute: Bool { issues.isEmpty && !moving.isEmpty }
}

nonisolated enum ArchiveSubgroupPlanner {
    /// 세부 모음 폴더 이름(상대) — 상위 모음 폴더 아래.
    static func folder(parentFolder: String, name: String) -> String {
        (parentFolder as NSString).appendingPathComponent(ArchiveCollectionName.folderName(name))
    }

    /// 상위 모음 폴더에 실제로 보관된 파일만 옮긴다(가상 소속·다른 모음 폴더의 파일은 건너뜀). 덮어쓰지 않는다.
    static func plan(parent: ArchiveCollection, drafts: [ArchiveSubgroupDraft], records: [String: ArchiveFileRecord], primaryByFile: [String: String],
                     existingFolders: [String: String], root: String,
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ArchiveSubgroupPlan {
        let rootPath = root.hasSuffix("/") ? String(root.dropLast()) : root
        var issues: [String] = []
        guard let parentFolder = parent.physicalFolder else {
            return ArchiveSubgroupPlan(parentID: parent.id, root: rootPath, drafts: drafts, folders: [:], entries: [],
                                       issues: ["이 모음은 아직 보관 폴더가 없습니다 — 먼저 보관한 뒤 세부 모음으로 나눌 수 있습니다"])
        }
        var folders: [String: String] = [:]
        var seenNames = Set<String>()
        for draft in drafts {
            guard let name = ArchiveCollectionName.normalize(draft.name) else { issues.append("이름이 빈 세부 모음이 있습니다"); continue }
            if !seenNames.insert(ArchiveCollectionName.key(name)).inserted { issues.append("세부 모음 이름 '\(name)'이 겹칩니다") }
            folders[draft.id] = draft.existingCollectionID.flatMap { existingFolders[$0] } ?? folder(parentFolder: parentFolder, name: name)
        }
        var reserved: [String: Set<String>] = [:]
        var entries: [ArchiveSubgroupEntry] = []
        for draft in drafts {
            guard let relative = folders[draft.id] else { continue }
            let directory = (rootPath as NSString).appendingPathComponent(relative)
            for id in draft.fileIDs {
                guard let record = records[id] else { continue }
                let source = record.currentPath ?? record.lastKnownPath
                let name = (source as NSString).lastPathComponent
                var status: ArchiveSubgroupEntryStatus = .move
                var destination = (directory as NSString).appendingPathComponent(name)
                if record.currentPath == nil || !fileExists(source) {
                    status = .missing
                } else if primaryByFile[id] != parent.id && primaryByFile[id] != draft.existingCollectionID {
                    status = .notStoredHere
                } else if ArchiveCollectionName.key((source as NSString).deletingLastPathComponent) == ArchiveCollectionName.key(directory) {
                    status = .alreadyThere
                } else {
                    var taken = reserved[directory, default: []]
                    var candidate = name
                    var n = 2
                    while fileExists((directory as NSString).appendingPathComponent(candidate)) || taken.contains(candidate.lowercased()) {
                        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                        candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
                        n += 1
                    }
                    if candidate != name { status = .renamed }
                    taken.insert(candidate.lowercased())
                    reserved[directory] = taken
                    destination = (directory as NSString).appendingPathComponent(candidate)
                }
                entries.append(ArchiveSubgroupEntry(fileID: id, fileName: name, draftID: draft.id, source: source, destination: destination, status: status))
            }
        }
        if !fileExists(rootPath) { issues.append("보관 위치를 찾을 수 없습니다: \(rootPath)") }
        return ArchiveSubgroupPlan(parentID: parent.id, root: rootPath, drafts: drafts, folders: folders, entries: entries, issues: issues)
    }
}

nonisolated struct ArchiveSubgroupResult: Equatable, Sendable {
    var batchID: String
    var created: [String] = []
    var moved = 0
    var failures: [String] = []
    /// 초안 → 세부 모음(B9 — 같은 초안의 폴더 안 파일을 같은 세부 모음에 논리로 넣는 데 쓴다).
    var targets: [String: String] = [:]
}

nonisolated extension ArchiveStore {
    func subgroups(of parentID: String) throws -> [ArchiveCollection] {
        try db.perform { try $0.query("SELECT * FROM collections WHERE parent_id = ? ORDER BY name", [.text(parentID)]) }.map(Self.collection(from:))
    }

    /// 세부 모음을 만든다(이름은 "상위 · 세부"로 저장 — 모음 이름은 전체에서 겹치지 않아야 한다).
    func createSubgroup(parent: ArchiveCollection, name rawName: String, folder: String, now: Date = Date()) throws -> ArchiveCollection {
        guard let name = ArchiveCollectionName.normalize(rawName) else { throw ArchiveCollectionError.emptyName }
        let created = try createCollection(name: "\(parent.name) · \(name)", archiveFolder: folder, now: now)
        try db.perform { try $0.execute("UPDATE collections SET parent_id = ? WHERE id = ?", [.text(parent.id), .text(created.id)]) }
        return try collection(id: created.id) ?? created
    }
}

nonisolated enum ArchiveSubgroupExecutor {
    /// 승인한 계획을 실행한다: 세부 모음을 만들고(기존이면 그대로), 파일을 하위 폴더로 옮긴다(relocate · 저널).
    /// 소속: 세부 모음 = 직접 지정 + 물리 모음, 상위 모음 소속은 유지. 한 묶음이라 되돌리기로 함께 돌아간다.
    static func execute(_ plan: ArchiveSubgroupPlan, parent: ArchiveCollection, store: ArchiveStore, mover: ArchiveMover,
                        batchID: String = UUID().uuidString, now: Date = Date()) -> ArchiveSubgroupResult {
        var result = ArchiveSubgroupResult(batchID: batchID)
        var targets: [String: String] = [:]   // draftID → collectionID
        for draft in plan.drafts where plan.moving.contains(where: { $0.draftID == draft.id }) {
            if let existing = draft.existingCollectionID { targets[draft.id] = existing; continue }
            do {
                let created = try store.createSubgroup(parent: parent, name: draft.name, folder: plan.folders[draft.id] ?? draft.name, now: now)
                targets[draft.id] = created.id
                result.created.append(created.id)
            } catch {
                result.failures.append("\(draft.name): \(error)")
            }
        }
        var requests: [ArchiveMoveRequest] = []
        for entry in plan.moving {
            guard let target = targets[entry.draftID],
                  let before = try? store.assignmentSnapshot(fileID: entry.fileID, collectionIDs: [target, parent.id]) else { continue }
            var after = before
            after.memberships = before.memberships.map { m in
                m.collectionID == target ? ArchiveMembershipState(collectionID: target, source: ArchiveMembershipSource.user.rawValue, excluded: false) : m
            }
            after.primaryCollectionID = target
            requests.append(ArchiveMoveRequest(fileID: entry.fileID, destinationDirectory: (entry.destination as NSString).deletingLastPathComponent,
                                               relocateArchived: true, change: ArchiveAssignmentChange(before: before, after: after)))
        }
        for outcome in mover.archive(requests, batchID: batchID) {
            if let error = outcome.error { result.failures.append("\((try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID): \(error.description)") }
            else { result.moved += 1 }
        }
        // 아무것도 옮기지 못한 새 세부 모음은 지운다(빈 모음이 남지 않게).
        for id in result.created where ((try? store.storedFileIDs(in: id)) ?? []).isEmpty {
            try? store.deleteCollection(id: id)
            targets = targets.filter { $0.value != id }
        }
        result.created = result.created.filter { id in targets.values.contains(id) }
        result.targets = targets
        return result
    }

    /// 되돌리기 뒤 정리(GUI QA에서 발견): 소속도 실제 보관 파일도 없는 세부 모음을 지우고, 그 하위 폴더가 비었으면 rmdir로만 지운다.
    /// 세부 모음이 모두 사라진 상위 모음의 Auto-Review 상태가 "적용함"이면 "제안 준비됨"으로 되돌린다. 지운 세부 모음 수.
    @discardableResult
    static func cleanupEmptySubgroups(store: ArchiveStore, root: String) -> Int {
        guard let subs = try? store.db.perform({ try $0.query("""
            SELECT c.id, c.parent_id, c.archive_folder FROM collections c WHERE c.parent_id IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM collection_members m WHERE m.collection_id = c.id)
              AND NOT EXISTS (SELECT 1 FROM file_records f WHERE f.primary_collection_id = c.id)
              AND NOT EXISTS (SELECT 1 FROM nested_members n WHERE n.collection_id = c.id)
            """) }) else { return 0 }
        var folders: [String] = []
        var parents = Set<String>()
        var removed = 0
        for row in subs {
            guard let id = row.string("id"), (try? store.deleteCollection(id: id)) != nil else { continue }
            removed += 1
            if let parent = row.string("parent_id") { parents.insert(parent) }
            if let folder = row.string("archive_folder") { folders.append((root as NSString).appendingPathComponent(folder)) }
        }
        _ = ArchiveFolderCleanup.removeEmptyFolders(folders, root: root)
        for parent in parents where ((try? store.subgroups(of: parent)) ?? []).isEmpty {
            if (try? store.collectionReview(parent))??.state == .applied { try? store.setReviewState(parent, .suggestionsReady) }
        }
        return removed
    }
}
