import Foundation
import Testing

// 이 파일은 **비호스팅 타깃**(Notch_ManagementCoreTests)에 속한다.
// FileStore는 Foundation만 의존하므로 호스트 앱 없이 전 구간을 검증한다.

// MARK: - 공용 헬퍼

/// 테스트용 임시 디렉터리. 자동 정리를 위해 `defer`에서 `remove()`를 호출한다.
struct TemporaryDirectory {
    let url: URL

    init(_ label: String = "notch-core-tests") {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func remove() { try? FileManager.default.removeItem(at: url) }
    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(name).path)
    }
    func contents(_ name: String) -> String? {
        guard let data = try? Data(contentsOf: file(name)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct InjectedFailure: Error {}

// MARK: - Phase 1-D · 원자적 쓰기

@Suite("FileStore — 단일 파일 원자적 쓰기")
struct FileStoreAtomicWriteTests {

    @Test("새 파일을 쓰고 읽을 수 있다")
    func writesNewFile() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().write(Data("hello".utf8), to: dir.file("a.txt"))
        #expect(dir.contents("a.txt") == "hello")
    }

    @Test("상위 디렉터리가 없으면 만든다")
    func createsIntermediateDirectories() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let nested = dir.url.appendingPathComponent("x/y/z/deep.json")
        try FileStore().write(Data("{}".utf8), to: nested)
        #expect(FileManager.default.fileExists(atPath: nested.path))
    }

    @Test("기존 파일을 교체한다 — 부분 기록이 남지 않는다")
    func replacesExistingFile() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let store = FileStore()
        try store.write(Data("old-content-long".utf8), to: dir.file("a.txt"))
        try store.write(Data("new".utf8), to: dir.file("a.txt"))
        #expect(dir.contents("a.txt") == "new", "이전 내용의 잔여 바이트가 남으면 안 된다")
    }

    @Test("쓰기 실패 시 기존 파일이 보존된다")
    func failedWritePreservesExisting() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().write(Data("original".utf8), to: dir.file("a.txt"))

        let failing = FileStore(failureInjector: { stage, _ in
            stage == .writeTemporary ? InjectedFailure() : nil
        })
        #expect(throws: (any Error).self) {
            try failing.write(Data("replacement".utf8), to: dir.file("a.txt"))
        }
        #expect(dir.contents("a.txt") == "original")
    }

    @Test("Encodable JSON 저장 왕복")
    func jsonRoundTrip() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().writeJSON(["k": "v"], to: dir.file("a.json"))
        let decoded = try JSONDecoder().decode(
            [String: String].self, from: Data(contentsOf: dir.file("a.json")))
        #expect(decoded == ["k": "v"])
    }
}

// MARK: - Phase 1-D · 다중 파일 트랜잭션 + 중간 실패 복구

@Suite("FileStore — 다중 파일 트랜잭션과 중간 실패 복구")
struct FileStoreTransactionTests {

