import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

// v0.1.2_B3 동일 빌드 수리 2차 — 유사 사진(dHash·feature print) · 보존본 추천 · 세부 분류 추천 · 세부 모음 물리 적용 · Auto-Review 실행(증분).
// 이미지는 합성 장면(그라디언트 + 도형)만 쓴다 — 사용자 사진 없음.

enum SyntheticPhoto {
    static func scene(seed: UInt64, shift: CGFloat = 0, w: Int = 1200, h: Int = 900) -> CGImage {
        var rng = seed
        func r() -> CGFloat { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(rng >> 33) / CGFloat(1 << 31) }
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(red: r(), green: r(), blue: r(), alpha: 1),
                                                                                  CGColor(red: r(), green: r(), blue: r(), alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
        for _ in 0..<40 {
            ctx.setFillColor(CGColor(red: r(), green: r(), blue: r(), alpha: 0.6 + 0.4 * r()))
            let rect = CGRect(x: r() * CGFloat(w) + shift, y: r() * CGFloat(h), width: 30 + r() * 240, height: 30 + r() * 240)
            if r() > 0.5 { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
        }
        return ctx.makeImage()!
    }

    @discardableResult
    static func write(_ image: CGImage, to url: URL, quality: Double = 0.9, scale: CGFloat = 1, capture: String? = nil,
                      gps: (Double, Double)? = nil, software: String? = nil) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var img = image
        if scale != 1 {
            let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            img = c.makeImage()!
        }
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let capture { props[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: capture] }
        if let gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: gps.0, kCGImagePropertyGPSLatitudeRef: "N",
                                                              kCGImagePropertyGPSLongitude: gps.1, kCGImagePropertyGPSLongitudeRef: "E"] }
        if let software { props[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFSoftware: software] }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return url
    }
}

private struct PhotoSandbox {
    let root = URL(fileURLWithPath: ArchivePaths.directory(ArchiveFixtures.tempDir("subgroup")), isDirectory: true)
    let store: ArchiveStore
    let mover: ArchiveMover
    var tray: URL { root.appendingPathComponent("tray", isDirectory: true) }
    var archive: URL { root.appendingPathComponent("Archive", isDirectory: true) }
    var archivePath: String { ArchivePaths.directory(archive) }

