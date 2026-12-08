import Combine

@MainActor
final class AssistantEventBus {
    static let shared = AssistantEventBus()

    private let subject = PassthroughSubject<AssistantRuntimeEvent, Never>()
    var publisher: AnyPublisher<AssistantRuntimeEvent, Never> {
        subject.eraseToAnyPublisher()
    }

    private init() {}

    func post(_ event: AssistantRuntimeEvent) {
        subject.send(event)
    }
}
