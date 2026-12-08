import AppKit
import ScreenCaptureKit
import Combine

enum ScreenshotCaptureMode: String, CaseIterable, Identifiable {
    case clean
    case includeDust

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clean:       return "Clean Capture"
        case .includeDust: return "Include Dust Capture"
        }
    }

    var description: String {
        switch self {
        case .clean:       return "Notch/Dust 임시 UI를 캡처에서 제외합니다."
        case .includeDust: return "현재 Dust Avatar/Dashboard 상태를 유지합니다."
        }
    }

    static func stored(_ rawValue: String) -> ScreenshotCaptureMode {
        ScreenshotCaptureMode(rawValue: rawValue) ?? .clean
    }
}

// MARK: - ScreenCaptureManager

@MainActor
final class ScreenCaptureManager: ObservableObject {

    @Published var permissionStatus: PermissionStatus = .unknown
    @Published private(set) var lastDiagnostics: ScreenshotCaptureDiagnostics?
    var debugOverlayEnabled = false

    enum PermissionStatus { case unknown, granted, denied }

    private var activeOverlay: SelectionOverlayController?
    private let captureDebugOverlay = CaptureDebugOverlayController()

    // MARK: - 권한 확인

    func checkPermissionSilently() async {
        guard #available(macOS 12.3, *) else { return }
        permissionStatus = CGPreflightScreenCaptureAccess() ? .granted : .unknown
        NSLog("[Notch] ScreenCapture silent preflight: %@",
              permissionStatus == .granted ? "granted" : "not granted")
    }

    func requestPermissionIfNeeded() async -> Bool {
        guard #available(macOS 12.3, *) else { return false }
        if permissionStatus == .granted || CGPreflightScreenCaptureAccess() {
            permissionStatus = .granted
            return true
        }

        let granted = await Task.detached(priority: .userInitiated) {
            CGRequestScreenCaptureAccess()
        }.value
        if granted {
            permissionStatus = .granted
            NSLog("[Notch] ScreenCapture: permission granted on demand")
            return true
        }

        permissionStatus = .denied
        NSLog("[Notch] ScreenCapture: permission denied")
        await showPermissionAlert()
        return false
    }

