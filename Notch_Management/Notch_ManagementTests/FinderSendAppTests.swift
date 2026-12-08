import AppKit
import Foundation
import Testing
@testable import Notch_Management

// Finder에서 보내기(v0.1.3 B10) — 서비스 등록(Info.plist)과 제공자 메서드, NotchBridge가 꺼져 있을 때의 안내.
// 실제 전송·실제 기기는 쓰지 않는다(판단은 Core 시험, 전송 경로는 파일 트레이와 같은 `NotchBridgeController.send`).

@MainActor
private final class RecordingPresenter: FinderSendPresenting {
    var problems: [FinderSendProblem] = []
    var asked: [[FinderSendCandidate]] = []
    func choose(_ candidates: [FinderSendCandidate], summary: String, completion: @escaping (FinderSendCandidate?) -> Void) {
        asked.append(candidates)
        completion(nil)
    }
    func explain(_ problem: FinderSendProblem) { problems.append(problem) }
}

@MainActor
@Suite("Finder에서 보내기 — 서비스 등록·제공자 (v0.1.3 B10)")
struct FinderSendAppTests {
    @Test("Info.plist: 서비스 항목이 파일·폴더를 받고, 제공자가 그 메시지에 응답한다. 버전 키는 빌드 설정 그대로")
    func serviceIsDeclaredAndAnswered() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let services = try #require(info["NSServices"] as? [[String: Any]])
        let service = try #require(services.first { $0["NSMessage"] as? String == "sendViaNotchBridge" })
        #expect((service["NSMenuItem"] as? [String: String])?["default"] == "NotchBridge로 보내기")
        #expect(service["NSSendFileTypes"] as? [String] == ["public.item"])
        #expect((service["NSPortName"] as? String)?.isEmpty == false && (service["NSPortName"] as? String)?.contains("$(") == false)
        // 추가 plist가 생성된 키를 덮지 않았다.
        // 버전 숫자에 묶지 않는다(v0.1.4 B2 — 0.1.3·10 이상으로 못박아 0.1.4부터 어긋났다): 빌드 설정에서 채워진 값인지만 본다.
        let short = info["CFBundleShortVersionString"] as? String ?? ""
        #expect(short.split(separator: ".").count == 3 && short.allSatisfy { $0.isNumber || $0 == "." })
        #expect((info["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0 >= 1)
        #expect(info["NSLocalNetworkUsageDescription"] != nil && info["CFBundleIdentifier"] != nil)
        // 시스템은 "<NSMessage>:userData:error:" 선택자를 부른다.
        let provider = FinderSendService(bridge: { nil })
        #expect(provider.responds(to: NSSelectorFromString("sendViaNotchBridge:userData:error:")))
    }

    @Test("NotchBridge를 쓸 수 없으면 보내지 않고 이유를 알린다(파일은 건드리지 않는다)")
    func explainsWhenBridgeIsUnavailable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b10-finder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("보낼 파일.txt")
        try Data("x".utf8).write(to: file)

        let presenter = RecordingPresenter()
        let missing = FinderSendService(bridge: { nil })
        missing.presenter = presenter
        missing.handle([file])
        #expect(presenter.problems == [.bridgeOff] && presenter.asked.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
