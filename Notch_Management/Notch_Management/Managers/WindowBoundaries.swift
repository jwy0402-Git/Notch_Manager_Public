import AppKit
import ApplicationServices

// MARK: - 경계 프로토콜
//
// WindowPositioningService는 다른 앱의 창을 실제로 움직인다. 사용자가 눈으로 보는
// 작업 환경을 직접 바꾸는 경로인데 커버리지가 8.50%였다. 검증되지 않은 부분은
// 가드 순서(권한 → 앱 실행 여부 → 창 목록 → 쓰기), 제목/인덱스 매칭, 이동 후
// read-back 검증이다. 셋 다 판단 로직이지 부작용이 아니다.
//
// 검증할 수 없었던 이유는 AXUIElement를 만들고 읽는 코드가 함수 안에 박혀 있었기
// 때문이다. AX 접근을 프로토콜로 분리하면 판단 로직만 결정론적으로 돌릴 수 있다.
//
// AXUIElement 자체는 추상화하지 않는다. `AXUIElementCreateApplication(pid)`는 pid마다
// 구별되는 안정적인 CF 객체를 주고(CFEqual/CFHash 동작), 존재하지 않는 pid에 대한
// 읽기는 -25204로 무해하게 실패한다. 테스트는 가짜 pid로 만든 element를 페이크의
// 키로 쓸 수 있으므로, 시그니처를 바꾸지 않고도 대체가 가능하다.

/// 창에 대한 Accessibility 읽기·쓰기와 창 열거.
protocol AXWindowAccessing {

    /// `AXIsProcessTrusted()` — 현재 프로세스가 손쉬운 사용 권한을 가졌는가.
    func isTrusted() -> Bool

    /// 시스템이 손쉬운 사용 항목을 (재)제시하도록 유도한다.
    @discardableResult
    func requestTrustWithPrompt() -> Bool

    /// bundleID에 해당하는 앱의 창 목록.
    /// - Returns: 앱이 실행 중이 아니면 `nil`, 실행 중이지만 창을 못 읽으면 `[]`.
    ///   둘을 구분하지 않으면 "앱이 안 떴다"와 "창이 아직 없다"가 같은 실패로 보인다.
    func windows(forBundleID bundleID: String) -> [AXUIElement]?

    func title(of element: AXUIElement) -> String?
    /// `kAXSubroleAttribute`. Finder 데스크탑 캔버스처럼 창처럼 열거되지만
    /// 복원 대상이 아닌 것을 가려내는 근거다.
    func subrole(of element: AXUIElement) -> String?
    func isMinimized(_ element: AXUIElement) -> Bool
    func frame(of element: AXUIElement) -> CGRect?

    @discardableResult func setPosition(_ element: AXUIElement, to point: CGPoint) -> Bool
    @discardableResult func setSize(_ element: AXUIElement, to size: CGSize) -> Bool
    @discardableResult func setMinimized(_ element: AXUIElement, _ minimized: Bool) -> Bool
}

// MARK: - 실제 구현

/// ApplicationServices를 직접 부르는 구현. 기존 로직을 그대로 옮겼다.
struct SystemAXWindowAccessor: AXWindowAccessing {

    func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// 단순 `AXIsProcessTrusted()` 읽기와 달리, macOS가 **이 디스크상 바이너리**에 대한
    /// 손쉬운 사용 항목을 다시 제시하게 만든다. 시스템 설정에는 앱이 보이는데 실제 신뢰
    /// 검사는 실패하는 상황(재빌드로 코드 서명이 바뀐 경우 등)에 쓴다.
    /// 블로킹하지 않으며, 호출부는 이 반환값이 아니라 이후 `isTrusted()`를 다시 봐야 한다.
    @discardableResult
    func requestTrustWithPrompt() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func windows(forBundleID bundleID: String) -> [AXUIElement]? {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == bundleID
        }) else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else { return [] }
        return list
    }

    func title(of element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &ref) == .success
        else { return nil }
        return ref as? String
    }

    func subrole(of element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &ref) == .success
        else { return nil }
        return ref as? String
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &ref) == .success,
              let value = ref as? Bool else { return false }
        return value
    }

    func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success else {
            return nil
        }
        var point = CGPoint.zero
        var size  = CGSize.zero
        guard let posValue = posRef, CFGetTypeID(posValue) == AXValueGetTypeID(),
              AXValueGetType(posValue as! AXValue) == .cgPoint,
              AXValueGetValue(posValue as! AXValue, .cgPoint, &point),
              let sizeValue = sizeRef, CFGetTypeID(sizeValue) == AXValueGetTypeID(),
              AXValueGetType(sizeValue as! AXValue) == .cgSize,
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    func setPosition(_ element: AXUIElement, to point: CGPoint) -> Bool {
        var mutable = point
        guard let value = AXValueCreate(.cgPoint, &mutable) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    func setSize(_ element: AXUIElement, to size: CGSize) -> Bool {
        var mutable = size
        guard let value = AXValueCreate(.cgSize, &mutable) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    @discardableResult
    func setMinimized(_ element: AXUIElement, _ minimized: Bool) -> Bool {
        let value = minimized ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(
            element, kAXMinimizedAttribute as CFString, value as CFTypeRef
        )
        if result != .success {
            NSLog("[Window] setMinimized(%@) failed: AXError %d",
                  minimized ? "true" : "false", result.rawValue)
        }
        return result == .success
    }
}

// MARK: - 비동기 대기

/// 창 이동 후 read-back 전 대기를 주입 가능하게 만든다.
///
/// 100ms는 임의의 숫자가 아니라 "AX 쓰기가 반영될 시간"이라는 의도가 있는 값이다.
/// 페이크로 대체하면 테스트가 실제로 기다리지 않으면서도 그 의도를 단정할 수 있다.
/// 복원 실행처럼 창 수만큼 반복되는 경로에서는 이 대기가 곧 테스트 시간이 된다.
protocol AsyncSleeping {
    func sleep(seconds: TimeInterval) async
}

struct TaskSleeper: AsyncSleeping {
    func sleep(seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}
