import SwiftUI

// MARK: - DustPopoverView
// NSPopover 콘텐츠: DusT 이미지 + 자동시작/재시작/종료만 유지

struct DustPopoverView: View {

    @ObservedObject var memMonitor: MemoryMonitor
    @ObservedObject var weatherManager: WeatherManager
    @ObservedObject var eventBus: DustEventBus
    let dustStatus: () -> DustCompanionStatus
    let onEnableDust: () -> Void
    let onDisableDust: () -> Void
    let onStopDust: () -> Void
    let onRestartDust: () -> Void

    @State private var statusText = "Checking..."

    private var ramState: DustState { DustState.from(frac: memMonitor.usedFrac) }
    private var variant: DustVariant {
        DustVariantResolver.resolve(
            ramState: ramState,
            weather: weatherManager.condition,
            event: eventBus.currentEvent
        )
    }

    var body: some View {
        VStack(spacing: 16) {

            // 1. DusT 3D 이미지 카드
            DustAnimatedCardView(variant: variant)
                .frame(width: 80, height: 80)

            // 2. 표정 텍스트
            VStack(spacing: 4) {
                Text(variant.label)
                    .font(DS.Typography.labelLarge)
                    .foregroundStyle(ramState.color)
                Text(variant.sublabel)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(.secondary)
            }

            lifecycleCard
        }
        .padding(16)
        .frame(width: 260)
        .preferredColorScheme(.dark)
        .onAppear { refreshStatus() }
    }

    private var lifecycleCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text("자동시작")
                    .font(DS.Typography.captionMedium)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { dustStatus().isEnabled },
                    set: { enabled in
                        if enabled { onEnableDust() } else { onDisableDust() }
                        refreshStatus(after: 0.6)
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            Text(statusText)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(dustStatus().isRunning ? .green : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            HStack(spacing: 6) {
                lifecycleButton("재시작", systemImage: "arrow.clockwise") {
                    onRestartDust()
                    refreshStatus(after: 0.8)
                }
                lifecycleButton("종료", systemImage: "power") {
                    onStopDust()
                    refreshStatus()
                }
                .disabled(!dustStatus().isRunning)
                .opacity(dustStatus().isRunning ? 1 : 0.55)
            }
        }
        .padding(12)
        .background(.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func lifecycleButton(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(DS.Typography.labelMicro)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func refreshStatus(after delay: TimeInterval = 0) {
        guard delay > 0 else {
            statusText = dustStatus().summary
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            statusText = dustStatus().summary
        }
    }
}
