import AppKit
import Combine
import Foundation

// MARK: - TextMemorySource

enum TextMemorySource: String, Codable, CaseIterable, Identifiable {
    case scraped
    case manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .scraped: return "스크랩"
        case .manual:  return "수동"
        }
    }

    var icon: String {
        switch self {
        case .scraped: return "doc.on.clipboard"
        case .manual:  return "square.and.pencil"
        }
    }
}

// MARK: - TextCaptureMethod
//
// 스크랩 텍스트를 어떤 방식으로 가져왔는지 기록한다.
// accessibility: 외부 앱의 Accessibility(AX) selectedText 직접 조회 (합성 키 입력 없음)
// clipboard:     AX 실패 시 Cmd+C 합성 후 클립보드에서 읽기 (백업/복원 동반)

enum TextCaptureMethod: String, Codable, CaseIterable, Identifiable {
    // 기존 JSON raw value를 유지해 저장 데이터와 호환한다.
    case accessibilitySelectedText = "accessibility"
    case accessibilityRange = "accessibilityRange"
    case clipboardFallback = "clipboard"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .accessibilitySelectedText: return "AX 선택 텍스트"
        case .accessibilityRange:        return "AX 선택 범위"
        case .clipboardFallback:         return "호환 캡처"
        }
    }
}

// MARK: - TextMemoryFilter

enum TextMemoryFilter: String, CaseIterable, Hashable {
    case all
    case scraped
    case manual
    case favorites

    var label: String {
        switch self {
        case .all:       return "전체"
        case .scraped:   return "스크랩"
        case .manual:    return "수동"
        case .favorites: return "즐겨찾기"
        }
    }
}

// MARK: - TextMemoryItem

struct TextMemoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    var text: String
    var title: String?
    var tags: [String]
    var source: TextMemorySource
    var isFavorite: Bool
    /// 즐겨찾기 번호 핫키 슬롯(1~TextMemoryStore.maxFavoriteSlots). 사용자가 명시적으로 지정한
    /// 고정값 — 다른 즐겨찾기가 추가/삭제돼도 자동으로 바뀌지 않는다. 즐겨찾기가 아니면 항상 nil.
    var favoriteSlot: Int?
    var createdAt: Date
    var updatedAt: Date
    var lastUsedAt: Date?
    // 스크랩 메타데이터 (수동 항목은 nil). 구버전 JSON 호환 위해 Optional + 디코딩 기본값 nil.
    var sourceApp: String?
    var sourceBundleID: String?
    var captureMethod: TextCaptureMethod?
    var capturedAt: Date?

    init(
        id: UUID = UUID(),
        text: String,
        source: TextMemorySource,
        isFavorite: Bool = false,
        favoriteSlot: Int? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        sourceApp: String? = nil,
        sourceBundleID: String? = nil,
        captureMethod: TextCaptureMethod? = nil,
        capturedAt: Date? = nil,
        title: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.text = text
        self.title = title
        self.tags = tags
        self.source = source
        self.isFavorite = isFavorite
        self.favoriteSlot = favoriteSlot
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.captureMethod = captureMethod
        self.capturedAt = capturedAt
    }

    var preview: String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, title, tags, source, isFavorite, favoriteSlot, createdAt, updatedAt, lastUsedAt
        case sourceApp, sourceBundleID, captureMethod, capturedAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        text = try values.decode(String.self, forKey: .text)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        tags = try values.decodeIfPresent([String].self, forKey: .tags) ?? []
        source = try values.decode(TextMemorySource.self, forKey: .source)
        isFavorite = try values.decode(Bool.self, forKey: .isFavorite)
        // 구버전 JSON에는 이 키가 없음 — 슬롯 없음(nil)으로 디코딩되며, 사용자가 텍스트 메모리
        // 탭에서 직접 슬롯을 지정하기 전까지는 해당 항목에 번호 핫키가 연결되지 않는다.
        favoriteSlot = try values.decodeIfPresent(Int.self, forKey: .favoriteSlot)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        lastUsedAt = try values.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        sourceApp = try values.decodeIfPresent(String.self, forKey: .sourceApp)
        sourceBundleID = try values.decodeIfPresent(String.self, forKey: .sourceBundleID)
        captureMethod = try values.decodeIfPresent(TextCaptureMethod.self, forKey: .captureMethod)
        capturedAt = try values.decodeIfPresent(Date.self, forKey: .capturedAt)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(text, forKey: .text)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encode(tags, forKey: .tags)
        try values.encode(source, forKey: .source)
        try values.encode(isFavorite, forKey: .isFavorite)
        try values.encodeIfPresent(favoriteSlot, forKey: .favoriteSlot)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(updatedAt, forKey: .updatedAt)
        try values.encodeIfPresent(lastUsedAt, forKey: .lastUsedAt)
        try values.encodeIfPresent(sourceApp, forKey: .sourceApp)
        try values.encodeIfPresent(sourceBundleID, forKey: .sourceBundleID)
        try values.encodeIfPresent(captureMethod, forKey: .captureMethod)
        try values.encodeIfPresent(capturedAt, forKey: .capturedAt)
    }
}

