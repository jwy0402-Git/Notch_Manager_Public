import AppKit
import SwiftUI
import Combine

enum CodingQuotaPopoverPreferences {
    static let autoCloseDelayKey = "codingQuotaAutoCloseDelay"
    static let defaultDelay: Double = 15
    static let allowedDelay = 3.0...60.0

    static func normalizedDelay(_ value: Double?) -> Double {
        let delay = value ?? defaultDelay
        return min(max(delay, allowedDelay.lowerBound), allowedDelay.upperBound)
    }

    static func storedDelay(in defaults: UserDefaults = .standard) -> Double {
        let value = (defaults.object(forKey: autoCloseDelayKey) as? NSNumber)?.doubleValue
        return normalizedDelay(value)
    }
}

enum CodingQuotaAutoClosePolicy {
    static func shouldSchedule(isPopoverShown: Bool, isPointerInside: Bool) -> Bool {
        isPopoverShown && !isPointerInside
    }
}

enum CodingQuotaIconMetrics {
    static func minimumRemaining(
        in snapshot: MenubarQuotaSnapshot?,
        weekly: Bool
    ) -> Double? {
        guard let snapshot else { return nil }
        let windows = CodingProvider.allCases.flatMap { provider -> [MenubarQuotaWindow] in
            let quota = snapshot.quota(for: provider)
            if !weekly {
                return [quota.fiveHour].compactMap { $0 }
            }
            return [quota.sevenDay].compactMap { $0 } + quota.additionalWindows.map(\.window)
        }
        let fresh = windows.filter { $0.stale != true }
        let preferred = fresh.isEmpty ? windows : fresh
        return preferred.compactMap(\.canonicalRemainingPercent).min()
    }
}

// MARK: - CodingQuotaStatusManager
//
// 메뉴바 Coding Quota 아이콘과 팝오버를 관리한다. 데이터 수집/갱신 정책은
// CodingQuotaRefreshCoordinator가 전담하고, 여기서는 그 상태를 아이콘에 반영만 한다.

@MainActor
final class CodingQuotaStatusManager: NSObject, ObservableObject {

    let coordinator: CodingQuotaRefreshCoordinator

    private var statusItem: NSStatusItem?
    private var autoCloseTimer: Timer?
    private var popover: NSPopover?
    private var isPointerInsidePopover = false
    private var stateSubscription: AnyCancellable?

    init(coordinator: CodingQuotaRefreshCoordinator? = nil) {
        self.coordinator = coordinator ?? CodingQuotaRefreshCoordinator()
        super.init()
    }

    nonisolated static var defaultSnapshotURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".dust/usage/menubar-quota.json")
    }

    func install() {
        statusItem = makeStatusItem()
        stateSubscription = coordinator.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateButtons() }
        coordinator.start()
        updateButtons()
    }

    func uninstall() {
        coordinator.stop()
        stateSubscription = nil
        closePopover()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
    }

    // MARK: - Status item

    private func makeStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp])
        return item
    }

    private func updateButtons() {
        guard let button = statusItem?.button else { return }
        let snapshot = coordinator.snapshot
        let input = QuotaIconInput(
            fiveHourRemaining: CodingQuotaIconMetrics.minimumRemaining(
                in: snapshot, weekly: false
            ),
            sevenDayRemaining: CodingQuotaIconMetrics.minimumRemaining(
                in: snapshot, weekly: true
            ),
            stale: isIconStale
        )
        let img = QuotaBadgeRenderer.makeIcon(input: input)
        img.isTemplate = false
        button.image = img
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = tooltipText(snapshot: snapshot)
    }

    /// 스냅샷 자체가 없거나 Dust 수집이 멈춘 경우에만 아이콘을 흐리게 표시한다.
    private var isIconStale: Bool {
        coordinator.providerStates.values.contains {
            $0.lastError == .snapshotUnavailable || $0.lastError == .dustNotRunning
        } || coordinator.snapshot == nil
    }

    private func tooltipText(snapshot: MenubarQuotaSnapshot?) -> String {
        let suffix = isIconStale ? " (데이터 오래됨)" : ""
        let providers = CodingProvider.allCases.map { provider in
            let quota = snapshot?.quota(for: provider)
            var windows: [String] = []
            if let value = quota?.fiveHour?.canonicalRemainingPercent {
                windows.append("5h \(percentText(value))")
            }
            if let value = quota?.sevenDay?.canonicalRemainingPercent {
                windows.append("1w \(percentText(value))")
            }
            windows += quota?.additionalWindows.map {
                "\($0.label) \(percentText($0.window.canonicalRemainingPercent))"
            } ?? []
            return "\(provider.displayName) " + (windows.isEmpty ? "—" : windows.joined(separator: " · "))
        }
        return "Coding Quota · " + providers.joined(separator: " | ") + suffix
    }

    private func percentText(_ value: Double?) -> String {
        guard let value else { return "—" }
        return "\(Int(value.rounded()))%"
    }

    // MARK: - Popover

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        togglePopover(relativeTo: sender)
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if let pop = popover, pop.isShown {
            closePopover()
            return
        }
        coordinator.menuOpened()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentSize = NSSize(width: 340, height: 520)
        pop.contentViewController = NSHostingController(
            rootView: CodingQuotaPopoverView(manager: self, coordinator: coordinator)
        )
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = pop
        isPointerInsidePopover = false
        updateAutoCloseTimer()
    }

    func setPopoverPointerInside(_ isInside: Bool) {
        guard isPointerInsidePopover != isInside else { return }
        isPointerInsidePopover = isInside
        updateAutoCloseTimer()
    }

    private func updateAutoCloseTimer() {
        let shouldSchedule = CodingQuotaAutoClosePolicy.shouldSchedule(
            isPopoverShown: popover?.isShown == true,
            isPointerInside: isPointerInsidePopover
        )
        if shouldSchedule {
            scheduleAutoClose()
        } else {
            cancelAutoClose()
        }
    }

    private func scheduleAutoClose() {
        cancelAutoClose()
        let timer = Timer(timeInterval: CodingQuotaPopoverPreferences.storedDelay(),
                          target: self,
                          selector: #selector(autoClosePopover),
                          userInfo: nil,
                          repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        autoCloseTimer = timer
    }

    private func cancelAutoClose() {
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
    }

    @objc private func autoClosePopover() {
        guard !isPointerInsidePopover else {
            cancelAutoClose()
            return
        }
        closePopover()
    }

    private func closePopover() {
        cancelAutoClose()
        popover?.close()
        popover = nil
        isPointerInsidePopover = false
    }
}
