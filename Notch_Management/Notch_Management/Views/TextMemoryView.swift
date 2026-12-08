import SwiftUI

// MARK: - TextMemoryView

struct TextMemoryView: View {
    @ObservedObject var store: TextMemoryStore
    @ObservedObject var hotkeyManager: HotkeyManager

    @State private var filter: TextMemoryFilter = .all
    @State private var query: String = ""
    @State private var showingEditor = false
    @State private var editingItem: TextMemoryItem?
    @State private var draftTitle = ""
    @State private var draftTags = ""
    @State private var draftText = ""
    @FocusState private var isSearchFocused: Bool

    private let pasteService = TextMemoryPasteService()

    private var visibleItems: [TextMemoryItem] {
        store.displayedItems(filter: filter, query: query)
    }

    /// 항목ID → 사용자가 직접 지정한 슬롯(favoriteSlot)에 실제로 바인딩된 단축키 표시문자열
    /// (예: "⌥⇧1"). 슬롯 지정은 즐겨찾기 추가/삭제와 무관하게 고정되며, 바인딩이 없으면(설정에서
    /// 지움) 배지가 숨겨진다.
    private var favoriteShortcutByID: [UUID: String] {
        var map: [UUID: String] = [:]
        for item in store.favoriteItems {
            guard let slot = item.favoriteSlot,
                  let action = AppAction.favoriteTextMemorySlotAction(slot),
                  let binding = hotkeyManager.bindings[action.id] else { continue }
            map[item.id] = binding.displayText
        }
        return map
    }

    /// 슬롯 지정 메뉴에 표시할 라벨 — 슬롯 번호 + (있으면) 실제 바인딩된 단축키.
    private func slotMenuLabel(_ slot: Int) -> String {
        if let action = AppAction.favoriteTextMemorySlotAction(slot),
           let binding = hotkeyManager.bindings[action.id] {
            return "\(slot) · \(binding.displayText)"
        }
        return "\(slot) (단축키 미설정)"
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            if store.items.isEmpty {
                emptyState
            } else if visibleItems.isEmpty {
                noResultsState
            } else {
                list
            }

            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            VStack(spacing: DS.Spacing.xs) {
                AccessibilityPermissionBanner(isPresented: $store.needsAccessibilityPermission)
                ErrorBannerView(message: $store.lastError)
                SuccessBannerView(message: $store.statusMessage)
            }
            .padding(.top, DS.Spacing.xs)
        }
        .sheet(isPresented: $showingEditor, onDismiss: clearDraft) {
            TextMemoryEditorSheet(
                sheetTitle: editingItem == nil ? "텍스트 추가" : "텍스트 편집",
                memoryTitle: $draftTitle,
                tags: $draftTags,
                text: $draftText,
                onCancel: {
                    showingEditor = false
                },
                onSave: {
                    saveDraft()
                    showingEditor = false
                }
            )
        }
    }

    /// 검색·필터·추가를 한 줄의 Floating 컨트롤로 둔다 — 두 줄 회색 표면과 구분선을 없앴다.
    private var topBar: some View {
        HStack(spacing: DS.Spacing.s) {
            searchField

            SegmentedPicker(selection: $filter, options: TextMemoryFilter.allCases, isCompact: true) { option in
                "\(option.label) \(store.itemCount(for: option))"
            }
            .fixedSize()

            Button {
                beginAdding()
            } label: {
                Image(systemName: "plus")
                    .font(DS.Typography.tabIcon)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassNavChipStyle(isSelected: false))
            .glassFloating(in: Circle())
            .help("텍스트 추가")
            .accessibilityLabel("텍스트 추가")
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.top, DS.Spacing.xxs)
        .padding(.bottom, DS.Spacing.s)
    }

    private var searchField: some View {
        HStack(spacing: DS.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
            // 기본 placeholder 색은 유리 위에서 거의 보이지 않아 같은 위치에 3차 글자색으로 그린다
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.primary)
                .focused($isSearchFocused)
                .accessibilityLabel("텍스트 메모리 검색")
                .overlay(alignment: .leading) {
                    if query.isEmpty {
                        Text("제목, #태그, 내용 검색")
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(DS.Color.secondary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                }
                .buttonStyle(.plain)
                .help("검색어 지우기")
                .accessibilityLabel("검색어 지우기")
            }
        }
        .padding(.horizontal, DS.Spacing.m)
        .frame(height: 30)
        .glassFloating(in: Capsule(style: .continuous))
        // 포커스 상태 — 입력 중임을 강조색 테두리로 분명히 한다
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(DS.Color.accent.opacity(isSearchFocused ? 0.7 : 0), lineWidth: 1)
        )
        .animation(DS.Animation.micro, value: isSearchFocused)
    }

    private var list: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: DS.Spacing.s) {
                ForEach(visibleItems) { item in
                    TextMemoryRow(
                        item: item,
                        isHighlighted: store.highlightedItemID == item.id,
                        favoriteShortcut: favoriteShortcutByID[item.id],
                        maxFavoriteSlots: TextMemoryStore.maxFavoriteSlots,
                        slotLabel: slotMenuLabel,
                        onFavorite: { store.toggleFavorite(id: item.id) },
                        onAssignSlot: { slot in store.assignFavoriteSlot(id: item.id, slot: slot) },
                        onCopy: { store.copyToClipboard(item) },
                        onPaste: { paste(item) },
                        onEdit: { edit(item) },
                        onDelete: { store.deleteItem(id: item.id) }
                    )
                }
            }
            .padding(.horizontal, DS.Spacing.l)
            .padding(.vertical, DS.Spacing.s)
        }
        .onChange(of: store.highlightedItemID) { id in
            guard let id else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                store.clearHighlight(id: id)
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: "text.quote",
            title: "텍스트 메모리",
            subtitle: "스크랩한 텍스트와 직접 입력한 텍스트를\n즐겨찾기와 함께 보관합니다",
            actionLabel: "텍스트 추가",
            action: beginAdding
        )
    }

    private var noResultsState: some View {
        EmptyStateView(
            icon: "text.magnifyingglass",
            title: "결과 없음",
            subtitle: "검색어나 필터를 바꾸면 저장된 텍스트를 다시 볼 수 있습니다"
        )
    }

    private var bottomBar: some View {
        HStack(spacing: DS.Spacing.s) {
            // 카드 밖(투과 Shell 위) 글자라 보조 글자색으로 대비를 지킨다
            Text(query.isEmpty ? "\(store.items.count)개" : "검색 결과 \(visibleItems.count)개")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.secondary)
            Spacer()
            if !store.items.isEmpty {
                Button {
                    store.copyLatestToClipboard()
                } label: {
                    // 강조색 글자는 투과 Shell 위에서 대비가 부족했다(실측 1.3~2.3:1) — 아이콘만 강조색
                    HStack(spacing: DS.Spacing.xxs) {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(DS.Color.accent)
                        Text("최근 복사")
                            .foregroundStyle(DS.Color.primary)
                    }
                    .font(DS.Typography.labelMicro)
                }
                .buttonStyle(.plain)
                .help("최근 텍스트를 클립보드에 복사합니다")
                .accessibilityLabel("최근 텍스트 복사")
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.s)
    }

    private func edit(_ item: TextMemoryItem) {
        editingItem = item
        draftTitle = item.title ?? ""
        draftTags = item.tags.map { "#\($0)" }.joined(separator: " ")
        draftText = item.text
        showingEditor = true
    }

    private func saveDraft() {
        let tags = parsedTags(draftTags)
        if let editingItem {
            store.updateItem(id: editingItem.id, text: draftText, title: draftTitle, tags: tags)
        } else {
            store.addText(draftText, source: .manual, title: draftTitle, tags: tags)
        }
    }

    private func clearDraft() {
        editingItem = nil
        draftTitle = ""
        draftTags = ""
        draftText = ""
    }

    private func beginAdding() {
        clearDraft()
        showingEditor = true
    }

    private func parsedTags(_ input: String) -> [String] {
        input.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ",")))
            .filter { !$0.isEmpty }
    }

    private func paste(_ item: TextMemoryItem) {
        Task { @MainActor in
            do {
                try await pasteService.paste(item, from: store)
                store.needsAccessibilityPermission = false
            } catch TextMemoryPasteError.accessibilityPermissionRequired {
                store.needsAccessibilityPermission = true
            } catch {
                store.lastError = error.localizedDescription
            }
        }
    }
}

