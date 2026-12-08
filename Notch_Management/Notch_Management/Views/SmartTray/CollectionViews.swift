import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 모음 목록 · 모음에 추가 (v0.1.2_B3)
//
// File Tray 안의 [수신함 | 모음 | 기록] 전환의 "모음" 화면이다(새 상위 탭 아님). 모음은 사용자가 정하는 의미 분류이고,
// 자동 제안(날짜·장소·세션)과 별개다. 위치 요약은 GPS가 있는 파일 수만 보인다 — 장소 이름을 추측해 붙이지 않는다.

enum CollectionFormat {
    static func dateRange(_ first: Date?, _ last: Date?) -> String {
        guard let first else { return "날짜 없음" }
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "yyyy.M.d"
        let start = f.string(from: first)
        guard let last, !Calendar.current.isDate(first, inSameDayAs: last) else { return start }
        let sameYear = Calendar.current.component(.year, from: first) == Calendar.current.component(.year, from: last)
        f.dateFormat = sameYear ? "M.d" : "yyyy.M.d"
        return "\(start) – \(f.string(from: last))"
    }

    static func places(_ gps: Int, of count: Int) -> String { gps == 0 ? "위치 정보 없음" : "위치 있음 \(gps)/\(count)" }

    static func sources(_ sources: [ArchiveMembershipSource: Int]) -> String {
        ArchiveMembershipSource.allCases.compactMap { s in sources[s].map { "\(s.label) \($0)" } }.joined(separator: " · ")
    }
}

struct CollectionsPanel: View {
    @ObservedObject var archive: SmartArchiveController
    let onOpen: (String) -> Void
    let onCreate: () -> Void
    var onReclassify: (ReclassifyRequest) -> Void = { _ in }
    var onHistory: () -> Void = {}
    var onQuarantine: () -> Void = {}
    @State private var deleting: ArchiveCollectionSummary?

    /// 상위 모음 다음에 그 세부 모음(수리 2차 — 하위 폴더)이 오도록.
    private var ordered: [ArchiveCollectionSummary] {
        let all = archive.collections
        let ids = Set(all.map(\.id))
        let children = Dictionary(grouping: all.filter { $0.collection.parentID.map(ids.contains) ?? false }) { $0.collection.parentID ?? "" }
        return all.filter { !($0.collection.parentID.map(ids.contains) ?? false) }.flatMap { [$0] + (children[$0.id] ?? []).sorted { $0.collection.name < $1.collection.name } }
    }

