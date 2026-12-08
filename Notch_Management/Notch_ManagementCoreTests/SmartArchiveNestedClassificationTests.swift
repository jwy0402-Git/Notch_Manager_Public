import Foundation
import Testing

// Smart Archive — 폴더를 아는 세부 분류(v0.1.3 B9): 폴더 항목 안 파일 열거 · 증분 분석 · 후보 · 논리 적용 · 멱등 · 되돌리기 · 보관과의 분리.
// 임시 폴더와 메모리 DB만 쓴다(사용자 데이터 없음). 파일은 합성 데이터다.

private struct NestedSandbox {
    let root = URL(fileURLWithPath: ArchivePaths.directory(ArchiveFixtures.tempDir("nested")), isDirectory: true)
    let store: ArchiveStore
    let mover: ArchiveMover
    var tray: URL { root.appendingPathComponent("tray/받은 파일/2026-11-21", isDirectory: true) }
    var archive: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    init() throws {
        store = try ArchiveStore.inMemory()
        mover = ArchiveMover(store: store)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tray, withIntermediateDirectories: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    /// 폴더 항목 하나(레코드 하나)로 등록한다. `files`: 상대 경로 → 내용.
    func folder(_ name: String, files: [String: String], in collection: ArchiveCollection) throws -> ArchiveFileRecord {
        let dir = tray.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (path, contents) in files { ArchiveFixtures.write(contents, to: dir.appendingPathComponent(path)) }
        try sync([ArchiveInboxFile(path: ArchivePaths.directory(dir), name: name, size: 0, addedAt: Date(), origin: "Galaxy", isDirectory: true)])
        let record = try #require(try store.file(atPath: ArchivePaths.directory(dir)))
        try store.addMembers(collectionID: collection.id, fileIDs: [record.id])
        return record
    }

    func file(_ name: String, contents: String, in collection: ArchiveCollection, capture: Date? = nil) throws -> ArchiveFileRecord {
        let url = ArchiveFixtures.write(contents, to: tray.appendingPathComponent(name))
        try sync([ArchiveFixtures.inbox(ArchivePaths.canonical(url), size: Int64(contents.utf8.count))])
        var record = try #require(try store.file(atPath: ArchivePaths.canonical(url)))
        record.sha256 = try ArchiveHashing.sha256(of: url)
        record.metadata.captureDate = capture
        record.metadata.captureSource = capture == nil ? .unknown : .exifLocal
        record.metadata.ext = url.pathExtension.lowercased()
        try store.update(record)
        try store.addMembers(collectionID: collection.id, fileIDs: [record.id])
        return try #require(try store.file(id: record.id))
    }

    private func sync(_ added: [ArchiveInboxFile]) throws {
        let current = try store.inboxFiles().map { ArchiveInboxFile(path: $0.currentPath!, name: $0.fileName, size: $0.size, addedAt: $0.receivedAt, origin: nil, isDirectory: $0.isDirectory) }
        try store.syncInbox(current + added, root: ArchivePaths.directory(tray))
    }

    /// 디스크 상태(경로·크기·수정 시각) — 분류가 파일을 건드리지 않았는지 비교한다.
    func diskState() -> [String] {
        let fm = FileManager.default
        return (fm.subpaths(atPath: root.path) ?? []).sorted().map { path in
            let attributes = try? fm.attributesOfItem(atPath: root.appendingPathComponent(path).path)
            return "\(path)|\((attributes?[.size] as? NSNumber)?.int64Value ?? -1)|\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
    }

    func rowCount(_ table: String) throws -> Int { Int(try store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM \(table)") }) }
}

/// 파일 이름 앞 8자리(yyyyMMdd)를 촬영일로 주는 시험용 추출기 — 진짜 추출기(EXIF)는 따로 시험한다.
private let stubExtract: @Sendable (URL) async -> ArchiveMetadata = { url in
    var metadata = ArchiveMetadata(ext: url.pathExtension.lowercased())
    let digits = url.deletingPathExtension().lastPathComponent.prefix(8)
    if digits.count == 8, digits.allSatisfy(\.isNumber) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd HH"
        metadata.captureDate = f.date(from: "\(digits) 12")
        metadata.captureSource = .filename
    }
    return metadata
}

private func options(_ configure: (inout ArchiveNestedAnalyzer.Options) -> Void = { _ in }) -> ArchiveNestedAnalyzer.Options {
    var o = ArchiveNestedAnalyzer.Options()
    o.extract = stubExtract
    configure(&o)
    return o
}

private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
    Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
}

/// 사용자 보고 사례(합성): 낱개 파일 21개 + 폴더 A(104개) + 폴더 B(17개, 하위 폴더 포함).
private func reportedCase(_ box: NestedSandbox) throws -> (collection: ArchiveCollection, a: ArchiveFileRecord, b: ArchiveFileRecord, files: [ArchiveFileRecord]) {
    let c = try box.store.createCollection(name: "가족 앨범")
    var files: [ArchiveFileRecord] = []
    for i in 0..<21 { files.append(try box.file("단독_\(i).jpg", contents: "single-\(i)", in: c, capture: date(2025, 7 + i % 2, 1 + i))) }
    var a: [String: String] = [:]
    for i in 0..<104 {
        let month = i < 40 ? "09" : i < 80 ? "10" : "11"
        a[String(format: "2025%@%02d_%03d.jpg", month, 1 + i % 28, i)] = "a-\(i)"
    }
    a["20250901_000.jpg"] = "same-content"; a["20250902_001.jpg"] = "same-content"   // 내용이 같은 두 파일(중복 집계용)
    var b: [String: String] = [:]
    for i in 0..<12 { b[String(format: "조리원/202512%02d_%03d.jpg", 1 + i, i)] = "b-\(i)" }
    for i in 0..<5 { b[String(format: "영상/clip_%d.mp4", i)] = "video-\(i)" }
    let folderA = try box.folder("사후조리원", files: a, in: c)
    let folderB = try box.folder("신생아", files: b, in: c)
    return (c, folderA, folderB, files)
}

@Suite("Smart Archive — 폴더를 아는 세부 분류(v0.1.3 B9)")
struct SmartArchiveNestedClassificationTests {
    @Test("열거: 중첩·빈 폴더·한글(NFD)·숨김·링크 순환·패키지 — 링크는 따라가지 않고 제외 사유를 남긴다")
    func scannerTraversal() throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let dir = box.tray.appendingPathComponent("트리", isDirectory: true)
        ArchiveFixtures.write("1", to: dir.appendingPathComponent("a.jpg"))
        ArchiveFixtures.write("22", to: dir.appendingPathComponent("하위/깊이/b.mp4"))
        ArchiveFixtures.write("333", to: dir.appendingPathComponent("한글 폴더".decomposedStringWithCanonicalMapping + "/사진.jpg"))
        ArchiveFixtures.write("h", to: dir.appendingPathComponent(".숨김"))
        ArchiveFixtures.write("finder", to: dir.appendingPathComponent(".DS_Store"))
        ArchiveFixtures.write("p", to: dir.appendingPathComponent("묶음.app/Contents/Info.plist"))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("빈 폴더"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("하위/위로"), withDestinationURL: dir)   // 순환
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("밖"), withDestinationURL: box.archive)  // 루트 밖

        let listing = ArchiveNestedScanner.scan(root: dir.path)
        #expect(listing.rootState == nil && !listing.cancelled)
        #expect(listing.files.map(\.relativePath).sorted() == ["a.jpg", "하위/깊이/b.mp4", "한글 폴더/사진.jpg"].sorted())
        #expect(listing.files.first { $0.relativePath == "하위/깊이/b.mp4" }?.size == 2)
        #expect(listing.folderCount == 4)   // 하위, 하위/깊이, 한글 폴더, 빈 폴더 — 패키지는 폴더로 세지 않는다
        let reasons = Dictionary(listing.excluded.map { ($0.relativePath, $0.reason) }, uniquingKeysWith: { a, _ in a })
        #expect(reasons[".숨김"] == .hidden && reasons["묶음.app"] == .package && reasons["하위/위로"] == .symlink && reasons["밖"] == .symlink)
        #expect(reasons[".DS_Store"] == nil)

        #expect(ArchiveNestedScanner.scan(root: dir.appendingPathComponent("없음").path).rootState == .sourceMissing)
        #expect(ArchiveNestedScanner.scan(root: dir.appendingPathComponent("a.jpg").path).rootState == .failed)
        #expect(ArchiveNestedScanner.scan(root: dir.path, cancelled: { true }).cancelled)

        #expect(ArchiveNestedID.parse(ArchiveNestedID.make(folderID: "F", relativePath: "하위/a|b.jpg"))?.relativePath == "하위/a|b.jpg")
        #expect(ArchiveNestedID.parse("0742875C-AAAA") == nil && !ArchiveNestedID.isNested("0742875C-AAAA"))
    }

