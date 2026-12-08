import Foundation

// MARK: - 오류

enum FileStoreError: Error, Equatable {
    /// 트랜잭션 도중 실패해 모든 변경을 되돌렸다.
    case transactionRolledBack(stage: String, underlying: String)
    /// 롤백 자체가 실패해 일부 파일이 복구되지 않았다.
    case rollbackIncomplete(restored: [String], lost: [String])
}

// MARK: - 쓰기 단위

/// 트랜잭션에 포함될 단일 파일 쓰기.
struct FileWrite: Equatable {
    let url: URL
    let data: Data

    init(url: URL, data: Data) {
        self.url = url
        self.data = data
    }
}

// MARK: - FileStore

/// 파일 영속화의 공통 경계.
///
/// # 왜 필요한가
/// 이전에는 각 스토어가 직접 `Data.write(to:)`를 호출했고, 8곳은 `.atomic`을 쓰고
/// 3곳은 빠뜨렸다. 규약이 아니라 개별 판단으로 처리되던 것을 한 지점으로 모은다.
///
/// # 제공하는 보장
/// - `write(_:)` — 단일 파일 원자적 교체. 부분 기록 파일이 남지 않는다.
/// - `commit(_:)` — 여러 파일을 **함께** 갱신한다. 중간에 실패하면 이미 바꾼 파일까지
///   원래 내용으로 되돌린다. POSIX는 다중 파일 원자성을 제공하지 않으므로,
///   staged temp → rename → 실패 시 backup 복원 방식으로 논리적 일관성을 만든다.
struct FileStore {

    /// 테스트에서 특정 단계 실패를 주입하기 위한 훅.
    /// 반환값이 non-nil이면 그 단계에서 실패로 처리한다.
    typealias FailureInjector = (_ stage: Stage, _ url: URL) -> Error?

    enum Stage: String, Equatable {
        case createDirectory
        case writeTemporary
        case backupExisting
        case promoteTemporary
    }

    private let fileManager: FileManager
    private let failureInjector: FailureInjector?

    init(fileManager: FileManager = .default, failureInjector: FailureInjector? = nil) {
        self.fileManager = fileManager
        self.failureInjector = failureInjector
    }

    // MARK: 단일 파일

    /// 원자적으로 교체한다. 같은 볼륨의 임시 파일에 쓰고 rename하므로
    /// 도중에 프로세스가 죽어도 기존 파일이 손상되지 않는다.
    func write(_ data: Data, to url: URL) throws {
        try ensureDirectory(for: url)
        if let error = failureInjector?(.writeTemporary, url) { throw error }
        try data.write(to: url, options: .atomic)
    }

    /// `Encodable`을 JSON으로 원자적 저장한다.
    func writeJSON<T: Encodable>(_ value: T, to url: URL, encoder: JSONEncoder = JSONEncoder()) throws {
        try write(try encoder.encode(value), to: url)
    }

    // MARK: 다중 파일 트랜잭션

