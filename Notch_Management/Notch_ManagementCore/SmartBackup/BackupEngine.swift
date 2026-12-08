import Foundation

// MARK: - 증분 백업 엔진(지시서 §8) — 계획 · 실행 · 복구 · 검증
//
// 원본은 읽기만 한다. 대상에서 덮어쓰지 않는다: 매니페스트가 아는 이전 버전은 `Versions/`로 밀어내고, 모르는 파일은 건드리지 않고 새 이름.
// 원본 삭제는 대상에 전파하지 않는다(이전 세대가 계속 가리킨다). 확정 전 다시 읽어 SHA-256을 비교하고, 확정은 저널(의도 → 이름 바꾸기 → 확정)로 남긴다.

nonisolated enum BackupPlanAction: Codable, Hashable, Sendable {
    /// 바뀌지 않았고 대상 사본이 그대로 — 다시 복사하지 않는다.
    case reuse(objectID: String)
    /// 새 파일.
    case copyNew
    /// 원본이 바뀜 — 내용이 다르면 이전 객체를 `Versions/`로 밀어내고 새로 복사(내용이 같으면 그대로 재사용).
    case copyChanged(previousObjectID: String)
    /// 대상 사본이 없거나(또는 기록과 다르게) 사라짐 — 새로 검증된 사본으로 복구.
    case repairMissing(previousObjectID: String)
    /// 이 대상에 둘 수 없음(파일 크기 한도 등).
    case skipped(reason: String)
}

nonisolated struct BackupPlanItem: Codable, Hashable, Sendable {
    var item: BackupSourceItem
    var action: BackupPlanAction
    var bytesToWrite: Int64 {
        switch action { case .copyNew, .copyChanged, .repairMissing: return item.fingerprint.size; default: return 0 }
    }
}

nonisolated struct BackupPlan: Codable, Hashable, Sendable {
    var snapshot: BackupSourceSnapshot
    var items: [BackupPlanItem]
    var latestSequence: Int
    var bytesToWrite: Int64
    var availableBytes: Int64?
    /// 실행을 막는 문제(공간 부족·대상 오프라인 등) — 비어 있어야 실행할 수 있다.
    var blockingProblems: [String]
    var newCount: Int { items.filter { if case .copyNew = $0.action { return true }; return false }.count }
    var changedCount: Int { items.filter { if case .copyChanged = $0.action { return true }; return false }.count }
    var reuseCount: Int { items.filter { if case .reuse = $0.action { return true }; return false }.count }
    var repairCount: Int { items.filter { if case .repairMissing = $0.action { return true }; return false }.count }
    var skippedCount: Int { items.filter { if case .skipped = $0.action { return true }; return false }.count }
}

nonisolated struct BackupRunResult: Codable, Hashable, Sendable {
    var sessionID: String
    var state: BackupJobState
    var generationSequence: Int?
    var copied: Int
    var reused: Int
    var verified: Int
    var failed: [BackupFailure]
    var bytesWritten: Int64
    var displaced: Int
    var renamedForCollision: Int
    /// F_FULLFSYNC 대신 fsync를 쓴 파일 수(fskit 볼륨 등).
    var fsyncFallbacks: Int
}

nonisolated struct BackupFailure: Codable, Hashable, Sendable {
    var logicalPath: String
    var reason: String
}

nonisolated struct BackupProgress: Sendable {
    var phase: BackupJobState
    var filesDone: Int
    var filesTotal: Int
    var bytesDone: Int64
    var bytesTotal: Int64
    var current: String?
}

