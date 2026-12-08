import Foundation
import Testing

// 폴더 트리 전송(v0.1.3 B4) — 계약 docs/notchbridge/FOLDER_TRANSFER_CONTRACT.md.
// 경로 규칙은 Windows·Android와 같은 벡터 파일(NotchBridge_Shared/contracts/folder_paths.json)을 읽어 확인한다.
// Swift `String ==`는 NFD == NFC로 보므로 정규화 결과는 UTF-8 바이트로 비교한다.

// MARK: - 공용 헬퍼

private final class FolderDelegate: BridgeServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var latest = BridgeSnapshot()
    private var finalized: [URL] = []
    var autoDecision: BridgeIncomingDecision?
    weak var service: BridgeService?

    func bridgeDidUpdate(_ snapshot: BridgeSnapshot) {
        lock.lock(); latest = snapshot; lock.unlock()
        if let request = snapshot.pendingIncoming, let decision = autoDecision {
            let service = self.service
            DispatchQueue.global().async { service?.resolveIncoming(id: request.id, decision: decision) }
        }
    }

    func bridgeDidFinalizeFile(at url: URL, from alias: String) { lock.lock(); finalized.append(url); lock.unlock() }

    var snapshot: BridgeSnapshot { lock.lock(); defer { lock.unlock() }; return latest }
    var files: [URL] { lock.lock(); defer { lock.unlock() }; return finalized }
}

private func until(_ timeout: TimeInterval = 20, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return condition()
}

private func folderService(_ name: String, identity: BridgeIdentity, root: TemporaryDirectory, decision: BridgeIncomingDecision? = nil,
                           capabilities: BridgeCapabilitiesDTO? = .mac, idleTimeout: TimeInterval = 120) -> (BridgeService, FolderDelegate) {
    let delegate = FolderDelegate()
    delegate.autoDecision = decision
    var configuration = BridgeServiceConfiguration(
        alias: "Folder \(name)", deviceModel: "XCTest", ports: [0], discoveryEnabled: false,
        dataDirectory: root.url.appendingPathComponent("\(name)-data", isDirectory: true),
        destinationRoot: root.url.appendingPathComponent("\(name)-tray", isDirectory: true), approvalTimeout: 60)
    configuration.capabilities = capabilities
    configuration.folderSessionIdleTimeout = idleTimeout
    let service = BridgeService(configuration: configuration, identityProvider: FixedIdentity(identity: identity), delegate: delegate)
    delegate.service = service
    return (service, delegate)
}

private func boundPort(_ service: BridgeService) -> Int {
    if case .running(let port, _) = service.snapshot.status { return Int(port) }
    return 0
}

/// 받는 폴더 = File Tray 저장 폴더의 `받은 파일/<날짜>/`(낱개 수신 파일과 같은 곳, v0.1.3 B6 — 선반과 분리).
private func dateFolder(_ root: TemporaryDirectory, _ name: String) -> URL {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return root.url.appendingPathComponent("\(name)-tray/받은 파일/\(formatter.string(from: Date()))", isDirectory: true)
}

private func names(_ directory: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
}

private func write(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

/// 시험 폴더: 중첩 폴더, 한글(NFD로 만든) 이름, 빈 폴더, 숨김 파일, 심볼릭 링크(건너뜀), .DS_Store(뺌).
private func makePackage(in root: TemporaryDirectory, name: String = "Pkg") throws -> URL {
    let folder = root.url.appendingPathComponent("src-\(UUID().uuidString)/\(name)", isDirectory: true)
    try write("# readme", folder.appendingPathComponent("README.md"))
    try write("export const x = 1", folder.appendingPathComponent("src/utils/parser.ts"))
    try write("한글 내용", folder.appendingPathComponent("자료".decomposedStringWithCanonicalMapping)
        .appendingPathComponent("한글 파일.txt".decomposedStringWithCanonicalMapping))
    try write("secret", folder.appendingPathComponent(".hidden"))
    try write("view", folder.appendingPathComponent(".DS_Store"))
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("docs/empty"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: folder.appendingPathComponent("README.md"))
    return folder
}

private let expectedPackageFiles = ["Pkg/.hidden", "Pkg/README.md", "Pkg/src/utils/parser.ts", "Pkg/자료/한글 파일.txt"]

// MARK: - 계약 벡터

private struct FolderVectors: Decodable {
    struct Limits: Decodable { let maxComponentUtf8Bytes: Int; let maxDepth: Int; let maxPathUtf8Bytes: Int; let maxFiles: Int }
    struct Collision: Decodable { let paths: [String]; let ok: Bool; let reason: String? }
    let limits: Limits
    let valid: [[String]]
    let invalid: [[String]]
    let collisions: [Collision]

    static func load() throws -> FolderVectors {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while directory.path != "/" {
            let candidate = directory.appendingPathComponent("NotchBridge_Shared/contracts/folder_paths.json")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try JSONDecoder().decode(FolderVectors.self, from: Data(contentsOf: candidate))
            }
            directory.deleteLastPathComponent()
        }
        throw CocoaError(.fileNoSuchFile)
    }
}

@Suite("NotchBridge 폴더 — 경로 규칙(공용 벡터)")
struct BridgeFolderPathVectorTests {

    @Test("한도는 벡터 파일과 같다")
    func limitsMatchVectors() throws {
        let vectors = try FolderVectors.load()
        #expect(vectors.limits.maxComponentUtf8Bytes == BridgeFolderLimits.maxComponentUTF8Bytes)
        #expect(vectors.limits.maxDepth == BridgeFolderLimits.maxDepth)
        #expect(vectors.limits.maxPathUtf8Bytes == BridgeFolderLimits.maxPathUTF8Bytes)
        #expect(vectors.limits.maxFiles == BridgeFolderLimits.maxFiles)
    }

    @Test("통과 벡터는 NFC로 정규화된다(바이트 비교)")
    func validVectors() throws {
        let vectors = try FolderVectors.load()
        #expect(vectors.valid.count >= 7)
        for pair in vectors.valid {
            let normalized = try BridgeFolderPath.normalize(pair[0])
            #expect(bytes(normalized) == bytes(pair[1]), "\(pair[0])")
        }
    }

