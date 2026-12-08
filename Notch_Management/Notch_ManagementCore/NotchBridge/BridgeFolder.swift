import Foundation

// MARK: - NotchBridge 폴더 트리 전송 — 경로 규칙 · 기능 협상 · manifest (v0.1.3 Build 4)
//
// 계약: docs/notchbridge/FOLDER_TRANSFER_CONTRACT.md. 경로 규칙의 정답은 NotchBridge_Shared/contracts/folder_paths.json —
// Windows(Rust)·Android(Kotlin)가 같은 벡터를 읽는다. JSON 필드 이름을 바꾸면 서로 manifest를 거절한다.
// 주의: Swift `String ==`·Set·Dictionary는 정준 동치(NFD == NFC)로 비교한다. "입력이 다르다"와 루트 정확 일치는
// NFC로 바꾼 뒤 UTF-8 바이트로 비교한다.

nonisolated enum BridgeFolderLimits {
    static let maxComponentUTF8Bytes = 255
    static let maxDepth = 64
    static let maxPathUTF8Bytes = 1024
    static let maxFiles = 10_000
    static let manifestVersion = 1
    static let capabilitiesPath = "/api/notchbridge/v1/capabilities"
    /// 가져가기 목록 확인 때 Windows가 알리는 기능(`GET /inbox?caps=folder1`).
    static let pullFolderCapability = "folder1"
}

/// 계약 위반 — `reason`은 시험 벡터의 문자열 그대로다(400 본문 `invalid folder manifest: <reason>`).
nonisolated struct BridgeFolderViolation: Error, Equatable, Sendable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

// MARK: 경로 규칙 (§3)

nonisolated enum BridgeFolderPath {
    static let reservedNames: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL"]
        for digit in 1...9 { names.insert("COM\(digit)"); names.insert("LPT\(digit)") }
        return names
    }()
    private static let forbidden: Set<Unicode.Scalar> = ["<", ">", "\"", "|", "?", "*"]

    static func nfc(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// 같은 문자열인지(정준 동치가 아니라 스칼라 그대로).
    static func sameScalars(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }

    /// `/`로만 나눈다. 스칼라 단위로 나눠 `/` 뒤의 결합 문자가 구분자를 가리지 않게 한다(Rust·Kotlin과 같은 결과).
    static func components(_ path: String) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if scalar == "/" { parts.append(String(current)); current = String.UnicodeScalarView() } else { current.append(scalar) }
        }
        parts.append(String(current))
        return parts
    }

    /// 계약 §3 — 통과하면 NFC 경로를 돌려주고, 아니면 이유와 함께 던진다.
    static func normalize(_ raw: String) throws -> String {
        guard !raw.isEmpty else { throw BridgeFolderViolation("empty") }
        let path = nfc(raw)
        if path.unicodeScalars.first == "/" { throw BridgeFolderViolation("absolute") }
        if path.unicodeScalars.last == "/" { throw BridgeFolderViolation("trailing-slash") }
        let parts = components(path)
        for part in parts {
            if let reason = componentViolation(part) { throw BridgeFolderViolation(reason) }
        }
        if parts.count > BridgeFolderLimits.maxDepth { throw BridgeFolderViolation("too-deep") }
        if path.utf8.count > BridgeFolderLimits.maxPathUTF8Bytes { throw BridgeFolderViolation("path-too-long") }
        return path
    }

    static func violation(of raw: String) -> String? {
        do { _ = try normalize(raw); return nil } catch let error as BridgeFolderViolation { return error.reason } catch { return "invalid" }
    }

    /// 구성 요소 하나(NFC). 통과하면 nil.
    static func componentViolation(_ part: String) -> String? {
        if part.isEmpty { return "empty-component" }
        if sameScalars(part, ".") { return "dot" }
        if sameScalars(part, "..") { return "dot-dot" }
        for scalar in part.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return "control-char" }
            if scalar == "\\" { return "backslash" }
            if scalar == ":" { return "colon" }
            if forbidden.contains(scalar) { return "forbidden-char" }
        }
        if part.utf8.count > BridgeFolderLimits.maxComponentUTF8Bytes { return "component-too-long" }
        if let last = part.unicodeScalars.last, last == "." || last == " " { return "trailing-dot-or-space" }
        // Windows 예약 이름 — 대소문자 무시, 확장자가 붙어도(`con.txt`).
        let stem = String(String.UnicodeScalarView(part.unicodeScalars.prefix { $0 != "." }))
        if reservedNames.contains(stem.uppercased()) { return "reserved-name" }
        return nil
    }

    /// 같은 manifest의 항목들이 부딪히는지(대소문자 무시, NFC 뒤) — 이유 또는 nil. 각 경로는 `normalize`를 통과한 것이어야 한다.
    /// 순서: 같은 경로(nfc-duplicate·duplicate) → 대소문자만 다른 경로 → 파일이 다른 항목의 상위 폴더 → 대소문자만 다른 루트.
    static func collision(_ entries: [(raw: String, isFile: Bool)]) -> String? {
        var exact: [String: String] = [:]   // NFC → 처음 본 원래 입력
        for entry in entries {
            let key = nfc(entry.raw)
            if let first = exact[key] { return sameScalars(first, entry.raw) ? "duplicate" : "nfc-duplicate" }
            exact[key] = entry.raw
        }
        var folded = Set<String>()
        for entry in entries where !folded.insert(nfc(entry.raw).lowercased()).inserted { return "case-insensitive-duplicate" }
        let files = Set(entries.filter(\.isFile).map { nfc($0.raw).lowercased() })
        for entry in entries {
            let parts = components(nfc(entry.raw).lowercased())
            guard parts.count > 1 else { continue }
            for depth in 1..<parts.count where files.contains(parts[0..<depth].joined(separator: "/")) { return "file-is-parent" }
        }
        var roots: [String: String] = [:]   // 소문자 → NFC 루트
        for entry in entries {
            guard let root = components(nfc(entry.raw)).first else { continue }
            if let seen = roots[root.lowercased()], !sameScalars(seen, root) { return "root-case-duplicate" }
            roots[root.lowercased()] = root
        }
        return nil
    }
}

