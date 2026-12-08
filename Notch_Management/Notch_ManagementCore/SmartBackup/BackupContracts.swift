import Foundation

// MARK: - Smart Backup 공통 계약 (v0.1.3 B7)
//
// 설계 문서: docs/smart-backup/BACKUP_ARCHITECTURE.md. 이 파일의 이름·필드는 엔진·볼륨·중복·정리·복원·UI가 같이 쓴다 — 바꾸면 모두 맞춘다.
// 원칙: 외장 저장매체의 매니페스트가 기준(Mac DB가 없어도 복원), Mac DB는 기기 상태(프로필·대상·기록·검사 요약·해시 캐시)만.
// 모든 Core 타입은 nonisolated(프로젝트 기본 격리가 MainActor).

// MARK: 경로·폴더 이름(백업 루트 기준)

nonisolated enum BackupLayout {
    /// 매니페스트 스키마 버전(외장 매체에 기록).
    static let schemaVersion = 1
    static let collectionsFolder = "Collections"
    static let filesFolder = "Files"
    /// 내용이 바뀌어 밀려난 이전 버전: `Versions/<세대 순번>_<날짜>/<논리 경로>` (Finder로 열 수 있다).
    static let versionsFolder = "Versions"
    static let metadataFolder = "BackupMetadata"
    static let journalFolder = "BackupJournal"
    static let manifestFile = "backup_manifest.json"
    static let rootIdentityFile = "backup_root.json"
    static let generationsFolder = "generations"
    static let historyFolder = "history"
    /// 쓰는 중인 파일(같은 폴더, 숨김). 복구 때 이 접두사만 정리한다.
    static let tempPrefix = ".nmbk-"

    /// 모든 검사·열거에서 건너뛰는 이름(시스템·다른 앱·자기 메타데이터). `._*`(AppleDouble)는 접두사로.
    static let ignoredNames: Set<String> = [".DS_Store", ".Trashes", ".Spotlight-V100", ".fseventsd", ".TemporaryItems",
                                            ".DocumentRevisions-V100", ".VolumeIcon.icns", ".com.apple.timemachine.donotpresent",
                                            metadataFolder, journalFolder]
    static func isIgnored(_ name: String) -> Bool {
        name.hasPrefix("._") || name.hasPrefix(tempPrefix) || ignoredNames.contains(name)
    }
}

// MARK: 작업 상태(지시서 §15.1)

nonisolated enum BackupJobState: String, Codable, Sendable, CaseIterable {
    case created, scanning, analyzing, ready, copying, verifying, committing
    case completed, partial, failed, cancelled, interrupted, recoverable

    var isTerminal: Bool { [.completed, .partial, .failed, .cancelled].contains(self) }
}

// MARK: 볼륨·대상

/// 마운트된 볼륨 한 개의 관찰 값(이름·경로만으로 같은 매체라고 판단하지 않는다 — 루트 id 파일 + 볼륨 UUID).
nonisolated struct BackupVolumeInfo: Codable, Hashable, Sendable {
    var mountPath: String
    var name: String
    var uuid: String?
    /// "apfs" | "exfat" | "msdos" | "hfs" | …
    var fileSystem: String
    var fileSystemDescription: String
    var totalBytes: Int64
    var availableBytes: Int64
    var isReadOnly: Bool
    var isRemovable: Bool
    var isEjectable: Bool
    var isInternal: Bool
    var isLocal: Bool
    var isRootFileSystem: Bool
    var caseSensitive: Bool
    /// 파일 하나의 최대 크기(FAT32 = 4GiB-1). 모르면 nil.
    var maxFileSize: Int64?
    var supportsExclusiveRename: Bool
}

/// 대상 폴더에 실제로 써 보고 확인한 능력(읽기 전용·공간·파일 크기·동기화·휴지통).
nonisolated struct BackupCapabilities: Codable, Hashable, Sendable {
    var writable: Bool
    var canCreateAndRename: Bool
    var rereadMatches: Bool
    /// F_FULLFSYNC가 됐는지(안 되면 fsync로 대신하고 기록).
    var fullFsync: Bool
    var trashSupported: Bool
    var maxFileSize: Int64?
    var caseSensitive: Bool
    var checkedAt: Date
    var problems: [String]
    var isUsable: Bool { writable && canCreateAndRename && rereadMatches && problems.isEmpty }
}

nonisolated enum BackupAvailability: String, Codable, Sendable { case online, offline, identityMismatch, readOnly, unsupported }