    @Test("P0 사용자 사례: 파일 21 + 폴더 2(104·17) — 분석 → 추천 → 일부 논리 적용 → 경로 그대로 → 다시 적용해도 그대로 → 되돌리기")
    func reportedScenario() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let (c, folderA, folderB, files) = try reportedCase(box)

        // 분석 전: 폴더 안 파일은 후보가 아니고, 이유를 말한다(B8에서는 "후보가 없습니다"만 보였다).
        let before = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(before.counts.topLevelItems == 23 && before.counts.rootFolders == 2 && before.counts.unscannedFolders == 2)
        #expect(before.counts.nestedFiles == 0 && before.counts.eligible == 21)

        let report = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        #expect(report.folders == 2 && report.added == 104 + 17 && report.unchanged == 0 && !report.cancelled)
        #expect(report.hashed >= 2)

        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        // 최상위 항목 수(23)와 실제 파일 수(21 + 104 + 17)를 따로 센다.
        #expect(analysis.counts.topLevelItems == 23 && analysis.counts.rootFolders == 2 && analysis.counts.nestedFolders == 2)
        #expect(analysis.counts.nestedFiles == 121 && analysis.counts.physicalFiles == 142 && analysis.counts.eligible == 142)
        #expect(analysis.counts.alreadyClassified == 0 && analysis.counts.unscannedFolders == 0)
        #expect(analysis.counts.missingDate == 5)                       // 영상 5개는 날짜를 알 수 없다 — 지어내지 않는다
        #expect(analysis.counts.duplicateGroups == 1 && analysis.counts.duplicateCopies == 1)
        #expect(analysis.folders.map(\.scan.fileCount).sorted() == [17, 104])
        #expect(analysis.folders.allSatisfy { $0.scan.state == .scanned || $0.scan.state == .changedSinceScan })
        let methods = Set(analysis.suggestions.map(\.method))
        #expect(methods.contains(.month) && methods.contains(.folder) && methods.contains(.kind))
        // 추천 그룹 안에 실제 파일이 있다(제목만 있고 비어 있지 않다).
        let month = try #require(analysis.suggestions.first { $0.method == .month })
        #expect(month.groups.allSatisfy { !$0.fileIDs.isEmpty && $0.fileIDs.allSatisfy { analysis.items[$0] != nil } })
        let videoItem = try #require(analysis.items.values.first { $0.fileName == "clip_0.mp4" })
        #expect(videoItem.captureDate == nil && videoItem.dateEvidence == "날짜 확인 불가" && videoItem.kind == .video && videoItem.sourceGroup == "신생아/영상")
        #expect(analysis.items.values.first { $0.fileName == "20251201_000.jpg" }?.dateEvidence == "파일명에서 추출")