// MARK: - TextMemoryEditorSheet

private struct TextMemoryEditorSheet: View {
    let sheetTitle: String
    @Binding var memoryTitle: String
    @Binding var tags: String
    @Binding var text: String
    let onCancel: () -> Void
    let onSave: () -> Void

    private var canSave: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text(sheetTitle)
                .font(DS.Typography.labelMedium)
                .foregroundStyle(DS.Color.primary)

            editorField(label: "제목", placeholder: "나중에 알아보기 쉬운 제목", text: $memoryTitle)
            editorField(label: "해시태그", placeholder: "#업무 #아이디어 (쉼표도 사용 가능)", text: $tags)

            Text("본문")
                .font(DS.Typography.captionSemibold)
                .foregroundStyle(DS.Color.secondary)
            TextEditor(text: $text)
                .font(DS.Typography.labelSmall)
                .modifier(HiddenScrollBackgroundIfAvailable())
                .padding(DS.Spacing.s)
                .frame(width: 460, height: 220)
                .background(DS.Color.surfacePrimary)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
                        .stroke(DS.Color.surfaceBorder, lineWidth: 0.5)
                )

            HStack {
                Spacer()
                Button("취소", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("저장", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 500)
    }

    private func editorField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text(label)
                .font(DS.Typography.captionSemibold)
                .foregroundStyle(DS.Color.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(DS.Typography.labelSmall)
                .padding(.horizontal, DS.Spacing.s)
                .frame(height: 32)
                .background(DS.Color.surfacePrimary)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous))
                .overlay(editorBorder)
        }
    }

    private var editorBorder: some View {
        RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
            .stroke(DS.Color.surfaceBorder, lineWidth: 0.5)
    }
}

// .scrollContentBackground(.hidden)은 macOS 13.0+ 전용 — 배포 타깃 12.3에서는 기본 배경 유지
private struct HiddenScrollBackgroundIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.scrollContentBackground(.hidden)
        } else {
            content
        }
    }
}
