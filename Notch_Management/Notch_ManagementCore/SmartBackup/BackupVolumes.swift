import Foundation

// MARK: - Smart Backup 볼륨·대상 (v0.1.3 B7)
//
// 볼륨 관찰 · 대상 자격 · 능력 검사(실제로 써 보기) · 루트 id 파일 · 원본/대상 겹침.
// 같은 매체 판단은 루트 id 파일(`BackupMetadata/backup_root.json`) + 볼륨 UUID — 볼륨 이름·경로만으로 판단하지 않는다.
// 실측(2026-11-18, APFS·exFAT·FAT32 디스크 이미지): `volumeIsInternal`은 nil(외장으로 본다), FAT32 `volumeMaximumFileSize` = 4294967295,
// 새 매체에는 `.Trashes/<uid>`가 없어 휴지통 위치 조회(create: false)가 실패한다(create: true면 만들어지고 trashItem도 그곳을 쓴다).

nonisolated enum BackupVolumes {
    static let resourceKeys: [URLResourceKey] = [
        .volumeNameKey, .volumeUUIDStringKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey,
        .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeIsReadOnlyKey, .volumeIsRemovableKey,
        .volumeIsEjectableKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey,
        .volumeSupportsCaseSensitiveNamesKey, .volumeMaximumFileSizeKey, .volumeSupportsExclusiveRenamingKey,
    ]
    static let systemVolumesPath = "/System/Volumes"

    /// 마운트된 모든 볼륨(숨김·`nobrowse` 포함 — 거르는 건 `eligibility`가 한다).
    static func mounted() -> [BackupVolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: resourceKeys, options: []) ?? []
        return urls.compactMap { info(volumeURL: $0) }
    }

    /// 경로를 담은 볼륨(경로가 아직 없으면 있는 가장 가까운 조상 — 지금 만들면 놓일 볼륨).
    static func info(for url: URL) -> BackupVolumeInfo? {
        guard let existing = BackupRealPath.nearestExistingAncestor(of: url),
              let volume = (try? existing.resourceValues(forKeys: [.volumeURLKey]))?.volume else { return nil }
        return info(volumeURL: volume)
    }

    static func info(volumeURL: URL) -> BackupVolumeInfo? {
        // URL 객체의 자원 값 캐시(여유 공간·읽기 전용이 옛 값으로 남는다)를 쓰지 않는다.
        var fresh = volumeURL
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
        let mountPath = BackupRealPath.resolve(volumeURL)
        let status = fileSystemStatus(mountPath)
        let removable = values.volumeIsRemovable ?? false
        let ejectable = values.volumeIsEjectable ?? false
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let available = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
        return BackupVolumeInfo(
            mountPath: mountPath,
            name: values.volumeName ?? volumeURL.lastPathComponent,
            uuid: values.volumeUUIDString,
            fileSystem: status?.type ?? "",
            fileSystemDescription: values.volumeLocalizedFormatDescription ?? status?.type ?? "",
            totalBytes: Int64(values.volumeTotalCapacity ?? 0),
            availableBytes: available,
            isReadOnly: values.volumeIsReadOnly ?? status?.readOnly ?? false,
            isRemovable: removable,
            isEjectable: ejectable,
            // 디스크 이미지·일부 외장 매체는 nil(실측) — 꺼낼 수 있으면 외장, 아니면 내장으로 본다.
            isInternal: values.volumeIsInternal ?? !(removable || ejectable),
            isLocal: values.volumeIsLocal ?? status?.local ?? false,
            isRootFileSystem: values.volumeIsRootFileSystem ?? (mountPath == "/"),
            caseSensitive: values.volumeSupportsCaseSensitiveNames ?? false,
            maxFileSize: values.volumeMaximumFileSize.map(Int64.init),
            supportsExclusiveRename: values.volumeSupportsExclusiveRenaming ?? false)
    }

    /// 백업 대상으로 고를 수 있는 볼륨인지(이유는 화면에 그대로 보인다).
    static func eligibility(_ info: BackupVolumeInfo,
                            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> (eligible: Bool, reason: String?) {
        let mount = BackupRealPath.resolve(URL(fileURLWithPath: info.mountPath))
        if info.isRootFileSystem || mount == "/" { return (false, "시동 디스크(루트 파일 시스템)는 백업 대상으로 쓸 수 없습니다.") }
        if BackupRealPath.isSameOrInside(mount, systemVolumesPath) { return (false, "시스템 볼륨은 백업 대상으로 쓸 수 없습니다.") }
        if BackupRealPath.isSameOrInside(mount, BackupRealPath.resolve(homeDirectory)) {
            return (false, "홈 폴더 안은 백업 대상으로 쓸 수 없습니다.")
        }
        if info.isInternal { return (false, "내장 디스크는 백업 대상으로 쓸 수 없습니다(외장 저장매체만 지원).") }
        if !info.isLocal { return (false, "네트워크 볼륨은 백업 대상으로 지원하지 않습니다.") }
        if info.isReadOnly { return (false, "읽기 전용 볼륨이라 백업을 쓸 수 없습니다.") }
        return (true, nil)
    }

    /// 고른 백업 루트 폴더(아직 없어도 된다)가 대상이 될 수 있는지 — 홈 폴더와 같거나 안쪽이면 볼륨과 관계없이 뺀다.
    static func eligibility(destinationRoot: URL,
                            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> (eligible: Bool, reason: String?) {
        if BackupRealPath.isSameOrInside(BackupRealPath.resolve(destinationRoot), BackupRealPath.resolve(homeDirectory)) {
            return (false, "홈 폴더 안은 백업 대상으로 쓸 수 없습니다.")
        }
        guard let volume = info(for: destinationRoot) else { return (false, "볼륨 정보를 읽을 수 없습니다.") }
        return eligibility(volume, homeDirectory: homeDirectory)
    }

    /// 파일 하나가 볼륨 한도를 넘는지(FAT32 = 4GiB-1). 한도를 모르면 false.
    static func isTooLarge(size: Int64, on info: BackupVolumeInfo) -> Bool {
        guard let limit = info.maxFileSize else { return false }
        return size > limit
    }

    static func volume(uuid: String, in volumes: [BackupVolumeInfo]) -> BackupVolumeInfo? {
        volumes.first { $0.uuid == uuid && !$0.isRootFileSystem }
    }

    private static func fileSystemStatus(_ path: String) -> (type: String, readOnly: Bool, local: Bool)? {
        var value = statfs()
        guard statfs(path, &value) == 0 else { return nil }
        let type = withUnsafeBytes(of: value.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (type, value.f_flags & UInt32(MNT_RDONLY) != 0, value.f_flags & UInt32(MNT_LOCAL) != 0)
    }
}

// MARK: - 실제 경로 비교

nonisolated enum BackupRealPath {
    /// realpath(심볼릭 링크·`/var`→`/private/var`). 경로가 아직 없으면 있는 가장 가까운 조상을 풀고 나머지를 붙인다.
    static func resolve(_ url: URL) -> String {
        var cursor = url.standardizedFileURL
        var rest: [String] = []
        while true {
            if let real = realPath(cursor.path) {
                return rest.reversed().reduce(real) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { return url.standardizedFileURL.path }
            rest.append(cursor.lastPathComponent)
            cursor = parent
        }
    }

    static func nearestExistingAncestor(of url: URL) -> URL? {
        var cursor = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: cursor.path) {
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { return nil }
            cursor = parent
        }
        return cursor
    }

    /// `path`가 `ancestor`와 같거나 그 안인지 — 구성 요소 단위, NFC·대소문자 무시(대소문자 무시 볼륨에서 `Src`와 `src`는 같은 폴더).
    /// 두 경로는 `resolve`를 거친 것이어야 한다.
    static func isSameOrInside(_ path: String, _ ancestor: String) -> Bool {
        let inner = components(path), outer = components(ancestor)
        return inner.count >= outer.count && Array(inner.prefix(outer.count)) == outer
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/").map { BackupNames.foldKey(String($0)) }
    }

    private static func realPath(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}

// MARK: - 능력 검사(대상 폴더에 실제로 써 본다)

nonisolated enum BackupCapabilityProbe {
    /// `<root>/BackupMetadata/.nmbk-probe-<uuid>/`에 작은 파일을 쓰고(F_FULLFSYNC → fsync) 이름을 바꾼 뒤 다시 읽어 비교한다.
    /// 검사 파일·폴더는 실패해도 남기지 않는다(검사 때문에 새로 만든 루트·BackupMetadata 폴더도 비어 있으면 지운다).
    /// 휴지통은 위치 조회만 한다(파일을 휴지통으로 보내 보지 않는다). 남은 공간 부족은 문제로 넣지 않는다(계획 단계가 판단).
    static func probe(root: URL, volume: BackupVolumeInfo, now: Date = Date()) -> BackupCapabilities {
        var caps = BackupCapabilities(writable: false, canCreateAndRename: false, rereadMatches: false, fullFsync: false,
                                      trashSupported: false, maxFileSize: volume.maxFileSize, caseSensitive: volume.caseSensitive,
                                      checkedAt: now, problems: [])
        if volume.isReadOnly {
            caps.problems.append("읽기 전용 볼륨이라 백업을 쓸 수 없습니다.")
        } else {
            probeWrites(root: root, into: &caps)
        }
        caps.trashSupported = trashAvailable(near: root)
        return caps
    }

    private static func probeWrites(root: URL, into caps: inout BackupCapabilities) {
        let metadata = root.appendingPathComponent(BackupLayout.metadataFolder, isDirectory: true)
        let created: [URL]
        switch VolumeIO.makeDirectories(metadata) {
        case .failure(let failure):
            caps.problems.append("백업 폴더를 만들 수 없습니다(\(failure.text)).")
            return
        case .success(let made): created = made
        }
        defer { for directory in created.reversed() { rmdir(directory.path) } }   // 새로 만든 폴더만, 비어 있을 때만 지워진다
        let probeDir = metadata.appendingPathComponent("\(BackupLayout.tempPrefix)probe-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(probeDir.path, 0o755) == 0 else {
            let failure = VolumeIO.Failure.current()
            caps.problems.append("백업 폴더에 쓸 수 없습니다(\(failure.text)).")
            return
        }
        exercise(in: probeDir, into: &caps)
        try? FileManager.default.removeItem(at: probeDir)
        if FileManager.default.fileExists(atPath: probeDir.path) { caps.problems.append("검사용 임시 폴더를 지우지 못했습니다: \(probeDir.path)") }
    }

    private static func exercise(in probeDir: URL, into caps: inout BackupCapabilities) {
        var payload = Data("NotchManager backup probe 백업 검사\n".utf8)
        payload.append(contentsOf: (0..<4096).map { _ in UInt8.random(in: 0...255) })
        let first = probeDir.appendingPathComponent("probe.part"), second = probeDir.appendingPathComponent("probe.dat")
        switch VolumeIO.writeSynced(payload, to: first) {
        case .failure(let failure):
            caps.problems.append("검사 파일을 쓸 수 없습니다(\(failure.text)).")
            return
        case .success(let full):
            caps.writable = true
            caps.fullFsync = full
        }
        guard rename(first.path, second.path) == 0 else {
            let failure = VolumeIO.Failure.current()
            caps.problems.append("검사 파일의 이름을 바꿀 수 없습니다(\(failure.text)).")
            return
        }
        caps.canCreateAndRename = true
        caps.rereadMatches = (try? Data(contentsOf: second, options: .uncached)) == payload
        if !caps.rereadMatches { caps.problems.append("다시 읽은 검사 파일 내용이 쓴 내용과 다릅니다.") }
    }

    /// 휴지통 위치를 찾을 수 있는지. 새 매체에는 `.Trashes/<uid>`가 없어 create: false가 실패한다 —
    /// 그때는 create: true로 다시 묻는다(빈 `.Trashes/<uid>` 폴더만 생긴다 — Finder·trashItem이 쓰는 그 위치, 파일은 옮기지 않는다).
    static func trashAvailable(near root: URL) -> Bool {
        guard let anchor = BackupRealPath.nearestExistingAncestor(of: root) else { return false }
        for create in [false, true] {
            if (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: anchor, create: create)) != nil {
                return true
            }
        }
        return false
    }
}

// MARK: - 루트 id 파일

nonisolated enum BackupRootIdentityError: Error, Equatable, Sendable, LocalizedError {
    /// 이미 루트 id 파일이 있다(덮어쓰지 않는다 — 기존 루트를 쓰려면 `read`로 읽어 연결한다).
    case alreadyExists(existingRootID: String?)

    var errorDescription: String? {
        switch self {
        case .alreadyExists(let id): return "이 폴더에는 이미 백업 루트 id가 있습니다(\(id ?? "읽을 수 없음")) — 덮어쓰지 않습니다."
        }
    }
}

/// 대상 확인 결과(화면용).
nonisolated struct BackupDestinationCheck: Hashable, Sendable {
    var availability: BackupAvailability
    /// 지금 찾은 백업 루트(오프라인이면 nil).
    var root: URL?
    /// 루트 id는 같은데 볼륨 UUID가 다르다(복제·재포맷 가능 — 경고만, 진행은 가능).
    var volumeChanged: Bool
    var message: String?
}

nonisolated enum BackupRootIdentityStore {
    static let volumeChangedWarning = "같은 백업 루트, 볼륨 UUID 다름(복제·재포맷 가능)"
    /// `BackupManifestStore`와 같은 형식(날짜 = 1970 기준 초, 키 정렬) — 매체의 JSON을 다른 모듈도 같은 방식으로 읽는다.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    static func fileURL(at root: URL) -> URL {
        root.appendingPathComponent(BackupLayout.metadataFolder, isDirectory: true).appendingPathComponent(BackupLayout.rootIdentityFile)
    }

    /// 루트 id 파일을 만든다: BackupMetadata 폴더 → 임시 파일(`.nmbk-root-*.json`)에 쓰고 동기화 → 겹치지 않을 때만 제자리로.
    /// 이미 있으면 `BackupRootIdentityError.alreadyExists`(덮어쓰지 않는다). `createdAt`은 초 단위(매체 JSON과 왕복이 정확하게).
    static func create(at root: URL, volumeUUID: String?, createdBy: String,
                       rootID: String = UUID().uuidString, now: Date = Date()) throws -> BackupRootIdentity {
        let target = fileURL(at: root)
        if FileManager.default.fileExists(atPath: target.path) {
            throw BackupRootIdentityError.alreadyExists(existingRootID: read(at: root)?.backupRootID)
        }
        let metadata = target.deletingLastPathComponent()
        do { try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true) } catch {
            throw BackupError.io("백업 폴더를 만들 수 없습니다: \(error.localizedDescription)")
        }
        let identity = BackupRootIdentity(schemaVersion: BackupLayout.schemaVersion, backupRootID: rootID,
                                          createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                                          createdBy: createdBy, volumeUUIDAtCreation: volumeUUID)
        let data: Data
        do { data = try encoder.encode(identity) } catch { throw BackupError.io("루트 id를 만들 수 없습니다: \(error)") }
        let temp = metadata.appendingPathComponent("\(BackupLayout.tempPrefix)root-\(UUID().uuidString).json")
        if case .failure(let failure) = VolumeIO.writeSynced(data, to: temp) {
            unlink(temp.path)
            throw BackupError.io("루트 id 파일을 쓸 수 없습니다(\(failure.text)).")
        }
        switch VolumeIO.renameNoReplace(temp, to: target) {
        case .success: break
        case .failure(let failure):
            unlink(temp.path)
            if failure.code == EEXIST { throw BackupRootIdentityError.alreadyExists(existingRootID: read(at: root)?.backupRootID) }
            throw BackupError.io("루트 id 파일을 확정할 수 없습니다(\(failure.text)).")
        }
        VolumeIO.syncDirectory(metadata)
        return identity
    }

    /// 없거나 읽을 수 없으면 nil.
    static func read(at root: URL) -> BackupRootIdentity? {
        guard let data = try? Data(contentsOf: fileURL(at: root)) else { return nil }
        return try? decoder.decode(BackupRootIdentity.self, from: data)
    }

    /// 루트 없음·분리 → offline, 루트 id 파일 없음·다름 → identityMismatch, 읽기 전용 → readOnly, 그 밖 → online.
    static func verify(destination: BackupDestination, mountedRoot: URL?) -> BackupAvailability {
        guard let root = mountedRoot else { return .offline }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return .offline }
        guard let identity = read(at: root), identity.backupRootID == destination.backupRootID else { return .identityMismatch }
        if BackupVolumes.info(for: root)?.isReadOnly ?? false { return .readOnly }
        return .online
    }

    /// 루트 id는 같은데 지금 볼륨 UUID가 저장한 값과 다른지(둘 다 알 때만 true).
    static func volumeChanged(destination: BackupDestination, mountedRoot: URL) -> Bool {
        guard let expected = destination.volumeUUID, read(at: mountedRoot)?.backupRootID == destination.backupRootID,
              let current = BackupVolumes.info(for: mountedRoot)?.uuid else { return false }
        return current != expected
    }

    /// 대상의 지금 루트를 찾는다: Bookmark → 볼륨 UUID로 찾은 볼륨 + 상대 경로 → 마지막 마운트 경로 + 상대 경로.
    /// 후보는 지금 마운트된 (루트 파일 시스템이 아닌) 볼륨 위에 있어야 한다 — 분리 뒤 부트 볼륨에 남은 빈 마운트 폴더를 잡지 않는다.
    /// 마지막 마운트 경로 후보는 그 경로에 실제로 볼륨이 마운트돼 있을 때만 쓴다(이름만으로 같은 매체라고 보지 않는다 — `verify`가 루트 id를 본다).
    /// 루트 id가 맞는 후보를 먼저 고른다. 없으면 UUID·마지막 마운트 경로로 찾은 후보(→ `verify`가 identityMismatch), 없으면 nil(오프라인).
    /// Bookmark는 원래 볼륨이 없으면 이름이 같은 다른 볼륨으로 풀릴 수 있어(실측) — 루트 id나 볼륨 UUID가 맞을 때만 후보로 쓴다.
    static func resolveRoot(for destination: BackupDestination, volumes: [BackupVolumeInfo]? = nil) -> URL? {
        let mounted = volumes ?? BackupVolumes.mounted()
        let mountedPaths = Set(mounted.filter { !$0.isRootFileSystem }.map { BackupRealPath.resolve(URL(fileURLWithPath: $0.mountPath)) })
        func usable(_ url: URL, requiredMount: String? = nil) -> Bool {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let volume = BackupVolumes.info(for: url), !volume.isRootFileSystem, mountedPaths.contains(volume.mountPath) else { return false }
            return requiredMount.map { $0 == volume.mountPath } ?? true
        }
        var matches: [URL] = [], mismatches: [URL] = []
        func consider(_ url: URL, locationTrusted: Bool) {
            if read(at: url)?.backupRootID == destination.backupRootID { matches.append(url) } else if locationTrusted { mismatches.append(url) }
        }
        if let bookmark = destination.bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                  bookmarkDataIsStale: &stale), usable(url) {
                let sameVolume = destination.volumeUUID != nil && BackupVolumes.info(for: url)?.uuid == destination.volumeUUID
                consider(url, locationTrusted: sameVolume)
            }
        }
        // exFAT UUID는 볼륨 일련번호(포맷 시각)에서 합성돼 같은 순간 포맷한 매체끼리 같을 수 있다(2026-11-18 실측: 동시에 만든 exFAT 이미지 3개가
        // 같은 UUID) — 첫 번째만 보지 않고 UUID가 같은 볼륨을 모두 본다. 최종 판단은 루트 id.
        if let uuid = destination.volumeUUID {
            for volume in mounted where volume.uuid == uuid && !volume.isRootFileSystem {
                let url = rootURL(mountPath: volume.mountPath, relative: destination.rootRelativePath)
                if usable(url) { consider(url, locationTrusted: true) }
            }
        }
        let lastMount = BackupRealPath.resolve(URL(fileURLWithPath: destination.lastKnownMountPath))
        let lastURL = rootURL(mountPath: lastMount, relative: destination.rootRelativePath)
        if usable(lastURL, requiredMount: lastMount) { consider(lastURL, locationTrusted: true) }
        return matches.first ?? mismatches.first
    }

    /// 찾기 + 확인 + 볼륨 변경 경고를 한 번에(화면용).
    static func check(destination: BackupDestination, volumes: [BackupVolumeInfo]? = nil) -> BackupDestinationCheck {
        let root = resolveRoot(for: destination, volumes: volumes)
        let availability = verify(destination: destination, mountedRoot: root)
        let changed = availability != .offline && availability != .identityMismatch && root.map { volumeChanged(destination: destination, mountedRoot: $0) } == true
        let message: String?
        switch availability {
        case .offline: message = "백업 매체가 연결되지 않았습니다(\(destination.lastKnownVolumeName))."
        case .identityMismatch: message = "같은 이름이라도 다른 백업 매체입니다(루트 id 불일치) — 진행하지 않습니다."
        case .readOnly: message = "백업 매체가 읽기 전용입니다."
        case .unsupported: message = "지원하지 않는 매체입니다."
        case .online: message = changed ? volumeChangedWarning : nil
        }
        return BackupDestinationCheck(availability: availability, root: availability == .offline ? nil : root, volumeChanged: changed, message: message)
    }

    /// 새로 고른(루트 id를 만든) 백업 루트로 대상 레코드를 만든다. 상대 경로는 볼륨 마운트 경로 기준.
    static func makeDestination(root: URL, identity: BackupRootIdentity, volume: BackupVolumeInfo, capabilities: BackupCapabilities?,
                                id: String = UUID().uuidString, now: Date = Date()) -> BackupDestination {
        let rootComponents = BackupRealPath.resolve(root).split(separator: "/").map(String.init)
        let mountCount = volume.mountPath.split(separator: "/").count
        let relative = rootComponents.dropFirst(mountCount).joined(separator: "/")
        return BackupDestination(id: id, backupRootID: identity.backupRootID, volumeUUID: volume.uuid, lastKnownVolumeName: volume.name,
                                 lastKnownMountPath: volume.mountPath, rootRelativePath: relative,
                                 bookmark: try? root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
                                 fileSystem: volume.fileSystem, capabilities: capabilities, lastVerifiedAt: now, availability: .online, createdAt: now)
    }

    static func rootURL(mountPath: String, relative: String) -> URL {
        let base = URL(fileURLWithPath: mountPath, isDirectory: true)
        let parts = relative.split(separator: "/").map(String.init)
        return parts.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) }
    }
}