        // 사용자가 직접 넣어 둔 소속(되돌리기가 건드리면 안 된다).
        let manual = try box.store.createLogicalSubgroup(parent: c, name: "직접 만든 모음")
        try box.store.addMembers(collectionID: manual.id, fileIDs: [files[20].id])

        // 일부 그룹만 고른다: 9월 · 12월.
        let september = try #require(month.groups.first { $0.name == "2025년 9월" })
        let december = try #require(month.groups.first { $0.name == "2025년 12월" })
        let drafts = [ArchiveSubgroupDraft(name: september.name, fileIDs: september.fileIDs), ArchiveSubgroupDraft(name: december.name, fileIDs: december.fileIDs)]
        let plan = try ArchiveClassificationPlanner.plan(parent: c, drafts: drafts, mode: .logical, store: box.store, root: box.archive.path)
        #expect(plan.canExecute && plan.issues.isEmpty && plan.moving.isEmpty && plan.newSubgroups == 2)
        #expect(plan.assigning.count == september.fileIDs.count + december.fileIDs.count)
        // 보관 계획은 옮길 것이 없어도(이 사례의 "이동 0") 분류 계획은 실행할 수 있다.
        #expect(try box.rowCount("nested_members") == 0)   // 계획만으로는 아무것도 바뀌지 않는다

        let disk = box.diskState()
        let operationsBefore = try box.rowCount("archive_operations")
        let result = ArchiveClassificationExecutor.apply(parent: c, drafts: drafts, mode: .logical, method: "month", store: box.store, mover: box.mover, root: box.archive.path)
        #expect(result.failures.isEmpty && result.verified && result.moved == 0)
        #expect(result.created.count == 2 && result.applied == plan.assigning.count)
        #expect(box.diskState() == disk)                    // 파일 이름·크기·수정 시각·위치 그대로
        #expect(try box.store.file(id: folderA.id)?.currentPath == folderA.currentPath)
        #expect(try box.store.members(of: c.id).count == 23)   // 상위 모음 소속은 그대로(폴더 안 파일이 최상위 항목으로 복제되지 않는다)
        let sub9 = try #require(try box.store.subgroups(of: c.id).first { $0.displayName == "2025년 9월" })
        #expect(sub9.archiveFolder == nil && sub9.parentID == c.id)
        let nested9 = try box.store.nestedMembers(of: sub9.id)
        #expect(nested9.count == september.fileIDs.filter(ArchiveNestedID.isNested).count && nested9.allSatisfy { $0.folderID == folderA.id })
        #expect(try box.store.members(of: sub9.id).count == september.fileIDs.filter { !ArchiveNestedID.isNested($0) }.count)
        // 낱개 파일의 변경만 저널에 남는다(폴더 안 파일은 저널을 타지 않는다).
        #expect(try box.rowCount("archive_operations") - operationsBefore == result.directAssigned)