    var body: some View {
        VStack(spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.s) {
                Text(archive.collections.isEmpty ? "모음 없음" : "모음 \(archive.collections.count)개")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                Spacer()
                if archive.quarantineTotals.files > 0 {
                    Button(action: onQuarantine) { Label("보관함 \(archive.quarantineTotals.files)", systemImage: "tray.full") }
                        .buttonStyle(GlassNavChipStyle(isSelected: false))
                        .help("중복 정리 보관함 — 격리 \(archive.quarantineTotals.files)개 · \(ByteCountFormatter.string(fromByteCount: archive.quarantineTotals.quarantinedBytes, countStyle: .file)) (복원·최종 삭제)")
                }
                Button(action: onHistory) { Label("이동 기록", systemImage: "clock.arrow.circlepath") }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .help("보관·재분류 이동 기록 — 이전 위치·현재 위치·상태·되돌리기")
                Button { archive.openArchiveRoot() } label: { Label("보관 위치 열기", systemImage: "folder") }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .help(archive.archiveRoot.path.abbreviatingTilde)
                Button(action: onCreate) { Label("새 모음", systemImage: "plus") }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
            }
            .font(DS.Typography.caption)
            .padding(.horizontal, DS.Spacing.l)
            if let error = archive.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .padding(.horizontal, DS.Spacing.l)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if archive.collections.isEmpty {
                EmptyStateView(icon: "square.stack.3d.up", title: "아직 모음이 없습니다",
                               subtitle: "수신함에서 파일을 고른 뒤 '모음에 추가'로 만듭니다. 날짜·장소가 달라도 한 모음에 넣을 수 있습니다.")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: DS.Spacing.xxxs) {
                        ForEach(ordered) { summary in
                            Button { onOpen(summary.id) } label: {
                                CollectionRow(summary: summary, root: archive.archiveRoot.path, review: archive.reviews[summary.id])
                                    .padding(.leading, summary.collection.parentID == nil ? 0 : DS.Spacing.xl)
                            }
                                .buttonStyle(.plain)
                                .contextMenu { rowMenu(summary) }
                        }
                    }
                }
            }
        }
        .confirmationDialog("모음 '\(deleting?.collection.name ?? "")'을 지울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let target = deleting, target.storedCount == 0 {
                Button(target.count == 0 ? "빈 모음 삭제" : "모음 삭제(파일은 그대로)", role: .destructive) {
                    if let error = archive.deleteCollection(target.id) { archive.lastError = error }
                    deleting = nil
                }
            }
        } message: {
            if let target = deleting {
                Text(target.storedCount > 0 ? "이 모음 폴더에 실제로 보관된 파일이 \(target.storedCount)개 있어 지울 수 없습니다 — 먼저 '전체 파일 이동'으로 옮기세요. 파일은 지우지 않습니다."
                     : target.count == 0 ? "비어 있는 모음입니다." : "모음과 소속 기록만 지웁니다. 파일은 옮기거나 지우지 않습니다.")
            }
        }
    }

    /// 행 우클릭 — 열기 · 이름 변경 · 전체 이동 · 통합 · Finder · 삭제.
    @ViewBuilder
    private func rowMenu(_ summary: ArchiveCollectionSummary) -> some View {
        Button("열기") { onOpen(summary.id) }
        Button("이름 변경…") { onOpen(summary.id) }
        Button("전체 파일 이동…") { onReclassify(ReclassifyRequest(kind: .move, sources: [summary.id], fileIDs: nil)) }
            .disabled(summary.count == 0)
        Button("다른 모음과 통합…") { onReclassify(ReclassifyRequest(kind: .merge, sources: [summary.id], fileIDs: nil)) }
        Button("Finder에서 열기") {
            archive.loadMembers(summary.id) { members, _, _ in archive.openCollectionFolder(summary.collection, members: members) }
        }
        Button("모음 백업…") { archive.smartBackup.backUpCollections([summary.id]) }   // v0.1.3 B7 — 하위 모음 포함
        Divider()
        Button("모음 삭제…", role: .destructive) { deleting = summary }
    }
}

struct CollectionRow: View {
    let summary: ArchiveCollectionSummary
    var root: String = ""
    var review: ArchiveCollectionReview? = nil

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Group {
                if let cover = summary.coverPath {
                    TrayThumbnail(url: URL(fileURLWithPath: cover), size: 34)
                } else {
                    Image(systemName: "square.stack.3d.up").frame(width: 34, height: 34).foregroundStyle(DS.Color.tertiary)
                }
            }
            VStack(alignment: .leading, spacing: DS.Spacing.xxxs) {
                HStack(spacing: DS.Spacing.xs) {
                    Text(summary.collection.parentID == nil ? summary.collection.name : "↳ \(summary.collection.displayName)")
                        .font(DS.Typography.labelSmall)
                        .foregroundStyle(DS.Color.primary)
                        .lineLimit(1)
                    if let review, review.state != .notAnalyzed {
                        Text(review.state == .suggestionsReady ? "검토 제안" : review.state.label)
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(review.state == .failed ? DS.Color.warning : DS.Color.accent)
                    }
                    Text(summary.collection.parentID != nil ? "세부 모음" : summary.collection.origin == .legacy ? "자동(이전 보관)" : "사용자 지정")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.tertiary)
                    if summary.collection.origin == .legacy && summary.collection.archiveFolder == nil {
                        Text("이전 보관")
                            .font(DS.Typography.captionMedium)
                            .foregroundStyle(DS.Color.secondary)
                            .padding(.horizontal, DS.Spacing.xs)
                            .background(Capsule().fill(DS.Color.surfaceSelected))
                            .help("이전 버전이 연/월 폴더에 보관한 파일을 실제 폴더 그대로 연결한 모음입니다(파일은 옮기지 않음)")
                    }
                }
                Text("\(summary.count)개 · \(CollectionFormat.dateRange(summary.firstDate, summary.lastDate)) · \(CollectionFormat.places(summary.gpsCount, of: summary.count))")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .lineLimit(1)
                Text(status)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                    .lineLimit(1)
                Text(summary.collection.physicalFolder.map { "실제 폴더: \($0)/" } ?? "실제 폴더 없음(보관 전)")
                    .font(DS.Typography.monoSmall)
                    .foregroundStyle(DS.Color.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(summary.collection.physicalFolder.map { (root as NSString).appendingPathComponent($0) } ?? "")
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("모음 \(summary.collection.name), \(summary.count)개")
    }