nonisolated struct BackupEngine: Sendable {
    let root: URL
    let backupRootID: String
    var maxFileSize: Int64? = nil
    var faults: BackupFaults = .none
    var now: @Sendable () -> Date = { Date() }
    /// 공간 여유(이동기와 같은 64MB).
    static let spaceMargin: Int64 = 64 << 20

    // MARK: 계획

    func plan(snapshot: BackupSourceSnapshot) throws -> BackupPlan {
        try checkRoot()
        let manifest = try BackupManifestStore.load(root: root)?.manifest
        let latestByPath = manifest.map { Self.latestEntries(root: root, manifest: $0) } ?? [:]
        let latestSequence = manifest?.generations.map(\.sequence).max() ?? 0
        let fm = FileManager.default
        var items: [BackupPlanItem] = []
        for item in snapshot.items {
            if let limit = maxFileSize, item.fingerprint.size > limit {
                items.append(BackupPlanItem(item: item, action: .skipped(reason: "too-large-for-destination")))
                continue
            }
            guard let previous = latestByPath[item.logicalPath], let object = manifest?.objects[previous.objectID] else {
                items.append(BackupPlanItem(item: item, action: .copyNew))
                continue
            }
            let destination = root.appendingPathComponent(object.physicalPath)
            let destinationIntact = object.state == .present && (try? fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value == object.size
            if !destinationIntact {
                items.append(BackupPlanItem(item: item, action: .repairMissing(previousObjectID: object.objectID)))
            } else if previous.source == item.fingerprint && previous.sourcePath == item.sourcePath {
                items.append(BackupPlanItem(item: item, action: .reuse(objectID: object.objectID)))
            } else {
                items.append(BackupPlanItem(item: item, action: .copyChanged(previousObjectID: object.objectID)))
            }
        }
        let bytes = items.reduce(Int64(0)) { $0 + $1.bytesToWrite }
        let available = BackupFileIO.freeSpace(at: root)
        var problems: [String] = []
        if let available, bytes + Self.spaceMargin > available {
            problems.append("저장 공간이 부족합니다 — 필요 \(bytes + Self.spaceMargin)바이트, 남은 공간 \(available)바이트")
        }
        return BackupPlan(snapshot: snapshot, items: items, latestSequence: latestSequence, bytesToWrite: bytes, availableBytes: available, blockingProblems: problems)
    }

    /// 논리 경로마다 가장 최근 항목 — 모든 세대를 오래된 순으로 겹쳐 쓴다. 취소·중단으로 생긴 일부 세대(complete=false)가
    /// 그 세대에 없는 항목을 "새 파일"로 보이게 하지 않는다(지시서 §15.4 — 검증된 항목은 다시 복사하지 않음).
    static func latestEntries(root: URL, manifest: BackupManifest) -> [String: BackupGenerationEntry] {
        var out: [String: BackupGenerationEntry] = [:]
        for generation in BackupManifestStore.loadGenerations(root: root, manifest: manifest).generations {
            for entry in generation.entries { out[entry.logicalPath] = entry }
        }
        return out
    }

    /// 루트 id 파일이 있고 이 엔진의 루트 id와 같아야 한다(이름이 같은 다른 매체에 쓰지 않는다).
    func checkRoot() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { throw BackupError.destinationOffline }
        let url = BackupManifestStore.metadataURL(root).appendingPathComponent(BackupLayout.rootIdentityFile)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url), let identity = try? decoder.decode(BackupRootIdentity.self, from: data) else {
            throw BackupError.identityMismatch(expected: backupRootID, found: nil)
        }
        guard identity.backupRootID == backupRootID else { throw BackupError.identityMismatch(expected: backupRootID, found: identity.backupRootID) }
    }

    // MARK: 실행

    func run(_ plan: BackupPlan, sessionID: String, profile: BackupProfile?, progress: @escaping (BackupProgress) -> Void = { _ in },
             cancelled: @escaping () -> Bool = { false }) throws -> BackupRunResult {
        try checkRoot()
        guard BackupJournal.pending(root: root).isEmpty else {
            throw BackupError.manifestInvalid("끝나지 않은 이전 작업이 있습니다 — 먼저 복구가 필요합니다")
        }
        guard plan.blockingProblems.isEmpty else { throw BackupError.insufficientSpace(needed: plan.bytesToWrite, available: plan.availableBytes ?? 0) }
        var manifest = try BackupManifestStore.load(root: root)?.manifest ?? BackupManifestStore.empty(rootID: backupRootID, now: now())
        let objectsAtStart = manifest.objects
        let sequence = (manifest.generations.map(\.sequence).max() ?? 0) + 1
        let journal = try BackupJournal(root: root, sessionID: sessionID)
        try journal.append(BackupJournalLine(kind: .begin, at: now(), sessionID: sessionID, generationSequence: sequence, profileID: profile?.id,
                                             profileRevision: profile?.revision, profileName: profile?.name, collections: plan.snapshot.collections,
                                             emptyDirectories: plan.snapshot.emptyDirectories))
        var result = BackupRunResult(sessionID: sessionID, state: .copying, generationSequence: nil, copied: 0, reused: 0, verified: 0, failed: [],
                                     bytesWritten: 0, displaced: 0, renamedForCollision: 0, fsyncFallbacks: 0)
        var entries: [BackupGenerationEntry] = []
        var objectsByPhysical: [String: String] = [:]
        // 자리를 차지한 추적 객체(정상·손상)는 덮어쓰지 않고 Versions/로 밀어낸다 — 손상된 사본도 그대로 남긴다.
        for (id, o) in manifest.objects where o.state == .present || o.state == .corrupted { objectsByPhysical[BackupPathKey.fold(o.physicalPath)] = id }
        let total = plan.items.count
        let bytesTotal = plan.bytesToWrite
        var bytesDone: Int64 = 0
        var interruptedError: Error?

        for (index, planned) in plan.items.enumerated() {
            if cancelled() { result.state = .cancelled; break }
            progress(BackupProgress(phase: .copying, filesDone: index, filesTotal: total, bytesDone: bytesDone, bytesTotal: bytesTotal, current: planned.item.logicalPath))
            let item = planned.item
            do {
                switch planned.action {
                case .skipped(let reason):
                    result.failed.append(BackupFailure(logicalPath: item.logicalPath, reason: reason))
                case .reuse(let objectID):
                    let entry = makeEntry(item, objectID: objectID, originalName: nil)
                    entries.append(entry)
                    try journal.append(BackupJournalLine(kind: .reuse, at: now(), entry: entry), durable: false)
                    result.reused += 1
                case .copyNew, .copyChanged, .repairMissing:
                    let previous: BackupObject? = {
                        switch planned.action {
                        case .copyChanged(let id), .repairMissing(let id): return manifest.objects[id]
                        default: return nil
                        }
                    }()
                    let outcome = try copyOne(item, previous: previous, sequence: sequence, manifest: &manifest, objectsByPhysical: &objectsByPhysical,
                                              journal: journal, cancelled: cancelled) { written in
                        progress(BackupProgress(phase: .copying, filesDone: index, filesTotal: total, bytesDone: bytesDone + written, bytesTotal: bytesTotal, current: item.logicalPath))
                    }
                    entries.append(outcome.entry)
                    bytesDone += item.fingerprint.size
                    if outcome.copied {
                        result.copied += 1
                        result.verified += 1
                        result.bytesWritten += outcome.bytes
                    } else {
                        result.reused += 1
                    }
                    if outcome.displaced { result.displaced += 1 }
                    if outcome.renamed { result.renamedForCollision += 1 }
                    if !outcome.fullFsync && outcome.copied { result.fsyncFallbacks += 1 }
                }
            } catch BackupError.cancelled {
                result.state = .cancelled
                break
            } catch let crash as BackupSimulatedCrash {
                throw crash
            } catch {
                // 매체가 사라졌으면 더 쓰지 않고 중단(INTERRUPTED) — 복구는 다시 연결했을 때 저널로.
                if !FileManager.default.fileExists(atPath: BackupManifestStore.metadataURL(root).path) {
                    interruptedError = error
                    break
                }
                result.failed.append(BackupFailure(logicalPath: item.logicalPath, reason: Self.describe(error)))
                try? journal.append(BackupJournalLine(kind: .itemFailed, at: now(), targetPath: item.logicalPath, reason: Self.describe(error)), durable: false)
            }
        }
        // 수정(B7 파일시스템 시험): 마지막 항목 뒤(세대 확정 전)에 분리돼도 확정하지 않고 INTERRUPTED — 복구는 다시 연결했을 때 저널로.
        if interruptedError != nil || !FileManager.default.fileExists(atPath: BackupManifestStore.metadataURL(root).path) {
            result.state = .interrupted
            return result
        }
        // 세대·매니페스트 확정(취소·일부 실패여도 지금까지 확정된 항목으로 — complete=false). 항목이 하나도 없으면 빈 세대를 만들지 않는다.
        result.state = result.state == .cancelled ? .cancelled : (result.failed.isEmpty ? .completed : .partial)
        if entries.isEmpty && result.state != .completed {
            // 세대는 만들지 않지만, 밀어낸 이전 버전 등 객체 색인이 바뀌었으면 매니페스트는 저장한다(실제 위치와 기록 일치 — 규칙 9).
            if manifest.objects != objectsAtStart {
                try checkRoot()
                manifest = try BackupManifestStore.save(manifest, root: root, now: now(), faults: faults)
            }
            try journal.append(BackupJournalLine(kind: .finish, at: now(), reason: "nothing-committed", state: result.state))
            return result
        }
        progress(BackupProgress(phase: .committing, filesDone: total, filesTotal: total, bytesDone: bytesDone, bytesTotal: bytesTotal, current: nil))
        try commitGeneration(entries: entries, sequence: sequence, sessionID: sessionID, profile: profile, collections: plan.snapshot.collections,
                             emptyDirectories: plan.snapshot.emptyDirectories, complete: result.state == .completed, manifest: &manifest)
        try journal.append(BackupJournalLine(kind: .finish, at: now(), state: result.state))
        result.generationSequence = sequence
        return result
    }

    private struct CopyOutcome {
        var entry: BackupGenerationEntry
        var copied: Bool
        var bytes: Int64
        var displaced: Bool
        var renamed: Bool
        var fullFsync: Bool
    }

    private func makeEntry(_ item: BackupSourceItem, objectID: String, originalName: String?) -> BackupGenerationEntry {
        BackupGenerationEntry(entryID: UUID().uuidString, logicalPath: item.logicalPath, objectID: objectID, sourceRecordID: item.sourceRecordID,
                              sourceType: item.sourceType, collectionIDs: item.collectionIDs, originalName: originalName, sourcePath: item.sourcePath,
                              source: item.fingerprint)
    }

    /// 파일 하나: 임시 파일에 복사·SHA-256 → 원본이 그동안 바뀌지 않았는지 → 다시 읽어 비교 → (같은 내용이면 재사용) → 자리 비우기 → 확정.
    private func copyOne(_ item: BackupSourceItem, previous: BackupObject?, sequence: Int, manifest: inout BackupManifest,
                         objectsByPhysical: inout [String: String], journal: BackupJournal, cancelled: @escaping () -> Bool,
                         progress: @escaping (Int64) -> Void) throws -> CopyOutcome {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: item.sourcePath)
        guard let before = BackupFileIO.fingerprint(of: source) else { throw BackupError.sourceChanged(path: item.sourcePath) }
        if let limit = maxFileSize, before.size > limit { throw BackupError.fileTooLarge(path: item.sourcePath, limit: limit) }
        let target = root.appendingPathComponent(item.logicalPath)
        let dir = target.deletingLastPathComponent()
        // 수정(B7 파일시스템 시험): 파일 사이에서 매체가 분리되면 아래 createDirectory(중간 폴더 포함)가 부트 볼륨에 남은 빈 마운트 폴더 안에
        // 백업 루트 경로를 새로 만들고 임시 파일(64MB 전체)을 부트 디스크에 썼다. 파일마다 루트(BackupMetadata)가 아직 있는지 먼저 확인한다.
        guard fm.fileExists(atPath: BackupManifestStore.metadataURL(root).path) else { throw BackupError.destinationOffline }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try faults.check(.beforeTempCreate)
        let temp = dir.appendingPathComponent("\(BackupLayout.tempPrefix)\(UUID().uuidString).part")
        let copy = try BackupFileIO.copyStreaming(from: source, to: temp, progress: progress, cancelled: cancelled)
        do {
            try faults.check(.afterStreamCopy)
            guard BackupFileIO.fingerprint(of: source) == before else { throw BackupError.sourceChanged(path: item.sourcePath) }
            try faults.check(.afterSync)
            let reread = try BackupFileIO.sha256(of: temp, cancelled: cancelled)
            guard reread == copy.sha256 else { throw BackupError.checksumMismatch(path: item.logicalPath) }
            try faults.check(.afterReread)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        // 내용이 그대로면(수정 시각만 바뀜 등) 이전 객체를 다시 쓴다 — 단 대상 사본이 온전할 때만.
        if let previous, previous.sha256 == copy.sha256, previous.state == .present,
           (try? fm.attributesOfItem(atPath: root.appendingPathComponent(previous.physicalPath).path)[.size] as? NSNumber)?.int64Value == previous.size {
            try? fm.removeItem(at: temp)
            let entry = makeEntry(item, objectID: previous.objectID, originalName: nil)
            try journal.append(BackupJournalLine(kind: .reuse, at: now(), entry: entry), durable: false)
            return CopyOutcome(entry: entry, copied: false, bytes: 0, displaced: false, renamed: false, fullFsync: copy.fullFsync)
        }
        // 자리 비우기: 매니페스트가 아는 객체면 `Versions/`로, 모르는 파일이면 새 이름(덮어쓰지 않음).
        var finalURL = target
        var displaced = false
        var renamed = false
        var originalName: String?
        if fm.fileExists(atPath: target.path) {
            if let occupantID = objectsByPhysical[BackupPathKey.fold(item.logicalPath)], var occupant = manifest.objects[occupantID] {
                let versionsDir = "\(BackupLayout.versionsFolder)/\(String(format: "%06d", max(1, sequence - 1)))_\(Self.dayStamp(now()))"
                var destination = "\(versionsDir)/\(occupant.physicalPath)"
                var n = 1
                while fm.fileExists(atPath: root.appendingPathComponent(destination).path) {
                    destination = "\(versionsDir)/\(Self.numbered(occupant.physicalPath, n))"
                    n += 1
                }
                try journal.append(BackupJournalLine(kind: .displaceIntent, at: now(), displacedObjectID: occupantID, displacedFrom: occupant.physicalPath, displacedTo: destination))
                try faults.check(.beforeDisplaceOldVersion)
                do {
                    try BackupFileIO.moveNoReplace(target, to: root.appendingPathComponent(destination))
                } catch {
                    try? fm.removeItem(at: temp)
                    throw error
                }
                try faults.check(.afterDisplaceOldVersion)
                try journal.append(BackupJournalLine(kind: .displaced, at: now(), displacedObjectID: occupantID, displacedFrom: occupant.physicalPath, displacedTo: destination))
                objectsByPhysical.removeValue(forKey: BackupPathKey.fold(occupant.physicalPath))
                occupant.physicalPath = destination
                manifest.objects[occupantID] = occupant
                objectsByPhysical[BackupPathKey.fold(destination)] = occupantID
                displaced = true
            } else {
                originalName = target.lastPathComponent
                var n = 1
                repeat {
                    finalURL = dir.appendingPathComponent(Self.numbered(target.lastPathComponent, n))
                    n += 1
                } while fm.fileExists(atPath: finalURL.path)
                renamed = true
            }
        }
        let physical = String(finalURL.path.dropFirst(root.path.count + 1))
        let object = BackupObject(objectID: UUID().uuidString, physicalPath: physical, size: copy.bytes, sha256: copy.sha256, state: .present,
                                  createdGeneration: sequence, lastVerifiedAt: now(), cleanupOperationID: nil)
        let entry = makeEntry(item, objectID: object.objectID, originalName: originalName)
        try journal.append(BackupJournalLine(kind: .commitIntent, at: now(), entry: entry, object: object, tempPath: String(temp.path.dropFirst(root.path.count + 1)), targetPath: physical))
        try faults.check(.beforeCommitRename)
        do {
            try BackupFileIO.moveNoReplace(temp, to: finalURL)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        try faults.check(.afterCommitRename)
        try journal.append(BackupJournalLine(kind: .committed, at: now(), entry: entry, object: object, targetPath: physical))
        manifest.objects[object.objectID] = object
        objectsByPhysical[BackupPathKey.fold(physical)] = object.objectID
        return CopyOutcome(entry: entry, copied: true, bytes: copy.bytes, displaced: displaced, renamed: renamed, fullFsync: copy.fullFsync)
    }

    func commitGeneration(entries: [BackupGenerationEntry], sequence: Int, sessionID: String, profile: BackupProfile?,
                          collections: [BackupCollectionNode], emptyDirectories: [String], complete: Bool, manifest: inout BackupManifest) throws {
        // 수정(B7 파일시스템 시험): 빈 폴더·세대·매니페스트 쓰기는 중간 폴더까지 만든다 — 루트가 사라졌으면(분리) 부트 볼륨에 새로 만들지 않게 먼저 확인.
        try checkRoot()
        let fm = FileManager.default
        for dir in emptyDirectories { try? fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true) }
        let generation = BackupGenerationFile(schemaVersion: BackupLayout.schemaVersion, backupRootID: backupRootID, generationID: UUID().uuidString,
                                              sequence: sequence, createdAt: now(), sessionID: sessionID, profileID: profile?.id,
                                              profileRevision: profile?.revision, profileName: profile?.name, entries: entries,
                                              emptyDirectories: emptyDirectories, collections: collections, complete: complete)
        try BackupManifestStore.saveGeneration(generation, root: root)
        let bytes = entries.reduce(Int64(0)) { $0 + (manifest.objects[$1.objectID]?.size ?? 0) }
        manifest.generations.append(BackupGenerationSummary(generationID: generation.generationID, sequence: sequence, createdAt: generation.createdAt,
                                                            sessionID: sessionID, entryCount: entries.count, totalBytes: bytes, complete: complete))
        var byID = Dictionary(manifest.collections.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for c in collections { byID[c.id] = c }
        manifest.collections = byID.values.sorted { $0.folderPath < $1.folderPath }
        manifest = try BackupManifestStore.save(manifest, root: root, now: now(), faults: faults)
    }

    /// 경로의 마지막 이름에 " (n)"을 붙인다 — 이름 길이 한도를 넘지 않게 앞부분을 줄인다(BackupNames 기준).
    static func numbered(_ path: String, _ n: Int) -> String {
        let ns = path as NSString
        let dir = ns.deletingLastPathComponent
        let (stem, ext) = BackupNames.splitExtension(ns.lastPathComponent)
        let name = BackupNames.fitted(stem: stem, suffix: " (\(n))", ext: ext)
        return dir.isEmpty ? name : dir + "/" + name
    }

    static func dayStamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func describe(_ error: Error) -> String {
        switch error as? BackupError {
        case .sourceChanged: return "source-changed"
        case .checksumMismatch: return "checksum-mismatch"
        case .fileTooLarge: return "too-large-for-destination"
        case .destinationOffline: return "destination-offline"
        case .io(let message): return message
        default: return String(describing: error)
        }
    }
}

