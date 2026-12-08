import AppKit
import Combine

// MARK: - SmartArchiveController
//
// File Tray · NotchBridge와 Smart Archive(Core) 사이의 MainActor 어댑터. 무거운 일(동기화·분석·분류·이동)은 work 큐에서 한다.
//   수신함 동기화   ← FileTrayStore.onScanned (스캔마다)
//   송수신 이력     ← NotchBridgeController.snapshot (끝난 전송을 ID로 upsert — 엔진은 바꾸지 않는다)
//   분석            → 메타데이터·해시(256MB 이하 전체, 그보다 크면 quick hash) → 분류 제안·보관 기간 갱신
//   이동            ← 사용자가 검토 화면에서 승인한 항목만
// 일반 앱 모드에서만 파일 DB를 연다. 테스트·UI 테스트는 메모리 DB라 사용자 데이터를 건드리지 않는다.

@MainActor
final class SmartArchiveController: ObservableObject {
    @Published var proposals: [ArchiveProposal] = []
    @Published private(set) var retention: ArchiveRetentionSummary?
    @Published private(set) var recordsByPath: [String: ArchiveFileRecord] = [:]
    @Published private(set) var analysisRemaining = 0
    @Published private(set) var historyEntries: [ArchiveHistoryEntry] = []
    @Published private(set) var historyTotal = 0
    @Published var historyQuery = ArchiveHistoryQuery(limit: 80) {
        didSet { if historyQuery != oldValue { scheduleHistoryQuery() } }
    }
    @Published var rules: [ArchiveRule] = []
    @Published var archiveRoot: URL
    @Published var lastBatch: SmartArchiveBatchResult?
    /// 모음(v0.1.2_B3) — 목록 요약과 파일별 소속 이름(트레이 행·상세).
    @Published private(set) var collections: [ArchiveCollectionSummary] = []
    @Published private(set) var collectionNamesByFile: [String: [String]] = [:]
    @Published var isWorking = false
    @Published var lastError: String?
    /// 수리 2차(v5): 수신함 숨김 경로 · 이미 보관된 내용(경로 → 보관본) · 모음별 Auto-Review 상태 · 중복 정리 보관함 합계.
    @Published private(set) var hiddenInboxPaths: Set<String> = []
    @Published private(set) var archivedTwins: [String: ArchiveArchivedTwin] = [:]
    @Published private(set) var reviews: [String: ArchiveCollectionReview] = [:]
    @Published private(set) var quarantineTotals = ArchiveQuarantineSummary()
    @Published var autoReviewEnabled = true
    /// 진행 중인 폴더 안 파일 분석(v0.1.3 B9) — 세부 분류 화면이 진행률을 보인다.
    @Published var classificationProgress: ClassificationAnalysisProgress?
    var classificationCancel: ClassificationCancelFlag?
    /// Auto-Review(사진 분석) 전용 큐 — 오래 걸려도 보관·이동(work 큐)을 막지 않는다. 격리만 work 큐와 직렬화한다.
    let reviewQueue = DispatchQueue(label: "app.notch.smartarchive.review", qos: .utility)
    var reviewsInFlight: Set<String> = []
    /// 보관 직후 자동 검사의 대상 파일(모음별) — 분석 중에 또 보관되면 합쳐 다음 실행에 넘긴다.
    var reviewFocus: [String: Set<String>] = [:]
    var reviewRerun: [String: String] = [:]
    /// Activity Glow(Build 4) — 보관·격리·복원·Auto-Review 진행을 알린다. NotchWindowController가 연결한다(없으면 알리지 않음).
    weak var activity: NotchActivityCenter?
    /// Auto-Review 독립 창 열기(Build 4) — NotchWindowController가 연결한다. nil이면 화면이 시트로 연다.
    var presentAutoReview: ((String, AutoReviewSheet.Tab) -> Void)?
    /// Smart Backup(v0.1.3 B7) — 같은 DB를 쓰는 백업 컨트롤러와 독립 창(선반의 백업 영역에서 연다).
    private(set) lazy var smartBackup: SmartBackupController = {
        let backup = SmartBackupController(archive: self)
        backup.presentWindow = { [weak self] tab in self?.smartBackupWindow.show(tab: tab) }
        return backup
    }()
    private(set) lazy var smartBackupWindow = SmartBackupWindowController(backup: smartBackup, archive: self, defaults: .standard)

