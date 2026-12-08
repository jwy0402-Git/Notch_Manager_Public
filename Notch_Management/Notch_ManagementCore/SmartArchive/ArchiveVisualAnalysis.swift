import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Vision

// MARK: - Smart Archive — 사진 특징 · 유사 사진 그룹 · 보존본 추천 (v0.1.2_B3 동일 빌드 수리 2차)
//
// 특징(파일별, file_features에 캐시 — 같은 내용·같은 알고리즘 버전이면 다시 계산하지 않음 = 증분):
//   dHash(64비트, 9×8 회색 차이) · Vision feature print(512px 정규화 썸네일) · 선명도(라플라시안 분산, 256px) · 픽셀 크기
//   · 메타데이터 점수(촬영일·GPS·카메라) · 편집 흔적(EXIF Software가 편집기).
// 유사 판정(합성 이미지로만 보정한 휴리스틱 — 실제 사진 분포로 검증하지 않았다):
//   같은 사진의 변형(압축·크기 변경·가벼운 편집) = dHash 거리 ≤ 8 이고 가로세로 비율 차이 ≤ 2%
//   연속 촬영·유사 장면 = feature print 거리 ≤ 0.25 이고 촬영 시각 차이 ≤ 10분(둘 다 촬영일이 있을 때만)
// 유사 사진은 자동으로 격리하지 않는다 — 추천 보존본과 근거를 보이고 사용자가 고른다. 근거가 부족하면 "원본"이라고 단정하지 않는다.

nonisolated struct ArchiveImageFeatures: Equatable, Sendable {
    static let version = 1
    var dhash: UInt64
    var featurePrint: Data?
    var sharpness: Double
    var pixelWidth: Int
    var pixelHeight: Int
    /// 촬영일(+1) · GPS(+1) · 카메라 제조사/모델(+1).
    var metadataScore: Int
    var edited: Bool

    var pixels: Int { pixelWidth * pixelHeight }
    var aspect: Double { pixelHeight == 0 ? 0 : Double(pixelWidth) / Double(pixelHeight) }
}

