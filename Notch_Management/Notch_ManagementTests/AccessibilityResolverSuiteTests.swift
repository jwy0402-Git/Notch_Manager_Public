import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// AccessibilityWindowResolver는 어떤 앱의 어느 창이 지금 초점을 갖고 있는지 읽는다.
// 감사(2026-07-30) 기준 커버리지 3.67%였다. 파일 대부분이 AX 속성 읽기였고,
// 그 사이의 판단이 검증되지 않았다 — 초점 창과 대화상자 중 무엇을 고르는가,
// 크기 0인 창을 걸러내는가, 부모를 몇 단계까지 거슬러 오르는가.
//
// 그 판단이 틀리면 스크린샷이 엉뚱한 창을 잡고, 스냅샷이 보이지 않는 창을 저장한다.
// 실제 AX API는 호출하지 않는다.

// MARK: - 페이크

private func axElement(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }

/// 요소 그래프를 대본으로 들고 있는 리더. 실제 AX는 건드리지 않는다.
private final class FakeAXReader: AXAttributeReading, @unchecked Sendable {

    struct Node {
        var position: CGPoint?
        var size: CGSize?
        var title: String?
        var role: String?
        var subrole: String?
        var isModal: Bool = false
        var parent: pid_t?
    }

    var trusted = true
    /// 애플리케이션 요소로 쓸 가짜 pid.
    let appID: pid_t = 1
    var nodes: [pid_t: Node] = [:]
    /// 애플리케이션 요소의 속성 → 대상 pid.
    var appLinks: [String: pid_t] = [:]
    /// 애플리케이션의 창 목록. nil이면 열거 실패.
    var windowIDs: [pid_t]?
    /// 초점 요소가 속한 창(kAXWindowAttribute) 링크.
    var elementWindowLinks: [pid_t: pid_t] = [:]

    private(set) var applicationRequests: [pid_t] = []

    func isTrusted() -> Bool { trusted }

    func application(pid: pid_t) -> AXUIElement {
        applicationRequests.append(pid)
        return axElement(appID)
    }

    func element(_ attribute: String, of target: AXUIElement) -> AXUIElement? {
        let id = identify(target)
        if id == appID, let linked = appLinks[attribute] { return axElement(linked) }
        if attribute == kAXParentAttribute, let parent = nodes[id]?.parent { return axElement(parent) }
        if attribute == kAXWindowAttribute, let window = elementWindowLinks[id] { return axElement(window) }
        return nil
    }

    func elements(_ attribute: String, of target: AXUIElement) -> [AXUIElement]? {
        guard identify(target) == appID, attribute == kAXWindowsAttribute else { return nil }
        return windowIDs.map { $0.map(axElement) }
    }

    func string(_ attribute: String, of target: AXUIElement) -> String? {
        guard let node = nodes[identify(target)] else { return nil }
        switch attribute {
        case kAXTitleAttribute:   return node.title
        case kAXRoleAttribute:    return node.role
        case kAXSubroleAttribute: return node.subrole
        default:                  return nil
        }
    }

    func bool(_ attribute: String, of target: AXUIElement) -> Bool {
        guard attribute == kAXModalAttribute else { return false }
        return nodes[identify(target)]?.isModal ?? false
    }

    func point(_ attribute: String, of target: AXUIElement) -> CGPoint? {
        guard attribute == kAXPositionAttribute else { return nil }
        return nodes[identify(target)]?.position
    }

    func size(_ attribute: String, of target: AXUIElement) -> CGSize? {
        guard attribute == kAXSizeAttribute else { return nil }
        return nodes[identify(target)]?.size
    }

    /// 등록된 pid 중 이 요소와 같은 것을 찾는다. CFEqual이 동일성 판정의 근거다.
    private func identify(_ target: AXUIElement) -> pid_t {
        if CFEqual(axElement(appID), target) { return appID }
        return nodes.keys.first { CFEqual(axElement($0), target) } ?? -1
    }
}

/// 정상적인 창 하나를 만든다.
private func windowNode(
    title: String? = "창",
    role: String? = "AXWindow",
    subrole: String? = "AXStandardWindow",
    size: CGSize = CGSize(width: 800, height: 600),
    modal: Bool = false,
    parent: pid_t? = nil
) -> FakeAXReader.Node {
    FakeAXReader.Node(
        position: CGPoint(x: 10, y: 20), size: size, title: title,
        role: role, subrole: subrole, isModal: modal, parent: parent
    )
}

private func resolve(_ reader: FakeAXReader, pid: pid_t = 4242) -> AccessibilityWindowContext {
    AccessibilityWindowResolver.context(for: pid, reader: reader)
}