    @Test("거부 벡터는 같은 이유로 거부된다")
    func invalidVectors() throws {
        let vectors = try FolderVectors.load()
        #expect(vectors.invalid.count >= 30)
        for pair in vectors.invalid {
            #expect(BridgeFolderPath.violation(of: pair[0]) == pair[1], "\(pair[0].debugDescription)")
        }
    }

    @Test("충돌 벡터 — 대소문자·NFC 중복, 파일이 상위 폴더, 대소문자만 다른 루트")
    func collisionVectors() throws {
        let vectors = try FolderVectors.load()
        #expect(vectors.collisions.count >= 5)
        for vector in vectors.collisions {
            for path in vector.paths { #expect(BridgeFolderPath.violation(of: path) == nil, "\(path)") }
            let reason = BridgeFolderPath.collision(vector.paths.map { ($0, true) })
            #expect(reason == (vector.ok ? nil : vector.reason), "\(vector.paths)")
        }
    }

    @Test("NFC 벡터의 두 입력은 실제로 다른 바이트다(정준 동치 비교로 시험이 헛통과하지 않게)")
    func nfcVectorInputsDiffer() throws {
        let vector = try #require(try FolderVectors.load().collisions.first { $0.reason == "nfc-duplicate" })
        #expect(bytes(vector.paths[0]) != bytes(vector.paths[1]))
    }
}

// MARK: - Manifest 검사

@Suite("NotchBridge 폴더 — manifest 검사(승인 창 전)")
struct BridgeFolderManifestTests {
    static let sha = String(repeating: "ab", count: 32)

    static func files() -> [String: BridgeFileDTO] {
        ["f0": BridgeFileDTO(id: "f0", fileName: "README.md", size: 12, fileType: "text/markdown", sha256: sha, preview: nil, metadata: nil),
         "f1": BridgeFileDTO(id: "f1", fileName: "한글.txt".decomposedStringWithCanonicalMapping, size: 3, fileType: "text/plain",
                             sha256: sha.uppercased(), preview: nil, metadata: nil),
         "loose": BridgeFileDTO(id: "loose", fileName: "a.jpg", size: 5, fileType: "image/jpeg", sha256: nil, preview: nil, metadata: nil)]
    }

    static func manifest(_ change: (inout BridgeFolderManifestDTO) -> Void = { _ in }) -> BridgeFolderManifestDTO {
        var manifest = BridgeFolderManifestDTO(manifestVersion: 1, batchId: "6F1C", roots: ["Project_Package"], entries: [
            .file(id: "f0", relativePath: "Project_Package/README.md", size: 12, modified: "2026-11-16T10:00:00Z", sha256: sha),
            .file(id: "f1", relativePath: "Project_Package/docs/한글.txt", size: 3, modified: nil, sha256: sha),
            .directory(id: "d0", relativePath: "Project_Package/docs/empty"),
        ], totalBytes: 15)
        change(&manifest)
        return manifest
    }

    private func reason(_ manifest: BridgeFolderManifestDTO, files: [String: BridgeFileDTO] = files()) -> String? {
        do { _ = try manifest.validate(files: files); return nil } catch let error as BridgeFolderViolation { return error.reason } catch { return "?" }
    }

    @Test("올바른 manifest — 파일 ID → NFC 경로, 빈 폴더, 낱개 파일은 manifest 밖, SHA-256 대소문자 무시, NFD 파일 이름 허용")
    func acceptsValidManifest() throws {
        let plan = try Self.manifest().validate(files: Self.files())
        #expect(plan.roots == ["Project_Package"])
        #expect(Set(plan.files.keys) == ["f0", "f1"])
        #expect(bytes(plan.files["f1"]!) == bytes("Project_Package/docs/한글.txt".precomposedStringWithCanonicalMapping))
        #expect(plan.directories == ["Project_Package/docs/empty"])
        #expect(plan.totalBytes == 15)
        let summary = try #require(plan.summaries(sizes: ["f0": 12, "f1": 3]).first)
        #expect(summary.fileCount == 2 && summary.totalBytes == 15 && summary.structureKept == true)
        #expect(summary.summary.hasPrefix("폴더 Project_Package · 파일 2개 · "))
    }

    @Test("하나라도 어기면 전체 거부 — 없는 파일 ID, 크기·SHA-256 불일치, 파일 ID를 가진 폴더 항목, 잘못된 루트 등")
    func rejectsViolations() {
        #expect(reason(Self.manifest { $0.entries[0].id = "nope" }) == "missing-file")
        #expect(reason(Self.manifest { $0.entries[0].id = nil }) == "missing-file")
        #expect(reason(Self.manifest { $0.entries[0].size = 13; $0.totalBytes = 16 }) == "size-mismatch")
        #expect(reason(Self.manifest { $0.entries[0].sha256 = String(repeating: "cd", count: 32) }) == "sha256-mismatch")
        #expect(reason(Self.manifest { $0.entries[2].id = "loose" }) == "dir-has-file")
        #expect(reason(Self.manifest { $0.roots = ["Project/Package"] }) == "bad-root")
        #expect(reason(Self.manifest { $0.roots = ["con"] }) == "bad-root")
        #expect(reason(Self.manifest { $0.roots = [] }) == "no-roots")
        #expect(reason(Self.manifest { $0.roots = ["Project_Package", "project_package"] }) == "root-case-duplicate")
        #expect(reason(Self.manifest { $0.entries[1].relativePath = "Other/docs/한글.txt" }) == "unknown-root")
        #expect(reason(Self.manifest { $0.entries[1].relativePath = "project_package/docs/한글.txt" }) == "unknown-root", "루트는 정확히 같아야 한다")
        #expect(reason(Self.manifest { $0.entries[0].relativePath = "Project_Package/../README.md" }) == "dot-dot")
        #expect(reason(Self.manifest { $0.entries[0].relativePath = "Project_Package/OTHER.md" }) == "file-name-mismatch")
        #expect(reason(Self.manifest { $0.entries[0].relativePath = "Project_Package" }) == "file-is-root")
        #expect(reason(Self.manifest { $0.totalBytes = 14 }) == "total-bytes-mismatch")
        #expect(reason(Self.manifest { $0.manifestVersion = 2 }) == "unsupported-manifest-version")
        #expect(reason(Self.manifest { $0.entries[1].id = "f0"; $0.entries[1].relativePath = "Project_Package/docs/README.md" }) == "duplicate-id")
        #expect(reason(Self.manifest { $0.entries[2].relativePath = "Project_Package/readme.md" }) == "case-insensitive-duplicate")
        #expect(reason(Self.manifest { $0.entries[2].relativePath = "Project_Package/README.md/x" }) == "file-is-parent")
        #expect(reason(Self.manifest { $0.entries[2].type = "link" }) == "bad-entry-type")
    }

