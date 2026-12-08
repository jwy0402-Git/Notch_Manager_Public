// Phase 4D — RestorePlan: result of restore planning phase (value type, no execution logic)
import Foundation

// Phase 5D: Graded result of a completed restore — derived from plan outcome + topology match.
enum RestoreAccuracy: Equatable {
    case exact      // topology exactMatch + all applicable windows positioned + no display fallback
    case degraded   // topology degradedMatch or display fallback applied; majority succeeded
    case partial    // some windows failed but not majority; no display issues
    case failed     // aborted or majority of windows failed
}

extension RestoreAccuracy {
    static func grade(plan: RestorePlan, topologyResult: TopologyValidationResult?) -> RestoreAccuracy {
        if plan.hasAborted || plan.isMajorityFailed { return .failed }

        let anyDisplayFallback = plan.intents.contains { $0.displayFallbackApplied }
        let topologyDegraded: Bool = {
            guard let result = topologyResult else { return false }
            if case .degradedMatch = result { return true }
            return false
        }()
        if topologyDegraded || anyDisplayFallback { return .degraded }

        let applicable = plan.intents.filter { $0.status != .skipped && $0.status != .appNotInstalled }
        if applicable.allSatisfy({ $0.status == .succeeded }) { return .exact }
        return .partial
    }
}

enum RestoreAbortReason: Equatable {
    case accessibilityDenied
    case consecutiveTimeouts(count: Int)
    case userCancelled
    case schemaUnsupported(version: Int)
}

// Phase A1 — 복원 실행 중 창 단위 진행률. RestoreEngine.execute의 progressHandler로 전달된다.
struct RestoreExecutionProgress: Equatable {
    struct Entry: Equatable {
        let appName: String
        let status: RestoreIntentStatus
    }
    /// 실행 대상(시작 시점 pending) intent 수
    let totalCount: Int
    /// 처리 완료(성공/실패 포함)된 intent 수
    let completedCount: Int
    /// 현재 처리 중인 앱 이름 (완료 시 nil)
    let currentAppName: String?
    /// 처리 순서대로 누적된 결과 목록
    let entries: [Entry]
}

struct RestorePlan {
    let snapshotID: UUID
    let createdAt: Date
    var intents: [RestoreIntent]
    var abortReason: RestoreAbortReason?
    var windowCountByBundleID: [String: Int] = [:]  // Phase 4E: per-app minimum window count

    var hasAborted: Bool { abortReason != nil }

    var succeededCount: Int { intents.filter { $0.status == .succeeded }.count }

    var failedCount: Int {
        intents.filter {
            guard case .failed = $0.status else { return false }
            return true
        }.count
    }

    var skippedCount: Int { intents.filter { $0.status == .skipped }.count }

    var isMajorityFailed: Bool { !intents.isEmpty && failedCount > intents.count / 2 }

    /// 실행 대상(pending, 비최소화) intent만으로 앱별 창 개수를 다시 센다.
    /// 사용자가 선택 해제한 창이 준비 게이트의 목표치를 부풀리지 않도록, skip 마킹을
    /// 반영한 **뒤에** 호출해야 한다.
    mutating func recomputeWindowCounts() {
        var counts: [String: Int] = [:]
        for intent in intents where intent.status == .pending && !intent.isMinimized {
            counts[intent.bundleID, default: 0] += 1
        }
        windowCountByBundleID = counts
    }
}
