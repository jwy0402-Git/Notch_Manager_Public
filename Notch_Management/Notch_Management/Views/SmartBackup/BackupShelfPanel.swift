import SwiftUI

// MARK: - 선반 안의 백업 영역(TrayMode.backup) — 노치 패널은 작게
//
// 백업 위치 연결 상태 · 마지막 백업 · 진행 중 작업 · [선택 항목 백업] [Smart Backup 열기]. 전체 흐름은 독립 창에서.

struct BackupShelfPanel: View {
    @ObservedObject var backup: SmartBackupController
    @ObservedObject var archive: SmartArchiveController
    /// 수신함에서 고른 파일(선택 항목 백업).
    let selectedURLs: [URL]

    private var lastBackup: BackupSessionRecord? { backup.sessions.first { $0.kind == .backup } }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if !backup.isAvailable {
                EmptyStateView(icon: "externaldrive.badge.xmark", title: "Smart Backup을 쓸 수 없습니다",
                               subtitle: "파일 기록 저장소가 열리지 않았습니다.")
            } else {
                if let job = backup.job { SmartBackupJobBar(job: job, compact: true) { backup.cancelJob() } }
                destinationsCard
                lastBackupCard
                actions
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { backup.refreshStatus(); backup.reloadRecords() }
    }

    private var destinationsCard: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text("백업 위치").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
            if backup.destinations.isEmpty {
                Text("아직 백업 위치가 없습니다 — Smart Backup에서 외장 저장매체를 고르세요.")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            } else {
                ForEach(backup.destinations.prefix(3)) { status in
                    SmartBackupDestinationRow(status: status, selected: status.id == backup.selectedDestinationID, compact: true)
                }
                if backup.destinations.count > 3 {
                    Text("외 \(backup.destinations.count - 3)곳").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                }
            }
        }
        .padding(DS.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private var lastBackupCard: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(DS.Color.tertiary)
            if let last = lastBackup {
                VStack(alignment: .leading, spacing: 1) {
                    Text("마지막 백업 \(SmartBackupFormat.date(last.completedAt ?? last.startedAt))")
                        .font(DS.Typography.caption)
                    Text("복사 \(last.itemsCopied) · 재사용 \(last.itemsReused) · 실패 \(last.itemsFailed)")
                        .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                }
                Spacer(minLength: 0)
                SmartBackupStateBadge(state: last.state)
            } else {
                Text("백업 기록이 없습니다").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                Spacer(minLength: 0)
            }
        }
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private var actions: some View {
        HStack(spacing: DS.Spacing.s) {
            Button {
                backup.backUpTraySelection(selectedURLs)
            } label: {
                Label(selectedURLs.isEmpty ? "선택 항목 백업" : "선택 항목 백업 \(selectedURLs.count)", systemImage: "externaldrive.badge.plus")
            }
            .buttonStyle(BridgeSendButtonStyle(enabled: !selectedURLs.isEmpty))
            .disabled(selectedURLs.isEmpty)
            .help(selectedURLs.isEmpty ? "수신함에서 백업할 파일을 고르면 쓸 수 있습니다" : "고른 파일을 Smart Backup 창에서 분석·백업합니다")
            Button("Smart Backup 열기") { backup.openWindow(.backup) }
                .font(DS.Typography.caption)
            Spacer(minLength: 0)
        }
    }
}
