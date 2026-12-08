import SwiftUI
import AppKit

// MARK: - 받기 → 분류 → 보관 — 한 화면의 3단계 흐름 (v0.1.2_B3 동일 빌드 수리 2차)
//
// ① 받기(수신함에서 고름) → ② 분류(기존 모음 선택 또는 새 모음) → ③ 보관(최종 Finder 경로 · 충돌 · 파일별 제외 · Dry Run → 승인).
// 모음을 고른 것은 "보관 대기"일 뿐 — 실제 파일은 ③에서 승인해야 옮겨진다(화면에 그렇게 보인다).
// 보관이 끝나면 결과(완료·실패)와 Finder·모음 열기, Auto-Review 진행 상태를 보인다. 결과 화면에서 되돌릴 수 있다.

struct TrayWorkflowRequest: Identifiable, Equatable {
    let id = UUID()
    var fileIDs: [String]
    /// 이미 모음이 정해진 보관 대기 파일이면 바로 ③으로.
    var collectionID: String? = nil
}

struct TrayWorkflowSheet: View {
    @ObservedObject var archive: SmartArchiveController
    let request: TrayWorkflowRequest
    var onOpenCollection: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    private enum Step: Int { case classify = 2, archive = 3, done = 4 }
    @State private var step: Step = .classify
    @State private var chosen: String?
    @State private var newName = ""
    @State private var collection: ArchiveCollection?
    @State private var plan: ArchiveCollectionPlan?
    @State private var excluded: Set<String> = []
    @State private var error: String?
    /// GUI QA 수리: 대상 파일과 결과를 이 화면에 고정한다 — 보관 뒤 파일이 수신함을 떠나거나(목록이 0개가 됨),
    /// 수신함 배너의 "닫기"·다른 보관이 앱 전역 lastBatch를 바꿔도 결과 화면이 "보관 중…"으로 멈추지 않게.
    @State private var snapshot: [ArchiveFileRecord] = []
    @State private var result: SmartArchiveBatchResult?
    @State private var previousBatchID: String?
    @State private var executed = false