// MARK: - 원본·대상 겹침

nonisolated enum BackupOverlap {
    /// 막아야 하면 이유(화면용), 아니면 nil. 양쪽 모두 realpath(심볼릭 링크로 간접 포함도 잡는다)로, 구성 요소 단위·대소문자 무시로 비교한다.
    static func problem(sources: [URL], destinationRoot: URL) -> String? {
        let destination = BackupRealPath.resolve(destinationRoot)
        if let folder = enclosingBackupMetadata(destination) {
            return "기존 백업 루트의 \(folder) 폴더 안에는 백업 루트를 만들 수 없습니다."
        }
        for source in sources {
            let path = BackupRealPath.resolve(source)
            let destinationInside = BackupRealPath.isSameOrInside(destination, path)
            let sourceInside = BackupRealPath.isSameOrInside(path, destination)
            if destinationInside && sourceInside { return "원본과 백업 위치가 같습니다: \(source.lastPathComponent)" }
            if destinationInside { return "백업 위치가 원본 폴더(\(source.lastPathComponent)) 안에 있습니다." }
            if sourceInside { return "원본(\(source.lastPathComponent))이 백업 위치 안에 있습니다 — 백업을 다시 백업하게 됩니다." }
        }
        return nil
    }

    /// 경로가 기존 백업 루트의 BackupMetadata·BackupJournal 안이면 그 폴더 이름(루트 id 파일 또는 매니페스트가 있는 루트만).
    private static func enclosingBackupMetadata(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        let guarded = [BackupLayout.metadataFolder, BackupLayout.journalFolder]
        for (index, part) in parts.enumerated() {
            guard let folder = guarded.first(where: { BackupNames.foldKey($0) == BackupNames.foldKey(part) }) else { continue }
            let root = URL(fileURLWithPath: "/" + parts[..<index].joined(separator: "/"), isDirectory: true)
            let metadata = root.appendingPathComponent(BackupLayout.metadataFolder, isDirectory: true)
            let markers = [BackupLayout.rootIdentityFile, BackupLayout.manifestFile].map { metadata.appendingPathComponent($0).path }
            if markers.contains(where: FileManager.default.fileExists(atPath:)) { return folder }
        }
        return nil
    }
}

