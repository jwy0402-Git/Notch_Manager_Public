import AppKit
import Combine
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2 Build 4 — Activity Center(우선순위·만료·설정 저장) · 전송 상태 → Activity · 컨트롤러 작업 이벤트(보관·Auto-Review·검토 대기·격리·복원)
// · 유사 사진 검토 컨트롤러 흐름(확정은 파일 그대로, 일괄 적용만 격리). 메모리 DB·임시 폴더·격리 UserDefaults만 쓴다.

@MainActor
private func waitUntil(_ timeout: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    return condition()
}

private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

private struct Defaults {
    let suite = "activity-tests-\(UUID().uuidString)"
    var store: UserDefaults { UserDefaults(suiteName: suite)! }
    func cleanup() { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
}

@MainActor
@Suite("Activity Center (v0.1.2 Build 4)", .serialized)
struct NotchActivityCenterTests {
    @Test("우선순위: 실패 > 검토 대기 > 전송 > 보관·격리·복원 > Auto-Review > 완료, 끝나면 완료(8초 — v0.1.3 B13 수리, 이전 2.5초)·실패(10초) 후 사라짐")
    func priorityAndExpiry() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        #expect(center.current == nil && center.glow == nil)
        center.begin(.autoReviewAnalyzing, id: "review-a", detail: "가을 산책")
        #expect(center.current?.kind == .autoReviewAnalyzing)
        center.begin(.archiving)
        #expect(center.current?.kind == .archiving)
        center.begin(.awaitingUserReview, id: "await-a")
        #expect(center.current?.kind == .awaitingUserReview)
        center.end(id: NotchActivityKind.archiving.rawValue, outcome: .failed, detail: "보관 실패")
        #expect(center.current?.kind == .failed)
        clock.advance(10.5); center.refresh()
        #expect(center.current?.kind == .awaitingUserReview)
        center.acknowledge(.awaitingUserReview)
        #expect(center.current?.kind == .autoReviewAnalyzing)
        center.begin(.autoReviewAnalyzing, id: "review-a", detail: "가을 산책 · 사진 21/50", progress: 0.42)
        #expect(center.current?.progressText == "42%")
        #expect(NotchActivityCaption.text(center.current!, compact: true) == "Auto-Review 분석 중 · 42%")
        center.end(id: "review-a")
        #expect(center.current?.kind == .completed)
        clock.advance(7.9); center.refresh()
        #expect(center.current?.kind == .completed, "완료 빛은 8초 동안 남는다")
        clock.advance(0.2); center.refresh()
        #expect(center.current == nil && center.entries.isEmpty)
    }

    @Test("검토 대기는 10분 뒤 자동으로 사라진다(오류·대기 상태가 계속 남지 않음)")
    func awaitingExpires() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        center.begin(.awaitingUserReview, id: SmartArchiveController.awaitingActivityID("c1"))
        clock.advance(599); center.refresh()
        #expect(center.current?.kind == .awaitingUserReview)
        clock.advance(2); center.refresh()
        #expect(center.current == nil)
    }

    @Test("설정: 저장·다시 읽기, 범위 밖 밝기 보정, 작업별 색·효과, 끄면 Glow 없음, 동작 줄이기 → 전체 점등")
    func settingsPersist() {
        let d = Defaults(); defer { d.cleanup() }
        let center = NotchActivityCenter(defaults: d.store)
        center.settings.intensity = 4.0
        #expect(center.settings.intensity == 1.0)
        center.settings.speed = .fast
        center.settings.overrides[.fileSending] = NotchGlowProfile(color: .pink, mode: .pulse)
        let reloaded = NotchActivityCenter(defaults: d.store)
        #expect(reloaded.settings.intensity == 1.0 && reloaded.settings.speed == .fast)
        #expect(reloaded.settings.profile(for: .fileSending) == NotchGlowProfile(color: .pink, mode: .pulse))
        #expect(reloaded.settings.profile(for: .fileReceiving) == NotchGlowProfile(color: .cyan, mode: .orbit))
        #expect(reloaded.settings.effectiveMode(for: .fileReceiving, systemReduceMotion: true) == .steady)
        reloaded.settings.reduceMotion = true
        #expect(reloaded.settings.effectiveMode(for: .fileReceiving, systemReduceMotion: false) == .steady)
        reloaded.begin(.archiving)
        #expect(reloaded.glow?.profile == NotchGlowProfile(color: .mint, mode: .orbit))
        reloaded.settings.enabled = false
        #expect(reloaded.glow == nil)
        #expect(NotchActivityCenter(defaults: d.store).settings.enabled == false)
    }

    @Test("전송: 진행 중인 보내기는 실제 바이트 진행률, 끝나면 완료 · 받기 실패는 실패")
    func transfersMapToActivity() {
        let d = Defaults(); defer { d.cleanup() }
        let center = NotchActivityCenter(defaults: d.store)
        var out = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "fp", peerAlias: "Galaxy",
                                       files: [BridgeTransferFile(fileName: "a.jpg", size: 1000, mimeType: "image/jpeg")])
        var inc = BridgeTransferRecord(direction: .incoming, peerFingerprint: "fp", peerAlias: "Galaxy",
                                       files: [BridgeTransferFile(fileName: "b.jpg", size: 0, mimeType: "image/jpeg")])
        let started = [out.transition(to: .queued), out.transition(to: .transferring), inc.transition(to: .queued), inc.transition(to: .transferring)]
        #expect(started.allSatisfy { $0 })
        out.bytesTransferred = 420
        center.applyTransfers([out, inc])
        #expect(center.current?.kind == .fileSending || center.current?.kind == .fileReceiving)
        #expect(center.entries.first { $0.kind == .fileSending }?.progressText == "42%")
        #expect(center.entries.first { $0.kind == .fileReceiving }?.progress == nil)   // 전체 크기를 모르면 % 없음
        let finished = [out.transition(to: .verifying), out.transition(to: .completed), inc.transition(to: .failed)]
        #expect(finished.allSatisfy { $0 })
        center.applyTransfers([out, inc])
        #expect(center.entries.contains { $0.kind == .completed })
        #expect(center.current?.kind == .failed)
        #expect(!center.entries.contains { $0.kind == .fileSending || $0.kind == .fileReceiving })
    }
}