// MARK: - 권한

@Suite("AccessibilityResolver — 권한")
struct AccessibilityResolverPermissionTests {

    @Test("권한이 없으면 빈 맥락을 돌려주고 앱 요소조차 만들지 않는다")
    func deniedReturnsEmptyContext() {
        let reader = FakeAXReader()
        reader.trusted = false
        reader.windowIDs = [10]
        reader.nodes[10] = windowNode()

        let context = resolve(reader)

        #expect(context.isTrusted == false)
        #expect(context.focused == nil)
        #expect(context.main == nil)
        #expect(context.windows.isEmpty)
        #expect(reader.applicationRequests.isEmpty)
    }

    @Test("권한이 있으면 요청한 pid로 앱 요소를 만든다")
    func trustedResolvesRequestedPID() {
        let reader = FakeAXReader()
        _ = resolve(reader, pid: 777)
        #expect(reader.applicationRequests == [777])
    }
}

// MARK: - 창 목록

@Suite("AccessibilityResolver — 창 목록")
struct AccessibilityResolverWindowListTests {

    @Test("창이 없으면 빈 목록 — 실패가 아니다")
    func noWindowsIsEmptyList() {
        let reader = FakeAXReader()
        reader.windowIDs = []

        let context = resolve(reader)
        #expect(context.isTrusted)
        #expect(context.windows.isEmpty)
    }

    @Test("창 목록을 아예 읽지 못해도 빈 목록으로 끝낸다 — crash하지 않는다")
    func unreadableWindowListIsEmpty() {
        let reader = FakeAXReader()
        reader.windowIDs = nil

        #expect(resolve(reader).windows.isEmpty)
    }

    @Test("존재하지 않는 pid도 빈 맥락으로 끝난다")
    func invalidPIDResolvesEmpty() {
        let reader = FakeAXReader()
        reader.windowIDs = nil
        reader.appLinks = [:]

        let context = resolve(reader, pid: -1)
        #expect(context.isTrusted)
        #expect(context.windows.isEmpty)
        #expect(context.focused == nil)
    }

    @Test("다중 창은 순서를 유지한 채 전부 담는다")
    func multipleWindowsArePreserved() {
        let reader = FakeAXReader()
        reader.windowIDs = [10, 11, 12]
        reader.nodes[10] = windowNode(title: "첫째")
        reader.nodes[11] = windowNode(title: "둘째")
        reader.nodes[12] = windowNode(title: "셋째")

        let titles = resolve(reader).windows.map(\.title)
        #expect(titles == ["첫째", "둘째", "셋째"])
    }

    @Test("크기가 0인 창은 목록에서 빠진다 — 사용자가 본 적 없는 창이다")
    func zeroSizedWindowsAreDropped() {
        let reader = FakeAXReader()
        reader.windowIDs = [10, 11, 12]
        reader.nodes[10] = windowNode(title: "보이는 창")
        reader.nodes[11] = windowNode(title: "너비 0", size: CGSize(width: 0, height: 600))
        reader.nodes[12] = windowNode(title: "높이 0", size: CGSize(width: 800, height: 0))

        let titles = resolve(reader).windows.map(\.title)
        #expect(titles == ["보이는 창"])
    }

    @Test("위치나 크기를 읽지 못하는 창도 빠진다", arguments: [true, false])
    func unreadableGeometryIsDropped(missingPosition: Bool) {
        let reader = FakeAXReader()
        reader.windowIDs = [10]
        var node = windowNode()
        if missingPosition { node.position = nil } else { node.size = nil }
        reader.nodes[10] = node

        #expect(resolve(reader).windows.isEmpty)
    }

    @Test("창의 제목·역할·모달 여부가 그대로 실린다")
    func snapshotCarriesAttributes() {
        let reader = FakeAXReader()
        reader.windowIDs = [10]
        reader.nodes[10] = windowNode(title: "저장", role: "AXSheet", subrole: nil, modal: true)

        let window = resolve(reader).windows.first
        #expect(window?.title == "저장")
        #expect(window?.role == "AXSheet")
        #expect(window?.isModal == true)
        #expect(window?.frame.size == CGSize(width: 800, height: 600))
    }
}

// MARK: - 초점 창

@Suite("AccessibilityResolver — 어느 창이 초점인가")
struct AccessibilityResolverFocusTests {