// MARK: 기능 협상 (§1)

nonisolated struct BridgeCapabilitiesDTO: Codable, Equatable, Sendable {
    var `protocol`: String
    var version: Int
    var folderManifest: Int
    var emptyDirectories: Bool
    var hashVerification: Bool
    var resume: Bool
    var atomicCommit: Bool
    /// 텍스트 메시지 계약 버전(v0.1.3 B11). 0 = 미지원.
    var textMessage: Int = 0
    var maxTextBytes: Int = 0
    var messageAck: Bool = false
    /// Connected Workspace 계약 버전(v0.1.4 B1). 0 = 미지원. 호스트(Mac·PC)는 1, 태블릿도 자기가 뷰어임을 1로 알린다.
    var workspace: Int = 0

    init(protocol: String = "notchbridge", version: Int = 1, folderManifest: Int, emptyDirectories: Bool,
         hashVerification: Bool, resume: Bool, atomicCommit: Bool, textMessage: Int = 0, maxTextBytes: Int = 0, messageAck: Bool = false, workspace: Int = 0) {
        self.workspace = workspace
        self.textMessage = textMessage
        self.maxTextBytes = maxTextBytes
        self.messageAck = messageAck
        self.protocol = `protocol`
        self.version = version
        self.folderManifest = folderManifest
        self.emptyDirectories = emptyDirectories
        self.hashVerification = hashVerification
        self.resume = resume
        self.atomicCommit = atomicCommit
    }

    /// Mac 값(계약 §1 표).
    static let mac = BridgeCapabilitiesDTO(folderManifest: 1, emptyDirectories: true, hashVerification: true, resume: false, atomicCommit: true,
                                           textMessage: BridgeMessageConstants.protocolVersion, maxTextBytes: BridgeMessageConstants.maxTextBytes, messageAck: true,
                                           workspace: BridgeWorkspaceConstants.protocolVersion)

    /// 빠진 필드는 "지원 안 함"으로 읽는다(이전 구현·다른 앱이 일부만 보내도 깨지지 않게).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.protocol = try c.decodeIfPresent(String.self, forKey: .protocol) ?? ""
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        folderManifest = try c.decodeIfPresent(Int.self, forKey: .folderManifest) ?? 0
        emptyDirectories = try c.decodeIfPresent(Bool.self, forKey: .emptyDirectories) ?? false
        hashVerification = try c.decodeIfPresent(Bool.self, forKey: .hashVerification) ?? false
        resume = try c.decodeIfPresent(Bool.self, forKey: .resume) ?? false
        atomicCommit = try c.decodeIfPresent(Bool.self, forKey: .atomicCommit) ?? false
        textMessage = try c.decodeIfPresent(Int.self, forKey: .textMessage) ?? 0
        maxTextBytes = try c.decodeIfPresent(Int.self, forKey: .maxTextBytes) ?? 0
        messageAck = try c.decodeIfPresent(Bool.self, forKey: .messageAck) ?? false
        workspace = try c.decodeIfPresent(Int.self, forKey: .workspace) ?? 0
    }

    var supportsWorkspace: Bool { self.protocol == "notchbridge" && workspace >= 1 }

    var supportsMessages: Bool { self.protocol == "notchbridge" && textMessage >= 1 }

    var supportsFolders: Bool { self.protocol == "notchbridge" && folderManifest >= BridgeFolderLimits.manifestVersion }
}

