import SwiftUI

// MARK: - 복원 탭(지시서 §14.5·§13) — 백업 루트 · 세대 · 파일/폴더/모음 선택 · 복원 위치 · 겹침 미리보기 · 진행 · 검증 결과

struct RestoreTabView: View {
    @ObservedObject var backup: SmartBackupController
    @State private var selected: [String: BackupRestoreNodeKind] = [:]
    @State private var collectionIDs: [String: String] = [:]
    @State private var wholeGeneration = false
    @State private var destination: URL?
    @State private var collision: BackupRestoreCollisionPolicy = .separateFolder
    @State private var reconstruct = false
    @State private var expanded: Set<String> = []
    @State private var confirm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.m) {
                rootCard
                if let catalog = backup.restoreCatalog {
                    HStack(alignment: .top, spacing: DS.Spacing.m) {
                        generationCard(catalog)
                        treeCard
                    }
                    targetCard
                }
                if let plan = backup.restorePlan { RestorePreviewCard(plan: plan, onApprove: { confirm = true }, onDiscard: backup.discardRestorePlan) }
                if let result = backup.restoreResult { RestoreResultCard(result: result, reconstruction: backup.reconstruction) { backup.revealInFinder([result.restoreRoot.path]) } }
            }
            .padding(.vertical, DS.Spacing.xs)
        }
        .onChange(of: backup.restoreGeneration) { _ in selected = [:]; collectionIDs = [:] }
        .confirmationDialog("복원을 시작할까요?", isPresented: $confirm) {
            Button("복원 시작") { backup.runRestore(approved: true, reconstruct: reconstruct) }
            Button("취소", role: .cancel) {}
        } message: {
            if let plan = backup.restorePlan {
                Text("\(plan.fileCount)개 · \(SmartBackupFormat.bytes(plan.totalBytes))를 \(plan.restoreRoot.path)에 복원합니다. 백업 매체는 읽기만 하며, 기존 파일은 덮어쓰지 않습니다" + (plan.collision == .overwrite ? "(명시적 덮어쓰기: 기존 파일은 검증 뒤 휴지통으로)." : "."))
            }
        }
    }

    // MARK: 루트

    private var rootCard: some View {
        SmartBackupCard(title: "백업 루트", icon: "externaldrive") {
            HStack(spacing: DS.Spacing.s) {
                ForEach(backup.destinations.filter(\.isOnline)) { status in
                    Button(status.displayName) { if let root = status.root { backup.openRestoreRoot(root) } }.font(DS.Typography.caption)
                }
                Button("폴더 고르기…") {
                    if let url = backup.chooseVolumeFolder(prompt: "열기", message: "BackupMetadata가 있는 Smart Backup 루트 폴더를 고르세요.") { backup.openRestoreRoot(url) }
                }
                .font(DS.Typography.caption)
                Spacer()
            }
            if let catalog = backup.restoreCatalog {
                SmartBackupStatRow(label: "열린 백업", value: catalog.root.path)
                ForEach(catalog.warnings, id: \.self) { SmartBackupNotice(text: $0, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            } else {
                Text("이 Mac의 기록이 없어도 매체의 매니페스트만으로 복원합니다.").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
        }
    }

    private func generationCard(_ catalog: BackupRestoreCatalog) -> some View {
        SmartBackupCard(title: "세대 \(catalog.generations.count)", icon: "square.stack.3d.down.right") {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(catalog.generations) { g in
                        Button { backup.selectRestoreGeneration(g.sequence) } label: {
                            HStack(spacing: DS.Spacing.xs) {
                                Image(systemName: backup.restoreGeneration == g.sequence ? "largecircle.fill.circle" : "circle").foregroundStyle(DS.Color.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("#\(g.sequence) · \(SmartBackupFormat.date(g.createdAt))").font(DS.Typography.caption)
                                    Text("\(g.entryCount)개 · \(SmartBackupFormat.bytes(g.totalBytes))").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                                }
                                Spacer()
                                SmartBackupBadge(text: g.complete ? "완전" : "불완전", color: g.complete ? DS.Color.success : DS.Color.warning)
                                if !g.fileAvailable { SmartBackupBadge(text: "세대 파일 없음", color: DS.Color.destructive) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!g.fileAvailable)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 280)
    }

    // MARK: 트리

    private var treeCard: some View {
        SmartBackupCard(title: "복원할 항목", icon: "list.bullet.indent") {
            Toggle("세대 전체 복원(Collections/·Files/ 구조 그대로)", isOn: $wholeGeneration).toggleStyle(.checkbox).font(DS.Typography.caption)
            if let tree = backup.restoreTree {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(tree.children) { node in nodeRows(node, depth: 0) }
                    }
                }
                .frame(maxHeight: 260)
                .disabled(wholeGeneration)
                .opacity(wholeGeneration ? 0.5 : 1)
                Text(selectionSummary).font(DS.Typography.caption).foregroundStyle(selectionError == nil ? DS.Color.secondary : DS.Color.warning)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func nodeRows(_ node: BackupRestoreTreeNode, depth: Int) -> AnyView {
        AnyView(VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: DS.Spacing.xs) {
                if node.children.isEmpty {
                    Spacer().frame(width: 12)
                } else {
                    Button { toggleExpand(node.id) } label: { Image(systemName: expanded.contains(node.id) ? "chevron.down" : "chevron.right").font(.system(size: 9)) }
                        .buttonStyle(.plain).frame(width: 12)
                }
                Toggle("", isOn: Binding(get: { selected[node.id] != nil }, set: { on in
                    if on { selected[node.id] = node.kind; if let id = node.collectionID { collectionIDs[node.id] = id } }
                    else { selected[node.id] = nil; collectionIDs[node.id] = nil }
                }))
                .toggleStyle(.checkbox).labelsHidden()
                Image(systemName: icon(node.kind)).foregroundStyle(node.kind == .collection ? DS.Color.accent : DS.Color.secondary)
                Text(node.name).font(DS.Typography.caption).lineLimit(1)
                if let original = node.originalName { Text("(원래 이름 \(original))").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
                Spacer()
                Text(node.kind == .file ? SmartBackupFormat.bytes(node.totalBytes) : "\(node.fileCount)개 · \(SmartBackupFormat.bytes(node.totalBytes))")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                if node.unavailableCount > 0 { SmartBackupBadge(text: "없음 \(node.unavailableCount)", color: DS.Color.destructive) }
            }
            .padding(.leading, CGFloat(depth) * 14)
            if expanded.contains(node.id) {
                ForEach(node.children) { child in nodeRows(child, depth: depth + 1) }
            }
        })
    }

    private func toggleExpand(_ id: String) { if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) } }

    private func icon(_ kind: BackupRestoreNodeKind) -> String {
        switch kind {
        case .group: return "folder.fill"
        case .collection: return "square.stack.3d.up.fill"
        case .folder: return "folder"
        case .file: return "doc"
        }
    }

    /// 화면 선택 → 엔진 선택. 파일 하나 · 폴더 하나 · 모음 여러 개 · 세대 전체 중 하나.
    private var restoreSelection: BackupRestoreSelection? {
        if wholeGeneration { return .generation }
        guard !selected.isEmpty else { return nil }
        if selected.values.allSatisfy({ $0 == .collection }) { return .collections(selected.keys.sorted().compactMap { collectionIDs[$0] }) }
        guard selected.count == 1, let (path, kind) = selected.first else { return nil }
        return kind == .file ? .file(logicalPath: path) : .folder(logicalPath: path)
    }

    private var selectionError: String? {
        if wholeGeneration || selected.isEmpty { return nil }
        return restoreSelection == nil ? "한 번에 파일 하나, 폴더 하나, 또는 모음 여러 개를 고르세요." : nil
    }

    private var selectionSummary: String {
        if let selectionError { return selectionError }
        switch restoreSelection {
        case .generation?: return "세대 전체"
        case .file(let p)?: return "파일: \(p)"
        case .folder(let p)?: return "폴더: \(p)"
        case .collections(let ids)?: return "모음 \(ids.count)개(하위 모음 포함)"
        case nil: return "복원할 항목을 고르세요."
        }
    }

    // MARK: 복원 위치

    private var targetCard: some View {
        SmartBackupCard(title: "복원 위치", icon: "folder.badge.plus") {
            HStack(spacing: DS.Spacing.s) {
                Text(destination?.path ?? "아직 고르지 않음").font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("위치 고르기…") { if let url = backup.chooseRestoreDestination() { destination = url } }.font(DS.Typography.caption)
                if let tray = backup.traySaveFolder { Button("File Tray 저장 폴더") { destination = tray }.font(DS.Typography.caption) }
            }
            Picker("겹칠 때", selection: $collision) {
                Text("새 별도 폴더에 복원(권장)").tag(BackupRestoreCollisionPolicy.separateFolder)
                Text("새 이름으로 복원").tag(BackupRestoreCollisionPolicy.newName)
                Text("있는 파일 건너뛰기").tag(BackupRestoreCollisionPolicy.skipExisting)
                Text("명시적 덮어쓰기(기존 파일은 휴지통으로)").tag(BackupRestoreCollisionPolicy.overwrite)
            }
            .font(DS.Typography.caption)
            .frame(maxWidth: 460)
            Toggle("선반에 모음 구조 복원", isOn: $reconstruct)
                .toggleStyle(.checkbox).font(DS.Typography.caption)
                .disabled(!canReconstruct)
            Text(canReconstruct ? "복원한 파일로 선반 모음을 새 id로 다시 만듭니다(같은 이름이 있으면 '(복원)')."
                 : "File Tray 저장 폴더 안으로 복원할 때만 쓸 수 있습니다 — 밖에 둔 파일은 선반 기록과 이어지지 않습니다.")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            HStack {
                Button { if let s = restoreSelection, let d = destination { backup.planRestore(selection: s, destination: d, collision: collision) } } label: {
                    Label("복원 미리보기", systemImage: "eye")
                }
                .buttonStyle(BridgeSendButtonStyle(enabled: canPlan))
                .disabled(!canPlan)
                Spacer()
            }
        }
        .onChange(of: destination) { _ in if !canReconstruct { reconstruct = false } }
    }

    private var canReconstruct: Bool { destination.map(backup.restoreTargetsTray) ?? false }
    private var canPlan: Bool { restoreSelection != nil && destination != nil && !backup.isBusy && backup.restoreGeneration != nil }
}

// MARK: - 복원 미리보기(§13.3)

struct RestorePreviewCard: View {
    let plan: BackupRestorePlan
    let onApprove: () -> Void
    let onDiscard: () -> Void
    @State private var showConflicts = false

    var body: some View {
        SmartBackupCard(title: "복원 미리보기", icon: "eye") {
            ForEach(plan.blockingProblems, id: \.self) { SmartBackupNotice(text: $0, icon: "xmark.octagon", color: DS.Color.destructive) }
            ForEach(plan.warnings, id: \.self) { SmartBackupNotice(text: $0, icon: "exclamationmark.triangle", color: DS.Color.warning) }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "복원 원본", value: plan.sourceRoot.lastPathComponent)
                    SmartBackupStatRow(label: "복원 위치", value: plan.restoreRoot.path, note: plan.createsRestoreRoot ? "새 폴더" : nil)
                    SmartBackupStatRow(label: "세대", value: "#\(plan.generationSequence) · \(SmartBackupFormat.date(plan.generationCreatedAt))",
                                       note: plan.generationComplete ? nil : "불완전")
                    SmartBackupStatRow(label: "파일", value: SmartBackupFormat.count(plan.fileCount), emphasized: true)
                    SmartBackupStatRow(label: "전체 크기", value: SmartBackupFormat.bytes(plan.totalBytes))
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "폴더 구조", value: "\(plan.folders.count)개 폴더")
                    SmartBackupStatRow(label: "모음 구조", value: "\(plan.collections.count)개 모음")
                    SmartBackupStatRow(label: "겹침", value: "\(plan.conflicts.count)건", color: plan.conflicts.isEmpty ? nil : DS.Color.warning)
                    SmartBackupStatRow(label: "복원할 수 없음", value: "\(plan.unrestorable.count)개", color: plan.unrestorable.isEmpty ? nil : DS.Color.destructive)
                    SmartBackupStatRow(label: "남은 공간", value: plan.availableBytes.map(SmartBackupFormat.bytes) ?? "—")
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    Text("예상 결과").font(DS.Typography.captionSemibold)
                    SmartBackupStatRow(label: "복원", value: SmartBackupFormat.count(plan.expectedRestored))
                    SmartBackupStatRow(label: "건너뜀", value: SmartBackupFormat.count(plan.expectedSkipped))
                    SmartBackupStatRow(label: "새 이름", value: SmartBackupFormat.count(plan.expectedRenamed))
                    SmartBackupStatRow(label: "덮어쓰기(휴지통)", value: SmartBackupFormat.count(plan.expectedOverwritten))
                }
            }
            if !plan.conflicts.isEmpty || !plan.unrestorable.isEmpty {
                DisclosureGroup("겹침·복원 불가 자세히", isExpanded: $showConflicts) {
                    ForEach(Array(plan.conflicts.prefix(200).enumerated()), id: \.offset) { _, c in
                        Text("\(c.targetRelativePath) ← 이미 있음(\(c.existingRelativePath)) → \(c.resolution.rawValue)").font(DS.Typography.caption).lineLimit(1)
                    }
                    ForEach(Array(plan.unrestorable.prefix(200).enumerated()), id: \.offset) { _, u in
                        Text("\(u.logicalPath): \(u.reason)").font(DS.Typography.caption).foregroundStyle(DS.Color.destructive).lineLimit(1)
                    }
                }
                .font(DS.Typography.caption)
            }
            HStack {
                Button(action: onApprove) { Label("복원 시작…", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(BridgeSendButtonStyle(enabled: plan.blockingProblems.isEmpty && plan.fileCount > 0))
                    .disabled(!plan.blockingProblems.isEmpty || plan.fileCount == 0)
                Button("취소", action: onDiscard).font(DS.Typography.caption)
                Spacer()
            }
        }
    }
}

// MARK: - 복원 결과(§13.5)

struct RestoreResultCard: View {
    let result: BackupRestoreResult
    let reconstruction: BackupCollectionReconstructionReport?
    let onReveal: () -> Void
    @State private var showFailures = false

    var body: some View {
        SmartBackupCard(title: "복원 결과", icon: "checkmark.seal", trailing: AnyView(SmartBackupStateBadge(state: result.state))) {
            if result.sourceOffline { SmartBackupNotice(text: "복원 중 백업 매체 연결이 끊겼습니다 — 이미 복원한 파일은 남아 있습니다.", icon: "bolt.horizontal.circle", color: DS.Color.warning) }
            HStack(alignment: .top, spacing: DS.Spacing.l) {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "복원(SHA-256 확인)", value: SmartBackupFormat.count(result.restored.count), color: DS.Color.success)
                    SmartBackupStatRow(label: "실패", value: SmartBackupFormat.count(result.failed.count), color: result.failed.isEmpty ? nil : DS.Color.destructive)
                    SmartBackupStatRow(label: "건너뜀", value: SmartBackupFormat.count(result.skipped.count))
                    SmartBackupStatRow(label: "시도 안 함(취소·분리)", value: SmartBackupFormat.count(result.notAttempted))
                }
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    SmartBackupStatRow(label: "복원 용량", value: SmartBackupFormat.bytes(result.bytes))
                    SmartBackupStatRow(label: "실행 때 새 이름", value: SmartBackupFormat.count(result.renamedAtRun))
                    SmartBackupStatRow(label: "덮어쓰기로 휴지통", value: SmartBackupFormat.count(result.trashed.count))
                    SmartBackupStatRow(label: "복원 불가(미리보기)", value: SmartBackupFormat.count(result.unrestorable.count))
                }
            }
            if let r = reconstruction {
                SmartBackupNotice(text: "선반 모음 \(r.collections.count)개 복원 · 파일 기록 새로 \(r.recordsCreated)·기존 \(r.recordsReused) · 소속 \(r.membershipsAdded)" + (r.problems.isEmpty ? "" : " · 문제 \(r.problems.count)건"),
                                  icon: "square.stack.3d.up", color: DS.Color.accent)
            }
            if !result.failed.isEmpty {
                DisclosureGroup("실패 \(result.failed.count)개 — 이유", isExpanded: $showFailures) {
                    ForEach(Array(result.failed.prefix(300).enumerated()), id: \.offset) { _, f in
                        HStack {
                            Text(f.logicalPath).font(DS.Typography.caption).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(SmartBackupFormat.excludedReason(f.reason)).font(DS.Typography.caption).foregroundStyle(DS.Color.destructive)
                        }
                    }
                }
                .font(DS.Typography.caption)
            }
            HStack {
                Button("Finder에서 보기", action: onReveal).font(DS.Typography.caption)
                Text(result.restoreRoot.path).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
                Spacer()
            }
        }
    }
}