    init() throws {
        store = try ArchiveStore.inMemory()
        mover = ArchiveMover(store: store)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// 합성 사진을 받아 모음 폴더에 보관(촬영일·GPS 메타데이터 포함).
    func photo(_ name: String, seed: UInt64, in c: ArchiveCollection, at date: Date? = nil, gps: (Double, Double)? = nil, session: String = "s",
               shift: CGFloat = 0, quality: Double = 0.9, scale: CGFloat = 1, software: String? = nil) throws -> ArchiveFileRecord {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let url = SyntheticPhoto.write(SyntheticPhoto.scene(seed: seed, shift: shift), to: tray.appendingPathComponent("\(session)/\(name)"),
                                       quality: quality, scale: scale, capture: date.map(f.string(from:)), gps: gps, software: software)
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        try store.syncInbox(try store.inboxFiles().map { ArchiveFixtures.inbox($0.currentPath!, size: $0.size) } + [ArchiveFixtures.inbox(ArchivePaths.canonical(url), size: size)],
                            root: ArchivePaths.directory(tray))
        var r = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
        r.sha256 = try ArchiveHashing.sha256(of: url)
        r.metadata.captureDate = date
        r.metadata.latitude = gps?.0; r.metadata.longitude = gps?.1
        r.sessionID = session
        try store.update(r)
        try store.addMembers(collectionID: c.id, fileIDs: [r.id])
        let change = try store.storeChange(fileID: r.id, collectionID: c.id)
        let out = mover.archive([ArchiveMoveRequest(fileID: r.id, destinationDirectory: archive.appendingPathComponent(c.archiveFolder ?? c.name).path, change: change)])
        #expect(out.first?.error == nil)
        return try #require(try store.file(id: r.id))
    }

    func collection(_ name: String) throws -> ArchiveCollection {
        try store.createCollection(name: name, archiveFolder: ArchiveCollectionName.folderName(name))
    }
}

private func day(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
    var c = DateComponents(); c.year = 2026; c.month = 9; c.day = d; c.hour = h; c.minute = m
    return Calendar.current.date(from: c)!
}

@Suite("유사 사진 · 보존본 추천 (B3 수리 2차)", .serialized)
struct SimilarPhotoTests {
    @Test("압축·크기 변경본은 '같은 사진', 연속 촬영(조금 이동)은 '유사 장면', 다른 장면은 묶지 않음 — 추천 보존본은 해상도 높은 원본")
    func groupsAndKeeper() throws {
        let s = try PhotoSandbox(); defer { s.cleanup() }
        let c = try s.collection("여행")
        let original = try s.photo("IMG_1.jpg", seed: 11, in: c, at: day(4, 10), gps: (37.5, 127.0), session: "a")
        let small = try s.photo("IMG_1_small.jpg", seed: 11, in: c, at: day(4, 10), session: "b", quality: 0.5, scale: 0.5)
        let burst = try s.photo("IMG_2.jpg", seed: 11, in: c, at: day(4, 10, 1), session: "c", shift: 25)
        let other = try s.photo("IMG_9.jpg", seed: 99, in: c, at: day(4, 10, 2), session: "d")
        try ArchiveAutoReviewRunner.features(for: [original, small, burst, other], store: s.store)
        let groups = try ArchiveAutoReviewRunner.pendingSimilarGroups(collectionID: c.id, store: s.store)
        let all = Set(groups.flatMap(\.fileIDs))
        #expect(all.contains(original.id) && all.contains(small.id))
        #expect(!all.contains(other.id))
        let shot = try #require(groups.first { $0.fileIDs.contains(small.id) })
        #expect(shot.recommendedKeeperID == original.id || shot.recommendedKeeperID == burst.id)
        #expect(shot.reasons.contains { $0.contains("해상도") || $0.contains("선명도") })
        // 결정(모두 유지)한 그룹은 다시 묻지 않는다
        try s.store.setReviewDecision(collectionID: c.id, groupKey: shot.key, kind: shot.kind.rawValue, decision: "keepAll", keeperID: nil)
        #expect(try ArchiveAutoReviewRunner.pendingSimilarGroups(collectionID: c.id, store: s.store).allSatisfy { $0.key != shot.key })
    }

    @Test("특징 캐시 — 같은 내용·버전이면 다시 계산하지 않는다(증분)")
    func featureCache() throws {
        let s = try PhotoSandbox(); defer { s.cleanup() }
        let c = try s.collection("가족")
        let a = try s.photo("a.jpg", seed: 1, in: c, at: day(4, 9))
        #expect(try ArchiveAutoReviewRunner.features(for: [a], store: s.store) == 1)
        #expect(try ArchiveAutoReviewRunner.features(for: [a], store: s.store) == 0)
        let b = try s.photo("b.jpg", seed: 2, in: c, at: day(4, 9))
        #expect(try ArchiveAutoReviewRunner.features(for: [a, b], store: s.store) == 1)
        #expect(try s.store.cachedFeatures(fileID: a.id, contentSHA: "different") == nil)
    }

