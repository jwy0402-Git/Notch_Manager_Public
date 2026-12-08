import AppKit
import CoreGraphics
import Foundation

enum TextMemoryPasteError: LocalizedError, Equatable {
    case accessibilityPermissionRequired
    case targetApplicationUnavailable
    case modifierKeysStillPressed
    case pasteboardWriteFailed
    case keyboardEventCreationFailed

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionRequired:
            return "텍스트를 붙여넣으려면 손쉬운 사용 권한이 필요합니다."
        case .targetApplicationUnavailable:
            return "텍스트를 붙여넣을 앱을 찾지 못했습니다."
        case .modifierKeysStillPressed:
            return "단축키에서 손을 뗀 뒤 다시 시도해 주세요."
        case .pasteboardWriteFailed:
            return "스크랩을 클립보드에 기록하지 못했습니다."
        case .keyboardEventCreationFailed:
            return "붙여넣기 키 입력을 만들지 못했습니다."
        }
    }
}

@MainActor
final class TextMemoryPasteService {
    private let permissionCheck: () -> Bool
    private let targetProvider: () -> TextCaptureTarget?
    private let flagsProvider: () -> CGEventFlags
    private let keyStateProvider: (CGKeyCode) -> Bool
    private let pasteboard: NSPasteboard
    private let pastePoster: (pid_t) -> Bool

    init(
        permissionCheck: @escaping () -> Bool = { AXIsProcessTrusted() },
        targetProvider: (() -> TextCaptureTarget?)? = nil,
        flagsProvider: @escaping () -> CGEventFlags = {
            CGEventSource.flagsState(.combinedSessionState)
        },
        keyStateProvider: @escaping (CGKeyCode) -> Bool = {
            CGEventSource.keyState(.combinedSessionState, key: $0)
        },
        pasteboard: NSPasteboard = .general,
        pastePoster: ((pid_t) -> Bool)? = nil
    ) {
        self.permissionCheck = permissionCheck
        self.targetProvider = targetProvider ?? { Self.frontmostTarget() }
        self.flagsProvider = flagsProvider
        self.keyStateProvider = keyStateProvider
        self.pasteboard = pasteboard
        self.pastePoster = pastePoster ?? { Self.postPaste(to: $0) }
    }

    /// - Parameter triggerKeyCode: 단축키로 트리거된 경우 그 단축키의 메인 키(non-modifier) 코드.
    ///   지정되면 그 키가 떨어지는 순간(= 사용자가 마지막 키를 떼는 순간) 붙여넣기를 발화한다.
    ///   nil(UI 버튼 등)이면 수식키 전체 해제를 기다린다.
    func pasteLatestScraped(
        from store: TextMemoryStore,
        modifierTimeout: TimeInterval = 2.0,
        triggerKeyCode: CGKeyCode? = nil
    ) async throws -> Bool {
        guard let item = store.latestScrapedItem else { return false }
        try await paste(item, from: store, modifierTimeout: modifierTimeout, triggerKeyCode: triggerKeyCode)
        return true
    }

    /// 지정 슬롯(1~TextMemoryStore.maxFavoriteSlots)에 배정된 즐겨찾기 항목을 현재 앱에
    /// 붙여넣음. 해당 슬롯이 비어 있으면 false.
    func pasteFavorite(
        slot: Int,
        from store: TextMemoryStore,
        modifierTimeout: TimeInterval = 2.0,
        triggerKeyCode: CGKeyCode? = nil
    ) async throws -> Bool {
        guard let item = store.favoriteItem(forSlot: slot) else { return false }
        try await paste(item, from: store, modifierTimeout: modifierTimeout, triggerKeyCode: triggerKeyCode)
        return true
    }

    func paste(
        _ item: TextMemoryItem,
        from store: TextMemoryStore,
        modifierTimeout: TimeInterval = 2.0,
        triggerKeyCode: CGKeyCode? = nil
    ) async throws {
        try await pasteText(item.text, modifierTimeout: modifierTimeout, triggerKeyCode: triggerKeyCode)
        store.markUsed(id: item.id)
    }

    private func pasteText(
        _ text: String,
        modifierTimeout: TimeInterval,
        triggerKeyCode: CGKeyCode?
    ) async throws {
        guard permissionCheck() else {
            throw TextMemoryPasteError.accessibilityPermissionRequired
        }
        guard let target = targetProvider() else {
            throw TextMemoryPasteError.targetApplicationUnavailable
        }
        // 발화 게이트: 단축키 트리거면 메인 키가 떨어지는 순간(사용자가 마지막 키를 떼는 순간)에 발화.
        // 합성 ⌘V 는 .privateState 소스로 만들어 눌린 수식키 잔상에 오염되지 않으므로,
        // 수식키가 잠깐 더 눌려 있어도 안전하다. UI 버튼 등 트리거 키가 없으면 수식키 전체 해제를 대기.
        let released: Bool
        if let triggerKeyCode {
            released = await waitForKeyRelease(keyCode: triggerKeyCode, timeout: modifierTimeout)
        } else {
            released = await waitForModifierRelease(timeout: modifierTimeout)
        }
        guard released else {
            throw TextMemoryPasteError.modifierKeysStillPressed
        }
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            throw TextMemoryPasteError.pasteboardWriteFailed
        }
        guard pastePoster(target.pid) else {
            throw TextMemoryPasteError.keyboardEventCreationFailed
        }
    }

    /// 트리거 단축키의 메인 키가 떨어질 때까지 폴링. 타임아웃 시 false.
    /// sleep이 늦게 깨어나 deadline을 넘겨도 마지막 상태를 한 번 더 확인해야
    /// "이미 키를 뗐는데 타임아웃" 오탐이 생기지 않는다.
    private func waitForKeyRelease(keyCode: CGKeyCode, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if !keyStateProvider(keyCode) { return true }
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
    }

    private func waitForModifierRelease(timeout: TimeInterval) async -> Bool {
        let blocking: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if flagsProvider().intersection(blocking).isEmpty { return true }
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    private static func frontmostTarget() -> TextCaptureTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return TextCaptureTarget(
            pid: app.processIdentifier,
            appName: app.localizedName ?? app.bundleIdentifier ?? "알 수 없는 앱",
            bundleID: app.bundleIdentifier
        )
    }

    private static func postPaste(to pid: pid_t) -> Bool {
        // .privateState 소스는 현재 HID 수식키 상태를 상속하지 않는다. flags 를 .maskCommand 로만
        // 명시하면, 사용자가 option/shift 를 아직 쥐고 있어도 대상 앱엔 깨끗한 ⌘V 가 전달된다(오염 방지).
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
