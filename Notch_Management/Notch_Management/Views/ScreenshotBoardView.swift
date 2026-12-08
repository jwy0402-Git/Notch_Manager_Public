import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - ScreenshotBoardView

// MARK: - 드래그 선택 좌표 수집용 PreferenceKey

private struct CardFrameData: Equatable {
    let id    : UUID
    let frame : CGRect   // "board" 좌표계 기준
}
private struct CardFrameKey: PreferenceKey {
    static var defaultValue: [CardFrameData] = []
    static func reduce(value: inout [CardFrameData], nextValue: () -> [CardFrameData]) {
        // UUID별 중복을 제거: 동일 ID가 여러 번 보고되면 최신 값으로 교체
        // (append-only 이면 스테일 프레임이 누적되어 "인접 카드 선택" 버그 발생)
        for item in nextValue() {
            if let idx = value.firstIndex(where: { $0.id == item.id }) {
                value[idx] = item
            } else {
                value.append(item)
            }
        }
    }
}

// MARK: - ScreenshotBoardView

struct ScreenshotBoardView: View {
    @ObservedObject var store: ScreenshotStore
    @ObservedObject var controller: NotchWindowController
    @StateObject private var glassSettings = GlassAppearanceSettings.shared

    @Environment(\.colorScheme) private var colorScheme
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    @State private var editingItem     : ScreenshotStore.ScreenshotItem?
    @State private var selectedIDs     : Set<UUID> = []

    // 드래그 선택 상태
    @State private var cardFrames      : [CardFrameData] = []
    @State private var preDragSelection: Set<UUID>       = []
    @State private var dragRect        : CGRect?         = nil   // "board" 좌표계
    @State private var isDragSelecting : Bool            = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                pathHeader
                Divider().overlay(DS.Color.divider)

