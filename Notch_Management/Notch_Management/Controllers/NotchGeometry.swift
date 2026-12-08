import AppKit

// MARK: - Geometry

struct NotchGeometry {
    static let pillWidth:         CGFloat = 230   // 실제 노치 너비 (근사값)
    static let panelWidth:        CGFloat = 720   // 확장 패널 너비
    static let panelContentHeight: CGFloat = 420  // 노치 아래 확장 영역 높이
    /// 펼친 Shell 아래 Ambient Shadow가 잘리지 않도록 창에만 더하는 투명 여백 (Shell 높이는 그대로)
    static let shadowMargin:      CGFloat = 32

    /// 해당 스크린의 메뉴바 높이(노치 띠 높이). 메뉴바 자동 숨김이면 visibleFrame 기준 값이 0이 되므로
    /// 노치 안전 영역 높이로 대신한다(Build 4 — 0이면 패널·트리거·시트 위치가 함께 어긋난다).
    static func menuBarHeight(on screen: NSScreen) -> CGFloat {
        topInset(visibleDerived: screen.frame.height - screen.visibleFrame.height - screen.visibleFrame.origin.y,
                 safeAreaTop: screen.safeAreaInsets.top)
    }

    static func topInset(on screen: NSScreen) -> CGFloat { menuBarHeight(on: screen) }

    /// visibleFrame에서 얻은 값이 있으면 그대로(현재 동작 유지), 0 이하이면 노치 안전 영역 높이.
    static func topInset(visibleDerived: CGFloat, safeAreaTop: CGFloat) -> CGFloat {
        visibleDerived > 0 ? visibleDerived : max(0, safeAreaTop)
    }

    /// 시트를 붙일 높이(패널 콘텐츠 좌표) — 노치 띠 바로 아래. AppKit이 패널을 내리지 않게 한다(NotchPanelAnchor).
    static func sheetAttachmentY(contentHeight: CGFloat, topInset: CGFloat) -> CGFloat {
        max(0, contentHeight - topInset)
    }

    /// 0.5pt 미만 차이는 같은 프레임(반올림 차이로 다시 옮기며 떨리지 않게).
    static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// Dynamic Island 패널 프레임: 노치 영역(menuBar) + 확장 영역을 함께 포함
    /// 이렇게 하면 패널이 노치에서 곧바로 아래로 늘어나는 것처럼 보임
    static func panelFrame(on screen: NSScreen) -> CGRect {
        let mh = menuBarHeight(on: screen)
        return CGRect(
            x: screen.frame.midX - panelWidth / 2,
            y: screen.frame.maxY - mh - panelContentHeight - shadowMargin,
            width: panelWidth,
            height: mh + panelContentHeight + shadowMargin
        )
    }

    /// 펼친 Shell 너비 — 창(panelWidth)의 좌우 20pt는 그림자 여백이다.
    static let shellWidth: CGFloat = panelWidth - 40

    /// 펼친 Shell의 화면 프레임 — 창에서 그림자·좌우 여백을 뺀 실제 유리 영역.
    static func shellFrame(on screen: NSScreen) -> CGRect {
        let mh = menuBarHeight(on: screen)
        return CGRect(
            x: screen.frame.midX - shellWidth / 2,
            y: screen.frame.maxY - mh - panelContentHeight,
            width: shellWidth,
            height: mh + panelContentHeight
        )
    }

    /// 트리거 영역: 커서가 이 안에 들어오면 패널을 엶
    static func triggerRect(on screen: NSScreen) -> CGRect {
        let mh = menuBarHeight(on: screen)
        let tw = pillWidth + 60          // 좌우 30pt 여유
        return CGRect(
            x: screen.frame.midX - tw / 2,
            y: screen.frame.maxY - mh,   // 메뉴바 바닥부터
            width: tw,
            height: mh + 6              // 메뉴바 높이 + 아래 6pt 여유
        )
    }
}

// MARK: - NotchPanel: 키 윈도우가 될 수 있는 커스텀 패널

/// .nonactivatingPanel 이면서도 canBecomeKey = true 를 반환해
/// WKWebView 등이 키보드 입력을 받을 수 있도록 합니다.
class NotchPanel: NSPanel {
    override var canBecomeKey:  Bool { true }
    override var canBecomeMain: Bool { false }   // Main window 는 되지 않아도 됨
}

enum NotchDragPasteboardTypes {
    static let internalFileDragMarker = NSPasteboard.PasteboardType(
        "com.notchisland.drag.internal-file"
    )

    static let fileTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL,
        NSPasteboard.PasteboardType("public.file-url"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        NSPasteboard.PasteboardType("public.folder")
    ]
}

enum NotchFileDragPolicy {
    static func shouldHandleAsExternalFileDrag(
        pasteboardTypes: [NSPasteboard.PasteboardType],
        draggingSourceIsLocal: Bool
    ) -> Bool {
        let typeSet = Set(pasteboardTypes)
        guard !typeSet.isDisjoint(with: NotchDragPasteboardTypes.fileTypes) else {
            return false
        }
        guard !typeSet.contains(NotchDragPasteboardTypes.internalFileDragMarker) else {
            return false
        }
        return !draggingSourceIsLocal
    }
}
