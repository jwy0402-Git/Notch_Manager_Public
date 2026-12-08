import SwiftUI

// Phase B2 — 빈 상태 공통 컴포넌트.
// Screenshot/Web/FileTray/WorkspaceRestore의 서로 다른 빈 상태 구현을 통합하고,
// 필요 시 CTA 버튼으로 다음 행동을 안내한다. DS 토큰만 사용.

struct EmptyStateView: View {
    let icon: String          // SF Symbol
    let title: String
    var subtitle: String? = nil
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: DS.Spacing.l) {
            Spacer()

            // 안내 문구는 한 요소로 읽히게 묶고, 버튼은 따로 두어 VoiceOver로 실행할 수 있게 한다.
            VStack(spacing: DS.Spacing.l) {
                ZStack {
                    Circle()
                        .fill(DS.Color.surfaceSecondary)
                        .frame(width: 80, height: 80)
                    Image(systemName: icon)
                        .font(.system(size: 30, weight: .ultraLight))
                        .foregroundStyle(DS.Color.tertiary)
                }

                Text(title)
                    .font(DS.Typography.labelMedium)
                    .foregroundStyle(DS.Color.secondary)

                if let subtitle {
                    Text(subtitle)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
            .accessibilityElement(children: .combine)

            if let actionLabel, let action {
                // 강조색 글자 대신 Floating 칩(선택 상태) — 컬러 배경 위에서도 글자 대비를 지킨다
                Button(action: action) {
                    Text(actionLabel)
                        .font(DS.Typography.labelSmall)
                        .padding(.horizontal, DS.Spacing.l)
                        .padding(.vertical, DS.Spacing.xs)
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(GlassNavChipStyle(isSelected: true))
                .accessibilityLabel(actionLabel)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
