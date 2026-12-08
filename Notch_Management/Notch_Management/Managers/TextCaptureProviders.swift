import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@MainActor
final class SystemTextAccessibilityProvider: TextAccessibilityProviding {
    func selectedText(for target: TextCaptureTarget) -> TextAccessibilityMatch? {
        guard let focused = focusedElement(for: target.pid) else { return nil }
        if let text = stringAttribute(kAXSelectedTextAttribute, from: focused), isUsable(text) {
            return TextAccessibilityMatch(text: text, method: .accessibilitySelectedText)
        }
        guard let text = stringForSelectedRange(from: focused), isUsable(text) else { return nil }
        return TextAccessibilityMatch(text: text, method: .accessibilityRange)
    }

    private func focusedElement(for pid: pid_t) -> AXUIElement? {
        let application = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXFocusedUIElementAttribute as CFString,
            &value
        ) == .success,
        let value,
        CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private func stringAttribute(_ attribute: String, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func stringForSelectedRange(from element: AXUIElement) -> String? {
        var rangeReference: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeReference
        ) == .success,
        let rangeReference,
        CFGetTypeID(rangeReference) == AXValueGetTypeID() else { return nil }

        let rangeValue = unsafeBitCast(rangeReference, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(rangeValue) == .cfRange,
              AXValueGetValue(rangeValue, .cfRange, &range),
              range.length > 0 else { return nil }

        var textReference: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeReference,
            &textReference
        ) == .success else { return nil }
        return textReference as? String
    }

    private func isUsable(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@MainActor
final class ClipboardTextCaptureProvider: TextClipboardCapturing {
    private let pasteboard: NSPasteboard
    private let flagsProvider: () -> CGEventFlags
    private let keyStateProvider: (CGKeyCode) -> Bool
    private let copyPoster: (pid_t) -> Void

    init(
        pasteboard: NSPasteboard = .general,
        flagsProvider: @escaping () -> CGEventFlags = {
            CGEventSource.flagsState(.combinedSessionState)
        },
        keyStateProvider: @escaping (CGKeyCode) -> Bool = {
            CGEventSource.keyState(.combinedSessionState, key: $0)
        },
        copyPoster: ((pid_t) -> Void)? = nil
    ) {
        self.pasteboard = pasteboard
        self.flagsProvider = flagsProvider
        self.keyStateProvider = keyStateProvider
        self.copyPoster = copyPoster ?? { Self.postCopy(to: $0) }
    }

    func captureSelectedText(
        from target: TextCaptureTarget,
        timeout: TimeInterval,
        triggerKeyCode: CGKeyCode? = nil
    ) async throws -> String {
        let original = PasteboardSnapshot.capture(from: pasteboard)
        let sentinel = "__notch_text_capture_\(UUID().uuidString)__"
        pasteboard.clearContents()
        guard pasteboard.setString(sentinel, forType: .string) else {
            throw TextSelectionCaptureError.noSelectedText
        }
        let initialChangeCount = pasteboard.changeCount
        defer { original.restore(to: pasteboard) }

        // 단축키 트리거면 메인 키가 떨어진 뒤 발화한다. 합성 ⌘C 는 privateState 소스로 만들어
        // 아직 눌린 수식키 잔상에 오염되지 않게 한다.
        guard await waitForTriggerRelease(triggerKeyCode, timeout: 2.0) else {
            throw TextSelectionCaptureError.modifierKeysStillPressed
        }
        // 수식키 key-up 전파를 위한 짧은 안정화 지연 — 터미널/Electron 등 AX 미지원 앱에서
        // 합성 ⌘C 가 눌린 수식키 잔상에 오염되는 것을 줄인다. (AX 경로는 이 메서드 자체를 타지 않음)
        try? await Task.sleep(nanoseconds: 40_000_000)
        copyPoster(target.pid)
        do {
            return try await copiedText(
                sentinel: sentinel,
                initialChangeCount: initialChangeCount,
                timeout: timeout
            )
        } catch {
            // 포커스/타이밍으로 첫 ⌘C 가 누락된 경우 1회 재시도 후 재폴링.
            copyPoster(target.pid)
            return try await copiedText(
                sentinel: sentinel,
                initialChangeCount: initialChangeCount,
                timeout: timeout
            )
        }
    }

    private func waitForTriggerRelease(_ keyCode: CGKeyCode?, timeout: TimeInterval) async -> Bool {
        guard let keyCode else { return await waitForModifierRelease(timeout: timeout) }
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if !keyStateProvider(keyCode) { return true }
            try? await Task.sleep(nanoseconds: 8_000_000)
        } while Date() < deadline
        return false
    }

    private func waitForModifierRelease(timeout: TimeInterval) async -> Bool {
        let blocking: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if flagsProvider().intersection(blocking).isEmpty { return true }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return false
    }

    private func copiedText(
        sentinel: String,
        initialChangeCount: Int,
        timeout: TimeInterval
    ) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pasteboard.changeCount != initialChangeCount,
               let text = pasteboard.string(forType: .string),
               text != sentinel,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            try await Task.sleep(nanoseconds: 35_000_000)
        }
        throw TextSelectionCaptureError.noSelectedText
    }

    private static func postCopy(to pid: pid_t) {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
    }
}

struct PasteboardSnapshot {
    struct Item {
        let values: [(type: NSPasteboard.PasteboardType, data: Data)]
    }

    let items: [Item]

    static func capture(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let items = pasteboard.pasteboardItems?.map { item in
            Item(values: item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            })
        } ?? []
        return PasteboardSnapshot(items: items)
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { item -> NSPasteboardItem in
            let pasteboardItem = NSPasteboardItem()
            for value in item.values {
                pasteboardItem.setData(value.data, forType: value.type)
            }
            return pasteboardItem
        }
        pasteboard.writeObjects(restored)
    }
}
