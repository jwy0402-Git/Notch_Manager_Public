import SwiftUI

// MARK: - SegmentedPicker
//
// Pill-style segmented control — SwiftUI 기본 Picker 대비 슬라이딩 indicator + 커스텀 레이블.

struct SegmentedPicker<T: Hashable>: View {

    @Binding var selection: T
    let options: [T]
    /// 콘텐츠 폭에 맞춘 Floating 칩 모양 — 검색창 옆 필터처럼 한 줄에 함께 놓일 때 쓴다.
    var isCompact = false
    let labelBuilder: (T) -> AnyView

    @Namespace private var ns

    var body: some View {
        if isCompact { compactBody } else { regularBody }
    }

    private var regularBody: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(DS.Animation.interactive) { selection = option }
                } label: {
                    labelBuilder(option)
                        .font(DS.Typography.labelSmall)
                        .foregroundStyle(selection == option ? Color.primary : DS.Color.secondary)
                        .padding(.horizontal, DS.Spacing.s)
                        .padding(.vertical, DS.Spacing.xxs + 1)
                        .frame(maxWidth: .infinity)
                        .background {
                            if selection == option {
                                RoundedRectangle(cornerRadius: DS.Radius.surface - 2, style: .continuous)
                                    .fill(DS.Color.surfaceSelected)
                                    .matchedGeometryEffect(id: "indicator", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DS.Color.surfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .strokeBorder(DS.Color.surfaceBorder, lineWidth: 0.5)
        )
    }

    /// Floating Navigation과 같은 칩 상태(Normal·Hover·Pressed·Selected)를 쓰는 작은 세그먼트.
    private var compactBody: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(DS.Animation.interactive) { selection = option }
                } label: {
                    labelBuilder(option)
                        .font(DS.Typography.captionMedium)
                        .lineLimit(1)
                        .padding(.horizontal, DS.Spacing.s)
                        .padding(.vertical, DS.Spacing.xxs)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(GlassNavChipStyle(isSelected: selection == option))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3)
        .glassFloating(in: Capsule(style: .continuous))
    }
}

// MARK: - 텍스트 전용 편의 생성자

extension SegmentedPicker {
    init(selection: Binding<T>, options: [T], isCompact: Bool = false, label: @escaping (T) -> String) {
        self._selection = selection
        self.options = options
        self.isCompact = isCompact
        self.labelBuilder = { option in AnyView(Text(label(option))) }
    }
}
