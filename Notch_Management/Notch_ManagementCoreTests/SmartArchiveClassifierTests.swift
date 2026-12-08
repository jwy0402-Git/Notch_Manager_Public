import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

// Smart Archive 분석·분류 — 파일명 단서(Travel Atlas 테스트 벡터), 메타데이터 추출, 묶음, 규칙, 어린이집 3,000장 시나리오, 보관 기간.

private let seoul = TimeZone(identifier: "Asia/Seoul")!
private var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = seoul
    return c
}

private func record(_ name: String, capture: Date? = nil, lat: Double? = nil, lon: Double? = nil, session: String? = nil,
                    device: String? = nil, received: Date = Date(timeIntervalSince1970: 1_793_500_000), size: Int64 = 1_000,
                    sha: String? = nil) -> ArchiveFileRecord {
    var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: "/tray/\(name)", name: name, size: size, addedAt: received,
                                                          origin: device, isDirectory: false))
    r.metadata.captureDate = capture
    r.metadata.captureSource = capture == nil ? .unknown : .exifWithOffset
    r.metadata.latitude = lat
    r.metadata.longitude = lon
    r.sessionID = session
    r.sha256 = sha
    r.analysisState = .done
    return r
}

private func date(_ text: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = seoul
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: text)!
}

@Suite("Smart Archive — 파일명 단서 (Travel Atlas 벡터)")
struct SmartArchiveFilenameTests {
    @Test("메신저·스크린샷·카메라·Android 날짜형 파일명", arguments: [
        ("KakaoTalk_20261007_101530123.jpg", "kakaotalk", "2026-10-07T10:15:30", false),
        ("KakaoTalk_Photo_2026-10-07-10-15-30 001.jpeg", "kakaotalk", "2026-10-07T10:15:30", false),
        ("IMG-20261007-WA0001.jpg", "whatsapp", "2026-10-07T00:00:00", false),
        ("Screenshot 2026-10-07 at 10.15.30.png", "screenshot", "2026-10-07T10:15:30", false),
        ("스크린샷 2026-10-07 101530.png", "screenshot", "2026-10-07T10:15:30", false),
        ("IMG_1234.HEIC", "camera-seq", nil, true),
        ("20261102_080101.jpg", "datetime-name", "2026-11-02T08:01:01", false),
        ("PXL_20261007_011530123.jpg", "datetime-name", "2026-10-07T01:15:30", true),
        ("20261302_080101.jpg", "datetime-name", nil, false),
    ] as [(String, String, String?, Bool)])
    func hints(name: String, pattern: String, capture: String?, camera: Bool) {
        let hint = ArchiveFilenameHint.parse(name)
        #expect(hint.pattern == pattern || hint.app == pattern)
        #expect(hint.captureLocal == capture)
        #expect(hint.cameraLike == camera)
    }

    @Test("연번 접두어와 번호")
    func sequence() {
        let hint = ArchiveFilenameHint.parse("IMG_1201.JPG")
        #expect(hint.sequencePrefix == "IMG_" && hint.sequenceNumber == 1201)
    }
}

