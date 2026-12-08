import SwiftUI

// MARK: - Smart Backup 창 — [백업 · 분석 · 관리 · 복원 · 기록] (지시서 §14)
//
// 선반(File Tray)의 백업 영역에서 여는 독립 창. 위에서부터: 탭 · 진행 중 작업(취소) · 알림/오류 · 탭 내용.

struct SmartBackupWindowView: View {
    @ObservedObject var backup: SmartBackupController
    @ObservedObject var archive: SmartArchiveController
    var onClose: (() -> Void)?
    @State private var tab: SmartBackupTab

    init(backup: SmartBackupController, archive: SmartArchiveController, initialTab: SmartBackupTab, onClose: (() -> Void)? = nil) {
        self.backup = backup
        self.archive = archive
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            header
            if let job = backup.job {
                SmartBackupJobBar(job: job) { backup.cancelJob() }
            } else if let outcome = backup.lastOutcome, let message = outcome.message {
                SmartBackupNotice(text: "\(outcome.kind.label) · \(SmartBackupFormat.state(outcome.state)) — \(message)",
                                  icon: outcome.state == .completed || outcome.state == .ready ? "checkmark.circle" : "exclamationmark.circle",
                                  color: outcome.state == .completed || outcome.state == .ready ? DS.Color.success : DS.Color.warning)
            }
            if let notice = backup.notice {
                HStack(alignment: .top) {
                    SmartBackupNotice(text: notice, icon: "arrow.triangle.2.circlepath", color: DS.Color.accent)
                    Button { backup.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(DS.Color.tertiary)
                }
            }
            ErrorBannerView(message: $backup.lastError, autoDismissSeconds: 8)
            Divider()
            if !backup.isAvailable {
                EmptyStateView(icon: "externaldrive.badge.xmark", title: "Smart Backup을 쓸 수 없습니다",
                               subtitle: "파일 기록 저장소가 열리지 않았습니다 — 선반 기본 기능은 그대로 동작합니다.")
            } else {
                content
            }
        }
        .padding(DS.Spacing.l)
        .frame(minWidth: 640, idealWidth: 940, maxWidth: .infinity, minHeight: 480, idealHeight: 760, maxHeight: .infinity, alignment: .top)
        .onAppear { applyRequestedTab() }
        .onChange(of: backup.requestedTab) { _ in applyRequestedTab() }
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: "externaldrive.fill.badge.timemachine").font(.system(size: 18)).foregroundStyle(DS.Color.accent)
            Text("Smart Backup").font(DS.Typography.labelLarge)
            SegmentedPicker(selection: $tab, options: SmartBackupTab.allCases) { option in
                AnyView(Label(option.label, systemImage: option.icon))
            }
            .frame(maxWidth: 520)
            Spacer(minLength: 0)
            if let onClose { Button("닫기", action: onClose).keyboardShortcut(.cancelAction) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .backup: BackupTabView(backup: backup, archive: archive)
        case .analyze: AnalyzeTabView(backup: backup) { tab = .manage }
        case .manage: ManageTabView(backup: backup) { tab = .analyze }
        case .restore: RestoreTabView(backup: backup)
        case .history: BackupHistoryTabView(backup: backup) { folder in
            backup.scanFolder = folder
            tab = .analyze
        }
        }
    }

    private func applyRequestedTab() {
        if let requested = backup.requestedTab {
            tab = requested
            backup.requestedTab = nil
        }
    }
}
