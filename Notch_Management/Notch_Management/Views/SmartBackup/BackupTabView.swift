import SwiftUI

// MARK: - 백업 탭(지시서 §14.2) — 원본 · 대상 · 프로필 · 분석/미리보기(§7.1) · 승인 · 진행 · 결과

struct BackupTabView: View {
    @ObservedObject var backup: SmartBackupController
    @ObservedObject var archive: SmartArchiveController
    @State private var sourceKind: SourceKind = .tray
    @State private var selectedCollections: Set<String> = []
    @State private var showDestinationSetup = false
    @State private var confirmStart = false
    @State private var profileName = ""
    @State private var showProfileSave = false

    enum SourceKind: String, CaseIterable, Hashable {
        case tray, collections, profile
        var label: String { self == .tray ? "선반 선택 항목" : self == .collections ? "모음" : "프로필" }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                HStack(alignment: .top, spacing: DS.Spacing.m) {
                    sourceCard
                    destinationCard
                }
                analyzeBar
                if let prep = backup.preparation { BackupPreviewCard(prep: prep) { confirmStart = true } onSaveProfile: { showProfileSave = true } }
                if let run = backup.lastRun { BackupResultCard(run: run) }
            }
            .padding(.vertical, DS.Spacing.xs)
        }
        .onAppear(perform: syncFromSource)
        .onChange(of: backup.source) { _ in syncFromSource() }   // 창이 열린 채 "선택 항목 백업"·"모음 백업"으로 원본이 바뀔 때
        .sheet(isPresented: $showDestinationSetup) { DestinationSetupSheet(backup: backup) }
        .confirmationDialog("백업을 시작할까요?", isPresented: $confirmStart) {
            Button("백업 시작") { backup.startBackup(approved: true) }
            Button("취소", role: .cancel) {}
        } message: {
            if let p = backup.preparation?.preview {
                Text("논리 항목 \(SmartBackupFormat.count(p.logicalEntries))개 중 예상 복사 \(SmartBackupFormat.count(p.expectedCopies))개 · 예상 기록 \(SmartBackupFormat.bytes(p.estimatedBytesToWrite)). 원본은 읽기만 하고, 대상의 기존 파일은 덮어쓰지 않습니다(이전 버전은 Versions/로). 시작 직전에 원본을 다시 확인해 바뀌었으면 새 미리보기를 보여 줍니다.")
            }
        }
        .sheet(isPresented: $showProfileSave) { profileSheet }
    }

    // MARK: 원본

    private var sourceCard: some View {
        SmartBackupCard(title: "1. 원본", icon: "tray.full") {
            SegmentedPicker(selection: $sourceKind, options: SourceKind.allCases, isCompact: true) { AnyView(Text($0.label)) }
            switch sourceKind {
            case .tray: traySource
            case .collections: collectionSource
            case .profile: profileSource
            }
            if let source = backup.source {
                SmartBackupNotice(text: "선택됨: \(backup.sourceLabel(source))", icon: "checkmark.circle", color: DS.Color.success)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var traySource: some View {
        if case .traySelection(let files, let folders, let unregistered) = backup.source {
            SmartBackupStatRow(label: "선반에서 고른 항목", value: "\(files.count + folders.count)개", note: folders.isEmpty ? nil : "폴더 \(folders.count)")
            if unregistered > 0 {
                SmartBackupNotice(text: "아직 기록에 등록되지 않은 \(unregistered)개는 빠졌습니다(잠시 뒤 다시 고르세요).", icon: "exclamationmark.triangle", color: DS.Color.warning)
            }
        } else {
            Text("File Tray 수신함에서 파일·폴더를 고르고 '선택 항목 백업'을 누르면 여기에 들어옵니다.")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
        }
    }

    private var collectionSource: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            if archive.collections.isEmpty {
                Text("모음이 없습니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(orderedCollections, id: \.summary.id) { entry in
                        Toggle(isOn: binding(for: entry.summary.id)) {
                            HStack(spacing: DS.Spacing.xs) {
                                Text(entry.summary.collection.name).font(DS.Typography.caption)
                                Text("\(entry.summary.count)개 · \(SmartBackupFormat.bytes(entry.summary.totalBytes))")
                                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.leading, CGFloat(entry.depth) * 14)
                    }
                }
            }
            .frame(maxHeight: 180)
            Text("모음을 고르면 하위 모음까지 깊이 제한 없이 포함합니다(구조 그대로 Collections/ 아래).")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
        }
    }

    private var profileSource: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            if backup.profiles.isEmpty {
                Text("저장한 프로필이 없습니다 — 미리보기에서 '프로필로 저장'을 누르세요.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            ForEach(backup.profiles) { profile in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.name).font(DS.Typography.caption)
                        Text("파일 \(profile.selection.fileIDs.count + profile.selection.folderIDs.count) · 모음 \(profile.selection.collectionIDs.count) · r\(profile.revision)")
                            .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                    }
                    Spacer()
                    Button("불러오기") { backup.useProfile(profile) }.font(DS.Typography.caption)
                    Button { backup.deleteProfile(profile) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(DS.Color.tertiary)
                        .help("프로필 삭제(백업 파일은 그대로)")
                }
            }
        }
    }

    private var orderedCollections: [(summary: ArchiveCollectionSummary, depth: Int)] {
        let all = archive.collections
        var children: [String: [ArchiveCollectionSummary]] = [:]
        let ids = Set(all.map(\.id))
        for s in all { if let p = s.collection.parentID, ids.contains(p) { children[p, default: []].append(s) } }
        var out: [(ArchiveCollectionSummary, Int)] = []
        func walk(_ s: ArchiveCollectionSummary, _ depth: Int) {
            out.append((s, depth))
            for c in (children[s.id] ?? []).sorted(by: { $0.collection.name < $1.collection.name }) where depth < 16 { walk(c, depth + 1) }
        }
        for s in all where s.collection.parentID.map({ !ids.contains($0) }) ?? true { walk(s, 0) }
        return out
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(get: { selectedCollections.contains(id) }, set: { on in
            if on { selectedCollections.insert(id) } else { selectedCollections.remove(id) }
            backup.source = selectedCollections.isEmpty ? nil : .collections(Array(selectedCollections).sorted())
        })
    }

    private func syncFromSource() {
        switch backup.source {
        case .traySelection?: sourceKind = .tray
        case .collections(let ids)?: sourceKind = .collections; selectedCollections = Set(ids)
        case .profile?: sourceKind = .profile
        case nil: break
        }
    }

    // MARK: 대상

    private var destinationCard: some View {
        SmartBackupCard(title: "2. 백업 위치", icon: "externaldrive",
                        trailing: AnyView(Button("새 백업 위치…") { showDestinationSetup = true }.font(DS.Typography.caption))) {
            if backup.destinations.isEmpty {
                Text("외장 저장매체(USB·SSD·HDD, APFS·exFAT·FAT32)에 백업 위치를 만드세요.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            ForEach(backup.destinations) { status in
                Button { backup.selectDestination(status.id) } label: {
                    SmartBackupDestinationRow(status: status, selected: status.id == backup.selectedDestinationID)
                }
                .buttonStyle(.plain)
            }
            Toggle("증분 백업(바뀐 파일만 복사)", isOn: .constant(true)).toggleStyle(.checkbox).disabled(true)
                .font(DS.Typography.caption)
                .help("엔진은 항상 증분입니다 — 바뀌지 않았고 대상 사본이 온전한 파일은 다시 복사하지 않습니다")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 분석

    private var analyzeBar: some View {
        HStack(spacing: DS.Spacing.s) {
            Button {
                backup.prepareBackup()
            } label: {
                Label("3. 분석 및 미리보기", systemImage: "doc.text.magnifyingglass")
            }
            .buttonStyle(BridgeSendButtonStyle(enabled: canAnalyze))
            .disabled(!canAnalyze)
            Text("원본 스냅샷 → 계획 → 중복 분석(같은 원본·같은 내용·기존 백업과 같음·이름 충돌). 아무것도 쓰지 않습니다.")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            Spacer(minLength: 0)
        }
    }

    private var canAnalyze: Bool {
        !backup.isBusy && backup.source.map { !$0.selection.isEmpty } == true && backup.selectedDestination?.isOnline == true
    }

    private var profileSheet: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text("프로필로 저장").font(DS.Typography.labelLarge)
            Text("지금 원본과 백업 위치를 이름으로 저장합니다. 같은 이름이 있으면 그 프로필을 고칩니다(개정 번호 +1).")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
            TextField("프로필 이름", text: $profileName).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("취소") { showProfileSave = false }.keyboardShortcut(.cancelAction)
                Button("저장") { backup.saveProfile(name: profileName); showProfileSave = false }
                    .keyboardShortcut(.defaultAction)
                    .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 380)
    }
}

