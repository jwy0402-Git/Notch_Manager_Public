import AppKit
import Foundation
import Testing
@testable import Notch_Management

// v0.1.2_B2 — 기기 별칭·보내기 대상 이름, 키체인 서비스 분리·시작 실패 문구, 수신함 유입 시각(앱 연결).
// 격리된 UserDefaults·임시 폴더·메모리 DB만 쓴다(사용자 설정·키체인·트레이를 건드리지 않음).

@MainActor
private struct B2Harness {
    let suite = "b2-tests-\(UUID().uuidString)"
    let defaults: UserDefaults
    let root: URL

    init() {
        defaults = UserDefaults(suiteName: suite)!
        root = FileManager.default.temporaryDirectory.appendingPathComponent("b2-tray-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func bridge() -> NotchBridgeController { NotchBridgeController(defaults: defaults, destinationRoot: root) }

    func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

private func galaxy(_ alias: String = "Solid Pineapple", fp: String = "B097C5DF5E5AFC1D", address: String = "192.168.0.10",
                    trusted: Bool = true) -> BridgeDevice {
    BridgeDevice(fingerprint: fp, alias: alias, deviceModel: "Samsung", deviceType: .mobile, address: address, port: 53317,
                 lastSeen: Date(), isTrusted: trusted)
}

@MainActor
@Suite("기기 별칭 (v0.1.2_B2)", .serialized)
struct DeviceAliasTests {
    @Test("기본은 기기가 알린 이름, 별칭을 정하면 별칭 — 원래 이름은 남는다")
    func aliasOverridesDisplayName() {
        let h = B2Harness(); defer { h.cleanup() }
        let bridge = h.bridge()
        let device = galaxy()
        #expect(bridge.displayName(for: device) == "Solid Pineapple")
        bridge.setAlias("S25 Ultra", for: device)
        #expect(bridge.displayName(for: device) == "S25 Ultra")
        #expect(device.alias == "Solid Pineapple")
        #expect(BridgeDeviceRow.detailLine(device: device, hasAlias: true) == "원래 이름 Solid Pineapple · Samsung")
        // 지문은 상태 줄에 따로 — 긴 원래 이름·모델 때문에 잘리지 않는다(B2 GUI에서 "지…781"로 잘렸던 결함)
        #expect(BridgeDeviceRow.stateLine(device: device).hasPrefix("지문 \(BridgeFingerprint.shortCode(device.fingerprint)) · 온라인 · 신뢰함"))
        #expect(BridgeDeviceRow.detailLine(device: BridgeDevice(fingerprint: "AB", alias: "x", deviceModel: nil, deviceType: nil,
                                                                address: "", port: 1, lastSeen: nil, isTrusted: true), hasAlias: false) == nil)
    }

    @Test("앱을 다시 켜도(같은 설정) 유지되고, IP·포트가 바뀌어도 지문이 같으면 유지된다")
    func aliasSurvivesRestartAndAddressChange() {
        let h = B2Harness(); defer { h.cleanup() }
        h.bridge().setAlias("S25 Ultra", for: galaxy())
        let restarted = h.bridge()
        #expect(restarted.displayName(for: galaxy(address: "10.20.30.40")) == "S25 Ultra")
        #expect(restarted.displayName(fingerprint: "b097c5df5e5afc1d", original: "x") == "S25 Ultra")   // 지문 대소문자 무관
    }

    @Test("지문이 다른 기기(인증서 변경)는 같은 이름이어도 별칭을 이어받지 않는다")
    func aliasDoesNotFollowNewCertificate() {
        let h = B2Harness(); defer { h.cleanup() }
        let bridge = h.bridge()
        bridge.setAlias("S25 Ultra", for: galaxy())
        #expect(bridge.displayName(for: galaxy(fp: "FFFF0000FFFF0000")) == "Solid Pineapple")
    }

    @Test("신뢰하지 않은 기기에는 별칭을 붙이지 않고, 신뢰 해제하면 별칭도 지운다")
    func aliasRequiresTrust() {
        let h = B2Harness(); defer { h.cleanup() }
        let bridge = h.bridge()
        bridge.setAlias("Stranger", for: galaxy(trusted: false))
        #expect(bridge.alias(for: galaxy()) == nil)
        bridge.setAlias("S25 Ultra", for: galaxy())
        bridge.untrust(galaxy())
        #expect(bridge.alias(for: galaxy()) == nil)
        #expect(h.bridge().alias(for: galaxy()) == nil)
    }