// MARK: - 컨트롤러 연결

private struct B4Harness {
    let root: URL
    let defaults: Defaults
    let tray: FileTrayStore
    let bridge: NotchBridgeController
    let archive: SmartArchiveController
    let center: NotchActivityCenter
    var archiveRoot: URL { root.appendingPathComponent("Archive", isDirectory: true) }

    @MainActor
    init() {
        root = URL(fileURLWithPath: ArchivePaths.directory(FileManager.default.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("b4-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("tray"), withIntermediateDirectories: true)
        defaults = Defaults()
        tray = FileTrayStore(saveFolder: root.appendingPathComponent("tray"), defaults: defaults.store)
        bridge = NotchBridgeController(defaults: defaults.store, destinationRoot: root.appendingPathComponent("tray"))
        archive = SmartArchiveController(databaseURL: nil)
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Archive"), withIntermediateDirectories: true)
        archive.archiveRoot = root.appendingPathComponent("Archive", isDirectory: true)
        tray.trash = { _ in throw CocoaError(.featureUnsupported) }
        center = NotchActivityCenter(defaults: defaults.store)
        archive.activity = center
    }

    func receive(_ name: String, contents: String, day: String = "2026-11-04") {
        let url = root.appendingPathComponent("tray/\(day)/\(name)")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(contents.utf8).write(to: url)
    }

    func cleanup() {
        defaults.cleanup()
        try? FileManager.default.removeItem(at: root)
    }

    /// 받은 파일을 모음으로 만들어 보관하고 Auto-Review가 끝날 때까지.
    @MainActor
    func archived(_ name: String, files: [(String, String)]) async throws -> ArchiveCollection {
        for (n, c) in files { receive(n, contents: c) }
        tray.scan()
        archive.attach(tray: tray, bridge: bridge, legacyHistoryURL: nil)
        #expect(await waitUntil { archive.recordsByPath.count == files.count })
        let store = try #require(archive.store)
        #expect(await waitUntil { (try? store.files(where: "sha256 IS NOT NULL").count) == files.count })
        guard case .success(let c) = archive.createCollection(name: name, fileIDs: archive.recordsByPath.values.map(\.id)) else { throw CancellationError() }
        var plan: ArchiveCollectionPlan?
        archive.planCollection(c, members: try store.members(of: c.id), options: .init()) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        archive.archiveCollection(c, plan: try #require(plan))
        #expect(await waitUntil(20) { archive.reviews[c.id]?.state == .suggestionsReady && !archive.isWorking })
        return c
    }
}

@MainActor
@Suite("Activity — 컨트롤러 작업 이벤트 · 유사 사진 검토 흐름 (v0.1.2 Build 4)", .serialized)
struct NotchActivityControllerTests {
    @Test("보관 → Auto-Review(완전 동일 격리) → 복원: 보관 중·분석 중·완료·복원 중이 실제 작업 순서대로 나타난다")
    func archiveFlowEmitsActivities() async throws {
        let h = B4Harness(); defer { h.cleanup() }
        var seen: [NotchActivityKind] = []
        let sink = h.center.$entries.sink { entries in
            for k in entries.map(\.kind) where seen.last != k && !seen.contains(k) { seen.append(k) }
        }
        defer { sink.cancel() }
        let c = try await h.archived("가을 산책", files: [("IMG_1.jpg", "same"), ("IMG_1 2.jpg", "same"), ("IMG_2.jpg", "other")])
        #expect(seen.contains(.archiving))
        #expect(seen.contains(.autoReviewAnalyzing))
        // 분석 기록에는 현재 묶음 방식 버전(2 — 완전 연결)이 남는다(예전 버전 모음에만 "다시 분석" 안내)
        #expect(h.archive.reviews[c.id]?.algorithmVersion == ArchiveAutoReviewRunner.algorithmVersion)
        #expect(seen.contains(.completed))
        #expect(seen.firstIndex(of: .archiving)! < seen.firstIndex(of: .autoReviewAnalyzing)!)
        #expect(await waitUntil { !h.center.entries.contains { $0.kind == .archiving || $0.kind == .autoReviewAnalyzing } })   // 끝난 작업은 남지 않음
        let store = try #require(h.archive.store)
        let entry = try #require(try store.quarantineEntries(collectionID: c.id).first)
        var restored = 0
        h.archive.restoreQuarantined([entry.fileID]) { n, _ in restored = n }
        #expect(await waitUntil { restored == 1 })
        #expect(seen.contains(.restoring))
        #expect(await waitUntil { !h.center.entries.contains { $0.kind == .restoring } })
    }

    @Test("유사 사진 검토: 확정은 파일을 옮기지 않고, 승인한 일괄 적용만 격리(격리 중 표시) · 검토 화면을 열면 검토 대기 해제")
    func similarReviewFlow() async throws {
        let h = B4Harness(); defer { h.cleanup() }
        let c = try await h.archived("주말 여행", files: [("A.jpg", "a"), ("B.jpg", "b"), ("C.jpg", "c")])
        let store = try #require(h.archive.store)
        let files = try store.members(of: c.id).sorted { $0.fileName < $1.fileName }
        let ids = files.map(\.id)
        try store.saveSimilarGroups([ArchiveSimilarGroup(key: ArchiveSimilarity.key(ids), kind: .similarScene, fileIDs: ids.sorted(),
                                                         recommendedKeeperID: ids[0], reasons: ["해상도 비슷함"])], collectionID: c.id)
        h.center.begin(.awaitingUserReview, id: SmartArchiveController.awaitingActivityID(c.id))
        h.archive.acknowledgeReview(c.id)
        #expect(!h.center.entries.contains { $0.kind == .awaitingUserReview })

        var groups: [ArchiveReviewGroup] = []
        h.archive.loadSimilarReview(c.id) { g, _ in groups = g }
        #expect(await waitUntil { groups.count == 1 })
        var group = groups[0]
        var failure: String?
        var done = false
        // 두 번째 사진을 격리 대상으로, 세 번째는 미결정 → 확정 시 보존
        h.archive.updateReview(c.id, group: group, action: .select(ids[1], .quarantine)) { g, e in group = g ?? group; failure = e; done = true }
        #expect(await waitUntil { done }); done = false
        #expect(failure == nil && group.plannedCount == 1)
        // 추천본도 격리 대상으로 바꿀 수 있다(세 번째가 미결정 = 보존 후보로 남아 있음)
        h.archive.updateReview(c.id, group: group, action: .select(ids[0], .quarantine)) { g, e in group = g ?? group; failure = e; done = true }
        #expect(await waitUntil { done }); done = false
        #expect(failure == nil && group.plannedCount == 2)
        // 마지막 보존 후보는 격리 대상으로 바꿀 수 없다 — 오류 문자열로 돌아오고 선택은 그대로
        h.archive.updateReview(c.id, group: group, action: .select(ids[2], .quarantine)) { g, e in group = g ?? group; failure = e; done = true }
        #expect(await waitUntil { done }); done = false
        #expect(failure != nil && group.plannedCount == 2)
        h.archive.updateReview(c.id, group: group, action: .select(ids[0], .keep)) { g, e in group = g ?? group; failure = e; done = true }
        #expect(await waitUntil { done }); done = false
        h.archive.updateReview(c.id, group: group, action: .confirm) { g, e in group = g ?? group; failure = e; done = true }
        #expect(await waitUntil { done }); done = false
        #expect(failure == nil && group.status == .reviewed && group.keepCount == 2 && group.plannedCount == 1)
        // 확정만으로는 파일이 그대로
        #expect(FileManager.default.fileExists(atPath: try #require(try store.file(id: ids[1])?.currentPath)))
        #expect(try store.quarantineEntries(collectionID: c.id).allSatisfy { $0.fileID != ids[1] })

        var plan: ArchiveSimilarApplyPlan?
        h.archive.similarApplyPlan(c.id) { plan = $0 }
        #expect(await waitUntil { plan != nil })
        #expect(plan?.fileCount == 1)
        var seen: Set<NotchActivityKind> = []
        let sink = h.center.$entries.sink { seen.formUnion($0.map(\.kind)) }
        defer { sink.cancel() }
        var result: ArchiveQuarantineRunResult?
        h.archive.applySimilarQuarantine(c.id, plan: try #require(plan)) { result = $0 }
        #expect(await waitUntil { result != nil })
        #expect(result?.quarantined == [ids[1]])
        #expect(seen.contains(.duplicateQuarantining) && seen.contains(.completed))
        let moved = try #require(try store.quarantineEntries(collectionID: c.id).first { $0.fileID == ids[1] })
        #expect(moved.reason == "similar" && FileManager.default.fileExists(atPath: moved.quarantinePath))
        #expect(FileManager.default.fileExists(atPath: try #require(try store.file(id: ids[0])?.currentPath)))
        #expect(FileManager.default.fileExists(atPath: try #require(try store.file(id: ids[2])?.currentPath)))
        // 복원하면 검토에서 보존으로
        var restored = 0
        h.archive.restoreQuarantined([ids[1]]) { n, _ in restored = n }
        #expect(await waitUntil { restored == 1 })
        let after = try #require(try store.similarReview(collectionID: c.id).first)
        #expect(after.files.first { $0.fileID == ids[1] }?.selection == .keep)
    }
}

@Suite("연속 검토 — 이어서 볼 위치 (v0.1.2 Build 4)")
struct ReviewResumeTests {
    private func group(_ key: String, _ status: ArchiveGroupReviewStatus, _ ordinal: Int) -> ArchiveReviewGroup {
        ArchiveReviewGroup(key: key, ordinal: ordinal, kind: .similarScene, recommendedID: nil, reasons: [], files: [], status: status)
    }

    @Test("마지막으로 검토한 그룹 다음의 미검토로, 기준이 없거나 사라졌으면 처음 미검토로, 모두 끝났으면 없음")
    func resumeTarget() {
        let gs = [group("a", .reviewed, 0), group("b", .unreviewed, 1), group("c", .reviewed, 2), group("d", .skipped, 3), group("e", .unreviewed, 4)]
        #expect(AutoReviewSheet.resumeTarget(gs, anchor: "c") == "e")
        #expect(AutoReviewSheet.resumeTarget(gs, anchor: "a") == "b")
        #expect(AutoReviewSheet.resumeTarget(gs, anchor: "e") == "e")
        #expect(AutoReviewSheet.resumeTarget(gs, anchor: nil) == "b")
        #expect(AutoReviewSheet.resumeTarget(gs, anchor: "gone") == "b")
        #expect(AutoReviewSheet.resumeTarget([group("a", .reviewed, 0)], anchor: "a") == nil)
    }
}

@Suite("연속 검토 — 자동 진행 스크롤 판단 (v0.1.2 Build 4)")
struct ReviewAdvanceScrollTests {
    @Test("다음 카드가 전부 보이면 그대로 · 아래만 잘리면 아래 맞춤(최소 이동) · 위가 잘리거나 화면보다 크거나 모르면 머리 맞춤")
    func decisions() {
        let vp: CGFloat = 500
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: 40, width: 700, height: 330), viewport: vp) == nil)
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: 260, width: 700, height: 330), viewport: vp) == .alignBottom)
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: -120, width: 700, height: 330), viewport: vp) == .alignTop)
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: 30, width: 700, height: 640), viewport: vp) == .alignTop)
        #expect(AutoReviewSheet.advanceScroll(frame: nil, viewport: vp) == .alignTop)
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: 900, width: 700, height: 330), viewport: vp) == .alignBottom)
        #expect(AutoReviewSheet.advanceScroll(frame: CGRect(x: 0, y: -1, width: 700, height: 330), viewport: vp) == nil)   // 반올림 오차 허용
    }
}