// MARK: Manifest (§2)

nonisolated struct BridgeFolderEntryDTO: Codable, Equatable, Sendable {
    var id: String?
    /// "file" | "dir"
    var type: String
    var relativePath: String
    var size: Int64?
    /// ISO-8601 UTC(선택).
    var modified: String?
    var sha256: String?

    static func file(id: String, relativePath: String, size: Int64, modified: String?, sha256: String?) -> BridgeFolderEntryDTO {
        BridgeFolderEntryDTO(id: id, type: "file", relativePath: relativePath, size: size, modified: modified, sha256: sha256)
    }

    static func directory(id: String, relativePath: String) -> BridgeFolderEntryDTO {
        BridgeFolderEntryDTO(id: id, type: "dir", relativePath: relativePath, size: nil, modified: nil, sha256: nil)
    }
}

nonisolated struct BridgeFolderManifestDTO: Codable, Equatable, Sendable {
    var manifestVersion: Int
    var batchId: String
    var roots: [String]
    var entries: [BridgeFolderEntryDTO]
    var totalBytes: Int64
}

/// 검사를 통과한 manifest(받는 쪽). 경로는 모두 NFC.
nonisolated struct BridgeFolderPlan: Equatable, Sendable {
    let batchId: String
    let roots: [String]
    /// 파일 ID → 루트를 포함한 상대 경로.
    let files: [String: String]
    let directories: [String]
    let totalBytes: Int64

    func root(of fileID: String) -> String? { files[fileID].flatMap { BridgeFolderPath.components($0).first } }

    /// 승인 창·기록에 보일 폴더별 묶음.
    func summaries(sizes: [String: Int64]) -> [BridgeTransferFolder] {
        roots.map { root in
            let ids = files.keys.filter { self.root(of: $0).map { BridgeFolderPath.sameScalars($0, root) } ?? false }
            return BridgeTransferFolder(name: root, path: nil, fileCount: ids.count,
                                        totalBytes: ids.reduce(0) { $0 + (sizes[$1] ?? 0) }, structureKept: true)
        }
    }
}

