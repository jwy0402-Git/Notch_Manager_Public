import ApplicationServices
import CoreGraphics
import Foundation

// AX 속성 읽기는 AXAttributeReading 뒤로 분리했다(`AXAttributeBoundaries.swift`).
// 여기 남은 것은 판단이다 — 초점 창과 대화상자 중 무엇을 고르는가, 크기가 0인
// 창을 걸러내는가, 부모를 몇 단계까지 거슬러 오르는가.

struct AccessibilityWindowContext {
    let focused: AXWindowSnapshot?
    let main: AXWindowSnapshot?
    let windows: [AXWindowSnapshot]
    let isTrusted: Bool
}

enum AccessibilityWindowResolver {

    /// 대화상자 조상을 찾아 거슬러 오르는 최대 단계. 순환 참조가 있어도 멈추게 하는 상한이다.
    static let maxAncestorDepth = 20

    static func context(
        for pid: pid_t,
        reader: AXAttributeReading = SystemAXAttributeReader()
    ) -> AccessibilityWindowContext {
        guard reader.isTrusted() else {
            return AccessibilityWindowContext(focused: nil, main: nil, windows: [], isTrusted: false)
        }

        let application = reader.application(pid: pid)
        let focusedElement = reader.element(kAXFocusedUIElementAttribute, of: application)
        // 앱이 초점 창을 직접 알려주지 않으면, 초점 요소가 속한 창을 되짚는다.
        let applicationFocusedWindow = reader.element(kAXFocusedWindowAttribute, of: application)
            ?? focusedElement.flatMap { reader.element(kAXWindowAttribute, of: $0) }
        let applicationFocused = applicationFocusedWindow.flatMap { snapshot(of: $0, reader: reader) }
        let focusedDialog = focusedElement.flatMap { dialogAncestorSnapshot(from: $0, reader: reader) }

        return AccessibilityWindowContext(
            focused: preferredFocusedWindow(
                applicationFocused: applicationFocused,
                focusedDialogAncestor: focusedDialog
            ),
            main: reader.element(kAXMainWindowAttribute, of: application)
                .flatMap { snapshot(of: $0, reader: reader) },
            windows: windowSnapshots(from: application, reader: reader),
            isTrusted: true
        )
    }

    /// 대화상자가 떠 있으면 그것이 사용자가 보고 있는 창이다.
    /// 앱이 보고하는 초점 창은 그 뒤에 가려진 본 창일 수 있다.
    static func preferredFocusedWindow(
        applicationFocused: AXWindowSnapshot?,
        focusedDialogAncestor: AXWindowSnapshot?
    ) -> AXWindowSnapshot? {
        focusedDialogAncestor ?? applicationFocused
    }

    private static func dialogAncestorSnapshot(
        from element: AXUIElement, reader: AXAttributeReading
    ) -> AXWindowSnapshot? {
        var current: AXUIElement? = element
        for _ in 0..<maxAncestorDepth {
            guard let candidate = current else { break }
            if let value = snapshot(of: candidate, reader: reader), value.isDialogLike { return value }
            current = reader.element(kAXParentAttribute, of: candidate)
        }
        return nil
    }

    private static func windowSnapshots(
        from application: AXUIElement, reader: AXAttributeReading
    ) -> [AXWindowSnapshot] {
        guard let elements = reader.elements(kAXWindowsAttribute, of: application) else { return [] }
        return elements.compactMap { snapshot(of: $0, reader: reader) }
    }

    /// 위치·크기를 읽지 못하거나 크기가 0이면 스냅샷을 만들지 않는다.
    /// 최소화·숨김 창이 여기서 걸러진다 — 보이지 않는 창을 저장하거나 캡처하면
    /// 사용자가 본 적 없는 창이 결과에 섞인다.
    private static func snapshot(
        of element: AXUIElement, reader: AXAttributeReading
    ) -> AXWindowSnapshot? {
        guard let position = reader.point(kAXPositionAttribute, of: element),
              let size = reader.size(kAXSizeAttribute, of: element),
              size.width > 0, size.height > 0
        else { return nil }

        return AXWindowSnapshot(
            frame: CGRect(origin: position, size: size),
            title: reader.string(kAXTitleAttribute, of: element),
            role: reader.string(kAXRoleAttribute, of: element),
            subrole: reader.string(kAXSubroleAttribute, of: element),
            isModal: reader.bool(kAXModalAttribute, of: element)
        )
    }
}
