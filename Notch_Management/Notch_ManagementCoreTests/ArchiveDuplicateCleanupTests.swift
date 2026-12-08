import Foundation
import Testing

// "이미 있는 파일" 정리(휴지통) 직전 확인 — 파일마다 지금 내용을 다시 해시해 짝(보관본 또는 수신함의 먼저 받은 사본)과 같을 때만 통과.
// 임시 폴더만 쓴다.

private struct Sandbox {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dup-cleanup-\(UUID().uuidString)")
    init() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    func write(_ name: String, _ text: String) -> String {
        let url = dir.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        return url.path
    }
    func cleanup() { try? FileManager.default.removeItem(at: dir) }
}

private func record(_ id: String, path: String?, lifecycle: ArchiveLifecycle, sha: String? = "x") -> ArchiveFileRecord {
    var r = ArchiveStore.newRecord(for: ArchiveInboxFile(path: path ?? "/missing/\(id)", name: (path as NSString?)?.lastPathComponent ?? id,
                                                         size: 1, addedAt: Date(), origin: nil, isDirectory: false), id: id)
    r.currentPath = path
    r.lifecycle = lifecycle
    r.sha256 = sha
    return r
}

@Suite("이미 있는 파일 정리 — 휴지통 직전 확인 (v0.1.2 Build 4)")
struct ArchiveDuplicateCleanupTests {
    @Test("내용이 같고 짝이 보관돼 있으면 통과 · 수신함의 먼저 받은 사본이 짝이어도 통과")
    func passes() {
        let s = Sandbox(); defer { s.cleanup() }
        let copy = record("c", path: s.write("img_0828_001.jpg", "same-bytes"), lifecycle: .registered)
        let archived = record("a", path: s.write("img_0824_001.jpg", "same-bytes"), lifecycle: .archived)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: archived, activeFileIDs: []) == nil)
        let firstInbox = record("f", path: s.write("first.jpg", "same-bytes"), lifecycle: .registered)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: firstInbox, activeFileIDs: []) == nil)
    }

    @Test("거부: 사본 내용이 바뀜 · 짝이 없음/파일 없음/내용 다름 · 사본이 이미 수신함에 없음 · 진행 중 작업 · 자기 자신")
    func refuses() {
        let s = Sandbox(); defer { s.cleanup() }
        let archived = record("a", path: s.write("kept.jpg", "same-bytes"), lifecycle: .archived)
        let changed = record("c1", path: s.write("changed.jpg", "other-bytes"), lifecycle: .registered)
        #expect(ArchiveDuplicateCleanup.verify(copy: changed, twin: archived, activeFileIDs: [])?.contains("내용") == true)
        let copy = record("c2", path: s.write("copy.jpg", "same-bytes"), lifecycle: .registered)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: nil, activeFileIDs: []) != nil)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: record("gone", path: s.dir.appendingPathComponent("nope.jpg").path, lifecycle: .archived), activeFileIDs: []) != nil)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: record("q", path: archived.currentPath, lifecycle: .quarantined), activeFileIDs: []) != nil)
        let archivedCopy = record("c3", path: s.write("archived-copy.jpg", "same-bytes"), lifecycle: .archived)
        #expect(ArchiveDuplicateCleanup.verify(copy: archivedCopy, twin: archived, activeFileIDs: []) != nil)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: archived, activeFileIDs: ["c2"]) != nil)
        #expect(ArchiveDuplicateCleanup.verify(copy: copy, twin: copy, activeFileIDs: []) != nil)
        let missing = record("c4", path: s.dir.appendingPathComponent("missing.jpg").path, lifecycle: .registered)
        #expect(ArchiveDuplicateCleanup.verify(copy: missing, twin: archived, activeFileIDs: []) != nil)
    }
}