    @Test("JSON 필드 이름은 계약과 같고, 없으면 키를 쓰지 않는다(LocalSend 본문 그대로)")
    func encodesContractKeys() throws {
        let info = BridgeRegisterDTO(alias: "A", version: "2.2", deviceModel: nil, deviceType: .desktop, fingerprint: "F", port: 1,
                                     protocol: "https", download: false)
        let plain = String(decoding: try BridgeJSON.encoder().encode(BridgePrepareUploadRequest(info: info, files: [:])), as: UTF8.self)
        #expect(!plain.contains("nbFolder"))
        let withFolder = String(decoding: try BridgeJSON.encoder().encode(BridgePrepareUploadRequest(info: info, files: Self.files(), nbFolder: Self.manifest())),
                                as: UTF8.self)
        for key in ["\"nbFolder\"", "\"manifestVersion\":1", "\"batchId\"", "\"roots\"", "\"entries\"", "\"relativePath\"", "\"totalBytes\":15",
                    "\"type\":\"dir\"", "\"type\":\"file\"", "\"modified\""] {
            #expect(withFolder.contains(key), "\(key)")
        }
        let decoded = try BridgeJSON.decoder().decode(BridgePrepareUploadRequest.self, from: Data(withFolder.utf8))
        #expect(decoded.nbFolder == Self.manifest())
        let offer = BridgePullOfferDTO(id: "1", senderAlias: "Mac", senderFingerprint: "F", files: [], state: "offered")
        #expect(!String(decoding: try BridgeJSON.encoder().encode(offer), as: UTF8.self).contains("folder"))

        let caps = String(decoding: try BridgeJSON.encoder().encode(BridgeCapabilitiesDTO.mac), as: UTF8.self)
        // v0.1.3 B11: 텍스트 메시지 능력 세 키(maxTextBytes · messageAck · textMessage)가 더해졌다 — 이전 구현은 모르는 키를 무시한다.
        #expect(caps == #"{"atomicCommit":true,"emptyDirectories":true,"folderManifest":1,"hashVerification":true,"maxTextBytes":1048576,"messageAck":true,"protocol":"notchbridge","resume":false,"textMessage":1,"version":1,"workspace":1}"#)
        let android = try BridgeJSON.decoder().decode(BridgeCapabilitiesDTO.self, from: Data(#"{"protocol":"notchbridge","version":1,"folderManifest":1,"emptyDirectories":false}"#.utf8))
        #expect(android.supportsFolders && !android.emptyDirectories && !android.atomicCommit)
        #expect(!(try BridgeJSON.decoder().decode(BridgeCapabilitiesDTO.self, from: Data("{}".utf8))).supportsFolders)
    }

    @Test("이전 기록(relativePath·folders 없음)도 그대로 읽힌다")
    func historyIsBackwardCompatible() throws {
        let old = #"[{"id":"7B0C3A55-7A3D-4E43-9C40-2D7E3B0D2E11","direction":"incoming","peerFingerprint":"F","peerAlias":"Galaxy","#
            + #""files":[{"fileName":"a.jpg","size":1,"mimeType":"image/jpeg"}],"state":"COMPLETED","retryCount":0,"bytesTransferred":1,"#
            + #""createdAt":0,"updatedAt":0}]"#
        let records = try BridgeJSON.decoder().decode([BridgeTransferRecord].self, from: Data(old.utf8))
        #expect(records.first?.files.first?.relativePath == nil && records.first?.folders == nil && records.first?.folderTitle == nil)
    }
}

// MARK: - 보내는 쪽 펼치기

@Suite("NotchBridge 폴더 — 보내기 전 펼치기")
struct BridgeFolderScanTests {

    @Test("링크는 따라가지 않고 건너뛰며 세고, 빈 폴더를 기록하고, .DS_Store는 빼며, 이름은 NFC")
    func scansWithoutFollowingLinks() throws {
        let root = TemporaryDirectory("bridge-folder-scan"); defer { root.remove() }
        let folder = try makePackage(in: root)
        let scan = try BridgeFolderScan.scan(folder: folder, rootName: "Pkg", budget: 100)
        #expect(Set(scan.files.map(\.relativePath)) == Set(expectedPackageFiles))
        #expect(scan.files.allSatisfy { bytes($0.relativePath) == bytes($0.relativePath.precomposedStringWithCanonicalMapping) })
        #expect(scan.skipped == 1 && scan.unreadable == 0 && scan.invalidNames == 0)
        #expect(scan.emptyDirectories == ["Pkg/docs/empty"])
        #expect(scan.rootIsValid)
    }

    @Test("계약 규칙에 맞지 않는 이름(con.txt·끝 점·:)은 빼고 세며, 루트 이름이 맞지 않으면 구조 없이 보낸다")
    func countsUnsupportedNames() throws {
        let root = TemporaryDirectory("bridge-folder-names"); defer { root.remove() }
        let folder = root.url.appendingPathComponent("Bad.", isDirectory: true)
        try write("a", folder.appendingPathComponent("ok.txt"))
        try write("b", folder.appendingPathComponent("con.txt"))
        try write("c", folder.appendingPathComponent("trail."))
        try write("d", folder.appendingPathComponent("a:b.txt"))
        let scan = try BridgeFolderScan.scan(folder: folder, rootName: "Bad.", budget: 100)
        #expect(!scan.rootIsValid)
        #expect(scan.files.map(\.relativePath) == ["Bad./ok.txt"])
        #expect(scan.invalidNames == 3)
    }

    @Test("파일 10,000개(예산) 초과는 거부, 취소하면 멈춘다, 빈 폴더만 있으면 루트가 빈 폴더")
    func budgetCancellationAndEmptyRoot() throws {
        let root = TemporaryDirectory("bridge-folder-budget"); defer { root.remove() }
        let folder = root.url.appendingPathComponent("Many", isDirectory: true)
        for index in 0..<5 { try write("\(index)", folder.appendingPathComponent("f\(index).txt")) }
        #expect(throws: BridgeFolderScanError.tooManyFiles) { try BridgeFolderScan.scan(folder: folder, rootName: "Many", budget: 4) }
        #expect(throws: BridgeFolderScanError.cancelled) { try BridgeFolderScan.scan(folder: folder, rootName: "Many", budget: 10, isCancelled: { true }) }
        let empty = root.url.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let scan = try BridgeFolderScan.scan(folder: empty, rootName: "Empty", budget: 10)
        #expect(scan.files.isEmpty && scan.emptyDirectories == ["Empty"])
    }

    @Test("항목이 없는 루트는 manifest에 넣지 않는다 — 빈 폴더를 못 만드는 상대에게 빈 폴더만 있는 루트, 항목이 없으면 nil")
    func omitsUnusedRoots() throws {
        var record = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "P", files: [
            BridgeTransferFile(fileName: "a.txt", size: 1, sha256: String(repeating: "0", count: 64), path: "/x/Full/a.txt", mimeType: "text/plain",
                               relativePath: "Full/a.txt"),
        ])
        record.folders = [BridgeTransferFolder(name: "Full", path: "/x/Full", fileCount: 1, totalBytes: 1, structureKept: nil),
                          BridgeTransferFolder(name: "Empty", path: "/x/Empty", fileCount: 0, totalBytes: 0, structureKept: nil, emptyDirectories: ["Empty"])]
        #expect(BridgeFolderSend.manifest(for: record, includeDirectories: false, modified: { _ in nil })?.roots == ["Full"])
        let withDirs = try #require(BridgeFolderSend.manifest(for: record, includeDirectories: true, modified: { _ in nil }))
        #expect(withDirs.roots == ["Full", "Empty"] && withDirs.entries.last == .directory(id: "d0", relativePath: "Empty"))
        record.folders?[0].structureKept = false
        #expect(BridgeFolderSend.manifest(for: record, includeDirectories: false, modified: { _ in nil }) == nil)
    }

    @Test("함께 보내는 폴더 이름이 대소문자만 같으면 루트를 (1)로 — 기록·manifest가 같은 이름을 쓴다")
    func dedupesRootNames() throws {
        let root = TemporaryDirectory("bridge-folder-dedupe"); defer { root.remove() }
        let a = root.url.appendingPathComponent("x/Photos", isDirectory: true)
        let b = root.url.appendingPathComponent("y/photos", isDirectory: true)
        try write("1", a.appendingPathComponent("1.jpg"))
        try write("2", b.appendingPathComponent("2.jpg"))
        var record = BridgeTransferRecord(direction: .outgoing, peerFingerprint: "F", peerAlias: "P", files: [])
        record.folders = [BridgeTransferFolder(name: "Photos", path: a.path, fileCount: nil, totalBytes: nil, structureKept: nil),
                          BridgeTransferFolder(name: "photos", path: b.path, fileCount: nil, totalBytes: nil, structureKept: nil)]
        try BridgeService.expandFolders(&record, isCancelled: { false })
        #expect(record.folders?.map(\.name) == ["Photos", "photos (1)"])
        #expect(record.files.compactMap(\.relativePath) == ["Photos/1.jpg", "photos (1)/2.jpg"])
        for (index, _) in record.files.enumerated() { record.files[index].sha256 = String(repeating: "0", count: 64) }
        let manifest = try #require(BridgeFolderSend.manifest(for: record, includeDirectories: true))
        #expect(manifest.roots == ["Photos", "photos (1)"] && manifest.totalBytes == 2)
        let dtos = Dictionary(uniqueKeysWithValues: record.files.enumerated().map { index, file in
            ("f\(index)", BridgeFileDTO(id: "f\(index)", fileName: file.fileName, size: file.size, fileType: file.mimeType,
                                        sha256: file.sha256, preview: nil, metadata: nil))
        })
        #expect(throws: Never.self) { try manifest.validate(files: dtos) }
    }
}

// MARK: - 루프백 Mac ↔ Mac

@Suite("NotchBridge 폴더 — Mac ↔ Mac 루프백", .serialized)
struct BridgeFolderLoopbackTests {