    @Test("여러 파일을 함께 커밋한다")
    func commitsAllFiles() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().commit([
            FileWrite(url: dir.file("snapshot.json"), data: Data("S".utf8)),
            FileWrite(url: dir.file("snapshot.aliases.json"), data: Data("A".utf8))
        ])
        #expect(dir.contents("snapshot.json") == "S")
        #expect(dir.contents("snapshot.aliases.json") == "A")
    }

    @Test("커밋 후 임시/백업 파일이 남지 않는다")
    func leavesNoTemporaryArtifacts() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let store = FileStore()
        try store.commit([FileWrite(url: dir.file("a.json"), data: Data("1".utf8))])
        try store.commit([FileWrite(url: dir.file("a.json"), data: Data("2".utf8))])

        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.url.path))?
            .filter { $0.contains(".tmp-") || $0.contains(".bak-") || $0.contains(".del-") } ?? []
        #expect(leftovers.isEmpty, "잔여 파일: \(leftovers)")
    }

    @Test("승격 단계 실패 시 두 파일 모두 원래 내용으로 되돌아간다")
    func rollbackRestoresBothFiles() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let base = FileStore()
        try base.commit([
            FileWrite(url: dir.file("snapshot.json"), data: Data("SNAP-V1".utf8)),
            FileWrite(url: dir.file("snapshot.aliases.json"), data: Data("ALIAS-V1".utf8))
        ])

        // 두 번째 파일 승격에서 실패시킨다.
        let failing = FileStore(failureInjector: { stage, url in
            (stage == .promoteTemporary && url.lastPathComponent.contains("aliases"))
                ? InjectedFailure() : nil
        })

        #expect(throws: (any Error).self) {
            try failing.commit([
                FileWrite(url: dir.file("snapshot.json"), data: Data("SNAP-V2".utf8)),
                FileWrite(url: dir.file("snapshot.aliases.json"), data: Data("ALIAS-V2".utf8))
            ])
        }

        // 핵심: 스냅샷만 V2로 바뀌고 앨리어스는 V1인 중간 상태가 없어야 한다.
        #expect(dir.contents("snapshot.json") == "SNAP-V1", "스냅샷이 되돌아가지 않았다")
        #expect(dir.contents("snapshot.aliases.json") == "ALIAS-V1", "앨리어스가 되돌아가지 않았다")
    }

    @Test("신규 생성 트랜잭션이 실패하면 파일이 아예 남지 않는다")
    func failedCreationLeavesNothing() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let failing = FileStore(failureInjector: { stage, url in
            (stage == .promoteTemporary && url.lastPathComponent.contains("aliases"))
                ? InjectedFailure() : nil
        })

        #expect(throws: (any Error).self) {
            try failing.commit([
                FileWrite(url: dir.file("snapshot.json"), data: Data("S".utf8)),
                FileWrite(url: dir.file("snapshot.aliases.json"), data: Data("A".utf8))
            ])
        }
        #expect(!dir.exists("snapshot.json"), "부분 생성된 스냅샷이 남았다")
        #expect(!dir.exists("snapshot.aliases.json"))
    }

    @Test("임시 파일 기록 단계 실패는 기존 파일을 건드리지 않는다")
    func stagingFailureIsSafe() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().commit([FileWrite(url: dir.file("a.json"), data: Data("KEEP".utf8))])

        let failing = FileStore(failureInjector: { stage, _ in
            stage == .writeTemporary ? InjectedFailure() : nil
        })
        #expect(throws: (any Error).self) {
            try failing.commit([FileWrite(url: dir.file("a.json"), data: Data("NEW".utf8))])
        }
        #expect(dir.contents("a.json") == "KEEP")
    }

    @Test("빈 트랜잭션은 아무 일도 하지 않는다")
    func emptyCommitIsNoop() throws {
        try FileStore().commit([])
    }

    @Test("다중 삭제는 함께 이뤄진다")
    func deletesTogether() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let store = FileStore()
        try store.commit([
            FileWrite(url: dir.file("s.json"), data: Data("S".utf8)),
            FileWrite(url: dir.file("s.aliases.json"), data: Data("A".utf8))
        ])
        try store.commitDeletions([dir.file("s.json"), dir.file("s.aliases.json")])
        #expect(!dir.exists("s.json"))
        #expect(!dir.exists("s.aliases.json"))
    }

    @Test("존재하지 않는 파일 삭제는 오류가 아니다")
    func deletingMissingFileIsTolerated() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try FileStore().commitDeletions([dir.file("nope.json")])
    }

    @Test("중단된 트랜잭션의 잔재를 회수한다")
    func recoversOrphanArtifacts() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        // 이전 실행이 남긴 것처럼 임시 파일을 심는다.
        try Data("junk".utf8).write(to: dir.file(".a.json.tmp-abc"))
        let recovered = FileStore().recoverOrphans(in: dir.url)
        #expect(!recovered.isEmpty)
        #expect(!dir.exists(".a.json.tmp-abc"), "임시 잔재가 정리되지 않았다")
    }
}

