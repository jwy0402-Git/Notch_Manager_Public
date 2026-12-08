import AppKit

// MARK: - SmartArchiveController — 사용자 동작
//
// 이동은 검토 화면에서 사용자가 승인한 항목만 한다. "이미 있는 파일"(완전 중복)은 이동 승인과 따로, 카드에서 고른 처리만 한다
// (숨기기 · 휴지통 · 둘 다 보관) — 자동으로 지우지 않는다.
// 이력 삭제·초기화는 실제 파일을 건드리지 않고, 전송 중이거나 아카이브 이동 중이면 거부한다.

/// "이미 있는 파일" 처리(Build 4 개선) — 고른 결과가 그대로 일어난다(아무것도 하지 않는 선택지는 없다).
enum SmartArchiveDuplicateChoice: String, CaseIterable {
    case hide, trash, keepBoth

    var label: String {
        switch self {
        case .hide: return "숨기기(파일 유지)"
        case .trash: return "휴지통으로"
        case .keepBoth: return "둘 다 보관"
        }
    }

    var explanation: String {
        switch self {
        case .hide: return "수신함 목록에서만 숨깁니다 — 파일은 그대로 있고 '보기 › 숨긴 항목'에서 다시 표시할 수 있습니다."
        case .trash: return "수신함의 사본을 휴지통으로 보냅니다(복구 가능). 보내기 직전에 파일마다 짝 파일과 지금 내용이 같은지 다시 확인하고, 다르면 건너뜁니다."
        case .keepBoth: return "보관본과 같은 모음 폴더에 새 이름으로 함께 보관하고, 두 사본 모두 '보존 고정'으로 둡니다(Auto-Review가 격리하지 않음)."
        }
    }

    func actionTitle(_ count: Int) -> String {
        switch self {
        case .hide: return "중복 \(count)개 숨기기"
        case .trash: return "중복 \(count)개 휴지통으로…"
        case .keepBoth: return "둘 다 보관 — \(count)개 이동"
        }
    }
}

/// 중복 처리 결과 — 검토 화면 카드에 그대로 보인다.
struct SmartArchiveDuplicateOutcome: Equatable {
    var choice: SmartArchiveDuplicateChoice
    var done = 0
    var skipped: [String] = []

    var message: String {
        let verb: String
        switch choice {
        case .hide: verb = "숨겼습니다"
        case .trash: verb = "휴지통으로 보냈습니다"
        case .keepBoth: verb = "함께 보관했습니다"
        }
        var text = "\(done)개를 \(verb)."
        if !skipped.isEmpty { text += " 건너뜀 \(skipped.count)개 — " + skipped.prefix(3).joined(separator: " · ") + (skipped.count > 3 ? " …" : "") }
        return text
    }
}

extension SmartArchiveController {
    // MARK: 승인 · 이동 · Undo

