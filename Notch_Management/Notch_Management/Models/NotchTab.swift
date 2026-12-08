import Foundation

// MARK: - NotchTab

enum NotchTab: String, CaseIterable {
    case screenshot  = "photo.on.rectangle"
    case textMemory  = "text.quote"
    case web         = "globe"
    case mirror      = "camera.fill"
    case tools       = "square.grid.2x2"
    case timer       = "timer"
    case fileTray    = "tray.and.arrow.down.fill"
    case systemInfo  = "cpu"
    case assistant       = "waveform.and.mic"
    case workspaceRestore = "clock.arrow.circlepath"
    case settings         = "gearshape.fill"

    var label: String {
        switch self {
        case .screenshot:      "스크린샷"
        case .textMemory:      "텍스트"
        case .web:             "웹"
        case .mirror:          "미러"
        case .tools:           "도구"
        case .timer:           "타이머"
        case .fileTray:        "파일"
        case .systemInfo:      "시스템"
        case .assistant:       "Assistant"
        case .workspaceRestore: "워크스페이스"
        case .settings:        "설정"
        }
    }
}
