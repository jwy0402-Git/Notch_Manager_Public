import Foundation

// MARK: - QuickLaunchCategory
//
// 메뉴바 빠른 실행은 분류마다 별도 아이콘(NSStatusItem)으로 나뉜다.
// 한 아이콘에 성격이 다른 기능을 몰아넣지 않기 위함이다.

enum QuickLaunchCategory: String, CaseIterable, Identifiable {
    case tools
    case screenshot
    case workspace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tools:      return "도구"
        case .screenshot: return "스크린샷"
        case .workspace:  return "워크스페이스"
        }
    }

    /// 메뉴바 아이콘 (SF Symbol, template 렌더링)
    var symbolName: String {
        switch self {
        case .tools:      return "square.grid.2x2"
        case .screenshot: return "camera.viewfinder"
        case .workspace:  return "clock.arrow.circlepath"
        }
    }
}

// MARK: - QuickLaunchPin
//
// 사용자가 명시적으로 고정한 항목 하나. 두 종류만 있다:
//  - action:      기존 AppAction (단축키와 같은 핸들러를 실행)
//  - application: 도구 탭의 앱 (번들 경로로 실행)
// 앱은 도구 탭 목록과 독립적으로 실행할 수 있도록 이름을 함께 저장한다.

struct QuickLaunchPin: Codable, Equatable, Identifiable {

    enum Kind: String, Codable {
        case action
        case application
    }

    let kind: Kind
    /// action이면 `AppAction.rawValue`, application이면 앱 번들 절대 경로
    let value: String
    /// application 표시 이름 (action은 AppAction.label을 쓴다)
    let name: String?

    var id: String { "\(kind.rawValue):\(value)" }

    static func action(_ action: AppAction) -> QuickLaunchPin {
        QuickLaunchPin(kind: .action, value: action.rawValue, name: nil)
    }

    static func application(path: String, name: String) -> QuickLaunchPin {
        QuickLaunchPin(kind: .application, value: path, name: name)
    }

    var action: AppAction? {
        kind == .action ? AppAction(rawValue: value) : nil
    }

    /// 알 수 없는 AppAction(이후 버전에서 제거된 액션 등)은 nil — 메뉴에 올리지 않는다.
    var category: QuickLaunchCategory? {
        switch kind {
        case .application: return .tools
        case .action:      return action.flatMap { QuickLaunchCatalog.category(for: $0) }
        }
    }

    var title: String {
        if let action { return action.label }
        if let name, !name.isEmpty { return name }
        return URL(fileURLWithPath: value).deletingPathExtension().lastPathComponent
    }
}

// MARK: - QuickLaunchCatalog
//
// 메뉴바에 고정할 수 있는 기능의 단일 목록. 감사(2026-09-28)에서 IMPLEMENT로 판정한 것만 둔다.
// 새 액션을 추가하려면 여기와 category(for:)만 바꾸면 된다.

enum QuickLaunchCatalog {

    static let pinnableActions: [AppAction] = [
        .captureScreenshot,
        .captureActiveWindowScreenshot,
        .saveWorkspace,
        .restoreLatestWorkspace,
    ]

    static func category(for action: AppAction) -> QuickLaunchCategory? {
        switch action {
        case .captureScreenshot, .captureActiveWindowScreenshot: return .screenshot
        case .saveWorkspace, .restoreLatestWorkspace:           return .workspace
        default:                                                return nil
        }
    }

    static func actions(in category: QuickLaunchCategory) -> [AppAction] {
        pinnableActions.filter { self.category(for: $0) == category }
    }

    static func symbolName(for action: AppAction) -> String {
        switch action {
        case .captureScreenshot:             return "viewfinder"
        case .captureActiveWindowScreenshot: return "macwindow"
        case .saveWorkspace:                 return "square.and.arrow.down"
        case .restoreLatestWorkspace:        return "clock.arrow.circlepath"
        default:                             return "bolt"
        }
    }
}

// MARK: - BuiltinTool
//
// 도구 탭의 "기본 앱". 메뉴바 고정이 안정적인 식별자를 필요로 하므로
// 뷰 안의 목록에서 공유 카탈로그로 옮기고 번들 경로를 식별자로 쓴다.

struct BuiltinTool: Identifiable {
    let name: String
    let icon: String
    let path: String

    var id: String { path }

    static let catalog: [BuiltinTool] = [
        BuiltinTool(name: "계산기",   icon: "plus.slash.minus", path: "/System/Applications/Calculator.app"),
        BuiltinTool(name: "메모",     icon: "note.text",         path: "/System/Applications/Notes.app"),
        BuiltinTool(name: "미리보기", icon: "doc.richtext",      path: "/System/Applications/Preview.app"),
        BuiltinTool(name: "캘린더",   icon: "calendar",          path: "/System/Applications/Calendar.app"),
        BuiltinTool(name: "지도",     icon: "map",               path: "/System/Applications/Maps.app"),
        BuiltinTool(name: "날씨",     icon: "cloud.sun",         path: "/System/Applications/Weather.app"),
    ]
}
