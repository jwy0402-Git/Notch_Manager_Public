import CryptoKit
import Foundation

// MARK: - 외장 매체의 매니페스트(기준 기록)
//
// `BackupMetadata/backup_manifest.json`(+ `.bak`, 쓰는 중 `.new`): 객체 색인·세대 목록·모음·정리 이력. 쓸 때마다 sequence +1, 자기 checksum.
// `BackupMetadata/generations/<순번>.json`: 세대별 논리 항목 — 확정 뒤 바꾸지 않는다.
// 읽기는 세 후보(현재·.bak·.new) 중 checksum이 맞는 것 가운데 sequence가 가장 큰 것(쓰는 도중 끊겨도 마지막 완전한 상태).

nonisolated enum BackupManifestStore {
    static func metadataURL(_ root: URL) -> URL { root.appendingPathComponent(BackupLayout.metadataFolder, isDirectory: true) }
    static func manifestURL(_ root: URL) -> URL { metadataURL(root).appendingPathComponent(BackupLayout.manifestFile) }
    static func generationsURL(_ root: URL) -> URL { metadataURL(root).appendingPathComponent(BackupLayout.generationsFolder, isDirectory: true) }
    static func historyURL(_ root: URL) -> URL { metadataURL(root).appendingPathComponent(BackupLayout.historyFolder, isDirectory: true) }
    static func generationURL(_ root: URL, sequence: Int) -> URL {
        generationsURL(root).appendingPathComponent(String(format: "%06d.json", sequence))
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    static func empty(rootID: String, now: Date = Date()) -> BackupManifest {
        BackupManifest(schemaVersion: BackupLayout.schemaVersion, backupRootID: rootID, sequence: 0, writtenAt: now, generations: [],
                       objects: [:], collections: [], cleanups: [], checksum: "")
    }

    /// checksum 칸을 비운 JSON의 SHA-256.
    static func checksum(of manifest: BackupManifest) throws -> String {
        var copy = manifest
        copy.checksum = ""
        let data = try encoder.encode(copy)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isValid(_ manifest: BackupManifest) -> Bool {
        (try? checksum(of: manifest)) == manifest.checksum && manifest.schemaVersion <= BackupLayout.schemaVersion
    }

    nonisolated struct LoadResult: Sendable {
        var manifest: BackupManifest
        /// 현재 파일이 아니라 .bak/.new에서 읽었다(쓰는 중 끊김을 복구함).
        var recoveredFrom: String?
    }

    /// 매니페스트가 없으면 nil(관리 안 된 폴더이거나 첫 백업 전). 모든 후보가 깨졌으면 manifestInvalid.
    static func load(root: URL) throws -> LoadResult? {
        let base = manifestURL(root)
        let candidates = [("", base), (".bak", base.appendingPathExtension("bak")), (".new", base.appendingPathExtension("new"))]
        var found = false
        var best: (String, BackupManifest)?
        for (tag, url) in candidates {
            guard let data = try? Data(contentsOf: url) else { continue }
            found = true
            guard let m = try? decoder.decode(BackupManifest.self, from: data), isValid(m) else { continue }
            if best == nil || m.sequence > best!.1.sequence { best = (tag, m) }
        }
        guard let best else {
            if found { throw BackupError.manifestInvalid("매니페스트가 모두 손상되었습니다 — 백업 파일은 그대로이며 다시 검증이 필요합니다") }
            return nil
        }
        return LoadResult(manifest: best.1, recoveredFrom: best.0.isEmpty ? nil : best.0)
    }

    /// sequence를 올리고 checksum을 넣어 쓴다: `.new` 동기화 → 현재를 `.bak`으로 → `.new`를 제자리로.
    @discardableResult
    static func save(_ manifest: BackupManifest, root: URL, now: Date = Date(), faults: BackupFaults = .none) throws -> BackupManifest {
        var m = manifest
        m.sequence += 1
        m.writtenAt = now
        m.checksum = try checksum(of: m)
        let data = try encoder.encode(m)
        let base = manifestURL(root)
        let new = base.appendingPathExtension("new")
        let bak = base.appendingPathExtension("bak")
        let fm = FileManager.default
        try faults.check(.beforeManifestWrite)
        try BackupFileIO.writeSmallFile(data, to: new)
        if fm.fileExists(atPath: base.path) {
            if fm.fileExists(atPath: bak.path) { try fm.removeItem(at: bak) }
            guard rename(base.path, bak.path) == 0 else { throw BackupError.io("매니페스트 보관본을 만들지 못했습니다(errno \(errno))") }
        }
        guard rename(new.path, base.path) == 0 else { throw BackupError.io("매니페스트를 확정하지 못했습니다(errno \(errno))") }
        try faults.check(.afterManifestWrite)
        return m
    }

    // MARK: 세대 파일(불변)

    static func saveGeneration(_ generation: BackupGenerationFile, root: URL) throws {
        try BackupFileIO.writeSmallFile(try encoder.encode(generation), to: generationURL(root, sequence: generation.sequence), exclusive: true)
    }

    static func loadGeneration(root: URL, sequence: Int) throws -> BackupGenerationFile {
        let data = try Data(contentsOf: generationURL(root, sequence: sequence))
        return try decoder.decode(BackupGenerationFile.self, from: data)
    }

    /// 매니페스트에 적힌 세대를 모두 읽는다(없는 파일은 오류 목록으로).
    static func loadGenerations(root: URL, manifest: BackupManifest) -> (generations: [BackupGenerationFile], missing: [Int]) {
        var out: [BackupGenerationFile] = []
        var missing: [Int] = []
        for g in manifest.generations.sorted(by: { $0.sequence < $1.sequence }) {
            if let file = try? loadGeneration(root: root, sequence: g.sequence) { out.append(file) } else { missing.append(g.sequence) }
        }
        return (out, missing)
    }

    /// 객체 id → 그 객체를 가리키는 세대 순번들.
    static func references(in generations: [BackupGenerationFile]) -> [String: [Int]] {
        var refs: [String: [Int]] = [:]
        for g in generations { for e in g.entries { refs[e.objectID, default: []].append(g.sequence) } }
        return refs
    }
}