    private func showPermissionAlert() async {
        await showAlert(
            title: "화면 기록 권한이 필요합니다",
            message: "시스템 설정 > 개인 정보 보호 및 보안 > 화면 기록에서 이 앱을 허용해 주세요.",
            button1: "시스템 설정 열기",
            button2: "취소"
        ) { accepted in
            guard accepted else { return }
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            )
        }
    }

    // MARK: - 영역 선택 + 캡처

    func captureWithSelection(mode: ScreenshotCaptureMode = .clean) async -> NSImage? {
        guard #available(macOS 12.3, *) else { return nil }
        // 권한 팝업 완료 후 overlay 표시 — 팝업+overlay 동시 표시 race condition 방지
        guard await requestPermissionIfNeeded() else {
            NSLog("[Notch] captureWithSelection: 권한 없음")
            return nil
        }
        let selectedRect = await showSelectionOverlay()
        guard let rect = selectedRect, rect.width > 4, rect.height > 4 else {
            NSLog("[Notch] captureWithSelection: 선택 없음 또는 취소")
            return nil
        }
        NSLog("[Notch] captureWithSelection: mode=%@ rect=%@", mode.rawValue, NSStringFromRect(rect))
        return await captureRect(rect)
    }

    // MARK: - 활성 창 캡처

    func captureActiveWindow(scope: WindowCaptureScope = .activeWindow) async -> NSImage? {
        guard #available(macOS 12.3, *) else { return nil }
        guard let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            await showCaptureError("전면 앱을 확인하지 못했습니다.")
            return nil
        }

        // 권한 대화상자나 Notch UI가 focus를 바꾸기 전에 대상 상태를 먼저 고정합니다.
        let accessibility = AccessibilityWindowResolver.context(for: targetPID)
        let windows = ActiveWindowSelection.snapshots()
        guard await requestPermissionIfNeeded() else {
            recordFailure(scope, pid: targetPID, reason: "화면 기록 권한 없음", ax: accessibility)
            return nil
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if scope == .entireDisplay {
                let point = displayAnchor(accessibility: accessibility, windows: windows, pid: targetPID)
                let result = try await ScreenCaptureRenderer.captureDisplay(containing: point, content: content)
                recordDisplaySuccess(scope, pid: targetPID, bounds: result.bounds, ax: accessibility)
                return result.image
            }

            guard let plan = ActiveWindowSelection.capturePlan(
                scope: scope,
                ownerPID: targetPID,
                windows: windows,
                focused: accessibility.focused,
                main: accessibility.main,
                relatedAXWindows: accessibility.windows
            ) else {
                let reason = "전면 앱의 캡처 가능한 창을 찾지 못했습니다."
                recordFailure(scope, pid: targetPID, reason: reason, ax: accessibility)
                await showCaptureError(reason)
                return nil
            }

            recordSuccess(plan, windows: windows, ax: accessibility)
            if debugOverlayEnabled {
                await captureDebugOverlay.preview(
                    quartzBounds: plan.bounds,
                    label: lastDiagnostics?.summary ?? "Screenshot target",
                    primaryDisplayHeight: primaryDisplayHeight
                )
            }
            return try await ScreenCaptureRenderer.capture(plan: plan, content: content)
        } catch {
            recordFailure(scope, pid: targetPID, reason: error.localizedDescription, ax: accessibility)
            await showCaptureError(error.localizedDescription)
            return nil
        }
    }

    private func displayAnchor(
        accessibility: AccessibilityWindowContext,
        windows: [CGWindowSnapshot],
        pid: pid_t
    ) -> CGPoint {
        if let frame = accessibility.focused?.frame { return CGPoint(x: frame.midX, y: frame.midY) }
        if let frame = windows.first(where: { $0.ownerPID == pid && $0.isCapturable })?.bounds {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private func recordSuccess(
        _ plan: WindowCapturePlan,
        windows: [CGWindowSnapshot],
        ax: AccessibilityWindowContext
    ) {
        let selected = windows.filter { plan.windowIDs.contains($0.id) }
        lastDiagnostics = ScreenshotCaptureDiagnostics(
            timestamp: Date(), scope: plan.scope, ownerPID: plan.ownerPID,
            focusedWindowID: plan.focusedWindowID,
            focusedRole: plan.focusedWindow?.role,
            focusedSubrole: plan.focusedWindow?.subrole,
            windowIDs: plan.windowIDs, layers: selected.map(\.layer), bounds: plan.bounds,
            accessibilityTrusted: ax.isTrusted, failureReason: nil
        )
        NSLog("[Screenshot] target %@", lastDiagnostics?.summary ?? "unknown")
    }

    private func recordDisplaySuccess(
        _ scope: WindowCaptureScope,
        pid: pid_t,
        bounds: CGRect,
        ax: AccessibilityWindowContext
    ) {
        let plan = WindowCapturePlan(
            scope: scope, ownerPID: pid, windowIDs: [],
            bounds: bounds, focusedWindowID: nil,
            focusedWindow: ax.focused
        )
        recordSuccess(plan, windows: [], ax: ax)
    }

    private func recordFailure(
        _ scope: WindowCaptureScope,
        pid: pid_t,
        reason: String,
        ax: AccessibilityWindowContext
    ) {
        lastDiagnostics = .failure(
            scope: scope, pid: pid, reason: reason, accessibilityTrusted: ax.isTrusted
        )
        NSLog("[Screenshot] capture failed scope=%@ pid=%d reason=%@", scope.rawValue, pid, reason)
    }

    // MARK: - 오버레이 UI

    private func showSelectionOverlay() async -> CGRect? {
        await withCheckedContinuation { [weak self] continuation in
            guard let self else { continuation.resume(returning: nil); return }
            let overlay = SelectionOverlayController { [weak self] rect in
                self?.activeOverlay = nil
                continuation.resume(returning: rect)
            }
            self.activeOverlay = overlay
            overlay.show()
        }
    }

    // MARK: - 캡처
    //
    // SCStreamConfiguration.sourceRect 를 사용해 선택 영역만 직접 캡처.
    //
    // 이전 방식(전체 디스플레이 캡처 → 수동 크롭)의 문제:
    //   Sidecar/iPad 등 가상 디스플레이에서 NSScreen.frame 과 SCDisplay.frame 이
    //   내부적으로 미묘하게 달라 크롭 좌표가 어긋나는 현상이 발생했다.
    //
    // 새 방식:
    //   sourceRect 에 "디스플레이 내부 로컬 좌표(y-down, pt)" 로 변환한 선택 영역을 전달하면
    //   SCKit 이 좌표 계산을 내부에서 처리하므로 수동 크롭이 불필요하다.
    //
    // 좌표 변환:
    //   NSScreen 글로벌(y-up) → Quartz 글로벌(y-down) → SCDisplay 로컬(y-down)
    //   displayID로 물리 화면을 먼저 일치시켜 화면 배치와 scale 차이에도 안전하게 처리한다.

    @available(macOS 12.3, *)
    private func captureRect(_ rect: CGRect) async -> NSImage? {

        // 1. 선택 영역이 속한 NSScreen 확정
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        guard let nsScreen = NSScreen.screens.first(where: { $0.frame.contains(mid) })
                          ?? NSScreen.main
        else {
            NSLog("[Notch] captureRect: NSScreen 없음")
            return nil
        }
        let screenFrame = nsScreen.frame
        let scale       = nsScreen.backingScaleFactor

        do {
            // 2. 동일한 CGDirectDisplayID로 우선 매핑하고, ID가 없을 때만 변환된 프레임을 비교
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard let display = matchingDisplay(for: nsScreen, in: content.displays) else {
                NSLog("[Notch] captureRect: SCDisplay 없음")
                return nil
            }
            NSLog("[Notch] captureRect: nsScreen=%@ display.frame=%@",
                  NSStringFromRect(screenFrame), NSStringFromRect(display.frame))

            // 3. AppKit 글로벌 선택 영역을 SCKit 디스플레이-로컬 좌표로 변환
            let sourceRect = ScreenCaptureCoordinates.sourceRect(
                forCocoaSelection: rect,
                inQuartzDisplay: display.frame,
                primaryDisplayHeight: primaryDisplayHeight
            )
            let localX = sourceRect.minX
            let localY = sourceRect.minY

            NSLog("[Notch] captureRect: sourceRect=%@ scale=%.1f out=%dx%d",
                  NSStringFromRect(sourceRect), scale,
                  Int(rect.width * scale), Int(rect.height * scale))

            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width      = max(1, Int(rect.width  * scale))
            config.height     = max(1, Int(rect.height * scale))

            // 4. macOS 14+: SCScreenshotManager (sourceRect 완전 지원)
            if #available(macOS 14.0, *) {
                let img = try await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: config
                )
                NSLog("[Notch] captureRect: 성공 %dx%d", img.width, img.height)
                return NSImage(cgImage: img, size: NSSize(width: rect.width, height: rect.height))
            }

            // 5. macOS 12.3 – 13 fallback: SCStream 전체 캡처 + 크롭
            //    (sourceRect 가 SCStream 에서만 안정적으로 지원됨)
            let fullConfig = SCStreamConfiguration()
            fullConfig.width  = max(1, Int(screenFrame.width  * scale))
            fullConfig.height = max(1, Int(screenFrame.height * scale))

            guard let fullImg = await SCStreamSingleFrame(filter: filter, config: fullConfig).run(),
                  let fullCG  = fullImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                await showCaptureError("SCStream 프레임 수신 실패")
                return nil
            }
            let scaleX   = CGFloat(fullCG.width)  / screenFrame.width
            let scaleY   = CGFloat(fullCG.height) / screenFrame.height
            let cropRect = CGRect(x: localX * scaleX, y: localY * scaleY,
                                  width: rect.width * scaleX, height: rect.height * scaleY)
            guard let cropped = fullCG.cropping(to: cropRect) else {
                await showCaptureError("이미지 크롭 실패")
                return nil
            }
            NSLog("[Notch] captureRect(fallback): 성공 %dx%d", cropped.width, cropped.height)
            return NSImage(cgImage: cropped, size: NSSize(width: rect.width, height: rect.height))

        } catch {
            NSLog("[Notch] captureRect 오류: %@", error.localizedDescription)
            await showCaptureError(error.localizedDescription)
            return nil
        }
    }

    @available(macOS 12.3, *)
    private func matchingDisplay(for screen: NSScreen, in displays: [SCDisplay]) -> SCDisplay? {
        if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
           let exact = displays.first(where: { $0.displayID == id.uint32Value }) {
            return exact
        }
        let index = ScreenCaptureCoordinates.matchingDisplayIndex(
            forCocoaScreen: screen.frame,
            quartzDisplayFrames: displays.map(\.frame),
            primaryDisplayHeight: primaryDisplayHeight
        )
        return index.map { displays[$0] }
    }

    private var primaryDisplayHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
    }

    // MARK: - 알림 헬퍼

    private func showAlert(
        title: String, message: String,
        button1: String, button2: String,
        completion: @escaping (Bool) -> Void
    ) async {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText     = title
        alert.informativeText = message
        alert.addButton(withTitle: button1)
        alert.addButton(withTitle: button2)
        completion(alert.runModal() == .alertFirstButtonReturn)
    }

    private func showCaptureError(_ message: String) async {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText     = "화면 캡처 실패"
        alert.informativeText = message
        alert.alertStyle      = .warning
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }
}