    @Test("초기화·빈 값은 원래 이름으로, 공백·제어 문자는 빼고 32자로 자른다")
    func normalizationAndReset() {
        let h = B2Harness(); defer { h.cleanup() }
        let bridge = h.bridge()
        bridge.setAlias("  S25\nUltra  ", for: galaxy())
        #expect(bridge.alias(for: galaxy()) == "S25Ultra")
        bridge.setAlias("   ", for: galaxy())
        #expect(bridge.alias(for: galaxy()) == nil)
        bridge.setAlias(String(repeating: "가", count: 40), for: galaxy())
        #expect(bridge.alias(for: galaxy())?.count == NotchBridgeController.maxAliasLength)
        bridge.setAlias(nil, for: galaxy())
        #expect(bridge.displayName(for: galaxy()) == "Solid Pineapple")
    }

    @Test("보내기 버튼 이름 — 별칭 반영, 별칭이 같은 두 기기는 지문으로 구분, 긴 이름은 줄이고 도움말에 전체·원래 이름")
    func sendButtonNaming() {
        let h = B2Harness(); defer { h.cleanup() }
        let bridge = h.bridge()
        let phone = galaxy(), tablet = galaxy("Quiet Mango", fp: "AAAA1111BBBB2222")
        bridge.setAlias("S25 Ultra", for: phone)
        let state = BridgeSendState.resolve(running: true, trusted: [phone, tablet], selectionCount: 2)
        let names = [phone, tablet].map { BridgeSendState.name(of: $0, among: [phone, tablet], displayName: bridge.displayName(for:)) }
        #expect(Set(names) == ["S25 Ultra", "Quiet Mango"])
        // 표시 이름은 지문에서 나온다 — 버튼이 "S25 Ultra"로 보이는 대상은 그 지문의 기기다(전송은 그 지문으로 TLS 고정).
        let target = [state.primary!] + state.others
        #expect(target.first { bridge.displayName(for: $0) == "S25 Ultra" }?.fingerprint == phone.fingerprint)

        bridge.setAlias("S25 Ultra", for: tablet)
        #expect(BridgeSendState.name(of: tablet, among: [phone, tablet], displayName: bridge.displayName(for:)) == "S25 Ultra (AAAA)")

        let long = "우리 가족 공용 갤럭시 S25 Ultra 512GB"
        #expect(BridgeSendState.shortName(long).count == BridgeSendState.buttonNameLimit)
        #expect(BridgeSendState.shortName(long).hasSuffix("…"))
        #expect(BridgeSendState.shortName("S25 Ultra") == "S25 Ultra")
        #expect(BridgeSendState.helpText(name: "S25 Ultra", original: "Solid Pineapple", selectionCount: 3)
                == "S25 Ultra (원래 이름: Solid Pineapple)로 3개 보내기")
    }
}

@MainActor
@Suite("전송 줄·트레이 행 이름 (v0.1.2_B2 GUI 결함)")
struct TransferStripLayoutTests {
    private func record(_ state: BridgeTransferState, ago: TimeInterval = 0) -> BridgeTransferRecord {
        var r = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "FP", peerAlias: "Solid Pineapple",
                                     files: [BridgeTransferFile(fileName: "a.jpg", size: 1, sha256: nil, path: "/a.jpg", mimeType: "image/jpeg")],
                                     now: Date().addingTimeInterval(-ago))
        let path: [BridgeTransferState]
        switch state {
        case .completed: path = [.queued, .transferring, .verifying, .completed]
        case .failed: path = [.queued, .transferring, .failed]
        default: path = [.queued, .transferring]
        }
        for next in path { r.transition(to: next, now: Date().addingTimeInterval(-ago)) }
        return r
    }

    @Test("진행 중 → 실패 → 끝난 순서, 끝난 지 30초가 지나면 빠진다 — 화면은 최대 2줄 + 'N건 더'")
    func visibleOrdering() {
        let done = record(.completed), old = record(.completed, ago: 60), failed = record(.failed), active = record(.transferring)
        let visible = BridgeTransferStrip.visibleRecords([done, old, failed, active])
        #expect(visible.map(\.id) == [active.id, failed.id, done.id])
        #expect(BridgeTransferStrip.maxRows == 2)
    }

    @Test("트레이 행의 보낸 기기 — 같은 이름의 신뢰 기기가 하나면 별칭, 둘이면 원래 이름, 신뢰 안 한 기기는 원래 이름")
    func originResolution() {
        let phone = galaxy(), twin = galaxy(fp: "CCCC0000DDDD1111"), stranger = galaxy("Quiet Mango", fp: "EEEE", trusted: false)
        let alias: (BridgeDevice) -> String = { $0.fingerprint == phone.fingerprint ? "S25 Ultra" : $0.alias }
        #expect(NotchBridgeController.resolveOrigin("Solid Pineapple", devices: [phone, stranger], displayName: alias) == "S25 Ultra")
        #expect(NotchBridgeController.resolveOrigin("Solid Pineapple", devices: [phone, twin], displayName: alias) == "Solid Pineapple")
        #expect(NotchBridgeController.resolveOrigin("Quiet Mango", devices: [phone, stranger], displayName: alias) == "Quiet Mango")
    }
}