    /// 승인한 제안 항목을 옮긴다. "이미 있는 파일"은 여기서 옮기지 않는다 — 카드의 처리(resolveDuplicates)로만.
    func approve(_ items: [ArchiveProposalItem]) {
        guard let mover, let store, !isWorking else { return }
        let requests = items.filter { $0.duplicateOf == nil && !$0.destinationDirectory.isEmpty }
            .map { ArchiveMoveRequest(fileID: $0.fileID, destinationDirectory: $0.destinationDirectory) }
        guard !requests.isEmpty else { return }
        isWorking = true
        beginActivity(.archiving, detail: "파일 \(requests.count)개")
        let batchID = UUID().uuidString
        work.async {
            let outcomes = mover.archive(requests, batchID: batchID)
            let failures = outcomes.compactMap { outcome in
                outcome.error.map { error in
                    let name = (try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID
                    return "\(name): \(error.description)"
                }
            }
            let destinations = Array(Set(outcomes.compactMap { $0.destination.map { ($0 as NSString).deletingLastPathComponent } })).sorted()
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.archiving, failed: !failures.isEmpty && failures.count == outcomes.count, detail: "보관 \(outcomes.count - failures.count)개")
                self.lastBatch = SmartArchiveBatchResult(batchID: batchID, moved: outcomes.count - failures.count,
                                                         failures: failures, destinations: destinations)
                self.afterFileMovement()
            }
        }
    }

    func undoLastBatch() {
        guard let mover, let batch = lastBatch, !batch.undone, !isWorking else { return }
        isWorking = true
        beginActivity(.restoring, detail: "되돌리기")
        let root = archiveRoot.path
        let store = self.store
        work.async {
            let outcomes = mover.undo(batchID: batch.batchID)
            let failures = outcomes.compactMap { $0.error?.description }
            if let store { ArchiveSubgroupExecutor.cleanupEmptySubgroups(store: store, root: root) }
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.restoring, failed: !failures.isEmpty && failures.count == outcomes.count, detail: "되돌리기")
                self.lastBatch?.undone = true
                self.lastBatch?.failures = failures
                self.afterFileMovement()
            }
        }
    }

    func dismissBatchResult() { lastBatch = nil }

    // MARK: 이미 있는 파일(완전 중복) 처리 — Build 4 개선

    /// 고른 처리를 실행한다. 숨기기 = DB 표시만 · 휴지통 = 파일마다 짝과 지금 내용을 다시 확인한 뒤 수신함의 기존 휴지통 경로로
    /// · 둘 다 보관 = 보관본과 같은 폴더(같은 모음)에 새 이름으로, 두 사본 보존 고정. 확인에서 어긋난 파일은 건너뛰고 이유를 돌려준다.
    func resolveDuplicates(_ items: [ArchiveProposalItem], choice: SmartArchiveDuplicateChoice,
                           completion: @escaping @MainActor (SmartArchiveDuplicateOutcome) -> Void) {
        let duplicates = items.filter { $0.duplicateOf != nil }
        guard let store, let mover, !duplicates.isEmpty else { completion(SmartArchiveDuplicateOutcome(choice: choice)); return }
        guard !isWorking else { completion(SmartArchiveDuplicateOutcome(choice: choice, skipped: ["다른 이동이 진행 중입니다"])); return }
        switch choice {
        case .hide:
            let paths = duplicates.compactMap { (try? store.file(id: $0.fileID))??.currentPath }.map { ArchivePaths.canonical(URL(fileURLWithPath: $0)) }
            work.async {
                let hidden = (try? store.setInboxHidden(paths: paths, hidden: true)) ?? 0
                Task { @MainActor in
                    self.scheduleRefresh()
                    completion(SmartArchiveDuplicateOutcome(choice: choice, done: hidden,
                                                            skipped: hidden < duplicates.count ? ["\(duplicates.count - hidden)개는 이미 숨겼거나 수신함에 없음"] : []))
                }
            }
        case .trash:
            isWorking = true
            beginActivity(.duplicateQuarantining, detail: "중복 \(duplicates.count)개 휴지통으로")
            work.async {
                let active = Set((try? store.activeOperationFileIDs()) ?? [])
                var verified: Set<String> = []
                var skipped: [String] = []
                for item in duplicates {
                    let copy = (try? store.file(id: item.fileID)) ?? nil
                    let twin = item.duplicateOfID.flatMap { (try? store.file(id: $0)) ?? nil }
                    if let reason = ArchiveDuplicateCleanup.verify(copy: copy, twin: twin, activeFileIDs: active) {
                        skipped.append("\(copy?.fileName ?? item.fileID): \(reason)")
                    } else if let path = copy?.currentPath {
                        verified.insert(ArchivePaths.canonical(URL(fileURLWithPath: path)))
                    }
                }
                let skippedSoFar = skipped
                let verifiedPaths = verified
                Task { @MainActor in
                    var outcome = SmartArchiveDuplicateOutcome(choice: choice, skipped: skippedSoFar)
                    if let tray = self.tray {
                        // 수신함의 기존 휴지통 경로 — 기록을 "삭제됨"으로, 빈 날짜 폴더 정리, 다시 스캔
                        let ids = Set(tray.items.filter { verifiedPaths.contains(ArchivePaths.canonical($0.url)) }.map(\.id))
                        if ids.count < verifiedPaths.count { outcome.skipped.append("\(verifiedPaths.count - ids.count)개: 수신함 목록에 없음") }
                        let failures = ids.isEmpty ? 0 : tray.trashItems(ids)
                        outcome.done = ids.count - failures
                        if failures > 0 { outcome.skipped.append("\(failures)개: 휴지통으로 옮기지 못함") }
                    } else {
                        outcome.skipped.append("수신함이 연결되지 않음")
                    }
                    self.isWorking = false
                    self.endActivity(.duplicateQuarantining, failed: outcome.done == 0, detail: "휴지통 \(outcome.done)개")
                    self.scheduleRefresh()
                    completion(outcome)
                }
            }
        case .keepBoth:
            isWorking = true
            beginActivity(.archiving, detail: "중복 \(duplicates.count)개 함께 보관")
            let root = archiveRoot.path
            let batchID = UUID().uuidString
            work.async {
                var requests: [ArchiveMoveRequest] = []
                var pairs: [String: (twin: String, collection: String?)] = [:]
                var skipped: [String] = []
                for item in duplicates {
                    guard let copy = (try? store.file(id: item.fileID)) ?? nil, copy.lifecycle.isInInbox else {
                        skipped.append("\(item.fileID): 수신함에 없음"); continue
                    }
                    let twin = item.duplicateOfID.flatMap { (try? store.file(id: $0)) ?? nil }
                    if let twin, twin.lifecycle == .archived {
                        // 보관본과 같은 폴더·같은 물리 모음(이름이 겹치면 이동기가 새 이름을 붙인다)
                        let collection = (try? store.primaryCollectionID(of: twin.id)) ?? nil
                        let change = collection.flatMap { try? store.storeChange(fileID: copy.id, collectionID: $0) }
                        requests.append(ArchiveMoveRequest(fileID: copy.id, destinationDirectory: (twin.bestPath as NSString).deletingLastPathComponent, change: change))
                        pairs[copy.id] = (twin.id, collection)
                    } else {
                        // 짝이 수신함의 다른 사본이면 보관본 폴더가 없다 — 형식별 기본 폴더로(이전 동작)
                        let kind = ArchiveClassifier.kind(of: copy)
                        requests.append(ArchiveMoveRequest(fileID: copy.id, destinationDirectory: ArchiveTemplate.render(
                            ArchiveTemplate.defaultTemplate, root: root, category: kind.label, record: copy)))
                        pairs[copy.id] = (twin?.id ?? "", nil)
                    }
                }
                let outcomes = mover.archive(requests, batchID: batchID)
                let succeeded = outcomes.filter { $0.error == nil }.map(\.fileID)
                for id in succeeded {
                    if let collection = pairs[id]?.collection { _ = try? store.addMembers(collectionID: collection, fileIDs: [id]) }
                }
                let pinned = succeeded + succeeded.compactMap { pairs[$0]?.twin }.filter { !$0.isEmpty }
                try? store.setKeepPinned(pinned, true)
                skipped += outcomes.compactMap { o in o.error.map { "\(((try? store.file(id: o.fileID)) ?? nil)?.fileName ?? o.fileID): \($0.description)" } }
                let destinations = Array(Set(outcomes.compactMap { $0.destination.map { ($0 as NSString).deletingLastPathComponent } })).sorted()
                let result = SmartArchiveDuplicateOutcome(choice: choice, done: succeeded.count, skipped: skipped)
                Task { @MainActor in
                    self.isWorking = false
                    self.endActivity(.archiving, failed: succeeded.isEmpty, detail: "함께 보관 \(succeeded.count)개")
                    if !succeeded.isEmpty {
                        self.lastBatch = SmartArchiveBatchResult(batchID: batchID, moved: succeeded.count, failures: [], destinations: destinations)
                    }
                    self.afterFileMovement()
                    completion(result)
                }
            }
        }
    }

    // MARK: Activity Glow (Build 4)

    func beginActivity(_ kind: NotchActivityKind, id: String? = nil, detail: String = "", progress: Double? = nil) {
        activity?.begin(kind, id: id, detail: detail, progress: progress)
    }

    /// 작업 끝 — 실패면 실패 표시(10초), 아니면 짧은 완료 표시.
    func endActivity(_ kind: NotchActivityKind, id: String? = nil, failed: Bool, detail: String = "") {
        activity?.end(id: id ?? kind.rawValue, outcome: failed ? .failed : .completed, detail: detail)
    }

    /// 사용자가 이 모음의 검토 화면을 열었다 — "검토 대기" 표시를 끈다.
    func acknowledgeReview(_ collectionID: String) {
        activity?.end(id: Self.awaitingActivityID(collectionID), outcome: nil)
    }

    nonisolated static func awaitingActivityID(_ collectionID: String) -> String { "review-await-\(collectionID)" }
    nonisolated static func reviewActivityID(_ collectionID: String) -> String { "review-\(collectionID)" }

    func afterFileMovement() {
        tray?.scan()
        scheduleRefresh()
        scheduleHistoryQuery(debounce: 0)
    }

    /// 제안을 숨긴다 — 같은 파일 묶음은 다시 제안하지 않는다.
    func dismiss(_ proposal: ArchiveProposal) {
        guard let store else { return }
        try? store.setDecision("dismissed", for: proposal.key)
        proposals.removeAll { $0.key == proposal.key }
    }

    // MARK: 규칙

    func saveRule(_ rule: ArchiveRule) {
        guard let store else { return }
        do {
            try store.saveRule(rule)
            rules = try store.rules()
            scheduleRefresh()
        } catch {
            lastError = "규칙을 저장하지 못했습니다."
        }
    }

    func deleteRule(_ rule: ArchiveRule) {
        guard let store else { return }
        try? store.deleteRule(id: rule.id)
        rules = (try? store.rules()) ?? []
        scheduleRefresh()
    }

    // MARK: 아카이브 위치

    func chooseArchiveRoot() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "아카이브 위치 선택"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = archiveRoot.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setArchiveRoot(url)
    }

    func setArchiveRoot(_ url: URL) {
        archiveRoot = url
        try? store?.setSetting(Self.archiveRootKey, url.path)
        scheduleRefresh()
    }

    // MARK: 보관 기간 알림

    func snoozeRetention(days: Int) {
        guard let store, let tier = retention?.tier else { return }
        try? store.snoozeRetention(until: Date().addingTimeInterval(Double(days) * 86_400), tier: tier)
        scheduleRefresh()
    }

    // MARK: 이력 삭제 · 초기화

    /// 삭제·초기화를 막는 이유(없으면 nil) — 전송 중이거나 아카이브 이동 중.
    var resetBlockReason: String? {
        if bridge?.snapshot.transfers.contains(where: { $0.state.isActive }) == true { return "전송이 진행 중입니다 — 끝난 뒤 다시 시도하세요." }
        if isWorking || (try? store?.hasActiveOperations()) == true { return "아카이브 이동이 진행 중입니다." }
        return nil
    }

    func impact(of scope: ArchiveHistoryScope) -> ArchiveDeletionImpact {
        (try? store?.deletionImpact(scope)) ?? ArchiveDeletionImpact()
    }

    @discardableResult
    func deleteHistory(_ scope: ArchiveHistoryScope) -> ArchiveDeletionImpact? {
        guard let store else { return nil }
        if let reason = resetBlockReason { lastError = reason; return nil }
        do {
            let impact = try store.deleteHistory(scope)
            scheduleHistoryQuery(debounce: 0)
            return impact
        } catch {
            lastError = "기록을 지우지 못했습니다."
            return nil
        }
    }

    @discardableResult
    func resetAllManagementMetadata() -> ArchiveDeletionImpact? {
        guard let store else { return nil }
        if let reason = resetBlockReason { lastError = reason; return nil }
        do {
            let impact = try store.resetAllManagementMetadata()
            rules = []
            proposals = []
            scheduleHistoryQuery(debounce: 0)
            startAnalysis()
            scheduleRefresh()
            return impact
        } catch {
            lastError = "관리 정보를 초기화하지 못했습니다."
            return nil
        }
    }

    // MARK: 파일 위치

    func record(id: String?) -> ArchiveFileRecord? {
        guard let id else { return nil }
        return try? store?.file(id: id)
    }

    func operations(forFile id: String) -> [ArchiveOperation] {
        (try? store?.operations(where: "file_id = ?", [.text(id)])) ?? []
    }

    /// Bookmark·볼륨으로 현재 위치를 다시 확인하고 레코드를 갱신한다.
    func verifyLocation(fileID: String, completion: @escaping (ArchiveFileRecord?) -> Void) {
        guard let store else { completion(nil); return }
        work.async {
            guard var record = try? store.file(id: fileID) else {
                Task { @MainActor in completion(nil) }
                return
            }
            let check = ArchiveLocator.check(path: record.currentPath ?? record.lastKnownPath, bookmark: record.bookmark,
                                             volumeUUID: record.volumeUUID, mounted: ArchiveVolumes.mountedUUIDs())
            record.locationStatus = check.status
            record.lastVerified = Date()
            if let path = check.path {
                record.currentPath = path
                record.lastKnownPath = path
                if record.lifecycle == .archived { record.archivePath = path }
            } else if check.status == .missing || check.status == .unknown {
                record.currentPath = nil
            }
            if let bookmark = check.refreshedBookmark { record.bookmark = bookmark }
            try? store.update(record)
            let updated = try? store.file(id: fileID)
            Task { @MainActor in
                self.scheduleHistoryQuery(debounce: 0)
                completion(updated)
            }
        }
    }

    /// 사용자가 파일을 직접 찾아 위치를 다시 잇는다.
    func reconnect(fileID: String, completion: @escaping (ArchiveFileRecord?) -> Void) {
        guard let store, var record = try? store.file(id: fileID) else { completion(nil); return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "\(record.fileName)의 현재 위치 선택"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { completion(nil); return }
        let path = ArchivePaths.canonical(url)
        record.currentPath = path
        record.lastKnownPath = path
        if record.lifecycle == .archived { record.archivePath = path }
        record.bookmark = ArchiveLocator.bookmark(for: path)
        record.volumeUUID = ArchiveVolumes.uuid(of: url)
        record.locationStatus = .updated
        record.lastVerified = Date()
        do {
            try store.db.transaction { _ in
                if let other = try store.file(atPath: path), other.id != record.id { throw ArchiveMoveError.destinationOccupied(path) }
                try store.update(record)
            }
        } catch {
            lastError = "그 파일은 이미 다른 기록과 이어져 있습니다."
            completion(nil)
            return
        }
        scheduleHistoryQuery(debounce: 0)
        completion(try? store.file(id: fileID))
    }
}
