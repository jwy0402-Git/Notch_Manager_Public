import Foundation
import Combine

@MainActor
final class AssistantCommandHistoryStore: ObservableObject {
    @Published private(set) var items: [AssistantCommandRecord] = []

    private let storageURL: URL
    private let maximumCount = 100

    init(storageURL: URL = AssistantCommandHistoryStore.defaultStorageURL) {
        self.storageURL = storageURL
        load()
    }

    nonisolated static var defaultStorageURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NTS.Notch-Management", isDirectory: true)
            .appendingPathComponent("assistant-command-history.json")
    }

    func recordStarted(id: UUID, workflowID: String, title: String) {
        let record = AssistantCommandRecord(
            id: id, workflowID: workflowID, title: title, startedAt: Date(),
            finishedAt: nil, status: .running, failureReason: nil,
            isPinned: false, isFavorite: false
        )
        items.insert(record, at: 0)
        items = Array(items.prefix(maximumCount))
        save()
    }

    func recordFinished(id: UUID,
                        status: AssistantCommandStatus,
                        failureReason: String?) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
        items[index].failureReason = failureReason
        items[index].finishedAt = Date()
        save()
    }

    func togglePinned(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPinned.toggle()
        save()
    }

    func toggleFavorite(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isFavorite.toggle()
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([AssistantCommandRecord].self, from: data) else { return }
        items = decoded
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(items)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            NSLog("[Assistant] History save failed: %@", error.localizedDescription)
        }
    }
}
