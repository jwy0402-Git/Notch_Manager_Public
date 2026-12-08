import SwiftUI

struct TextMemoryRow: View {
    let item: TextMemoryItem
    let isHighlighted: Bool
    /// 상위 3개 즐겨찾기에 지정된 단축키 표시문자열(예: "⌥⇧A"). 없으면 배지 숨김.
    var favoriteShortcut: String? = nil
    /// 슬롯 지정 메뉴에 표시할 슬롯 최대 개수. 0이면 메뉴를 숨긴다.
    var maxFavoriteSlots: Int = 0
    /// 슬롯 번호(1~maxFavoriteSlots) → 메뉴에 표시할 라벨.
    var slotLabel: (Int) -> String = { "\($0)" }
    let onFavorite: () -> Void
    /// 슬롯 지정/해제(nil). 사용자가 명시적으로 선택할 때만 호출된다.
    var onAssignSlot: (Int?) -> Void = { _ in }
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    /// 텍스트 프리뷰 펼침 상태. 기본은 접힘(3줄 + 말줄임). 클릭 또는 커서 접근 시 펼치고,
    /// 커서가 텍스트 영역을 벗어나거나 닫기(x) 버튼을 누르면 다시 접힌다.
    @State private var isTextExpanded = false
    @State private var isHovering = false