    private func pair(_ root: TemporaryDirectory, receiverCapabilities: BridgeCapabilitiesDTO? = .mac)
        async throws -> (receiver: BridgeService, receiverDelegate: FolderDelegate, sender: BridgeService, senderDelegate: FolderDelegate, device: BridgeDevice) {
        let (receiver, receiverDelegate) = folderService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce,
                                                         capabilities: receiverCapabilities)
        let (sender, senderDelegate) = folderService("sender", identity: BridgeFixtures.identityB, root: root)
        try receiver.start()
        try sender.start()
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))
        let device = try await sender.addDevice(host: "127.0.0.1", port: boundPort(receiver))
        sender.trust(device)
        return (receiver, receiverDelegate, sender, senderDelegate, device)
    }

    @Test("기능 협상: 신뢰와 무관하게 mTLS로 답하고, 기능을 끈 수신기는 404 → 미지원")
    func capabilitiesEndpoint() async throws {
        let root = TemporaryDirectory("bridge-folder-caps"); defer { root.remove() }
        let (receiver, _) = folderService("receiver", identity: BridgeFixtures.identityA, root: root)
        let (legacy, _) = folderService("legacy", identity: BridgeFixtures.identityA, root: root, capabilities: nil)
        try receiver.start(); defer { receiver.stop() }
        try legacy.start(); defer { legacy.stop() }
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        let caps = await client.capabilities(host: "127.0.0.1", port: boundPort(receiver), fingerprint: BridgeFixtures.identityA.fingerprint, timeout: 5)
        #expect(caps == .mac, "신뢰하지 않은 기기에도 답한다")
        #expect(await client.capabilities(host: "127.0.0.1", port: boundPort(legacy), fingerprint: BridgeFixtures.identityA.fingerprint, timeout: 5) == nil)
        #expect(await client.capabilities(host: "127.0.0.1", port: 1, fingerprint: BridgeFixtures.identityA.fingerprint, timeout: 2) == nil)
    }

    @Test("폴더 구조 유지: 중첩·한글(NFC)·빈 폴더·숨김 파일, 이미 있는 루트(대소문자 무시)는 (1), 폴더당 한 번 알림, 임시 트리 없음")
    func transfersFolderTree() async throws {
        let root = TemporaryDirectory("bridge-folder-e2e"); defer { root.remove() }
        let (receiver, receiverDelegate, sender, senderDelegate, device) = try await pair(root)
        defer { receiver.stop(); sender.stop() }
        let destination = dateFolder(root, "receiver")
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("pkg"), withIntermediateDirectories: true)   // 이미 있음(소문자)
        let folder = try makePackage(in: root)
        let loose = root.file("loose.txt")
        try write("loose", loose)

        let id = sender.send(files: [folder, loose], to: device)
        #expect(await until { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(await until { receiverDelegate.snapshot.transfers.first?.state == .completed })

        let committed = destination.appendingPathComponent("Pkg (1)", isDirectory: true)
        #expect(receiverDelegate.files.map(\.lastPathComponent).sorted() == ["Pkg (1)", "loose.txt"], "폴더는 루트로 한 번만 알린다")
        #expect(names(committed) == [".hidden", "README.md", "docs", "src", "자료"].sorted())
        #expect(names(committed.appendingPathComponent("docs/empty")).isEmpty)
        #expect(FileManager.default.fileExists(atPath: committed.appendingPathComponent("src/utils/parser.ts").path))
        #expect(!FileManager.default.fileExists(atPath: committed.appendingPathComponent("link.md").path), "링크는 보내지 않는다")
        #expect(!FileManager.default.fileExists(atPath: committed.appendingPathComponent(".DS_Store").path))
        let korean = try #require(names(committed.appendingPathComponent("자료")).first)
        // 선 위(manifest·기록)는 NFC 바이트. 디스크 이름은 macOS Foundation 경로 API가 NFD로 쓴다(낱개 수신 파일과 같음) — 정준 동치로 확인.
        #expect(korean == "한글 파일.txt")
        let receivedKorean = try #require(receiverDelegate.snapshot.transfers.first?.files.first { $0.relativePath?.hasSuffix(".txt") == true && $0.relativePath?.contains("자료") == true })
        #expect(bytes(receivedKorean.relativePath!) == bytes("Pkg/자료/한글 파일.txt".precomposedStringWithCanonicalMapping), "기록의 상대 경로는 NFC")
        #expect(try String(contentsOf: committed.appendingPathComponent("자료/\(korean)"), encoding: .utf8) == "한글 내용")
        #expect(names(destination).filter { $0.hasPrefix(BridgeFolderReceiver.tempPrefix) }.isEmpty, "임시 트리는 남지 않는다")
        #expect(names(destination).contains("loose.txt"))
        #expect(BridgeStaging.origin(of: committed) == "Folder sender", "폴더에도 수신 표시")

        let sent = try #require(senderDelegate.snapshot.transfers.first { $0.id == id })
        let sentFolder = try #require(sent.folders?.first)
        #expect(sentFolder.structureKept == true && sentFolder.fileCount == 4 && sentFolder.skipped == 1)
        #expect(sentFolder.emptyDirectories == ["Pkg/docs/empty"])
        #expect(Set(sent.files.compactMap(\.relativePath)) == Set(expectedPackageFiles))
        #expect(sent.folderNote == "링크·별칭 1개 건너뜀", "건너뛴 항목을 숨기지 않는다")

        let received = try #require(receiverDelegate.snapshot.transfers.first)
        let receivedFolder = try #require(received.folders?.first)
        #expect(receivedFolder.name == "Pkg" && receivedFolder.path == committed.path && receivedFolder.fileCount == 4)
        #expect(received.folderTitle?.hasPrefix("폴더 Pkg (1) · 파일 4개") == true)
        #expect(received.files.filter { $0.relativePath != nil }.allSatisfy { $0.path == nil }, "폴더 안 파일은 낱개 경로를 남기지 않는다")
        #expect(received.files.first { $0.relativePath == nil }?.path != nil)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("README.md").path), "원본 유지")
    }

    @Test("빈 폴더만 있는 루트 + 낱개 파일 — 폴더 파일이 없어도 세션이 끝날 때 빈 폴더를 반영한다")
    func commitsDirectoryOnlyManifest() async throws {
        let root = TemporaryDirectory("bridge-folder-dironly"); defer { root.remove() }
        let (receiver, receiverDelegate, sender, senderDelegate, device) = try await pair(root)
        defer { receiver.stop(); sender.stop() }
        let empty = root.url.appendingPathComponent("src/Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty.appendingPathComponent("inner"), withIntermediateDirectories: true)
        let loose = root.file("note.txt")
        try write("note", loose)
        let id = sender.send(files: [empty, loose], to: device)
        #expect(await until { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(await until { receiverDelegate.files.count == 2 })
        let destination = dateFolder(root, "receiver")
        #expect(names(destination) == ["Empty", "note.txt"])
        #expect(names(destination.appendingPathComponent("Empty")) == ["inner"])
        #expect(senderDelegate.snapshot.transfers.first { $0.id == id }?.folders?.first?.structureKept == true)
    }

    @Test("폴더 마지막 업로드의 응답 대기 = max(120초, 총 크기/20MB/s) + 항목당 50ms")
    func folderCommitTimeout() {
        #expect(BridgeClient.folderCommitTimeout(totalBytes: 0, entries: 0) == 120)
        #expect(abs(BridgeClient.folderCommitTimeout(totalBytes: 10_000_000_000, entries: 10_000) - (500 + 500)) < 0.001)
        #expect(abs(BridgeClient.folderCommitTimeout(totalBytes: 1_000, entries: 148) - (120 + 7.4)) < 0.001)
    }

    @Test("상대가 폴더 구조를 모르면(404) 구조 없이 파일만 보내고 그렇게 기록한다")
    func flattensForLegacyReceiver() async throws {
        let root = TemporaryDirectory("bridge-folder-flat"); defer { root.remove() }
        let (receiver, receiverDelegate, sender, senderDelegate, device) = try await pair(root, receiverCapabilities: nil)
        defer { receiver.stop(); sender.stop() }
        let folder = try makePackage(in: root)
        let id = sender.send(files: [folder], to: device)
        #expect(await until { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(await until { receiverDelegate.files.count == 4 })
        let destination = dateFolder(root, "receiver")
        #expect(!FileManager.default.fileExists(atPath: destination.appendingPathComponent("Pkg").path))
        #expect(Set(receiverDelegate.files.map(\.lastPathComponent)).count == 4)
        let sent = try #require(senderDelegate.snapshot.transfers.first { $0.id == id })
        #expect(sent.folders?.first?.structureKept == false)
        #expect(sent.folderNote?.hasPrefix("구조 없이 파일만") == true)
        #expect(receiverDelegate.snapshot.transfers.first?.folders == nil)
    }

    @Test("빈 폴더를 만들 수 없는 상대(emptyDirectories false)에게는 dir 항목을 보내지 않는다")
    func omitsDirectoriesWhenUnsupported() async throws {
        let root = TemporaryDirectory("bridge-folder-nodirs"); defer { root.remove() }
        var caps = BridgeCapabilitiesDTO.mac
        caps.emptyDirectories = false
        let (receiver, receiverDelegate, sender, senderDelegate, device) = try await pair(root, receiverCapabilities: caps)
        defer { receiver.stop(); sender.stop() }
        let folder = try makePackage(in: root)
        let id = sender.send(files: [folder], to: device)
        #expect(await until { senderDelegate.snapshot.transfers.first { $0.id == id }?.state == .completed })
        #expect(await until { receiverDelegate.files.count == 1 })
        let committed = dateFolder(root, "receiver").appendingPathComponent("Pkg")
        #expect(FileManager.default.fileExists(atPath: committed.appendingPathComponent("README.md").path))
        #expect(!FileManager.default.fileExists(atPath: committed.appendingPathComponent("docs").path), "빈 폴더는 만들지 않는다(dir 항목 없음)")
    }

    @Test("잘못된 manifest는 승인 창 없이 400 → 송신 측 PROTOCOL_INCOMPATIBLE, 기록·파일 없음")
    func rejectsInvalidManifestBeforePrompt() async throws {
        let root = TemporaryDirectory("bridge-folder-400"); defer { root.remove() }
        let (receiver, receiverDelegate) = folderService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        try receiver.start(); defer { receiver.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        let port = boundPort(receiver)
        client.pin(host: "127.0.0.1", port: port, fingerprint: BridgeFixtures.identityA.fingerprint)
        let manifest = BridgeFolderManifestTests.manifest { $0.entries[0].size = 99; $0.totalBytes = 102 }
        do {
            _ = try await client.prepareUpload(host: "127.0.0.1", port: port,
                                               request: BridgePrepareUploadRequest(info: Self.info, files: BridgeFolderManifestTests.files(), nbFolder: manifest))
            Issue.record("invalid manifest must be rejected")
        } catch let error as BridgeError {
            #expect(error.code == .protocolIncompatible)
            #expect(error.detail?.contains("invalid folder manifest: size-mismatch") == true)
        }
        #expect(receiverDelegate.snapshot.transfers.isEmpty && receiverDelegate.snapshot.pendingIncoming == nil)
    }

    static let info = BridgeRegisterDTO(alias: "Raw", version: "2.2", deviceModel: nil, deviceType: .desktop,
                                        fingerprint: BridgeFixtures.identityB.fingerprint, port: 1, protocol: "https", download: false)

    @Test("중간 실패(두 번째 파일 SHA-256 불일치) — 최종 폴더도 임시 트리도 남지 않는다")
    func failureMidwayLeavesNothing() async throws {
        let root = TemporaryDirectory("bridge-folder-fail"); defer { root.remove() }
        let (receiver, receiverDelegate) = folderService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce)
        try receiver.start(); defer { receiver.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        let port = boundPort(receiver)
        client.pin(host: "127.0.0.1", port: port, fingerprint: BridgeFixtures.identityA.fingerprint)

        let good = root.file("a.txt"), bad = root.file("b.txt")
        try write("first", good)
        try write("other", bad)
        let goodSHA = try BridgeChecksum.sha256(of: good)
        let wrongSHA = String(repeating: "0", count: 64)
        let files = ["f0": BridgeFileDTO(id: "f0", fileName: "a.txt", size: 5, fileType: "text/plain", sha256: goodSHA, preview: nil, metadata: nil),
                     "f1": BridgeFileDTO(id: "f1", fileName: "b.txt", size: 5, fileType: "text/plain", sha256: wrongSHA, preview: nil, metadata: nil)]
        let manifest = BridgeFolderManifestDTO(manifestVersion: 1, batchId: "../../escape", roots: ["Box"], entries: [
            .file(id: "f0", relativePath: "Box/a.txt", size: 5, modified: nil, sha256: goodSHA),
            .file(id: "f1", relativePath: "Box/sub/b.txt", size: 5, modified: nil, sha256: wrongSHA),
        ], totalBytes: 10)
        let accepted = try #require(try await client.prepareUpload(host: "127.0.0.1", port: port,
                                                                    request: BridgePrepareUploadRequest(info: Self.info, files: files, nbFolder: manifest)))
        let destination = dateFolder(root, "receiver")
        #expect(names(destination).contains { $0.hasPrefix(BridgeFolderReceiver.tempPrefix) }, "수락하면 임시 트리가 생긴다")
        #expect(!names(destination).contains { $0.contains("escape") }, "보낸 쪽 batchId는 경로에 쓰지 않는다")
        try await client.upload(host: "127.0.0.1", port: port, sessionId: accepted.sessionId, fileId: "f0", token: accepted.files["f0"]!, fileURL: good) { _ in }
        #expect(names(destination).filter { !$0.hasPrefix(".") }.isEmpty, "모든 파일이 확인되기 전에는 폴더가 나타나지 않는다")
        await #expect(throws: BridgeError.self) {
            try await client.upload(host: "127.0.0.1", port: port, sessionId: accepted.sessionId, fileId: "f1", token: accepted.files["f1"]!, fileURL: bad) { _ in }
        }
        #expect(await until { receiverDelegate.snapshot.transfers.first?.state == .failed })
        #expect(receiverDelegate.snapshot.transfers.first?.errorCode == .checksumMismatch)
        #expect(names(destination).isEmpty, "최종 폴더·임시 트리 모두 없다: \(names(destination))")
        #expect(receiverDelegate.files.isEmpty)
    }

    @Test("보낸 쪽이 멈추면 폴더 세션은 시간 초과로 끝나고 임시 트리를 지운다")
    func idleFolderSessionTimesOut() async throws {
        let root = TemporaryDirectory("bridge-folder-idle"); defer { root.remove() }
        let (receiver, receiverDelegate) = folderService("receiver", identity: BridgeFixtures.identityA, root: root, decision: .acceptOnce, idleTimeout: 1)
        try receiver.start(); defer { receiver.stop() }
        receiver.trust(BridgeDevice(fingerprint: BridgeFixtures.identityB.fingerprint, alias: "sender", address: "", port: 0, isTrusted: true))
        let client = BridgeClient(identity: BridgeFixtures.identityB); defer { client.invalidate() }
        let port = boundPort(receiver)
        client.pin(host: "127.0.0.1", port: port, fingerprint: BridgeFixtures.identityA.fingerprint)
        let sha = String(repeating: "1", count: 64)
        let files = ["f0": BridgeFileDTO(id: "f0", fileName: "a.txt", size: 1, fileType: "text/plain", sha256: sha, preview: nil, metadata: nil)]
        let manifest = BridgeFolderManifestDTO(manifestVersion: 1, batchId: "B", roots: ["Box"],
                                               entries: [.file(id: "f0", relativePath: "Box/a.txt", size: 1, modified: nil, sha256: sha)], totalBytes: 1)
        _ = try #require(try await client.prepareUpload(host: "127.0.0.1", port: port,
                                                        request: BridgePrepareUploadRequest(info: Self.info, files: files, nbFolder: manifest)))
        #expect(await until(10) { receiverDelegate.snapshot.transfers.first?.state == .failed })
        #expect(receiverDelegate.snapshot.transfers.first?.errorCode == .transferInterrupted)
        #expect(names(dateFolder(root, "receiver")).isEmpty)
    }

    @Test("시작할 때 남은 임시 트리(자기 접두사만)를 지운다")
    func startupRemovesLeftovers() throws {
        let root = TemporaryDirectory("bridge-folder-leftover"); defer { root.remove() }
        let destination = dateFolder(root, "receiver")
        let leftover = destination.appendingPathComponent(BridgeFolderReceiver.tempPrefix + "OLD/Box")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try write("keep", destination.appendingPathComponent("keep.txt"))
        try write("keep", destination.appendingPathComponent(".other-hidden"))
        // 이전 빌드 위치(`<루트>/<날짜>/`)에 남은 임시 트리도 지운다.
        let legacy = root.url.appendingPathComponent("receiver-tray/2026-01-01", isDirectory: true)
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent(BridgeFolderReceiver.tempPrefix + "OLD2/Box"), withIntermediateDirectories: true)
        try write("keep", legacy.appendingPathComponent("old.txt"))
        let (receiver, _) = folderService("receiver", identity: BridgeFixtures.identityA, root: root)
        try receiver.start(); defer { receiver.stop() }
        #expect(names(destination) == [".other-hidden", "keep.txt"])
        #expect(names(legacy) == ["old.txt"])
    }
}

