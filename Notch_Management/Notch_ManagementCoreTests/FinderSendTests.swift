import Foundation
import Testing

// Finder에서 보내기(v0.1.3 B10) — 서비스가 넘긴 경로 정리와 "누구에게 보낼지" 판단.

private func device(_ fp: String, _ alias: String) -> BridgeDevice {
    BridgeDevice(fingerprint: fp, alias: alias, deviceModel: nil, deviceType: nil, address: "10.0.0.2", port: 53317, lastSeen: Date(), isTrusted: true)
}

private func candidate(_ fp: String, _ name: String, online: Bool) -> FinderSendCandidate {
    FinderSendCandidate(device: device(fp, name), displayName: name, isOnline: online)
}

@Suite("Finder에서 보내기 — 판단(v0.1.3 B10)")
struct FinderSendTests {
    private let file = URL(fileURLWithPath: "/tmp/사진.jpg")

    @Test("경로 정리: 파일 URL만, 있는 것만, 같은 경로는 한 번(순서 유지)")
    func itemsAreFilteredAndDeduplicated() {
        let urls = [URL(fileURLWithPath: "/a/1.jpg"), URL(string: "https://example.com/x.jpg")!, URL(fileURLWithPath: "/a/없음.jpg"),
                    URL(fileURLWithPath: "/a/폴더", isDirectory: true), URL(fileURLWithPath: "/a/./1.jpg")]
        let kept = FinderSend.items(urls) { $0 != "/a/없음.jpg" }
        #expect(kept.map(\.path) == ["/a/1.jpg", "/a/폴더"])
        #expect(FinderSend.items([]).isEmpty)
    }

    @Test("받는 기기는 항상 묻는다 — 연결된 기기가 하나뿐이어도, 신뢰한 기기가 하나뿐이어도 묻지 않고 보내지 않는다")
    func alwaysAsks() {
        let galaxy = candidate("AA", "Galaxy", online: true), pc = candidate("BB", "Windows PC", online: false)
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: [pc, galaxy]) == .choose([galaxy, pc]))
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: [galaxy]) == .choose([galaxy]))
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: [pc]) == .choose([pc]))
    }

    @Test("고르는 순서: 연결된 기기 먼저, 그 안에서 지난번에 고른 기기가 기본(첫 단추). 연결 안 된 기기는 지난번에 골랐어도 뒤")
    func orderPutsLastUsedOnlineFirst() {
        let galaxy = candidate("AA", "Galaxy", online: true), pc = candidate("BB", "Windows PC", online: true), old = candidate("CC", "옛 기기", online: false)
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: [old, galaxy, pc]) == .choose([galaxy, pc, old]))
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: [old, galaxy, pc], lastUsed: "bb") == .choose([pc, galaxy, old]))
        #expect(FinderSend.ordered([old, galaxy, pc], lastUsed: "CC") == [galaxy, pc, old])
        #expect(FinderSend.buttonTitle(galaxy) == "Galaxy" && FinderSend.buttonTitle(old) == "옛 기기 — 연결 안 됨")
    }

    @Test("보낼 수 없는 이유: 파일 없음 → 꺼짐 → 신뢰 기기 없음 순으로 알린다")
    func unavailableReasons() {
        let galaxy = candidate("AA", "Galaxy", online: true)
        #expect(FinderSend.decide(items: [], enabled: true, candidates: [galaxy]) == .unavailable(.noFiles))
        #expect(FinderSend.decide(items: [file], enabled: false, candidates: [galaxy]) == .unavailable(.bridgeOff))
        #expect(FinderSend.decide(items: [file], enabled: true, candidates: []) == .unavailable(.noTrustedDevice))
        for problem in [FinderSendProblem.noFiles, .bridgeOff, .noTrustedDevice] { #expect(!problem.title.isEmpty && !problem.detail.isEmpty) }
    }

    @Test("요약 문구: 파일 하나 · 여러 개 · 폴더")
    func summaryText() {
        let folder = URL(fileURLWithPath: "/a/여행", isDirectory: true)
        let isDirectory: (URL) -> Bool = { $0 == folder }
        #expect(FinderSend.summary([file], isDirectory: isDirectory) == "사진.jpg")
        #expect(FinderSend.summary([file, folder, file], isDirectory: isDirectory) == "사진.jpg 외 2개")
        #expect(FinderSend.summary([folder], isDirectory: isDirectory) == "폴더 '여행'")
        #expect(FinderSend.summary([]) == "")
    }
}
