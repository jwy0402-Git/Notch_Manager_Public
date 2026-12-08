import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - 경계 프로토콜
//
// AccessibilityWindowResolver는 어떤 앱의 어느 창이 지금 초점을 갖고 있는지 읽는다.
// 감사(2026-07-30) 기준 커버리지 3.67%였다. 파일의 대부분이 AX 속성 읽기 헬퍼였고,
// 그 사이에 끼어 있는 판단 — 초점 창과 대화상자 중 무엇을 고르는가, 크기가 0인
// 창을 걸러내는가, 부모를 몇 단계까지 거슬러 오르는가 — 이 검증되지 않았다.
//
// 그 판단이 틀리면 스크린샷이 엉뚱한 창을 잡고, 스냅샷이 보이지 않는 창을 저장한다.
//
// AX 속성 읽기를 프로토콜로 분리하면 판단만 결정론적으로 돌릴 수 있다.
// AXUIElement 자체는 추상화하지 않는다 — 가짜 pid로 만든 element가 서로 구별되므로
// 페이크가 그것을 키로 쓸 수 있다(`WindowBoundaries.swift`와 같은 이유).

protocol AXAttributeReading {

    func isTrusted() -> Bool

    /// pid에 해당하는 애플리케이션 요소. 실행 중이 아니어도 요소는 만들어지며,
    /// 이후 속성 읽기가 전부 실패하는 형태로 드러난다.
    func application(pid: pid_t) -> AXUIElement

    func element(_ attribute: String, of element: AXUIElement) -> AXUIElement?
    func elements(_ attribute: String, of element: AXUIElement) -> [AXUIElement]?
    func string(_ attribute: String, of element: AXUIElement) -> String?
    func bool(_ attribute: String, of element: AXUIElement) -> Bool
    func point(_ attribute: String, of element: AXUIElement) -> CGPoint?
    func size(_ attribute: String, of element: AXUIElement) -> CGSize?
}

// MARK: - 실제 구현

/// ApplicationServices를 직접 부르는 구현. 기존 헬퍼를 그대로 옮겼다.
struct SystemAXAttributeReader: AXAttributeReading {

    func isTrusted() -> Bool { AXIsProcessTrusted() }

    func application(pid: pid_t) -> AXUIElement { AXUIElementCreateApplication(pid) }

    func element(_ attribute: String, of element: AXUIElement) -> AXUIElement? {
        guard let value = copy(attribute, from: element),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    func elements(_ attribute: String, of element: AXUIElement) -> [AXUIElement]? {
        guard let value = copy(attribute, from: element) else { return nil }
        return value as? [AXUIElement]
    }

    func string(_ attribute: String, of element: AXUIElement) -> String? {
        copy(attribute, from: element) as? String
    }

    func bool(_ attribute: String, of element: AXUIElement) -> Bool {
        (copy(attribute, from: element) as? NSNumber)?.boolValue ?? false
    }

    func point(_ attribute: String, of element: AXUIElement) -> CGPoint? {
        guard let value = axValue(attribute, from: element) else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &point) ? point : nil
    }

    func size(_ attribute: String, of element: AXUIElement) -> CGSize? {
        guard let value = axValue(attribute, from: element) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }

    private func copy(_ attribute: String, from element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    private func axValue(_ attribute: String, from element: AXUIElement) -> AXValue? {
        guard let value = copy(attribute, from: element),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXValue.self)
    }
}