    private var records: [ArchiveFileRecord] {
        if !snapshot.isEmpty { return snapshot }
        let ids = Set(request.fileIDs)
        return archive.recordsByPath.values.filter { ids.contains($0.id) }.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }
    private var topCollections: [ArchiveCollectionSummary] { archive.collections.filter { $0.collection.parentID == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            stepper
            preview
            Divider()
            switch step {
            case .classify: classifyStep
            case .archive: archiveStep
            case .done: doneStep
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning).font(DS.Typography.caption) }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 640, height: 600)
        .onAppear {
            snapshot = records
            if let id = request.collectionID, let c = archive.collection(id: id) { collection = c; step = .archive; replan() }
        }
        .onChange(of: archive.lastBatch) { batch in
            // 이 화면이 실행한 묶음만 받는다(같은 묶음의 되돌림 표시는 반영, nil·다른 묶음은 무시).
            guard executed, let batch, batch.collectionID == collection?.id, batch.batchID != previousBatchID,
                  result == nil || result?.batchID == batch.batchID else { return }
            result = batch
        }
    }

    // MARK: 머리 — 단계 표시

    private var stepper: some View {
        HStack(spacing: DS.Spacing.s) {
            stepChip(1, "받기", done: true)
            Image(systemName: "chevron.right").foregroundStyle(DS.Color.tertiary)
            stepChip(2, "분류", done: step.rawValue > 2, current: step == .classify)
            Image(systemName: "chevron.right").foregroundStyle(DS.Color.tertiary)
            stepChip(3, "보관", done: step == .done, current: step == .archive)
            Spacer()
            Text("\(records.count)개 · \(ByteCountFormatter.string(fromByteCount: records.reduce(0) { $0 + $1.size }, countStyle: .file))")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
        }
    }

    private func stepChip(_ n: Int, _ title: String, done: Bool, current: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle\(current ? ".fill" : "")")
                .foregroundStyle(done ? DS.Color.success : current ? DS.Color.accent : DS.Color.tertiary)
            Text(title).font(current ? DS.Typography.captionSemibold : DS.Typography.caption)
                .foregroundStyle(current ? DS.Color.primary : DS.Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(n)단계 \(title)\(done ? " 완료" : current ? " 진행 중" : "")")
    }

    private var preview: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.Spacing.xs) {
                ForEach(records.prefix(40), id: \.id) { r in
                    TrayThumbnail(url: URL(fileURLWithPath: r.bestPath), size: 52)
                        .opacity(excluded.contains(r.id) ? 0.35 : 1)
                        .help(r.fileName)
                }
                if records.count > 40 { Text("외 \(records.count - 40)개").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
            }
        }
        .frame(height: 56)
    }

    // MARK: ② 분류

    private var classifyStep: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            Text("어느 모음에 보관할까요?").font(DS.Typography.sectionHeader)
            Text("모음만 고릅니다 — 실제 파일은 다음 단계에서 경로를 확인하고 승인해야 옮겨집니다. 월별로 자동으로 나누지 않습니다.")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "plus.square.on.square").foregroundStyle(DS.Color.secondary)
                TextField("새 모음 이름 (예: 주말 소풍)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: newName) { value in if !value.isEmpty { chosen = nil } }
                    .accessibilityLabel("새 모음 이름")
            }
            if !topCollections.isEmpty {
                Text("기존 모음").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(topCollections) { summary in
                            Button { chosen = summary.id; newName = "" } label: {
                                HStack {
                                    Image(systemName: chosen == summary.id ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(chosen == summary.id ? DS.Color.accent : DS.Color.tertiary)
                                    Text(summary.collection.name).lineLimit(1)
                                    Spacer()
                                    Text("\(summary.count)개").foregroundStyle(DS.Color.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
            let elsewhere = records.filter { !(archive.collectionNamesByFile[$0.id] ?? []).isEmpty }.count
            if elsewhere > 0 {
                Text("이미 다른 모음에 지정된 파일 \(elsewhere)개 — 실제 보관 위치는 고른 모음 폴더가 되고, 다른 모음에는 가상 소속으로 남습니다.")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("보관 위치 검토") { classify() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(records.isEmpty || (chosen == nil && ArchiveCollectionName.normalize(newName) == nil))
            }
        }
        .font(DS.Typography.caption)
    }

    private func classify() {
        error = nil
        let ids = records.map(\.id)
        if let chosen, let c = archive.collection(id: chosen) {
            archive.addToCollection(c.id, fileIDs: ids)
            collection = c
        } else {
            switch archive.createCollection(name: newName, fileIDs: ids) {
            case .success(let c): collection = c
            case .failure(let e): error = e.description; return
            }
        }
        step = .archive
        replan()
    }

    // MARK: ③ 보관

    private func replan() {
        guard let c = collection, let fresh = archive.collection(id: c.id) else { return }
        collection = fresh
        plan = nil
        archive.planCollection(fresh, members: records, options: ArchiveCollectionPlanOptions(dateSubfolders: fresh.dateSubfolders)) { plan = $0 }
    }

    private var effectivePlan: ArchiveCollectionPlan? {
        guard var p = plan else { return nil }
        p.entries = p.entries.filter { !excluded.contains($0.fileID) }
        return p
    }

    private var archiveStep: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("보관 위치 검토 — '\(collection?.name ?? "")'").font(DS.Typography.sectionHeader)
                Spacer()
                Label("Dry Run · 아직 옮기지 않음", systemImage: "eye").font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
            }
            if let p = effectivePlan {
                Label("\(p.root.abbreviatingTilde)/\(p.expectedFolders.first ?? p.folder)", systemImage: "folder")
                    .font(DS.Typography.monoSmall).lineLimit(1).truncationMode(.middle)
                Text("옮김 \(p.moving.count)개\(p.movingFolders > 0 ? " — 폴더 \(p.movingFolders)개(안의 파일 \(p.movingNestedFiles)개) 포함" : "")(\(ByteCountFormatter.string(fromByteCount: p.movingBytes, countStyle: .file))) · 이름 충돌→새 이름 \(p.renamedCount) · 같은 내용 있음 \(p.duplicateCount) · 확인 필요 \(p.reviewCount) · 제외 \(excluded.count)")
                    .foregroundStyle(DS.Color.secondary)
                if let issue = p.blockingIssue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(plan?.entries ?? []) { entry in entryRow(entry) }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                ProgressView("계획 계산 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("분류로 돌아가기") { step = .classify; plan = nil }
                Spacer()
                Button("나중에(보관 대기로 둠)") { dismiss() }
                Button("파일 보관 실행 — \(effectivePlan?.moving.count ?? 0)개") { execute() }
                    .keyboardShortcut(.defaultAction)
                    .disabled((effectivePlan?.moving.isEmpty ?? true) || effectivePlan?.blockingIssue != nil || archive.isWorking)
            }
        }
        .font(DS.Typography.caption)
    }

    private func entryRow(_ entry: ArchivePlanEntry) -> some View {
        let included = !excluded.contains(entry.fileID)
        return HStack(spacing: DS.Spacing.s) {
            Toggle("", isOn: Binding(get: { included }, set: { on in if on { excluded.remove(entry.fileID) } else { excluded.insert(entry.fileID) } }))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(!entry.status.willMove)
                .help(entry.status.willMove ? "체크를 끄면 이번 보관에서 뺍니다" : "옮길 수 없는 항목입니다 — \(entry.status.label)")
                .accessibilityLabel("\(entry.fileName) 포함")
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.fileName + (entry.isDirectory ? " — 폴더 · 파일 \(entry.nestedFiles)개 · 하위 폴더 \(entry.nestedFolders)개 · \(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))" : ""))
                    .lineLimit(1).truncationMode(.middle)
                Text("\((entry.sourcePath ?? "—").abbreviatingTilde) → \(entry.status.willMove ? entry.destinationPath.abbreviatingTilde : "그대로")")
                    .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(entry.status.label).font(DS.Typography.labelMicro)
                .foregroundStyle(entry.status.needsReview ? DS.Color.warning : DS.Color.secondary).lineLimit(1)
        }
        .opacity(included ? 1 : 0.5)
    }

    private func execute() {
        guard let c = collection, let p = effectivePlan else { return }
        previousBatchID = archive.lastBatch?.batchID
        executed = true
        archive.archiveCollection(c, plan: p)
        step = .done
    }

    // MARK: 결과

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if result == nil {
                if archive.isWorking {
                    ProgressView("보관 중… 검증이 끝난 파일만 확정합니다").frame(maxWidth: .infinity)
                } else {
                    Label("결과를 기다리는 중입니다 — 이동 기록에서도 확인할 수 있습니다", systemImage: "clock").foregroundStyle(DS.Color.tertiary)
                }
                Spacer()
                HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
            } else if let b = result {
                Label(b.undone ? "되돌렸습니다 — 파일이 수신함으로 돌아왔습니다" : "보관 완료 \(b.moved)개" + (b.failures.isEmpty ? "" : " · 실패·확인 필요 \(b.failures.count)개"),
                      systemImage: b.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(DS.Typography.sectionHeader)
                    .foregroundStyle(b.failures.isEmpty ? DS.Color.success : DS.Color.warning)
                if !b.failures.isEmpty {
                    ScrollView { Text(b.failures.joined(separator: "\n")).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.warning) }
                        .frame(maxHeight: 90)
                    Text("실패한 파일은 원래 자리에 그대로 있고 수신함에 남습니다 — 이동 기록에서 상태를 확인할 수 있습니다.").foregroundStyle(DS.Color.tertiary)
                }
                Text("보관한 파일은 수신함 기본 목록에서 빠지고, 모음과 기록에서 계속 볼 수 있습니다.").foregroundStyle(DS.Color.tertiary)
                reviewStatus
                Spacer()
                HStack {
                    if !b.undone {
                        Button("되돌리기") {
                            archive.undoBatch(b.batchID) { failures in
                                result?.undone = true
                                result?.failures = failures
                            }
                        }
                        .disabled(archive.isWorking)
                    }
                    Spacer()
                    Button("Finder에서 열기") {
                        if let c = collection { archive.loadMembers(c.id) { members, _, _ in archive.openCollectionFolder(c, members: members) } }
                    }
                    if let c = collection { Button("모음 열기") { dismiss(); onOpenCollection(c.id) } }
                    Button("닫기") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(DS.Typography.caption)
    }

    @ViewBuilder private var reviewStatus: some View {
        if let id = collection?.id {
            let review = archive.reviews[id]
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(DS.Color.secondary)
                Text("Auto-Review: \(review?.state.label ?? (archive.autoReviewEnabled ? "대기" : "꺼짐"))")
                if review?.state == .queued || review?.state == .analyzing { ProgressView().controlSize(.small) }
                if let s = review?.summary, review?.state == .suggestionsReady {
                    Text("완전 동일 격리 \(s.exactQuarantined) · 유사 사진 검토 \(s.similarGroups) · 세부 분류안 \(s.subgroupMethods)").foregroundStyle(DS.Color.tertiary)
                }
            }
        }
    }
}