nonisolated enum ArchiveImageAnalyzer {
    static let editors = ["photoshop", "lightroom", "snapseed", "vsco", "gimp", "pixelmator", "affinity", "picsart", "meitu", "snow", "b612", "foodie", "editor"]

    /// 사진 파일의 특징. 열 수 없는 형식이면 nil(그 파일은 유사 사진·장면 분류에서 빠진다).
    static func features(of url: URL, visionPrint: Bool = true) -> ArchiveImageFeatures? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 512]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var score = 0
        if exif[kCGImagePropertyExifDateTimeOriginal] != nil { score += 1 }
        if props[kCGImagePropertyGPSDictionary] != nil { score += 1 }
        if tiff[kCGImagePropertyTIFFMake] != nil || tiff[kCGImagePropertyTIFFModel] != nil { score += 1 }
        let software = (tiff[kCGImagePropertyTIFFSoftware] as? String ?? "").lowercased()
        let name = url.lastPathComponent.lowercased()
        let edited = editors.contains { software.contains($0) } || name.contains("edited") || name.contains("편집")
        return ArchiveImageFeatures(dhash: dhash(thumb), featurePrint: visionPrint ? featurePrint(thumb) : nil, sharpness: sharpness(thumb),
                                    pixelWidth: width, pixelHeight: height, metadataScore: score, edited: edited)
    }

    static func dhash(_ image: CGImage) -> UInt64 {
        guard let ctx = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        guard let data = ctx.data else { return 0 }
        let p = data.assumingMemoryBound(to: UInt8.self)
        var hash: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 { hash = (hash << 1) | (p[y * 9 + x] > p[y * 9 + x + 1] ? 1 : 0) } }
        return hash
    }

    /// 라플라시안 분산(256px 회색) — 클수록 선명. 같은 그룹 안에서 비교용(절대값 기준 없음).
    static func sharpness(_ image: CGImage) -> Double {
        let side = 256
        let scale = Double(side) / Double(max(image.width, image.height, 1))
        let w = max(3, Int(Double(image.width) * scale)), h = max(3, Int(Double(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return 0 }
        let p = data.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, sumSq = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Double(p[y * w + x]) * 4
                let v = c - Double(p[(y - 1) * w + x]) - Double(p[(y + 1) * w + x]) - Double(p[y * w + x - 1]) - Double(p[y * w + x + 1])
                sum += v; sumSq += v * v; n += 1
            }
        }
        guard n > 0 else { return 0 }
        let mean = sum / n
        return sumSq / n - mean * mean
    }

    static func featurePrint(_ image: CGImage) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            guard let observation = request.results?.first else { return nil }
            return try NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
        } catch {
            return nil
        }
    }

    /// 한 번의 분석 동안 feature print를 한 번만 디코딩한다(쌍마다 NSKeyedUnarchiver를 부르면 3,000장에서 수십 초).
    static func memoizedDistance() -> (Data?, Data?) -> Float? {
        let cache = FeaturePrintCache()
        return { a, b in cache.distance(a, b) }
    }

    final class FeaturePrintCache {
        private var decoded: [Data: VNFeaturePrintObservation] = [:]
        func observation(_ data: Data) -> VNFeaturePrintObservation? {
            if let hit = decoded[data] { return hit }
            guard let o = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data) else { return nil }
            decoded[data] = o
            return o
        }
        func distance(_ a: Data?, _ b: Data?) -> Float? {
            guard let a, let b, let oa = observation(a), let ob = observation(b) else { return nil }
            var d: Float = 0
            do { try oa.computeDistance(&d, to: ob) } catch { return nil }
            return d
        }
    }

    static func distance(_ a: Data?, _ b: Data?) -> Float? {
        guard let a, let b,
              let oa = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: a),
              let ob = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: b) else { return nil }
        var d: Float = 0
        do { try oa.computeDistance(&d, to: ob) } catch { return nil }
        return d
    }
}

// MARK: - 캐시 (file_features)