// MARK: - 미리보기(§7.1) — 두 축을 나눠 보인다

struct BackupPreviewCard: View {
    let prep: BackupPreparation
    let onStart: () -> Void
    let onSaveProfile: () -> Void
    @State private var showExcluded = false

    var body: some View {
        let p = prep.preview
        SmartBackupCard(title: "미리보기 — \(prep.sourceLabel) → \(prep.destination.lastKnownVolumeName)", icon: "list.bullet.rectangle") {
            if let reason = prep.replannedReason { SmartBackupNotice(text: reason, icon: "arrow.clockwise.circle", color: DS.Color.warning) }
            ForEach(prep.blockingProblems, id: \.self) { SmartBackupNotice(text: $0, icon: "xmark.octagon", color: DS.Color.destructive) }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    Text("계획(논리 항목 기준 — 합계 = 백업 대상)").font(DS.Typography.captionSemibold)
                    SmartBackupStatRow(label: "백업 대상(논리 항목)", value: SmartBackupFormat.count(p.logicalEntries), emphasized: true)
                    SmartBackupStatRow(label: "새 파일", value: SmartBackupFormat.count(p.newFiles))
                    SmartBackupStatRow(label: "변경됨", value: SmartBackupFormat.count(p.changedFiles),
                                       note: p.changedSameContent > 0 ? "그중 내용 같음 \(p.changedSameContent)(다시 복사 안 함)" : nil)
                    SmartBackupStatRow(label: "기존 백업과 동일(재사용)", value: SmartBackupFormat.count(p.alreadyBackedUp))
                    SmartBackupStatRow(label: "대상 사본 복구", value: SmartBackupFormat.count(p.repairFiles))
                    SmartBackupStatRow(label: "건너뜀", value: SmartBackupFormat.count(p.skippedFiles),
                                       note: p.skippedReasons.map { "\(SmartBackupFormat.excludedReason($0.key)) \($0.value)" }.joined(separator: ", "),
                                       color: p.skippedFiles > 0 ? DS.Color.warning : nil)
                    if !p.planAxisConsistent { SmartBackupNotice(text: "계획 수치 합계가 맞지 않습니다 — 다시 분석하세요.", icon: "exclamationmark.triangle", color: DS.Color.warning) }
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    Text("중복 분석(포함 관계 — 더하지 않음)").font(DS.Typography.captionSemibold)
                    SmartBackupStatRow(label: "고유 원본 파일", value: SmartBackupFormat.count(p.uniqueSourceFiles))
                    SmartBackupStatRow(label: "고유 콘텐츠", value: SmartBackupFormat.count(p.uniqueContent))
                    SmartBackupStatRow(label: "같은 원본 중복 참조", value: SmartBackupFormat.count(p.duplicateReferences), note: "같은 파일을 여러 위치에")
                    SmartBackupStatRow(label: "다른 경로 같은 내용", value: SmartBackupFormat.count(p.sameContentDifferentPath))
                    SmartBackupStatRow(label: "이름 충돌", value: "\(SmartBackupFormat.count(p.filenameCollisionGroups))건")
                    SmartBackupStatRow(label: "확인 불가", value: SmartBackupFormat.count(p.inaccessible),
                                       note: "제외 \(p.excludedSources) · 해시 실패 \(p.unverifiedEntries)", color: p.inaccessible > 0 ? DS.Color.warning : nil)
                    SmartBackupStatRow(label: "중복 콘텐츠 용량(정보)", value: SmartBackupFormat.bytes(p.duplicateLogicalBytes),
                                       note: "모음별 사본은 의도된 것 — 절감 용량 아님")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    Text("용량").font(DS.Typography.captionSemibold)
                    SmartBackupStatRow(label: "전체 논리 용량", value: SmartBackupFormat.bytes(p.totalLogicalBytes))
                    SmartBackupStatRow(label: "예상 복사", value: "\(SmartBackupFormat.count(p.expectedCopies))개", emphasized: true)
                    SmartBackupStatRow(label: "예상 기록 용량", value: SmartBackupFormat.bytes(p.estimatedBytesToWrite), emphasized: true)
                    SmartBackupStatRow(label: "대상 남은 공간", value: p.destinationFreeBytes.map(SmartBackupFormat.bytes) ?? "알 수 없음")
                    SmartBackupStatRow(label: "검증 작업", value: "\(SmartBackupFormat.count(p.verificationFiles))개 다시 읽기",
                                       note: SmartBackupFormat.bytes(p.verificationBytes))
                    if let max = prep.volume?.maxFileSize, max < (Int64(1) << 40) {
                        SmartBackupStatRow(label: "파일 크기 한도", value: SmartBackupFormat.bytes(max), note: prep.volume?.fileSystemDescription)
                    }
                }
            }
            if !prep.snapshot.excluded.isEmpty {
                DisclosureGroup("제외한 원본 \(prep.snapshot.excluded.count)개", isExpanded: $showExcluded) {
                    ForEach(Array(prep.snapshot.excluded.prefix(200).enumerated()), id: \.offset) { _, e in
                        HStack {
                            Text(e.path).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(SmartBackupFormat.excludedReason(e.reason)).font(DS.Typography.caption).foregroundStyle(DS.Color.warning)
                        }
                    }
                }
                .font(DS.Typography.caption)
            }
            HStack {
                Button(action: onStart) { Label("백업 시작", systemImage: "play.fill") }
                    .buttonStyle(BridgeSendButtonStyle(enabled: prep.canStart))
                    .disabled(!prep.canStart)
                Button("프로필로 저장…", action: onSaveProfile).font(DS.Typography.caption)
                Spacer()
                Text("분석 \(SmartBackupFormat.date(prep.preparedAt))").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
        }
    }
}

