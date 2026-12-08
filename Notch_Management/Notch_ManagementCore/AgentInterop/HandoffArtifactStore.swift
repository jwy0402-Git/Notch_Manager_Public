import Foundation

// MARK: - Task 2 · 아티팩트 영속화

enum HandoffArtifactStoreError: Error, Equatable {

    /// 식별자가 표기 규칙에 맞지 않는다.
    case invalidIdentifier(String)

    /// 계산된 경로가 보관 디렉터리를 벗어난다.
    case escapesStoreDirectory(String)

    /// 그 식별자의 파일이 없다.
    case notFound(String)

    /// 그 식별자가 이미 있다. 덮어쓰기를 요구하지 않은 저장에서만 나온다.
    case alreadyExists(String)

    /// 파일 내용의 식별자가 파일 이름과 다르다.
    case identifierMismatch(expected: String, found: String)

    /// 이 빌드가 모르는 스키마 버전이다.
    case schemaUnsupported(id: String, version: Int)

    var diagnosticDescription: String {
        switch self {
        case .invalidIdentifier(let id):
            return "[Handoff] '\(id)' 은(는) 식별자 규칙에 맞지 않는다"
        case .escapesStoreDirectory(let id):
            return "[Handoff] '\(id)' 의 경로가 보관 디렉터리를 벗어난다"
        case .alreadyExists(let id):
            return "[Handoff] '\(id)' 은(는) 이미 있다"
        case .notFound(let id):
            return "[Handoff] '\(id)' 을(를) 찾을 수 없다"
        case .identifierMismatch(let expected, let found):
            return "[Handoff] 파일 이름은 '\(expected)' 인데 내용은 '\(found)' 이다"
        case .schemaUnsupported(let id, let version):
            return "[Handoff] '\(id)' 의 스키마 버전 \(version) 은(는) 이 빌드가 모른다"
        }
    }
}

// MARK: - HandoffArtifactStore

/// 아티팩트를 디스크에 보관한다.
///
/// # 왜 FileStore를 통과하는가
/// 모든 파일 쓰기는 그 경계를 지난다. 직접 `Data.write(to:)`를 부르면 `.atomic`을
/// 빠뜨릴 수 있고, 그러면 저장 중 프로세스가 죽었을 때 **반쪽짜리 JSON**이 남는다.
/// 다음 실행에서 그 파일은 디코딩 실패로 나타나며, 사용자에게는 아티팩트가
/// 그냥 사라진 것처럼 보인다.
///
/// # 경로 방어는 왜 이 계층의 일인가
/// `FileStore`는 URL을 검증하지 않는다 — 검증하지 않는 것이 옳다. 그것은 범용
/// 쓰기 경계이며, 무엇이 정당한 경로인지는 호출자의 도메인 지식이다.
/// `id`가 파일 이름이 되는 규칙은 이 스토어의 것이므로, 그 규칙의 방어도 여기 있다.
struct HandoffArtifactStore {

    /// 파일 이름 접두사. `.`으로 시작하지 않는다 —
    /// `FileStore.recoverOrphans`가 점으로 시작하는 파일을 잔재로 보고 정리한다.
    static let fileNamePrefix = "handoff_"
    static let fileExtension = "json"

