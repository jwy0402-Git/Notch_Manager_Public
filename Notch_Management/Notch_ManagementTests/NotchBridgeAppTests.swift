import Foundation
import Testing
@testable import Notch_Management

private func makeBridgeDefaults() -> (UserDefaults, String) {
    let suite = "notchbridge-app-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
}

@Suite("NotchBridge × File Tray — 기존 동작 보존")
struct NotchBridgeFileTrayTests {

    @Test("트레이 항목 ID는 경로 기반이라 다시 스캔해도 같다 — 수신 파일이 들어와도 선택이 유지된다")
    func trayItemIDIsStableAcrossScans() {
        let url = URL(fileURLWithPath: "/tmp/tray/2026-10-31/photo.jpg")
        let first = FileTrayItem(url: url, name: "photo.jpg", fileSize: 1, addedAt: Date(), isDir: false)
        let rescanned = FileTrayItem(url: url, name: "photo.jpg", fileSize: 1, addedAt: Date(), isDir: false)
        let other = FileTrayItem(url: url.deletingLastPathComponent().appendingPathComponent("other.jpg"),
                                 name: "other.jpg", fileSize: 1, addedAt: Date(), isDir: false)
        #expect(first.id == rescanned.id)
        #expect(first.id != other.id)
        #expect(first.origin == nil)
    }

    @Test("수신 표시는 파일 확장 속성에서 읽는다 — 일반 파일은 nil")
    func originComesFromExtendedAttribute() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tray-origin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let staging = BridgeStaging(stagingDirectory: directory.appendingPathComponent("staging"))
        let writer = try staging.makeWriter(sessionID: "s", fileID: "f", size: 2, sha256: nil)
        try writer.append(Data("ok".utf8))
        _ = try writer.verify()
        let received = try staging.finalize(writer, fileName: "a.txt", into: directory, sourceAlias: "Galaxy S25 Ultra")
        let local = directory.appendingPathComponent("local.txt")
        try Data("x".utf8).write(to: local)
        #expect(BridgeStaging.origin(of: received) == "Galaxy S25 Ultra")
        #expect(BridgeStaging.origin(of: local) == nil)
    }

    @MainActor
    @Test("브리지는 기본 꺼짐이고, 켜도 테스트 런타임에서는 포트를 열지 않는다")
    func bridgeIsOffByDefaultAndNeverStartsInTests() {
        let (defaults, suite) = makeBridgeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = NotchBridgeController(defaults: defaults, destinationRoot: FileManager.default.temporaryDirectory)
        #expect(!bridge.isEnabled)

        bridge.setEnabled(true)
        #expect(defaults.bool(forKey: NotchBridgeController.enabledKey))
        #expect(!bridge.isStarting)
        #expect(bridge.snapshot.status == .stopped)

        bridge.setEnabled(false)
        #expect(!defaults.bool(forKey: NotchBridgeController.enabledKey))
    }

    @MainActor
    @Test("엔진이 없을 때 보내기·수락은 아무것도 하지 않는다 — File Tray는 그대로")
    func actionsAreSafeWithoutEngine() {
        let (defaults, suite) = makeBridgeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let bridge = NotchBridgeController(defaults: defaults, destinationRoot: FileManager.default.temporaryDirectory)
        let device = BridgeDevice(fingerprint: String(repeating: "A", count: 64), alias: "Galaxy", address: "10.0.0.2",
                                  port: 53317, lastSeen: Date(), isTrusted: true)
        bridge.send([URL(fileURLWithPath: "/tmp/a.txt")], to: device)
        bridge.resolveIncoming(.acceptOnce)
        bridge.refresh()
        #expect(bridge.snapshot.transfers.isEmpty)
        #expect(bridge.trustedDevices.isEmpty)
    }

    @MainActor
    @Test("QA 상대 주소 환경 변수는 QA Bundle ID에서만 따른다")
    func qaPeersOnlyForQABundle() {
        let env = ["NOTCHBRIDGE_QA_PEERS": "127.0.0.1:53400,bad,10.0.2.2:53317"]
        #expect(NotchBridgeController.qaPeers(environment: env, bundleIdentifier: "NTS.Notch-Management").isEmpty)
        let peers = NotchBridgeController.qaPeers(environment: env, bundleIdentifier: "NTS.Notch-Management.qa")
        #expect(peers.map(\.0) == ["127.0.0.1", "10.0.2.2"])
        #expect(peers.map(\.1) == [53400, 53317])
    }

    @Test("보내기 대상 순서: 신뢰 기기만, 온라인 먼저, 그다음 최근에 본 순서")
    func sendTargetsPreferOnlineThenRecent() {
        let now = Date()
        func device(_ id: Character, seen: TimeInterval?, trusted: Bool = true) -> BridgeDevice {
            BridgeDevice(fingerprint: String(repeating: id, count: 64), alias: "Galaxy", address: "10.0.0.2", port: 53317,
                         lastSeen: seen.map { now.addingTimeInterval(-$0) }, isTrusted: trusted)
        }
        let stale = device("A", seen: 3_600)
        let recentOffline = device("B", seen: 600)
        let online = device("C", seen: 10)
        let never = device("D", seen: nil)
        let untrusted = device("E", seen: 1, trusted: false)
        let ordered = NotchBridgeController.orderedForSending([stale, never, untrusted, recentOffline, online], now: now)
        #expect(ordered.map { String($0.fingerprint.prefix(1)) } == ["C", "B", "A", "D"])
    }

    @MainActor
    @Test("패널 컨트롤러 생성은 브리지를 시작하지 않는다")
    func notchControllerDoesNotStartBridge() {
        let controller = NotchWindowController()
        #expect(controller.notchBridge.snapshot.status == .stopped)
        #expect(!controller.notchBridge.isStarting)
    }
}
