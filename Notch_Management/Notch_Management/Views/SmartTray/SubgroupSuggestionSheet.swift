import SwiftUI
import AppKit

// MARK: - 세부 분류 — 분석 · 방법 고르기 · 그룹 편집 · 계획 · 적용 · 되돌리기 (v0.1.2_B3 → v0.1.3 B9)
//
// B9: 폴더 항목 안의 파일도 후보다. 폴더는 먼저 "분석"해야 안의 파일을 읽는다(읽기 전용 · 중단 가능 · 바뀐 파일만 다시 읽음).
// 머리: 모음 · 범위 · 분석 상태와 집계(최상위 항목 수와 실제 파일 수를 따로 보인다).
// 왼쪽: 추천 방법(순위·그룹 수·적용 가능 수·근거). 오른쪽: 고른 방법의 그룹 — 실제 파일 목록, 날짜 근거, 이름 바꾸기·합치기·나누기·제외.
// 아래: 적용 방식(소속만 / 세부 폴더로 옮기기) · "적용 계획 보기"(Dry Run) → 승인하면 적용. 추천을 보는 것만으로는 아무것도 바뀌지 않는다.
// 보관 계획과 무관하다 — 옮길 파일이 0개여도 소속을 만들 항목이 있으면 적용할 수 있다.

struct SubgroupSuggestionSheet: View {
    @ObservedObject var archive: SmartArchiveController
    let collectionID: String
    @Environment(\.dismiss) private var dismiss
    @State private var analysis: ArchiveClassificationAnalysis?
    @State private var lastApplication: ArchiveClassificationApplication?
    @State private var method: ArchiveSubgroupMethod?
    @State private var drafts: [ArchiveSubgroupDraft] = []
    @State private var unclassified: [String] = []
    @State private var expanded: Set<String> = []
    @State private var mode: ArchiveClassificationMode = .logical
    @State private var plan: ArchiveClassificationPlan?
    @State private var result: ArchiveClassificationResult?
    @State private var loaded = false
    /// 고른 폴더만 분류(nil = 모음 전체).
    @State private var scopeFolder: String?
    @State private var notice: String?
    @State private var confirmUndo = false