                if store.groups.isEmpty {
                    emptyState
                } else {
                    content
                }
            }

            if let item = editingItem {
                AnnotationEditorView(item: item, store: store) {
                    editingItem = nil
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .overlay(alignment: .top) {
            ErrorBannerView(message: $store.lastError)
                .padding(.top, DS.Spacing.xs)
        }
        // 삭제/재스캔 후 이미 없어진 항목은 선택/편집 상태에서 제거
        .onChange(of: visibleItemIDs) { _ in
            reconcileVisibleItems()
        }
    }

    // MARK: 경로 헤더

    private var pathHeader: some View {
        Group {
            if selectedIDs.isEmpty {
                folderHeader
            } else {
                // Phase B1: 공통 SelectionActionsBar로 통합
                SelectionActionsBar(
                    count: selectedIDs.count,
                    actions: [
                        SelectionAction("클립보드 복사", systemImage: "doc.on.doc") { copySelectedToClipboard() },
                        SelectionAction("선택 삭제", systemImage: "trash", role: .destructive) { deleteSelected() }
                    ],
                    onDeselect: { selectedIDs.removeAll() }
                )
            }
        }
        .animation(DS.Animation.contentFade, value: selectedIDs.isEmpty)
    }

    private var folderHeader: some View {
        HStack(spacing: DS.Spacing.xs) {
            Image(systemName: "folder")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.tertiary)
            Text(store.saveFolderURL.abbreviatingWithTilde)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("변경") { store.chooseSaveFolder() }
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.secondary)
                .buttonStyle(.plain)
                .help("스크린샷 저장 폴더를 변경합니다")
            if !store.groups.isEmpty {
                Button("전체 삭제") { store.deleteAll() }
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.destructive)
                    .buttonStyle(.plain)
                    .help("모든 스크린샷을 삭제합니다")
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
        .glassSurface()
    }

    // MARK: 날짜별 콘텐츠

    private var content: some View {
        ScrollView(.vertical, showsIndicators: false) {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.groups) { group in
                        dateSection(group)
                    }
                }
                .padding(.bottom, 12)
                .coordinateSpace(name: "board")
                // ── 드래그 선택 제스처 ──────────────────────────────────────
                // .background 에 gesture 를 달면 전경 뷰가 이벤트를 먼저 소비해
                // 제스처가 발동되지 않는다. simultaneousGesture 는 다른 제스처와
                // 동시에 실행되므로 카드의 onDrag / 수평 ScrollView 와 충돌 없이 동작한다.
                //
                // 수평(가로) 드래그는 내부 ScrollView 에 맡기고,
                // 수직 성분이 더 클 때만 rubber-band 선택을 시작한다.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .named("board"))
                        .onChanged { value in
                            let dx = abs(value.translation.width)
                            let dy = abs(value.translation.height)

                            if !isDragSelecting {
                                // 수직 드래그일 때만 rubber-band 모드 진입
                                guard dy > dx else { return }
                                isDragSelecting  = true
                                preDragSelection = selectedIDs
                            }

                            let start = value.startLocation
                            let now   = value.location
                            let rect  = CGRect(
                                x:      min(start.x, now.x),
                                y:      min(start.y, now.y),
                                width:  abs(now.x - start.x),
                                height: abs(now.y - start.y)
                            )
                            dragRect = rect
                            // 드래그 영역과 겹치는 카드를 실시간 선택
                            let hit = Set(cardFrames.compactMap { d -> UUID? in
                                d.frame.intersects(rect) ? d.id : nil
                            })
                            selectedIDs = preDragSelection.union(hit)
                        }
                        .onEnded { _ in
                            dragRect        = nil
                            isDragSelecting = false
                        }
                )

                // 드래그 선택 영역 시각화 오버레이 (히트 테스트 제외)
                if let rect = dragRect {
                    Rectangle()
                        .fill(DS.Color.accent.opacity(0.12))
                        .overlay(Rectangle().stroke(DS.Color.accent.opacity(0.55), lineWidth: 1))
                        .frame(width: max(0, rect.width), height: max(0, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                        .allowsHitTesting(false)
                }
            }
            // 각 카드가 보고한 프레임 수집.
            // DispatchQueue.main.async: LazyHGrid 내 다수 카드가 동일 render pass에서
            // 동시에 preference를 write하면 SwiftUI가 "update multiple times" 경고를
            // 발생시킨다. 다음 run loop로 defer하여 경고 억제.
            .onPreferenceChange(CardFrameKey.self) { frames in
                DispatchQueue.main.async { cardFrames = frames }
            }
        }
    }

    private func dateSection(_ group: ScreenshotStore.DateGroup) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                Text(group.dateString)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.secondary)
                Text("· \(group.items.count)개")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.tertiary)
                Spacer()
                // 날짜 그룹 전체 선택
                Button(allSelected(group) ? "그룹 해제" : "그룹 선택") {
                    toggleGroupSelection(group)
                }
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.tertiary)
                .buttonStyle(.plain)
                Button("폴더 삭제") { store.deleteDateGroup(group) }
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.destructive)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, DS.Spacing.l)
            .padding(.top, DS.Spacing.m)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: [GridItem(.fixed(100))], spacing: DS.Spacing.s) {
                    ForEach(group.items) { item in
                        ScreenshotThumbnailCard(
                            item:           item,
                            isSelected:     selectedIDs.contains(item.id),
                            dragURLs:       dragURLs(for: item),
                            onDragOutStart: { controller.beginInternalFileDrag() },
                            onDragOutEnd:   { controller.finishInternalFileDrag() },
                            onToggleSelect: { toggleSelect(item.id) },
                            onCopy:         { store.copyToClipboard(item) },
                            onEdit:         { openEditor(for: item) },
                            onDelete:       { store.deleteItem(item) }
                        )
                        // "board" 좌표계 기준 카드 위치를 PreferenceKey 로 수집
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: CardFrameKey.self,
                                    value: [CardFrameData(
                                        id:    item.id,
                                        frame: geo.frame(in: .named("board"))
                                    )]
                                )
                            }
                        )
                    }
                }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.xs)
            }
        }
        .padding(.bottom, DS.Spacing.xs)
        .glassSurface()
    }

    // MARK: 빈 상태

    // Phase B2: 공통 EmptyStateView + CTA
    private var emptyState: some View {
        EmptyStateView(
            icon: "camera.viewfinder",
            title: "스크린샷 보드",
            subtitle: "단축키 탭에서 영역 캡처 또는 활성 창 캡처를 설정하면\n저장과 동시에 클립보드에 복사됩니다",
            actionLabel: "저장 폴더 변경",
            action: { store.chooseSaveFolder() }
        )
    }

    // MARK: 선택 헬퍼

    /// 이 카드를 드래그-아웃할 때 함께 내보낼 URL 목록.
    /// 카드가 현재 선택에 포함되면 선택된 모든 항목을(그룹 표시 순서대로),
    /// 선택에 없으면 이 카드 하나만 내보낸다 (Finder 다중 선택 드래그 관례).
    private func dragURLs(for item: ScreenshotStore.ScreenshotItem) -> [URL] {
        guard selectedIDs.contains(item.id) else { return [item.url] }
        return store.groups.flatMap(\.items)
            .filter { selectedIDs.contains($0.id) }
            .map(\.url)
    }

    private var visibleItemIDs: [UUID] {
        store.groups.flatMap { $0.items.map(\.id) }
    }

    private func toggleSelect(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) }
        else                        { selectedIDs.insert(id) }
    }

    private func allSelected(_ group: ScreenshotStore.DateGroup) -> Bool {
        group.items.allSatisfy { selectedIDs.contains($0.id) }
    }

    private func toggleGroupSelection(_ group: ScreenshotStore.DateGroup) {
        if allSelected(group) {
            group.items.forEach { selectedIDs.remove($0.id) }
        } else {
            group.items.forEach { selectedIDs.insert($0.id) }
        }
    }

    // MARK: 다중 선택 복사

    private func copySelectedToClipboard() {
        let items = store.groups.flatMap(\.items).filter { selectedIDs.contains($0.id) }
        guard !items.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let writers: [NSPasteboardWriting] = items.compactMap {
            ScreenshotPasteboardWriter(url: $0.url, image: $0.image)
        }
        pb.writeObjects(writers)
    }

    private func deleteSelected() {
        let items = store.groups.flatMap(\.items).filter { selectedIDs.contains($0.id) }
        items.forEach { store.deleteItem($0) }
        selectedIDs.removeAll()
    }

    private func openEditor(for item: ScreenshotStore.ScreenshotItem) {
        if let current = store.groups.flatMap(\.items).first(where: { $0.id == item.id }) {
            editingItem = current
        } else if FileManager.default.fileExists(atPath: item.url.path) {
            editingItem = item
        } else {
            store.lastError = "편집할 스크린샷 파일을 찾지 못했습니다."
        }
    }

    private func reconcileVisibleItems() {
        let all = Set(visibleItemIDs)
        selectedIDs = selectedIDs.intersection(all)
        if let editingItem, !all.contains(editingItem.id) {
            self.editingItem = nil
        }
    }
}