import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - FileTrayView

struct FileTrayView: View {

    @ObservedObject var store: FileTrayStore
    /// Galaxy 전송(NotchBridge) — 꺼져 있거나 실패해도 트레이의 보관·드래그는 그대로 동작한다.
    @ObservedObject var bridge: NotchBridgeController
    /// 송수신 기록·분류 제안·아카이브 — 저장소가 열리지 않아도 트레이 기본 기능은 그대로다.
    @ObservedObject var archive: SmartArchiveController
    @State private var isDragOver   = false
    @State private var selection    = Set<UUID>()
    @State private var pathHovering = false
    @State private var mode: TrayMode = .inbox
    @State private var period: ArchiveHistoryPeriod = .all
    @State private var sheet: TraySheet?
    /// Shift-클릭 범위 선택의 기준 행.
    @State private var selectionAnchor: Int?
    /// 수신함 보기(수리 2차): 미정리(기본) · 숨긴 항목 · 전체.
    @State private var inboxFilter: InboxFilter = .pending
    @State private var sourceScope: TraySourceScope = .all
    /// 실제 파일 삭제 확인을 기다리는 항목.
    @State private var pendingDelete: Set<UUID> = []
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            if let request = bridge.snapshot.pendingIncoming {
                BridgeIncomingCard(request: request, bridge: bridge)
            }
            BridgeTransferStrip(bridge: bridge)
            header

            modeContent

