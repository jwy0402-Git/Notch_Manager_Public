import Foundation
import Combine

final class TabVisibilityStore: ObservableObject {
    @Published var hiddenTabs: Set<String> = []
    private let key = "hiddenTabs_v1"

    init() { load() }

    func isVisible(_ tab: NotchTab) -> Bool {
        !hiddenTabs.contains(tab.rawValue)
    }

    func setVisible(_ tab: NotchTab, visible: Bool) {
        if visible { hiddenTabs.remove(tab.rawValue) }
        else       { hiddenTabs.insert(tab.rawValue) }
        save()
    }

    private func save() {
        UserDefaults.standard.set(Array(hiddenTabs), forKey: key)
    }

    private func load() {
        hiddenTabs = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }
}
