import SwiftUI

// Phase B1 — 다중 선택 액션 바 공통 컴포넌트.
// ScreenshotBoardView/FileTrayView의 중복 구현을 통합한다. DS 토큰만 사용.

struct SelectionAction: Identifiable {
    enum Role { case normal, destructive }

    let id = UUID()
    let label: String
    let systemImage: String?
    let role: Role
    let handler: () -> Void

    init(_ label: String, systemImage: String? = nil,
         role: Role = .normal, handler: @escaping () -> Void) {
        self.label = label
        self.systemImage = systemImage
        self.role = role
        self.handler = handler
    }
}

struct SelectionActionsBar: View {
    let count: Int
    let actions: [SelectionAction]
    let onDeselect: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var glassSettings = GlassAppearanceSettings.shared
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.accent)
            Text("\(count)개 선택됨")
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.secondary)

            Spacer()

            ForEach(actions) { action in
                Button(action: action.handler) {
                    if let icon = action.systemImage {
                        Label(action.label, systemImage: icon)
                            .font(DS.Typography.labelMicro)
                    } else {
                        Text(action.label)
                            .font(DS.Typography.labelMicro)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(action.role == .destructive ? DS.Color.destructive : DS.Color.accent)
                .help(action.label)
                .accessibilityLabel(action.label)
            }

            Button(action: onDeselect) {
                Text("해제")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.tertiary)
            }
            .buttonStyle(.plain)
            .help("선택을 모두 해제합니다")
            .accessibilityLabel("선택 해제")
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xs)
        .glassSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(count)개 항목 선택됨")
    }
}