    private var parent: ArchiveCollection? { archive.collection(id: collectionID) }
    private var parentFolder: String { parent?.physicalFolder ?? ArchiveCollectionName.folderName(parent?.name ?? "") }
    private var suggestions: [ArchiveSubgroupSuggestion] { analysis?.suggestions ?? [] }
    private var items: [String: ArchiveClassificationItem] { analysis?.items ?? [:] }
    private var existing: [ArchiveCollection] { analysis?.existing ?? [] }
    private var progress: ClassificationAnalysisProgress? { archive.classificationProgress.flatMap { $0.collectionID == collectionID ? $0 : nil } }
    private var analyzing: Bool { progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            header
            HStack(alignment: .top, spacing: DS.Spacing.m) {
                methodList.frame(width: 230)
                Divider()
                editor.frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            footer
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.xl)
        .frame(width: 900, height: 680)
        .onAppear { load(autoAnalyze: true) }
        .confirmationDialog("마지막 세부 분류를 되돌릴까요?", isPresented: $confirmUndo) {
            Button("되돌리기") { undoLast() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(undoDescription)
        }
    }

    // MARK: 머리 — 모음 · 범위 · 분석 상태

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                Image(systemName: "rectangle.3.group").foregroundStyle(DS.Color.secondary)
                Text("세부 분류 — '\(parent?.name ?? "")'").font(DS.Typography.sectionHeader)
                Spacer()
                if let folders = analysis?.folders, !folders.isEmpty {
                    Picker("범위", selection: $scopeFolder) {
                        Text("모음 전체").tag(String?.none)
                        ForEach(folders) { Text("폴더: \($0.name)").tag(String?.some($0.id)) }
                    }
                    .pickerStyle(.menu).fixedSize().disabled(analyzing)
                    .accessibilityIdentifier("classification.scope")
                    .onChange(of: scopeFolder) { _ in method = nil; plan = nil; result = nil; load(autoAnalyze: false) }
                }
            }
            if let c = analysis?.counts {
                Text(countsLine(c)).foregroundStyle(DS.Color.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("classification.counts")
                if let line = detailLine(c) { Text(line).foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true) }
            }
            if let folders = analysis?.folders, !folders.isEmpty { folderRow(folders) }
            if let notice { Text(notice).foregroundStyle(DS.Color.warning).lineLimit(2) }
        }
    }

    private func countsLine(_ c: ArchiveClassificationCounts) -> String {
        var parts = ["최상위 항목 \(c.topLevelItems)개(폴더 \(c.rootFolders))", "실제 파일 \(c.physicalFiles)개"]
        if c.rootFolders > 0 { parts.append("폴더 안 파일 \(c.nestedFiles)개") }
        parts.append("분류 후보 \(c.eligible)개")
        if c.alreadyClassified > 0 { parts.append("이미 분류됨 \(c.alreadyClassified)") }
        return parts.joined(separator: " · ")
    }

    private func detailLine(_ c: ArchiveClassificationCounts) -> String? {
        var parts: [String] = []
        if c.missingDate > 0 { parts.append("날짜 확인 불가 \(c.missingDate)개(수정일을 촬영일로 쓰지 않음)") }
        if c.duplicateGroups > 0 { parts.append("내용이 같은 파일 \(c.duplicateGroups)묶음(여분 \(c.duplicateCopies)개 — 지우지 않음)") }
        if c.excluded > 0 {
            let reasons = (analysis?.exclusions ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            parts.append("제외 \(c.excluded)개(\(reasons))")
        }
        if c.orphanedMembers > 0 { parts.append("원본을 찾을 수 없는 분류 \(c.orphanedMembers)개") }
        if c.missingFiles > 0 { parts.append("파일 없는 항목 \(c.missingFiles)개") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func folderRow(_ folders: [ArchiveClassificationFolder]) -> some View {
        HStack(spacing: DS.Spacing.s) {
            if let progress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).frame(width: 120)
                Text("분석 중 — \(progress.folder) \(progress.done)/\(progress.total)").foregroundStyle(DS.Color.secondary).lineLimit(1)
                Button("중단") { archive.cancelFolderAnalysis() }.accessibilityIdentifier("classification.cancel")
            } else {
                Text(folders.map { "\($0.name): \($0.scan.state.label)\($0.scan.scannedAt != nil ? " · 파일 \($0.scan.fileCount)" : "")" }.joined(separator: "  ·  "))
                    .foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.tail)
                    .help(folders.map { f in
                        "\(f.name) — \(f.scan.state.label) · 파일 \(f.scan.fileCount) · 하위 폴더 \(f.scan.folderCount) · 제외 \(f.scan.excludedCount)"
                            + (f.scan.scannedAt.map { " · \(ArchiveDetailFormat.time($0)) 분석" } ?? "") + (f.scan.error.map { " · \($0)" } ?? "")
                    }.joined(separator: "\n"))
                Spacer()
                Menu(needsAnalysis ? "분석" : "다시 분석") {
                    Button("바뀐 파일만 다시 읽기") { analyze(.changed) }
                    if let scopeFolder { Button("고른 폴더만") { analyze(.folders([scopeFolder])) } }
                    Button("실패한 폴더만 다시") { analyze(.failed) }
                    Divider()
                    Button("전부 다시 읽기(캐시 무시)") { analyze(.full) }
                } primaryAction: { analyze(.changed) }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityIdentifier("classification.analyze")
                .help("폴더 항목 안의 파일을 읽어 촬영일·종류를 확인합니다. 읽기만 하며 파일을 옮기거나 바꾸지 않습니다.")
            }
        }
    }

    private var needsAnalysis: Bool {
        guard let c = analysis?.counts else { return false }
        return c.unscannedFolders > 0
    }

    // MARK: 방법 목록

    private var methodList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.Spacing.xs) {
                if loaded && suggestions.isEmpty && !analyzing {
                    Text(analysis?.emptyReason ?? "분류 정보를 읽지 못했습니다.").foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(suggestions.enumerated()), id: \.element.id) { rank, s in
                    Button { select(s) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(rank + 1). \(s.method.label)").font(DS.Typography.captionSemibold)
                            Text("그룹 \(s.groups.count)개 · 적용 \(s.applicable)/\(s.total)개 · 신뢰도 \(s.reliability.rawValue)")
                            Text("그룹 크기 \(s.sizes.min)~\(s.sizes.max) · 미분류 \(s.unclassified.count)\(s.alreadyClassified > 0 ? " · 이미 분류됨 \(s.alreadyClassified)" : "")")
                                .foregroundStyle(DS.Color.tertiary)
                            Text(s.evidence).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(DS.Spacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(method == s.method ? DS.Color.accent.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("classification.method.\(s.method.rawValue)")
                }
            }
        }
    }

    // MARK: 그룹 편집

    @ViewBuilder private var editor: some View {
        if let result {
            resultView(result)
        } else if let plan {
            planView(plan)
        } else if method == nil {
            emptyState
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    ForEach($drafts) { $draft in draftView($draft) }
                    if !unclassified.isEmpty { unclassifiedView }
                }
            }
        }
    }

    /// 빈 화면으로 끝내지 않는다 — 지금 상태와 다음에 할 일을 말한다.
    @ViewBuilder private var emptyState: some View {
        if analyzing {
            EmptyStateView(icon: "magnifyingglass", title: "폴더 안 파일을 분석하고 있습니다", subtitle: "끝나면 분류 방법을 추천합니다. '중단'으로 멈출 수 있습니다.")
        } else if !loaded {
            Text("불러오는 중…").foregroundStyle(DS.Color.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if suggestions.isEmpty {
            let c = analysis?.counts ?? ArchiveClassificationCounts()
            VStack(spacing: DS.Spacing.s) {
                EmptyStateView(icon: emptyIcon(c), title: emptyTitle(c), subtitle: analysis?.emptyReason ?? "분류 정보를 읽지 못했습니다.")
                if c.unscannedFolders > 0 || c.scanErrors > 0 {
                    Button(c.unscannedFolders > 0 ? "폴더 안 파일 분석" : "실패한 폴더 다시 분석") { analyze(c.unscannedFolders > 0 ? .changed : .failed) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("classification.empty.analyze")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("왼쪽에서 분류 방법을 고르세요").foregroundStyle(DS.Color.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func emptyTitle(_ c: ArchiveClassificationCounts) -> String {
        if c.unscannedFolders > 0 { return "폴더 안 파일을 아직 분석하지 않았습니다" }
        if c.missingFolders > 0 && c.eligible == 0 { return "폴더를 찾을 수 없습니다" }
        if c.scanErrors > 0 && c.eligible == 0 { return "폴더를 다 읽지 못했습니다" }
        if c.eligible == 0 && c.alreadyClassified > 0 { return "모두 이미 분류되어 있습니다" }
        if c.eligible == 0 { return "분류할 파일이 없습니다" }
        return "나눌 근거가 부족합니다"
    }

    private func emptyIcon(_ c: ArchiveClassificationCounts) -> String {
        if c.unscannedFolders > 0 { return "folder.badge.questionmark" }
        if c.missingFolders > 0 || c.scanErrors > 0 { return "exclamationmark.triangle" }
        return c.eligible == 0 && c.alreadyClassified > 0 ? "checkmark.circle" : "rectangle.3.group"
    }

    private func thumbnail(_ id: String, size: CGFloat) -> some View {
        TrayThumbnail(url: URL(fileURLWithPath: items[id]?.path ?? ""), size: size)
    }

    private func destinationLine(_ d: ArchiveSubgroupDraft) -> String {
        if mode == .logical {
            return d.existingCollectionID != nil ? "→ 기존 세부 모음에 소속 추가 · 파일은 그대로" : "→ 새 세부 모음 · 파일은 그대로(이동 없음)"
        }
        let folder = d.existingCollectionID.flatMap { id in existing.first { $0.id == id }?.archiveFolder } ?? ArchiveSubgroupPlanner.folder(parentFolder: parentFolder, name: d.name)
        return "→ \(archive.archiveRoot.path.abbreviatingTilde)/\(folder)/ (폴더 안 파일은 옮기지 않고 소속만)"
    }

    private func draftView(_ draft: Binding<ArchiveSubgroupDraft>) -> some View {
        let d = draft.wrappedValue
        let nested = d.fileIDs.filter(ArchiveNestedID.isNested).count
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: DS.Spacing.s) {
                Button { toggle(d.id) } label: { Image(systemName: expanded.contains(d.id) ? "chevron.down" : "chevron.right") }.buttonStyle(.plain)
                    .accessibilityLabel(expanded.contains(d.id) ? "파일 목록 접기" : "파일 목록 펼치기")
                if d.existingCollectionID != nil {
                    Text(d.name).font(DS.Typography.captionSemibold)
                    Text("기존 세부 모음").foregroundStyle(DS.Color.tertiary)
                } else {
                    TextField("그룹 이름", text: draft.name).textFieldStyle(.roundedBorder).frame(maxWidth: 240).accessibilityLabel("그룹 이름")
                }
                Text("\(d.fileIDs.count)개" + (nested > 0 ? " · 폴더 안 \(nested)" : "")).foregroundStyle(DS.Color.secondary)
                Spacer()
                Menu("그룹") {
                    Menu("다른 그룹과 합치기") {
                        ForEach(drafts.filter { $0.id != d.id }) { other in Button(other.name) { merge(d.id, into: other.id) } }
                    }
                    if !existing.isEmpty {
                        Menu("기존 세부 모음에 추가") {
                            ForEach(existing) { sub in Button(sub.displayName) { attach(d.id, to: sub) } }
                        }
                    }
                    if d.existingCollectionID != nil { Button("새 세부 모음으로") { detachFromExisting(d.id) } }
                    Button("반으로 나누기(촬영 순서)") { split(d.id) }.disabled(d.fileIDs.count < 2)
                    Divider()
                    Button("그룹 삭제(파일은 미분류로)") { removeGroup(d.id) }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Text(destinationLine(d)).font(DS.Typography.monoSmall).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                ForEach(d.fileIDs.prefix(8), id: \.self) { id in thumbnail(id, size: 40).help(items[id]?.fileName ?? id) }
                if d.fileIDs.count > 8 { Text("+\(d.fileIDs.count - 8)").foregroundStyle(DS.Color.tertiary) }
            }
            if expanded.contains(d.id) {
                ForEach(d.fileIDs, id: \.self) { id in fileRow(id, from: d.id) }
            }
        }
        .padding(DS.Spacing.xs)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private func fileRow(_ id: String, from draftID: String?) -> some View {
        let item = items[id]
        return HStack(spacing: DS.Spacing.s) {
            thumbnail(id, size: 22)
            Text(item?.fileName ?? id).lineLimit(1).truncationMode(.middle)
            if let group = item?.sourceGroup { Text(group).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.head) }
            Text((item?.captureDate.map { ArchiveDetailFormat.time($0) } ?? "촬영일 없음") + " · \(item?.dateEvidence ?? "")").foregroundStyle(DS.Color.tertiary).lineLimit(1)
            Spacer()
            Menu("옮기기") {
                ForEach(drafts.filter { $0.id != draftID }) { other in Button(other.name) { move(id, to: other.id) } }
                Button("새 그룹으로") { moveToNewGroup(id) }
                if draftID != nil { Divider(); Button("제외(미분류로)") { exclude(id) } }
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.leading, DS.Spacing.l)
    }

    private var unclassifiedView: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button { toggle("unclassified") } label: {
                Label("미분류 \(unclassified.count)개 — 지금 그대로 둡니다", systemImage: expanded.contains("unclassified") ? "chevron.down" : "chevron.right")
            }
            .buttonStyle(.plain)
            if expanded.contains("unclassified") {
                ForEach(unclassified, id: \.self) { id in fileRow(id, from: nil) }
            }
        }
        .padding(DS.Spacing.xs)
    }

    // MARK: 계획 · 결과

    private func planView(_ plan: ArchiveClassificationPlan) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack {
                Text("적용 계획(Dry Run) — 아직 아무것도 바뀌지 않음").font(DS.Typography.captionSemibold)
                Spacer()
                Button("편집으로 돌아가기") { self.plan = nil }
            }
            Text("소속 추가 \(plan.assigning.count)개 · 파일 이동 \(plan.moving.count)개 · 건너뜀 \(plan.skipped.count)개 · 새 세부 모음 \(plan.newSubgroups)개")
                .foregroundStyle(DS.Color.secondary).accessibilityIdentifier("classification.plan.summary")
            Text(plan.mode == .logical ? "파일을 옮기거나 이름을 바꾸지 않습니다. 원본 폴더 구조는 그대로이고, 세부 모음에서 같은 파일을 함께 볼 수 있습니다."
                                       : "모음 폴더에 보관된 낱개 파일만 세부 폴더로 옮깁니다(덮어쓰지 않음 · 되돌릴 수 있음). 폴더 항목 안의 파일은 옮기지 않고 소속만 만듭니다.")
                .foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
            ForEach(plan.issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(plan.drafts) { draft in
                        let entries = plan.entries.filter { $0.draftID == draft.id }
                        if !entries.isEmpty {
                            Text("\(draft.name) — \(entries.filter(\.status.applies).count)개").font(DS.Typography.captionSemibold).padding(.top, 3)
                            ForEach(entries) { e in
                                Text("\(e.fileName)\(items[e.id]?.sourceGroup.map { "  ‹\($0)›" } ?? "") · \(e.status.label)\(e.destination.map { " → \($0.abbreviatingTilde)" } ?? "")")
                                    .font(DS.Typography.labelMicro)
                                    .foregroundStyle(e.status.applies ? DS.Color.tertiary : DS.Color.warning)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }
            }
        }
    }

    private func resultView(_ result: ArchiveClassificationResult) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Label(result.applied > 0 ? "세부 분류 \(result.applied)개 적용" : "적용하지 못했습니다",
                  systemImage: result.failures.isEmpty && result.applied > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(DS.Typography.sectionHeader)
                .accessibilityIdentifier("classification.result")
            Text("소속 추가: 폴더 안 파일 \(result.nestedAssigned)개 · 낱개 파일 \(result.directAssigned)개 · 세부 폴더로 옮김 \(result.moved)개 · 건너뜀 \(result.skipped)개 · 새 세부 모음 \(result.created.count)개")
                .foregroundStyle(DS.Color.secondary).fixedSize(horizontal: false, vertical: true)
            if result.applied > 0 {
                Text(result.verified ? "기록한 소속을 다시 읽어 확인했습니다." : "기록을 다시 읽은 결과가 예상과 다릅니다 — 모음을 다시 열어 확인하세요.")
                    .foregroundStyle(result.verified ? DS.Color.tertiary : DS.Color.warning)
            }
            if !result.failures.isEmpty { Text(result.failures.prefix(6).joined(separator: "\n")).foregroundStyle(DS.Color.warning) }
            HStack {
                if result.applied > 0 { Button("이 분류 되돌리기") { confirmUndo = true } }
                Button("계속 분류") { self.result = nil; method = nil; load(autoAnalyze: false) }
            }
            Spacer()
        }
    }

    private var undoDescription: String {
        guard let last = lastApplication else { return "" }
        return "\(ArchiveDetailFormat.time(last.createdAt))에 적용한 분류가 만든 소속만 지웁니다(폴더 안 파일 \(last.nestedCount)개 · 낱개 파일 \(last.directCount)개). "
            + (last.mode == .physical ? "세부 폴더로 옮긴 파일은 원래 자리로 돌립니다. " : "파일은 옮기지 않았으므로 그대로입니다. ")
            + "그 전부터 있던 소속과 직접 넣은 소속은 건드리지 않습니다."
    }

    private var footer: some View {
        HStack {
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            if result == nil, let last = lastApplication {
                Button("마지막 분류 되돌리기") { confirmUndo = true }
                    .disabled(archive.isWorking)
                    .help("\(ArchiveDetailFormat.time(last.createdAt)) 적용 — 소속 \(last.nestedCount + last.directCount)개")
                    .accessibilityIdentifier("classification.undo")
            }
            Spacer()
            if result == nil, method != nil {
                Picker("적용 방식", selection: $mode) {
                    ForEach(ArchiveClassificationMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.menu).fixedSize()
                .accessibilityIdentifier("classification.mode")
                .onChange(of: mode) { _ in plan = nil }   // 방식을 바꾸면 계획을 다시 만든다(적용된 것은 건드리지 않는다)
                if let plan {
                    Button(plan.mode == .logical ? "분류 적용 — \(plan.assigning.count)개" : "분류 적용 — 이동 \(plan.moving.count) · 소속 \(plan.assigning.count)") {
                        guard let parent else { return }
                        archive.applyClassification(parent, drafts: plan.drafts, mode: plan.mode, method: method?.rawValue) { applied in
                            result = applied
                            self.plan = nil
                            refreshApplication()
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!plan.canExecute || archive.isWorking)
                    .accessibilityIdentifier("classification.apply")
                } else {
                    Button("적용 계획 보기") {
                        guard let parent else { return }
                        archive.planClassification(parent, drafts: drafts.filter { !$0.fileIDs.isEmpty }, mode: mode) { plan = $0 }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(drafts.allSatisfy { $0.fileIDs.isEmpty } || analyzing)
                    .accessibilityIdentifier("classification.preview")
                }
            }
        }
    }

    // MARK: 불러오기 · 분석 · 되돌리기

    private func load(autoAnalyze: Bool) {
        archive.classificationAnalysis(collectionID, folderIDs: scopeFolder.map { [$0] }) { loadedAnalysis, last in
            analysis = loadedAnalysis
            lastApplication = last
            loaded = true
            if let method, let same = loadedAnalysis?.suggestions.first(where: { $0.method == method }), plan == nil, result == nil {
                select(same)
            } else if method == nil || loadedAnalysis?.suggestions.contains(where: { $0.method == method }) != true {
                method = nil
                if let first = loadedAnalysis?.suggestions.first, result == nil { select(first) }
            }
            // 처음 열었을 때 아직 읽지 않은 폴더가 있으면 바로 읽는다(읽기 전용) — 빈 화면에서 멈추지 않게.
            if autoAnalyze, (loadedAnalysis?.counts.unscannedFolders ?? 0) > 0 { analyze(.changed) }
        }
    }

    private func refreshApplication() {
        archive.classificationAnalysis(collectionID, folderIDs: scopeFolder.map { [$0] }) { loadedAnalysis, last in
            analysis = loadedAnalysis
            lastApplication = last
        }
    }

    private func analyze(_ scope: ClassificationAnalysisScope) {
        guard !analyzing else { return }
        notice = nil
        plan = nil
        archive.analyzeFolders(collectionID, scope: scope) { report, error in
            if let error { notice = "분석하지 못했습니다: \(error)" }
            else if let report {
                var parts = ["폴더 \(report.folders)개 분석"]
                if report.added > 0 { parts.append("새 파일 \(report.added)") }
                if report.modified > 0 { parts.append("바뀜 \(report.modified)") }
                if report.missing > 0 { parts.append("사라짐 \(report.missing)") }
                if report.unchanged > 0 { parts.append("그대로 \(report.unchanged)") }
                if report.failedFolders > 0 { parts.append("읽지 못한 폴더 \(report.failedFolders)") }
                notice = report.cancelled ? "분석을 중단했습니다 — 다시 분석하면 이어서 읽습니다(" + parts.joined(separator: " · ") + ")"
                    : (report.failedFolders > 0 ? parts.joined(separator: " · ") : nil)
            }
            method = nil
            load(autoAnalyze: false)
        }
    }

    private func undoLast() {
        guard let last = lastApplication else { return }
        archive.undoClassification(last.id) { undone in
            notice = undone.failures.isEmpty
                ? "분류를 되돌렸습니다 — 소속 \(undone.removedNested + undone.restoredDirect)개 · 세부 모음 \(undone.removedSubgroups)개 정리"
                : undone.failures.prefix(3).joined(separator: "\n")
            result = nil
            plan = nil
            method = nil
            load(autoAnalyze: false)
        }
    }

    // MARK: 편집 동작

    private func select(_ s: ArchiveSubgroupSuggestion) {
        method = s.method
        plan = nil
        drafts = s.groups.map { ArchiveSubgroupDraft(name: $0.name, fileIDs: $0.fileIDs, existingCollectionID: $0.existingCollectionID) }
        unclassified = s.unclassified
        expanded = []
    }

    private func toggle(_ id: String) { if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) } }

    private func detach(_ fileID: String) {
        for i in drafts.indices { drafts[i].fileIDs.removeAll { $0 == fileID } }
        unclassified.removeAll { $0 == fileID }
    }

    private func move(_ fileID: String, to draftID: String) {
        detach(fileID)
        if let i = drafts.firstIndex(where: { $0.id == draftID }) { drafts[i].fileIDs.append(fileID) }
        plan = nil
    }

    private func moveToNewGroup(_ fileID: String) {
        detach(fileID)
        drafts.append(ArchiveSubgroupDraft(name: "새 그룹 \(drafts.count + 1)", fileIDs: [fileID]))
        plan = nil
    }

    private func exclude(_ fileID: String) {
        detach(fileID)
        unclassified.append(fileID)
        plan = nil
    }

    private func merge(_ id: String, into target: String) {
        guard let source = drafts.first(where: { $0.id == id }), let t = drafts.firstIndex(where: { $0.id == target }) else { return }
        drafts[t].fileIDs += source.fileIDs
        drafts.removeAll { $0.id == id }
        plan = nil
    }

    private func split(_ id: String) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        let sorted = drafts[i].fileIDs.sorted { (items[$0]?.captureDate ?? .distantPast) < (items[$1]?.captureDate ?? .distantPast) }
        let half = sorted.count / 2
        drafts[i].fileIDs = Array(sorted[..<half])
        drafts.insert(ArchiveSubgroupDraft(name: drafts[i].name + " (2)", fileIDs: Array(sorted[half...])), at: i + 1)
        plan = nil
    }

    private func removeGroup(_ id: String) {
        guard let source = drafts.first(where: { $0.id == id }) else { return }
        unclassified += source.fileIDs
        drafts.removeAll { $0.id == id }
        plan = nil
    }

    private func attach(_ id: String, to sub: ArchiveCollection) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].existingCollectionID = sub.id
        drafts[i].name = sub.displayName
        plan = nil
    }

    private func detachFromExisting(_ id: String) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i].existingCollectionID = nil
        drafts[i].name += " (새)"
        plan = nil
    }
}