// MARK: - 결과

struct BackupResultCard: View {
    let run: SmartBackupRunSummary
    @State private var showFailures = false

    var body: some View {
        let r = run.result
        SmartBackupCard(title: "결과", icon: "checkmark.seal", trailing: AnyView(SmartBackupStateBadge(state: run.session.state))) {
            if let message = run.interruptionMessage { SmartBackupNotice(text: message, icon: "bolt.horizontal.circle", color: DS.Color.warning) }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "복사", value: SmartBackupFormat.count(r.copied))
                    SmartBackupStatRow(label: "재사용", value: SmartBackupFormat.count(r.reused))
                    SmartBackupStatRow(label: "검증(다시 읽어 SHA-256 일치)", value: SmartBackupFormat.count(r.verified))
                    SmartBackupStatRow(label: "실패", value: SmartBackupFormat.count(r.failed.count), color: r.failed.isEmpty ? nil : DS.Color.destructive)
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "기록한 용량", value: SmartBackupFormat.bytes(r.bytesWritten))
                    SmartBackupStatRow(label: "이전 버전 보관(Versions/)", value: SmartBackupFormat.count(r.displaced))
                    SmartBackupStatRow(label: "이름 바꿔 저장(충돌)", value: SmartBackupFormat.count(r.renamedForCollision))
                    SmartBackupStatRow(label: "fsync 대체(F_FULLFSYNC 미지원)", value: SmartBackupFormat.count(r.fsyncFallbacks))
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "세대", value: r.generationSequence.map { "#\($0)" } ?? "—")
                    SmartBackupStatRow(label: "제외한 원본", value: SmartBackupFormat.count(run.excluded.count))
                    SmartBackupStatRow(label: "끝난 시각", value: SmartBackupFormat.date(run.session.completedAt))
                }
            }
            if !r.failed.isEmpty {
                DisclosureGroup("실패 \(r.failed.count)개 — 이유", isExpanded: $showFailures) {
                    ForEach(Array(r.failed.prefix(300).enumerated()), id: \.offset) { _, f in
                        HStack {
                            Text(f.logicalPath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(SmartBackupFormat.excludedReason(f.reason)).font(DS.Typography.caption).foregroundStyle(DS.Color.destructive)
                        }
                    }
                }
                .font(DS.Typography.caption)
            }
        }
    }
}
