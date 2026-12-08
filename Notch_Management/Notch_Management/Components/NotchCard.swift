import SwiftUI

// MARK: - NotchCard
// ThemeView, ToolsView, ShortcutsSettingsView의 cardBg 패턴을 대체합니다.

struct NotchCard<Content: View>: View {
    var cornerRadius: CGFloat = DS.Radius.surface
    var horizontalPadding: CGFloat = DS.Spacing.xl
    var verticalPadding: CGFloat = DS.Spacing.m
    let content: Content

    init(
        cornerRadius: CGFloat = DS.Radius.surface,
        horizontalPadding: CGFloat = DS.Spacing.xl,
        verticalPadding: CGFloat = DS.Spacing.m,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(DS.Color.surfacePrimary)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(DS.Color.surfaceBorder, lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
