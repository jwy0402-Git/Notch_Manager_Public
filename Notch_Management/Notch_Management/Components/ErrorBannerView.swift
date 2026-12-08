import SwiftUI

// Phase B4 — 에러 토스트 배너.
// 침묵 실패(파일 드롭/스냅샷 저장·삭제 등)를 사용자에게 노출한다.
// message가 설정되면 표시되고 3초 후 자동 dismiss된다.

struct ErrorBannerView: View {
    @Binding var message: String?
    var autoDismissSeconds: TimeInterval = 3

    var body: some View {
        Group {
            if let message {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.warning)
                    Text(message)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.primary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(DS.Animation.micro) { self.message = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(DS.Color.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("오류 메시지 닫기")
                }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.s)
                .glassBackground(material: DS.Material.overlay, cornerRadius: DS.Radius.surface)
                .padding(.horizontal, DS.Spacing.l)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(nanoseconds: UInt64(autoDismissSeconds * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    withAnimation(DS.Animation.micro) { self.message = nil }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(DS.Animation.micro, value: message != nil)
    }
}