// MARK: - 복구(지시서 §15) — 끝나지 않은 저널을 세대·매니페스트에 맞추고 임시 파일을 지운다

nonisolated struct BackupRecoveryReport: Codable, Hashable, Sendable {
    var recoveredSessions: [String]
    var committedRecovered: Int
    var intentsDiscarded: Int
    var tempFilesRemoved: Int
}

nonisolated enum BackupRecovery {
    static func recover(root: URL, backupRootID: String, now: @escaping @Sendable () -> Date = { Date() }) throws -> BackupRecoveryReport {
        var report = BackupRecoveryReport(recoveredSessions: [], committedRecovered: 0, intentsDiscarded: 0, tempFilesRemoved: 0)
        let fm = FileManager.default
        for url in BackupJournal.pending(root: root) {
            let lines = BackupJournal.read(url)
            guard let begin = lines.first(where: { $0.kind == .begin }), let sessionID = begin.sessionID, let sequence = begin.generationSequence else {
                try? BackupJournal(url: url).append(BackupJournalLine(kind: .finish, at: now(), reason: "no-begin", state: .failed))
                continue
            }
            var manifest = try BackupManifestStore.load(root: root)?.manifest ?? BackupManifestStore.empty(rootID: backupRootID, now: now())
            var entries: [BackupGenerationEntry] = []
            var committedIDs = Set<String>()
            for line in lines {
                switch line.kind {
                case .reuse:
                    if let e = line.entry { entries.append(e) }
                case .displaced:
                    if let id = line.displacedObjectID, let to = line.displacedTo, var o = manifest.objects[id] { o.physicalPath = to; manifest.objects[id] = o }
                case .displaceIntent:
                    // 밀어내기 도중 끊김: 새 자리에 있으면 옮겨진 것.
                    if let id = line.displacedObjectID, let to = line.displacedTo, var o = manifest.objects[id],
                       fm.fileExists(atPath: root.appendingPathComponent(to).path), !fm.fileExists(atPath: root.appendingPathComponent(o.physicalPath).path) {
                        o.physicalPath = to
                        manifest.objects[id] = o
                    }
                case .committed:
                    if let e = line.entry, let o = line.object, committedIDs.insert(o.objectID).inserted {
                        manifest.objects[o.objectID] = o
                        entries.append(e)
                        report.committedRecovered += 1
                    }
                case .commitIntent:
                    // 확정 표시 전 끊김: 임시 파일이 없고 대상이 기록된 해시와 같으면 확정된 것, 아니면 버린다.
                    guard let e = line.entry, let o = line.object, !lines.contains(where: { $0.kind == .committed && $0.object?.objectID == o.objectID }) else { continue }
                    let target = root.appendingPathComponent(o.physicalPath)
                    let tempGone = line.tempPath.map { !fm.fileExists(atPath: root.appendingPathComponent($0).path) } ?? true
                    if tempGone, fm.fileExists(atPath: target.path), (try? BackupFileIO.sha256(of: target)) == o.sha256, committedIDs.insert(o.objectID).inserted {
                        manifest.objects[o.objectID] = o
                        entries.append(e)
                        report.committedRecovered += 1
                    } else {
                        report.intentsDiscarded += 1
                    }
                default: break
                }
            }
            let engine = BackupEngine(root: root, backupRootID: backupRootID, now: now)
            if !entries.isEmpty, !manifest.generations.contains(where: { $0.sequence == sequence }) {
                try engine.commitGeneration(entries: entries, sequence: sequence, sessionID: sessionID, profile: nil,
                                            collections: begin.collections ?? [], emptyDirectories: begin.emptyDirectories ?? [],
                                            complete: false, manifest: &manifest)
            } else if !entries.isEmpty {
                manifest = try BackupManifestStore.save(manifest, root: root, now: now())
            }
            try BackupJournal(url: url).append(BackupJournalLine(kind: .finish, at: now(), reason: "recovered", state: .interrupted))
            report.recoveredSessions.append(sessionID)
        }
        report.tempFilesRemoved = removeTempFiles(root: root)
        return report
    }

    /// 백업 루트 안의 임시 파일(`.nmbk-*.part`·`.tmp`)만 지운다(다른 파일은 건드리지 않는다).
    static func removeTempFiles(root: URL) -> Int {
        let fm = FileManager.default
        var removed = 0
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return 0 }
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if name == ".Trashes" || name == ".Spotlight-V100" || name == ".fseventsd" { walker.skipDescendants(); continue }
            if name.hasPrefix(BackupLayout.tempPrefix), name.hasSuffix(".part") || name.hasSuffix(".tmp") {
                if (try? fm.removeItem(at: url)) != nil { removed += 1 }
            }
        }
        return removed
    }
}