    private static let cardRadius = GlassSurfaceLevel.card.cornerRadius

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.s) {
            favoriteButton
            content
            actionButtons
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        // 즐겨찾기도 같은 중립 L3 카드 — 상태는 별·슬롯 배지만으로 표시한다
        .glassSurface(cornerRadius: Self.cardRadius)
        .overlay(stateOverlay)
        .onHover { isHovering = $0 }
        .animation(DS.Animation.contentFade, value: isHighlighted)
        .animation(DS.Animation.micro, value: isHovering)
    }

    /// Hover는 경계만 밝히고, 방금 캡처·붙여넣기된 항목만 잠시 강조색으로 표시한다.
    private var stateOverlay: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous)
        return shape
            .fill(isHighlighted ? DS.Color.accent.opacity(0.10) : (isHovering ? DS.Color.surfaceSecondary : .clear))
            .overlay(
                shape.strokeBorder(
                    isHighlighted ? DS.Color.accent.opacity(0.55) : (isHovering ? DS.Color.surfaceBorderStrong : .clear),
                    lineWidth: isHighlighted ? 1 : 0.75
                )
            )
            .allowsHitTesting(false)
    }

    private var favoriteButton: some View {
        VStack(spacing: 2) {
            Button(action: onFavorite) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .font(DS.Typography.tabIcon)
                    .foregroundStyle(item.isFavorite ? DS.Color.warning : DS.Color.tertiary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .dsTooltip(item.isFavorite ? "즐겨찾기 해제" : "즐겨찾기")
            .accessibilityLabel(item.isFavorite ? "즐겨찾기 해제" : "즐겨찾기")

            if item.isFavorite && maxFavoriteSlots > 0 {
                slotMenu
            }
        }
    }

    /// 즐겨찾기 항목에 번호 핫키 슬롯을 지정/변경/해제하는 메뉴. 슬롯은 사용자가 여기서
    /// 직접 선택할 때만 바뀌며, 다른 즐겨찾기가 추가/삭제돼도 자동으로 밀리지 않는다.
    private var slotMenu: some View {
        Menu {
            Button("단축키 지정 안 함") { onAssignSlot(nil) }
            Divider()
            ForEach(1...maxFavoriteSlots, id: \.self) { slot in
                Button {
                    onAssignSlot(slot)
                } label: {
                    if item.favoriteSlot == slot {
                        Label(slotLabel(slot), systemImage: "checkmark")
                    } else {
                        Text(slotLabel(slot))
                    }
                }
            }
        } label: {
            Text(favoriteShortcut ?? "단축키")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(favoriteShortcut != nil ? DS.Color.warning : DS.Color.tertiary)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background((favoriteShortcut != nil ? DS.Color.warning : DS.Color.tertiary).opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .dsTooltip(favoriteShortcut.map { "\($0) 단축키로 바로 붙여넣기 · 클릭해 슬롯 변경" } ?? "번호 핫키 슬롯 지정")
    }

    /// 정보 위계: 본문(제목이 있으면 제목이 요약으로 위에) → 출처·시각 → 태그. 메타데이터는 칩 없이 작게.
    private var content: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            if let title = item.title {
                Text(title)
                    .font(DS.Typography.labelSmall.weight(.semibold))
                    .foregroundStyle(DS.Color.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            previewText

            metadataRow

            if !item.tags.isEmpty {
                tagList
            }
        }
    }

    private var metadataRow: some View {
        HStack(spacing: DS.Spacing.xxs) {
            Label(item.source.label, systemImage: item.source.icon)
                .labelStyle(.titleAndIcon)
                .dsTooltip(sourceTooltip)
            Text("· \(timeLabel)")
            if let originLabel {
                Text(originLabel)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .font(DS.Typography.caption)
        .foregroundStyle(DS.Color.tertiary)
        .lineLimit(1)
    }

    /// 접힘: 3줄 말줄임. 펼침: 커서 접근/클릭 시 전문 표시 + 닫기(x) 버튼.
    /// 커서가 이 영역을 벗어나면 자동으로 다시 접힌다.
    private var previewText: some View {
        HStack(alignment: .top, spacing: DS.Spacing.xxs) {
            Text(item.preview)
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.primary)
                .lineLimit(isTextExpanded ? nil : 3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            if isTextExpanded {
                Button {
                    isTextExpanded = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DS.Color.tertiary)
                }
                .buttonStyle(.plain)
                .dsTooltip("접기")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isTextExpanded = hovering
        }
        .onTapGesture {
            isTextExpanded = true
        }
        .animation(DS.Animation.contentFade, value: isTextExpanded)
    }

    private var tagList: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Spacing.xxs) {
                ForEach(item.tags, id: \.self) { tag in
                    // 태그는 메타데이터 — 강조색 대신 중립 칩으로 본문보다 낮은 위계를 둔다
                    Text("#\(tag)")
                        .font(DS.Typography.captionMedium)
                        .foregroundStyle(DS.Color.secondary)
                        .padding(.horizontal, DS.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(DS.Color.surfacePrimary)
                        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous))
                        .accessibilityLabel("태그 \(tag)")
                }
            }
        }
    }

    private var originLabel: String? {
        guard let app = item.sourceApp, !app.isEmpty else { return nil }
        return "· \(app)"
    }

    private var sourceTooltip: String {
        switch item.source {
        case .manual:
            return "직접 입력한 텍스트"
        case .scraped:
            let method = item.captureMethod?.label ?? "캡처"
            if let app = item.sourceApp, !app.isEmpty {
                return "\(app)에서 스크랩 · \(method)"
            }
            return "스크랩 · \(method)"
        }
    }

    /// 보조 액션은 칩 배경 없이 두고, 커서가 카드에 없을 때는 낮춰 둔다(숨기지 않음 — 키보드·VoiceOver 접근 유지).
    private var actionButtons: some View {
        HStack(spacing: 0) {
            iconButton("doc.on.doc", label: "클립보드에 복사", action: onCopy)
            iconButton("doc.on.clipboard", label: "현재 앱에 붙여넣기", action: onPaste)
            iconButton("pencil", label: "텍스트 편집", action: onEdit)
            iconButton("trash", label: "텍스트 삭제", isDestructive: true, action: onDelete)
        }
        .opacity(isHovering ? 1 : 0.55)
    }

    private func iconButton(
        _ icon: String,
        label: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DS.Typography.tabIcon)
                .foregroundStyle(isDestructive && isHovering ? DS.Color.destructive : DS.Color.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(GlassNavChipStyle(isSelected: false))
        .dsTooltip(label)
        .accessibilityLabel(label)
    }

    private var timeLabel: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter.string(from: item.createdAt)
    }
}
