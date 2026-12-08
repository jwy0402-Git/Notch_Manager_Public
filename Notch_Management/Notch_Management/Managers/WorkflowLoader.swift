import Foundation

struct WorkflowLoader {
    static func load(id: String, bundle: Bundle = .main) -> WorkflowDefinition? {
        guard let url = bundle.url(forResource: id, withExtension: "json") else {
            NSLog("[Automation] Workflow file not found: %@", id)
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(WorkflowDefinition.self, from: data)
        } catch {
            NSLog("[Automation] Workflow JSON parse failed (%@): %@", id, error.localizedDescription)
            return nil
        }
    }
}
