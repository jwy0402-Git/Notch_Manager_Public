// Phase 4D — RestoreEngine: snapshot → RestorePlan (planning) + sequential restore execution.
// makePlan: pure planning, no AX writes. execute: launch → wait → position per intent.
//
// 바깥 세계에 닿는 지점(앱 실행, 창 준비 대기, 창 매칭, 창 이동, 권한 안내)은
// RestoreEnvironment 뒤로 분리했다(`RestoreBoundaries.swift`). 여기 남은 것은
// 순서와 판정이다 — 무엇을 먼저 하고, 언제 멈추고, 실패를 어떤 상태로 기록하는가.
// static 함수 모음이므로 인스턴스로 바꾸지 않고 기본값 있는 파라미터로 주입한다.
import AppKit

struct RestoreEngine {

    // MARK: - Planning (Step 2)

    static func makePlan(
        from snapshot: WorkspaceSnapshot,
        screens: [NSScreen] = NSScreen.screens,
        env: RestoreEnvironment = .system
    ) -> RestorePlan {
        print("[Restore] Planning from snapshot \(snapshot.id), \(snapshot.apps.count) windows")
        guard snapshot.schemaVersion >= 1 else {
            print("[Restore] Unsupported schema v\(snapshot.schemaVersion) — aborting plan")
            var plan = RestorePlan(snapshotID: snapshot.id, createdAt: Date(), intents: [])
            plan.abortReason = .schemaUnsupported(version: snapshot.schemaVersion)
            return plan
        }
        // 캡처 필터가 강화되기 전에 저장된 스냅샷에는 Finder desktop canvas와 이 앱 자신의
        // 노치 패널이 섞여 있다. 복원 대상이 아니므로 계획 단계에서 아예 제외한다 —
        // intent로 남기면 미리보기 개수와 "건너뜀" 집계가 사용자가 본 적 없는 창을 센다.
        let restorable = snapshot.apps.filter { isRestorable($0, screens: screens) }
        let dropped = snapshot.apps.count - restorable.count
        if dropped > 0 { print("[Restore] Dropped \(dropped) non-restorable window(s) from plan") }
        let intents = restorable.map { makeIntent(from: $0, screens: screens, launcher: env.launcher) }
        let notInstalled = intents.filter { $0.status == .appNotInstalled }.count
        let fallbackCount = intents.filter { $0.displayFallbackApplied }.count
        print("[Restore] Plan complete: \(intents.count) intents, \(notInstalled) not installed, \(fallbackCount) display fallback")
        var plan = RestorePlan(snapshotID: snapshot.id, createdAt: Date(), intents: intents)
        plan.recomputeWindowCounts()
        return plan
    }

    // MARK: - Execution (Step 3)

