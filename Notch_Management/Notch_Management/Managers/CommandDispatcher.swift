import Foundation

// Phase 3: 고정 커맨드 정의 — Phase 4에서 AutomationEngine으로 확장 예정
enum FixedCommand: Equatable {
    case focusMode
    case recordingMode
    case cancel
    case sleep

    var displayName: String {
        switch self {
        case .focusMode:     return "Focus Mode"
        case .recordingMode: return "Recording Mode"
        case .cancel:        return "Cancel"
        case .sleep:         return "Sleep"
        }
    }

    var workflowID: String {
        switch self {
        case .focusMode:     return "focus_mode"
        case .recordingMode: return "recording_mode"
        case .cancel:        return "cancel"
        case .sleep:         return "sleep"
        }
    }
}

// 커맨드 라우팅 결과 — 호출자(SpeechRecognitionService)가 side effect 처리
enum DispatchResult {
    case executed(FixedCommand)   // UI 표시 후 idle 복귀
    case cancel                   // 즉시 idle 복귀
    case sleep(TimeInterval)      // 지정 시간 동안 트리거 억제 후 idle 복귀
    case unknown(String)          // 매칭 없음 — 계속 대기
}

// 순수 라우팅 레이어 — 상태/의존성 없음
struct CommandDispatcher {

    static let sleepDuration: TimeInterval = 30

    static func dispatch(_ workflowID: String) -> DispatchResult {
        switch workflowID {
        case "focus_mode":
            NSLog("[Cmd] Matched → focus_mode")
            return .executed(.focusMode)
        case "recording_mode":
            NSLog("[Cmd] Matched → recording_mode")
            return .executed(.recordingMode)
        case "cancel":
            NSLog("[Cmd] Matched → cancel — returning to idle")
            return .cancel
        case "sleep":
            NSLog("[Cmd] Matched → sleep — suppressing for %.0fs", sleepDuration)
            return .sleep(sleepDuration)
        default:
            NSLog("[Cmd] Unknown command: '%@'", workflowID)
            return .unknown(workflowID)
        }
    }
}
