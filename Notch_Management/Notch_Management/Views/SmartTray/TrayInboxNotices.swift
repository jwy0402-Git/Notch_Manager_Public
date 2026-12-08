import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 수신함 안내 줄
//
// 한 줄씩만 쓴다(노치 패널 높이가 작다). 개별 파일 알림 대신 묶음 하나로 보인다.

/// 승인한 아카이브의 결과 — Finder에서 보기 · 되돌리기.
struct ArchiveBatchBanner: View {
    @ObservedObject var archive: SmartArchiveController
    let result: SmartArchiveBatchResult

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.failures.isEmpty ? DS.Color.success : DS.Color.warning)
            Text(message)
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.secondary)
                .lineLimit(1)
                .help(result.failures.joined(separator: "\n"))
            Spacer(minLength: 0)
            if let folder = result.destinations.first, !result.undone {
                Button("Finder에서 보기") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .font(DS.Typography.caption)
            }
            if !result.undone && result.moved > 0 {
                Button("되돌리기") { archive.undoLastBatch() }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .font(DS.Typography.caption)
                    .disabled(archive.isWorking)
            }
            Button { archive.dismissBatchResult() } label: { Image(systemName: "xmark").font(DS.Typography.caption) }
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.tertiary)
                .help("닫기")
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.xxs)
        .glassSurface(cornerRadius: DS.Radius.surface)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.bottom, DS.Spacing.xxs)
    }

    private var message: String {
        if result.undone {
            return result.failures.isEmpty ? "되돌렸습니다 — 원래 자리로 돌아왔습니다" : "일부만 되돌렸습니다 (\(result.failures.count)개 실패)"
        }
        let failed = result.failures.isEmpty ? "" : " · \(result.failures.count)개 실패"
        return "\(result.moved)개를 아카이브로 옮겼습니다\(failed)"
    }
}

/// 7·14·30일 미정리 알림 — 묶음 하나, Snooze.
struct RetentionBanner: View {
    @ObservedObject var archive: SmartArchiveController
    let summary: ArchiveRetentionSummary
    let onReview: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: summary.tier >= .warning ? "clock.badge.exclamationmark" : "clock")
                .foregroundStyle(summary.tier >= .warning ? DS.Color.warning : DS.Color.secondary)
            Text("\(summary.tier.label) · \(summary.pendingCount)개 · \(ByteCountFormatter.string(fromByteCount: summary.pendingBytes, countStyle: .file)) · 가장 오래된 파일 \(summary.oldestDays)일")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.secondary)
                .lineLimit(1)
                .help(summary.oldestFileName.map { "가장 오래된 파일: \($0)" } ?? "")
            Spacer(minLength: 0)
            Button("정리하기", action: onReview)
                .buttonStyle(GlassNavChipStyle(isSelected: false))
                .font(DS.Typography.caption)
            Menu("나중에") {
                Button("내일 다시 알림") { archive.snoozeRetention(days: 1) }
                Button("7일 뒤 다시 알림") { archive.snoozeRetention(days: 7) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(DS.Typography.caption)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.xxs)
        .glassSurface(cornerRadius: DS.Radius.surface)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.bottom, DS.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }
}

/// 정리 제안 요약 — 검토 화면을 연다. 분석 중이면 남은 개수를 함께 보인다.
struct ArchiveSuggestionStrip: View {
    @ObservedObject var archive: SmartArchiveController
    let onReview: () -> Void

    private var actionable: [ArchiveProposal] { archive.proposals.filter { $0.kind != .duplicate } }

    var body: some View {
        if !archive.proposals.isEmpty || archive.analysisRemaining > 0 {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(DS.Color.accent)
                Text(summary)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if archive.analysisRemaining > 0 {
                    ProgressView().controlSize(.small)
                    Text("분석 \(archive.analysisRemaining)")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                        .monospacedDigit()
                }
                if !archive.proposals.isEmpty {
                    Button("검토…", action: onReview)
                        .buttonStyle(GlassNavChipStyle(isSelected: true))
                        .font(DS.Typography.caption)
                }
            }
            .padding(.horizontal, DS.Spacing.m)
            .padding(.vertical, DS.Spacing.xxs)
            .glassSurface(cornerRadius: DS.Radius.surface)
            .padding(.horizontal, DS.Spacing.l)
            .padding(.bottom, DS.Spacing.xxs)
        }
    }

    private var summary: String {
        guard let top = actionable.first ?? archive.proposals.first else { return "새로 받은 파일을 분석하고 있습니다" }
        let files = archive.proposals.reduce(0) { $0 + $1.items.count }
        let more = archive.proposals.count > 1 ? " 외 \(archive.proposals.count - 1)건" : ""
        return "정리 제안 \(archive.proposals.count)건 · \(files)개 — \(top.title)\(more)"
    }
}