    /// Executes restore intents sequentially: launch → AX window wait → position → minimize 복원.
    /// Phase A1: progressHandler로 창 단위 진행률 보고. Phase A2: Task 취소 시 잔여 intent를
    /// .userInterrupted로 마킹하고 중단. Requires Accessibility permission. Partial failure is allowed.
    static func execute(
        _ plan: RestorePlan,
        config: AppReadinessConfig = .default,
        env: RestoreEnvironment,
        progressHandler: ((RestoreExecutionProgress) -> Void)? = nil
    ) async -> RestorePlan {
        guard env.windows.isAccessibilityGranted() else {
            let report = RestoreDiagnostics.run(plan: plan, snapshotLoaded: true)
            RestoreDiagnostics.log(report)
            await env.alerts.presentAccessibilityRequired()
            return abortAllPending(plan, reason: .accessibilityDenied)
        }
        var plan = plan
        var sessions: [String: WindowMatching] = [:]
        // 준비 대기는 앱 단위로 한 번만 수행한다. 창 단위로 반복하면 다중 창 앱 하나가
        // 타임아웃 예산을 통째로 소진해 남은 복원 전체가 skip된다.
        var readinessByBundleID: [String: AppReadinessResult] = [:]
        var timedOutBundleIDs: [String] = []
        let totalCount = plan.intents.filter { $0.status == .pending }.count
        var completedCount = 0
        print("[Restore] Execute starting: \(totalCount) pending intents")

        func report(currentIndex: Int?) {
            guard let handler = progressHandler else { return }
            handler(makeProgress(plan: plan, totalCount: totalCount,
                                 completedCount: completedCount, currentIndex: currentIndex))
        }

        for index in plan.intents.indices {
            guard plan.intents[index].status == .pending else { continue }

            if Task.isCancelled {
                plan = markRemainingInterrupted(plan, from: index)
                plan.abortReason = .userCancelled
                print("[Restore] Execute cancelled by user at intent \(index)")
                break
            }
            report(currentIndex: index)

            let intent = plan.intents[index]
            if await env.launcher.launchIfNeeded(bundleID: intent.bundleID) == false {
                plan.intents[index].status = .failed(.appLaunchFailed)
                completedCount += 1
                report(currentIndex: nil)
                continue
            }

            // 스냅샷의 창 개수는 도달하면 좋은 목표일 뿐, 하드 게이트는 창 1개다.
            // 앱은 저장 당시의 창 개수를 스스로 복구하지 않으므로 이를 전제조건으로 삼으면
            // 다중 창 앱이 영구 타임아웃된다.
            let readiness: AppReadinessResult
            var newlyTimedOut = false
            if let cached = readinessByBundleID[intent.bundleID] {
                readiness = cached
            } else {
                let perAppConfig = AppReadinessConfig(
                    launchTimeoutSeconds:      config.launchTimeoutSeconds,
                    windowPollIntervalSeconds: config.windowPollIntervalSeconds,
                    maxWindowPollingAttempts:  config.maxWindowPollingAttempts,
                    minWindowCount:            1,
                    targetWindowCount:         max(1, plan.windowCountByBundleID[intent.bundleID] ?? 1),
                    maxTotalTimeouts:          config.maxTotalTimeouts
                )
                readiness = await env.readiness.waitForWindow(
                    bundleID: intent.bundleID, config: perAppConfig
                )
                readinessByBundleID[intent.bundleID] = readiness
                if readiness == .timedOut {
                    timedOutBundleIDs.append(intent.bundleID)
                    newlyTimedOut = true
                }
            }

            if Task.isCancelled {
                plan = markRemainingInterrupted(plan, from: index)
                plan.abortReason = .userCancelled
                print("[Restore] Execute cancelled during readiness wait [\(intent.bundleID)]")
                break
            }

            switch readiness {
            case .accessibilityDenied:
                plan.intents[index].status = .accessibilityDenied
                plan = skipRemaining(plan, from: index + 1)
                plan.abortReason = .accessibilityDenied
                completedCount += 1
                report(currentIndex: nil)
                return plan

            case .timedOut:
                plan.intents[index].status = .windowNotCreated
                completedCount += 1
                // Phase A5: 누적 상한. 예산은 **앱 단위**로 소진된다 — 다중 창 앱 하나가
                // 창 개수만큼 예산을 태워 남은 복원 전체를 막던 회귀를 방지한다.
                let consumed = timeoutBudgetConsumed(byTimedOutBundleIDs: timedOutBundleIDs)
                if newlyTimedOut && consumed >= config.maxTotalTimeouts {
                    plan = skipRemaining(plan, from: index + 1)
                    plan.abortReason = .consecutiveTimeouts(count: consumed)
                    report(currentIndex: nil)
                    print("[Restore] Aborting: \(consumed) app(s) timed out")
                    return plan
                }
                report(currentIndex: nil)

            case .ready:
                if sessions[intent.bundleID] == nil {
                    sessions[intent.bundleID] = env.makeMatcher(intent.bundleID)
                }
                let matchResult = sessions[intent.bundleID]?.nextMatch(
                    preferring: intent.windowTitle, atIndex: intent.windowIndex
                )
                if let (element, _, reason) = matchResult {
                    plan.intents[index].windowFound = true
                    plan.intents[index].matchReason = reason
                    plan.intents[index].status = await positionAndRestoreMinimize(
                        element: element, intent: intent, reason: reason, windows: env.windows
                    )
                } else {
                    plan.intents[index].status = .windowNotFound
                    print("[Restore] No unconsumed window for [\(intent.bundleID)] idx=\(intent.windowIndex)")
                }
                completedCount += 1
                report(currentIndex: nil)
            }
        }

        print("[Restore] Execute complete: \(plan.succeededCount) succeeded, \(plan.failedCount) failed, \(plan.skippedCount) skipped")
        report(currentIndex: nil)
        return plan
    }

    // MARK: - Private — Execution helpers

    /// Phase A3+A4 — 최소화 해제 → 위치 적용(검증 포함) → 필요 시 재최소화.
    private static func positionAndRestoreMinimize(
        element: AXUIElement, intent: RestoreIntent, reason: RestoreMatchReason,
        windows service: WindowPositioning
    ) async -> RestoreIntentStatus {
        let f = intent.resolvedFrame
        let frame = CGRect(x: f.x, y: f.y, width: f.width, height: f.height)
        print("[Restore] Positioning [\(intent.bundleID)] title='\(intent.windowTitle ?? "")' reason=\(reason)")

        // 최소화된 창은 AX position 쓰기가 무시될 수 있으므로 먼저 해제한다.
        if service.isWindowMinimized(element) {
            _ = service.setMinimized(element, minimized: false)
        }

        let result = await service.moveWindowValidated(element, to: frame)
        guard result.ok else {
            print("[Restore] Positioning [\(intent.bundleID)] → failed (validated=\(result.validated))")
            return .failed(.positioningFailed)
        }

        // 스냅샷 당시 최소화 상태였다면 복원
        if intent.isMinimized {
            guard service.setMinimized(element, minimized: true) else {
                print("[Restore] Re-minimize failed [\(intent.bundleID)]")
                return .minimizedUnresolvable
            }
        }
        print("[Restore] Positioning [\(intent.bundleID)] → succeeded")
        return .succeeded
    }

