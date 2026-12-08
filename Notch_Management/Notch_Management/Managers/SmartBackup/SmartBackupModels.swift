import Foundation

// MARK: - Smart Backup 화면 상태 모델 (v0.1.3 B7)
//
// 컨트롤러(MainActor)가 게시하는 값과, 작업 큐에서 쓰는 작은 도우미(취소 상자·진행 조절기). 도우미는 nonisolated(프로젝트 기본 격리가 MainActor).

enum SmartBackupTab: String, CaseIterable, Hashable, Identifiable {
    case backup, analyze, manage, restore, history
    var id: String { rawValue }

    var label: String {
        switch self {
        case .backup: return "백업"
        case .analyze: return "분석"
        case .manage: return "관리"
        case .restore: return "복원"
        case .history: return "기록"
        }
    }

    var icon: String {
        switch self {
        case .backup: return "externaldrive.badge.plus"
        case .analyze: return "doc.text.magnifyingglass"
        case .manage: return "checklist"
        case .restore: return "arrow.uturn.backward.circle"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

/// 작업 종류(한 번에 하나 — 전용 직렬 큐).
enum SmartBackupJobKind: String, Equatable {
    case prepare, backup, audit, cleanup, verify, restore, recovery, destination

    var label: String {
        switch self {
        case .prepare: return "백업 분석"
        case .backup: return "백업"
        case .audit: return "저장소 검사"
        case .cleanup: return "정리"
        case .verify: return "백업 검증"
        case .restore: return "복원"
        case .recovery: return "작업 복구"
        case .destination: return "백업 위치 확인"
        }
    }
}

nonisolated struct SmartBackupProgress: Equatable, Sendable {
    var phase: BackupJobState
    var filesDone: Int
    var filesTotal: Int
    var bytesDone: Int64
    var bytesTotal: Int64
    var current: String?

    var fraction: Double? {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        if filesTotal > 0 { return min(1, Double(filesDone) / Double(filesTotal)) }
        return nil
    }

    init(phase: BackupJobState, filesDone: Int = 0, filesTotal: Int = 0, bytesDone: Int64 = 0, bytesTotal: Int64 = 0, current: String? = nil) {
        self.phase = phase
        self.filesDone = filesDone
        self.filesTotal = filesTotal
        self.bytesDone = bytesDone
        self.bytesTotal = bytesTotal
        self.current = current
    }

    init(_ p: BackupProgress) {
        self.init(phase: p.phase, filesDone: p.filesDone, filesTotal: p.filesTotal, bytesDone: p.bytesDone, bytesTotal: p.bytesTotal, current: p.current)
    }

    init(_ p: DuplicateAnalysisProgress) {
        let phase: BackupJobState = p.phase == .enumerating ? .scanning : .analyzing
        self.init(phase: phase, filesDone: p.completedFiles, filesTotal: p.totalFiles, bytesDone: p.completedBytes, bytesTotal: p.totalBytes,
                  current: SmartBackupFormat.analysisPhase(p.phase))
    }
}

/// 진행 중인 작업 하나(화면 상단 진행 막대).
struct SmartBackupJob: Identifiable, Equatable {
    let id: String
    let kind: SmartBackupJobKind
    var state: BackupJobState
    var progress: SmartBackupProgress?
    var message: String?
    let startedAt: Date
    /// 작업이 쓰거나 읽는 매체 위 루트(realpath) — 분리 알림과 비교한다.
    let rootPath: String?
    let cancellable: Bool
}

/// 마운트된 볼륨 + 대상 자격(이유는 화면에 그대로).
nonisolated struct SmartBackupVolume: Identifiable, Equatable, Sendable {
    var info: BackupVolumeInfo
    var eligible: Bool
    var reason: String?
    var id: String { info.mountPath }
}

/// 저장한 대상 + 지금 연결 상태.
nonisolated struct SmartBackupDestinationStatus: Identifiable, Equatable, Sendable {
    var destination: BackupDestination
    var check: BackupDestinationCheck
    var id: String { destination.id }
    var isOnline: Bool { check.availability == .online }
    var root: URL? { isOnline ? check.root : nil }
    var displayName: String {
        let rel = destination.rootRelativePath
        return rel.isEmpty ? destination.lastKnownVolumeName : "\(destination.lastKnownVolumeName)/\(rel)"
    }
}

/// 백업 원본(선반 선택·모음·프로필).
nonisolated enum SmartBackupSource: Equatable, Sendable {
    case traySelection(fileIDs: [String], folderIDs: [String], unregistered: Int)
    case collections([String])
    case profile(BackupProfile)

    var selection: BackupSelection {
        switch self {
        case .traySelection(let files, let folders, _): return BackupSelection(fileIDs: files, folderIDs: folders, collectionIDs: [])
        case .collections(let ids): return BackupSelection(fileIDs: [], folderIDs: [], collectionIDs: ids)
        case .profile(let p): return p.selection
        }
    }

    var profile: BackupProfile? { if case .profile(let p) = self { return p } else { return nil } }
}

/// 백업 전 분석이 끝난 상태(미리보기). 실행 직전에 원본을 다시 읽어 같을 때만 쓴다.
nonisolated struct BackupPreparation: Identifiable, Sendable {
    let id: String
    var source: SmartBackupSource
    var sourceLabel: String
    var destination: BackupDestination
    var root: URL
    var volume: BackupVolumeInfo?
    var snapshot: BackupSourceSnapshot
    var plan: BackupPlan
    var report: DuplicateScanReport
    var preview: BackupPreviewSummary
    var overlapProblem: String?
    /// 실행 직전 다시 만든 계획이면 이유(원본 변경 등) — 다시 확인해야 시작할 수 있다.
    var replannedReason: String?
    var preparedAt: Date

    var blockingProblems: [String] {
        var problems = plan.blockingProblems
        if let overlapProblem { problems.insert(overlapProblem, at: 0) }
        if plan.items.isEmpty { problems.append("백업할 파일이 없습니다.") }
        return problems
    }
    var canStart: Bool { blockingProblems.isEmpty }
}

/// 백업 결과(화면용).
nonisolated struct SmartBackupRunSummary: Equatable, Sendable {
    var result: BackupRunResult
    var session: BackupSessionRecord
    var excluded: [BackupExcludedSource]
    var interruptionMessage: String?
}

/// 정리 화면의 선택 가능한 항목 하나.
nonisolated struct SmartBackupCleanupCandidate: Identifiable, Hashable, Sendable {
    var item: DuplicateScanItem
    var groupID: String
    var sha256: String
    var safety: CleanupSafety
    var reason: String
    var keepRecommended: Bool
    var id: String { item.path }
}

// MARK: - 작업 큐 도우미

/// 취소 상자 — 화면(메인)이 켜고 작업 큐가 읽는다. 매체 분리면 이유를 함께 남긴다(상태 INTERRUPTED).
nonisolated final class SmartBackupCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var interruption: String?

    init() {}

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var interruptionReason: String? { lock.lock(); defer { lock.unlock() }; return interruption }

    func cancel() { lock.lock(); cancelled = true; lock.unlock() }

    func interrupt(_ reason: String) {
        lock.lock()
        cancelled = true
        if interruption == nil { interruption = reason }
        lock.unlock()
    }
}

/// 진행 알림 조절기 — 1MiB마다 오는 진행을 약 0.1초마다 한 번만 메인으로 보낸다(단계가 바뀌거나 끝나면 바로).
nonisolated final class SmartBackupProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private var lastPhase: BackupJobState?
    private let interval: TimeInterval

    init(interval: TimeInterval = 0.1) { self.interval = interval }

    func shouldEmit(_ p: SmartBackupProgress) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        let finished = p.filesTotal > 0 && p.filesDone >= p.filesTotal
        guard p.phase != lastPhase || finished || now.timeIntervalSince(last) >= interval else { return false }
        last = now
        lastPhase = p.phase
        return true
    }
}

