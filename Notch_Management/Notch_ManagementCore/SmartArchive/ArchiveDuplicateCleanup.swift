import Foundation

// MARK: - "이미 있는 파일" 정리 — 휴지통으로 보내기 직전 확인 (v0.1.2 Build 4)
//
// 수신함의 사본을 휴지통으로 보내는 것은 사용자가 확인한 뒤에만 한다. 보내기 직전에 파일마다 다시 확인한다:
// 사본이 아직 수신함에 있고 파일이 있음 · 짝(보관본 또는 수신함에서 먼저 받은 사본)이 다른 파일이며 디스크에 있음 ·
// 지금 두 파일의 SHA-256이 같음(분석 때 값이 아니라 지금 내용) · 진행 중인 이동 작업에 들어 있지 않음.
// 하나라도 어긋나면 그 파일은 건너뛰고 이유를 돌려준다(추측해서 지우지 않는다).

nonisolated enum ArchiveDuplicateCleanup {
    /// nil이면 통과, 아니면 건너뛸 이유.
    static func verify(copy: ArchiveFileRecord?, twin: ArchiveFileRecord?, activeFileIDs: Set<String>,
                       hash: (String) -> String? = { try? ArchiveHashing.sha256(of: URL(fileURLWithPath: $0)) }) -> String? {
        guard let copy, copy.lifecycle.isInInbox, let copyPath = copy.currentPath else { return "수신함에 없음" }
        guard FileManager.default.fileExists(atPath: copyPath) else { return "파일을 찾을 수 없음" }
        guard !activeFileIDs.contains(copy.id) else { return "진행 중인 작업에 포함" }
        guard let twin, twin.id != copy.id else { return "짝 파일 기록이 없음" }
        guard twin.lifecycle == .archived || twin.lifecycle.isInInbox else { return "짝 파일이 보관 상태가 아님" }
        let twinPath = twin.bestPath
        guard twinPath != copyPath, FileManager.default.fileExists(atPath: twinPath) else { return "짝 파일을 찾을 수 없음" }
        guard let copyHash = hash(copyPath) else { return "사본을 읽을 수 없음" }
        guard let twinHash = hash(twinPath) else { return "짝 파일을 읽을 수 없음" }
        guard copyHash == twinHash else { return "지금 내용이 짝 파일과 다름" }
        return nil
    }
}