// MARK: - 검증(지시서 §12.4) — 매니페스트와 실제 파일 비교

nonisolated struct BackupVerificationReport: Codable, Hashable, Sendable {
    var checked: Int
    var ok: Int
    var missing: [String]
    var corrupted: [String]
    /// 매니페스트가 모르는 파일(Collections·Files·Versions 안).
    var untracked: [String]
    var missingGenerations: [Int]
    var manifestRecoveredFrom: String?
}

nonisolated enum BackupVerifier {
    /// `fullHash`면 모든 객체를 다시 읽어 SHA-256 비교(아니면 크기만). 결과에 따라 객체 상태를 고쳐 매니페스트에 쓴다(`write`).
    static func verify(root: URL, fullHash: Bool, write: Bool, cancelled: () -> Bool = { false }) throws -> BackupVerificationReport {
        guard let loaded = try BackupManifestStore.load(root: root) else { throw BackupError.manifestInvalid("관리형 백업이 아닙니다(매니페스트 없음)") }
        var manifest = loaded.manifest
        let fm = FileManager.default
        var report = BackupVerificationReport(checked: 0, ok: 0, missing: [], corrupted: [], untracked: [],
                                              missingGenerations: BackupManifestStore.loadGenerations(root: root, manifest: manifest).missing,
                                              manifestRecoveredFrom: loaded.recoveredFrom)
        var changed = false
        var tracked = Set<String>()
        for (id, var o) in manifest.objects where o.state == .present || o.state == .missing || o.state == .corrupted {
            if cancelled() { throw BackupError.cancelled }
            report.checked += 1
            tracked.insert(BackupPathKey.fold(o.physicalPath))
            let url = root.appendingPathComponent(o.physicalPath)
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            var state: BackupObjectState = .present
            if size == nil { state = .missing } else if size != o.size { state = .corrupted } else if fullHash, (try? BackupFileIO.sha256(of: url, cancelled: cancelled)) != o.sha256 {
                state = .corrupted
            }
            switch state {
            case .missing: report.missing.append(o.physicalPath)
            case .corrupted: report.corrupted.append(o.physicalPath)
            default: report.ok += 1
            }
            if state != o.state { o.state = state; if state == .present { o.lastVerifiedAt = Date() }; manifest.objects[id] = o; changed = true }
        }
        for o in manifest.objects.values where o.state == .trashed { tracked.insert(BackupPathKey.fold(o.physicalPath)) }
        for top in [BackupLayout.collectionsFolder, BackupLayout.filesFolder, BackupLayout.versionsFolder] {
            let base = root.appendingPathComponent(top)
            guard let walker = fm.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: []) else { continue }
            for case let url as URL in walker {
                if BackupLayout.isIgnored(url.lastPathComponent) { if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { walker.skipDescendants() }; continue }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let rel = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                if !tracked.contains(BackupPathKey.fold(rel)) { report.untracked.append(rel) }
            }
        }
        if changed && write { _ = try BackupManifestStore.save(manifest, root: root) }
        return report
    }
}
