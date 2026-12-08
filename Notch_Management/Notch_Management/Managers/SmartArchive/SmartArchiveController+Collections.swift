import AppKit

// MARK: - SmartArchiveController — 모음 동작 (v0.1.2_B3)
//
// 소속 쓰기는 모두 ArchiveStore의 모음 API를 거친다(단일 작성 경로). 보관 실행은 계획(Dry Run)을 사용자가 승인했을 때만,
// 계획의 요청만 기존 저널 이동기에 넘긴다. 실제 폴더까지 바꾸는 이름 변경·이동·통합은 +Reclassify(v4)를 쓴다.
// Finder는 실제로 있는 대상만 연다 — 보관 위치가 없으면 다른 폴더를 대신 열지 않고 문구로 알린다.

extension SmartArchiveController {
    // MARK: 만들기 · 소속

    /// 새 모음을 만든다. 실패하면 사용자에게 보일 문구를 돌려준다(빈 이름·중복 이름).
    @discardableResult
    func createCollection(name: String, fileIDs: [String]) -> Result<ArchiveCollection, ArchiveCollectionError> {
        guard let store else { return .failure(.notFound) }
        do {
            let created = try store.createCollection(name: name, fileIDs: fileIDs)
            scheduleRefresh()
            return .success(created)
        } catch let error as ArchiveCollectionError {
            return .failure(error)
        } catch {
            lastError = "모음을 만들지 못했습니다: \(error)"
            return .failure(.notFound)
        }
    }

    func addToCollection(_ id: String, fileIDs: [String], source: ArchiveMembershipSource = .user) {
        perform("모음에 추가하지 못했습니다") { try $0.addMembers(collectionID: id, fileIDs: fileIDs, source: source) }
    }

    /// 모음에서 뺀다 — 실패 문구(nil이면 성공). 이 모음 폴더에 실제로 보관된 파일은 빼지 않는다(이동으로 안내).
    @discardableResult
    func removeFromCollection(_ id: String, fileIDs: [String]) -> String? {
        attempt("모음에서 빼지 못했습니다") { try $0.removeMembers(collectionID: id, fileIDs: fileIDs) }
    }

    /// 이름 바꾸기 — 실패 문구(nil이면 성공). ID·소속·보관 폴더는 그대로.
    func renameCollection(_ id: String, to name: String) -> String? {
        guard let store else { return "기록 저장소를 열지 못했습니다" }
        do {
            try store.renameCollection(id: id, to: name)
            // 실제로 보관된 파일이 없는 사용자 모음은 옛 폴더 이름을 붙들지 않는다(다음 보관 때 새 이름으로). 파일이 있으면 화면이 재분류 계획을 쓴다.
            if let c = try store.collection(id: id), c.origin == .user, c.parentID == nil, let folder = c.archiveFolder, try store.storedFileIDs(in: id).isEmpty,
               ArchiveCollectionName.folderKey(folder) != ArchiveCollectionName.folderKey(ArchiveCollectionName.folderName(c.name)) {
                try store.clearArchiveFolder(id: id)
            }
            scheduleRefresh()
            return nil
        } catch let error as ArchiveCollectionError {
            return error.description
        } catch {
            return "이름을 바꾸지 못했습니다: \(error)"
        }
    }

    func setDateSubfolders(_ id: String, _ on: Bool) {
        perform("보관 방식을 바꾸지 못했습니다") { try $0.setDateSubfolders(id: id, on) }
    }

    /// 모음 삭제 — 실패 문구(nil이면 성공). 실제로 보관된 파일이 있으면 지우지 않는다(파일 삭제와 다르다).
    @discardableResult
    func deleteCollection(_ id: String) -> String? {
        attempt("모음을 지우지 못했습니다") { try $0.deleteCollection(id: id) }
    }

    func mergeCollection(_ sourceID: String, into targetID: String) {
        perform("모음을 합치지 못했습니다") { try $0.mergeCollection(sourceID, into: targetID) }
    }

    func splitCollection(_ id: String, fileIDs: [String], newName: String) -> String? {
        guard let store else { return "기록 저장소를 열지 못했습니다" }
        do {
            try store.splitCollection(id, fileIDs: fileIDs, newName: newName)
            scheduleRefresh()
            return nil
        } catch let error as ArchiveCollectionError {
            return error.description
        } catch {
            return "모음을 나누지 못했습니다: \(error)"
        }
    }

    func collection(id: String) -> ArchiveCollection? { (try? store?.collection(id: id)) ?? nil }

    /// 모음의 파일 — 작업 큐에서 읽고 메인에서 돌려준다(화면 선택 상태는 화면이 따로 가진다).
    /// primaries: 파일 → 실제로 들어 있는 모음(물리 모음). 이 모음이 아니면 "가상 소속".
    func loadMembers(_ id: String, completion: @escaping @MainActor ([ArchiveFileRecord], [String: ArchiveMembershipSource], [String: String]) -> Void) {
        guard let store else { return }
        work.async {
            let members = (try? store.members(of: id)) ?? []
            let sources = (try? store.membershipSources(of: id)) ?? [:]
            let primaries = (try? store.primaryCollectionIDs()) ?? [:]
            let ids = Set(members.map(\.id))
            Task { @MainActor in completion(members, sources, primaries.filter { ids.contains($0.key) }) }
        }
    }

    // MARK: 계획 · 보관

