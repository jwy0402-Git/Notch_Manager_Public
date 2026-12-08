import SwiftUI

// MARK: - Smart Backup 공통 작은 화면(진행 막대·상태 배지·대상 행·수치 행·카드)

/// 진행 중 작업 — 단계·파일/바이트 진행·현재 파일·취소.
struct SmartBackupJobBar: View {
    let job: SmartBackupJob
    var compact = false
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack(spacing: DS.Spacing.s) {
                ProgressView().controlSize(.small).scaleEffect(compact ? 0.7 : 0.85)
                Text("\(job.kind.label) · \(SmartBackupFormat.state(job.progress?.phase ?? job.state))")
                    .font(DS.Typography.captionSemibold)
                if let p = job.progress, p.filesTotal > 0 {
                    Text("\(SmartBackupFormat.count(p.filesDone))/\(SmartBackupFormat.count(p.filesTotal))개")
                        .font(DS.Typography.caption).monospacedDigit().foregroundStyle(DS.Color.secondary)
                }
                if let p = job.progress, p.bytesTotal > 0 {
                    Text("\(SmartBackupFormat.bytes(p.bytesDone)) / \(SmartBackupFormat.bytes(p.bytesTotal))")
                        .font(DS.Typography.caption).monospacedDigit().foregroundStyle(DS.Color.secondary)
                }
                Spacer(minLength: 0)
                if job.cancellable {
                    Button("취소", action: onCancel).font(DS.Typography.caption)
                        .help("지금 파일까지 정리하고 멈춥니다 — 이미 확정한 파일은 남습니다")
                }
            }
            if let fraction = job.progress?.fraction {
                ProgressView(value: fraction).progressViewStyle(.linear)
            }
            if !compact, let current = job.progress?.current ?? job.message {
                Text(current).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(DS.Spacing.s)
        .glassSurface(tintColor: DS.Color.accent.opacity(0.08), cornerRadius: DS.Radius.surface)
    }
}

struct SmartBackupStateBadge: View {
    let state: BackupJobState

    private var color: Color {
        switch state {
        case .completed: return DS.Color.success
        case .partial, .interrupted, .recoverable, .cancelled: return DS.Color.warning
        case .failed: return DS.Color.destructive
        default: return DS.Color.accent
        }
    }

    var body: some View {
        Text(SmartBackupFormat.state(state))
            .font(DS.Typography.captionSemibold)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.14)))
    }
}

struct SmartBackupBadge: View {
    let text: String
    var color: Color = DS.Color.secondary

    var body: some View {
        Text(text)
            .font(DS.Typography.captionSemibold)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.14)))
            .lineLimit(1)
    }
}

/// 정리 안전 분류 배지 — "중복 발견"(확인 필요)과 "안전 후보"를 다른 색으로.
struct SmartBackupSafetyBadge: View {
    let safety: CleanupSafety

    var body: some View {
        SmartBackupBadge(text: SmartBackupFormat.safety(safety), color: Self.color(safety))
    }

    static func color(_ s: CleanupSafety) -> Color {
        switch s {
        case .safeCandidate: return DS.Color.success
        case .preserveCollectionStructure, .preserveBackupGeneration: return DS.Color.accent
        case .requiresReview: return DS.Color.warning
        case .unverified: return DS.Color.destructive
        case .notDuplicate: return DS.Color.tertiary
        }
    }
}

/// 백업 위치 한 줄 — 이름·연결 상태·파일 시스템·남은 공간·볼륨 변경 경고.
struct SmartBackupDestinationRow: View {
    let status: SmartBackupDestinationStatus
    var selected = false
    var compact = false

    private var color: Color {
        switch status.check.availability {
        case .online: return status.check.volumeChanged ? DS.Color.warning : DS.Color.success
        case .offline: return DS.Color.tertiary
        default: return DS.Color.destructive
        }
    }

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: selected ? "checkmark.circle.fill" : "externaldrive")
                .foregroundStyle(selected ? DS.Color.accent : DS.Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(status.displayName).font(compact ? DS.Typography.caption : DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
                if !compact || status.check.volumeChanged || !status.isOnline {
                    Text(status.check.message ?? "\(status.destination.fileSystem.uppercased()) · 마지막 확인 \(SmartBackupFormat.date(status.destination.lastVerifiedAt))")
                        .font(DS.Typography.caption)
                        .foregroundStyle(status.check.volumeChanged || status.check.availability == .identityMismatch ? DS.Color.warning : DS.Color.tertiary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            SmartBackupBadge(text: SmartBackupFormat.availability(status.check.availability), color: color)
        }
        .contentShape(Rectangle())
    }
}

/// 이름 — 값 한 줄(수치 표).
struct SmartBackupStatRow: View {
    let label: String
    let value: String
    var note: String? = nil
    var emphasized = false
    var color: Color? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
            Text(label).font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
            Spacer(minLength: DS.Spacing.s)
            if let note { Text(note).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1) }
            Text(value)
                .font(emphasized ? DS.Typography.captionSemibold : DS.Typography.caption)
                .foregroundStyle(color ?? DS.Color.primary)
                .monospacedDigit()
        }
    }
}

/// 제목이 있는 카드.
struct SmartBackupCard<Content: View>: View {
    let title: String
    var icon: String? = nil
    var trailing: AnyView? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(spacing: DS.Spacing.xs) {
                if let icon { Image(systemName: icon).foregroundStyle(DS.Color.secondary) }
                Text(title).font(DS.Typography.sectionHeader)
                Spacer(minLength: 0)
                if let trailing { trailing }
            }
            content()
        }
        .padding(DS.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: DS.Radius.card)
    }
}

/// 알림 줄(정보·경고).
struct SmartBackupNotice: View {
    let text: String
    var icon = "info.circle"
    var color: Color = DS.Color.secondary

    var body: some View {
        HStack(alignment: .top, spacing: DS.Spacing.xs) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(DS.Typography.caption).foregroundStyle(DS.Color.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
