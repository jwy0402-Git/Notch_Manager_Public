import Foundation
import Combine

// MARK: - DustEventBus
// 앱 전역 DusT 이벤트 채널. post()는 반드시 메인 스레드에서 호출.

final class DustEventBus: ObservableObject {

    static let shared = DustEventBus()

    @Published private(set) var currentEvent: DustEvent? = nil

    private var clearWork: DispatchWorkItem?

    private init() {}

    func post(_ event: DustEvent, duration: TimeInterval = 2.5) {
        clearWork?.cancel()
        currentEvent = event
        let work = DispatchWorkItem { [weak self] in self?.currentEvent = nil }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