// MARK: - 가져가기(Mac → Windows)

private func pullCall(_ service: BridgeService, _ method: String, _ route: String, query: [String: String] = [:],
                      body: Data = Data(), from fingerprint: String) async -> BridgeHTTPResponse {
    let request = BridgeHTTPRequest(method: method, path: BridgePullConstants.prefix + route, query: query, headers: [:],
                                    contentLength: Int64(body.count))
    return await withCheckedContinuation { continuation in
        service.handle(request, body: body, peer: BridgePeer(address: "127.0.0.1", fingerprint: fingerprint)) { continuation.resume(returning: $0) }
    }
}

@Suite("NotchBridge 폴더 — 가져가기 제안", .serialized)
struct BridgeFolderPullTests {
    static let windows = BridgeFixtures.identityB.fingerprint

    private func offers(_ service: BridgeService, caps: String?) async throws -> [BridgePullOfferDTO] {
        let response = await pullCall(service, "GET", "", query: caps.map { ["caps": $0] } ?? [:], from: Self.windows)
        #expect(response.status == 200)
        return try JSONDecoder().decode(BridgePullInboxDTO.self, from: response.body).offers
    }

    @Test("caps=folder1로 확인한 기기에만 folder를 넣고, 아니면 펼쳐서 제안하고 기록에 남긴다")
    func offerIncludesFolderOnlyWithCapability() async throws {
        let root = TemporaryDirectory("bridge-folder-pull"); defer { root.remove() }
        let (service, delegate) = folderService("mac", identity: BridgeFixtures.identityA, root: root)
        try service.start(); defer { service.stop() }
        let windows = BridgeDevice(fingerprint: Self.windows, alias: "Windows", address: "", port: 0, isTrusted: true)
        service.trust(windows)
        let folder = try makePackage(in: root)

        _ = try await offers(service, caps: "folder1")
        #expect(service.pullClientSupportsFolders(Self.windows))
        let withFolder = service.send(files: [folder], to: windows)
        #expect(await until { delegate.snapshot.transfers.first { $0.id == withFolder }?.state == .waitingForApproval })
        let offer = try #require(try await offers(service, caps: "folder1").first { $0.id == withFolder.uuidString })
        let manifest = try #require(offer.folder)
        #expect(manifest.roots == ["Pkg"] && manifest.batchId == withFolder.uuidString)
        #expect(Set(manifest.entries.filter { $0.type == "file" }.map(\.relativePath)) == Set(expectedPackageFiles))
        #expect(manifest.entries.contains { $0.type == "dir" && $0.relativePath == "Pkg/docs/empty" })
        #expect(Set(manifest.entries.compactMap { $0.type == "file" ? $0.id : nil }) == Set(offer.files.map(\.id)))
        let pullFiles = Dictionary(uniqueKeysWithValues: offer.files.map {
            ($0.id, BridgeFileDTO(id: $0.id, fileName: $0.fileName, size: $0.size, fileType: $0.fileType, sha256: $0.sha256, preview: nil, metadata: nil))
        })
        #expect(throws: Never.self) { try manifest.validate(files: pullFiles) }
        #expect(delegate.snapshot.transfers.first { $0.id == withFolder }?.folders?.first?.structureKept == true)
        service.cancel(transferID: withFolder)

        _ = try await offers(service, caps: nil)
        #expect(!service.pullClientSupportsFolders(Self.windows), "마지막 확인 기준 — caps가 없으면 다시 미지원")
        let flat = service.send(files: [folder], to: windows)
        #expect(await until { delegate.snapshot.transfers.first { $0.id == flat }?.state == .waitingForApproval })
        let flatOffer = try #require(try await offers(service, caps: nil).first { $0.id == flat.uuidString })
        #expect(flatOffer.folder == nil && flatOffer.files.count == 4)
        let record = try #require(delegate.snapshot.transfers.first { $0.id == flat })
        #expect(record.folders?.first?.structureKept == false && record.folderNote?.hasPrefix("구조 없이 파일만") == true)
        service.cancel(transferID: flat)
    }
}