    @Test("보존본 추천 근거: 같은 사진이면 해상도·편집 흔적, 원본 단정 금지 문구")
    func recommendReasons() {
        func item(_ id: String, w: Int, edited: Bool, meta: Int, size: Int64) -> ArchiveSimilarItem {
            ArchiveSimilarItem(fileID: id, fileName: id, size: size, captureDate: nil,
                               features: ArchiveImageFeatures(dhash: 0, featurePrint: nil, sharpness: 10, pixelWidth: w, pixelHeight: w * 3 / 4, metadataScore: meta, edited: edited))
        }
        let (keeper, reasons) = ArchiveSimilarity.recommend([item("big", w: 4000, edited: false, meta: 3, size: 4_000_000),
                                                             item("edit", w: 4000, edited: true, meta: 1, size: 3_000_000),
                                                             item("small", w: 1000, edited: false, meta: 0, size: 200_000)], kind: .sameShot)
        #expect(keeper == "big")
        #expect(reasons.contains("편집 흔적이 없음"))
        #expect(reasons.contains { $0.contains("원본 여부") })
    }
}

@Suite("세부 분류 추천 · 세부 모음 적용 (B3 수리 2차)", .serialized)
struct SubgroupTests {
    private func input(_ id: String, _ date: Date?, gps: (Double, Double)? = nil, session: String? = nil, name: String? = nil) -> ArchiveSubgroupInput {
        ArchiveSubgroupInput(fileID: id, fileName: name ?? "\(id).jpg", captureDate: date, latitude: gps?.0, longitude: gps?.1, sessionID: session,
                             receivedAt: date ?? Date(timeIntervalSince1970: 0), featurePrint: nil)
    }

    @Test("여러 방법을 평가해 순위 — 시간대·장소·시간+장소, 같은 분할은 하나만, 촬영일 없는 파일은 미분류로 센다")
    func rankedSuggestions() {
        var inputs: [ArchiveSubgroupInput] = []
        for i in 0..<6 { inputs.append(input("m\(i)", day(4, 9, i * 5), gps: (37.5665, 126.978), session: "s1")) }      // 오전 서울
        for i in 0..<6 { inputs.append(input("a\(i)", day(4, 15, i * 5), gps: (37.5700, 126.9800), session: "s1")) }    // 오후 서울(같은 장소)
        for i in 0..<5 { inputs.append(input("j\(i)", day(6, 11, i * 5), gps: (33.4996, 126.5312), session: "s2")) }    // 제주
        inputs.append(input("nodate", nil, session: "s2"))
        let suggestions = ArchiveSubgroupEngine.suggestions(inputs)
        #expect(suggestions.count >= 2)
        let methods = suggestions.map(\.method)
        #expect(methods.contains(.activity) || methods.contains(.timeLocation))
        let activity = suggestions.first { $0.method == .activity || $0.method == .timeLocation }
        #expect(activity?.groups.count == 3)
        #expect(activity?.unclassified == ["nodate"])
        // 장소 분할(서울 12 · 제주 5)은 촬영일 분할과 같은 구성이라 둘 중 순위가 높은 하나만 남는다
        let twoWay = suggestions.filter { $0.method == .location || $0.method == .day }
        #expect(twoWay.count == 1)
        #expect(twoWay.first?.groups.count == 2)
        // 같은 분할을 낸 방법은 하나만 남는다
        let signatures = suggestions.map { $0.groups.map { $0.fileIDs.sorted().joined() }.sorted().joined(separator: "|") }
        #expect(Set(signatures).count == signatures.count)
        #expect(suggestions == suggestions.sorted { $0.score >= $1.score })
    }

    @Test("근거가 부족하면 제안하지 않는다(그룹 1개·적용률 30% 미만), 메타데이터 없음 ≠ 같은 활동")
    func insufficientEvidence() {
        let inputs = (0..<10).map { input("x\($0)", nil) }
        let suggestions = ArchiveSubgroupEngine.suggestions(inputs)
        #expect(!suggestions.contains { [.activity, .day, .location, .timeLocation].contains($0.method) })
    }

