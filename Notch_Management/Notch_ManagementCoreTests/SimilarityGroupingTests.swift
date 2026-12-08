import Foundation
import Testing

// v0.1.2 Build 4 — 유사 그룹 연쇄 결합 개선(사용자 승인 3번). 기준값(dHash 8 · 장면 거리 0.25 · 시간 창 600초)은 그대로,
// 묶는 방식만 바꾼다: ① 그룹 안의 모든 사진 쌍이 서로 직접 비슷해야 한 그룹(연쇄 금지) ② "같은 사진" 연결은 두 사진 모두 촬영 시각이 있으면
// 시간 창 안에서만(시각이 없는 사본은 그대로 연결). 특징 거리는 테스트용 표로 주입한다(Vision 없이).

private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

private func item(_ id: String, at seconds: TimeInterval?, dhash: UInt64 = 0, print: UInt8? = nil) -> ArchiveSimilarItem {
    ArchiveSimilarItem(fileID: id, fileName: id, size: 1_000_000, captureDate: seconds.map { t0.addingTimeInterval($0) },
                       features: ArchiveImageFeatures(dhash: dhash, featurePrint: print.map { Data([$0]) }, sharpness: 100,
                                                      pixelWidth: 4000, pixelHeight: 3000, metadataScore: 1, edited: false))
}

/// 특징 거리 표(바이트 쌍 → 거리). 표에 없으면 멀다(1.0).
private func table(_ pairs: [(UInt8, UInt8, Float)]) -> (Data?, Data?) -> Float? {
    var d: [String: Float] = [:]
    for (a, b, v) in pairs { d["\(min(a, b))-\(max(a, b))"] = v }
    return { x, y in
        guard let a = x?.first, let b = y?.first else { return nil }
        return a == b ? 0 : d["\(min(a, b))-\(max(a, b))"] ?? 1.0
    }
}

/// 서로 멀리 떨어진 dHash(같은 사진 연결이 생기지 않게) — 32비트 블록을 8비트씩 회전, 서로 최소 16비트 차이(k = 0…7).
private func far(_ k: UInt64) -> UInt64 {
    let block: UInt64 = 0x0000_0000_FFFF_FFFF
    let r = (k % 8) * 8
    return r == 0 ? block : (block << r) | (block >> (64 - r))
}

@Suite("유사 그룹 — 직접 유사 묶음 (v0.1.2 Build 4 개선)")
struct SimilarityGroupingTests {
    @Test("연쇄: A≈B, B≈C지만 A와 C는 다르면 셋을 한 그룹으로 묶지 않는다")
    func chainIsSplit() {
        let items = [item("A", at: 0, dhash: far(0), print: 1), item("B", at: 10, dhash: far(1), print: 2), item("C", at: 20, dhash: far(2), print: 3)]
        let groups = ArchiveSimilarity.groups(items, distance: table([(1, 2, 0.10), (2, 3, 0.12), (1, 3, 0.60)]))
        #expect(groups.count == 1)
        #expect(groups.allSatisfy { !(Set($0.fileIDs).isSuperset(of: ["A", "C"])) })
        #expect(groups.first.map { Set($0.fileIDs) } == ["A", "B"])   // 더 가까운 쌍이 먼저 묶인다
    }

    @Test("서로 모두 비슷한 사진은 한 그룹(완전 연결)")
    func cliqueStaysTogether() {
        let items = [item("A", at: 0, dhash: far(0), print: 1), item("B", at: 10, dhash: far(1), print: 2), item("C", at: 20, dhash: far(2), print: 3)]
        let groups = ArchiveSimilarity.groups(items, distance: table([(1, 2, 0.10), (2, 3, 0.12), (1, 3, 0.20)]))
        #expect(groups.count == 1 && Set(groups[0].fileIDs) == ["A", "B", "C"])
    }

    @Test("긴 사슬(5장)은 직접 비슷한 묶음들로 나뉘고, 어느 그룹 안에도 직접 비슷하지 않은 쌍이 없다")
    func longChain() {
        let items = (0..<5).map { item("P\($0)", at: Double($0) * 30, dhash: far(UInt64($0)), print: UInt8($0 + 1)) }
        let dist = table([(1, 2, 0.05), (2, 3, 0.20), (3, 4, 0.06), (4, 5, 0.21)])
        let groups = ArchiveSimilarity.groups(items, distance: dist)
        for g in groups {
            let ids = g.fileIDs.compactMap { id in items.firstIndex { $0.fileID == id } }
            for x in ids { for y in ids where x < y { #expect((dist(items[x].features.featurePrint, items[y].features.featurePrint) ?? 1) <= ArchiveSimilarity.sceneDistance) } }
        }
        #expect(Set(groups.map { Set($0.fileIDs) }) == [["P0", "P1"], ["P2", "P3"]])
    }

    @Test("같은 사진(dHash 가까움): 두 사진 모두 촬영 시각이 있고 시간 창 밖이면 묶지 않음 · 시각이 없으면 묶음 · 창 안이면 묶음")
    func sameShotNeedsCompatibleTime() {
        let twoHours = ArchiveSimilarity.sceneWindow * 12
        #expect(ArchiveSimilarity.groups([item("X", at: 0, dhash: 0xABCD), item("Y", at: twoHours, dhash: 0xABCD)], distance: table([])).isEmpty)
        let undated = ArchiveSimilarity.groups([item("X", at: 0, dhash: 0xABCD), item("Y", at: nil, dhash: 0xABCD)], distance: table([]))
        #expect(undated.count == 1 && undated[0].kind == .sameShot)
        let near = ArchiveSimilarity.groups([item("X", at: 0, dhash: 0xABCD), item("Y", at: 5, dhash: 0xABCE)], distance: table([]))
        #expect(near.count == 1 && near[0].kind == .sameShot)
    }

    @Test("입력 순서가 달라도 같은 결과(결정적)")
    func deterministic() {
        let items = (0..<6).map { item("Q\($0)", at: Double($0) * 20, dhash: far(UInt64($0)), print: UInt8($0 + 1)) }
        let dist = table([(1, 2, 0.1), (2, 3, 0.1), (1, 3, 0.1), (3, 4, 0.15), (4, 5, 0.05), (5, 6, 0.05), (4, 6, 0.05)])
        let a = ArchiveSimilarity.groups(items, distance: dist).map { Set($0.fileIDs) }
        let b = ArchiveSimilarity.groups(items.reversed(), distance: dist).map { Set($0.fileIDs) }
        #expect(Set(a) == Set(b))
        #expect(Set(a) == [["Q0", "Q1", "Q2"], ["Q3", "Q4", "Q5"]])
    }
}