            Divider().overlay(DS.Color.divider)

            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL, .folder], isTargeted: $isDragOver) { providers in
            handleDrop(providers: providers)
        }
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .stroke(DS.Color.accent.opacity(isDragOver ? 0.7 : 0), lineWidth: 2)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .fill(DS.Color.accent.opacity(isDragOver ? 0.07 : 0))
                )
                .animation(DS.Animation.contentFade, value: isDragOver)
                .allowsHitTesting(false)
        )
        .overlay(alignment: .top) {
            VStack(spacing: DS.Spacing.xs) {
                ErrorBannerView(message: $store.lastError)
                ErrorBannerView(message: $bridge.lastError)
                ErrorBannerView(message: $archive.lastError)
            }
            .padding(.top, DS.Spacing.xs)
        }
        .sheet(item: $sheet) { sheet in sheetContent(sheet) }
        .confirmationDialog("실제 파일을 삭제할까요?", isPresented: $confirmDelete) {
            Button("휴지통으로 옮기기", role: .destructive, action: performDelete)
            Button("취소", role: .cancel) { pendingDelete = [] }
        } message: {
            Text(deleteMessage)
        }
        .onChange(of: store.items) { items in
            let ids = Set(items.map(\.id))
            selection = selection.filter { ids.contains($0) }
        }
        // 수신 파일 재스캔은 FileTrayStore.follow(bridge)가 맡는다(이 화면이 없어도 동작). 화면이 열릴 때도 한 번 맞춘다.
        .onChange(of: store.saveFolderURL) { url in bridge.updateDestinationRoot(url) }
        .onAppear {
            bridge.updateDestinationRoot(store.saveFolderURL)
            store.scan()
        }
    }

    // MARK: - 머리 줄 — 수신함/기록 전환 + 보내기(수신함) 또는 검색(기록)

    private var header: some View {
        HStack(spacing: DS.Spacing.s) {
            SegmentedPicker(selection: $mode, options: TrayMode.allCases, isCompact: true) { option in
                switch option {
                case .inbox: return "수신함 \(pendingItems.count)"
                case .collections: return archive.collections.isEmpty ? "모음" : "모음 \(archive.collections.count)"
                case .history: return "기록"
                case .backup: return "백업"
                }
            }
            .fixedSize()
            if mode == .history {
                TraySearchField(text: $archive.historyQuery.text, placeholder: "파일명 · 경로 · 기기 검색")
            } else if mode == .collections || mode == .backup {
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                BridgeSendButton(bridge: bridge, selectedURLs: selectedURLs)   // v0.1.3 B4: 폴더도 보낸다(구조 유지는 상대 기능에 따라)
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.top, DS.Spacing.xxs)
        .padding(.bottom, DS.Spacing.s)
    }

    @ViewBuilder
    private var inboxNotices: some View {
        if let result = archive.lastBatch, !archive.isWorking || result.undone {
            ArchiveBatchBanner(archive: archive, result: result)
        }
        if let summary = archive.retention, summary.visible {
            RetentionBanner(archive: archive, summary: summary) { sheet = .review(nil) }
        }
        ArchiveSuggestionStrip(archive: archive) { sheet = .review(nil) }
    }

    // MARK: - 모드별 내용 — 수신함 / 모음 / 기록

    @ViewBuilder
    private var modeContent: some View {
        switch mode {
        case .inbox:
            inboxNotices
            if store.items.isEmpty {
                emptyDropZone
            } else {
                inboxFilterBar
                if !selection.isEmpty { selectionBar }
                if visibleItems.isEmpty {
                    EmptyStateView(icon: inboxFilter == .hidden ? "eye.slash" : "checkmark.circle", title: inboxFilter == .hidden ? "숨긴 항목이 없습니다" : "정리할 파일이 없습니다",
                                   subtitle: inboxFilter == .pending && !archive.hiddenInboxPaths.isEmpty ? "숨긴 항목 \(hiddenItems.count)개는 '보기'에서 확인할 수 있습니다" : nil)
                } else {
                    fileListSection
                }
            }
        case .collections:
            CollectionsPanel(archive: archive, onOpen: { sheet = .collection($0) }, onCreate: { sheet = .collect([]) },
                             onReclassify: { sheet = .reclassify($0) }, onHistory: { sheet = .moveHistory },
                             onQuarantine: { sheet = .quarantine(nil) })
        case .history:
            TransferHistoryPanel(archive: archive, period: $period,
                                 onOpenRules: { sheet = .rules }, onManage: { sheet = .manage })
        case .backup:
            BackupShelfPanel(backup: archive.smartBackup, archive: archive, selectedURLs: selectedURLs)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: TraySheet) -> some View {
        switch sheet {
        case .settings: FileTraySettingsSheet(store: store)
        case .review(let focus): ArchiveReviewSheet(archive: archive, focusFileIDs: focus)
        case .rules: ArchiveRulesSheet(archive: archive)
        case .manage: HistoryManagementSheet(archive: archive)
        case .detail(let fileID): ArchiveFileDetailSheet(archive: archive, fileID: fileID)
        // .id: 다른 모음으로 바뀌면 화면 상태(이름 입력·선택·파일 목록)를 새로 만든다 — 이전 모음 상태가 남아 다른 모음에 쓰이지 않게(B3 수리 GUI QA).
        case .collection(let id): CollectionDetailSheet(archive: archive, collectionID: id).id(id)
        case .collect(let ids):
            CollectionPickerSheet(archive: archive, fileIDs: ids) { created in
                mode = .collections
                self.sheet = .collection(created)
            }
        case .reclassify(let request):
            ReclassifySheet(archive: archive, request: request) { opened in
                DispatchQueue.main.async { self.sheet = .collection(opened) }
            }
        case .moveHistory: ArchiveMoveHistorySheet(archive: archive)
        case .workflow(let request):
            TrayWorkflowSheet(archive: archive, request: request) { opened in
                mode = .collections
                DispatchQueue.main.async { self.sheet = .collection(opened) }
            }
        case .quarantine(let collectionID): QuarantineSheet(archive: archive, collectionID: collectionID)
        }
    }

    // MARK: - 선택 액션 바

    // Phase B1: 공통 SelectionActionsBar로 통합. 보내기는 머리 줄의 주 버튼으로 옮겼다.
    // 수리 2차: 주 동작은 "분류하기"(받기 → 분류 → 보관). 숨기기는 파일을 지우지 않는다. 실제 삭제는 보조 메뉴에서 확인 후 휴지통으로.
    private var selectionBar: some View {
        HStack(spacing: DS.Spacing.s) {
            Text("\(selection.count)개 선택").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
            Button { sheet = .workflow(TrayWorkflowRequest(fileIDs: selectedFileIDs)) } label: {
                Label("선택한 파일 분류하기", systemImage: "square.stack.3d.up.fill")
            }
            .buttonStyle(BridgeSendButtonStyle(enabled: !selectedFileIDs.isEmpty))
            .disabled(selectedFileIDs.isEmpty)
            .help("모음을 고르고(분류) 최종 경로를 확인한 뒤 보관합니다")
            Button(inboxFilter == .hidden ? "다시 표시" : "숨기기") {
                archive.setInboxHidden(selectedURLs, hidden: inboxFilter != .hidden)
                selection.removeAll()
            }
            .help("수신함 목록에서만 숨깁니다 — 파일·모음 소속은 그대로입니다")
            Spacer()
            Menu {
                Button("모두 선택") { selection = Set(visibleItems.map(\.id)) }
                Button("복사") { copySelectedToClipboard() }
                Button("규칙 기반 정리 제안…") { openReview(for: selectedURLs) }
                Button("선택 항목 백업…") { archive.smartBackup.backUpTraySelection(selectedURLs) }   // v0.1.3 B7
                Divider()
                Button("실제 파일 삭제…", role: .destructive) { requestDelete(selection) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("선택 항목 추가 동작")
            Button { selection.removeAll() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(DS.Color.tertiary).help("선택 해제")
        }
        .font(DS.Typography.caption)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xxs)
    }

    // MARK: - 수신함 보기 · 보관 대기

    /// 출처 보기(선반 · 받은 파일)를 먼저 적용한 항목(v0.1.3 B6).
    private var scopedItems: [FileTrayItem] { store.items.filter { sourceScope.includes($0, root: store.saveFolderURL) } }
    private var hiddenItems: [FileTrayItem] { scopedItems.filter { archive.hiddenInboxPaths.contains(ArchivePaths.canonical($0.url)) } }
    private var pendingItems: [FileTrayItem] { scopedItems.filter { !archive.hiddenInboxPaths.contains(ArchivePaths.canonical($0.url)) } }
    private var visibleItems: [FileTrayItem] {
        switch inboxFilter {
        case .pending: return pendingItems
        case .hidden: return hiddenItems
        case .all: return scopedItems
        }
    }

    /// 모음은 정했지만 아직 보관하지 않은 파일(보관 대기) — 모음별.
    private var awaitingArchive: [(collection: ArchiveCollectionSummary, fileIDs: [String])] {
        var byCollection: [String: [String]] = [:]
        for item in pendingItems {
            guard let record = archive.recordsByPath[ArchivePaths.canonical(item.url)] else { continue }
            for summary in archive.collections where (archive.collectionNamesByFile[record.id] ?? []).contains(summary.collection.name) {
                byCollection[summary.id, default: []].append(record.id)
            }
        }
        return archive.collections.compactMap { s in byCollection[s.id].map { (s, $0) } }
    }

    private var inboxFilterBar: some View {
        HStack(spacing: DS.Spacing.s) {
            Menu {
                Picker("보기", selection: $inboxFilter) {
                    Text("미정리 \(pendingItems.count)").tag(InboxFilter.pending)
                    Text("숨긴 항목 \(hiddenItems.count)").tag(InboxFilter.hidden)
                    Text("전체 \(scopedItems.count)").tag(InboxFilter.all)
                }
                .pickerStyle(.inline)
                Divider()
                Button("보관 완료 파일 보기(기록)") { mode = .history }
                if !hiddenItems.isEmpty { Button("숨긴 항목 모두 다시 표시") { archive.unhideAllInbox() } }
            } label: {
                Label("보기: \(inboxFilter.label)", systemImage: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.borderlessButton).fixedSize()
            // 출처 보기(v0.1.3 B6): 선반(직접 올린·보낼 파일)과 NotchBridge로 받은 파일(저장 폴더의 '받은 파일')을 나눠 본다.
            Picker("출처", selection: $sourceScope) {
                ForEach(TraySourceScope.allCases, id: \.self) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("선반: 직접 올린 파일(보낼 파일) · 받은 파일: NotchBridge로 이 Mac이 받은 파일")
            Spacer()
            if let first = awaitingArchive.first {
                Button {
                    sheet = .workflow(TrayWorkflowRequest(fileIDs: first.fileIDs, collectionID: first.collection.id))
                } label: {
                    Label("보관 대기 \(first.fileIDs.count)개 · '\(first.collection.collection.name)' — 보관 위치 검토", systemImage: "tray.and.arrow.down")
                        .lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(DS.Color.accent)
                .help(awaitingArchive.map { "\($0.collection.collection.name) \($0.fileIDs.count)개" }.joined(separator: " · ") + " — 모음만 지정됨, 실제 파일은 아직 수신함에 있습니다")
            }
        }
        .font(DS.Typography.caption)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.bottom, DS.Spacing.xxs)
    }

    private func requestDelete(_ ids: Set<UUID>) {
        pendingDelete = ids
        confirmDelete = !ids.isEmpty
    }

    private var deleteMessage: String {
        let urls = store.items.filter { pendingDelete.contains($0.id) }.map(\.url)
        let impact = archive.deletionImpact(urls)
        var text = "\(impact.count)개(\(ByteCountFormatter.string(fromByteCount: impact.bytes, countStyle: .file)))를 휴지통으로 옮깁니다.\n"
        text += urls.prefix(3).map { $0.path.abbreviatingTilde }.joined(separator: "\n") + (urls.count > 3 ? "\n외 \(urls.count - 3)개" : "")
        if !impact.collections.isEmpty {
            text += "\n\n모음 소속: " + impact.collections.map { "\($0.key) \($0.value)개" }.sorted().joined(separator: ", ")
            text += " — 모음에는 '파일 없음'으로 남으며 모음 화면에서 정리할 수 있습니다."
        }
        text += "\n\n목록에서만 빼려면 '숨기기'를 쓰세요."
        return text
    }

    private func openReview(for urls: [URL]) {
        let ids = Set(urls.compactMap { archive.recordsByPath[ArchivePaths.canonical($0)]?.id })
        sheet = .review(ids.isEmpty ? nil : ids)
    }

    private func showInfo(for url: URL) {
        if let id = archive.recordsByPath[ArchivePaths.canonical(url)]?.id { sheet = .detail(id) }
    }

    // MARK: - 빈 상태 드롭 존

    private var emptyDropZone: some View {
        EmptyStateView(
            icon: isDragOver ? "tray.and.arrow.down.fill" : "tray",
            title: isDragOver ? "놓으면 트레이에 추가됩니다" : "파일 트레이",
            subtitle: isDragOver
                ? nil
                : "파일을 이 곳에 드래그하면\n지정된 폴더에 \(store.dropInBehavior == .copy ? "복사" : "이동")됩니다",
            actionLabel: "트레이 설정",
            action: { sheet = .settings }
        )
        .scaleEffect(isDragOver ? 1.03 : 1.0)
        .animation(DS.Animation.interactive, value: isDragOver)
    }

    // MARK: - 파일 목록

    // 드래그 선택 상태
    @State private var preDragSelection : Set<UUID> = []   // 드래그 시작 전 선택 스냅샷
    @State private var dragAnchorIndex  : Int?       = nil // 드래그 시작 행 인덱스

    private var fileListSection: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: DS.Spacing.xxxs) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { (idx, item) in
                    FileTrayRow(
                        item:            item,
                        store:           store,
                        record:          archive.recordsByPath[ArchivePaths.canonical(item.url)],
                        originName:      item.origin.map(bridge.displayName(forOrigin:)),
                        collectionNames: archive.recordsByPath[ArchivePaths.canonical(item.url)].flatMap { archive.collectionNamesByFile[$0.id] } ?? [],
                        isHidden:        archive.hiddenInboxPaths.contains(ArchivePaths.canonical(item.url)),
                        archivedTwin:    archive.archivedTwins[ArchivePaths.canonical(item.url)],
                        selection:       $selection,
                        selectionAnchor: $selectionAnchor,
                        allSelectedURLs: selectedURLs,
                        itemIndex:       idx,
                        totalCount:      visibleItems.count,
                        orderedIDs:      visibleItems.map(\.id),
                        onSelectionDrag: { anchorIdx, targetIdx in
                            // 처음 드래그 시작 시 현재 선택 스냅샷 저장
                            if dragAnchorIndex == nil {
                                preDragSelection = selection
                                dragAnchorIndex  = anchorIdx
                            }
                            // targetIdx 는 음수이거나 items 범위를 초과할 수 있으므로 반드시 클램핑
                            // (첫 행에서 위로 드래그 → 음수 → 이전 코드에서 Index out of range 크래시)
                            let rows = visibleItems
                            let lo = max(0, min(anchorIdx, targetIdx))
                            let hi = min(rows.count - 1, max(anchorIdx, targetIdx))
                            guard lo <= hi else { return }
                            // 드래그 범위 내 아이템 모두 선택 (스냅샷 위에 추가)
                            var next = preDragSelection
                            for i in lo...hi { next.insert(rows[i].id) }
                            selection = next
                        },
                        onSelectionDragEnd: {
                            dragAnchorIndex = nil
                        },
                        onShowInfo: { showInfo(for: item.url) },
                        onArchive: { openReview(for: [item.url]) },
                        onClassify: {
                            let ids = [item.url].compactMap { archive.recordsByPath[ArchivePaths.canonical($0)]?.id }
                            if !ids.isEmpty { sheet = .workflow(TrayWorkflowRequest(fileIDs: ids)) }
                        },
                        onHide: { hidden in archive.setInboxHidden([item.url], hidden: hidden) },
                        onDelete: { requestDelete([item.id]) }
                    )
                }
            }
            .padding(.vertical, DS.Spacing.xxs)
        }
    }

    // MARK: - 하단 바

    private var bottomBar: some View {
        HStack(spacing: DS.Spacing.m) {
            HStack(spacing: DS.Spacing.xxs) {
                Image(systemName: "folder.fill")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(pathHovering ? DS.Color.secondary : DS.Color.tertiary)
                Text(store.saveFolderURL.abbreviatingWithTilde)
                    .font(DS.Typography.monoSmall)
                    .foregroundStyle(pathHovering ? DS.Color.secondary : DS.Color.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .onTapGesture { store.openSaveFolder() }
            .onHover { hovering in
                pathHovering = hovering
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .animation(DS.Animation.contentFade, value: pathHovering)
            .help("Finder에서 폴더 열기")

            Spacer()

            BridgeStatusChip(bridge: bridge)
            // 텍스트 보내기·받은 텍스트(v0.1.3 B11) — NotchBridge가 켜져 있거나 기록이 있을 때.
            if bridge.isEnabled || !bridge.messages.isEmpty {
                BridgeTextChip(bridge: bridge)
            }

            if !store.items.isEmpty {
                Text("\(visibleItems.count)개")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
            }

            Button { sheet = .settings } label: {
                Image(systemName: "gearshape")
                    .font(DS.Typography.tabIcon)
                    .foregroundStyle(DS.Color.secondary)
            }
            .buttonStyle(.plain)
            .help("트레이 설정")

            if !pendingItems.isEmpty && mode == .inbox && inboxFilter == .pending {
                Button {
                    archive.setInboxHidden(pendingItems.map(\.url), hidden: true)
                    selection.removeAll()
                } label: {
                    Image(systemName: "eye.slash")
                        .font(DS.Typography.tabIcon)
                        .foregroundStyle(DS.Color.tertiary)
                }
                .buttonStyle(.plain)
                .help("목록의 파일을 모두 수신함에서 숨기기(파일은 지우지 않음 — '보기 › 숨긴 항목'에서 다시 표시)")
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
    }

    // MARK: - 선택 유틸

    private var selectedURLs: [URL] {
        store.items.filter { selection.contains($0.id) }.map(\.url)
    }

    /// 선택한 트레이 항목의 기록 ID(분석 등록 전 항목은 빠진다).
    private var selectedFileIDs: [String] {
        selectedURLs.compactMap { archive.recordsByPath[ArchivePaths.canonical($0)]?.id }
    }

    private func copySelectedToClipboard() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    private func performDelete() {
        let ids = pendingDelete
        pendingDelete = []
        withAnimation { _ = store.trashItems(ids) }
        selection.subtract(ids)
    }

    // MARK: - Drop Handler

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()

        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { urls.append(url) }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            if !urls.isEmpty { store.addFiles(urls) }
        }
        return true
    }
}

/// File Tray 시트 — 한 번에 하나만(시트 수식어를 여러 개 겹치지 않는다).
enum TraySheet: Identifiable {
    case settings
    case review(Set<String>?)
    case rules
    case manage
    case detail(String)
    case collection(String)
    case collect([String])
    case reclassify(ReclassifyRequest)
    case moveHistory
    /// 받기 → 분류 → 보관(수리 2차).
    case workflow(TrayWorkflowRequest)
    /// 중복 정리 보관함(nil = 전체).
    case quarantine(String?)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .review(let focus): return "review-\(focus?.sorted().joined(separator: ",") ?? "all")"
        case .rules: return "rules"
        case .manage: return "manage"
        case .detail(let id): return "detail-\(id)"
        case .collection(let id): return "collection-\(id)"
        case .collect(let ids): return "collect-\(ids.sorted().joined(separator: ","))"
        case .reclassify(let request): return "reclassify-\(request.id)"
        case .moveHistory: return "move-history"
        case .workflow(let request): return "workflow-\(request.id)"
        case .quarantine(let id): return "quarantine-\(id ?? "all")"
        }
    }
}

// MARK: - FileTrayRow
//
// 행 전체(삭제 버튼 영역 제외)가 드래그 소스.
// 클릭 → 선택 토글, 드래그 → 파일 내보내기 (이동/복사).

struct FileTrayRow: View {

    let item               : FileTrayItem
    @ObservedObject var store: FileTrayStore
    /// Smart Archive 파일 레코드(촬영일 등) — 없으면 기본 정보만.
    var record             : ArchiveFileRecord? = nil
    /// 보낸 기기의 보이는 이름(사용자 별칭 반영) — 없으면 파일에 남은 원래 이름.
    var originName         : String? = nil
    /// 이 파일이 속한 모음 이름(v0.1.2_B3).
    var collectionNames    : [String] = []
    /// 수신함에서 숨긴 항목(수리 2차) — ✕ 대신 "다시 표시".
    var isHidden           : Bool = false
    /// 같은 내용이 이미 보관되어 있음(수리 2차).
    var archivedTwin       : ArchiveArchivedTwin? = nil
    @Binding var selection : Set<UUID>
    @Binding var selectionAnchor: Int?
    let allSelectedURLs    : [URL]
    let itemIndex          : Int
    let totalCount         : Int
    /// 지금 보이는 목록의 순서(Shift-클릭 범위 선택 기준 — 숨긴 항목을 거른 목록).
    var orderedIDs         : [UUID] = []
    let onSelectionDrag    : (Int, Int) -> Void   // (anchorIdx, targetIdx)
    let onSelectionDragEnd : () -> Void
    var onShowInfo         : () -> Void = {}
    var onArchive          : () -> Void = {}
    var onClassify         : () -> Void = {}
    var onHide             : (Bool) -> Void = { _ in }
    var onDelete           : () -> Void = {}

    /// 보관 상태 표시 — 모음 지정 ≠ 보관 완료(수리 2차).
    private var statusBadge: (String, String, Color)? {
        if let record {
            if record.lifecycle.isMoving { return ("보관 중", "arrow.triangle.2.circlepath", DS.Color.accent) }
            if record.lifecycle == .failed { return ("보관 실패 — 다시 시도", "exclamationmark.triangle", DS.Color.warning) }
        }
        if let first = collectionNames.first {
            return ("보관 대기 · \(collectionNames.count > 1 ? "\(first) 외 \(collectionNames.count - 1)" : first)", "tray.and.arrow.down", DS.Color.accent)
        }
        if let twin = archivedTwin {
            return ("이미 보관됨\(twin.collectionName.map { " · \($0)" } ?? "")", "checkmark.seal", DS.Color.secondary)
        }
        return nil
    }
    private var isSelected: Bool { selection.contains(item.id) }

    /// 우클릭 메뉴 — 분류하기 · 정보 · 열기 · Finder · 경로 복사 · 숨기기 · 실제 파일 삭제(확인 후 휴지통).
    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let url = item.url
        menu.addItem(ClosureMenuItem("분류하기(모음에 보관)…", handler: onClassify))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("정보 보기", handler: onShowInfo))
        menu.addItem(ClosureMenuItem("열기") { NSWorkspace.shared.open(url) })
        menu.addItem(ClosureMenuItem("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        menu.addItem(ClosureMenuItem("경로 복사") { ArchiveDetailFormat.copy(url.path) })
        menu.addItem(ClosureMenuItem("규칙 기반 정리 제안…", handler: onArchive))
        menu.addItem(.separator())
        let hidden = isHidden
        menu.addItem(ClosureMenuItem(hidden ? "수신함에 다시 표시" : "수신함에서 숨기기") { onHide(!hidden) })
        menu.addItem(ClosureMenuItem("실제 파일 삭제…", handler: onDelete))
        return menu
    }

    // 이 행이 선택되어 있으면 모든 선택 항목을, 아니면 자신만 드래그
    private var dragURLs: [URL] {
        isSelected && !allSelectedURLs.isEmpty ? allSelectedURLs : [item.url]
    }

    var body: some View {
        ZStack(alignment: .trailing) {

            // ── 배경 (선택 하이라이트) ──────────────────────────────────
            RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
                .fill(isSelected ? DS.Color.accent.opacity(0.18) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
                        .stroke(DS.Color.accent.opacity(isSelected ? 0.45 : 0), lineWidth: 1)
                )

            // ── 행 전체 드래그+탭 인터랙션 레이어 ──────────────────────
            // 삭제 버튼 너비(28) + 패딩(14) = 42pt 를 우측에서 제외
            FileTrayRowInteraction(
                fileURLs:           dragURLs,
                shouldRemove:       store.dragOutBehavior == .move,
                itemIndex:          itemIndex,
                onDragCompleted: {
                    store.scan()
                    selection.removeAll()
                },
                onTap: { flags in
                    // Shift-클릭: 기준 행부터 범위를 더한다. 그 밖: 토글하고 기준 행을 옮긴다.
                    if flags.contains(.shift), let anchor = selectionAnchor {
                        selection.formUnion(TraySelection.range(ids: orderedIDs.isEmpty ? store.items.map(\.id) : orderedIDs, from: anchor, to: itemIndex))
                    } else {
                        if selection.contains(item.id) {
                            selection.remove(item.id)
                        } else {
                            selection.insert(item.id)
                        }
                        selectionAnchor = itemIndex
                    }
                },
                onSelectionDrag:    onSelectionDrag,
                onSelectionDragEnd: onSelectionDragEnd,
                menuProvider:       contextMenu
            )
            // 오른쪽 42pt 는 삭제 버튼용으로 비워 둠
            .padding(.trailing, 42)

            // ── 시각 컨텐츠 (이벤트 패스스루) ─────────────────────────
            HStack(spacing: DS.Spacing.m) {
                // 미리보기가 안 되는 형식(MKV·압축·알 수 없는 형식)도 Finder 아이콘으로 바로 보인다 — 등록은 미리보기와 무관하다.
                TrayThumbnail(url: item.url, size: 28)

                VStack(alignment: .leading, spacing: DS.Spacing.xxxs) {
                    Text(item.name)
                        .font(DS.Typography.labelSmall)
                        .foregroundStyle(DS.Color.primary)
                        .lineLimit(1)
                    HStack(spacing: DS.Spacing.xxs) {
                        // 폴더는 파일 수·크기(메인 밖에서 센 값, 세는 동안은 "폴더") — v0.1.3 B4
                        Text(item.isDir ? (store.folderSummary(for: item)?.text ?? "폴더") : item.formattedSize)
                        if let capture = record?.metadata.captureDate {
                            Text("· 촬영 \(ArchiveDetailFormat.time(capture))")
                                .lineLimit(1)
                        }
                        if let badge = statusBadge {
                            Label(badge.0, systemImage: badge.1)
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(badge.2)
                                .lineLimit(1)
                                .help(collectionNames.isEmpty ? (archivedTwin.map { "같은 내용(SHA-256)이 이미 보관됨: \($0.archivedPath.abbreviatingTilde)" } ?? badge.0)
                                                              : "모음만 지정됨 — 실제 파일은 아직 수신함에 있습니다(보관 위치 검토 후 보관): \(collectionNames.joined(separator: ", "))")
                        }
                        if let origin = item.origin {
                            // 수신 파일 — 보낸 기기. 확정(SHA-256 검증) 뒤에만 트레이에 나타난다.
                            Label("\(originName ?? origin)에서 받음", systemImage: "arrow.down.circle")
                                .labelStyle(.titleAndIcon)
                                .lineLimit(1)
                        }
                    }
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                }

                Spacer()

                // 삭제 버튼 자리 확보
                Color.clear.frame(width: 42)
            }
            .allowsHitTesting(false)  // 클릭/드래그는 인터랙션 레이어가 처리

            // ── 숨기기 버튼 (최상위, 독립 클릭 영역) — 수리 2차: 파일을 지우지 않는다(이전 ✕는 영구 삭제였다) ──
            Button {
                withAnimation { onHide(!isHidden) }
            } label: {
                Image(systemName: isHidden ? "eye" : "eye.slash")
                    .font(DS.Typography.labelMedium)
                    .foregroundStyle(DS.Color.tertiary)
            }
            .buttonStyle(.plain)
            .padding(.trailing, DS.Spacing.l)
            .help(isHidden ? "수신함에 다시 표시" : "수신함에서 숨기기(파일·모음 소속은 그대로)")
            .accessibilityLabel(isHidden ? "수신함에 다시 표시" : "수신함에서 숨기기")
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xs)
        .contentShape(Rectangle())
    }
}

// MARK: - FileTrayDragPasteboard

enum FileTrayDragPasteboard {
    static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    static func makeItem(sourceURL: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(sourceURL.absoluteString, forType: .fileURL)
        return item
    }

    static func installLegacyFileList(_ urls: [URL], on pasteboard: NSPasteboard) -> Bool {
        pasteboard.addTypes([legacyFilenamesType], owner: nil)
        return pasteboard.setPropertyList(urls.map(\.path), forType: legacyFilenamesType)
    }
}

final class FileDragPromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private let sourceURL: URL
    private let promiseQueue = OperationQueue()
    var onWriteCompleted: (() -> Void)?

    init(sourceURL: URL) { self.sourceURL = sourceURL }

    func filePromiseProvider(_ provider: NSFilePromiseProvider,
                             fileNameForType fileType: String) -> String {
        sourceURL.lastPathComponent
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo destURL: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
        DispatchQueue.main.async { self.onWriteCompleted?() }
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }
}

// MARK: - FileTrayRowInteraction (NSViewRepresentable)
//
// 클릭/드래그 분리 전략:
//   mouseDown    → 시작점 기록만. 드래그 세션 시작 안 함.
//   mouseDragged → 이동량이 dragThreshold(5pt) 초과 시에만 드래그 세션 시작.
//   mouseUp      → 드래그 세션이 시작된 적 없으면 즉시 onTap() 호출 (딜레이 없음).
//
// macOS ScrollView 는 두 손가락 스와이프(scrollWheel)로 스크롤하므로
// 좌클릭 mouseDragged 를 스크롤로 가로채지 않아 충돌 없음.
//
// 드래그 방식: concrete NSPasteboardItem
//   Finder/AppKit용 file URL과 TkDND용 legacy 파일 목록을 동시에 제공합니다.

struct FileTrayRowInteraction: NSViewRepresentable {

    let fileURLs           : [URL]
    let shouldRemove       : Bool
    let itemIndex          : Int
    let onDragCompleted    : () -> Void
    let onTap              : (NSEvent.ModifierFlags) -> Void
    let onSelectionDrag    : (Int, Int) -> Void   // (anchorIdx, targetIdx)
    let onSelectionDragEnd : () -> Void
    var menuProvider       : (() -> NSMenu)? = nil

    func makeNSView(context: Context) -> FileTrayInteractionNSView {
        let v = FileTrayInteractionNSView()
        configure(v)
        return v
    }

    func updateNSView(_ v: FileTrayInteractionNSView, context: Context) {
        configure(v)
    }

    private func configure(_ v: FileTrayInteractionNSView) {
        v.fileURLs           = fileURLs
        v.shouldRemove       = shouldRemove
        v.itemIndex          = itemIndex
        v.onDragCompleted    = onDragCompleted
        v.onTap              = onTap
        v.onSelectionDrag    = onSelectionDrag
        v.onSelectionDragEnd = onSelectionDragEnd
        v.menuProvider       = menuProvider
    }
}

// MARK: FileTrayInteractionNSView
//
// 드래그 방향 판별:
//   가로 방향(|dx| > |dy|) → 파일 내보내기 드래그
//   세로 방향(|dy| ≥ |dx|) → 다중 선택 드래그 (onSelectionDrag 콜백)

final class FileTrayInteractionNSView: NSView, NSDraggingSource {

    // MARK: - 외부 설정값

    var fileURLs           : [URL]    = []
    var shouldRemove       : Bool     = false
    var itemIndex          : Int      = 0
    var onDragCompleted    : (() -> Void)?
    var onTap              : ((NSEvent.ModifierFlags) -> Void)?
    var onSelectionDrag    : ((Int, Int) -> Void)?
    var onSelectionDragEnd : (() -> Void)?
    var menuProvider       : (() -> NSMenu)?

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    // MARK: - 내부 상태

    private var mouseDownEvent      : NSEvent? = nil
    private let dragThreshold       : CGFloat  = 5.0
    private let rowHeight           : CGFloat  = 43.0   // ~42pt 행 + 1pt 간격
    private var dragMode            : DragMode = .none

    private enum DragMode { case none, file, selection }

    // MARK: - NSView 기본

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(point) ? self : nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        dragMode       = .none
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let p0 = down.locationInWindow
        let p1 = event.locationInWindow
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y  // y-up: 음수 = 아래 방향
        let dist = hypot(dx, dy)

        switch dragMode {
        case .none:
            guard dist >= dragThreshold else { return }
            // 방향 판별: 세로가 더 크면 선택 드래그, 가로가 더 크면 파일 드래그
            if abs(dy) >= abs(dx) {
                dragMode = .selection
                fallthrough
            } else {
                dragMode = .file
                startDragSession(with: event)
                return
            }
        case .selection:
            // 세로 드래그 거리 → 몇 행 이동했는지 계산
            // y-up 좌표: dy < 0 → 아래쪽(높은 인덱스), dy > 0 → 위쪽(낮은 인덱스)
            let steps     = Int(abs(dy) / rowHeight)
            let direction = dy < 0 ? 1 : -1
            let target    = itemIndex + steps * direction
            onSelectionDrag?(itemIndex, target)
        case .file:
            break  // 이미 드래그 세션 시작됨, 추가 처리 불필요
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .none:
            onTap?(event.modifierFlags)
        case .selection:
            onSelectionDragEnd?()
        case .file:
            break
        }
        dragMode       = .none
        mouseDownEvent = nil
    }

    // MARK: - 드래그 세션 빌드

    private func startDragSession(with event: NSEvent) {
        guard !fileURLs.isEmpty else { return }
        var items: [NSDraggingItem] = []

        for (i, url) in fileURLs.enumerated() {
            let writer = FileTrayDragPasteboard.makeItem(sourceURL: url)

            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 32, height: 32)

            let di = NSDraggingItem(pasteboardWriter: writer)
            di.setDraggingFrame(NSRect(x: CGFloat(i) * 2, y: CGFloat(i) * 2,
                                       width: 32, height: 32),
                                contents: icon)
            items.append(di)
        }

        guard !items.isEmpty else { return }
        beginDraggingSession(with: items, event: event, source: self)
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        let installed = FileTrayDragPasteboard.installLegacyFileList(
            fileURLs,
            on: session.draggingPasteboard
        )
        if !installed { NSLog("[FileTray] legacy file-list pasteboard 설치 실패") }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? (shouldRemove ? [.copy, .move] : .copy) : .copy
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        dragMode         = .none
        mouseDownEvent   = nil
        if shouldRemove && operation.contains(.move) {
            DispatchQueue.main.async { [weak self] in self?.onDragCompleted?() }
        }
    }
}