@MainActor
@Suite("NotchBridge 시작 — 키체인 서비스·QA 보호·실패 문구 (v0.1.2_B2)")
struct BridgeStartSafetyTests {
    @Test("실제 앱 서비스 이름은 그대로, QA 번들은 데이터 폴더마다 다른 서비스")
    func keychainServiceNames() {
        #expect(NotchBridgeController.keychainService(bundleIdentifier: "NTS.Notch-Management", environment: [:])
                == "NTS.Notch-Management.notchbridge")
        #expect(NotchBridgeController.keychainService(bundleIdentifier: "NTS.Notch-Management",
                                                      environment: ["NOTCH_QA_DATA_ROOT": "/tmp/a"]) == "NTS.Notch-Management.notchbridge")
        let a = NotchBridgeController.keychainService(bundleIdentifier: "NTS.Notch-Management.qa", environment: ["NOTCH_QA_DATA_ROOT": "/tmp/a"])
        let b = NotchBridgeController.keychainService(bundleIdentifier: "NTS.Notch-Management.qa", environment: ["NOTCH_QA_DATA_ROOT": "/tmp/b"])
        #expect(a.hasPrefix("NTS.Notch-Management.qa.notchbridge.") && a != b)
        #expect(a == NotchBridgeController.keychainService(bundleIdentifier: "NTS.Notch-Management.qa",
                                                           environment: ["NOTCH_QA_DATA_ROOT": "/tmp/a"]))
    }

    @Test("QA 번들은 NOTCH_QA_DATA_ROOT 없이 시작하지 않는다(실제 앱 인증서 보호), 실제 앱은 막지 않는다")
    func qaWithoutDataRootIsBlocked() {
        #expect(NotchBridgeController.qaStartBlockReason(bundleIdentifier: "NTS.Notch-Management.qa", environment: [:]) != nil)
        #expect(NotchBridgeController.qaStartBlockReason(bundleIdentifier: "NTS.Notch-Management.qa",
                                                         environment: ["NOTCH_QA_DATA_ROOT": "/tmp/a"]) == nil)
        #expect(NotchBridgeController.qaStartBlockReason(bundleIdentifier: "NTS.Notch-Management", environment: [:]) == nil)
    }

    @Test("키체인 오류는 포트 충돌로 보이지 않는다")
    func startErrorMessages() {
        let keychain = NotchBridgeController.startErrorMessage(BridgeIdentityError.keychainUnreadable(-25293))
        #expect(keychain.contains("키체인") && keychain.contains("-25293"))
        #expect(!keychain.contains(BridgeErrorCode.portConflict.message))
        #expect(NotchBridgeController.startErrorMessage(BridgeError(.portConflict)).contains(BridgeErrorCode.portConflict.message))
        #expect(!NotchBridgeController.startErrorMessage(CocoaError(.fileWriteUnknown)).contains(BridgeErrorCode.portConflict.message))
    }
}

@MainActor
@Suite("수신함 유입 시각 — 앱 연결 (v0.1.2_B2)", .serialized)
struct InboxEntryAppTests {
    @Test("Finder에서 옮긴 오래된 파일 — 트레이 항목은 폴더에 들어온 시각을 갖고, 기록은 그 시각으로 보관 기간을 센다")
    func movedOldFileIsNotLongTerm() async throws {
        let h = B2Harness(); defer { h.cleanup() }
        let outside = h.root.deletingLastPathComponent().appendingPathComponent("b2-outside-\(UUID().uuidString).jpg")
        try Data("old photo".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let old = Date(timeIntervalSince1970: 1_577_926_800)   // 2020-01-02
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: outside.path)
        let destination = h.root.appendingPathComponent("2026-11-02", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let moved = destination.appendingPathComponent("old.jpg")
        try FileManager.default.moveItem(at: outside, to: moved)

        let tray = FileTrayStore(saveFolder: h.root, defaults: h.defaults)
        tray.scan()
        let item = try #require(tray.items.first)
        #expect(item.addedAt < Date(timeIntervalSince1970: 1_600_000_000))   // 생성일은 2020 그대로
        let added = try #require(item.addedToDirectoryAt)
        #expect(abs(added.timeIntervalSinceNow) < 120)

        let archive = SmartArchiveController()
        archive.attach(tray: tray, bridge: h.bridge(), legacyHistoryURL: nil)
        let store = try #require(archive.store)
        var record: ArchiveFileRecord?
        for _ in 0..<100 where record == nil {
            record = try store.file(atPath: ArchivePaths.canonical(moved))
            if record == nil { try await Task.sleep(nanoseconds: 30_000_000) }
        }
        let registered = try #require(record)
        #expect(registered.inboxEnteredSource == .directoryAdded)
        #expect(abs(registered.inboxEnteredAt!.timeIntervalSince(added)) < 1)
        #expect(try store.retentionSummary().tier == .normal)
    }
}