// v0.1.3 B13 실기 수리 2차 — 기기 연결·해제 섬광: 실제 기기 상태(스냅샷·원격)를 따라 한 번 번쩍이고, 설정으로 끈다.
@MainActor
@Suite("노치 섬광 — Activity Center 연결", .serialized)
struct NotchConnectionFlashAppTests {
    private func snapshot(_ devices: [BridgeDevice]) -> BridgeSnapshot {
        BridgeSnapshot(status: .running(port: 53317, discovery: false), localAlias: "Mac", localFingerprint: "MAC", devices: devices)
    }

    private func pc(_ link: BridgeDeviceLink?) -> BridgeDevice {
        var d = BridgeDevice(fingerprint: "PCPC", alias: "Windows PC", address: "", port: 0, lastSeen: nil, isTrusted: true, platform: "windows")
        d.link = link
        return d
    }

    @Test("꽂음 → '감지', PC 응답 → 연결 섬광, 뽑음 → 1초 뒤 해제 섬광 · 끄면 띄우지 않는다 · 해제한 기기·서비스 중지는 조용하다")
    func flashFollowsRealPresence() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        let name: (BridgeDevice) -> String = { $0.alias }
        #expect(center.flash == nil)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        #expect(center.flash?.event.kind == .detected && center.flash?.event.caption == "케이블 감지 · 확인 중")
        clock.advance(18)
        center.applyPresence(snapshot: snapshot([pc(.cable)]), peers: [:], displayName: name)
        #expect(center.flash?.event.caption == "Windows PC · 케이블 연결됨")
        clock.advance(30)
        center.applyPresence(snapshot: snapshot([pc(nil)]), peers: [:], displayName: name)
        #expect(center.flash == nil, "연결 섬광은 2.4초 뒤 사라졌고, 해제는 1초 그대로인지 본 뒤에 알린다")
        clock.advance(1.2)
        center.checkDue()
        #expect(center.flash?.event.caption == "Windows PC · 케이블 연결 해제")

