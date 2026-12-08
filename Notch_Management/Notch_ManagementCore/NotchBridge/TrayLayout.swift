import Foundation

// MARK: - 파일 트레이 저장 구조 (v0.1.3 B6)
//
//   <저장 폴더>/<yyyy-MM-dd>/<항목>             선반: 직접 올린 파일(= Mac에서 보낼 파일 — 보내는 원본은 항상 선반 항목)
//   <저장 폴더>/받은 파일/<yyyy-MM-dd>/<항목>   NotchBridge로 이 Mac이 받은 파일·폴더
//
// 날짜 폴더 이름·받은 파일 폴더 이름·"받은 파일인가" 판정은 모두 여기서만 정한다(트레이 스캔·NotchBridge 받기·Smart Archive가 같이 쓴다).
// 이전 빌드에서 받은 파일은 옮기지 않는다(기록이 경로로 이어지므로) — 대신 수신 표시(xattr)로 받은 파일로 분류한다.

nonisolated enum TrayLayout {
    /// 저장 폴더 바로 아래의 받은 파일 폴더 이름(예약 — 날짜 폴더·트레이 항목으로 보지 않는다).
    static let receivedFolderName = "받은 파일"

    /// 이름이 받은 파일 폴더인지(NFC로 정규화해 비교 — 같은 글자의 NFD 이름도 같다).
    static func isReceivedFolderName(_ name: String) -> Bool {
        name.precomposedStringWithCanonicalMapping == receivedFolderName.precomposedStringWithCanonicalMapping
    }

    /// 날짜 폴더 이름 — 이전 빌드(FileTrayStore·BridgeService)와 정확히 같은 포맷터(기존 날짜 폴더 이름을 바꾸지 않는다).
    static func dateFolderName(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 선반(직접 올린 파일)의 오늘 날짜 폴더.
    static func shelfDirectory(root: URL, date: Date = Date()) -> URL {
        root.appendingPathComponent(dateFolderName(for: date), isDirectory: true)
    }

    static func receivedRoot(root: URL) -> URL {
        root.appendingPathComponent(receivedFolderName, isDirectory: true)
    }

    /// NotchBridge로 받은 파일의 오늘 날짜 폴더.
    static func receivedDirectory(root: URL, date: Date = Date()) -> URL {
        receivedRoot(root: root).appendingPathComponent(dateFolderName(for: date), isDirectory: true)
    }

    /// `url`이 저장 폴더의 받은 파일 폴더 안에 있는지(경로 구성 요소 기준).
    static func isInsideReceived(_ url: URL, root: URL) -> Bool {
        let base = root.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > base.count + 1, Array(parts.prefix(base.count)) == base else { return false }
        return isReceivedFolderName(parts[base.count])
    }

    /// 받은 파일인가: 받은 파일 폴더 안이거나, 이전 빌드에서 받아 날짜 폴더에 있는 파일(수신 표시 xattr이 있음).
    /// 선반에 다시 올린 파일은 올릴 때 수신 표시를 지우므로 선반으로 분류된다(`FileTrayStore.addFiles`).
    static func isReceived(_ url: URL, root: URL, origin: String?) -> Bool {
        isInsideReceived(url, root: root) || origin != nil
    }
}