    @Test("증분 — 기존 세부 모음과 시간이 가까운 새 파일은 '기존 세부 모음에 추가'로 제안")
    func incrementalExisting() {
        let existing = [ArchiveExistingSubgroup(collectionID: "sub1", name: "오전 산책", memberDates: [day(4, 9)], memberPrints: [])]
        let inputs = [input("n1", day(4, 10)), input("n2", day(4, 11)), input("far", day(9, 20))]
        let suggestions = ArchiveSubgroupEngine.suggestions(inputs, existing: existing, alreadyClassified: 5)
        let add = suggestions.first { $0.method == .existing }
        #expect(add?.groups.first?.existingCollectionID == "sub1")
        #expect(Set(add?.groups.first?.fileIDs ?? []) == ["n1", "n2"])
        #expect(add?.alreadyClassified == 5)
    }

    @Test("세부 모음 적용: 상위 모음 폴더 안 하위 폴더로 실제 이동 · 상위 소속 유지 · 덮어쓰지 않음 · 되돌리기 · 상위 삭제 보호 · 중첩 예외는 상위·하위만")
    func applySubgroups() throws {
        let s = try PhotoSandbox(); defer { s.cleanup() }
        let c = try s.collection("주말 여행")
        let a = try s.photo("IMG_1.jpg", seed: 1, in: c, at: day(4, 10))
        let b = try s.photo("IMG_2.jpg", seed: 2, in: c, at: day(4, 15))
        let parent = try #require(try s.store.collection(id: c.id))
        // 하위 폴더에 같은 이름의 다른 파일이 이미 있음(DB 밖) → 새 이름, 덮어쓰지 않음
        let clashDir = s.archive.appendingPathComponent("주말 여행/오전")
        ArchiveFixtures.write("stranger", to: clashDir.appendingPathComponent("IMG_1.jpg"))
        let drafts = [ArchiveSubgroupDraft(name: "오전", fileIDs: [a.id]), ArchiveSubgroupDraft(name: "오후", fileIDs: [b.id])]
        let records = Dictionary(try [a, b].map { ($0.id, try #require(try s.store.file(id: $0.id))) }, uniquingKeysWith: { x, _ in x })
        let plan = ArchiveSubgroupPlanner.plan(parent: parent, drafts: drafts, records: records, primaryByFile: try s.store.primaryCollectionIDs(),
                                               existingFolders: [:], root: s.archivePath)
        #expect(plan.canExecute)
        #expect(plan.entries.first { $0.fileID == a.id }?.status == .renamed)
        let result = ArchiveSubgroupExecutor.execute(plan, parent: parent, store: s.store, mover: s.mover)
        #expect(result.moved == 2 && result.failures.isEmpty && result.created.count == 2)
        let subs = try s.store.subgroups(of: c.id)
        #expect(Set(subs.map(\.displayName)) == ["오전", "오후"])
        let morning = try #require(subs.first { $0.displayName == "오전" })
        #expect(try s.store.primaryCollectionID(of: a.id) == morning.id)
        #expect(Set(try s.store.collectionIDs(ofFile: a.id)) == [c.id, morning.id])
        #expect(try String(contentsOf: clashDir.appendingPathComponent("IMG_1.jpg"), encoding: .utf8) == "stranger")
        #expect(try s.store.file(id: a.id)?.currentPath?.hasPrefix(ArchivePaths.directory(clashDir)) == true)
        // 상위 모음은 세부 모음이 있으면 지우거나 합칠 수 없다
        #expect(throws: ArchiveAssignmentError.hasSubgroups(2)) { try s.store.deleteCollection(id: c.id) }
        // 폴더 충돌 검사: 상위·하위 관계는 예외, 다른 모음은 여전히 막힘
        let folders = try s.store.physicalFolders()
        #expect(ArchiveFolderRules.nestedOwner(of: morning.archiveFolder ?? "", otherFolders: folders.conflictMap(excluding: morning.id, parentID: c.id)) == nil)
        #expect(ArchiveFolderRules.nestedOwner(of: "주말 여행/기타", otherFolders: folders.conflictMap(excluding: nil, parentID: nil)) != nil)
        // 되돌리기 → 상위 폴더로, 세부 모음 소속도 원래대로
        _ = s.mover.undo(batchID: result.batchID)
        #expect(try s.store.primaryCollectionID(of: a.id) == c.id)
        #expect(try s.store.collectionIDs(ofFile: a.id) == [c.id])
        #expect(try s.store.file(id: a.id)?.currentPath == records[a.id]?.currentPath)
        // 되돌린 뒤 정리(GUI QA 수리): 빈 세부 모음·빈 하위 폴더만 지운다 — DB 밖 파일이 남은 "오전" 폴더는 그대로
        try s.store.setReviewState(c.id, .applied)
        #expect(ArchiveSubgroupExecutor.cleanupEmptySubgroups(store: s.store, root: s.archivePath) == 2)
        #expect(try s.store.subgroups(of: c.id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: s.archive.appendingPathComponent("주말 여행/오후").path))
        #expect(FileManager.default.fileExists(atPath: clashDir.appendingPathComponent("IMG_1.jpg").path))
        #expect(try s.store.collectionReview(c.id)?.state == .suggestionsReady)
        #expect(throws: ArchiveAssignmentError.hasStoredFiles(2)) { try s.store.deleteCollection(id: c.id) }
    }

    @Test("Auto-Review 실행: 완전 동일 격리 → 특징 → 유사·세부 분류 요약, 새 파일만 다시 분석, 상태 SUGGESTIONS_READY")
    func runnerEndToEnd() throws {
        let s = try PhotoSandbox(); defer { s.cleanup() }
        let c = try s.collection("가을 산책")
        let a = try s.photo("IMG_1.jpg", seed: 5, in: c, at: day(4, 10), gps: (37.5, 127.0), session: "x")
        // 같은 파일(같은 바이트)을 다른 세션으로 다시 받음 → 완전 동일
        let copyURL = s.tray.appendingPathComponent("y/IMG_1.jpg")
        try FileManager.default.createDirectory(at: copyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: try #require(a.currentPath), toPath: copyURL.path)
        try s.store.syncInbox([ArchiveFixtures.inbox(ArchivePaths.canonical(copyURL), size: a.size)], root: ArchivePaths.directory(s.tray))
        var dup = try #require(try s.store.file(atPath: ArchivePaths.canonical(copyURL)))
        dup.sha256 = a.sha256; dup.metadata.captureDate = day(4, 10); try s.store.update(dup)
        try s.store.addMembers(collectionID: c.id, fileIDs: [dup.id])
        _ = s.mover.archive([ArchiveMoveRequest(fileID: dup.id, destinationDirectory: s.archive.appendingPathComponent("가을 산책").path,
                                                change: try s.store.storeChange(fileID: dup.id, collectionID: c.id))])
        _ = try s.photo("IMG_2.jpg", seed: 6, in: c, at: day(4, 16), gps: (35.1, 129.0), session: "x")
        let summary = try #require(ArchiveAutoReviewRunner.run(collectionID: c.id, store: s.store, mover: s.mover, root: s.archivePath,
                                                               options: .init(trigger: "archive")))
        #expect(summary.exactGroups == 1 && summary.exactQuarantined == 1 && summary.exactBytes == a.size)
        #expect(summary.analyzedFiles == 2 && summary.newFiles == 2)
        #expect(try s.store.collectionReview(c.id)?.state == .suggestionsReady)
        #expect(try s.store.quarantineSummary(collectionID: c.id).files == 1)
        // 새 파일 1장 추가 후 다시 실행 → 그 1장만 새로 분석
        _ = try s.photo("IMG_3.jpg", seed: 7, in: c, at: day(5, 9), session: "z")
        let again = try #require(ArchiveAutoReviewRunner.run(collectionID: c.id, store: s.store, mover: s.mover, root: s.archivePath))
        #expect(again.newFiles == 1 && again.exactQuarantined == 0)
    }
}