// MARK: - SCStreamSingleFrame (macOS 12.3 – 13 폴백)

@available(macOS 12.3, *)
final class SCStreamSingleFrame: NSObject, SCStreamOutput, SCStreamDelegate {

    private let filter: SCContentFilter
    private let config: SCStreamConfiguration
    private var stream: SCStream?
    private var cont:   CheckedContinuation<NSImage?, Never>?
    private let lock  = NSLock()

    init(filter: SCContentFilter, config: SCStreamConfiguration) {
        self.filter = filter
        self.config = config
    }

    func run() async -> NSImage? {
        await withCheckedContinuation { [self] c in
            lock.lock(); cont = c; lock.unlock()
            let s = SCStream(filter: filter, configuration: config, delegate: self)
            stream = s
            do {
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global())
                s.startCapture { [self] err in
                    if let err = err {
                        NSLog("[Notch] SCStream start error: %@", err.localizedDescription)
                        resume(nil)
                    }
                }
            } catch {
                NSLog("[Notch] SCStream addOutput error: %@", error.localizedDescription)
                resume(nil)
            }
        }
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer buffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen else { return }
        stream.stopCapture { _ in }
        let image: NSImage? = {
            guard let pb = buffer.imageBuffer else { return nil }
            let ci  = CIImage(cvPixelBuffer: pb)
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            guard let cg = ctx.createCGImage(ci, from: ci.extent) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }()
        resume(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("[Notch] SCStream didStopWithError: %@", error.localizedDescription)
        resume(nil)
    }

    private func resume(_ image: NSImage?) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: image)
    }
}
