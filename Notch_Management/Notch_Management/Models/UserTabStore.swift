import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - UserApp

/// 사용자가 등록한 앱 런처 항목
struct UserApp: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var bundlePath: String         // "/Applications/Safari.app" 등 절대 경로

    /// NSWorkspace 를 통해 앱 실행
    func launch() {
        let url = URL(fileURLWithPath: bundlePath)
        NSWorkspace.shared.openApplication(
            at: url,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, _ in }
    }

    /// 앱 아이콘 (NSImage) — 번들에서 직접 읽음
    var icon: NSImage {
        NSWorkspace.shared.icon(forFile: bundlePath)
    }
}

// MARK: - UserPage

/// 사용자가 직접 만든 탭 페이지
struct UserPage: Codable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var apps: [UserApp] = []
}

// MARK: - UserTabStore

class UserTabStore: ObservableObject {

    @Published var pages: [UserPage] = []

    private let defaultsKey = "userPages_v1"

    init() { load() }

    // MARK: CRUD

    func addPage(named name: String = "새 페이지") {
        pages.append(UserPage(name: name))
        save()
    }

    func removePage(id: UUID) {
        pages.removeAll { $0.id == id }
        save()
    }

    func renamePage(id: UUID, name: String) {
        guard let idx = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[idx].name = name
        save()
    }

    func addApp(_ app: UserApp, to pageId: UUID) {
        guard let idx = pages.firstIndex(where: { $0.id == pageId }) else { return }
        pages[idx].apps.append(app)
        save()
    }

    func removeApp(appId: UUID, from pageId: UUID) {
        guard let pIdx = pages.firstIndex(where: { $0.id == pageId }) else { return }
        pages[pIdx].apps.removeAll { $0.id == appId }
        save()
    }

    func moveApps(from source: IndexSet, to destination: Int, in pageId: UUID) {
        guard let pIdx = pages.firstIndex(where: { $0.id == pageId }) else { return }
        pages[pIdx].apps.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: 앱 선택 (NSOpenPanel)

    /// NSOpenPanel 으로 .app 번들을 선택해 pageId 페이지에 추가
    ///
    /// .accessory 앱은 기본적으로 frontmost가 아니므로 NSApp.activate 후 runModal 사용.
    func presentAppPicker(for pageId: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)

            let panel = NSOpenPanel()
            panel.title = "앱 선택"
            panel.allowedContentTypes = [.applicationBundle]
            panel.allowsMultipleSelection = false
            panel.directoryURL = URL(fileURLWithPath: "/Applications")

            guard panel.runModal() == .OK, let url = panel.url else { return }
            let appName = url.deletingPathExtension().lastPathComponent
            self.addApp(UserApp(name: appName, bundlePath: url.path), to: pageId)
        }
    }

    // MARK: 영속성

    private func save() {
        if let data = try? JSONEncoder().encode(pages) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode([UserPage].self, from: data)
        else { return }
        pages = saved
    }
}