nonisolated extension BridgeFolderManifestDTO {
    /// 받는 쪽 검사(§2·§3) — 승인 창을 띄우기 전에 전체를 본다. 하나라도 어기면 던진다(일부만 받지 않는다).
    /// `files`는 prepare-upload의 `files` 그대로(이름 정리 전).
    func validate(files: [String: BridgeFileDTO]) throws -> BridgeFolderPlan {
        guard manifestVersion == BridgeFolderLimits.manifestVersion else { throw BridgeFolderViolation("unsupported-manifest-version") }
        guard !batchId.isEmpty, batchId.utf8.count <= 128 else { throw BridgeFolderViolation("bad-batch-id") }
        guard !roots.isEmpty else { throw BridgeFolderViolation("no-roots") }
        var normalizedRoots: [String] = []
        for raw in roots {
            guard let root = try? BridgeFolderPath.normalize(raw), BridgeFolderPath.components(root).count == 1 else {
                throw BridgeFolderViolation("bad-root")
            }
            normalizedRoots.append(root)
        }
        let fileEntries = entries.filter { $0.type == "file" }
        guard fileEntries.count <= BridgeFolderLimits.maxFiles else { throw BridgeFolderViolation("too-many-files") }
        guard entries.count <= BridgeFolderLimits.maxFiles * 2 else { throw BridgeFolderViolation("too-many-entries") }

        var planFiles: [String: String] = [:]
        var directories: [String] = []
        var sum: Int64 = 0
        for entry in entries {
            guard entry.type == "file" || entry.type == "dir" else { throw BridgeFolderViolation("bad-entry-type") }
            let path = try BridgeFolderPath.normalize(entry.relativePath)
            let parts = BridgeFolderPath.components(path)
            guard normalizedRoots.contains(where: { BridgeFolderPath.sameScalars($0, parts[0]) }) else {
                throw BridgeFolderViolation("unknown-root")
            }
            if entry.type == "dir" {
                if let id = entry.id, files[id] != nil { throw BridgeFolderViolation("dir-has-file") }
                directories.append(path)
                continue
            }
            guard parts.count >= 2 else { throw BridgeFolderViolation("file-is-root") }
            guard let id = entry.id, let file = files[id] else { throw BridgeFolderViolation("missing-file") }
            guard planFiles[id] == nil else { throw BridgeFolderViolation("duplicate-id") }
            guard let size = entry.size, size >= 0, size == file.size else { throw BridgeFolderViolation("size-mismatch") }
            if let sha = entry.sha256 {
                guard let declared = file.sha256, declared.caseInsensitiveCompare(sha) == .orderedSame else {
                    throw BridgeFolderViolation("sha256-mismatch")
                }
            }
            guard let last = parts.last, BridgeFolderPath.sameScalars(BridgeFolderPath.nfc(file.fileName), last) else {
                throw BridgeFolderViolation("file-name-mismatch")
            }
            planFiles[id] = path
            sum += size
        }
        if let reason = BridgeFolderPath.collision(entries.map { ($0.relativePath, $0.type == "file") }) {
            throw BridgeFolderViolation(reason)
        }
        var foldedRoots = Set<String>()
        for root in normalizedRoots where !foldedRoots.insert(root.lowercased()).inserted { throw BridgeFolderViolation("root-case-duplicate") }
        guard totalBytes == sum else { throw BridgeFolderViolation("total-bytes-mismatch") }
        return BridgeFolderPlan(batchId: batchId, roots: normalizedRoots, files: planFiles, directories: directories, totalBytes: sum)
    }
}

// MARK: 화면 문구

nonisolated enum BridgeFolderText {
    /// "폴더 Project_Package · 파일 148개 · 2.3 GB"
    static func summary(name: String, fileCount: Int?, totalBytes: Int64?) -> String {
        guard let fileCount else { return "폴더 \(name) · 파일 확인 중" }
        let size = ByteCountFormatter.string(fromByteCount: totalBytes ?? 0, countStyle: .file)
        return "폴더 \(name) · 파일 \(fileCount)개 · \(size)"
    }
}