    private var status: String {
        var parts: [String] = []
        if summary.inboxCount > 0 { parts.append("보관 전 \(summary.inboxCount)") }
        if summary.archivedCount > 0 {
            parts.append("이 폴더에 보관 \(summary.storedCount)")
            if summary.archivedCount > summary.storedCount { parts.append("다른 위치(가상) \(summary.archivedCount - summary.storedCount)") }
        }
        let sources = CollectionFormat.sources(summary.sources)
        if !sources.isEmpty { parts.append(sources) }
        return parts.isEmpty ? "비어 있음" : parts.joined(separator: " · ")
    }
}

/// 고른 파일을 새 모음 또는 기존 모음에 넣는다. 이름은 입력하는 동안 검증한다(빈 이름·중복·폴더 이름).
struct CollectionPickerSheet: View {
    @ObservedObject var archive: SmartArchiveController
    let fileIDs: [String]
    var onCreated: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text(fileIDs.isEmpty ? "새 모음" : "\(fileIDs.count)개를 모음에 추가")
                .font(DS.Typography.sectionHeader)
            Text("날짜·장소·보낸 세션이 달라도 한 모음에 들어갑니다. 파일은 옮기지 않으며, 보관은 모음 화면에서 계획을 확인한 뒤 합니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Spacing.s) {
                TextField("새 모음 이름 (예: 주말 소풍)", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                    .accessibilityLabel("새 모음 이름")
                Button("만들기", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validation != nil)
            }
            Text(error ?? validation ?? "보관 폴더 이름: \(ArchiveCollectionName.folderName(name))")
                .font(DS.Typography.caption)
                .foregroundStyle(error != nil || (validation != nil && !name.isEmpty) ? DS.Color.warning : DS.Color.tertiary)
            if !fileIDs.isEmpty && !archive.collections.isEmpty {
                Divider()
                Text("기존 모음에 추가")
                    .font(DS.Typography.captionSemibold)
                    .foregroundStyle(DS.Color.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                        ForEach(archive.collections) { summary in
                            HStack {
                                Text(summary.collection.name).font(DS.Typography.labelSmall).lineLimit(1)
                                Text("\(summary.count)개").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                                Spacer()
                                Button("추가") {
                                    archive.addToCollection(summary.id, fileIDs: fileIDs)
                                    dismiss()
                                }
                                .buttonStyle(GlassNavChipStyle(isSelected: false))
                                .font(DS.Typography.caption)
                                .accessibilityLabel("\(summary.collection.name)에 추가")
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 440)
    }

    /// 입력 검증 문구(nil이면 만들 수 있음).
    private var validation: String? {
        guard let normalized = ArchiveCollectionName.normalize(name) else { return name.isEmpty ? "모음 이름을 입력하세요" : "모음 이름을 입력하세요" }
        let key = ArchiveCollectionName.key(normalized)
        if let same = archive.collections.first(where: { ArchiveCollectionName.key($0.collection.name) == key }) {
            return "같은 이름의 모음이 있습니다: \(same.collection.name) — 아래 목록에서 추가하세요"
        }
        return nil
    }

    private func create() {
        guard validation == nil else { return }
        switch archive.createCollection(name: name, fileIDs: fileIDs) {
        case .success(let created):
            dismiss()
            onCreated(created.id)
        case .failure(let failure):
            error = failure.description
        }
    }
}