    /// 여러 파일을 함께 갱신한다. 전부 성공하거나, 전부 원래 상태로 되돌아간다.
    ///
    /// 단계:
    /// 1. 모든 대상의 상위 디렉터리 확보
    /// 2. 각 payload를 `<name>.tmp-<uuid>`에 기록
    /// 3. 기존 파일이 있으면 `<name>.bak-<uuid>`로 이동(백업)
    /// 4. temp → 대상으로 이동(승격)
    /// 5. 성공 시 백업 삭제 / 실패 시 백업으로 복원하고 temp 정리
    func commit(_ writes: [FileWrite]) throws {
        guard !writes.isEmpty else { return }

        let token = UUID().uuidString
        var staged: [(target: URL, temp: URL)] = []
        var backups: [(target: URL, backup: URL)] = []
        var promoted: [URL] = []

        func cleanupTemporaries() {
            for item in staged { try? fileManager.removeItem(at: item.temp) }
        }

        /// 승격된 파일을 백업으로 되돌린다.
        func rollback(stage: Stage, error: Error) throws -> Never {
            var restored: [String] = []
            var lost: [String] = []
            for target in promoted {
                guard let backup = backups.first(where: { $0.target == target })?.backup else {
                    // 원래 없던 파일이므로 삭제해서 "없던 상태"로 되돌린다.
                    try? fileManager.removeItem(at: target)
                    restored.append(target.lastPathComponent)
                    continue
                }
                try? fileManager.removeItem(at: target)
                do {
                    try fileManager.moveItem(at: backup, to: target)
                    restored.append(target.lastPathComponent)
                } catch {
                    lost.append(target.lastPathComponent)
                }
            }
            // 승격되지 않은 대상의 백업은 제자리로 되돌린다.
            for item in backups where !promoted.contains(item.target) {
                if !fileManager.fileExists(atPath: item.target.path) {
                    try? fileManager.moveItem(at: item.backup, to: item.target)
                }
                try? fileManager.removeItem(at: item.backup)
            }
            cleanupTemporaries()

            if !lost.isEmpty {
                throw FileStoreError.rollbackIncomplete(restored: restored, lost: lost)
            }
            throw FileStoreError.transactionRolledBack(
                stage: stage.rawValue,
                underlying: String(describing: error)
            )
        }

        // 1) 디렉터리 확보
        for write in writes {
            do {
                if let error = failureInjector?(.createDirectory, write.url) { throw error }
                try ensureDirectory(for: write.url)
            } catch {
                cleanupTemporaries()
                throw FileStoreError.transactionRolledBack(
                    stage: Stage.createDirectory.rawValue, underlying: String(describing: error))
            }
        }

        // 2) 임시 파일 기록
        for write in writes {
            let temp = write.url
                .deletingLastPathComponent()
                .appendingPathComponent(".\(write.url.lastPathComponent).tmp-\(token)")
            do {
                if let error = failureInjector?(.writeTemporary, write.url) { throw error }
                try write.data.write(to: temp, options: .atomic)
                staged.append((write.url, temp))
            } catch {
                cleanupTemporaries()
                throw FileStoreError.transactionRolledBack(
                    stage: Stage.writeTemporary.rawValue, underlying: String(describing: error))
            }
        }

        // 3) 기존 파일 백업
        for item in staged where fileManager.fileExists(atPath: item.target.path) {
            let backup = item.target
                .deletingLastPathComponent()
                .appendingPathComponent(".\(item.target.lastPathComponent).bak-\(token)")
            do {
                if let error = failureInjector?(.backupExisting, item.target) { throw error }
                try fileManager.moveItem(at: item.target, to: backup)
                backups.append((item.target, backup))
            } catch {
                try rollback(stage: .backupExisting, error: error)
            }
        }

        // 4) 승격
        for item in staged {
            do {
                if let error = failureInjector?(.promoteTemporary, item.target) { throw error }
                try fileManager.moveItem(at: item.temp, to: item.target)
                promoted.append(item.target)
            } catch {
                try rollback(stage: .promoteTemporary, error: error)
            }
        }

        // 5) 백업 정리
        for item in backups { try? fileManager.removeItem(at: item.backup) }
    }

    /// 여러 파일을 함께 삭제한다. 하나라도 실패하면 이미 지운 파일을 복원한다.
    func commitDeletions(_ urls: [URL]) throws {
        guard !urls.isEmpty else { return }
        let token = UUID().uuidString
        var moved: [(target: URL, backup: URL)] = []

        for url in urls where fileManager.fileExists(atPath: url.path) {
            let backup = url
                .deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).del-\(token)")
            do {
                try fileManager.moveItem(at: url, to: backup)
                moved.append((url, backup))
            } catch {
                // 복원 후 실패 보고
                for item in moved { try? fileManager.moveItem(at: item.backup, to: item.target) }
                throw FileStoreError.transactionRolledBack(
                    stage: "delete", underlying: String(describing: error))
            }
        }
        for item in moved { try? fileManager.removeItem(at: item.backup) }
    }

    /// 트랜잭션이 중단되어 남은 임시/백업 파일을 정리한다.
    /// 앱 시작 시 호출하면 이전 실행의 잔재를 회수한다.
    @discardableResult
    func recoverOrphans(in directory: URL) -> [URL] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: []
        ) else { return [] }

        var recovered: [URL] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix("."),
                  name.contains(".tmp-") || name.contains(".bak-") || name.contains(".del-")
            else { continue }

            // `.bak-`/`.del-`은 원본이 사라진 경우 복원한다.
            if let marker = [".bak-", ".del-"].first(where: { name.contains($0) }) {
                let originalName = String(name.dropFirst()
                    .prefix(while: { _ in true })
                    .replacingOccurrences(of: marker, with: "\u{0}")
                    .split(separator: "\u{0}").first ?? "")
                let original = directory.appendingPathComponent(originalName)
                if !originalName.isEmpty, !fileManager.fileExists(atPath: original.path) {
                    try? fileManager.moveItem(at: entry, to: original)
                    recovered.append(original)
                    continue
                }
            }
            try? fileManager.removeItem(at: entry)
            recovered.append(entry)
        }
        return recovered
    }

    // MARK: 내부

    private func ensureDirectory(for url: URL) throws {
        let directory = url.deletingLastPathComponent()
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
