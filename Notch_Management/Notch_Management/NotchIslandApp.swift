import SwiftUI
import AppKit

@main
struct NotchIslandApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // 메인 윈도우 없음 — 노치 패널만 사용
        Settings {
            EmptyView()
        }
    }
}