/// 백업 대상(이 Mac의 DB에 저장). 같은 매체 판단 = 루트 id 파일의 `backupRootID` + 볼륨 UUID(FAT 계열은 재포맷 시 바뀐다).
nonisolated struct BackupDestination: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var backupRootID: String
    var volumeUUID: String?
    var lastKnownVolumeName: String
    var lastKnownMountPath: String
    /// 볼륨 마운트 경로 기준 상대 경로(예: "백업/NotchManager_Backup").
    var rootRelativePath: String
    var bookmark: Data?
    var fileSystem: String
    var capabilities: BackupCapabilities?
    var lastVerifiedAt: Date?
    var availability: BackupAvailability
    var createdAt: Date
}

/// 루트 id 파일(`BackupMetadata/backup_root.json`) — 매체 안에서 백업 루트를 식별한다.
nonisolated struct BackupRootIdentity: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var backupRootID: String
    var createdAt: Date
    var createdBy: String
    /// 만들 때의 볼륨 UUID(참고용 — 복제·재포맷 구분에 쓴다).
    var volumeUUIDAtCreation: String?
}

// MARK: 선택·프로필

nonisolated struct BackupSelection: Codable, Hashable, Sendable {
    /// 선반 파일 레코드 id(실제 폴더 레코드는 `folderIDs`).
    var fileIDs: [String] = []
    var folderIDs: [String] = []
    /// 모음 id(하위 모음은 `parent_id`를 따라 깊이 제한 없이 포함).
    var collectionIDs: [String] = []
    var isEmpty: Bool { fileIDs.isEmpty && folderIDs.isEmpty && collectionIDs.isEmpty }
}

nonisolated enum BackupVerificationPolicy: String, Codable, Sendable {
    /// 쓴 뒤 다시 읽어 SHA-256 비교(기본).
    case rereadHash
}

nonisolated enum BackupCollisionPolicy: String, Codable, Sendable {
    /// 겹치면 새 이름(원래 이름은 매니페스트에) — 덮어쓰지 않는다.
    case renameNew
}

nonisolated struct BackupProfile: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var selection: BackupSelection
    var destinationID: String
    /// 백업 루트 아래 하위 폴더(보통 "").
    var destinationSubdirectory: String
    var incremental: Bool
    var verification: BackupVerificationPolicy
    var collision: BackupCollisionPolicy
    var enabled: Bool
    var revision: Int
    var createdAt: Date
    var updatedAt: Date
}

// MARK: 원본 스냅샷(지시서 §4)

nonisolated enum BackupSourceType: String, Codable, Sendable { case file, folderMember, collectionMember }

/// 원본 상태(변경 판단은 원본끼리만 — 대상 시각은 FAT32 2초·exFAT 10ms 정밀도라 비교하지 않는다).
nonisolated struct BackupSourceFingerprint: Codable, Hashable, Sendable {
    var size: Int64
    var modifiedNs: Int64
    /// "dev:ino" — 같은 경로에 다른 파일이 놓였는지.
    var fileIdentity: String?
}

/// 백업할 논리 항목 하나.
nonisolated struct BackupSourceItem: Codable, Hashable, Sendable {
    var sourceRecordID: String?
    var sourceType: BackupSourceType
    /// 원본의 절대 경로(백업 중 읽기만 한다).
    var sourcePath: String
    /// 백업 루트 기준 논리 경로(NFC, `/`): "Collections/가족 기록/여행/a.jpg", "Files/a.pdf", "Files/폴더/하위/b.txt".
    var logicalPath: String
    var collectionIDs: [String]
    /// 선택한 실제 폴더 안의 상대 경로(폴더 항목일 때).
    var originalRelativePath: String?
    var fingerprint: BackupSourceFingerprint
}

nonisolated struct BackupExcludedSource: Codable, Hashable, Sendable {
    var path: String
    /// "symlink" | "special" | "unreadable" | "outside-root" | "changed-during-scan" | "too-large-for-destination" | "missing"
    var reason: String
}

/// 모음 트리의 한 노드(매니페스트에도 그대로 — 복원 때 모음 구조 재구성).
nonisolated struct BackupCollectionNode: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var parentID: String?
    /// `Collections/` 아래 폴더 경로(조상 이름 포함, 정리된 이름).
    var folderPath: String
}

nonisolated struct BackupSourceSnapshot: Codable, Hashable, Sendable {
    var id: String
    var createdAt: Date
    var items: [BackupSourceItem]
    /// 백업 루트 기준 빈 폴더 논리 경로.
    var emptyDirectories: [String]
    var excluded: [BackupExcludedSource]
    var collections: [BackupCollectionNode]
}

// MARK: 매니페스트(외장 매체가 기준)

nonisolated enum BackupObjectState: String, Codable, Sendable {
    /// 지금 `physicalPath`에 있다.
    case present
    /// 휴지통으로 옮김(정리 작업) — 기록은 지우지 않는다.
    case trashed
    /// 있어야 하는데 없다(검증에서 발견).
    case missing
    /// 내용이 기록과 다르다(검증에서 발견).
    case corrupted
}