    /// Phase A1 — 현재 plan 상태로 진행률 스냅샷 생성. 순수 함수 (unit test 가능).
    static func makeProgress(
        plan: RestorePlan, totalCount: Int, completedCount: Int, currentIndex: Int?
    ) -> RestoreExecutionProgress {
        let entries = plan.intents
            .filter { $0.status != .pending && $0.status != .skipped }
            .map { RestoreExecutionProgress.Entry(appName: $0.appName, status: $0.status) }
        let currentName = currentIndex.flatMap { i in
            plan.intents.indices.contains(i) ? plan.intents[i].appName : nil
        }
        return RestoreExecutionProgress(
            totalCount: totalCount,
            completedCount: completedCount,
            currentAppName: currentName,
            entries: entries
        )
    }

    /// 타임아웃 예산 소진량 — 창 단위가 아니라 **앱(bundleID) 단위**로 센다.
    /// TextEdit 5창처럼 한 앱이 예산 전체를 태워 남은 복원을 skip시키는 것을 막는다.
    /// 순수 함수 (unit test 가능).
    static func timeoutBudgetConsumed(byTimedOutBundleIDs bundleIDs: [String]) -> Int {
        Set(bundleIDs).count
    }

    /// Phase A2 — 취소 시 잔여 pending intent를 .userInterrupted로 마킹. 순수 함수 (unit test 가능).
    static func markRemainingInterrupted(_ plan: RestorePlan, from startIndex: Int) -> RestorePlan {
        var plan = plan
        for i in startIndex..<plan.intents.count where plan.intents[i].status == .pending {
            plan.intents[i].status = .userInterrupted
        }
        return plan
    }

    // MARK: - Private — Planning

    /// 복원 대상 창인지 판정. 캡처 시점 필터와 동일한 규칙을 기존 스냅샷에도 적용한다.
    /// 소속 디스플레이 너비는 저장 당시 값(displayInfo)이 현재 화면 구성보다 정확하다.
    static func isRestorable(_ window: AppWindowSnapshot, screens: [NSScreen]) -> Bool {
        let displayWidth = window.displayInfo?.bounds.width
            ?? SnapshotManager.containingDisplayWidth(for: window.windowFrame,
                                                      screens: screens.map(\.proxy))
        return SnapshotManager.isCapturableWindow(
            bundleID: window.bundleID, frame: window.windowFrame,
            subrole: window.subrole, title: window.windowTitle,
            selfBundleID: Bundle.main.bundleIdentifier,
            containingDisplayWidth: displayWidth
        )
    }

    private static func makeIntent(
        from window: AppWindowSnapshot, screens: [NSScreen], launcher: AppLaunching
    ) -> RestoreIntent {
        var intent = RestoreIntent(
            bundleID:    window.bundleID,
            appName:     window.appName,
            targetFrame: window.windowFrame,
            windowTitle: window.windowTitle,
            isMinimized: window.isMinimized,
            windowIndex: window.windowIndex
        )
        let mapped = DisplayMapper.mapFrame(window.windowFrame,
                                            displayInfo: window.displayInfo,
                                            displayRelativeFrame: window.displayRelativeFrame,
                                            currentScreens: screens.map(\.proxy))
        intent.resolvedFrame = DisplayMapper.resolvedFrame(from: mapped)
        if case .safeZoneFallback  = mapped { intent.displayFallbackApplied = true }
        if case .proportionalRemap = mapped { intent.displayFallbackApplied = true }
        let installed = launcher.isInstalled(bundleID: window.bundleID)
        if !installed { intent.status = .appNotInstalled }
        print("[Restore] Intent [\(window.bundleID)] idx=\(window.windowIndex) fallback=\(intent.displayFallbackApplied) installed=\(installed)")
        return intent
    }

    // MARK: - Private — Plan 상태 전이

    private static func abortAllPending(_ plan: RestorePlan, reason: RestoreAbortReason) -> RestorePlan {
        var plan = plan
        for i in plan.intents.indices where plan.intents[i].status == .pending {
            plan.intents[i].status = .accessibilityDenied
        }
        plan.abortReason = reason
        return plan
    }

    private static func skipRemaining(_ plan: RestorePlan, from startIndex: Int) -> RestorePlan {
        var plan = plan
        for i in startIndex..<plan.intents.count where plan.intents[i].status == .pending {
            plan.intents[i].status = .skipped
        }
        return plan
    }
}
