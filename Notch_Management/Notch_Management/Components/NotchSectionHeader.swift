import SwiftUI

// MARK: - NotchSectionHeader
// ThemeView, ToolsView, ShortcutsSettingsView, ScreenshotBoardView의
// 중복된 private sectionHeader 함수를 대체하는 공유 컴포넌트

struct NotchSectionHeader: View {
    let title: String
    let icon: String
    var tracking: CGFloat = 0.5

    var body: some View {
        let label = Label(title, systemImage: icon)
            .font(DS.Typography.sectionHeader)
            // 소제목은 카드 없이 투과 Shell 위에 놓인다 — 밝은 배경을 비추는 Shell 위에서도 4.5:1을 넘도록
            // 본문과 같은 색을 쓰고, 위계는 작은 대문자·굵기·자간으로 표현한다.
            .foregroundStyle(DS.Color.primary)
            .textCase(.uppercase)
        // .tracking(_:)은 macOS 13.0+ 전용 — 배포 타깃 12.3에서는 자간 없이 표시
        if #available(macOS 13.0, *) {
            label.tracking(tracking)
        } else {
            label
        }
    }
}
