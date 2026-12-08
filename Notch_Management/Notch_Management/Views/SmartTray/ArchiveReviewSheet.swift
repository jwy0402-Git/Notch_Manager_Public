import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 정리 제안 검토 · 승인
//
// 이 화면이 사용자 승인 단계다. 아카이브 위치와 각 파일의 대상 폴더를 보여 주고, 사용자가 고른 제안·파일만 옮긴다.
// 중복은 기본 "기존 유지"(옮기지도 지우지도 않음). 근거와 신뢰 구간(높음·중간·낮음·검토 필요)을 함께 보인다.

struct ArchiveReviewSheet: View {
    @ObservedObject var archive: SmartArchiveController
    /// 트레이에서 선택한 파일만 정리할 때.
    var focusFileIDs: Set<String>?
    @Environment(\.dismiss) private var dismiss
    @State private var included: Set<String> = []
    @State private var excludedFiles: Set<String> = []
    @State private var expanded: Set<String> = []
    /// "이미 있는 파일" 처리 — 기본은 안전하고 실제로 일어나는 "숨기기"(파일 유지).
    @State private var duplicateChoice = SmartArchiveDuplicateChoice.hide
    @State private var duplicateOutcome: SmartArchiveDuplicateOutcome?
    @State private var confirmTrash = false
    @State private var resolvingDuplicates = false
    @State private var initialized = false
    /// "모음으로 만들기" 이름 입력 중인 제안과 이름(v0.1.2_B3).
    @State private var namingKey: String?
    @State private var collectionName = ""
    @State private var collectionError: String?

    private var proposals: [ArchiveProposal] {
        guard let focus = focusFileIDs else { return archive.proposals }
        return archive.proposals.compactMap { proposal in
            var copy = proposal
            copy.items = proposal.items.filter { focus.contains($0.fileID) }
            return copy.items.isEmpty ? nil : copy
        }
    }

    /// 폴더 이동 승인 대상 — "모음에 추가" 제안(규칙 → 모음)은 이동이 아니라 빠진다.
    private var approvedItems: [ArchiveProposalItem] {
        proposals.filter { included.contains($0.key) && $0.targetCollectionID == nil }.flatMap(\.items)
            .filter { !excludedFiles.contains($0.fileID) }
    }