        // 설정으로 끄면 띄우지 않는다(판정은 계속 — 다시 켜도 지난 일로 번쩍이지 않는다).
        center.settings.connectionFlash = false
        clock.advance(10)
        center.applyPresence(snapshot: snapshot([pc(.cable)]), peers: [:], displayName: name)
        #expect(center.flash == nil, "꺼 두면 연결돼도 띄우지 않는다")
        center.settings.connectionFlash = true

        // 서비스가 멈추면 기준만 다시 잡는다(멈춘 순간 모든 기기가 사라진 것을 해제로 보지 않는다).
        clock.advance(10)
        center.applyPresence(snapshot: BridgeSnapshot(), peers: [:], displayName: name)
        clock.advance(2)
        center.checkDue()
        #expect(center.flash == nil)

        // 신뢰를 해제한 기기는 섬광 대상이 아니다.
        var revoked = pc(.cable)
        revoked.isRevoked = true
        clock.advance(20)
        center.applyPresence(snapshot: snapshot([revoked]), peers: [:], displayName: name)
        #expect(center.flash == nil)
    }

    @Test("4차 수리: '확인 중'은 연결 섬광이 뜨는 순간까지 이어지고(그때 바뀜), 응답 전에 뽑으면 바로 거두고, 60초를 넘기지 않는다")
    func checkingLastsUntilTheConnectFlashReplacesIt() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        let name: (BridgeDevice) -> String = { $0.alias }
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        let checking = center.flash?.id
        #expect(center.flash?.event.kind == .detected)
        clock.advance(18)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        #expect(center.flash?.id == checking, "예전의 1.4초가 아니라 응답이 올 때까지 이어진다")
        center.applyPresence(snapshot: snapshot([pc(.cable)]), peers: [:], displayName: name)
        #expect(center.flash?.event.caption == "Windows PC · 케이블 연결됨", "연결되는 순간 바뀐다")

        // 응답 전에 케이블을 뽑음 — 바로 거둔다.
        clock.advance(60)
        center.applyPresence(snapshot: snapshot([pc(nil)]), peers: [:], displayName: name)
        clock.advance(2)
        center.checkDue()
        clock.advance(10)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        #expect(center.flash?.event.kind == .detected)
        clock.advance(3)
        center.applyPresence(snapshot: snapshot([pc(nil)]), peers: [:], displayName: name)
        #expect(center.flash == nil)

        // 60초를 넘기면 거둔다(기기 행에는 "확인 중"이 남는다).
        clock.advance(10)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        #expect(center.flash?.event.kind == .detected)
        clock.advance(61)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        #expect(center.flash == nil)
    }

    @Test("4차 수리: 케이블이 꽂힌 채 PC가 조용해지면 '응답 없음' — '케이블 연결 해제'라고 하지 않는다")
    func aQuietPCShowsNoResponseNotUnplugged() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        let name: (BridgeDevice) -> String = { $0.alias }
        center.applyPresence(snapshot: snapshot([pc(.cable)]), peers: [:], displayName: name)
        clock.advance(40)
        center.applyPresence(snapshot: snapshot([pc(.checking)]), peers: [:], displayName: name)
        clock.advance(1.2)
        center.checkDue()
        #expect(center.flash?.event.kind != .disconnected)
        clock.advance(4)
        center.checkDue()
        #expect(center.flash?.event.caption == "Windows PC · 응답 없음(케이블은 꽂혀 있음)")
    }

    @Test("원격 도우미가 다시 켜져 원격 목록이 한꺼번에 비면 해제로 보지 않는다")
    func helperRestartIsNotADisconnect() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        let mac = BridgeDevice(fingerprint: "MB", alias: "MacBook", address: "", port: 0, lastSeen: nil, isTrusted: true)
        let online = ["MB": BridgeRemotePeerStatus(fingerprint: "MB", online: true, link: .connected, route: "direct", tunnelPort: 1, detail: nil)]
        center.applyPresence(snapshot: snapshot([mac]), peers: online, displayName: { $0.alias })
        #expect(center.flash?.event.caption == "MacBook · 원격 연결됨")
        clock.advance(30)
        center.applyPresence(snapshot: snapshot([mac]), peers: [:], displayName: { $0.alias })
        clock.advance(6)
        center.checkDue()
        #expect(center.flash == nil, "목록이 한꺼번에 빈 것은 도우미 재시작으로 본다 — 해제 섬광 없음(연결 섬광은 이미 사라짐)")
    }
}

