import SwiftUI

// MARK: - 분석 탭(지시서 §14.3·§9.4·§9.5) — 외장 매체에서 고른 폴더만, 읽기 전용 검사
//
// 연결된 저장매체 · 고른 폴더 · 범위 · 검사 시작(진행·취소) · 요약 · 중복 그룹(접기/펼치기·검색·필터·Finder·Quick Look·경로 복사·의존 관계) · 이전 검사 폴더.

struct AnalyzeTabView: View {
    @ObservedObject var backup: SmartBackupController
    let onManage: () -> Void
    @State private var query = ""
    @State private var filter: GroupFilter = .all
    @State private var expanded: Set<String> = []
    @State private var dependency: BackupDependencyInfo?

    enum GroupFilter: String, CaseIterable, Hashable {
        case all, safe, protected, review
        var label: String {
            switch self {
            case .all: return "전체"
            case .safe: return "안전 후보 있음"
            case .protected: return "보호됨"
            case .review: return "확인 필요"
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                HStack(alignment: .top, spacing: DS.Spacing.m) {
                    storageCard
                    folderCard
                }
                if let audit = backup.audit {
                    summaryCard(audit)
                    groupsCard(audit.report)
                }
            }
            .padding(.vertical, DS.Spacing.xs)
        }
        .sheet(item: Binding(get: { dependency.map(IdentifiedDependency.init) }, set: { if $0 == nil { dependency = nil } })) { item in
            DependencySheet(info: item.info)
        }
    }

    // MARK: 저장매체 · 폴더

