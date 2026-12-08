import SwiftUI

// Phase C5: WorkspaceRestoreView 분리 — completed 단계 (복원 결과) + UI 전용 표시 확장.

// MARK: - Restore result (completed phase)

struct RestoreResultView: View {
    @ObservedObject var vm: RestoreViewModel
    let plan: RestorePlan

    var body: some View {
        VStack(spacing: 0) {
            resultHeader
            Divider().overlay(DS.Color.divider)
            accuracyBadgeRow
            resultCountRow
            if let reason = plan.abortReason {
                abortReasonRow(reason)
            }
            Divider().overlay(DS.Color.divider)
            failedIntentList
            Spacer()
            resetFooter
        }
    }

    private var resultHeader: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: plan.failedCount == 0 && !plan.hasAborted
                  ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(plan.failedCount == 0 && !plan.hasAborted
                                 ? DS.Color.success : DS.Color.warning)
                .font(.system(size: 16))
            Text(plan.hasAborted ? "복원 중단됨" : "복원 완료")
                .font(DS.Typography.labelMedium)
                .foregroundStyle(DS.Color.primary)
            Spacer()
        }
        .padding(.horizontal, DS.Spacing.xl)
        .frame(height: 44)
    }

    // Phase 5D: accuracy grading badge
    private var accuracyBadgeRow: some View {
        let accuracy = vm.gradeAccuracy(for: plan)
        return VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: accuracy.badgeSymbol)
                        .font(DS.Typography.captionSemibold)
                    Text(accuracy.badgeLabel)
                        .font(DS.Typography.labelMicro)
                }
                .foregroundStyle(accuracy.badgeColor)
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.xxs)
                .background(
                    Capsule().fill(accuracy.badgeColor.opacity(0.14))
                )
                Spacer()
            }
            if let reason = topologyDegradedText {
                Text(reason)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .padding(.horizontal, DS.Spacing.xxs)
            }
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.xs)
    }

    private var topologyDegradedText: String? {
        guard case .degradedMatch(_, let missing) = vm.topologyResult else { return nil }
        let virtualCount  = missing.filter { $0.isPhysical == false }.count
        let physicalCount = missing.count - virtualCount
        var parts: [String] = []
        if physicalCount > 0 { parts.append("외부 모니터 \(physicalCount)개") }
        if virtualCount  > 0 { parts.append("Sidecar/AirPlay \(virtualCount)개") }
        let detail = parts.isEmpty ? "디스플레이 \(missing.count)개" : parts.joined(separator: " + ")
        return "\(detail) 미연결 상태로 복원됨"
    }

    private var resultCountRow: some View {
        HStack(spacing: DS.Spacing.xxl) {
            resultBadge(count: plan.succeededCount, label: "완료", color: DS.Color.success)
            resultBadge(count: plan.failedCount,    label: "실패", color: DS.Color.destructive)
            resultBadge(count: plan.skippedCount,   label: "건너뜀", color: DS.Color.tertiary)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.m)
    }

    private func resultBadge(count: Int, label: String, color: SwiftUI.Color) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(DS.Typography.numericDisplay)
                .foregroundStyle(color)
            Text(label)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.tertiary)
        }
    }

    private func abortReasonRow(_ reason: RestoreAbortReason) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "xmark.circle").foregroundStyle(DS.Color.destructive)
            Text(reason.displayText)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.destructive)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.vertical, DS.Spacing.xs)
    }

    // Phase A6: 실패 intent를 먼저, 성공 intent를 뒤에 — 성공 행에는 매칭 신뢰도 배지 표시
    private var failedIntentList: some View {
        let processed = plan.intents.filter { $0.status != .pending && $0.status != .skipped }
        let sorted = processed.sorted { a, b in
            (a.status == .succeeded ? 1 : 0) < (b.status == .succeeded ? 1 : 0)
        }
        return Group {
            if !sorted.isEmpty {
                ScrollView {
                    LazyVStack(spacing: DS.Spacing.xxs) {
                        ForEach(sorted.indices, id: \.self) { i in
                            IntentResultRow(intent: sorted[i])
                        }
                    }
                    .padding(.horizontal, DS.Spacing.m)
                    .padding(.vertical, DS.Spacing.xs)
                }
            }
        }
    }

    private var resetFooter: some View {
        Button {
            vm.reset()
        } label: {
            Text("목록으로")
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.accent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, DS.Spacing.s)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Spacing.xl)
        .padding(.bottom, DS.Spacing.m)
    }
}

// MARK: - Intent result row