@Suite("Smart Archive — 메타데이터 추출")
struct SmartArchiveMetadataTests {
    /// ImageIO로 EXIF·GPS가 든 작은 JPEG을 만든다.
    static func makeJPEG(at url: URL, original: String, offset: String?, lat: Double?, lon: Double?) throws {
        let context = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: original]
        if let offset { exif["OffsetTimeOriginal" as CFString] = offset }
        var props: [CFString: Any] = [kCGImagePropertyExifDictionary: exif]
        if let lat, let lon {
            props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: abs(lat), kCGImagePropertyGPSLatitudeRef: lat < 0 ? "S" : "N",
                                                    kCGImagePropertyGPSLongitude: abs(lon), kCGImagePropertyGPSLongitudeRef: lon < 0 ? "W" : "E"]
        }
        CGImageDestinationAddImage(destination, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test("EXIF 촬영 시각(+09:00)·GPS·크기를 읽고 수정일과 구분한다")
    func jpegWithOffset() async throws {
        let dir = ArchiveFixtures.tempDir("meta"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("kid.jpg")
        try Self.makeJPEG(at: url, original: "2026:10:07 10:15:30", offset: "+09:00", lat: 37.5665, lon: 126.9780)
        let metadata = await ArchiveMetadataExtractor.extract(from: url)
        #expect(metadata.captureDate == date("2026-10-07 10:15").addingTimeInterval(30))
        #expect(metadata.captureSource == .exifWithOffset && metadata.captureOffset == "+09:00")
        #expect(metadata.width == 8 && metadata.height == 6)
        #expect(abs((metadata.latitude ?? 0) - 37.5665) < 1e-4 && abs((metadata.longitude ?? 0) - 126.9780) < 1e-4)
        #expect(metadata.fsModified != nil && metadata.fsModified != metadata.captureDate)
    }

    @Test("시간대가 없으면 exif(시간대 없음)로 구분, null island GPS는 버린다")
    func noOffsetNullIsland() async throws {
        let dir = ArchiveFixtures.tempDir("meta"); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("x.jpg")
        try Self.makeJPEG(at: url, original: "2026:10:07 10:15:30", offset: nil, lat: 0.00001, lon: 0.00002)
        let metadata = await ArchiveMetadataExtractor.extract(from: url)
        #expect(metadata.captureSource == .exifLocal && metadata.captureOffset == nil)
        #expect(metadata.latitude == nil && !metadata.hasGPS)
    }

    @Test("MKV·알 수 없는 형식 — 메타데이터가 없으면 알 수 없음(수정일로 대신하지 않음), 파일명 날짜는 낮은 신뢰도로")
    func unsupportedFormats() async throws {
        let dir = ArchiveFixtures.tempDir("meta"); defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = ArchiveFixtures.write("not really matroska", to: dir.appendingPathComponent("Spider-Man.2026.mkv"))
        let bin = ArchiveFixtures.write("\u{0}\u{1}", to: dir.appendingPathComponent("20261102_080101.bin"))
        let a = await ArchiveMetadataExtractor.extract(from: mkv)
        #expect(a.captureDate == nil && a.captureSource == .unknown && a.ext == "mkv" && a.fsModified != nil)
        let b = await ArchiveMetadataExtractor.extract(from: bin)
        #expect(b.captureSource == .filename && b.captureDate != nil)
    }

    @Test("ISO 6709·EXIF 오프셋 파싱")
    func parsers() {
        #expect(ArchiveMetadataExtractor.parseISO6709("+37.5665+126.9780+010.000/").map { [$0.lat, $0.lon] } == [37.5665, 126.9780])
        #expect(ArchiveMetadataExtractor.parseISO6709("+00.0000+000.0000/") == nil)
        #expect(ArchiveMetadataExtractor.timeZone(fromOffset: "-03:30")?.secondsFromGMT() == -12_600)
        #expect(ArchiveMetadataExtractor.timeZone(fromOffset: "garbage") == nil)
    }
}

@Suite("Smart Archive — 분류 제안")
struct SmartArchiveClassifierTests {
    @Test("시간대 묶음 — 40분 초과·날짜 변경·400m 초과에서 나뉜다(Travel Atlas 기준)")
    func moments() {
        let files = [
            record("a.jpg", capture: date("2026-10-07 10:00"), lat: 37.5665, lon: 126.9780),
            record("b.jpg", capture: date("2026-10-07 10:30"), lat: 37.5666, lon: 126.9781),     // 30분 뒤, 근처 → 같은 묶음
            record("c.jpg", capture: date("2026-10-07 11:20")),                                    // 50분 뒤 → 새 묶음
            record("d.jpg", capture: date("2026-10-07 11:25"), lat: 37.6000, lon: 127.0500),
            record("e.jpg", capture: date("2026-10-07 11:30"), lat: 37.5665, lon: 126.9780),     // d에서 8km → 새 묶음
            record("f.jpg", capture: date("2026-10-08 00:05")),                                    // 날짜 변경 → 새 묶음
            record("g.jpg"),                                                                       // 촬영일 없음 → 제외
        ]
        let groups = ArchiveClassifier.moments(files, calendar: calendar).map { $0.map(\.fileName) }
        #expect(groups == [["a.jpg", "b.jpg"], ["c.jpg", "d.jpg"], ["e.jpg"], ["f.jpg"]])
    }

    @Test("어린이집 3,000장 — 사용자 규칙 하나로 모두 묶고 촬영 월별 폴더를 제안, 촬영일 없는 사진은 수신일 기준")
    func childcareScenario() {
        let session = UUID().uuidString
        var files: [ArchiveFileRecord] = []
        let start = date("2026-09-01 09:00")
        for index in 0..<3_000 {
            let capture: Date? = index % 50 == 0 ? nil : start.addingTimeInterval(Double(index) * 2_600)
            files.append(record(String(format: "KakaoTalk_%04d.jpg", index), capture: capture, session: session, device: "Galaxy S25 Ultra",
                                received: date("2026-11-02 08:00")))
        }
        let rule = ArchiveRule(name: "어린이집", category: "Childcare",
                               conditions: ArchiveRuleConditions(fileKinds: [.photo], sourceDevice: "S25"),
                               template: "{root}/Family/{category}/{yyyy}/{yyyy-MM}", priority: 1)
        var proposals: [ArchiveProposal] = []
        let elapsed = ArchiveFixtures.seconds {
            proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: files, rules: [rule], root: "/Personal Archive", calendar: calendar))
        }
        print("[SmartArchivePerf] classify 3,000 childcare photos: \(elapsed)s")
        #expect(elapsed < 3)
        #expect(proposals.count == 1)
        let proposal = proposals[0]
        #expect(proposal.kind == .rule && proposal.items.count == 3_000 && proposal.confidence == .high)
        #expect(proposal.evidence.contains("사용자 규칙 '어린이집'과 일치"))
        let folders = Set(proposal.items.map(\.destinationDirectory))
        #expect(folders.isSuperset(of: ["/Personal Archive/Family/Childcare/2026/2026-09", "/Personal Archive/Family/Childcare/2026/2026-10"]))
        // 촬영일 없는 60장은 수신일(11월) 폴더
        let undated = Set(files.filter { $0.metadata.captureDate == nil }.map(\.id))
        #expect(proposal.items.filter { undated.contains($0.fileID) }.allSatisfy { $0.destinationDirectory.hasSuffix("2026-11") })
    }

    @Test("규칙 없이도 같은 수신 세션을 묶고 근거(세션·시간대·장소)를 보인다. GPS 없음을 어린이집으로 단정하지 않는다")
    func batchWithoutRules() {
        let session = "S1"
        let files = (0..<12).map { i in
            record("IMG_\(1200 + i).jpg", capture: date("2026-10-07 10:00").addingTimeInterval(Double(i) * 60),
                   lat: 37.5665, lon: 126.9780, session: session, device: "Galaxy S25 Ultra")
        }
        let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: files, root: "/A", calendar: calendar))
        #expect(proposals.count == 1 && proposals[0].kind == .batch && proposals[0].confidence == .high)
        #expect(proposals[0].evidence.contains { $0.hasPrefix("동일 수신 세션") })
        #expect(proposals[0].evidence.contains { $0.hasPrefix("동일 장소에서 촬영") })
        #expect(proposals[0].evidence.contains { $0.hasPrefix("촬영 시간대") })
        #expect(!proposals[0].category.contains("어린이집"))
        #expect(proposals[0].items.allSatisfy { $0.destinationDirectory == "/A/사진/2026/2026-10" })
    }

    @Test("완전 중복(SHA-256)은 다른 제안에서 빼고 이미 있는 위치를 보인다 — 자동 삭제 없음")
    func duplicates() {
        var archived = record("old.jpg", sha: "same")
        archived.lifecycle = .archived
        archived.currentPath = "/A/old.jpg"
        let base = Date(timeIntervalSince1970: 1_793_500_000)
        let inbox = [record("new.jpg", received: base, sha: "same"), record("twin1.jpg", received: base.addingTimeInterval(10), sha: "t"),
                     record("twin2.jpg", received: base.addingTimeInterval(20), sha: "t"), record("solo.pdf", received: base)]
        let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: inbox, archived: [archived], root: "/A", calendar: calendar))
        let dup = proposals.first { $0.kind == .duplicate }!
        #expect(Set(dup.fileIDs) == Set([inbox[0].id, inbox[2].id]))
        #expect(dup.items.first { $0.fileID == inbox[0].id }?.duplicateOf == "/A/old.jpg")
        // 짝 파일 ID — 검토 화면이 "받은 이름 → 보관본 이름·모음"을 보이고, 정리 직전에 짝을 다시 확인한다
        #expect(dup.items.first { $0.fileID == inbox[0].id }?.duplicateOfID == archived.id)
        #expect(dup.items.first { $0.fileID == inbox[2].id }?.duplicateOfID == inbox[1].id)
        #expect(dup.evidence.contains { $0.hasPrefix("자동으로 지우지 않습니다") })
        #expect(dup.evidence.contains { $0.contains("이름이 달라도") })
        #expect(proposals.filter { $0.kind != .duplicate }.flatMap(\.fileIDs).allSatisfy { $0 != inbox[0].id && $0 != inbox[2].id })
    }

    @Test("규칙 충돌 — 우선순위가 이기고 다른 규칙은 후보로 남긴다. 파일 하나도 규칙과 맞으면 제안")
    func ruleConflict() {
        let file = record("어린이집_소풍.jpg", capture: date("2026-10-07 10:00"), device: "Galaxy S25 Ultra")
        let low = ArchiveRule(name: "가족", category: "Family", conditions: ArchiveRuleConditions(fileKinds: [.photo]),
                              template: ArchiveTemplate.defaultTemplate, priority: 5)
        let high = ArchiveRule(name: "어린이집", category: "Childcare", conditions: ArchiveRuleConditions(filenamePattern: "*어린이집*"),
                               template: ArchiveTemplate.defaultTemplate, priority: 1)
        let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: [file], rules: [low, high], root: "/A", calendar: calendar))
        #expect(proposals.count == 1 && proposals[0].title == "어린이집" && proposals[0].items[0].alternatives == ["가족"])
        #expect(proposals[0].evidence.contains { $0.contains("다른 규칙과도 일치") })
    }

    @Test("거절한 제안은 다시 보이지 않는다(같은 파일 묶음)")
    func dismissed() {
        let files = (0..<3).map { record("doc\($0).pdf", session: "S", device: "Mac") }
        let first = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: files, root: "/A", calendar: calendar))
        let again = ArchiveClassifier.propose(ArchiveClassifierInput(inbox: files, root: "/A", dismissed: Set(first.map(\.key)), calendar: calendar))
        #expect(!first.isEmpty && again.isEmpty)
    }

    @Test("폴더 템플릿 — 토큰 치환, 경로 탈출(..)과 구분자는 지운다")
    func template() {
        var r = record("a.jpg", capture: date("2026-10-07 10:00"), device: "S25/../../etc")
        r.metadata.ext = "jpg"
        let path = ArchiveTemplate.render("{root}/{category}/../{device}/{yyyy}/{yyyy-MM-dd}", root: "/Archive/", category: "Family/Kids",
                                          record: r, calendar: calendar)
        #expect(path == "/Archive/Family-Kids/S25-..-..-etc/2026/2026-10-07")
        #expect(ArchiveRule.wildcard("IMG_*.jpg", matches: "img_0001.JPG"))
        #expect(!ArchiveRule.wildcard("IMG_*.jpg", matches: "DSC_0001.jpg"))
    }
}