    /// 저장용 인코더.
    ///
    /// `sortedKeys`를 쓰는 이유: 같은 아티팩트가 실행마다 다른 바이트로 저장되면
    /// 파일 비교와 왕복 테스트가 불가능하다. 날짜 전략은 기본값(참조일 기준 초)을
    /// 유지한다 — ISO 8601 문자열은 소수점 이하를 잃어 **왕복이 정확하지 않다.**
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }

    static var decoder: JSONDecoder { JSONDecoder() }

    let directory: URL
    private let fileStore: FileStore

    init(directory: URL, fileStore: FileStore = FileStore()) {
        self.directory = directory
        self.fileStore = fileStore
    }

    // MARK: 경로

    static func fileName(for id: String) -> String {
        "\(fileNamePrefix)\(id).\(fileExtension)"
    }

    /// 식별자에서 파일 이름을 되돌린다. 형태가 맞지 않으면 `nil`.
    static func identifier(fromFileName name: String) -> String? {
        guard name.hasPrefix(fileNamePrefix), name.hasSuffix(".\(fileExtension)") else {
            return nil
        }
        let start = name.index(name.startIndex, offsetBy: fileNamePrefix.count)
        let end = name.index(name.endIndex, offsetBy: -(fileExtension.count + 1))
        guard start < end else { return nil }
        return String(name[start..<end])
    }

    /// 이 식별자가 저장될 경로.
    ///
    /// # 두 겹의 방어
    /// 1. 표기 규칙(`HandoffArtifactID.isValid`) — `/`·`..`·선행 점을 거른다.
    /// 2. 담김 검사 — 계산된 경로의 상위 디렉터리가 보관 디렉터리와 **정확히 같은지**
    ///    확인한다. 접두사 비교(`hasPrefix`)로는 `store` 와 `store-evil` 을 구별하지
    ///    못하고, 규칙 검사만으로는 나중에 규칙이 느슨해질 때를 막지 못한다.
    ///
    /// 두 겹 중 하나만 두면, 다른 하나가 필요해진 순간에는 이미 사고가 났다.
    func fileURL(for id: String) throws -> URL {
        guard HandoffArtifactID.isValid(id) else {
            throw HandoffArtifactStoreError.invalidIdentifier(id)
        }
        let root = directory.standardizedFileURL
        let candidate = root
            .appendingPathComponent(Self.fileName(for: id))
            .standardizedFileURL
        guard candidate.deletingLastPathComponent().path == root.path else {
            throw HandoffArtifactStoreError.escapesStoreDirectory(id)
        }
        return candidate
    }

    // MARK: 저장

    /// 기존 아티팩트를 덮어쓰지 않고 새로 저장한다.
    ///
    /// # 왜 저장소가 막는가
    /// 호출부에서 `exists`로 확인하고 `save`하면 두 번째 저장 경로가 생길 때
    /// 그 확인을 빠뜨린다. 식별자 검증을 `fileURL`에 모아둔 것과 같은 이유로,
    /// 덮어쓰기 방어도 여기 둔다. 덮어쓰기가 필요하면 `save`를 쓴다.
    @discardableResult
    func saveNew(_ artifact: HandoffArtifact) throws -> URL {
        guard !exists(id: artifact.id) else {
            throw HandoffArtifactStoreError.alreadyExists(artifact.id)
        }
        return try save(artifact)
    }

    /// 원자적으로 저장하고 저장된 경로를 돌려준다.
    @discardableResult
    func save(_ artifact: HandoffArtifact) throws -> URL {
        let url = try fileURL(for: artifact.id)
        try fileStore.writeJSON(artifact, to: url, encoder: Self.encoder)
        return url
    }

    // MARK: 읽기

    func exists(id: String) -> Bool {
        guard let url = try? fileURL(for: id) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    func load(id: String) throws -> HandoffArtifact {
        let url = try fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw HandoffArtifactStoreError.notFound(id)
        }
        let artifact = try Self.decode(Data(contentsOf: url))
        guard artifact.id == id else {
            throw HandoffArtifactStoreError.identifierMismatch(expected: id, found: artifact.id)
        }
        return artifact
    }

    /// 임의 경로에서 읽는다. 스키마 검사는 하지만 담김 검사는 하지 않는다 —
    /// 호출자가 명시적으로 경로를 지정한 경우다(가져오기 등).
    static func decode(_ data: Data) throws -> HandoffArtifact {
        let artifact = try decoder.decode(HandoffArtifact.self, from: data)
        guard artifact.schemaVersion <= HandoffArtifact.currentSchemaVersion else {
            throw HandoffArtifactStoreError.schemaUnsupported(
                id: artifact.id, version: artifact.schemaVersion
            )
        }
        return artifact
    }

    /// 보관 디렉터리의 아티팩트 파일 경로. 이름 사전순.
    func artifactURLs() -> [URL] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries
            .filter { Self.identifier(fromFileName: $0.lastPathComponent) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 읽기 결과. 성공과 실패를 **함께** 돌려준다.
    ///
    /// # 왜 한쪽만 돌려주지 않는가
    /// 던지면 손상된 파일 하나가 목록 전체를 막는다. 조용히 건너뛰면 아티팩트가
    /// 사라진 이유를 아무도 알 수 없다. 둘 다 정직하지 않다.
    struct LoadSummary: Equatable {
        /// 읽어낸 아티팩트. 생성 시각 **내림차순**(최신 우선).
        let artifacts: [HandoffArtifact]
        /// 읽지 못한 파일과 그 이유.
        let failures: [Failure]

        struct Failure: Equatable {
            let url: URL
            let reason: String
        }

        var hasFailures: Bool { !failures.isEmpty }
    }

    /// 보관된 모든 아티팩트.
    func loadAll() -> LoadSummary {
        var artifacts: [HandoffArtifact] = []
        var failures: [LoadSummary.Failure] = []

        for url in artifactURLs() {
            do {
                let artifact = try Self.decode(Data(contentsOf: url))
                guard
                    let expected = Self.identifier(fromFileName: url.lastPathComponent),
                    expected == artifact.id
                else {
                    failures.append(
                        LoadSummary.Failure(
                            url: url,
                            reason: HandoffArtifactStoreError.identifierMismatch(
                                expected: Self.identifier(fromFileName: url.lastPathComponent) ?? "",
                                found: artifact.id
                            ).diagnosticDescription
                        )
                    )
                    continue
                }
                artifacts.append(artifact)
            } catch {
                failures.append(
                    LoadSummary.Failure(url: url, reason: String(describing: error))
                )
            }
        }

        // 최신 우선. 동시각은 식별자 사전순으로 고정한다 —
        // 순서가 실행마다 달라지면 목록 UI가 이유 없이 흔들린다.
        artifacts.sort { lhs, rhs in
            lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id < rhs.id
        }
        return LoadSummary(artifacts: artifacts, failures: failures)
    }

    // MARK: 삭제 · 정리

    func delete(id: String) throws {
        let url = try fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw HandoffArtifactStoreError.notFound(id)
        }
        try fileStore.commitDeletions([url])
    }

    /// 중단된 트랜잭션의 잔재를 회수한다. 앱 시작 시 한 번 부른다.
    @discardableResult
    func recoverOrphans() -> [URL] {
        fileStore.recoverOrphans(in: directory)
    }
}