// MARK: - 파일 트레이 저장 구조(v0.1.3 B6)

@Suite("TrayLayout — 선반과 받은 파일 분리")
struct TrayLayoutTests {
    @Test("받은 파일 위치·예약 이름(NFD도 같음)·받은 파일 판정·날짜 폴더 이름은 이전 포맷터와 같다")
    func layoutRules() {
        let root = URL(fileURLWithPath: "/tmp/tray-root", isDirectory: true)
        let day = Date(timeIntervalSince1970: 1_794_800_000)
        let legacy = DateFormatter(); legacy.dateFormat = "yyyy-MM-dd"
        #expect(TrayLayout.dateFolderName(for: day) == legacy.string(from: day))
        #expect(TrayLayout.shelfDirectory(root: root, date: day).path == "/tmp/tray-root/\(legacy.string(from: day))")
        #expect(TrayLayout.receivedDirectory(root: root, date: day).path == "/tmp/tray-root/받은 파일/\(legacy.string(from: day))")
        #expect(TrayLayout.isReceivedFolderName("받은 파일".decomposedStringWithCanonicalMapping))
        #expect(!TrayLayout.isReceivedFolderName("2026-11-17"))
        let received = root.appendingPathComponent("받은 파일/2026-11-17/a.txt")
        let shelf = root.appendingPathComponent("2026-11-17/a.txt")
        #expect(TrayLayout.isInsideReceived(received, root: root))
        #expect(!TrayLayout.isInsideReceived(shelf, root: root))
        #expect(!TrayLayout.isInsideReceived(root.appendingPathComponent("받은 파일"), root: root), "the folder itself is not an item")
        #expect(!TrayLayout.isInsideReceived(URL(fileURLWithPath: "/other/받은 파일/x/a.txt"), root: root))
        #expect(TrayLayout.isReceived(received, root: root, origin: nil))
        #expect(TrayLayout.isReceived(shelf, root: root, origin: "Galaxy"), "legacy received files in date folders keep their origin mark")
        #expect(!TrayLayout.isReceived(shelf, root: root, origin: nil))
    }

