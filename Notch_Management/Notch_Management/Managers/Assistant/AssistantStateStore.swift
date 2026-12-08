import Combine
import Foundation
import Speech

@MainActor
final class AssistantStateStore: ObservableObject {
    @Published private(set) var currentStage: AssistantPipelineStage?
    @Published private(set) var failedStage: AssistantPipelineStage?
    @Published private(set) var failureReason: String?
    @Published private(set) var transcript = ""
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var audioState: AudioTriggerState = .idle
    @Published private(set) var micPermissionStatus = -1
    @Published private(set) var engineRunning = false
    @Published private(set) var speechListening = false
    @Published private(set) var commandMode = false

    let history: AssistantCommandHistoryStore

    private let speechService: SpeechRecognitionService
    private var cancellables = Set<AnyCancellable>()

    init(audioTrigger: AudioTriggerService,
         speechService: SpeechRecognitionService,
         history: AssistantCommandHistoryStore? = nil) {
        self.speechService = speechService
        self.history = history ?? AssistantCommandHistoryStore()
        bind(audioTrigger: audioTrigger, speechService: speechService)
        AssistantEventBus.shared.publisher
            .sink { [weak self] in self?.handle($0) }
            .store(in: &cancellables)
    }

    var statusItems: [AssistantStatusItem] {
        [wakeWordItem, speechItem, routerItem, modelItem,
         automationItem, conversationItem, contextItem, executionItem]
    }

    private func bind(audioTrigger: AudioTriggerService,
                      speechService: SpeechRecognitionService) {
        audioTrigger.$state.sink { [weak self] in self?.updateAudioState($0) }.store(in: &cancellables)
        audioTrigger.$currentRMS.assign(to: &$audioLevel)
        audioTrigger.$micPermStatus.assign(to: &$micPermissionStatus)
        audioTrigger.$engineRunning.assign(to: &$engineRunning)
        speechService.$isListening.assign(to: &$speechListening)
        speechService.$isCommandMode.assign(to: &$commandMode)
        speechService.$transcript.assign(to: &$transcript)
    }

    private func updateAudioState(_ state: AudioTriggerState) {
        audioState = state
        switch state {
        case .triggered, .listening: setStage(.listening)
        case .commandReady: setStage(.recognizing)
        case .error(let reason): fail(stage: currentStage ?? .listening, reason: reason)
        case .idle: break
        }
    }

    private func handle(_ event: AssistantRuntimeEvent) {
        switch event {
        case .listening: setStage(.listening)
        case .recognizing(let value): transcript = value; setStage(.recognizing)
        case .routing: setStage(.thinking)
        case .workflowStarted(let id, let workflowID, let title):
            history.recordStarted(id: id, workflowID: workflowID, title: title)
            setStage(.executing)
        case .workflowCompleted(let id):
            history.recordFinished(id: id, status: .completed, failureReason: nil)
            setStage(.completed)
        case .workflowFailed(let id, let reason):
            history.recordFinished(id: id, status: .failed, failureReason: reason)
            fail(stage: .executing, reason: reason)
        case .pipelineFailed(let stage, let reason): fail(stage: stage, reason: reason)
        }
    }

    private func setStage(_ stage: AssistantPipelineStage) {
        currentStage = stage
        failedStage = nil
        failureReason = nil
    }

    private func fail(stage: AssistantPipelineStage, reason: String) {
        currentStage = stage
        failedStage = stage
        failureReason = reason
    }

    private var wakeWordItem: AssistantStatusItem {
        status(id: "wake", title: "Wake Word", value: engineRunning ? "Ready" : "Unavailable",
               detail: "Double clap · Dust Wake Up", icon: "ear", ready: engineRunning)
    }

    private var speechItem: AssistantStatusItem {
        let authorized = SFSpeechRecognizer.authorizationStatus() == .authorized
        return status(id: "speech", title: "Speech Recognition",
                      value: speechListening ? "Listening" : (authorized ? "Ready" : "Permission needed"),
                      detail: speechService.recognitionDescription, icon: "waveform", ready: authorized,
                      active: speechListening)
    }

    private var routerItem: AssistantStatusItem {
        status(id: "router", title: "Command Router", value: "Rule-based",
               detail: "IntentParser · Workflow ID", icon: "arrow.triangle.branch", ready: true)
    }

    private var modelItem: AssistantStatusItem {
        status(id: "model", title: "Current Model", value: speechService.modelDescription,
               detail: "Cortex LLM not connected", icon: "cpu", ready: speechService.isRecognizerAvailable)
    }

    private var automationItem: AssistantStatusItem {
        status(id: "automation", title: "Automation", value: currentStage == .executing ? "Running" : "Ready",
               detail: "Workflow execution layer", icon: "gearshape.2", ready: true,
               active: currentStage == .executing)
    }

    private var conversationItem: AssistantStatusItem {
        status(id: "conversation", title: "Conversation",
               value: transcript.isEmpty ? "Idle" : "Active",
               detail: transcript.isEmpty ? "No active transcript" : transcript,
               icon: "quote.bubble", ready: true, active: !transcript.isEmpty)
    }

    private var contextItem: AssistantStatusItem {
        status(id: "context", title: "Context", value: "Local",
               detail: "Cortex context disconnected", icon: "square.stack.3d.up", ready: true)
    }

    private var executionItem: AssistantStatusItem {
        let value = failedStage != nil ? "Failed" : (currentStage?.rawValue ?? "Idle")
        return status(id: "execution", title: "Execution Status", value: value,
                      detail: failureReason ?? "Awaiting command", icon: "bolt", ready: failedStage == nil,
                      active: currentStage == .executing)
    }

    private func status(id: String, title: String, value: String, detail: String,
                        icon: String, ready: Bool, active: Bool = false) -> AssistantStatusItem {
        let tone: AssistantStatusTone = !ready ? .failed : (active ? .active : .ready)
        return AssistantStatusItem(id: id, title: title, value: value,
                                   detail: detail, icon: icon, tone: tone)
    }
}
