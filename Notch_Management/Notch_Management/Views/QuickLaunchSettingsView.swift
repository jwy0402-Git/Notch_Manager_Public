import SwiftUI
import AppKit

// MARK: - QuickLaunchSettingsView
//
// 설정 탭의 "메뉴바 빠른 실행" 섹션. 분류별로
//  - 고정된 항목: 순서 변경(위/아래), 고정 해제
//  - 고정 가능한 액션: 고정
// 도구(앱)는 도구 탭에서 타일을 우클릭해 고정한다.

struct QuickLaunchSettingsView: View {

    @ObservedObject var pins: MenuBarPinStore
    @StateObject private var glassSettings = GlassAppearanceSettings.shared

    @Environment(\.colorScheme) private var colorScheme
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("고정한 기능만 분류별 메뉴바 아이콘으로 표시됩니다. 도구는 도구 탭에서 앱을 우클릭해 고정합니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(QuickLaunchCategory.allCases) { category in
                categoryCard(category)
            }
        }
    }

    private func categoryCard(_ category: QuickLaunchCategory) -> some View {
        let pinned = pins.pins(in: category)
        let available = QuickLaunchCatalog.actions(in: category)
            .map { QuickLaunchPin.action($0) }
            .filter { !pins.isPinned($0) }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: category.symbolName)
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.secondary)
                Text(category.title)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)
                Spacer()
                Text(pinned.isEmpty ? "메뉴바에 없음" : "\(pinned.count)개 고정")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
            }

            ForEach(pinned) { pin in pinnedRow(pin) }
            ForEach(available) { pin in availableRow(pin) }

            if category == .tools && pinned.isEmpty {
                Text("도구 탭에서 앱 타일을 우클릭 → 메뉴바에 고정")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
            }
        }
        .padding(12)
        .glassSurface()
    }

    private func pinnedRow(_ pin: QuickLaunchPin) -> some View {
        HStack(spacing: 8) {
            rowIcon(pin)
            Text(pin.title)
                .font(DS.Typography.caption)
                .foregroundStyle(fg.primary)
                .lineLimit(1)
            Spacer()
            iconButton("chevron.up", help: "위로") { pins.move(id: pin.id, by: -1) }
                .disabled(!pins.canMove(id: pin.id, by: -1))
            iconButton("chevron.down", help: "아래로") { pins.move(id: pin.id, by: 1) }
                .disabled(!pins.canMove(id: pin.id, by: 1))
            iconButton("pin.slash", help: "메뉴바 고정 해제") { pins.unpin(id: pin.id) }
        }
    }

    private func availableRow(_ pin: QuickLaunchPin) -> some View {
        HStack(spacing: 8) {
            rowIcon(pin)
            Text(pin.title)
                .font(DS.Typography.caption)
                .foregroundStyle(fg.tertiary)
                .lineLimit(1)
            Spacer()
            iconButton("pin", help: "메뉴바에 고정") { pins.pin(pin) }
        }
    }

    @ViewBuilder
    private func rowIcon(_ pin: QuickLaunchPin) -> some View {
        if pin.kind == .application {
            Image(nsImage: NSWorkspace.shared.icon(forFile: pin.value))
                .resizable()
                .frame(width: 14, height: 14)
        } else {
            Image(systemName: pin.action.map { QuickLaunchCatalog.symbolName(for: $0) } ?? "bolt")
                .font(DS.Typography.caption)
                .foregroundStyle(fg.secondary)
                .frame(width: 14, alignment: .center)
        }
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(DS.Typography.caption)
                .foregroundStyle(fg.secondary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