/// 실제 파일 하나(고정 id). 세대 항목은 경로가 아니라 이 id를 가리킨다 — 이전 버전을 옮기거나 정리해도 색인 한 줄만 바뀐다.
nonisolated struct BackupObject: Codable, Hashable, Sendable {
    var objectID: String
    /// 백업 루트 기준 실제 경로.
    var physicalPath: String
    var size: Int64
    var sha256: String
    var state: BackupObjectState
    var createdGeneration: Int
    var lastVerifiedAt: Date?
    /// 정리 작업 id(휴지통으로 옮긴 경우).
    var cleanupOperationID: String?
}

/// 세대 하나의 논리 항목.
nonisolated struct BackupGenerationEntry: Codable, Hashable, Sendable {
    var entryID: String
    var logicalPath: String
    var objectID: String
    var sourceRecordID: String?
    var sourceType: BackupSourceType
    var collectionIDs: [String]
    /// 이름 충돌·파일시스템 제약으로 바꾸기 전 이름(바꿨을 때만).
    var originalName: String?
    var sourcePath: String
    var source: BackupSourceFingerprint
}

/// 세대 파일(`BackupMetadata/generations/<순번>.json`) — 확정 뒤 바꾸지 않는다.
nonisolated struct BackupGenerationFile: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var backupRootID: String
    var generationID: String
    var sequence: Int
    var createdAt: Date
    var sessionID: String
    var profileID: String?
    var profileRevision: Int?
    var profileName: String?
    var entries: [BackupGenerationEntry]
    var emptyDirectories: [String]
    var collections: [BackupCollectionNode]
    /// 중단·취소·일부 실패로 끝난 세대면 false(복구가 저널로 만든 세대 포함) — 복원 화면에 표시한다.
    var complete: Bool
}

nonisolated struct BackupGenerationSummary: Codable, Hashable, Sendable {
    var generationID: String
    var sequence: Int
    var createdAt: Date
    var sessionID: String
    var entryCount: Int
    var totalBytes: Int64
    var complete: Bool
}

/// 정리 작업 요약(매니페스트에 남긴다 — 과거 이력은 지우지 않는다).
nonisolated struct BackupCleanupRecord: Codable, Hashable, Sendable {
    var operationID: String
    var completedAt: Date
    var objectIDs: [String]
    var untrackedPaths: [String]
    var trashedBytes: Int64
}

/// `BackupMetadata/backup_manifest.json` — 쓸 때마다 `sequence`를 올리고 `checksum`(자기 자신, checksum 칸 비움)을 넣는다.
nonisolated struct BackupManifest: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var backupRootID: String
    var sequence: Int
    var writtenAt: Date
    var generations: [BackupGenerationSummary]
    var objects: [String: BackupObject]
    var collections: [BackupCollectionNode]
    var cleanups: [BackupCleanupRecord]
    var checksum: String
}

// MARK: 중복 분석(지시서 §6) — 백업 전 검사와 기존 저장소 검사가 같은 엔진·같은 모델을 쓴다

nonisolated enum DuplicateKind: String, Codable, Sendable, CaseIterable {
    /// TYPE 1 — 같은 실제 파일을 여러 번 고름.
    case sameSourceReference
    /// TYPE 2 — 다른 경로, 같은 SHA-256.
    case sameContentDifferentPath
    /// TYPE 3 — 같은 콘텐츠가 다른 모음에.
    case duplicateCollectionMembership
    /// TYPE 4 — 대상의 같은 논리 경로에 이미 검증된 같은 콘텐츠.
    case existingDestinationCopy
    /// TYPE 5 — 이전 세대와 최신 세대에 같은 콘텐츠.
    case crossGeneration
    /// TYPE 6 — 이름은 같고 내용은 다름.
    case filenameCollision
    /// TYPE 7 — 확인 불가(접근·변경·중단·해시 실패) — 중복으로 표시하지 않는다.
    case unverified
}

nonisolated enum CleanupSafety: String, Codable, Sendable, CaseIterable {
    case safeCandidate = "SAFE_CANDIDATE"
    case preserveCollectionStructure = "PRESERVE_COLLECTION_STRUCTURE"
    case preserveBackupGeneration = "PRESERVE_BACKUP_GENERATION"
    case requiresReview = "REQUIRES_REVIEW"
    case unverified = "UNVERIFIED"
    case notDuplicate = "NOT_DUPLICATE"
}

/// 검사 대상 파일 하나(경로 기반 — 선반 원본·외장 백업 폴더 모두).
nonisolated struct DuplicateScanItem: Codable, Hashable, Sendable {
    var id: String
    var path: String
    /// 검사 루트(또는 백업 루트) 기준 상대 경로.
    var relativePath: String
    var size: Int64
    var modifiedNs: Int64
    var fileIdentity: String?
    var collectionIDs: [String] = []
    /// 매니페스트 객체(관리형 백업일 때).
    var objectID: String?
    /// 이 객체를 가리키는 세대 순번들.
    var generations: [Int] = []
    var sourceRecordID: String?
}

