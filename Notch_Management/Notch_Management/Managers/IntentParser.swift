import Foundation

// Phase 2 → Phase D: 키워드 → 워크플로우 ID 매핑.
// 매핑은 번들의 commands.json에서 로드한다 (긴 키워드 우선 — 배열 순서로 우선순위 보장).
// JSON 로드 실패 시 하드코딩 fallback으로 안전하게 동작한다.
struct IntentParser {

    // MARK: - JSON 스키마

    struct IntentTable: Decodable {
        let schemaVersion: Int
        let intents: [Entry]
        struct Entry: Decodable {
            let keyword: String
            let workflowID: String
        }
    }

    // MARK: - 매핑 소스

    /// commands.json 로드 실패 시 사용하는 fallback. JSON과 동일 순서를 유지한다.
    private static let fallbackMap: [(keyword: String, workflowID: String)] = [
        ("restore workstation",  "restore_workstation"),
        ("open research",        "open_research"),
        ("research setup",       "open_research"),
        ("market analysis",      "market_analysis"),
        ("recording mode",       "recording_mode"),
        ("launch streaming",     "launch_streaming"),
        ("focus mode",           "focus_mode"),
        ("go to sleep",          "sleep"),
        ("streaming",            "launch_streaming"),
        ("workstation",          "restore_workstation"),
        ("research",             "open_research"),
        ("recording",            "recording_mode"),
        ("focus",                "focus_mode"),
        ("cancel",               "cancel"),
        ("sleep",                "sleep"),
    ]

    /// 번들 commands.json에서 로드한 매핑 (앱 생애 1회 로드, 캐싱). 실패 시 fallbackMap.
    private static let intentMap: [(keyword: String, workflowID: String)] = load() ?? fallbackMap

    /// commands.json 파싱. 테스트에서 임의 번들 주입 가능하도록 internal.
    static func load(bundle: Bundle = .main) -> [(keyword: String, workflowID: String)]? {
        guard let url = bundle.url(forResource: "commands", withExtension: "json") else {
            NSLog("[Intent] commands.json not found — using fallback")
            return nil
        }
        do {
            let data  = try Data(contentsOf: url)
            let table = try JSONDecoder().decode(IntentTable.self, from: data)
            return table.intents.map { ($0.keyword, $0.workflowID) }
        } catch {
            NSLog("[Intent] commands.json parse failed: %@ — using fallback", error.localizedDescription)
            return nil
        }
    }

    // MARK: - Parsing

    /// 전사 텍스트에서 워크플로우 ID를 추출합니다.
    /// - Parameter text: 이미 소문자로 정규화된 커맨드 텍스트
    /// - Returns: 워크플로우 ID (매칭 없으면 nil)
    static func parse(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespaces)
        guard !normalized.isEmpty else { return nil }
        for entry in intentMap where normalized.contains(entry.keyword) {
            NSLog("[Intent] '%@' → %@", entry.keyword, entry.workflowID)
            return entry.workflowID
        }
        return nil
    }
}
