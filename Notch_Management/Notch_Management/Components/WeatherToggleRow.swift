import SwiftUI
import AppKit

// MARK: - WeatherToggleRow
// 시스템 탭의 날씨 켜기. 켤 때만 위치 권한을 요청하고(기본 꺼짐), 권한 상태와 현재 날씨를 한 행에 보여 준다.

struct WeatherToggleRow: View {
    @ObservedObject var weather: WeatherManager
    let fg: GlassForeground

    /// 시스템 탭을 열 때 이 간격 안에 갱신했으면 다시 요청하지 않는다.
    private static let refreshInterval: TimeInterval = 30 * 60

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: symbol)
                .font(DS.Typography.labelMedium)
                .foregroundStyle(weather.isEnabled ? fg.primary : fg.tertiary)
                .frame(width: 22)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("날씨 표시")
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(fg.primary)
                Text(statusText)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: DS.Spacing.s)

            if let action = pendingAction {
                Button(action.label, action: action.run)
                    .font(DS.Typography.captionMedium)
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .accessibilityHint(action.hint)
            }

            Toggle("날씨 표시", isOn: Binding(
                get: { weather.isEnabled },
                set: { weather.setEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityHint("켜면 위치 권한을 한 번 요청합니다")
        }
        .padding(DS.Spacing.m)
        .glassSurface()
        .onAppear { weather.refreshIfAuthorized(maxAge: Self.refreshInterval) }
    }

    private var symbol: String {
        if case .ready(let condition, _) = weather.displayState { return condition.sfSymbol }
        return "cloud.sun"
    }

    private var statusText: String {
        switch weather.displayState {
        case .off:
            return "꺼짐 · 위치를 사용하지 않습니다"
        case .needsPermission:
            return "위치 권한이 필요합니다"
        case .awaitingResponse:
            return "위치 권한 응답을 기다리는 중"
        case .denied:
            return "위치 권한이 거부됨 · 시스템 설정에서 허용할 수 있습니다"
        case .restricted:
            return "이 Mac에서는 위치 서비스가 제한되어 있습니다"
        case .loading:
            return "날씨를 불러오는 중"
        case .ready(let condition, let temperature):
            return "\(condition.label) · \(Int(temperature.rounded()))°C · \(weather.season.rawValue)"
        case .failed(let message):
            return message
        }
    }

    private struct RowAction {
        let label: String
        let hint: String
        let run: () -> Void
    }

    /// 상태별 다음 행동 — 권한 요청(재실행 후 미결정), 시스템 설정 열기(거부), 다시 시도(실패).
    private var pendingAction: RowAction? {
        switch weather.displayState {
        case .needsPermission:
            return RowAction(label: "권한 요청", hint: "위치 권한 대화상자를 엽니다") { weather.requestWeatherUpdate() }
        case .denied:
            return RowAction(label: "시스템 설정", hint: "위치 서비스 설정을 엽니다") { Self.openLocationSettings() }
        case .failed:
            return RowAction(label: "다시 시도", hint: "날씨를 다시 불러옵니다") { weather.requestWeatherUpdate() }
        default:
            return nil
        }
    }

    private static func openLocationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else { return }
        NSWorkspace.shared.open(url)
    }
}
