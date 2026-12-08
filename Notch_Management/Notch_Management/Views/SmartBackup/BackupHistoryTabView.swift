import SwiftUI

// MARK: - 기록 탭(지시서 §14.6) — 작업 기록(백업·복원·정리·검사, 중단·일부 완료 표시) · 최근 저장매체 · 이전 검사 폴더 다시 선택

struct BackupHistoryTabView: View {
    @ObservedObject var backup: SmartBackupController
    let onRescan: (URL) -> Void
    @State private var kind: KindFilter = .all

    enum KindFilter: String, CaseIterable, Hashable {
        case all, backup, restore, cleanup, audit
        var label: String {
            switch self {
            case .all: return "전체"
            case .backup: return "백업"
            case .restore: return "복원"
            case .cleanup: return "정리"
            case .audit: return "검사"
            }
        }
        var sessionKind: BackupSessionKind? { BackupSessionKind(rawValue: rawValue) }
    }

    private var sessions: [BackupSessionRecord] {
        guard let k = kind.sessionKind else { return backup.sessions }
        return backup.sessions.filter { $0.kind == k }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                SmartBackupCard(title: "작업 기록", icon: "clock.arrow.circlepath",
                                trailing: AnyView(SegmentedPicker(selection: $kind, options: KindFilter.allCases, isCompact: true) { AnyView(Text($0.label)) })) {
                    if sessions.isEmpty { Text("기록이 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        ForEach(sessions) { sessionRow($0) }
                    }
                }
                HStack(alignment: .top, spacing: DS.Spacing.m) {
                    SmartBackupCard(title: "최근 저장매체", icon: "externaldrive") {
                        if backup.destinations.isEmpty { Text("저장한 백업 위치가 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
                        ForEach(backup.destinations) { SmartBackupDestinationRow(status: $0, selected: $0.id == backup.selectedDestinationID) }
                    }
                    .frame(maxWidth: .infinity)
                    SmartBackupCard(title: "이전 검사 폴더", icon: "folder") {
                        let folders = scanFolders
                        if folders.isEmpty { Text("검사 기록이 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
                        ForEach(folders, id: \.record.id) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.record.rootPath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                                    Text("\(SmartBackupFormat.date(entry.record.startedAt)) · \(entry.record.managed ? "관리형" : "관리 안 됨") · \(SmartBackupFormat.state(entry.record.state))")
                                        .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                                }
                                Spacer()
                                Button("다시 선택") { onRescan(URL(fileURLWithPath: entry.record.rootPath, isDirectory: true)) }
                                    .font(DS.Typography.caption)
                                    .disabled(!entry.exists)
                                    .help(entry.exists ? "분석 탭에서 이 폴더를 다시 검사합니다" : "폴더가 없습니다(매체 분리)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, DS.Spacing.xs)
        }
        .onAppear { backup.reloadRecords() }
    }

    private var scanFolders: [(record: BackupScanRecord, exists: Bool)] {
        var seen = Set<String>()
        return backup.scans.filter { seen.insert($0.rootPath).inserted }.prefix(12).map { ($0, FileManager.default.fileExists(atPath: $0.rootPath)) }
    }

    private func sessionRow(_ s: BackupSessionRecord) -> some View {
        HStack(alignment: .top, spacing: DS.Spacing.s) {
            Image(systemName: icon(s.kind)).foregroundStyle(DS.Color.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: DS.Spacing.xs) {
                    Text(SmartBackupFormat.sessionKind(s.kind)).font(DS.Typography.captionSemibold)
                    Text(SmartBackupFormat.date(s.startedAt)).font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                    if let seq = s.generationSequence { SmartBackupBadge(text: "세대 #\(seq)") }
                    if let name = s.profileSnapshot?.name ?? s.summary["source"] { Text(name).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1) }
                }
                Text(detail(s)).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
                if let error = s.error { Text(error).font(DS.Typography.caption).foregroundStyle(DS.Color.warning).lineLimit(3) }
            }
            Spacer(minLength: DS.Spacing.s)
            SmartBackupStateBadge(state: s.state)
        }
        .padding(.vertical, 2)
    }

    private func detail(_ s: BackupSessionRecord) -> String {
        switch s.kind {
        case .backup:
            return "전체 \(s.itemsTotal) · 복사 \(s.itemsCopied) · 재사용 \(s.itemsReused) · 검증 \(s.itemsVerified) · 실패 \(s.itemsFailed) · 기록 \(SmartBackupFormat.bytes(s.bytesWritten))"
        case .restore:
            return "복원 \(s.itemsCopied)/\(s.itemsTotal) · 실패 \(s.itemsFailed) · \(SmartBackupFormat.bytes(s.bytesWritten))" + (s.summary["restoreRoot"].map { " · \($0)" } ?? "")
        case .cleanup:
            return "휴지통 \(s.itemsCopied)/\(s.itemsTotal) · 실패 \(s.itemsFailed) · 논리 \(SmartBackupFormat.bytes(s.bytesWritten))" + (s.summary["root"].map { " · \($0)" } ?? "")
        case .audit:
            return "파일 \(s.itemsTotal) · 중복 그룹 \(s.summary["duplicateGroups"] ?? "—") · 안전 후보 \(s.summary["safeCandidates"] ?? "—")" + (s.summary["root"].map { " · \($0)" } ?? "")
        }
    }

    private func icon(_ kind: BackupSessionKind) -> String {
        switch kind {
        case .backup: return "externaldrive.badge.plus"
        case .restore: return "arrow.uturn.backward.circle"
        case .cleanup: return "trash"
        case .audit: return "doc.text.magnifyingglass"
        }
    }
}