    private var storageCard: some View {
        SmartBackupCard(title: "연결된 저장매체", icon: "externaldrive.connected.to.line.below") {
            let eligible = backup.volumes.filter(\.eligible)
            if eligible.isEmpty { Text("검사할 수 있는 외장 저장매체가 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
            ForEach(eligible) { v in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(v.info.name).font(DS.Typography.caption)
                        Text("\(v.info.fileSystemDescription) · 남은 \(SmartBackupFormat.bytes(v.info.availableBytes))").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                    }
                    Spacer()
                    Button("폴더 고르기…") {
                        if let url = backup.chooseFolder(on: v.info, prompt: "이 폴더 검사") { backup.scanFolder = url }
                    }
                    .font(DS.Typography.caption)
                }
            }
            let recent = recentFolders
            if !recent.isEmpty {
                Divider()
                Text("이전 검사 폴더").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
                ForEach(recent, id: \.self) { path in
                    Button { backup.scanFolder = URL(fileURLWithPath: path, isDirectory: true) } label: {
                        Text(path).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FileManager.default.fileExists(atPath: path) ? DS.Color.accent : DS.Color.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var recentFolders: [String] {
        var seen = Set<String>()
        return backup.scans.map(\.rootPath).filter { seen.insert($0).inserted }.prefix(6).map { $0 }
    }

    private var folderCard: some View {
        SmartBackupCard(title: "검사 범위", icon: "folder") {
            if let folder = backup.scanFolder {
                SmartBackupStatRow(label: "고른 폴더", value: folder.path)
                if let problem = backup.scanFolderProblem(folder) {
                    SmartBackupNotice(text: problem, icon: "xmark.octagon", color: DS.Color.destructive)
                }
            } else {
                Text("왼쪽에서 외장 저장매체의 폴더를 고르세요. 그 폴더와 하위만 검사합니다(디스크 전체를 검사하지 않음).")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            SmartBackupNotice(text: "검사는 읽기만 합니다 — 파일 이동·삭제·이름 변경·메타데이터 쓰기 없음. 결과 요약만 이 Mac의 기록에 남깁니다.", icon: "lock.shield")
            HStack {
                Button { if let f = backup.scanFolder { backup.startAudit(root: f) } } label: { Label("검사 시작", systemImage: "magnifyingglass") }
                    .buttonStyle(BridgeSendButtonStyle(enabled: canScan))
                    .disabled(!canScan)
                Button("다른 폴더…") {
                    if let url = backup.chooseVolumeFolder(prompt: "검사", message: "외장 저장매체의 폴더를 고르세요.") { backup.scanFolder = url }
                }
                .font(DS.Typography.caption)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var canScan: Bool {
        guard let folder = backup.scanFolder else { return false }
        return !backup.isBusy && backup.scanFolderProblem(folder) == nil
    }

    // MARK: 요약(§9.4)

    private func summaryCard(_ audit: BackupAuditResult) -> some View {
        let s = audit.summary
        return SmartBackupCard(title: "검사 요약", icon: "chart.bar.doc.horizontal",
                               trailing: AnyView(SmartBackupBadge(text: s.managed ? "관리형 Smart Backup" : "관리 안 된 폴더",
                                                                  color: s.managed ? DS.Color.accent : DS.Color.warning))) {
            if backup.auditStale { SmartBackupNotice(text: "정리를 실행해 결과가 매체와 달라졌을 수 있습니다 — 다시 검사하세요.", icon: "arrow.clockwise", color: DS.Color.warning) }
            if s.cancelled { SmartBackupNotice(text: "검사를 끝까지 하지 못했습니다(취소·분리) — 결과가 불완전합니다.", icon: "exclamationmark.triangle", color: DS.Color.warning) }
            ForEach(s.manifestProblems, id: \.self) { SmartBackupNotice(text: $0, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            if let enclosing = s.enclosingManagedRoot {
                SmartBackupNotice(text: "관리형 백업 루트(\(enclosing))의 하위 폴더입니다 — 정리 판단을 하려면 루트 전체를 검사하세요.", icon: "exclamationmark.triangle", color: DS.Color.warning)
            }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "검사 루트", value: URL(fileURLWithPath: s.scannedRoot).lastPathComponent)
                    SmartBackupStatRow(label: "볼륨", value: s.volumeName ?? "—")
                    SmartBackupStatRow(label: "파일", value: SmartBackupFormat.count(s.fileCount))
                    SmartBackupStatRow(label: "폴더", value: SmartBackupFormat.count(s.folderCount))
                    SmartBackupStatRow(label: "전체 논리 용량", value: SmartBackupFormat.bytes(s.totalLogicalBytes))
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "고유 콘텐츠", value: SmartBackupFormat.count(s.uniqueContentCount))
                    SmartBackupStatRow(label: "중복 그룹(중복 발견)", value: SmartBackupFormat.count(s.duplicateGroupCount))
                    SmartBackupStatRow(label: "중복 사본", value: SmartBackupFormat.count(s.duplicateCopyCount))
                    SmartBackupStatRow(label: "중복 논리 용량", value: SmartBackupFormat.bytes(s.duplicateLogicalBytes), note: "확보 가능 공간 아님")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "안전하게 정리 가능", value: SmartBackupFormat.count(s.safelyActionableCount),
                                       note: SmartBackupFormat.bytes(s.safelyActionableBytes), color: DS.Color.success)
                    SmartBackupStatRow(label: "보호된 중복", value: SmartBackupFormat.count(s.protectedDuplicateCount), color: DS.Color.accent)
                    SmartBackupStatRow(label: "확인 필요", value: SmartBackupFormat.count(s.requiresReviewCount), color: DS.Color.warning)
                    SmartBackupStatRow(label: "확인 불가", value: SmartBackupFormat.count(s.unverifiedCount))
                    SmartBackupStatRow(label: "검사 오류", value: SmartBackupFormat.count(s.scanErrorCount))
                    SmartBackupStatRow(label: "확보한 공간", value: SmartBackupFormat.bytes(s.freedBytes), note: "검사만으로는 0")
                }
            }
            HStack {
                Button("관리 탭에서 정리 후보 보기", action: onManage).font(DS.Typography.caption)
                Button("다시 검사") { backup.startAudit(root: URL(fileURLWithPath: s.scannedRoot, isDirectory: true)) }
                    .font(DS.Typography.caption).disabled(backup.isBusy)
                Spacer()
            }
        }
    }

    // MARK: 중복 그룹(§9.5)

    private func groupsCard(_ report: DuplicateScanReport) -> some View {
        let groups = filteredGroups(report)
        return SmartBackupCard(title: "중복 그룹 \(groups.count)/\(report.groups.count)", icon: "square.on.square") {
            HStack {
                TraySearchField(text: $query, placeholder: "파일 이름 · 경로 · SHA 검색").frame(maxWidth: 320)
                Picker("", selection: $filter) { ForEach(GroupFilter.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 150)
                Spacer()
                Button(expanded.isEmpty ? "모두 펼치기" : "모두 접기") {
                    expanded = expanded.isEmpty ? Set(groups.prefix(200).map(\.id)) : []
                }
                .font(DS.Typography.caption)
            }
            if groups.isEmpty { Text("조건에 맞는 그룹이 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
            LazyVStack(alignment: .leading, spacing: DS.Spacing.xs) {
                ForEach(groups.prefix(500)) { group in groupRow(group) }
            }
            if groups.count > 500 { Text("처음 500개 그룹만 보입니다 — 검색으로 좁히세요.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
            if !report.filenameCollisions.isEmpty {
                SmartBackupNotice(text: "이름은 같고 내용이 다른 파일 묶음(이름 충돌) \(report.filenameCollisions.count)건 — 중복이 아니므로 정리 대상이 아닙니다.", icon: "textformat")
            }
        }
    }

    private func groupRow(_ group: DuplicateGroup) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(group.id) },
                                            set: { if $0 { expanded.insert(group.id) } else { expanded.remove(group.id) } })) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(group.members, id: \.item.path) { member in memberRow(member) }
            }
            .padding(.leading, DS.Spacing.s)
        } label: {
            HStack(spacing: DS.Spacing.s) {
                Text(group.members.first.map { URL(fileURLWithPath: $0.item.path).lastPathComponent } ?? group.id)
                    .font(DS.Typography.captionSemibold).lineLimit(1)
                Text("\(group.members.count)개 · \(SmartBackupFormat.bytes(group.size))").font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                Text(group.sha256.isEmpty ? "같은 실제 파일" : "SHA \(group.sha256.prefix(10))…").font(DS.Typography.monoSmall).foregroundStyle(DS.Color.tertiary)
                ForEach(group.kinds.prefix(3), id: \.self) { SmartBackupBadge(text: SmartBackupFormat.kind($0)) }
                Spacer()
                if group.members.contains(where: { $0.safety == .safeCandidate }) { SmartBackupSafetyBadge(safety: .safeCandidate) }
            }
        }
    }

    private func memberRow(_ member: DuplicateMember) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: member.keepRecommended ? "star.fill" : "doc").foregroundStyle(member.keepRecommended ? DS.Color.warning : DS.Color.tertiary)
                .help(member.keepRecommended ? "남길 사본으로 권장" : "")
            VStack(alignment: .leading, spacing: 1) {
                Text(member.item.relativePath.isEmpty ? member.item.path : member.item.relativePath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                Text(member.reason + (member.item.generations.isEmpty ? "" : " · 세대 \(member.item.generations.map(String.init).joined(separator: ","))")
                     + " · 수정 \(SmartBackupFormat.date(Date(timeIntervalSince1970: Double(member.item.modifiedNs) / 1e9)))")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
            }
            Spacer(minLength: DS.Spacing.s)
            SmartBackupSafetyBadge(safety: member.safety)
            Menu {
                Button("Finder에서 보기") { backup.revealInFinder([member.item.path]) }
                Button("Quick Look") { backup.quickLook(member.item.path) }
                Button("경로 복사") { backup.copyPaths([member.item.path]) }
                Divider()
                Button("의존 관계 보기") { dependency = backup.dependencies(of: member.item) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.vertical, 1)
    }

    private func filteredGroups(_ report: DuplicateScanReport) -> [DuplicateGroup] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return report.groups.filter { group in
            guard group.members.count >= 2 || filter == .all else { return false }
            switch filter {
            case .all: break
            case .safe: guard group.members.contains(where: { $0.safety == .safeCandidate }) else { return false }
            case .protected: guard group.members.contains(where: { $0.safety == .preserveBackupGeneration || $0.safety == .preserveCollectionStructure }) else { return false }
            case .review: guard group.members.contains(where: { $0.safety == .requiresReview || $0.safety == .unverified }) else { return false }
            }
            guard !q.isEmpty else { return true }
            return group.sha256.hasPrefix(q) || group.members.contains { $0.item.path.lowercased().contains(q) }
        }
    }
}

private struct IdentifiedDependency: Identifiable {
    let info: BackupDependencyInfo
    var id: String { info.path }
}

/// 의존 관계 보기(지시서 §10·§11.1).
struct DependencySheet: View {
    let info: BackupDependencyInfo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Text("의존 관계").font(DS.Typography.labelLarge)
            Text(info.path).font(DS.Typography.caption).foregroundStyle(DS.Color.secondary).lineLimit(2).truncationMode(.middle)
            HStack { SmartBackupSafetyBadge(safety: info.safety); Text(info.reason).font(DS.Typography.caption) }
            SmartBackupStatRow(label: "관리형", value: info.managed ? "예" : "아니오")
            SmartBackupStatRow(label: "매니페스트 객체", value: info.objectID.map { "\($0.prefix(8))… (\(info.objectState?.rawValue ?? "?"))" } ?? "없음(매니페스트가 모르는 파일)")
            SmartBackupStatRow(label: "세대", value: info.generations.isEmpty ? "—" : info.generations.map(String.init).joined(separator: ", "))
            SmartBackupStatRow(label: "모음", value: info.collections.isEmpty ? "—" : info.collections.joined(separator: ", "))
            SmartBackupStatRow(label: "논리 경로", value: info.logicalPaths.isEmpty ? "—" : "\(info.logicalPaths.count)곳")
            SmartBackupStatRow(label: "같은 내용의 다른 사본", value: "\(info.otherVerifiedCopies.count)개", note: info.isLastVerifiedCopy ? "마지막 검증 사본" : nil)
            if !info.concerns.isEmpty {
                Text("자동 추천을 막는 이유").font(DS.Typography.captionSemibold)
                ForEach(info.concerns, id: \.self) { SmartBackupNotice(text: $0.message, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            }
            Spacer(minLength: 0)
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 520, height: 460)
    }
}