        // 다시 분석·다시 적용: 소속이 늘지 않는다.
        let again = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        #expect(again.unchanged == 121 && again.added == 0 && again.modified == 0)
        let after = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(after.counts.alreadyClassified == result.applied + 1 && after.counts.eligible == 142 - result.applied - 1)
        #expect(after.suggestions.allSatisfy { s in s.groups.allSatisfy { g in g.fileIDs.allSatisfy { !september.fileIDs.contains($0) } } })
        let rows = try box.rowCount("nested_members")
        for _ in 0..<3 {
            let repeated = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: sub9.displayName, fileIDs: september.fileIDs, existingCollectionID: sub9.id)],
                                                               mode: .logical, store: box.store, mover: box.mover, root: box.archive.path)
            #expect(repeated.applied == 0 && repeated.skipped == september.fileIDs.count)
        }
        #expect(try box.rowCount("nested_members") == rows && (try box.rowCount("classification_applications")) == 1)

        // 되돌리기: 이번 적용이 만든 관계만 사라진다.
        let last = try #require(try box.store.lastClassificationApplication(parentID: c.id))
        #expect(last.id == result.applicationID && last.nestedCount == result.nestedAssigned)
        let undo = ArchiveClassificationExecutor.undo(applicationID: last.id, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(undo.failures.isEmpty && undo.removedNested == result.nestedAssigned && undo.restoredDirect == result.directAssigned && undo.removedSubgroups == 2)
        #expect(try box.rowCount("nested_members") == 0)
        #expect(try box.store.subgroups(of: c.id).map(\.id) == [manual.id])
        #expect(try box.store.members(of: manual.id).map(\.id) == [files[20].id])
        #expect(try box.store.members(of: c.id).count == 23 && box.diskState() == disk)
        #expect(try box.store.lastClassificationApplication(parentID: c.id) == nil)
        #expect(try box.store.classificationApplications(parentID: c.id).first?.undoneAt != nil)   // 분류 이력은 남는다
        #expect(ArchiveClassificationExecutor.undo(applicationID: last.id, store: box.store, mover: box.mover, root: box.archive.path).failures == ["이미 되돌린 적용입니다"])
        _ = folderB
    }

    @Test("이미 보관된 폴더: 보관 계획은 이동 0이어도 분류는 적용되고, 폴더를 통째로 옮겨도 소속이 따라간다")
    func archivedFolderStillClassifies() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "여행", archiveFolder: "여행")
        let folder = try box.folder("삿포로", files: ["20261001_1.jpg": "a", "20261002_2.jpg": "b", "20261101_3.jpg": "c", "20261102_4.jpg": "d"], in: c)
        let change = try box.store.storeChange(fileID: folder.id, collectionID: c.id)
        let outcome = box.mover.archive([ArchiveMoveRequest(fileID: folder.id, destinationDirectory: box.archive.appendingPathComponent("여행").path, change: change)])
        #expect(outcome.first?.error == nil)
        let archived = try #require(try box.store.file(id: folder.id))
        #expect(archived.lifecycle == .archived && archived.currentPath?.hasPrefix(box.archive.path) == true)
        let archivePlan = ArchiveCollectionPlanner.plan(collection: try #require(try box.store.collection(id: c.id)), members: try box.store.members(of: c.id),
                                                        root: box.archive.path, options: .init(), otherFolders: [:])
        #expect(archivePlan.moving.isEmpty)   // 보관할 것이 없다

        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let month = try #require(analysis.suggestions.first { $0.method == .month })
        let drafts = month.groups.map { ArchiveSubgroupDraft(name: $0.name, fileIDs: $0.fileIDs) }
        let operations = try box.rowCount("archive_operations")
        let disk = box.diskState()
        let result = ArchiveClassificationExecutor.apply(parent: c, drafts: drafts, mode: .logical, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(result.nestedAssigned == 4 && result.moved == 0 && result.verified)
        #expect(try box.rowCount("archive_operations") == operations && box.diskState() == disk)   // 보관 기록·파일 그대로

        // 폴더를 통째로 다른 곳으로(되돌리기 = 수신함으로) — 소속은 폴더 레코드를 따라간다.
        let batch = try #require(try box.store.recentOperations(limit: 1).first?.batchID)
        #expect(box.mover.undo(batchID: batch).first?.error == nil)
        let moved = try #require(try box.store.file(id: folder.id)?.currentPath)
        #expect(moved != archived.currentPath)
        let after = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(after.counts.alreadyClassified == 4 && after.counts.orphanedMembers == 0)
    }

    @Test("증분 분석: 바뀌지 않은 파일은 다시 읽지 않고, 추가·수정·삭제를 구분한다. 사라진 파일의 소속은 지우지 않는다")
    func incrementalReanalysis() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "증분")
        let folder = try box.folder("묶음", files: ["20250101_a.jpg": "a", "20250201_b.jpg": "b", "하위/20250301_c.jpg": "c"], in: c)
        let root = URL(fileURLWithPath: try #require(folder.currentPath))
        let extracted = Counter()
        let counting = options { o in o.extract = { url in extracted.add(); return await stubExtract(url) } }
        #expect(try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: counting).added == 3)
        #expect(extracted.value == 3)
        let second = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: counting)
        #expect(second.unchanged == 3 && second.added == 0 && extracted.value == 3)   // 캐시 사용

        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let id = try #require(analysis.items.values.first { $0.fileName == "20250301_c.jpg" }?.id)
        let applied = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "3월", fileIDs: [id])], mode: .logical,
                                                          store: box.store, mover: box.mover, root: box.archive.path)
        #expect(applied.nestedAssigned == 1)

        ArchiveFixtures.write("새 파일", to: root.appendingPathComponent("20250401_d.jpg"))
        ArchiveFixtures.write("바뀐 내용입니다", to: root.appendingPathComponent("20250101_a.jpg"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("하위/20250301_c.jpg"))
        let third = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: counting)
        #expect(third.added == 1 && third.modified == 1 && third.missing == 1 && third.unchanged == 1)
        let after = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(after.counts.nestedFiles == 3 && after.counts.orphanedMembers == 1)   // 소속은 남고 "원본 없음"으로 센다
        #expect(try box.store.nestedMembers(parentID: c.id).count == 1)

        let full = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options { $0.full = true })
        #expect(full.unchanged == 0 && full.modified == 3)
    }

    @Test("폴더가 사라짐: SOURCE_MISSING — 이전 분석과 소속을 지우지 않고, 다른 경로를 임의로 잇지 않는다")
    func missingFolder() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "사라짐")
        let folder = try box.folder("폴더", files: ["20250101_a.jpg": "a", "20250201_b.jpg": "b"], in: c)
        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let first = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let ids = first.items.keys.sorted()
        #expect(ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "하나", fileIDs: [ids[0]])], mode: .logical,
                                                    store: box.store, mover: box.mover, root: box.archive.path).nestedAssigned == 1)
        try FileManager.default.removeItem(atPath: try #require(folder.currentPath))
        // 같은 이름의 다른 폴더가 옆에 있어도 잇지 않는다.
        ArchiveFixtures.write("a", to: box.tray.appendingPathComponent("다른 곳/폴더/20250101_a.jpg"))

        let report = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        #expect(report.failedFolders == 1)
        #expect(try box.store.nestedScan(folderID: folder.id)?.state == .sourceMissing)
        #expect(try box.store.nestedEntries(folderID: folder.id).count == 2)        // 이전 분석 결과 보존
        #expect(try box.store.nestedMembers(parentID: c.id).count == 1)             // 소속 보존
        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(analysis.counts.missingFolders == 1 && analysis.items.isEmpty && analysis.suggestions.isEmpty)
        #expect(analysis.emptyReason?.contains("찾을 수 없습니다") == true)
        let plan = try ArchiveClassificationPlanner.plan(parent: c, drafts: [ArchiveSubgroupDraft(name: "둘", fileIDs: [ids[1]])], mode: .logical,
                                                         store: box.store, root: box.archive.path)
        #expect(plan.entries.map(\.status) == [.missing] && !plan.canExecute)
        // 실패한 폴더만 다시: 폴더가 돌아오면 다시 읽는다.
        #expect(try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options { $0.failedOnly = true }).folders == 1)
    }

    @Test("메타데이터 없음: 분석이 실패하지 않고, 날짜를 지어내지 않으며, 폴더·종류로는 나눌 수 있다")
    func missingMetadata() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "문서와 영상")
        _ = try box.folder("자료", files: ["영상/a.mp4": "1", "영상/b.mp4": "2", "문서/c.pdf": "3", "문서/d.pdf": "4", "문서/e.txt": "5"], in: c)
        // 진짜 추출기로 — 내용이 영상·PDF가 아니어도 실패하지 않아야 한다.
        let report = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store)
        #expect(report.added == 5)
        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        #expect(analysis.counts.eligible == 5 && analysis.counts.missingDate == 5)
        #expect(analysis.items.values.allSatisfy { $0.captureDate == nil && $0.captureSource == .unknown })
        let methods = Set(analysis.suggestions.map(\.method))
        #expect(methods.contains(.folder) || methods.contains(.kind))
        #expect(!methods.contains(.month) && !methods.contains(.day) && !methods.contains(.activity))
    }

    @Test("진짜 추출기: 폴더 안 사진의 EXIF 촬영일을 읽고 근거를 남긴다")
    func realExtractorReadsExif() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "EXIF")
        let folder = try box.folder("사진", files: [:], in: c)
        let root = URL(fileURLWithPath: try #require(folder.currentPath))
        SyntheticPhoto.write(SyntheticPhoto.scene(seed: 1, w: 320, h: 240), to: root.appendingPathComponent("IMG_0001.jpg"), capture: "2025:09:02 10:20:30")
        SyntheticPhoto.write(SyntheticPhoto.scene(seed: 2, w: 320, h: 240), to: root.appendingPathComponent("이름만.jpg"))
        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store)
        let entries = Dictionary(try box.store.nestedEntries(folderID: folder.id).map { ($0.fileName, $0) }, uniquingKeysWith: { a, _ in a })
        let exif = try #require(entries["IMG_0001.jpg"])
        #expect(exif.captureSource == .exifLocal && exif.kind == .photo)
        #expect(Calendar.current.dateComponents([.year, .month, .day], from: try #require(exif.captureDate)) == DateComponents(year: 2025, month: 9, day: 2))
        #expect(entries["이름만.jpg"]?.captureDate == nil && entries["이름만.jpg"]?.captureSource == .unknown)   // 수정일을 촬영일로 쓰지 않는다
    }

    @Test("기존 세부 모음: 이름만 같다고 합치지 않고, 고르면 그 모음에 넣는다. 다른 모음의 세부 모음은 대상이 될 수 없다")
    func existingSubgroups() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "가족")
        let other = try box.store.createCollection(name: "회사")
        let foreign = try box.store.createLogicalSubgroup(parent: other, name: "9월")
        let mine = try box.store.createLogicalSubgroup(parent: c, name: "9월")
        _ = try box.folder("받은 것", files: ["20250901_a.jpg": "a", "20250902_b.jpg": "b"], in: c)
        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let ids = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store).items.keys.sorted()

        let clash = try ArchiveClassificationPlanner.plan(parent: c, drafts: [ArchiveSubgroupDraft(name: "9월", fileIDs: ids)], mode: .logical, store: box.store, root: box.archive.path)
        #expect(!clash.canExecute && clash.issues.first?.contains("겹칩니다") == true)
        let refused = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "9월", fileIDs: ids)], mode: .logical,
                                                          store: box.store, mover: box.mover, root: box.archive.path)
        #expect(refused.applied == 0 && !refused.failures.isEmpty)
        #expect(try box.rowCount("nested_members") == 0)
        #expect(try box.rowCount("classification_applications") == 0)

        let wrong = try ArchiveClassificationPlanner.plan(parent: c, drafts: [ArchiveSubgroupDraft(name: "9월", fileIDs: ids, existingCollectionID: foreign.id)],
                                                          mode: .logical, store: box.store, root: box.archive.path)
        #expect(!wrong.canExecute)

        let result = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "9월", fileIDs: ids, existingCollectionID: mine.id)],
                                                         mode: .logical, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(result.nestedAssigned == 2 && result.created.isEmpty)
        #expect(try box.store.nestedMembers(of: mine.id).count == 2 && (try box.store.nestedMembers(of: foreign.id)).isEmpty)
        // 되돌려도 원래 있던 세부 모음은 남는다(이 적용이 만든 것이 아니다).
        _ = ArchiveClassificationExecutor.undo(applicationID: result.applicationID, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(try box.store.collection(id: mine.id) != nil && (try box.store.nestedMembers(of: mine.id)).isEmpty)
        // 논리 소속 하나만 빼기.
        let one = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "9월", fileIDs: ids, existingCollectionID: mine.id)],
                                                      mode: .logical, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(one.nestedAssigned == 2)
        let parsed = try #require(ArchiveNestedID.parse(ids[0]))
        #expect(try box.store.removeNestedMember(parentID: c.id, folderID: parsed.folderID, relativePath: parsed.relativePath) == 1)
        #expect(try box.store.nestedMembers(of: mine.id).count == 1)
    }

    @Test("물리 방식: 보관된 낱개 파일은 세부 폴더로 옮기고 폴더 안 파일은 옮기지 않는다 — 한 번에 되돌린다")
    func physicalModeMovesOnlyLooseFiles() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "행사", archiveFolder: "행사")
        var loose: [ArchiveFileRecord] = []
        for (i, name) in ["가.jpg", "나.jpg"].enumerated() {
            let record = try box.file(name, contents: "loose-\(i)", in: c, capture: date(2025, 9, 1 + i))
            let change = try box.store.storeChange(fileID: record.id, collectionID: c.id)
            #expect(box.mover.archive([ArchiveMoveRequest(fileID: record.id, destinationDirectory: box.archive.appendingPathComponent("행사").path, change: change)]).first?.error == nil)
            loose.append(try #require(try box.store.file(id: record.id)))
        }
        let folder = try box.folder("받은 폴더", files: ["20250903_x.jpg": "x", "20250904_y.jpg": "y"], in: c)
        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let nestedIDs = analysis.items.values.filter(\.isNested).map(\.id).sorted()
        let drafts = [ArchiveSubgroupDraft(name: "9월 행사", fileIDs: loose.map(\.id) + nestedIDs)]
        let parent = try #require(try box.store.collection(id: c.id))
        let plan = try ArchiveClassificationPlanner.plan(parent: parent, drafts: drafts, mode: .physical, store: box.store, root: box.archive.path)
        #expect(plan.moving.count == 2 && plan.assigning.count == 2 && plan.canExecute)
        let folderListing = FileManager.default.subpaths(atPath: try #require(folder.currentPath))?.sorted()

        let result = ArchiveClassificationExecutor.apply(parent: parent, drafts: drafts, mode: .physical, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(result.moved == 2 && result.nestedAssigned == 2 && result.failures.isEmpty && result.created.count == 1)
        let sub = try #require(try box.store.subgroups(of: c.id).first)
        #expect(sub.archiveFolder == "행사/9월 행사")
        #expect(try box.store.file(id: loose[0].id)?.currentPath == box.archive.appendingPathComponent("행사/9월 행사/가.jpg").path)
        #expect(FileManager.default.subpaths(atPath: try #require(folder.currentPath))?.sorted() == folderListing)   // 폴더는 흩지 않는다
        #expect(try box.store.nestedMembers(of: sub.id).count == 2)

        let undo = ArchiveClassificationExecutor.undo(applicationID: result.applicationID, store: box.store, mover: box.mover, root: box.archive.path)
        #expect(undo.failures.isEmpty && undo.removedNested == 2 && undo.restoredDirect == 2 && undo.removedSubgroups == 1)
        #expect(try box.store.file(id: loose[0].id)?.currentPath == loose[0].currentPath)
        #expect(!FileManager.default.fileExists(atPath: box.archive.appendingPathComponent("행사/9월 행사").path))
        #expect(try box.store.subgroups(of: c.id).isEmpty)
    }

    @Test("범위: 고른 폴더만 분석·분류하고, 다른 작업의 되돌리기 뒤 정리가 논리 세부 모음을 지우지 않는다")
    func scopeAndCleanup() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "범위")
        let a = try box.folder("A", files: ["20250101_1.jpg": "1", "20250201_2.jpg": "2"], in: c)
        let b = try box.folder("B", files: ["20250301_3.jpg": "3", "20250401_4.jpg": "4"], in: c)
        let only = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options { $0.folderIDs = [a.id] })
        #expect(only.folders == 1 && only.added == 2)
        #expect(try box.store.nestedScan(folderID: b.id) == nil)
        try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let scoped = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store, folderIDs: [b.id])
        #expect(scoped.items.count == 2 && scoped.items.values.allSatisfy { $0.folderID == b.id })
        #expect(scoped.counts.nestedFiles == 4)   // 집계는 모음 전체

        let result = ArchiveClassificationExecutor.apply(parent: c, drafts: [ArchiveSubgroupDraft(name: "B 묶음", fileIDs: Array(scoped.items.keys))], mode: .logical,
                                                         store: box.store, mover: box.mover, root: box.archive.path)
        #expect(result.nestedAssigned == 2)
        #expect(ArchiveSubgroupExecutor.cleanupEmptySubgroups(store: box.store, root: box.archive.path) == 0)
        #expect(try box.store.subgroups(of: c.id).count == 1)
        #expect(try box.store.nestedMemberCounts()[result.created[0]] == 2)
        // 세부 모음을 지우면 논리 소속도 함께 사라진다(파일은 그대로).
        try box.store.deleteCollection(id: result.created[0])
        #expect(try box.rowCount("nested_members") == 0)
        #expect(FileManager.default.fileExists(atPath: try #require(b.currentPath) + "/20250301_3.jpg"))
    }

    @Test("중단: 분석 도중 멈추면 '일부만 분석됨'으로 남고 다시 분석하면 이어서 끝난다")
    func cancellation() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "중단")
        var files: [String: String] = [:]
        for i in 0..<20 { files[String(format: "202501%02d_%d.jpg", 1 + i, i)] = "f\(i)" }
        let folder = try box.folder("큰 폴더", files: files, in: c)
        let seen = Counter()
        let report = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options { o in
            o.extract = { url in seen.add(); return await stubExtract(url) }
            o.cancelled = { seen.value >= 5 }
        })
        #expect(report.cancelled && report.added == 5)
        #expect(try box.store.nestedScan(folderID: folder.id)?.state == .partial)
        #expect(try box.store.nestedEntries(folderID: folder.id).count == 5)
        let resumed = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        #expect(resumed.unchanged == 5 && resumed.added == 15)
        #expect(try box.store.nestedScan(folderID: folder.id)?.state == .scanned)
    }

    @Test("v7 → v8: 기존 데이터 유지, v7-backup, 다시 실행해도 같다. 표는 추가만 한다")
    func migrateV7toV8() throws {
        let dir = ArchiveFixtures.tempDir("v8"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("archive.sqlite")
        let v7 = try ArchiveDatabase(url: url)
        try v7.perform { db in
            try db.executeScript(ArchiveSchema.v1); try db.executeScript(ArchiveSchema.v2); try ArchiveSchema.applyV7(db); try db.setUserVersion(7)
            try db.execute("""
                INSERT INTO file_records (id, file_name, current_path, original_path, last_known_path, size, is_directory, source, received_at, lifecycle, location_status)
                VALUES ('d1','폴더','/x/폴더','/x/폴더','/x/폴더',0,1,'received',1,'REGISTERED','LOCATION_VERIFIED')
                """)
        }
        let tablesBefore = try v7.perform { try $0.query("SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name") }
            .reduce(into: [String: String]()) { $0[$1.string("name") ?? ""] = $1.string("sql") ?? "" }
        let store = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try store.db.perform { $0.userVersion } == 8 && ArchiveSchema.currentVersion == 8)
        #expect(try store.file(id: "d1")?.isDirectory == true)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("archive.sqlite.v7-backup").path))
        let tablesAfter = try store.db.perform { try $0.query("SELECT name, sql FROM sqlite_master WHERE type = 'table' ORDER BY name") }
            .reduce(into: [String: String]()) { $0[$1.string("name") ?? ""] = $1.string("sql") ?? "" }
        for (name, sql) in tablesBefore { #expect(tablesAfter[name] == sql, "기존 표 \(name)이 바뀌었다") }
        #expect(Set(tablesAfter.keys).subtracting(tablesBefore.keys) == ["nested_scans", "nested_entries", "nested_members", "classification_applications"])
        try store.saveNestedScan(ArchiveNestedScan(folderID: "d1", state: .scanned, fileCount: 3))
        try store.db.perform { try $0.setUserVersion(7) }
        let again = try ArchiveStore(database: ArchiveDatabase(url: url))
        #expect(try again.db.perform { $0.userVersion } == 8 && (try again.nestedScan(folderID: "d1"))?.fileCount == 3)
    }

    @Test("성능(합성): 폴더 안 3,000개 분석·증분·추천, 캐시 10,000건 추천 — 시간은 기록만 한다")
    func performance() async throws {
        let box = try NestedSandbox(); defer { box.cleanup() }
        let c = try box.store.createCollection(name: "성능")
        var files: [String: String] = [:]
        for i in 0..<3_000 { files[String(format: "%02d/2025%02d%02d_%04d.jpg", i % 30, 1 + i % 12, 1 + i % 28, i)] = "p\(i)" }
        let folder = try box.folder("3000", files: files, in: c)
        let started = ProcessInfo.processInfo.systemUptime
        let first = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let analyzed = ProcessInfo.processInfo.systemUptime
        let second = try await ArchiveNestedAnalyzer.analyze(collectionID: c.id, store: box.store, options: options())
        let incremental = ProcessInfo.processInfo.systemUptime
        let analysis = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let suggested = ProcessInfo.processInfo.systemUptime
        #expect(first.added == 3_000 && second.unchanged == 3_000 && analysis.counts.eligible == 3_000 && !analysis.suggestions.isEmpty)

        // 캐시 10,000건(디스크 없이 DB 행만) — 추천 계산.
        var entries: [ArchiveNestedEntry] = []
        for i in 0..<10_000 {
            entries.append(ArchiveNestedEntry(folderID: folder.id, relativePath: String(format: "%03d/f%05d.jpg", i % 200, i), size: Int64(i), modifiedNS: 1, ext: "jpg",
                                              captureDate: date(2024 + i % 2, 1 + i % 12, 1 + i % 28), captureSource: .exifLocal))
        }
        try box.store.replaceNestedEntries(folderID: folder.id, entries)
        let before = ProcessInfo.processInfo.systemUptime
        let large = try ArchiveCollectionClassifier.analysis(collectionID: c.id, store: box.store)
        let done = ProcessInfo.processInfo.systemUptime
        #expect(large.counts.eligible == 10_000 && large.suggestions.contains { $0.method == .month || $0.method == .year })
        print(String(format: "[NestedPerf] analyze3000=%.3fs incremental3000=%.3fs suggest3000=%.3fs suggest10000=%.3fs",
                     analyzed - started, incremental - analyzed, suggested - incremental, done - before))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}
