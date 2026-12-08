import AppKit
import SwiftUI
import Combine

// MARK: - Notification

extension Notification.Name {
    static let dustOpenNotch = Notification.Name("dustOpenNotch")
}

// MARK: - DustStatusManager

@MainActor
final class DustStatusManager: NSObject {

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var frameTimer: Timer?
    private var frameIndex: Int = 0
    private(set) var currentState: DustState = .idle
    private var cancellables = Set<AnyCancellable>()
    private let memMonitor: MemoryMonitor
    private let weatherManager: WeatherManager
    /// 검증용 임시 디버그 콜백 — 우클릭 메뉴에서 선택한 상태를 Dust로 전송. 안정화 후 제거 대상.
    private let onTestState: ((String) -> Void)?
    private let onEnableDust: () -> Void
    private let onDisableDust: () -> Void
    private let onStopDust: () -> Void
    private let onRestartDust: () -> Void
    private let dustStatus: () -> DustCompanionStatus

    init(memMonitor: MemoryMonitor,
         weatherManager: WeatherManager,
         onTestState: ((String) -> Void)? = nil,
         onEnableDust: @escaping () -> Void = {},
         onDisableDust: @escaping () -> Void = {},
         onStopDust: @escaping () -> Void = {},
         onRestartDust: @escaping () -> Void = {},
         dustStatus: @escaping () -> DustCompanionStatus = {
             DustCompanionStatus(isEnabled: true, isRunning: false, pid: nil)
         }) {
        self.memMonitor = memMonitor
        self.weatherManager = weatherManager
        self.onTestState = onTestState
        self.onEnableDust = onEnableDust
        self.onDisableDust = onDisableDust
        self.onStopDust = onStopDust
        self.onRestartDust = onRestartDust
        self.dustStatus = dustStatus
        super.init()
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        memMonitor.$usedFrac
            .receive(on: DispatchQueue.main)
            .sink { [weak self] frac in
                guard let self else { return }
                let next = DustState.from(frac: frac)
                guard next != self.currentState else { return }
                self.currentState = next
                self.restartTimer()
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleOpenNotch),
            name: .dustOpenNotch, object: nil)

        restartTimer()
    }

    func uninstall() {
        frameTimer?.invalidate()
        frameTimer = nil
        popover?.close()
        popover = nil
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
        cancellables.removeAll()
        NotificationCenter.default.removeObserver(self, name: .dustOpenNotch, object: nil)
    }

    // MARK: - Frame Timer

    private func restartTimer() {
        frameTimer?.invalidate()
        let t = Timer(timeInterval: currentState.frameInterval,
                      target: self, selector: #selector(timerFired),
                      userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        frameTimer = t
        updateButton()
    }

    @objc private func timerFired() {
        frameIndex = (frameIndex + 1) % 256
        updateButton()
    }

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        let img = DustRenderer.makeFrame(state: currentState, frameIdx: frameIndex)
        img.isTemplate = false
        button.image = img
        button.imageScaling = .scaleProportionallyDown
    }

    // MARK: - Popover

    @objc private func statusItemClicked() {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showDebugMenu()
        } else {
            togglePopover()
        }
    }

    // MARK: - Debug Menu (임시 검증 UI)

    private func showDebugMenu() {
        guard let button = statusItem?.button else { return }
        let menu = NSMenu()
        let states = ["Idle", "Listening", "Restoring", "Success", "Warning", "Error"]
        for state in states {
            let menuItem = NSMenuItem(
                title: "Test: \(state)",
                action: #selector(debugStateSelected(_:)),
                keyEquivalent: ""
            )
            menuItem.target = self
            menuItem.representedObject = state
            menu.addItem(menuItem)
        }
        menu.popUp(positioning: nil,
                   at: NSPoint(x: 0, y: button.bounds.height + 4),
                   in: button)
    }

    @objc private func debugStateSelected(_ sender: NSMenuItem) {
        guard let state = sender.representedObject as? String else { return }
        onTestState?(state)
    }

    private func togglePopover() {
        if let pop = popover, pop.isShown {
            pop.close()
            self.popover = nil
            return
        }
        guard let button = statusItem?.button else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentSize = NSSize(width: 260, height: 260)
        pop.contentViewController = NSHostingController(
            rootView: DustPopoverView(
                memMonitor: memMonitor,
                weatherManager: weatherManager,
                eventBus: DustEventBus.shared,
                dustStatus: dustStatus,
                onEnableDust: onEnableDust,
                onDisableDust: onDisableDust,
                onStopDust: onStopDust,
                onRestartDust: onRestartDust
            )
        )
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        self.popover = pop
    }

    @objc private func handleOpenNotch() {
        popover?.close()
        self.popover = nil
    }
}