    @Test("날짜 폴더 기준 유입 시각은 받은 파일 폴더 아래 날짜도 읽는다")
    func folderDateUnderReceived() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let root = "/tmp/tray-root"
        let expected = calendar.date(from: DateComponents(year: 2026, month: 11, day: 17))
        #expect(ArchiveInboxEntry.folderDate(of: "/tmp/tray-root/2026-11-17/a.txt", root: root, calendar: calendar) == expected)
        #expect(ArchiveInboxEntry.folderDate(of: "/tmp/tray-root/받은 파일/2026-11-17/a.txt", root: root, calendar: calendar) == expected)
        #expect(ArchiveInboxEntry.folderDate(of: "/tmp/tray-root/기타/2026-11-17/a.txt", root: root, calendar: calendar) == nil)
    }

    @Test("시작 정리: 받은 파일 날짜 폴더 안의 임시 트리를 지운다(자기 접두사만)")
    func cleanupUnderReceived() throws {
        let root = TemporaryDirectory("tray-layout-cleanup"); defer { root.remove() }
        let day = TrayLayout.receivedDirectory(root: root.url)
        try FileManager.default.createDirectory(at: day.appendingPathComponent(BridgeFolderReceiver.tempPrefix + "X/Box"), withIntermediateDirectories: true)
        try "k".write(to: day.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        BridgeFolderReceiver.cleanupLeftovers(in: root.url)
        #expect(names(day) == ["keep.txt"])
    }
}