@Suite("Smart Archive — 보관 기간 알림")
struct SmartArchiveRetentionTests {
    @Test("7·14·30일 단계, 묶음 집계, Snooze는 더 높은 단계가 되면 풀린다, 아카이브된 파일은 제외")
    func tiers() {
        let now = date("2026-11-30 12:00")
        // B2: 보관 기간의 기준은 수신함 유입 시각(inbox_entered_at) — 이 테스트의 "received"는 유입 시각이다.
        func entered(_ r: ArchiveFileRecord) -> ArchiveFileRecord {
            var copy = r; copy.inboxEnteredAt = r.receivedAt; copy.inboxEnteredSource = .transfer; return copy
        }
        var archived = entered(record("done.jpg", received: now.addingTimeInterval(-40 * 86_400)))
        archived.lifecycle = .archived
        let inbox = [entered(record("new.jpg", received: now.addingTimeInterval(-2 * 86_400), size: 100)),
                     entered(record("week.jpg", received: now.addingTimeInterval(-8 * 86_400), size: 200)),
                     entered(record("old.mkv", received: now.addingTimeInterval(-31 * 86_400), size: 300)), archived]
        let summary = ArchiveRetention.summarize(inbox, now: now, calendar: calendar)
        #expect(summary.tier == .longTerm && summary.pendingCount == 2 && summary.pendingBytes == 500)
        #expect(summary.oldestDays == 31 && summary.oldestFileName == "old.mkv" && summary.visible)
        #expect(ArchiveRetentionTier.of(ageDays: 6) == .normal && ArchiveRetentionTier.of(ageDays: 7) == .advisory)
        #expect(ArchiveRetentionTier.of(ageDays: 14) == .warning && ArchiveRetentionTier.of(ageDays: 30) == .longTerm)
        let snoozed = ArchiveRetention.summarize(inbox, now: now, snoozedUntil: now.addingTimeInterval(86_400), snoozedTier: .longTerm, calendar: calendar)
        #expect(!snoozed.visible)
        let escalated = ArchiveRetention.summarize(inbox, now: now, snoozedUntil: now.addingTimeInterval(86_400), snoozedTier: .advisory, calendar: calendar)
        #expect(escalated.visible)
        #expect(!ArchiveRetention.summarize([inbox[0]], now: now, calendar: calendar).visible)
    }
}