/// 미리 아는 SHA-256(재사용 항목: 세대에 기록된 원본 지문 = 지금 지문)을 먼저 보고, 없으면 DB 캐시를 쓴다.
/// 세대 기록은 복사하며 계산하고 원본 지문 전후가 같음을 확인한 값이라 신뢰 캐시와 같은 조건이다(경로·크기·시각·식별자 일치).
nonisolated final class SmartBackupSeededHashCache: BackupHashCache, @unchecked Sendable {
    private let seeded: [BackupHashCacheKey: String]
    private let base: BackupHashCache?

    init(seeded: [BackupHashCacheKey: String], base: BackupHashCache?) {
        self.seeded = seeded
        self.base = base
    }

    func lookup(_ key: BackupHashCacheKey) -> String? { seeded[key] ?? base?.lookup(key) }
    func store(_ key: BackupHashCacheKey, sha256: String) { base?.store(key, sha256: sha256) }
}

// MARK: - 표시 형식

nonisolated enum SmartBackupFormat {
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

    static func count(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func state(_ s: BackupJobState) -> String {
        switch s {
        case .created: return "준비"
        case .scanning: return "원본 확인 중"
        case .analyzing: return "분석 중"
        case .ready: return "준비됨"
        case .copying: return "복사 중"
        case .verifying: return "검증 중"
        case .committing: return "기록 중"
        case .completed: return "완료"
        case .partial: return "일부 완료"
        case .failed: return "실패"
        case .cancelled: return "취소됨"
        case .interrupted: return "중단됨"
        case .recoverable: return "복구 가능"
        }
    }

    static func analysisPhase(_ p: DuplicateAnalysisProgress.Phase) -> String {
        switch p {
        case .enumerating: return "폴더 열거"
        case .grouping: return "후보 묶기"
        case .hashing: return "내용 해시(SHA-256)"
        case .classifying: return "분류"
        case .done: return "완료"
        }
    }

    static func availability(_ a: BackupAvailability) -> String {
        switch a {
        case .online: return "연결됨"
        case .offline: return "연결 안 됨"
        case .identityMismatch: return "다른 매체"
        case .readOnly: return "읽기 전용"
        case .unsupported: return "지원 안 함"
        }
    }

    static func safety(_ s: CleanupSafety) -> String {
        switch s {
        case .safeCandidate: return "안전 후보"
        case .preserveCollectionStructure: return "모음 구조 보존"
        case .preserveBackupGeneration: return "세대 보존"
        case .requiresReview: return "확인 필요"
        case .unverified: return "확인 불가"
        case .notDuplicate: return "중복 아님"
        }
    }

    static func kind(_ k: DuplicateKind) -> String {
        switch k {
        case .sameSourceReference: return "같은 원본 중복 참조"
        case .sameContentDifferentPath: return "다른 경로 같은 내용"
        case .duplicateCollectionMembership: return "여러 모음에 같은 내용"
        case .existingDestinationCopy: return "기존 백업과 같음"
        case .crossGeneration: return "여러 세대"
        case .filenameCollision: return "이름 충돌"
        case .unverified: return "확인 불가"
        }
    }

    static func sessionKind(_ k: BackupSessionKind) -> String {
        switch k {
        case .backup: return "백업"
        case .restore: return "복원"
        case .cleanup: return "정리"
        case .audit: return "검사"
        }
    }

    static func excludedReason(_ reason: String) -> String {
        switch reason {
        case "symlink": return "심볼릭 링크(따라가지 않음)"
        case "special": return "특수 파일"
        case "unreadable": return "읽을 수 없음"
        case "missing": return "파일 없음"
        case "too-deep": return "폴더가 너무 깊음"
        case "changed-during-scan": return "검사 중 변경"
        case "changed-during-hash": return "해시 중 변경"
        case "too-large-for-destination": return "대상 파일 크기 한도 초과"
        case "source-changed": return "복사 중 원본 변경"
        case "checksum-mismatch": return "검증 실패(SHA-256 불일치)"
        case "destination-offline": return "대상 연결 끊김"
        case "cancelled": return "취소됨"
        default: return reason
        }
    }
}