// v0.1.3 B13 — 텍스트 받음·보냄도 파일처럼 노치 테두리 빛으로 알린다.
@MainActor
@Suite("Activity Center — 텍스트 받음·보냄", .serialized)
struct NotchTextGlowAppTests {
    private func record(_ id: String, _ direction: BridgeMessageDirection, _ state: BridgeMessageState) -> BridgeMessageRecord {
        BridgeMessageRecord(id: id, direction: direction, peerFingerprint: "AA", peerAlias: "Windows PC", title: nil, body: "x",
                            bytes: 1, sha256: "", createdAt: 1, sentAt: nil, ackedAt: nil, route: nil, state: state)
    }

    @Test("앱을 켤 때의 기록은 기준만, 새로 받은 글은 '텍스트 받음', 상대가 저장하면 '텍스트 보냄' — 8초 뒤 사라짐")
    func textEventsLightTheNotch() {
        let d = Defaults(); defer { d.cleanup() }
        let clock = TestClock()
        let center = NotchActivityCenter(defaults: d.store, clock: { clock.now })
        center.applyMessages([record("old", .incoming, .received)])
        #expect(center.glow == nil, "기존 기록으로는 빛나지 않는다")
        center.applyMessages([record("old", .incoming, .received), record("new", .incoming, .received)])
        #expect(center.glow?.entry.kind == .textReceived && center.glow?.profile.color == .violet)
        clock.advance(7.9)
        center.refresh()
        #expect(center.glow?.entry.kind == .textReceived, "8초 동안 남는다(이전 3초)")
        clock.advance(0.2)
        center.refresh()
        #expect(center.glow == nil)
        center.applyMessages([record("old", .incoming, .received), record("new", .incoming, .received), record("out", .outgoing, .sending)])
        center.applyMessages([record("old", .incoming, .received), record("new", .incoming, .received), record("out", .outgoing, .receivedAndPersisted)])
        #expect(center.glow?.entry.kind == .textSent && center.glow?.entry.detail == "Windows PC · 상대가 받음")
        center.settings.enabled = false
        #expect(center.glow == nil, "작업 Glow를 끄면 텍스트 빛도 끈다")
    }
}