nonisolated struct DuplicateMember: Codable, Hashable, Sendable {
    var item: DuplicateScanItem
    var safety: CleanupSafety
    /// 남길 것으로 권하는 사본.
    var keepRecommended: Bool
    var reason: String
}

nonisolated struct DuplicateGroup: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var sha256: String
    var size: Int64
    var kinds: [DuplicateKind]
    var members: [DuplicateMember]
    /// 남는 사본을 빼고 정리했을 때의 논리 용량(실제 확보 공간 아님 — 휴지통은 비워야 공간이 돌아온다).
    var duplicateLogicalBytes: Int64 { size * Int64(max(0, members.count - 1)) }
}

nonisolated struct DuplicateScanError: Codable, Hashable, Sendable {
    var path: String
    var reason: String
}

nonisolated struct DuplicateScanReport: Codable, Hashable, Sendable {
    var id: String
    var rootPath: String
    var managed: Bool
    var startedAt: Date
    var completedAt: Date?
    var fileCount: Int
    var folderCount: Int
    var totalBytes: Int64
    var uniqueContentCount: Int
    var groups: [DuplicateGroup]
    /// 이름은 같지만 내용이 다른 경우(TYPE 6).
    var filenameCollisions: [[DuplicateScanItem]]
    var unverified: [DuplicateScanItem]
    var errors: [DuplicateScanError]
    var cancelled: Bool
}

// MARK: 주입 가능한 의존성(시험에서 바꿔 끼운다)

/// 신뢰 조건이 맞을 때만 쓰는 SHA-256 캐시(경로+크기+수정 시각+파일 식별자). 정리 실행 직전에는 쓰지 않고 다시 계산한다.
nonisolated struct BackupHashCacheKey: Codable, Hashable, Sendable {
    var path: String
    var size: Int64
    var modifiedNs: Int64
    var fileIdentity: String?
}

nonisolated protocol BackupHashCache: AnyObject, Sendable {
    func lookup(_ key: BackupHashCacheKey) -> String?
    func store(_ key: BackupHashCacheKey, sha256: String)
}

nonisolated final class InMemoryBackupHashCache: BackupHashCache, @unchecked Sendable {
    private var values: [BackupHashCacheKey: String] = [:]
    private let lock = NSLock()
    init() {}
    func lookup(_ key: BackupHashCacheKey) -> String? { lock.lock(); defer { lock.unlock() }; return values[key] }
    func store(_ key: BackupHashCacheKey, sha256: String) { lock.lock(); values[key] = sha256; lock.unlock() }
}

/// 휴지통(Core에는 휴지통 경로가 없다 — 앱은 FileManager.trashItem, 시험은 폴더로 옮기기).
nonisolated protocol BackupTrash: Sendable {
    /// 휴지통으로 옮기고 결과 위치를 돌려준다. 지원하지 않으면 던진다(영구 삭제로 바꾸지 않는다).
    func trash(_ url: URL) throws -> URL?
}

nonisolated struct SystemBackupTrash: BackupTrash {
    func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}

/// 작업 단계마다 부르는 결함 주입 지점(시험이 던지게 해 중단·충돌을 흉내 낸다).
nonisolated enum BackupFaultPoint: String, Sendable {
    case beforeTempCreate, afterStreamCopy, afterSync, afterReread, beforeCommitRename, afterCommitRename
    case beforeManifestWrite, afterManifestWrite, beforeDisplaceOldVersion, afterDisplaceOldVersion
    case beforeTrash, afterTrash, beforeRestoreCommit
}

/// 시험용: 앱이 그 자리에서 끝난 것처럼(항목 실패로 삼키지 않고 작업 전체를 멈춘다 — 저널만 남는다).
nonisolated struct BackupSimulatedCrash: Error, Sendable {}

nonisolated struct BackupFaults: Sendable {
    var hook: @Sendable (BackupFaultPoint) throws -> Void = { _ in }
    func check(_ point: BackupFaultPoint) throws { try hook(point) }
    static let none = BackupFaults()
}

nonisolated enum BackupError: Error, Equatable, Sendable {
    case destinationOffline
    case identityMismatch(expected: String, found: String?)
    case readOnly
    case insufficientSpace(needed: Int64, available: Int64)
    case fileTooLarge(path: String, limit: Int64)
    case overlap(String)
    case checksumMismatch(path: String)
    case sourceChanged(path: String)
    case manifestInvalid(String)
    case cancelled
    case io(String)
}