// MARK: - TextMemoryStore

@MainActor
final class TextMemoryStore: ObservableObject {

    @Published private(set) var items: [TextMemoryItem] = []
    @Published var highlightedItemID: UUID? = nil
    @Published var lastError: String? = nil
    @Published var statusMessage: String? = nil          // 짧은 성공 피드백
    @Published var needsAccessibilityPermission = false  // 권한 안내 배너 트리거

    private let storageURL: URL
    private let fm = FileManager.default

    init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let folder = SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/TextMemory")
            self.storageURL = folder.appendingPathComponent("text_memory.json")
        }
        load()
    }

    @discardableResult
    func addText(
        _ rawText: String,
        source: TextMemorySource,
        sourceApp: String? = nil,
        sourceBundleID: String? = nil,
        captureMethod: TextCaptureMethod? = nil,
        capturedAt: Date? = nil,
        title: String? = nil,
        tags: [String] = []
    ) -> TextMemoryItem? {
        guard let text = normalizedText(rawText) else {
            lastError = "저장할 텍스트가 없습니다."
            return nil
        }

        let now = Date()
        let item = TextMemoryItem(
            text: text,
            source: source,
            createdAt: now,
            updatedAt: now,
            sourceApp: sourceApp,
            sourceBundleID: sourceBundleID,
            captureMethod: captureMethod,
            capturedAt: capturedAt,
            title: normalizedTitle(title),
            tags: normalizedTags(tags)
        )
        items.insert(item, at: 0)
        highlightedItemID = item.id
        save()
        return item
    }

    func updateItem(id: UUID, text rawText: String, title: String?, tags: [String]) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard let text = normalizedText(rawText) else {
            lastError = "비어 있는 텍스트로 저장할 수 없습니다."
            return
        }

        items[index].text = text
        items[index].title = normalizedTitle(title)
        items[index].tags = normalizedTags(tags)
        items[index].updatedAt = Date()
        save()
    }

    func deleteItem(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// 즐겨찾기 슬롯(번호 핫키) 최대 개수. HotkeyManager의 슬롯 액션 정의와 항상 일치한다.
    static let maxFavoriteSlots = AppAction.favoriteTextMemorySlotActions.count

    func toggleFavorite(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isFavorite.toggle()
        // 즐겨찾기 해제 시 슬롯도 함께 해제 — 즐겨찾기 목록에서 빠진 항목에 번호 핫키가
        // 계속 연결되어 있으면 혼란스럽다. 재지정은 사용자가 다시 명시적으로 해야 한다.
        if !items[index].isFavorite {
            items[index].favoriteSlot = nil
        }
        items[index].updatedAt = Date()
        save()
    }

    /// 즐겨찾기 항목에 번호 핫키 슬롯(1~maxFavoriteSlots)을 지정합니다. 슬롯은 사용자가 이
    /// 메서드를 호출할 때만 바뀌며, 다른 즐겨찾기가 추가/삭제돼도 절대 자동으로 밀리지 않습니다.
    /// slot이 nil이면 지정을 해제합니다. 이미 다른 항목이 그 슬롯을 쓰고 있었다면 그 항목에서는
    /// 자동으로 해제됩니다(슬롯당 항목은 항상 하나).
    func assignFavoriteSlot(id: UUID, slot: Int?) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isFavorite else { return }
        if let slot {
            guard (1...Self.maxFavoriteSlots).contains(slot) else { return }
            for i in items.indices where i != index && items[i].favoriteSlot == slot {
                items[i].favoriteSlot = nil
            }
        }
        items[index].favoriteSlot = slot
        items[index].updatedAt = Date()
        save()
    }

    func clearHighlight(id: UUID) {
        if highlightedItemID == id {
            highlightedItemID = nil
        }
    }

    func copyToClipboard(_ item: TextMemoryItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.text, forType: .string)
        markUsed(id: item.id)
    }

    @discardableResult
    func copyLatestToClipboard() -> Bool {
        guard let item = items.max(by: { $0.createdAt < $1.createdAt }) else {
            lastError = "복사할 텍스트 메모리가 없습니다."
            return false
        }
        copyToClipboard(item)
        return true
    }

    var latestScrapedItem: TextMemoryItem? {
        items
            .filter { $0.source == .scraped }
            .max { $0.createdAt < $1.createdAt }
    }

    /// 즐겨찾기 항목을 즐겨찾기 탭과 동일한 순서(즐겨찾기 우선·최신순)로 반환.
    /// 목록 표시 전용 순서이며, 번호 핫키 매핑과는 무관하다(핫키는 favoriteSlot으로 고정 지정).
    var favoriteItems: [TextMemoryItem] {
        sortedItems().filter { $0.isFavorite }
    }

    /// 지정 슬롯(1~maxFavoriteSlots)에 배정된 즐겨찾기 항목(없으면 nil) — 번호 핫키 붙여넣기에 사용.
    /// 슬롯은 사용자가 assignFavoriteSlot으로 지정한 고정값이며 다른 즐겨찾기 추가/삭제에
    /// 영향받지 않는다.
    func favoriteItem(forSlot slot: Int) -> TextMemoryItem? {
        items.first { $0.isFavorite && $0.favoriteSlot == slot }
    }

    func displayedItems(filter: TextMemoryFilter, query: String) -> [TextMemoryItem] {
        let terms = queryTerms(query)
        return sortedItems().filter { item in
            switch filter {
            case .all:
                break
            case .scraped:
                guard item.source == .scraped else { return false }
            case .manual:
                guard item.source == .manual else { return false }
            case .favorites:
                guard item.isFavorite else { return false }
            }

            guard !terms.isEmpty else { return true }
            let searchableText = [item.title, item.text, item.sourceApp]
                .compactMap { $0 }
                .joined(separator: " ") + " " + item.tags.map { "#\($0) \($0)" }.joined(separator: " ")
            return terms.allSatisfy { searchableText.localizedCaseInsensitiveContains($0) }
        }
    }

    func itemCount(for filter: TextMemoryFilter) -> Int {
        switch filter {
        case .all:       return items.count
        case .scraped:   return items.filter { $0.source == .scraped }.count
        case .manual:    return items.filter { $0.source == .manual }.count
        case .favorites: return items.filter(\.isFavorite).count
        }
    }

    func markUsed(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].lastUsedAt = Date()
        save()
    }

    private func sortedItems() -> [TextMemoryItem] {
        items.sorted {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite && !$1.isFavorite }
            return $0.createdAt > $1.createdAt
        }
    }

    private func load() {
        guard fm.fileExists(atPath: storageURL.path) else {
            items = []
            return
        }

        do {
            let data = try Data(contentsOf: storageURL)
            items = try JSONDecoder().decode([TextMemoryItem].self, from: data)
        } catch {
            items = []
            lastError = "텍스트 메모리를 불러오지 못했습니다."
            NSLog("[TextMemory] load failed: %@", error.localizedDescription)
        }
    }

    private func save() {
        do {
            try fm.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(items)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            lastError = "텍스트 메모리를 저장하지 못했습니다."
            NSLog("[TextMemory] save failed: %@", error.localizedDescription)
        }
    }

    private func normalizedText(_ rawText: String) -> String? {
        let text = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private func normalizedTitle(_ rawTitle: String?) -> String? {
        guard let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    private func normalizedTags(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        for rawTag in rawTags {
            let tag = rawTag.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "#")))
            guard !tag.isEmpty, !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { continue }
            result.append(tag)
        }
        return result
    }

    private func queryTerms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}