struct IntentResultRow: View {
    let intent: RestoreIntent

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
                .font(DS.Typography.labelMicro)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(intent.appName)
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(DS.Color.primary)
                    .lineLimit(1)
                // Phase A6: 실패 시 사용자가 원인을 알 수 있는 부가 설명
                if let detail = failureDetail {
                    Text(detail)
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer()

            // Phase A6: 성공 시 매칭 신뢰도 배지 — 제목 일치는 확실, 위치 추정은 참고용
            if intent.status == .succeeded, let badge = matchBadge {
                Text(badge)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .padding(.horizontal, DS.Spacing.xs)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(DS.Color.surfaceSecondary))
            }

            Text(intent.status.summaryText)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, DS.Spacing.s)
        .padding(.vertical, DS.Spacing.xxs)
    }

    private var failureDetail: String? {
        switch intent.status {
        case .appNotInstalled:       return "앱이 설치되어 있지 않습니다"
        case .windowNotCreated:      return "앱이 실행되었으나 창이 나타나지 않았습니다"
        case .windowNotFound:        return "일치하는 창을 찾을 수 없습니다"
        case .minimizedUnresolvable: return "창 위치는 복원됐으나 최소화 상태 복원에 실패했습니다"
        case .failed(.positioningFailed): return "창 위치 조정에 실패했습니다"
        case .failed(.appLaunchFailed):   return "앱 실행에 실패했습니다"
        default: return nil
        }
    }

    private var matchBadge: String? {
        switch intent.matchReason {
        case .exactTitleNonMinimized, .exactTitle: return "제목 일치"
        case .frameFallback:                       return "위치 추정"
        case .firstWindow:                         return "첫 창 사용"
        case nil:                                  return nil
        }
    }

    private var statusIcon: String {
        switch intent.status {
        case .succeeded: return "checkmark.circle.fill"
        case .appNotInstalled: return "app.badge.questionmark"
        case .windowNotCreated: return "clock.badge.exclamationmark"
        case .userInterrupted: return "stop.circle"
        default: return "xmark.circle.fill"
        }
    }

    private var statusColor: SwiftUI.Color {
        switch intent.status {
        case .succeeded:       return DS.Color.success
        case .appNotInstalled: return DS.Color.warning
        case .userInterrupted: return DS.Color.tertiary
        default:               return DS.Color.destructive
        }
    }
}

// MARK: - RestoreAccuracy display helpers (UI-only)

extension RestoreAccuracy {
    var badgeLabel: String {
        switch self {
        case .exact:    return "정밀 복원"
        case .degraded: return "호환 복원"
        case .partial:  return "부분 복원"
        case .failed:   return "복원 실패"
        }
    }

    var badgeSymbol: String {
        switch self {
        case .exact:    return "checkmark.seal.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .partial:  return "minus.circle.fill"
        case .failed:   return "xmark.circle.fill"
        }
    }

    var badgeColor: SwiftUI.Color {
        switch self {
        case .exact:    return DS.Color.success
        case .degraded: return DS.Color.warning
        case .partial:  return Color.orange
        case .failed:   return DS.Color.destructive
        }
    }
}

// MARK: - Display text extensions (UI-only, not model logic)

extension RestoreIntentStatus {
    var summaryText: String {
        switch self {
        case .pending:               return "대기 중"
        case .skipped:               return "건너뜀"
        case .succeeded:             return "완료"
        case .appNotInstalled:       return "앱 없음"
        case .launchTimeout:         return "실행 타임아웃"
        case .windowNotCreated:      return "창 없음"
        case .windowNotFound:        return "창 찾기 실패"
        case .minimizedUnresolvable: return "최소화 해제 불가"
        case .accessibilityDenied:   return "접근성 거부됨"
        case .schemaUnsupported:     return "스키마 오류"
        case .userInterrupted:       return "사용자 중단"
        case .failed(let r):         return r.displayText
        }
    }
}

extension RestoreFailureReason {
    var displayText: String {
        switch self {
        case .positioningFailed:  return "창 위치 조정 실패"
        case .unminimizeFailed:   return "최소화 해제 실패"
        case .axPermissionDenied: return "접근성 권한 없음"
        case .appLaunchFailed:    return "앱 실행 실패"
        }
    }
}

extension RestoreAbortReason {
    var displayText: String {
        switch self {
        case .accessibilityDenied:        return "접근성 권한 없음"
        case .consecutiveTimeouts(let n): return "타임아웃 누적 \(n)회"
        case .userCancelled:              return "사용자 취소"
        case .schemaUnsupported(let v):   return "스키마 버전 v\(v) 지원 안 됨"
        }
    }
}