    let store: ArchiveStore?
    let mover: ArchiveMover?
    let work = DispatchQueue(label: "app.notch.smartarchive", qos: .utility)
    private var cancellables = Set<AnyCancellable>()
    private var committedStates: [UUID: BridgeTransferState] = [:]
    private var analysisTask: Task<Void, Never>?
    private var refreshItem: DispatchWorkItem?
    private var historyItem: DispatchWorkItem?
    private(set) weak var tray: FileTrayStore?
    private(set) weak var bridge: NotchBridgeController?
    private var attached = false
    private let localDevice = Host.current().localizedName ?? "Mac"

    static let archiveRootKey = "archive.root"
    static var defaultArchiveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Personal Archive", isDirectory: true)
    }

    /// 일반 앱 모드에서만 파일 DB(QA 번들은 NOTCH_QA_DATA_ROOT 아래). 그 밖에는 nil → 메모리 DB.
    static func defaultDatabaseURL(mode: RuntimeMode? = nil) -> URL? {
        guard (mode ?? LaunchPolicy.current) == .app else { return nil }
        return SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/SmartArchive").appendingPathComponent("archive.sqlite")
    }

    convenience init() {
        self.init(databaseURL: Self.defaultDatabaseURL())
    }

    init(databaseURL: URL?) {
        var opened: ArchiveStore?
        do {
            opened = try ArchiveStore(database: ArchiveDatabase(url: databaseURL))
        } catch {
            NSLog("[SmartArchive] database open failed: %@", String(describing: error))
        }
        store = opened
        mover = opened.map(ArchiveMover.init(store:))
        let saved = (try? opened?.setting(Self.archiveRootKey)).flatMap { $0 }
        archiveRoot = saved.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultArchiveRoot
        rules = (try? opened?.rules()) ?? []
        autoReviewEnabled = ((try? opened?.setting(Self.autoReviewKey)).flatMap { $0 }) != "0"
        if opened == nil { lastError = "파일 기록 저장소를 열지 못했습니다 — 트레이 기본 기능은 그대로 동작합니다." }
    }

    // MARK: 연결

    /// File Tray와 NotchBridge에 붙는다(한 번만). 레거시 이력 이전 → 이동 저널 복구 → 수신함 동기화 순서.
    func attach(tray: FileTrayStore, bridge: NotchBridgeController) {
        attach(tray: tray, bridge: bridge, legacyHistoryURL: Self.legacyHistoryURL())
    }

    func attach(tray: FileTrayStore, bridge: NotchBridgeController, legacyHistoryURL: URL?) {
        guard !attached else { return }
        attached = true
        self.tray = tray
        self.bridge = bridge
        // 수신 파일 재스캔은 기록 저장소가 열리지 않아도 동작해야 한다(File Tray 기본 기능).
        tray.follow(bridge)
        guard let store, let mover else { return }
        smartBackup.attach(tray: tray)   // v0.1.3 B7: 멈춘 작업 표시 · 연결된 백업 매체의 끝나지 않은 저널 복구 · 마운트 알림
        tray.onScanned = { [weak self] items, root in self?.inboxDidChange(items, root: root) }
        tray.onRemoved = { [weak self] urls in self?.markRemoved(urls) }
        bridge.$snapshot
            .map(\.transfers)
            .removeDuplicates()
            .sink { [weak self] transfers in self?.commitFinished(transfers) }
            .store(in: &cancellables)
        let device = localDevice
        let legacyRoot = archiveRoot.path
        work.async {
            if let url = legacyHistoryURL, let data = try? Data(contentsOf: url),
               let records = try? BridgeJSON.decoder().decode([BridgeTransferRecord].self, from: data) {
                if let result = try? store.importLegacyHistory(Self.canonicalized(records), localDevice: device) {
                    NSLog("[SmartArchive] legacy history imported %d (skipped %d)", result.imported, result.skipped)
                }
            }
            let recovered = mover.recover()
            if !recovered.isEmpty { NSLog("[SmartArchive] recovered %d archive operations", recovered.count) }
            // v3: 이전에 연/월 폴더로 보관한 파일을 실제 폴더별 "이전 보관" 모음에 연결(파일 이동 없음, 한 번만).
            if let linked = try? store.linkLegacyArchiveFolders(root: legacyRoot), linked > 0 {
                NSLog("[SmartArchive] linked %d legacy archive folders as collections", linked)
            }
            // v4: 모음 폴더(이전 보관 폴더 포함)에 이미 보관된 파일의 물리 모음을 한 번 채운다(파일 이동 없음).
            if let assigned = try? store.backfillPrimaryCollections(root: legacyRoot), assigned > 0 {
                NSLog("[SmartArchive] linked %d archived files to their physical collection", assigned)
            }
            // v5: 분석 도중 꺼진 Auto-Review는 이어서(이 빌드에서 시작된 것만 — 기존 모음은 자동으로 시작하지 않는다).
            let resumed = (try? store.requeueInterruptedReviews()) ?? []
            if !resumed.isEmpty {
                Task { @MainActor in resumed.forEach { self.queueAutoReview($0, trigger: "resume") } }
            }
        }
        inboxDidChange(tray.items, root: tray.saveFolderURL)
        scheduleHistoryQuery()
    }

    /// 기록에 보일 상대 기기 이름 — 사용자 별칭(지문 기준)이 있으면 별칭.
    func peerName(_ entry: ArchiveHistoryEntry) -> String {
        guard !entry.peerFingerprint.isEmpty, let bridge else { return entry.peerAlias }
        return bridge.displayName(fingerprint: entry.peerFingerprint, original: entry.peerAlias)
    }

    nonisolated static func addedToDirectoryDate(_ path: String) -> Date? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
    }

    static func legacyHistoryURL() -> URL {
        SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/NotchBridge").appendingPathComponent("transfer-history.json")
    }

    // MARK: 수신함 · 이력 공급

    func inboxDidChange(_ items: [FileTrayItem], root: URL) {
        guard let store else { return }
        let files = items.map { ArchiveInboxFile(path: ArchivePaths.canonical($0.url), name: $0.name, size: $0.fileSize,
                                                 addedAt: $0.addedAt, origin: $0.origin, isDirectory: $0.isDir,
                                                 addedToDirectoryAt: $0.addedToDirectoryAt) }
        let rootPath = ArchivePaths.directory(root)
        work.async {
            do {
                try store.syncInbox(files, root: rootPath)
                // v1에서 넘어온(또는 v1 시절 아카이브했다가 되돌린) 수신함 레코드의 빈 유입 시각을 근거로 채운다.
                let filled = try store.backfillInboxEntries(root: rootPath, dateAdded: Self.addedToDirectoryDate)
                if filled > 0 { NSLog("[SmartArchive] inbox entry time backfilled for %d records", filled) }
            } catch {
                NSLog("[SmartArchive] inbox sync failed: %@", String(describing: error))
            }
            Task { @MainActor in
                self.startAnalysis()
                self.scheduleRefresh()
            }
        }
    }

    private func markRemoved(_ urls: [URL]) {
        guard let store else { return }
        let paths = urls.map(ArchivePaths.canonical)
        work.async {
            do {
                try store.markRemoved(paths: paths)
            } catch {
                NSLog("[SmartArchive] mark removed failed: %@", String(describing: error))
            }
        }
    }

    /// 끝난 전송(완료·실패·취소)을 영구 이력에 반영한다. 같은 상태는 한 번만 보낸다(재시도로 상태가 바뀌면 다시 반영).
    func commitFinished(_ transfers: [BridgeTransferRecord]) {
        guard let store else { return }
        var finished = transfers.filter { ArchiveStore.result(of: $0.state) != nil && committedStates[$0.id] != $0.state }
        guard !finished.isEmpty else { return }
        finished.forEach { committedStates[$0.id] = $0.state }
        finished = Self.canonicalized(finished)
        let device = localDevice
        work.async {
            for record in finished {
                do {
                    try store.commitTransfer(record, localDevice: device)
                } catch {
                    NSLog("[SmartArchive] history commit failed: %@", String(describing: error))
                }
            }
            Task { @MainActor in
                self.scheduleHistoryQuery()
                self.scheduleRefresh()
            }
        }
    }

    /// 전송 기록의 파일 경로를 트레이 레코드와 같은 정규 경로로 바꾼다(심볼릭 링크가 있는 저장 폴더에서도 같은 파일 = 같은 키).
    nonisolated static func canonicalized(_ records: [BridgeTransferRecord]) -> [BridgeTransferRecord] {
        records.map { record in
            var copy = record
            for index in copy.files.indices {
                if let path = copy.files[index].path { copy.files[index].path = ArchivePaths.canonical(URL(fileURLWithPath: path)) }
            }
            return copy
        }
    }

    // MARK: 분석

    /// 대기 중인 파일을 백그라운드에서 분석한다(동시 2개). 앱이 꺼졌다 켜지면 대기열(analysis_state)에서 이어 간다.
    func startAnalysis() {
        guard analysisTask == nil, let store else { return }
        analysisTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let batch = (try? store.pendingAnalysis(limit: 6)) ?? []
                if batch.isEmpty { break }
                let pendingTotal = (try? store.db.perform { try $0.scalarInt("SELECT COUNT(*) FROM file_records WHERE analysis_state = 'pending'") }) ?? 0
                await self?.analysisProgressed(remaining: Int(pendingTotal))
                await withTaskGroup(of: Void.self) { group in
                    for (index, record) in batch.enumerated() {
                        if index >= 2 { await group.next() }
                        group.addTask { await Self.analyze(record, store: store) }
                    }
                }
                await self?.scheduleRefresh()
            }
            await self?.analysisFinished()
        }
    }

    private func analysisProgressed(remaining: Int) { analysisRemaining = remaining }

    private func analysisFinished() {
        analysisRemaining = 0
        analysisTask = nil
        scheduleRefresh()
    }

    nonisolated static func analyze(_ record: ArchiveFileRecord, store: ArchiveStore) async {
        guard let path = record.currentPath else { return }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            try? store.saveAnalysis(id: record.id, metadata: record.metadata, sha256: nil, quickHash: nil, error: "파일 없음")
            return
        }
        let metadata = await ArchiveMetadataExtractor.extract(from: url)
        var sha: String?
        var quick: String?
        do {
            if record.sha256 == nil && record.size <= ArchiveHashing.analysisFullHashLimit {
                sha = try ArchiveHashing.sha256(of: url)
            } else if record.size > 64 << 20 {
                quick = try ArchiveHashing.quickHash(of: url, size: record.size)
            }
            try store.saveAnalysis(id: record.id, metadata: metadata, sha256: sha, quickHash: quick, error: nil)
        } catch {
            try? store.saveAnalysis(id: record.id, metadata: metadata, sha256: nil, quickHash: nil, error: String(describing: error))
        }
    }

    // MARK: 제안 · 보관 기간 갱신

    func scheduleRefresh() {
        refreshItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refreshNow() }
        }
        refreshItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func refreshNow() {
        guard let store else { return }
        let root = archiveRoot.path
        work.async {
            let inbox = (try? store.inboxFiles()) ?? []
            let archived = (try? store.files(where: "lifecycle = 'ARCHIVED' AND sha256 IS NOT NULL")) ?? []
            let rules = (try? store.rules()) ?? []
            let dismissed = (try? store.dismissedProposalKeys()) ?? []
            let summaries = (try? store.collectionSummaries()) ?? []
            let names = (try? store.collectionNamesByFile()) ?? [:]
            let proposals = ArchiveClassifier.propose(ArchiveClassifierInput(
                inbox: inbox, archived: archived, rules: rules, root: root, dismissed: dismissed,
                assigned: (try? store.userAssignedFileIDs()) ?? [],
                collectionNames: Dictionary(summaries.map { ($0.collection.id, $0.collection.name) }, uniquingKeysWith: { a, _ in a }),
                exclusions: (try? store.collectionExclusions()) ?? [:]))
            let retention = try? store.retentionSummary()
            let byPath = Dictionary(inbox.compactMap { r in r.currentPath.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
            let hidden = (try? store.hiddenInboxPaths()) ?? []
            let twins = (try? store.archivedTwinsOfInbox()) ?? [:]
            let reviews = (try? store.collectionReviews()) ?? [:]
            let quarantine = (try? store.quarantineSummary()) ?? ArchiveQuarantineSummary()
            Task { @MainActor in
                self.hiddenInboxPaths = hidden
                self.archivedTwins = twins
                self.reviews = reviews
                self.quarantineTotals = quarantine
                self.proposals = proposals
                self.retention = retention
                self.recordsByPath = byPath
                self.rules = rules
                self.collections = summaries
                self.collectionNamesByFile = names
            }
        }
    }

    // MARK: 이력 검색

    func scheduleHistoryQuery(debounce: TimeInterval = 0.2) {
        historyItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.runHistoryQuery() }
        }
        historyItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func runHistoryQuery() {
        guard let store else { return }
        let query = historyQuery
        work.async {
            let entries = (try? store.history(query)) ?? []
            let total = (try? store.historyCount(query)) ?? 0
            Task { @MainActor in
                guard self.historyQuery == query else { return }
                self.historyEntries = entries
                self.historyTotal = total
            }
        }
    }

    func loadMoreHistory() {
        guard historyEntries.count < historyTotal else { return }
        historyQuery.limit += 80
    }
}

/// 승인한 아카이브 묶음의 결과 — 결과 배너와 Undo에 쓴다.
struct SmartArchiveBatchResult: Equatable {
    var batchID: String
    var moved: Int
    var failures: [String]
    var undone = false
    var destinations: [String]
    /// 실패한 파일 — "실패한 파일만 다시 시도"(모음 보관).
    var failedFileIDs: [String] = []
    var collectionID: String? = nil
}
