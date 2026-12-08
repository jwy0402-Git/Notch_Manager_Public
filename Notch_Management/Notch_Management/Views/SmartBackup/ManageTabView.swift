import SwiftUI

// MARK: - 관리 탭(지시서 §14.4·§11) — "중복 발견"과 "안전하게 정리 가능"을 다른 상태로
//
// 안전하게 정리 가능(SAFE_CANDIDATE) · 보호됨(모음 구조·세대) · 확인 필요(REQUIRES_REVIEW·확인 불가) → 선택 → 변경 미리보기(BackupCleanupPlanner)
// → 명시적 승인(개수·용량·세대·모음·휴지통 미지원·확인 불가·위험, "휴지통을 비워야 공간이 돌아옴") → 실행 → 결과(휴지통·건너뜀·공간·매니페스트·재검증).

struct ManageTabView: View {
    @ObservedObject var backup: SmartBackupController
    let onAnalyze: () -> Void
    @State private var selected: Set<String> = []
    @State private var confirm = false
    @State private var showProtected = false
    @State private var showReview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                if let audit = backup.audit {
                    header(audit)
                    candidatesCard
                    reviewCard
                    protectedCard
                    if let preview = backup.cleanupPreview { CleanupPreviewCard(preview: preview, onApprove: { confirm = true }, onDiscard: backup.discardCleanupPreview) }
                    if let outcome = backup.cleanupOutcome { CleanupOutcomeCard(outcome: outcome) }
                } else {
                    EmptyStateView(icon: "doc.text.magnifyingglass", title: "먼저 저장소를 검사하세요",
                                   subtitle: "분석 탭에서 외장 저장매체의 폴더를 검사하면 정리 후보·보호된 중복·확인 필요 항목이 여기에 나뉘어 보입니다.",
                                   actionLabel: "분석 탭으로", action: onAnalyze)
                        .frame(minHeight: 260)
                }
                verifyCard
            }
            .padding(.vertical, DS.Spacing.xs)
        }
        .onChange(of: backup.audit?.report.id) { _ in selected = [] }
        .confirmationDialog("선택한 파일을 휴지통으로 옮길까요?", isPresented: $confirm) {
            Button("휴지통으로 옮기기", role: .destructive) { backup.executeCleanup(approved: true) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private func header(_ audit: BackupAuditResult) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                Text(audit.summary.scannedRoot).font(DS.Typography.caption).foregroundStyle(DS.Color.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if backup.auditStale {
                    Button("다시 검사") { backup.startAudit(root: URL(fileURLWithPath: audit.summary.scannedRoot, isDirectory: true)) }
                        .font(DS.Typography.caption).disabled(backup.isBusy)
                }
            }
            SmartBackupNotice(text: "같은 내용이 여러 곳에 있다(중복 발견)는 사실만으로 정리하지 않습니다. 매니페스트·모음 구조·백업 세대를 확인해 안전하다고 검증된 것만 '안전하게 정리 가능'으로 보입니다. 정리는 휴지통으로만 옮깁니다(영구 삭제 없음).",
                              icon: "shield.lefthalf.filled")
        }
    }

    private var candidatesCard: some View {
        let items = backup.cleanupCandidates
        return SmartBackupCard(title: "안전하게 정리 가능 \(items.count)", icon: "checkmark.shield",
                               trailing: AnyView(SmartBackupSafetyBadge(safety: .safeCandidate))) {
            if items.isEmpty {
                Text(backup.audit?.summary.managed == true ? "안전 후보가 없습니다 — 모든 사본이 모음 구조·세대 복원에 필요합니다."
                     : "관리 안 된 폴더는 자동으로 안전 후보를 정하지 않습니다(모두 확인 필요). 아래 '확인 필요'에서 직접 고를 수 있습니다.")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            ForEach(items.prefix(500)) { candidateRow($0, selectable: true) }
            selectionBar(items)
        }
    }

    private var reviewCard: some View {
        let items = backup.reviewItems
        return SmartBackupCard(title: "확인 필요 \(items.count)", icon: "questionmark.diamond",
                               trailing: AnyView(SmartBackupSafetyBadge(safety: .requiresReview))) {
            DisclosureGroup(isExpanded: $showReview) {
                SmartBackupNotice(text: "직접 고를 수는 있지만, 미리보기가 실행 시점에 다시 확인합니다 — 검사 루트 안에 검증된 다른 사본이 남는 경우만 실행되고 한 내용의 모든 사본은 고를 수 없습니다.",
                                  icon: "exclamationmark.triangle", color: DS.Color.warning)
                ForEach(items.prefix(500)) { candidateRow($0, selectable: $0.safety == .requiresReview) }
            } label: {
                Text("검증되지 않았거나 관계를 알 수 없는 사본 — 펼쳐서 보기").font(DS.Typography.caption)
            }
        }
    }

    private var protectedCard: some View {
        let items = backup.protectedDuplicates
        return SmartBackupCard(title: "보호됨 \(items.count)", icon: "lock.shield",
                               trailing: AnyView(SmartBackupBadge(text: "정리 대상 아님", color: DS.Color.accent))) {
            DisclosureGroup(isExpanded: $showProtected) {
                ForEach(items.prefix(500)) { candidateRow($0, selectable: false) }
            } label: {
                Text("모음 구조·백업 세대 복원에 필요한 사본 — 펼쳐서 보기").font(DS.Typography.caption)
            }
        }
    }

    private func candidateRow(_ c: SmartBackupCleanupCandidate, selectable: Bool) -> some View {
        HStack(spacing: DS.Spacing.s) {
            if selectable {
                Toggle("", isOn: Binding(get: { selected.contains(c.id) }, set: { if $0 { selected.insert(c.id) } else { selected.remove(c.id) } }))
                    .toggleStyle(.checkbox).labelsHidden()
            } else {
                Image(systemName: c.keepRecommended ? "star.fill" : "lock").foregroundStyle(DS.Color.tertiary).frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(c.item.relativePath.isEmpty ? c.item.path : c.item.relativePath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                Text(c.reason).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
            }
            Spacer(minLength: DS.Spacing.s)
            Text(SmartBackupFormat.bytes(c.item.size)).font(DS.Typography.caption).monospacedDigit().foregroundStyle(DS.Color.secondary)
            SmartBackupSafetyBadge(safety: c.safety)
            Menu {
                Button("Finder에서 보기") { backup.revealInFinder([c.item.path]) }
                Button("Quick Look") { backup.quickLook(c.item.path) }
                Button("경로 복사") { backup.copyPaths([c.item.path]) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private func selectionBar(_ items: [SmartBackupCleanupCandidate]) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Text("\(selected.count)개 선택").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
            Button("안전 후보 모두 선택") { selected.formUnion(items.map(\.id)) }.font(DS.Typography.caption).disabled(items.isEmpty)
            Button("선택 해제") { selected.removeAll() }.font(DS.Typography.caption).disabled(selected.isEmpty)
            Spacer()
            Button { backup.previewCleanup(paths: Array(selected).sorted()) } label: { Label("변경 미리보기", systemImage: "eye") }
                .buttonStyle(BridgeSendButtonStyle(enabled: !selected.isEmpty && !backup.isBusy && !backup.auditStale))
                .disabled(selected.isEmpty || backup.isBusy || backup.auditStale)
                .help(backup.auditStale ? "정리 뒤에는 다시 검사해야 합니다" : "실행 전 확인 화면을 만듭니다(아무것도 옮기지 않음)")
        }
    }

    private var confirmMessage: String {
        guard let p = backup.cleanupPreview else { return "" }
        var lines = ["실행 \(p.executableCount)개 · \(SmartBackupFormat.bytes(p.executableLogicalBytes)) (선택 \(p.selectedCount)개)"]
        if !p.affectedGenerations.isEmpty { lines.append("관련 세대: \(p.affectedGenerations.map(String.init).joined(separator: ", "))") }
        if !p.affectedCollections.isEmpty { lines.append("관련 모음: \(p.affectedCollections.prefix(5).joined(separator: ", "))") }
        if !p.trashUnsupportedPaths.isEmpty { lines.append("휴지통 미지원 \(p.trashUnsupportedPaths.count)개 — 원본 유지") }
        if !p.unverifiedPaths.isEmpty { lines.append("확인 불가 \(p.unverifiedPaths.count)개 — 실행 안 함") }
        if !p.preservationRisks.isEmpty { lines.append("위험: " + p.preservationRisks.prefix(3).joined(separator: " · ")) }
        lines.append("실행 직전에 파일과 남길 사본을 캐시 없이 다시 해시해 확인합니다.")
        lines.append("예상 확보 공간: \(SmartBackupFormat.bytes(p.expectedFreedBytes)) — 외장 매체의 휴지통을 비워야 실제 공간이 돌아옵니다.")
        return lines.joined(separator: "\n")
    }

    // MARK: 백업 검증

    private var verifyCard: some View {
        SmartBackupCard(title: "백업 검증", icon: "checkmark.seal") {
            Text("관리형 백업의 모든 파일을 다시 읽어 매니페스트의 SHA-256과 비교합니다(없음·손상은 매니페스트에 표시).")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            HStack(spacing: DS.Spacing.s) {
                ForEach(backup.destinations.filter(\.isOnline)) { status in
                    Button("\(status.destination.lastKnownVolumeName) 검증") { if let root = status.root { backup.verifyBackup(root: root) } }
                        .font(DS.Typography.caption).disabled(backup.isBusy)
                }
                if let audit = backup.audit, audit.summary.managed {
                    Button("검사한 루트 검증") { backup.verifyBackup(root: URL(fileURLWithPath: audit.summary.scannedRoot, isDirectory: true)) }
                        .font(DS.Typography.caption).disabled(backup.isBusy)
                }
                Spacer()
            }
            if let v = backup.verification {
                HStack(alignment: .top, spacing: DS.Spacing.l) {
                    VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                        SmartBackupStatRow(label: "확인", value: SmartBackupFormat.count(v.checked))
                        SmartBackupStatRow(label: "정상", value: SmartBackupFormat.count(v.ok), color: DS.Color.success)
                        SmartBackupStatRow(label: "없음", value: SmartBackupFormat.count(v.missing.count), color: v.missing.isEmpty ? nil : DS.Color.destructive)
                        SmartBackupStatRow(label: "손상", value: SmartBackupFormat.count(v.corrupted.count), color: v.corrupted.isEmpty ? nil : DS.Color.destructive)
                    }
                    VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                        SmartBackupStatRow(label: "매니페스트가 모르는 파일", value: SmartBackupFormat.count(v.untracked.count))
                        SmartBackupStatRow(label: "없는 세대 파일", value: v.missingGenerations.isEmpty ? "없음" : v.missingGenerations.map(String.init).joined(separator: ", "))
                        if let from = v.manifestRecoveredFrom { SmartBackupStatRow(label: "매니페스트", value: "\(from) 사본에서 읽음", color: DS.Color.warning) }
                    }
                }
                ForEach((v.missing + v.corrupted).prefix(50), id: \.self) { path in
                    Text(path).font(DS.Typography.caption).foregroundStyle(DS.Color.destructive).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

// MARK: - 정리 미리보기(§11.2)

struct CleanupPreviewCard: View {
    let preview: BackupCleanupPreview
    let onApprove: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        SmartBackupCard(title: "변경 미리보기", icon: "eye") {
            if let blocking = preview.blockingProblem { SmartBackupNotice(text: blocking, icon: "xmark.octagon", color: DS.Color.destructive) }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "선택", value: "\(preview.selectedCount)개", note: SmartBackupFormat.bytes(preview.selectedLogicalBytes))
                    SmartBackupStatRow(label: "실행 대상", value: "\(preview.executableCount)개", note: SmartBackupFormat.bytes(preview.executableLogicalBytes), emphasized: true)
                    SmartBackupStatRow(label: "관련 세대", value: preview.affectedGenerations.isEmpty ? "—" : preview.affectedGenerations.map(String.init).joined(separator: ", "))
                    SmartBackupStatRow(label: "관련 모음", value: preview.affectedCollections.isEmpty ? "—" : "\(preview.affectedCollections.count)개")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "휴지통", value: trashText, color: preview.trashSupport == .unsupported ? DS.Color.destructive : nil)
                    SmartBackupStatRow(label: "휴지통 미지원", value: "\(preview.trashUnsupportedPaths.count)개")
                    SmartBackupStatRow(label: "확인 불가", value: "\(preview.unverifiedPaths.count)개")
                    SmartBackupStatRow(label: "검사 결과에 없는 선택", value: "\(preview.unknownPaths.count)개")
                    SmartBackupStatRow(label: "예상 확보 공간", value: SmartBackupFormat.bytes(preview.expectedFreedBytes), note: "휴지통 비우기 전까지 0")
                }
            }
            SmartBackupNotice(text: preview.freedSpaceNote, icon: "trash", color: DS.Color.warning)
            ForEach(preview.preservationRisks, id: \.self) { SmartBackupNotice(text: $0, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            ForEach(preview.candidates.filter { !$0.executable }.prefix(50), id: \.path) { c in
                SmartBackupNotice(text: "\(c.relativePath): 실행 안 함 — \(c.reasons.joined(separator: " · "))", icon: "minus.circle", color: DS.Color.tertiary)
            }
            HStack {
                Button(action: onApprove) { Label("승인하고 휴지통으로 옮기기…", systemImage: "trash") }
                    .buttonStyle(BridgeSendButtonStyle(enabled: preview.executableCount > 0 && preview.blockingProblem == nil))
                    .disabled(preview.executableCount == 0 || preview.blockingProblem != nil)
                Button("취소", action: onDiscard).font(DS.Typography.caption)
                Spacer()
            }
        }
    }

    private var trashText: String {
        switch preview.trashSupport {
        case .available: return "사용 가능"
        case .unknown: return "실행 때 확인(안 되면 원본 유지)"
        case .unsupported: return "지원 안 함(원본 유지)"
        }
    }
}

// MARK: - 정리 결과(§11.4·§11.7)

struct CleanupOutcomeCard: View {
    let outcome: BackupCleanupOutcome
    @State private var showSkipped = false

    private var trashed: [BackupCleanupEntry] { outcome.entries.filter { $0.state == .trashed } }
    private var others: [BackupCleanupEntry] { outcome.entries.filter { $0.state != .trashed } }

    var body: some View {
        SmartBackupCard(title: "정리 결과", icon: "trash", trailing: AnyView(SmartBackupStateBadge(state: outcome.state))) {
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "휴지통으로 옮김", value: "\(trashed.count)개")
                    SmartBackupStatRow(label: "건너뜀·실패", value: "\(others.count)개", color: others.isEmpty ? nil : DS.Color.warning)
                    SmartBackupStatRow(label: "휴지통 논리 용량", value: SmartBackupFormat.bytes(outcome.space.logicalBytesTrashed), note: "확보 공간 아님")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "여유 공간(전)", value: outcome.space.freeBytesBefore.map(SmartBackupFormat.bytes) ?? "—")
                    SmartBackupStatRow(label: "여유 공간(후)", value: outcome.space.freeBytesAfter.map(SmartBackupFormat.bytes) ?? "—")
                    SmartBackupStatRow(label: "실제 여유 공간 변화", value: outcome.space.actualFreeDelta.map(SmartBackupFormat.bytes) ?? "—", emphasized: true)
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "매니페스트 맞춤", value: outcome.manifestUpdated ? "반영함" : "해당 없음/안 함")
                    SmartBackupStatRow(label: "남긴 사본 재검증", value: outcome.keepersVerified ? "확인" : "확인 못함",
                                       color: outcome.keepersVerified ? DS.Color.success : DS.Color.warning)
                    if let journal = outcome.journalPath { SmartBackupStatRow(label: "작업 기록", value: URL(fileURLWithPath: journal).lastPathComponent) }
                }
            }
            SmartBackupNotice(text: "외장 매체의 휴지통을 비워야 실제 공간이 돌아옵니다.", icon: "info.circle")
            ForEach(outcome.problems, id: \.self) { SmartBackupNotice(text: $0, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            if !others.isEmpty {
                DisclosureGroup("건너뜀·실패 \(others.count)개 — 이유", isExpanded: $showSkipped) {
                    ForEach(others, id: \.path) { e in
                        HStack {
                            Text(e.relativePath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(e.reason ?? e.state.rawValue).font(DS.Typography.caption).foregroundStyle(DS.Color.warning).lineLimit(1)
                        }
                    }
                }
                .font(DS.Typography.caption)
            }
        }
    }
}
