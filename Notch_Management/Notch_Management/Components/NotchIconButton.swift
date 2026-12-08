import SwiftUI

// MARK: - NotchIconButton
// TimerView.glassBtn, MirrorView.controlButton을 통합한 공유 아이콘 버튼

struct NotchIconButton: View {
    enum Style {
        case glass
        case primary(SwiftUI.Color)
        case destructive
    }

    let icon: String
    var style: Style = .glass
    var size: CGFloat = 40
    var iconFont: Font = .system(size: 15, weight: .medium)
    var accessibilityLabel: String = ""
    let action: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(iconFont)
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(backgroundFill)
                .clipShape(Circle())
                .scaleEffect(isPressed ? 0.92 : (isHovered ? 1.05 : 1.0))
                .animation(DS.Animation.interactive, value: isPressed)
                .animation(DS.Animation.micro, value: isHovered)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel.isEmpty ? icon : accessibilityLabel)
        .help(accessibilityLabel)   // Phase B5: 빈 문자열이면 툴팁 미표시
        .onHover { isHovered = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }

    private var foregroundColor: SwiftUI.Color {
        switch style {
        case .glass:             return DS.Color.secondary
        case .primary:           return .white
        case .destructive:       return DS.Color.destructive
        }
    }

    @ViewBuilder
    private var backgroundFill: some View {
        switch style {
        case .glass:
            Circle().fill(DS.Color.surfacePrimary)
        case .primary(let tint):
            Circle().fill(
                LinearGradient(
                    colors: [tint, tint.opacity(0.7)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        case .destructive:
            Circle().fill(DS.Color.destructive.opacity(0.15))
        }
    }
}