    /// 계획(Dry Run) — 파일을 바꾸지 않는다. 대상 폴더에 같은 이름이 있을 때만 내용 해시를 읽는다.
    func planCollection(_ collection: ArchiveCollection, members: [ArchiveFileRecord], options: ArchiveCollectionPlanOptions,
                        completion: @escaping @MainActor (ArchiveCollectionPlan) -> Void) {
        guard let store else { return }
        let root = archiveRoot.path
        work.async {
            // 다른 모음의 실제 폴더(이전 보관 폴더 포함)와 파일별 물리 모음(v4) — 다른 모음에 보관된 파일은 옮기지 않는다.
            let folders = (try? store.physicalFolders()) ?? []
            let others = folders.conflictMap(excluding: collection.id, parentID: collection.parentID)
            var effective = collection
            if effective.archiveFolder == nil, let own = folders.first(where: { $0.collectionID == collection.id }) { effective.archiveFolder = own.folder }
            let names = Dictionary(((try? store.collections()) ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let plan = ArchiveCollectionPlanner.plan(collection: effective, members: members, root: root, options: options, otherFolders: others,
                                                     primaryByFile: (try? store.primaryCollectionIDs()) ?? [:], collectionNames: names)
            Task { @MainActor in completion(plan) }
        }
    }

    /// 승인한 계획을 실행한다. 처음 보관하면 모음의 보관 폴더를 정해 둔다(이후 이름을 바꿔도 같은 폴더).
    func archiveCollection(_ collection: ArchiveCollection, plan: ArchiveCollectionPlan) {
        guard let mover, let store, !isWorking, plan.blockingIssue == nil else { return }
        let requests = plan.requests
        guard !requests.isEmpty else { return }
        isWorking = true
        beginActivity(.archiving, detail: "\(collection.name) · 파일 \(requests.count)개")
        let batchID = UUID().uuidString
        work.async {
            // 물리 모음(이 모음)은 이동이 확정되는 트랜잭션에서 함께 기록된다(Core 실행기).
            let outcomes: [ArchiveMoveOutcome]
            do {
                outcomes = try ArchiveReclassifyExecutor.store(plan, collection: collection, store: store, mover: mover, batchID: batchID)
            } catch {
                outcomes = requests.map { ArchiveMoveOutcome(fileID: $0.fileID, error: .interrupted("\(error)")) }
            }
            let failed = outcomes.filter { $0.error != nil }
            let failures = failed.map { outcome in
                "\((try? store.file(id: outcome.fileID))?.fileName ?? outcome.fileID): \(outcome.error?.description ?? "")"
            }
            let destinations = Array(Set(outcomes.compactMap { $0.destination.map { ($0 as NSString).deletingLastPathComponent } })).sorted()
            Task { @MainActor in
                self.isWorking = false
                self.endActivity(.archiving, failed: !failed.isEmpty && failed.count == outcomes.count, detail: "\(collection.name) · 보관 \(outcomes.count - failed.count)개")
                self.lastBatch = SmartArchiveBatchResult(batchID: batchID, moved: outcomes.count - failed.count, failures: failures,
                                                         destinations: destinations, failedFileIDs: failed.map(\.fileID),
                                                         collectionID: collection.id)
                self.tray?.scan()
                self.scheduleRefresh()
                self.scheduleHistoryQuery(debounce: 0)
                // 보관이 끝난 모음은 Auto-Review(완전 동일 중복 정리 · 유사 사진 · 세부 분류 제안)를 백그라운드로 — 실패해도 보관은 그대로.
                if outcomes.count > failed.count {
                    self.queueAutoReview(collection.id, trigger: "archive", focus: Set(outcomes.filter { $0.error == nil }.map(\.fileID)))
                }
            }
        }
    }

    // MARK: Finder

    func openArchiveRoot() { open(ArchiveFinder.rootTarget(archiveRoot.path)) }

    func openCollectionFolder(_ collection: ArchiveCollection, members: [ArchiveFileRecord]) {
        open(ArchiveFinder.collectionTarget(collection, members: members, root: archiveRoot.path))
    }

    func reveal(_ record: ArchiveFileRecord) { open(ArchiveFinder.itemTarget(record, root: archiveRoot.path)) }

    /// 대상이 있으면 열고 nil, 없으면 문구를 lastError로 알린다(다른 폴더를 대신 열지 않는다).
    @discardableResult
    func open(_ target: ArchiveFinderTarget) -> String? {
        switch target {
        case .folder(let path):
            NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
            return nil
        case .files(let paths):
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            return nil
        default:
            lastError = target.message
            return target.message
        }
    }

    // MARK: 내부

    /// 실패하면 문구를 돌려주고 lastError에도 남긴다.
    private func attempt(_ failure: String, _ body: (ArchiveStore) throws -> Void) -> String? {
        guard let store else { return "기록 저장소를 열지 못했습니다" }
        do {
            try body(store)
            scheduleRefresh()
            return nil
        } catch let error as ArchiveCollectionError {
            return error.description
        } catch let error as ArchiveAssignmentError {
            return error.description
        } catch {
            return "\(failure): \(error)"
        }
    }

    private func perform(_ failure: String, _ body: (ArchiveStore) throws -> Void) {
        guard let store else { return }
        do {
            try body(store)
            scheduleRefresh()
        } catch let error as ArchiveCollectionError {
            lastError = error.description
        } catch let error as ArchiveAssignmentError {
            lastError = error.description
        } catch {
            lastError = "\(failure): \(error)"
        }
    }
}