// MARK: - 작은 입출력 도우미(이 파일 전용)

private nonisolated enum VolumeIO {
    nonisolated struct Failure: Error {
        var code: Int32
        var text: String { "errno \(code): \(String(cString: strerror(code)))" }
        static func current() -> Failure { Failure(code: errno) }
    }

    /// 없는 폴더를 위에서부터 만들고, 새로 만든 폴더만 돌려준다(검사 뒤 비어 있으면 지우려고).
    static func makeDirectories(_ target: URL) -> Result<[URL], Failure> {
        var missing: [URL] = []
        var cursor = target.standardizedFileURL
        var isDirectory: ObjCBool = false
        while !FileManager.default.fileExists(atPath: cursor.path, isDirectory: &isDirectory) {
            missing.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { return .failure(Failure(code: ENOENT)) }
            cursor = parent
        }
        guard isDirectory.boolValue else { return .failure(Failure(code: ENOTDIR)) }
        var created: [URL] = []
        for directory in missing.reversed() {
            if mkdir(directory.path, 0o755) == 0 { created.append(directory); continue }
            let failure = Failure.current()
            if failure.code == EEXIST { continue }
            for made in created.reversed() { rmdir(made.path) }
            return .failure(failure)
        }
        return .success(created)
    }

    /// 새 파일(이미 있으면 실패)에 쓰고 F_FULLFSYNC → 실패하면 fsync. F_FULLFSYNC가 됐는지 돌려준다.
    static func writeSynced(_ data: Data, to url: URL) -> Result<Bool, Failure> {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { return .failure(.current()) }
        var failure: Failure?
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count, let base = raw.baseAddress {
                let written = write(fd, base + offset, raw.count - offset)
                if written < 0 { if errno == EINTR { continue }; failure = .current(); return }
                offset += written
            }
        }
        var full = false
        if failure == nil {
            if fcntl(fd, F_FULLFSYNC) == 0 { full = true } else if fsync(fd) != 0 { failure = .current() }
        }
        if close(fd) != 0, failure == nil { failure = .current() }
        if let failure { return .failure(failure) }
        return .success(full)
    }

    /// 겹치지 않을 때만 이름을 바꾼다. RENAME_EXCL을 지원하지 않는 볼륨(ENOTSUP·EINVAL)은 존재 확인 뒤 rename.
    static func renameNoReplace(_ from: URL, to: URL) -> Result<Void, Failure> {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return .success(()) }
        let failure = Failure.current()
        guard failure.code == ENOTSUP || failure.code == EINVAL else { return .failure(failure) }
        if FileManager.default.fileExists(atPath: to.path) { return .failure(Failure(code: EEXIST)) }
        return rename(from.path, to.path) == 0 ? .success(()) : .failure(.current())
    }

    /// 폴더 항목(이름 바꾸기)을 매체까지 내려쓴다 — 지원하지 않는 볼륨도 있어 실패는 무시한다.
    static func syncDirectory(_ url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        if fcntl(fd, F_FULLFSYNC) != 0 { _ = fsync(fd) }
        close(fd)
    }
}
