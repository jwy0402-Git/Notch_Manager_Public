import Foundation

// AudioTriggerService의 상태 머신 정의
enum AudioTriggerState: Equatable {
    case idle
    case triggered       // 박수 감지 직후 — Speech 리스닝 대기
    case listening       // SpeechRecognitionService가 활성화된 상태
    case commandReady    // wake phrase 감지 후 고정 커맨드 대기
    case error(String)

    static func == (lhs: AudioTriggerState, rhs: AudioTriggerState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.triggered, .triggered),
             (.listening, .listening), (.commandReady, .commandReady):
            return true
        case (.error(let a), .error(let b)):
            return a == b
        default:
            return false
        }
    }
}