nonisolated extension ArchiveStore {
    func cachedFeatures(fileID: String, contentSHA: String?) throws -> ArchiveImageFeatures? {
        guard let row = try db.perform({ try $0.query("SELECT * FROM file_features WHERE file_id = ?", [.text(fileID)]) }).first,
              Int(row.int("version") ?? 0) == ArchiveImageFeatures.version, row.string("content_sha") == contentSHA else { return nil }
        return ArchiveImageFeatures(dhash: UInt64(bitPattern: row.int("dhash") ?? 0), featurePrint: row.data("feature"), sharpness: row.double("sharpness") ?? 0,
                                    pixelWidth: Int(row.int("pixel_width") ?? 0), pixelHeight: Int(row.int("pixel_height") ?? 0),
                                    metadataScore: Int(row.int("metadata_score") ?? 0), edited: (row.int("edited") ?? 0) != 0)
    }

    func saveFeatures(_ f: ArchiveImageFeatures, fileID: String, contentSHA: String?, now: Date = Date()) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO file_features (file_id, version, content_sha, dhash, feature, sharpness, pixel_width, pixel_height, metadata_score, edited, computed_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(file_id) DO UPDATE SET version = excluded.version, content_sha = excluded.content_sha, dhash = excluded.dhash,
                    feature = excluded.feature, sharpness = excluded.sharpness, pixel_width = excluded.pixel_width, pixel_height = excluded.pixel_height,
                    metadata_score = excluded.metadata_score, edited = excluded.edited, computed_at = excluded.computed_at
                """, [.text(fileID), .int(Int64(ArchiveImageFeatures.version)), ArchiveSQLValue(contentSHA), .int(Int64(bitPattern: f.dhash)),
                      ArchiveSQLValue(f.featurePrint), .real(f.sharpness), .int(Int64(f.pixelWidth)), .int(Int64(f.pixelHeight)),
                      .int(Int64(f.metadataScore)), .int(f.edited ? 1 : 0), ArchiveSQLValue(now)])
        }
    }

    func reviewDecisions(collectionID: String) throws -> [String: String] {
        var result: [String: String] = [:]
        for row in try db.perform({ try $0.query("SELECT group_key, decision FROM review_decisions WHERE collection_id = ?", [.text(collectionID)]) }) {
            if let k = row.string("group_key"), let d = row.string("decision") { result[k] = d }
        }
        return result
    }

    func setReviewDecision(collectionID: String, groupKey: String, kind: String, decision: String, keeperID: String?, now: Date = Date()) throws {
        try db.perform { db in
            try db.execute("""
                INSERT INTO review_decisions (collection_id, group_key, kind, decision, keeper_id, decided_at) VALUES (?,?,?,?,?,?)
                ON CONFLICT(collection_id, group_key) DO UPDATE SET decision = excluded.decision, keeper_id = excluded.keeper_id, decided_at = excluded.decided_at
                """, [.text(collectionID), .text(groupKey), .text(kind), .text(decision), ArchiveSQLValue(keeperID), ArchiveSQLValue(now)])
        }
    }
}

// MARK: - 유사 사진 그룹

nonisolated enum ArchiveSimilarKind: String, Sendable {
    /// 같은 사진의 압축·크기 변경·가벼운 편집본.
    case sameShot
    /// 연속 촬영·같은 장면.
    case similarScene

    var label: String { self == .sameShot ? "같은 사진의 다른 버전(압축·크기 변경·편집)" : "연속 촬영·유사 장면" }
}

nonisolated struct ArchiveSimilarItem: Equatable, Sendable {
    var fileID: String
    var fileName: String
    var size: Int64
    var captureDate: Date?
    var features: ArchiveImageFeatures
}

nonisolated struct ArchiveSimilarGroup: Equatable, Sendable, Identifiable {
    var id: String { key }
    var key: String
    var kind: ArchiveSimilarKind
    var fileIDs: [String]
    var recommendedKeeperID: String
    var reasons: [String]
}

nonisolated enum ArchiveSimilarity {
    static let sameShotHamming = 8
    static let sceneDistance: Float = 0.25
    static let sceneWindow: TimeInterval = 600

    static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// 그룹 키 — 구성 파일이 같으면 같은 키(검토 결정을 다시 묻지 않게).
    static func key(_ ids: [String]) -> String { ids.sorted().joined(separator: "|").sha256Prefix }

    /// 유사 그룹(Build 4 개선 — 기준값은 그대로, 묶는 방식만):
    ///  ① 직접 유사 쌍: 유사 장면(촬영 시각순 시간 창 안, Vision 거리 ≤ sceneDistance) 또는 같은 사진(dHash ≤ sameShotHamming · 비율 2% 이내 ·
    ///     두 사진 모두 촬영 시각이 있으면 시간 창 안 — 시각이 없는 사본은 그대로 연결).
    ///  ② 완전 연결: 가까운 쌍부터 합치되, 두 묶음의 모든 사진 쌍이 서로 직접 비슷할 때만 — A≈B, B≈C라도 A≉C면 셋을 묶지 않는다(연쇄 금지).
    static func groups(_ items: [ArchiveSimilarItem], distance: (Data?, Data?) -> Float? = ArchiveImageAnalyzer.distance) -> [ArchiveSimilarGroup] {
        guard items.count > 1 else { return [] }
        let n = items.count
        func pair(_ i: Int, _ j: Int) -> Int { min(i, j) * n + max(i, j) }
        // 쌍 → 가까움(작을수록 가깝다). 장면은 Vision 거리, 같은 사진은 dHash 차이 / 64.
        var closeness: [Int: Float] = [:]
        func link(_ i: Int, _ j: Int, _ value: Float) {
            let k = pair(i, j)
            closeness[k] = min(closeness[k] ?? .infinity, value)
        }
        let order = items.indices.sorted { (items[$0].captureDate ?? .distantPast, $0) < (items[$1].captureDate ?? .distantPast, $1) }
        for (pos, i) in order.enumerated() {
            for j in order[(pos + 1)...] {
                guard let ti = items[i].captureDate, let tj = items[j].captureDate else { break }
                if tj.timeIntervalSince(ti) > sceneWindow { break }
                if let d = distance(items[i].features.featurePrint, items[j].features.featurePrint), d <= sceneDistance { link(i, j, d) }
            }
        }
        func timeCompatible(_ i: Int, _ j: Int) -> Bool {
            guard let a = items[i].captureDate, let b = items[j].captureDate else { return true }
            return abs(a.timeIntervalSince(b)) <= sceneWindow
        }
        let exhaustive = items.count <= 1500
        let buckets: [UInt64: [Int]] = exhaustive ? [0: Array(items.indices)] : Dictionary(grouping: items.indices) { items[$0].features.dhash >> 48 }
        for bucket in buckets.values {
            for x in 0..<bucket.count {
                for y in (x + 1)..<max(x + 1, bucket.count) {
                    let (i, j) = (bucket[x], bucket[y])
                    let fi = items[i].features, fj = items[j].features
                    let h = hamming(fi.dhash, fj.dhash)
                    guard h <= sameShotHamming, fi.aspect > 0, abs(fi.aspect - fj.aspect) / fi.aspect <= 0.02, timeCompatible(i, j) else { continue }
                    link(i, j, Float(h) / 64)
                }
            }
        }
        // 완전 연결 합치기(가까운 쌍부터, 같으면 번호순 — 입력 순서와 관계없이 같은 결과가 나오게 파일 ID로 정렬한 번호를 쓴다)
        let rank = Dictionary(uniqueKeysWithValues: items.indices.sorted { items[$0].fileID < items[$1].fileID }.enumerated().map { ($1, $0) })
        func stableKey(_ k: Int) -> (Int, Int) {
            let (i, j) = (k / n, k % n)
            let (a, b) = (rank[i]!, rank[j]!)
            return (min(a, b), max(a, b))
        }
        var owner = Array(items.indices)
        var members: [Int: [Int]] = Dictionary(uniqueKeysWithValues: items.indices.map { ($0, [$0]) })
        let sortedPairs = closeness.keys.sorted { a, b in
            let (ca, cb) = (closeness[a]!, closeness[b]!)
            return ca != cb ? ca < cb : stableKey(a) < stableKey(b)
        }
        for k in sortedPairs {
            let (a, b) = (owner[k / n], owner[k % n])
            guard a != b, let ma = members[a], let mb = members[b] else { continue }
            guard ma.allSatisfy({ x in mb.allSatisfy { y in closeness[pair(x, y)] != nil } }) else { continue }
            let (keep, drop) = ma.count >= mb.count ? (a, b) : (b, a)
            for x in members[drop]! { owner[x] = keep }
            members[keep]! += members[drop]!
            members[drop] = nil
        }
        return members.values.filter { $0.count > 1 }.map { group in
            let allSameShot = group.allSatisfy { i in group.allSatisfy { j in i == j || hamming(items[i].features.dhash, items[j].features.dhash) <= sameShotHamming } }
            let kind: ArchiveSimilarKind = allSameShot ? .sameShot : .similarScene
            let chosen = group.map { items[$0] }
            let (keeper, reasons) = recommend(chosen, kind: kind)
            return ArchiveSimilarGroup(key: key(chosen.map(\.fileID)), kind: kind, fileIDs: chosen.map(\.fileID).sorted(), recommendedKeeperID: keeper, reasons: reasons)
        }.sorted { $0.fileIDs.first ?? "" < $1.fileIDs.first ?? "" }
    }

    /// 보존본 추천 — 같은 사진: 해상도 > 편집 흔적 없음 > 메타데이터 > 압축 손실 적음 > 선명도. 유사 장면: 선명도 > 해상도 > 메타데이터.
    static func recommend(_ items: [ArchiveSimilarItem], kind: ArchiveSimilarKind) -> (String, [String]) {
        func bpp(_ i: ArchiveSimilarItem) -> Double { i.features.pixels == 0 ? 0 : Double(i.size) / Double(i.features.pixels) }
        func score(_ i: ArchiveSimilarItem) -> [Double] {
            kind == .sameShot
                ? [Double(i.features.pixels), i.features.edited ? 0 : 1, Double(i.features.metadataScore), bpp(i), i.features.sharpness]
                : [i.features.sharpness, Double(i.features.pixels), Double(i.features.metadataScore), bpp(i)]
        }
        let best = items.sorted { a, b in
            let (sa, sb) = (score(a), score(b))
            return sa != sb ? sb.lexicographicallyPrecedes(sa) : a.fileID < b.fileID
        }[0]
        // 근거 문구(Build 4 — 과장 금지): 다른 사진보다 10% 이상 나을 때만 "우세/가장 높음", 그보다 작으면 "비슷함", 같으면 "동일".
        // 추천본보다 10% 이상 나은 사진이 있으면 그 사실을 그대로 적는다(정렬 우선순위가 다른 항목이라 추천됐을 수 있음).
        // 선명도는 256px로 줄인 이미지의 라플라시안 분산이다(원본 해상도 측정이 아님) — 문구에 밝힌다.
        var reasons: [String] = []
        let others = items.filter { $0.fileID != best.fileID }
        enum Standing { case allEqual, tiedTop, decisive, close, otherBetter }
        func standing(_ value: (ArchiveSimilarItem) -> Double) -> Standing {
            let b = value(best), top = others.map(value).max() ?? 0
            func same(_ x: Double, _ y: Double) -> Bool { abs(x - y) <= max(abs(x), abs(y), 1) * 0.001 }
            if others.allSatisfy({ same(value($0), b) }) { return .allEqual }
            if same(b, top) { return .tiedTop }
            if b > top { return b >= top * 1.10 ? .decisive : .close }
            return top >= b * 1.10 ? .otherBetter : .close
        }
        let size = "\(best.features.pixelWidth)×\(best.features.pixelHeight)"
        let pixels = standing { Double($0.features.pixels) }
        switch pixels {
        case .allEqual: reasons.append("해상도 동일(\(size))")
        case .tiedTop: reasons.append("해상도 가장 높음 — 같은 해상도의 사진이 더 있음(\(size))")
        case .decisive: reasons.append("해상도가 가장 높음(\(size))")
        case .close: reasons.append("해상도 비슷함")
        case .otherBetter: reasons.append("해상도는 다른 사진이 더 높음")
        }
        let sharp = standing { $0.features.sharpness }
        switch sharp {
        case .decisive: reasons.append("선명도 평가 우세(축소 이미지 기준)")
        case .otherBetter: reasons.append("선명도는 다른 사진이 더 높게 평가됨(축소 이미지 기준)")
        default: reasons.append("선명도 비슷함(축소 이미지 기준)")
        }
        if let t = best.captureDate, others.allSatisfy({ $0.captureDate.map { abs($0.timeIntervalSince(t)) < 1 } ?? false }) {
            reasons.append("촬영 시각 동일")
        }
        if others.allSatisfy({ $0.features.metadataScore < best.features.metadataScore }) { reasons.append("메타데이터(촬영일·위치·카메라)가 가장 많이 남아 있음") }
        if !best.features.edited && others.contains(where: \.features.edited) { reasons.append("편집 흔적이 없음") }
        if kind == .sameShot && standing(bpp) == .decisive { reasons.append("압축 손실이 가장 적음(픽셀당 크기)") }
        if pixels != .decisive && sharp != .decisive && !reasons.contains(where: { $0.contains("메타데이터") || $0.contains("편집") || $0.contains("압축") }) {
            reasons.append("뚜렷한 우열이 없음 — 직접 비교해 고르세요")
        }
        if kind == .sameShot { reasons.append("원본 여부는 파일 정보만으로 단정할 수 없습니다") }
        return (best.fileID, reasons)
    }
}

private nonisolated extension String {
    var sha256Prefix: String { SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined().prefix(24).description }
}
