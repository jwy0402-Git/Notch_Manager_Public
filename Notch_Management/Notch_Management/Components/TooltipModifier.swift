import SwiftUI

// MARK: - DSTooltip
//
// 어두운 반투명 UI와 일관된 커스텀 호버 툴팁.
// - hover 후 약 400ms 지연되어 표시 (요구 범위 300~500ms)
// - 마우스가 벗어나면 즉시 사라짐 (지연·애니메이션 없음)
// - 버튼과 겹치지 않도록 기본 하단(.bottom)에 표시 (상단도 선택 가능)
// - allowsHitTesting(false) 로 아래 버튼의 클릭/호버를 방해하지 않음
// - 동일 텍스트를 accessibilityLabel 로도 설정해 VoiceOver 접근성 확보

struct DSTooltipModifier: ViewModifier {
    let text: String
    let edge: VerticalEdge

    @State private var isHovering = false
    @State private var isVisible = false
    @State private var revealTask: Task<Void, Never>?

    private static let revealDelay: UInt64 = 400_000_000   // 0.4s

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(text)
            .onHover { hovering in
                isHovering = hovering
                revealTask?.cancel()
                if hovering {
                    revealTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: Self.revealDelay)
                        guard !Task.isCancelled, isHovering else { return }
                        withAnimation(DS.Animation.micro) { isVisible = true }
                    }
                } else {
                    isVisible = false   // 즉시 사라짐
                }
            }
            .overlay(alignment: alignment) {
                if isVisible {
                    bubble
                        .fixedSize()
                        .offset(y: edge == .top ? -24 : 24)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
    }

    private var alignment: Alignment {
        edge == .top ? .top : .bottom
    }

    private var bubble: some View {
        Text(text)
            .font(DS.Typography.caption)
            .foregroundStyle(Color.white.opacity(0.85))   // 밝은 회색 텍스트
            .lineLimit(1)
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, DS.Spacing.xxs)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
                    .fill(Color.black.opacity(0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
                            .stroke(DS.Color.surfaceBorder, lineWidth: 0.5)
                    )
            )
            .dsShadow(DS.Shadow.card)
    }
}

extension View {
    /// 어두운 테마의 커스텀 호버 툴팁을 추가하고 동일 텍스트를 접근성 라벨로 설정한다.
    func dsTooltip(_ text: String, edge: VerticalEdge = .bottom) -> some View {
        modifier(DSTooltipModifier(text: text, edge: edge))
    }
}
