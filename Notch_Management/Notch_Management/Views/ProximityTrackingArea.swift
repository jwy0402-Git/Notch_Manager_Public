import SwiftUI
import AppKit

// MARK: - Proximity 포인터 추적 (AppKit)
//
// 배포 타깃(macOS 12.3)에서는 SwiftUI 연속 hover(`onContinuousHover`, macOS 13+)를 쓸 수 없다.
// 노치 패널은 비활성 패널(nonactivating)이라 앱이 활성이 아닐 때가 대부분인데, 이 상태에서는 이벤트 경로가 믿을 수 없었다
// (B2 실측):
//   - NSTrackingArea의 mouseMoved는 커서가 SwiftUI 버튼·탭 콘텐츠 위로 가면 끊겼다(대상이 직전 메뉴에 멈춤).
//   - 창으로 거른 local monitor는 패널이 key가 되기 전까지 mouseMoved를 거의 받지 못했다(세션 전체 2건).
// 그래서 위치는 커서 좌표(`NSEvent.mouseLocation`)를 직접 읽는다. 이벤트를 감시하지 않으므로 다른 앱의 입력을 보지 않는다.
//   - 이 뷰가 화면에 있을 때(패널이 펼쳐졌을 때)만 동작한다. 평소에는 10Hz로 커서가 반응 영역 안인지만 확인하고,
//     안에 들어오면 화면 주사율(최대 120Hz)로 읽는다. 추적 영역의 mouseEntered는 빠른 모드로 바로 바꾸는 힌트다.
//   - 영역 밖·창 숨김·`ignoresMouseEvents`(커서가 Shell 밖)면 종료로 본다 — Hover가 남지 않는다.
//   - `hitTest`가 nil이라 클릭·스크롤·드래그를 가로채지 않는다.

enum ProximityTrackingEvent: Equatable {
    /// 뷰 좌표(왼쪽 위 원점)의 커서 위치.
    case moved(CGPoint)
    case exited
}

struct ProximityTrackingArea: NSViewRepresentable {
    var onEvent: (ProximityTrackingEvent) -> Void

    func makeNSView(context: Context) -> ProximityTrackingNSView {
        let view = ProximityTrackingNSView()
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ view: ProximityTrackingNSView, context: Context) {
        view.onEvent = onEvent
    }

    static func dismantleNSView(_ view: ProximityTrackingNSView, coordinator: ()) {
        view.tearDown()
    }
}

final class ProximityTrackingNSView: NSView {
    var onEvent: ((ProximityTrackingEvent) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var sampler: Timer?
    private var samplingFast = false
    private var isInside = false
    private var lastPoint: CGPoint?
    private static let idleInterval: TimeInterval = 0.1

    override var isFlipped: Bool { true }

    /// 클릭은 통과시킨다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { sample() }
    override func mouseExited(with event: NSEvent) { sample() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            tearDown()
            leave()
            return
        }
        schedule(fast: false)
    }

    func tearDown() {
        sampler?.invalidate()
        sampler = nil
    }

    // MARK: - 커서 좌표 읽기

    /// 현재 커서를 이 뷰 좌표로 읽어 안팎·이동을 알린다. 안에 있으면 빠른 주기, 밖이면 느린 주기로 바꾼다.
    private func sample() {
        guard let point = pointerInView() else {
            leave()
            return
        }
        if !isInside || point != lastPoint {
            isInside = true
            lastPoint = point
            onEvent?(.moved(point))
        }
        schedule(fast: true)
    }

    /// 창이 보이고 커서를 받을 수 있으며 커서가 반응 영역 안일 때만 좌표를 돌려준다.
    private func pointerInView() -> CGPoint? {
        guard let window, window.isVisible, !window.ignoresMouseEvents else { return nil }
        let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        return visibleRect.contains(point) ? point : nil
    }

    private func leave() {
        lastPoint = nil
        if window != nil { schedule(fast: false) }
        guard isInside else { return }
        isInside = false
        onEvent?(.exited)
    }

    private func schedule(fast: Bool) {
        guard sampler == nil || samplingFast != fast else { return }
        sampler?.invalidate()
        samplingFast = fast
        let fps = max(window?.screen?.maximumFramesPerSecond ?? 60, 60)
        let timer = Timer(timeInterval: fast ? 1.0 / Double(fps) : Self.idleInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = fast ? 0.002 : 0.02
        RunLoop.main.add(timer, forMode: .common)
        sampler = timer
    }
}
