import SwiftUI
import AppKit

struct TextCaptureFeedback: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}

struct TextCaptureToast: View {
    @Binding var feedback: TextCaptureFeedback?

    var body: some View {
        Group {
            if let feedback {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: feedback.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(feedback.isError ? DS.Color.warning : DS.Color.success)
                    Text(feedback.message)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.primary)
                        .lineLimit(2)
                }
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.s)
                .glassBackground(material: DS.Material.overlay, cornerRadius: DS.Radius.input)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: feedback.id) {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(DS.Animation.micro) { self.feedback = nil }
                }
                .accessibilityLabel(feedback.message)
            }
        }
        .animation(DS.Animation.micro, value: feedback)
    }
}

// MARK: - SuccessBannerView
//
// 짧은 성공 피드백 토스트. message 가 설정되면 표시되고 일정 시간 후 자동 dismiss.
// ErrorBannerView 와 동일한 톤(상단 글래스 배너)으로 일관성을 유지한다.

struct SuccessBannerView: View {
    @Binding var message: String?
    var autoDismissSeconds: TimeInterval = 2

    var body: some View {
        Group {
            if let message {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.success)
                    Text(message)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.primary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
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

// MARK: - AccessibilityPermissionBanner
//
// 손쉬운 사용(Accessibility) 권한 부재 안내 배너.
// System Settings > Privacy & Security > Accessibility 로 이동하는 버튼과 닫기 버튼을 제공한다.

struct AccessibilityPermissionBanner: View {
    @Binding var isPresented: Bool
    var settingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    var body: some View {
        Group {
            if isPresented {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: "lock.shield")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.warning)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("손쉬운 사용 권한이 필요합니다")
                            .font(DS.Typography.captionMedium)
                            .foregroundStyle(DS.Color.primary)
                        Text("선택 텍스트를 캡처하려면 권한을 허용하세요")
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Color.tertiary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)

                    Button("설정 열기") { openSettings() }
                        .font(DS.Typography.captionMedium)
                        .buttonStyle(.plain)
                        .foregroundStyle(DS.Color.accent)

                    Button { isPresented = false } label: {
                        Image(systemName: "xmark")
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(DS.Color.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("권한 안내 닫기")
                }
                .padding(.horizontal, DS.Spacing.l)
                .padding(.vertical, DS.Spacing.s)
                .glassBackground(material: DS.Material.overlay, cornerRadius: DS.Radius.surface)
                .padding(.horizontal, DS.Spacing.l)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(DS.Animation.micro, value: isPresented)
    }

    private func openSettings() {
        guard let url = URL(string: settingsURL) else { return }
        NSWorkspace.shared.open(url)
    }
}