    @Test("앱이 알려준 초점 창을 그대로 쓴다")
    func usesApplicationFocusedWindow() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "초점 창")

        #expect(resolve(reader).focused?.title == "초점 창")
    }

    @Test("초점 창을 직접 안 알려주면 초점 요소가 속한 창을 되짚는다")
    func fallsBackToFocusedElementWindow() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedUIElementAttribute] = 20
        reader.nodes[20] = FakeAXReader.Node(position: nil, size: nil, title: "텍스트 필드")
        reader.elementWindowLinks[20] = 10
        reader.nodes[10] = windowNode(title: "되짚은 창")

        #expect(resolve(reader).focused?.title == "되짚은 창")
    }

    @Test("대화상자가 떠 있으면 본 창보다 대화상자를 고른다")
    func dialogWinsOverApplicationFocus() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "본 창")
        // 초점 요소가 대화상자 안에 있다.
        reader.appLinks[kAXFocusedUIElementAttribute] = 21
        reader.nodes[21] = windowNode(title: "저장하시겠습니까?", role: "AXSheet")

        #expect(resolve(reader).focused?.title == "저장하시겠습니까?")
    }

    @Test("초점 요소의 조상을 거슬러 올라 대화상자를 찾는다")
    func findsDialogThroughAncestors() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "본 창")
        reader.appLinks[kAXFocusedUIElementAttribute] = 30
        // 버튼 → 그룹 → 시트
        reader.nodes[30] = FakeAXReader.Node(position: nil, size: nil, title: "확인", parent: 31)
        reader.nodes[31] = FakeAXReader.Node(position: nil, size: nil, title: "그룹", parent: 32)
        reader.nodes[32] = windowNode(title: "경고", role: "AXDialog")

        #expect(resolve(reader).focused?.title == "경고")
    }

    @Test("조상 탐색은 상한에서 멈춘다 — 순환 참조에 갇히지 않는다")
    func ancestorWalkIsBounded() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "본 창")
        reader.appLinks[kAXFocusedUIElementAttribute] = 40
        // 40 ↔ 41 이 서로를 부모로 가리킨다.
        reader.nodes[40] = FakeAXReader.Node(position: nil, size: nil, parent: 41)
        reader.nodes[41] = FakeAXReader.Node(position: nil, size: nil, parent: 40)

        #expect(resolve(reader).focused?.title == "본 창")
    }

    @Test("모달 표시만 있어도 대화상자로 본다")
    func modalFlagAloneMarksDialog() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedUIElementAttribute] = 22
        reader.nodes[22] = windowNode(title: "모달", role: "AXWindow",
                                      subrole: "AXStandardWindow", modal: true)

        #expect(resolve(reader).focused?.title == "모달")
    }

    @Test("초점 정보가 없으면 초점 창도 없다")
    func noFocusMeansNil() {
        let reader = FakeAXReader()
        reader.windowIDs = [10]
        reader.nodes[10] = windowNode()

        #expect(resolve(reader).focused == nil)
    }

    @Test("초점 창의 크기가 0이면 초점으로 치지 않는다")
    func zeroSizedFocusIsIgnored() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(size: .zero)

        #expect(resolve(reader).focused == nil)
    }

    @Test("선택 규칙은 순수 함수로 직접 검증할 수 있다")
    func preferenceRuleIsPure() {
        let main = AXWindowSnapshot(frame: .zero, title: "본 창", role: "AXWindow",
                                    subrole: nil, isModal: false)
        let dialog = AXWindowSnapshot(frame: .zero, title: "시트", role: "AXSheet",
                                      subrole: nil, isModal: true)

        #expect(AccessibilityWindowResolver.preferredFocusedWindow(
            applicationFocused: main, focusedDialogAncestor: dialog)?.title == "시트")
        #expect(AccessibilityWindowResolver.preferredFocusedWindow(
            applicationFocused: main, focusedDialogAncestor: nil)?.title == "본 창")
        #expect(AccessibilityWindowResolver.preferredFocusedWindow(
            applicationFocused: nil, focusedDialogAncestor: nil) == nil)
    }
}

// MARK: - 주 창

@Suite("AccessibilityResolver — 주 창")
struct AccessibilityResolverMainWindowTests {

    @Test("주 창을 알려주면 스냅샷으로 담는다")
    func mainWindowIsCaptured() {
        let reader = FakeAXReader()
        reader.appLinks[kAXMainWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "주 창")

        #expect(resolve(reader).main?.title == "주 창")
    }

    @Test("주 창이 없으면 nil이고 나머지 판단은 그대로다")
    func missingMainWindowIsNil() {
        let reader = FakeAXReader()
        reader.appLinks[kAXFocusedWindowAttribute] = 10
        reader.nodes[10] = windowNode(title: "초점 창")

        let context = resolve(reader)
        #expect(context.main == nil)
        #expect(context.focused?.title == "초점 창")
    }
}
