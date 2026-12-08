import Foundation

enum AssistantPipelineStage: String, CaseIterable, Codable {
    case listening = "Listening"
    case recognizing = "Recognizing"
    case thinking = "Thinking"
    case executing = "Executing"
    case completed = "Completed"
}

enum AssistantCommandStatus: String, Codable, Equatable {
    case running
    case completed
    case failed
}

struct AssistantCommandRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let workflowID: String
    let title: String
    let startedAt: Date
    var finishedAt: Date?
    var status: AssistantCommandStatus
    var failureReason: String?
    var isPinned: Bool
    var isFavorite: Bool
}

enum AssistantRuntimeEvent: Equatable {
    case listening
    case recognizing(transcript: String)
    case routing(command: String)
    case workflowStarted(id: UUID, workflowID: String, title: String)
    case workflowCompleted(id: UUID)
    case workflowFailed(id: UUID, reason: String)
    case pipelineFailed(stage: AssistantPipelineStage, reason: String)
}

enum AssistantStatusTone {
    case ready
    case active
    case waiting
    case failed
}

struct AssistantStatusItem: Identifiable {
    let id: String
    let title: String
    let value: String
    let detail: String
    let icon: String
    let tone: AssistantStatusTone
}