// MARK: - ClosureMenuItem

/// 클로저로 동작하는 메뉴 항목(행 우클릭 메뉴).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

// MARK: - FileTraySettingsSheet

struct FileTraySettingsSheet: View {

    @ObservedObject var store: FileTrayStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 32, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 14)

            Text("파일 트레이 설정")
                .font(DS.Typography.sectionHeader)
                .padding(.bottom, DS.Spacing.xl)

            Form {
                Section("저장 위치") {
                    HStack {
                        Text(store.saveFolderURL.abbreviatingWithTilde)
                            .font(DS.Typography.monoSmall)
                            .foregroundStyle(DS.Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("변경…") { store.chooseSaveFolder(); dismiss() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("열기") { store.openSaveFolder() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }

                Section("파일 드롭 시") {
                    Picker("동작", selection: $store.dropInBehavior) {
                        ForEach(FileBehavior.allCases, id: \.rawValue) { b in
                            Label(b.label, systemImage: b.icon).tag(b)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }

                Section("트레이에서 드래그 시") {
                    Picker("동작", selection: $store.dragOutBehavior) {
                        ForEach(FileBehavior.allCases, id: \.rawValue) { b in
                            Label(b.label, systemImage: b.icon).tag(b)
                        }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
            .modifier(GroupedFormStyleIfAvailable())
            .onChange(of: store.dropInBehavior)  { _ in store.saveSettings() }
            .onChange(of: store.dragOutBehavior) { _ in store.saveSettings() }

            Button("닫기") { dismiss() }
                .buttonStyle(.borderedProminent)
                .padding(.vertical, 16)
        }
        .frame(width: 380, height: 400)
    }
}

// .formStyle(.grouped)은 macOS 13.0+ 전용 — 배포 타깃 12.3에서는 기본 Form 스타일 유지
private struct GroupedFormStyleIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.formStyle(.grouped)
        } else {
            content
        }
    }
}