    private func fileIDs(of proposal: ArchiveProposal) -> [String] {
        proposal.items.map(\.fileID).filter { !excludedFiles.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack {
                Text(focusFileIDs == nil ? "정리 제안 검토" : "선택한 파일 정리")
                    .font(DS.Typography.sectionHeader)
                Spacer()
                if archive.isWorking { ProgressView().controlSize(.small); Text("옮기는 중…").font(DS.Typography.caption) }
            }
            rootRow
            if let result = archive.lastBatch { ArchiveBatchBanner(archive: archive, result: result).padding(.horizontal, -DS.Spacing.l) }
            if proposals.isEmpty {
                EmptyStateView(icon: "checkmark.seal", title: "정리할 제안이 없습니다",
                               subtitle: archive.analysisRemaining > 0 ? "분석이 끝나면 제안이 나타납니다" : "규칙을 추가하면 제안이 더 정확해집니다")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.s) {
                        ForEach(proposals) { proposal in card(proposal) }
                    }
                }
            }
            footer
        }
        .padding(DS.Spacing.xl)
        .frame(width: 600, height: 520)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            // 기본 선택: 중복·검토 필요는 빼고, 신뢰 구간이 낮음 이상인 제안.
            included = Set(proposals.filter { $0.kind != .duplicate && $0.confidence != .review && $0.targetCollectionID == nil }.map(\.key))
        }
    }

    private var rootRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "archivebox").foregroundStyle(DS.Color.secondary)
            Text("아카이브 위치")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
            Text(archive.archiveRoot.path.abbreviatingTilde)
                .font(DS.Typography.monoSmall)
                .foregroundStyle(DS.Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("변경…") { archive.chooseArchiveRoot() }
                .buttonStyle(GlassNavChipStyle(isSelected: false))
                .font(DS.Typography.caption)
        }
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private func card(_ proposal: ArchiveProposal) -> some View {
        let isIncluded = included.contains(proposal.key)
        let folders = Array(Set(proposal.items.map(\.destinationDirectory).filter { !$0.isEmpty })).sorted()
        return VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.s) {
                if proposal.kind == .duplicate {
                    // 이동 승인 대상이 아니다 — 아래 처리 버튼으로만 정리한다.
                    Image(systemName: "doc.on.doc").foregroundStyle(DS.Color.secondary)
                } else {
                    Toggle("", isOn: Binding(get: { isIncluded }, set: { on in
                        if on { included.insert(proposal.key) } else { included.remove(proposal.key) }
                    }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                }
                Text(proposal.title)
                    .font(DS.Typography.labelSmall)
                    .lineLimit(1)
                ConfidenceBadge(confidence: proposal.confidence)
                Spacer()
                Text("\(proposal.items.count)개 · \(ByteCountFormatter.string(fromByteCount: proposal.totalBytes, countStyle: .file))")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                Button("숨기기") { archive.dismiss(proposal); included.remove(proposal.key) }
                    .buttonStyle(.plain)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                    .help("이 묶음은 다시 제안하지 않습니다")
            }
            Text("분류 방식: \(proposal.kindLabel)")
                .font(DS.Typography.captionMedium)
                .foregroundStyle(DS.Color.tertiary)
            ForEach(proposal.evidence, id: \.self) { line in
                Label(line, systemImage: "checkmark")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.secondary)
                    .labelStyle(.titleAndIcon)
            }
            if proposal.kind == .duplicate {
                duplicateSection(proposal)
            } else {
                ForEach(folders.prefix(3), id: \.self) { folder in
                    Label(folder.abbreviatingTilde, systemImage: "folder")
                        .font(DS.Typography.monoSmall)
                        .foregroundStyle(DS.Color.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if folders.count > 3 {
                    Text("외 \(folders.count - 3)개 폴더")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                }
            }
            if proposal.kind != .duplicate { collectionActions(proposal) }
            Button(expanded.contains(proposal.key) ? "파일 목록 접기" : "파일 목록 보기 · 일부 빼기") {
                if expanded.contains(proposal.key) { expanded.remove(proposal.key) } else { expanded.insert(proposal.key) }
            }
            .buttonStyle(.plain)
            .font(DS.Typography.caption)
            .foregroundStyle(DS.Color.accent)
            if expanded.contains(proposal.key) { fileList(proposal) }
        }
        .padding(DS.Spacing.m)
        .glassSurface(cornerRadius: DS.Radius.card)
        .opacity(isIncluded || proposal.kind == .duplicate ? 1 : 0.7)
    }

    // MARK: 이미 있는 파일(완전 중복) — Build 4 개선

    private func twin(of item: ArchiveProposalItem) -> ArchiveFileRecord? { archive.record(id: item.duplicateOfID) }

    /// 짝이 있는 위치 이름 — 보관본이면 소속 모음(없으면 폴더 이름), 수신함 사본이면 "수신함".
    private func twinPlace(_ record: ArchiveFileRecord?) -> String {
        guard let record else { return "알 수 없음" }
        if record.lifecycle.isInInbox { return "수신함(먼저 받은 사본)" }
        return archive.collectionNamesByFile[record.id]?.first ?? (record.bestPath as NSString).deletingLastPathComponent.lastPathComponentOrSelf
    }

    @ViewBuilder
    private func duplicateSection(_ proposal: ArchiveProposal) -> some View {
        let items = proposal.items.filter { !excludedFiles.contains($0.fileID) }
        let pairs = items.map { (copy: archive.record(id: $0.fileID), twin: twin(of: $0)) }
        let renamed = pairs.filter { pair in pair.copy.map { c in pair.twin.map { $0.fileName != c.fileName } ?? false } ?? false }.count
        let places = Dictionary(grouping: pairs, by: { twinPlace($0.twin) }).map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            if renamed > 0 {
                Label("\(renamed)개는 이름만 다릅니다 — 같은 사진을 다른 이름으로 다시 받은 사본입니다(이름·폴더가 달라도 바이트는 같음).",
                      systemImage: "info.circle")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                    .accessibilityIdentifier("duplicate.renamedNotice")
            }
            Text("짝 파일 위치: " + places.prefix(3).map { "\($0.0) \($0.1)개" }.joined(separator: " · ") + (places.count > 3 ? " 외 \(places.count - 3)곳" : ""))
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
            // 라벨은 따로 둔다 — 세그먼트 Picker의 내장 라벨은 폭 제한을 함께 받아, 세그먼트가 넓게 그려지는 환경에서
            // 한 글자씩 줄바꿈되며 잘렸다(GUI 결함). 라벨·세그먼트 모두 본래 크기(fixedSize), 폭 제한 없음.
            HStack(spacing: DS.Spacing.s) {
                Text("처리 방법")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.secondary)
                    .fixedSize()
                Picker("처리 방법", selection: $duplicateChoice) {
                    ForEach(SmartArchiveDuplicateChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityIdentifier("duplicate.choice")
            }
            Text(duplicateChoice.explanation)
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Spacing.s) {
                Button(duplicateChoice.actionTitle(items.count)) {
                    if duplicateChoice == .trash { confirmTrash = true } else { resolve(items, choice: duplicateChoice) }
                }
                .buttonStyle(BridgeSendButtonStyle(enabled: !items.isEmpty && !resolvingDuplicates && !archive.isWorking))
                .disabled(items.isEmpty || resolvingDuplicates || archive.isWorking)
                .accessibilityIdentifier("duplicate.apply")
                if resolvingDuplicates { ProgressView().controlSize(.small) }
                if let outcome = duplicateOutcome {
                    Text(outcome.message)
                        .font(DS.Typography.caption)
                        .foregroundStyle(outcome.skipped.isEmpty ? DS.Color.secondary : DS.Color.warning)
                        .lineLimit(3)
                        .accessibilityIdentifier("duplicate.outcome")
                }
            }
        }
        .confirmationDialog("수신함의 중복 \(items.count)개를 휴지통으로 보낼까요?", isPresented: $confirmTrash) {
            Button("\(items.count)개 휴지통으로", role: .destructive) { resolve(items, choice: .trash) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("보관본(또는 먼저 받은 사본)은 그대로 둡니다. 보내기 직전에 파일마다 짝 파일과 지금 내용이 같은지 다시 확인하고, 다르면 건너뜁니다. 휴지통에서 되살릴 수 있습니다.")
        }
    }

    private func resolve(_ items: [ArchiveProposalItem], choice: SmartArchiveDuplicateChoice) {
        resolvingDuplicates = true
        duplicateOutcome = nil
        archive.resolveDuplicates(items, choice: choice) { outcome in
            resolvingDuplicates = false
            duplicateOutcome = outcome
            excludedFiles.subtract(items.map(\.fileID))
        }
    }

    /// 제안을 모음으로 — 이름은 제안 제목으로 미리 채우고 사용자가 고친다(예: "9월 4일 무렵 사진" → "주말 소풍").
    /// 규칙이 모음을 대상으로 하면 그 모음에 추가(승인)만 한다. 어느 쪽도 파일을 옮기지 않는다.
    @ViewBuilder
    private func collectionActions(_ proposal: ArchiveProposal) -> some View {
        HStack(spacing: DS.Spacing.s) {
            if let target = proposal.targetCollectionID {
                let name = archive.collections.first { $0.id == target }?.collection.name ?? "모음"
                Button("'\(name)'에 추가 승인 — \(fileIDs(of: proposal).count)개") {
                    archive.addToCollection(target, fileIDs: fileIDs(of: proposal), source: .rule)
                    included.remove(proposal.key)
                }
                .buttonStyle(BridgeSendButtonStyle(enabled: true))
            } else if namingKey == proposal.key {
                TextField("모음 이름", text: $collectionName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit { makeCollection(proposal) }
                Button("만들기") { makeCollection(proposal) }
                    .disabled(ArchiveCollectionName.normalize(collectionName) == nil)
                Button("취소") { namingKey = nil; collectionError = nil }
            } else {
                Button("모음으로 만들기…") {
                    namingKey = proposal.key
                    collectionName = proposal.title
                    collectionError = nil
                }
                .buttonStyle(BridgeSendButtonStyle(enabled: true))
                .help("날짜·장소와 무관하게 이 묶음을 이름 있는 모음으로 만듭니다(파일은 옮기지 않음)")
                if !archive.collections.isEmpty {
                    Menu("기존 모음에 추가") {
                        ForEach(archive.collections) { summary in
                            Button(summary.collection.name) {
                                archive.addToCollection(summary.id, fileIDs: fileIDs(of: proposal))
                                included.remove(proposal.key)
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
        .font(DS.Typography.caption)
        if namingKey == proposal.key, let collectionError {
            Text(collectionError).font(DS.Typography.caption).foregroundStyle(DS.Color.warning)
        }
    }

    private func makeCollection(_ proposal: ArchiveProposal) {
        switch archive.createCollection(name: collectionName, fileIDs: fileIDs(of: proposal)) {
        case .success:
            namingKey = nil
            collectionError = nil
            included.remove(proposal.key)
        case .failure(let error):
            collectionError = error.description
        }
    }

    private func fileList(_ proposal: ArchiveProposal) -> some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(proposal.items, id: \.fileID) { item in
                let record = archive.record(id: item.fileID)
                Toggle(isOn: Binding(get: { !excludedFiles.contains(item.fileID) }, set: { on in
                    if on { excludedFiles.remove(item.fileID) } else { excludedFiles.insert(item.fileID) }
                })) {
                    HStack(spacing: DS.Spacing.xs) {
                        Text(record?.fileName ?? item.fileID)
                            .font(DS.Typography.caption)
                            .lineLimit(1)
                        if let capture = record?.metadata.captureDate {
                            Text(ArchiveDetailFormat.time(capture))
                                .font(DS.Typography.caption)
                                .foregroundStyle(DS.Color.tertiary)
                        }
                        if item.duplicateOf != nil {
                            let pair = twin(of: item)
                            Text("→ " + (pair.map { $0.fileName == record?.fileName ? "같은 이름" : $0.fileName } ?? "짝 없음") + " · " + twinPlace(pair))
                                .font(DS.Typography.caption)
                                .foregroundStyle(DS.Color.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if !item.alternatives.isEmpty {
                            Text("후보: \(item.alternatives.joined(separator: ", "))")
                                .font(DS.Typography.caption)
                                .foregroundStyle(DS.Color.tertiary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
        .padding(.leading, DS.Spacing.xl)
        .frame(maxHeight: 220)
    }

    private var footer: some View {
        let items = approvedItems
        // 이동 승인 — "이미 있는 파일"은 카드의 처리 버튼으로만(여기서는 세지 않는다)
        let moving = items.filter { $0.duplicateOf == nil && !$0.destinationDirectory.isEmpty }.count
        return HStack(spacing: DS.Spacing.s) {
            Text(moving == 0 ? "옮길 파일을 고르세요" : "선택한 \(moving)개 파일을 아카이브 위치 아래로 옮깁니다(덮어쓰지 않음 · 되돌리기 가능)")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .lineLimit(2)
            Spacer()
            Button("닫기") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(GlassNavChipStyle(isSelected: false))
            Button("승인 — \(moving)개 이동") {
                archive.approve(items)
                included.removeAll()
            }
            .buttonStyle(BridgeSendButtonStyle(enabled: moving > 0 && !archive.isWorking))
            .disabled(moving == 0 || archive.isWorking)
        }
        .font(DS.Typography.caption)
    }
}

struct ConfidenceBadge: View {
    let confidence: ArchiveConfidence

    var body: some View {
        Text(confidence.label)
            .font(DS.Typography.captionMedium)
            .foregroundStyle(color)
            .padding(.horizontal, DS.Spacing.xs)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .help("근거의 일치 정도 — 확률 수치가 아닙니다")
    }

    private var color: Color {
        switch confidence {
        case .high: return DS.Color.success
        case .medium: return DS.Color.accent
        case .low: return DS.Color.secondary
        case .review: return DS.Color.warning
        }
    }
}

extension String {
    var abbreviatingTilde: String { (self as NSString).abbreviatingWithTildeInPath }
}

private extension String {
    /// 경로의 마지막 이름(비어 있으면 원래 문자열).
    var lastPathComponentOrSelf: String {
        let name = (self as NSString).lastPathComponent
        return name.isEmpty ? self : name
    }
}
