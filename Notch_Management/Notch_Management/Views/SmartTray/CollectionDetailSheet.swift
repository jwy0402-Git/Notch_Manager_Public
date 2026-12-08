import SwiftUI
import AppKit

// MARK: - 모음 상세 — 이름 · 미리보기 · 구성 · 재분류 · 보관 계획 · 승인 · Finder (v0.1.2_B3, 동일 빌드 수리)
//
// 시트는 모음 ID로만 열린다. 이름 입력·격자 선택은 이 화면의 상태라 백그라운드 분석·목록 갱신이 지우지 않는다.
// 이름은 "이름 저장"(또는 Return)으로만 확정한다 — 이 모음 폴더에 보관된 파일이 있으면 새 이름 폴더로 옮기는 재분류 계획을 먼저 보인다.
// 보관·이동은 계획(Dry Run)을 보고 승인했을 때만 실행한다. "추가"는 가상 소속만(파일 그대로), "이동"은 실제 폴더까지 옮긴다.

struct CollectionDetailSheet: View {
    @ObservedObject var archive: SmartArchiveController
    let collectionID: String
    @Environment(\.dismiss) private var dismiss

    @State private var collection: ArchiveCollection?
    @State private var members: [ArchiveFileRecord] = []
    @State private var sources: [String: ArchiveMembershipSource] = [:]
    /// 파일 → 실제로 들어 있는 모음(물리 모음). 이 모음이 아니면 가상 소속.
    @State private var primaries: [String: String] = [:]
    @State private var filter = ""
    @State private var reclassify: ReclassifyRequest?
    @State private var name = ""
    /// 처음 불러올 때 이름 칸을 채웠는지 — 빈 칸을 "수정 중"으로 오인해 저장된 이름을 못 채우던 결함(B3 GUI에서 발견) 방지.
    @State private var nameLoaded = false
    @State private var nameError: String?
    @State private var selection: Set<String> = []
    @State private var anchor: Int?
    @State private var grid = true
    @State private var options = ArchiveCollectionPlanOptions()
    @State private var plan: ArchiveCollectionPlan?
    @State private var showPlan = false
    @State private var confirmDelete = false
    @State private var message: String?
    /// 수리 2차: 모음 소속인데 실제 파일이 없는 항목(숨기지 않고 "파일 없음"으로 보인다).
    @State private var missing: [ArchiveMissingMember] = []
    /// 안을 보고 있는 폴더 항목(v0.1.3 B8) — nil이면 모음 목록.
    @State private var browsing: ArchiveFileRecord?
    /// 폴더 항목의 실제 내용(파일 수·크기) — DB의 폴더 크기는 0이라 디스크에서 잰다.
    @State private var folderSummaries: [String: ArchiveTreeSummary] = [:]
    /// 이 세부 모음에 소속만 있는 폴더 안 파일(v0.1.3 B9) — 실제 위치는 원래 폴더 그대로다.
    @State private var nestedItems: [ArchiveClassificationItem] = []
    private var missingIDs: Set<String> { Set(missing.map(\.fileID)) }

    private var nameDirty: Bool { collection.map { ArchiveCollectionName.normalize(name) != $0.name } ?? false }
    private var visibleMembers: [ArchiveFileRecord] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return members }
        return members.filter { ($0.bestPath as NSString).lastPathComponent.localizedCaseInsensitiveContains(query) }
    }
    private var storedHere: Int { primaries.values.filter { $0 == collectionID }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            nameRow
            infoRow
            CollectionReviewPanel(archive: archive, collectionID: collectionID, missing: missing, onChanged: reload)
            toolbar
            membersView
            if !nestedItems.isEmpty && browsing == nil { nestedSection }
            Divider()
            archiveSection
            footer
        }
        .padding(DS.Spacing.xl)
        .frame(width: 720, height: 680)
        .onAppear(perform: reload)
        .onChange(of: options) { _ in replan() }
        .onChange(of: archive.archiveRoot) { _ in replan() }
        .onChange(of: archive.lastBatch) { batch in if batch?.collectionID == collectionID { reload() } }
        .confirmationDialog("모음 '\(collection?.name ?? "")'을 지울까요?", isPresented: $confirmDelete) {
            if storedHere == 0 {
                Button(members.isEmpty ? "빈 모음 삭제" : "모음 삭제(파일은 그대로)", role: .destructive) {
                    if let error = archive.deleteCollection(collectionID) { message = error } else { dismiss() }
                }
            }
        } message: {
            Text(storedHere > 0 ? "이 모음 폴더에 실제로 보관된 파일이 \(storedHere)개 있어 지울 수 없습니다 — 먼저 '전체 파일 이동'으로 다른 모음에 옮기세요. 파일은 지우지 않습니다."
                 : members.isEmpty ? "비어 있는 모음입니다." : "모음과 소속 기록만 지웁니다. 수신함·보관 폴더의 파일은 옮기거나 지우지 않습니다.")
        }
        .sheet(item: $reclassify, onDismiss: reload) { request in
            ReclassifySheet(archive: archive, request: request)
        }
    }

    // MARK: 이름

    private var nameRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(DS.Color.secondary)
                TextField("모음 이름", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.labelSmall)
                    .onSubmit(commitName)
                    .accessibilityLabel("모음 이름")
                if nameDirty {
                    Button("이름 저장", action: commitName)
                        .keyboardShortcut(.defaultAction)
                        .disabled(ArchiveCollectionName.normalize(name) == nil)
                    Button("취소") { name = collection?.name ?? ""; nameError = nil }
                }
            }
            if let nameError {
                Text(nameError).font(DS.Typography.caption).foregroundStyle(DS.Color.warning)
            } else if nameDirty {
                Text(storedHere > 0 ? "저장하면 이 모음 폴더에 보관된 \(storedHere)개를 새 이름의 폴더로 옮기는 계획을 먼저 보여 줍니다(승인 전에는 바뀌지 않음)."
                                    : "저장하면 이름이 바뀝니다 — 이 모음 폴더에 실제로 보관된 파일은 없습니다.")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            }
        }
    }

    private func commitName() {
        guard nameDirty else { return }
        // 세부 모음이 있는 상위 모음은 이름만 바꾼다 — 실제 폴더를 옮기면 세부 모음(하위 폴더)과 어긋난다(수리 2차).
        let hasSubgroups = archive.collections.contains { $0.collection.parentID == collectionID }
        if storedHere > 0, !hasSubgroups, let normalized = ArchiveCollectionName.normalize(name) {
            // 실제 폴더까지 — 재분류 계획(검토·승인) → 저널 이동기.
            reclassify = ReclassifyRequest(kind: .rename(collectionID: collectionID, newName: normalized), sources: [collectionID], fileIDs: nil)
            return
        }
        if let error = archive.renameCollection(collectionID, to: name) {
            nameError = error
        } else {
            nameError = nil
            collection = archive.collection(id: collectionID)
            name = collection?.name ?? name
            replan()
        }
    }

    // MARK: 정보 · 도구

    private var infoRow: some View {
        let dates = members.map { $0.metadata.captureDate ?? $0.receivedAt }
        let gps = members.filter { $0.metadata.latitude != nil }.count
        var counts: [ArchiveMembershipSource: Int] = [:]
        sources.values.forEach { counts[$0, default: 0] += 1 }
        let virtual = members.filter { $0.lifecycle == .archived && primaries[$0.id] != collectionID }.count
        return Text("\(members.count)개 · \(CollectionFormat.dateRange(dates.min(), dates.max())) · \(CollectionFormat.places(gps, of: members.count)) · 이 폴더에 보관 \(storedHere) · 다른 위치(가상) \(virtual) · \(CollectionFormat.sources(counts))")
            .font(DS.Typography.caption)
            .foregroundStyle(DS.Color.tertiary)
            .lineLimit(1)
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack(spacing: DS.Spacing.s) {
                Picker("", selection: $grid) {
                    Image(systemName: "square.grid.2x2").tag(true)
                    Image(systemName: "list.bullet").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 80)
                .accessibilityLabel("보기 방식")
                TextField("파일 이름 필터", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                    .accessibilityLabel("파일 이름 필터")
                Button(allVisibleSelected ? "선택 해제" : (filter.isEmpty ? "모두 선택" : "필터 결과 모두 선택")) {
                    let ids = Set(visibleMembers.map(\.id))
                    if allVisibleSelected { selection.subtract(ids) } else { selection.formUnion(ids) }
                }
                .keyboardShortcut("a", modifiers: .command)
                .buttonStyle(.plain)
                Spacer()
                manageMenu
            }
            if !selection.isEmpty { selectionActions }
        }
        .font(DS.Typography.caption)
    }

    private var allVisibleSelected: Bool { !visibleMembers.isEmpty && visibleMembers.allSatisfy { selection.contains($0.id) } }

    private var selectionActions: some View {
        HStack(spacing: DS.Spacing.s) {
            Text("선택: \(selection.count)개").foregroundStyle(DS.Color.secondary)
            Button("다른 모음으로 이동…") {
                reclassify = ReclassifyRequest(kind: .move, sources: [collectionID], fileIDs: orderedSelection)
            }
            .help("실제 파일을 대상 모음 폴더로 옮기고 이 모음에서 뺍니다(검토 후 승인)")
            Menu("모음에 추가") {
                ForEach(archive.collections.filter { $0.id != collectionID }) { other in
                    Button(other.collection.name) {
                        archive.addToCollection(other.id, fileIDs: orderedSelection)
                        message = "'\(other.collection.name)'에 가상 소속으로 추가했습니다 — 실제 파일은 옮기지 않았고 Finder 위치도 그대로입니다."
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("가상 소속만 더합니다 — 파일을 복사하거나 옮기지 않습니다")
            Button("새 모음 만들기…") {
                reclassify = ReclassifyRequest(kind: .newCollection, sources: [collectionID], fileIDs: orderedSelection)
            }
            .help("고른 파일로 새 모음을 만들고 그 폴더로 옮깁니다(나누기)")
            Button("Finder에서 보기") {
                let paths = members.filter { selection.contains($0.id) }.compactMap(\.currentPath).filter { FileManager.default.fileExists(atPath: $0) }
                archive.open(paths.isEmpty ? .missing : .files(Array(paths.prefix(ArchiveFinder.revealLimit))))
            }
            Button("모음에서 빼기") {
                if let error = archive.removeFromCollection(collectionID, fileIDs: orderedSelection) {
                    message = error
                } else {
                    selection.removeAll()
                    reload()
                }
            }
            .help("소속만 뺍니다(다시 제안되지 않음). 이 모음 폴더에 보관된 파일은 '다른 모음으로 이동'을 쓰세요.")
        }
    }

    private var orderedSelection: [String] { members.map(\.id).filter { selection.contains($0) } }

    private var manageMenu: some View {
        Menu("모음 관리") {
            Button("전체 파일 이동…") { reclassify = ReclassifyRequest(kind: .move, sources: [collectionID], fileIDs: nil) }
                .disabled(members.isEmpty)
            Button("다른 모음과 통합…") { reclassify = ReclassifyRequest(kind: .merge, sources: [collectionID], fileIDs: nil) }
            Button("모음 폴더 열기") { if let collection { archive.openCollectionFolder(collection, members: members) } }
            Divider()
            Button("모음 삭제…", role: .destructive) { confirmDelete = true }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: 폴더 안 파일의 소속(논리 분류)

    private var nestedSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            let missingCount = nestedItems.filter { $0.path == nil }.count
            Text("폴더 안 파일 \(nestedItems.count)개 — 소속만 있고 실제 위치는 받은 폴더 그대로입니다" + (missingCount > 0 ? " · 원본 없음 \(missingCount)" : ""))
                .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                .accessibilityIdentifier("collection.nestedMembers")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(nestedItems) { item in
                        HStack(spacing: DS.Spacing.s) {
                            TrayThumbnail(url: URL(fileURLWithPath: item.path ?? ""), size: 22)
                            Text(item.fileName).font(DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
                            Text(item.sourceGroup ?? "").font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.head)
                            Text(item.captureDate.map { ArchiveDetailFormat.time($0) } ?? "촬영일 없음").font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
                            if item.path == nil {
                                Text("원본 없음").font(DS.Typography.labelMicro).padding(.horizontal, 4)
                                    .background(Capsule().fill(DS.Color.warning.opacity(0.85))).foregroundStyle(.white)
                                    .help("받은 폴더가 옮겨졌거나 파일이 지워졌습니다. 소속 기록은 그대로 두었습니다 — 다른 파일을 임의로 잇지 않습니다.")
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .contextMenu {
                            if let path = item.path { Button("Finder에서 보기") { archive.open(.files([path])) } }
                            Button("이 세부 모음에서 빼기(파일은 그대로)") {
                                guard let parentID = collection?.parentID else { return }
                                archive.removeNestedMember(item, parentID: parentID) { reload() }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 110)
        }
    }

    // MARK: 미리보기

    @ViewBuilder private var membersView: some View {
        if let folder = browsing {
            CollectionFolderBrowser(root: folder.bestPath) { browsing = nil }
                .frame(maxHeight: .infinity)
        } else {
            memberList
        }
    }

    /// 폴더 항목: 한 번 클릭은 선택, 두 번 클릭·메뉴 "폴더 열기"는 안으로 들어간다(선택 상태는 그대로 — 두 번 클릭의 두 토글이 상쇄된다).
    private func openFolder(_ record: ArchiveFileRecord) {
        guard record.isDirectory else { return }
        browsing = record
    }

    @ViewBuilder private func memberMenu(_ record: ArchiveFileRecord) -> some View {
        if record.isDirectory { Button("폴더 열기") { openFolder(record) } }
        Button("Finder에서 보기") { archive.reveal(record) }
        Button("상세 보기") { message = "\((record.bestPath as NSString).lastPathComponent) — \(detail(record))" }
        Divider()
        Button(selection.contains(record.id) ? "선택 해제" : "선택") {
            if selection.contains(record.id) { selection.remove(record.id) } else { selection.insert(record.id) }
        }
        if record.lifecycle != .archived {
            Button(record.isDirectory ? "폴더 보관 계획 보기" : "보관 계획 보기") { showPlan = true }
        }
        Button("다른 모음으로 이동…") { reclassify = ReclassifyRequest(kind: .move, sources: [collectionID], fileIDs: [record.id]) }
    }

    private var memberList: some View {
        ScrollView {
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: DS.Spacing.s)], spacing: DS.Spacing.s) {
                    ForEach(Array(visibleMembers.enumerated()), id: \.element.id) { index, record in
                        tile(record).onTapGesture { tap(index, record) }
                            .simultaneousGesture(TapGesture(count: 2).onEnded { openFolder(record) })
                            .contextMenu { memberMenu(record) }
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(visibleMembers.enumerated()), id: \.element.id) { index, record in
                        listRow(record).onTapGesture { tap(index, record) }
                            .simultaneousGesture(TapGesture(count: 2).onEnded { openFolder(record) })
                            .contextMenu { memberMenu(record) }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .overlay {
            if members.isEmpty {
                EmptyStateView(icon: "photo.on.rectangle", title: "비어 있는 모음", subtitle: "수신함에서 파일을 고른 뒤 '모음에 추가'로 넣습니다")
            }
        }
    }

    /// 클릭은 토글, Shift-클릭은 기준부터 범위 추가(트레이와 같은 규칙).
    private func tap(_ index: Int, _ record: ArchiveFileRecord) {
        if NSEvent.modifierFlags.contains(.shift), let anchor {
            selection.formUnion(TraySelection.range(ids: visibleMembers.map(\.id), from: anchor, to: index))
        } else {
            if selection.contains(record.id) { selection.remove(record.id) } else { selection.insert(record.id) }
            anchor = index
        }
    }

    private func tile(_ record: ArchiveFileRecord) -> some View {
        VStack(spacing: 2) {
            TrayThumbnail(url: URL(fileURLWithPath: record.bestPath), size: 72)
                .frame(width: 80, height: 80)
                .overlay(alignment: .bottom) {
                    if missingIDs.contains(record.id) {
                        Text("파일 없음").font(DS.Typography.labelMicro).padding(.horizontal, 4)
                            .background(Capsule().fill(DS.Color.warning.opacity(0.85))).foregroundStyle(.white)
                    }
                }
            Text((record.bestPath as NSString).lastPathComponent).font(DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
            Text(record.isDirectory ? folderCaption(record) : (record.metadata.captureDate.map { ArchiveDetailFormat.time($0) } ?? "촬영일 없음"))
                .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1)
        }
        .padding(DS.Spacing.xxs)
        .background(RoundedRectangle(cornerRadius: 8).fill(selection.contains(record.id) ? DS.Color.accent.opacity(0.18) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selection.contains(record.id) ? DS.Color.accent : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .help(detail(record))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection.contains(record.id) ? .isSelected : [])
        .accessibilityHint(record.isDirectory ? "두 번 클릭하면 폴더 안을 봅니다" : "")
    }

    private func folderCaption(_ record: ArchiveFileRecord) -> String {
        guard let s = folderSummaries[record.id] else { return "폴더" }
        return "폴더 · 파일 \(s.fileCount)개 · \(ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file))"
    }

    private func listRow(_ record: ArchiveFileRecord) -> some View {
        HStack(spacing: DS.Spacing.s) {
            TrayThumbnail(url: URL(fileURLWithPath: record.bestPath), size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text((record.bestPath as NSString).lastPathComponent).font(DS.Typography.labelMicro).lineLimit(1)
                Text(detail(record)).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, DS.Spacing.xs)
        .background(RoundedRectangle(cornerRadius: 6).fill(selection.contains(record.id) ? DS.Color.accent.opacity(0.18) : .clear))
        .contentShape(Rectangle())
    }

    /// 크기 · 촬영 · 수신함에 들어온 시각 · 위치 · 보낸 기기 · 소속 출처 · 상태.
    private func detail(_ r: ArchiveFileRecord) -> String {
        if let m = missing.first(where: { $0.fileID == r.id }) {
            return "파일 없음 — \(m.lifecycle == .removed ? "수신함에서 삭제됨" : "기록된 위치에 없음")(\(ArchiveDetailFormat.shortPath(m.lastKnownPath)))"
                + (m.twinInCollection ? " · 같은 내용의 파일이 이 모음에 있음" : m.twinID != nil ? " · 같은 내용의 파일이 다른 곳에 있음" : "")
        }
        var parts = [r.isDirectory ? folderCaption(r) + (folderSummaries[r.id].map { " · 하위 폴더 \($0.folderCount)개" } ?? "")
                                   : ByteCountFormatter.string(fromByteCount: r.size, countStyle: .file)]
        if let c = r.metadata.captureDate { parts.append("촬영 \(ArchiveDetailFormat.time(c))") }
        if let e = r.inboxEnteredAt { parts.append("받음 \(ArchiveDetailFormat.time(e))") }
        parts.append(r.metadata.latitude != nil ? "위치 있음" : "위치 없음")
        if let d = r.sourceDevice { parts.append(d) }
        if let s = sources[r.id] { parts.append(s.label) }
        if r.lifecycle == .archived {
            if let primary = primaries[r.id], primary != collectionID {
                parts.append("가상 소속 — 실제 위치: '\(archive.collections.first { $0.id == primary }?.collection.name ?? "다른 모음")' 폴더")
            } else if primaries[r.id] == collectionID {
                parts.append("이 모음 폴더에 보관")
            }
            parts.append(ArchiveDetailFormat.shortPath(r.bestPath))
        } else {
            parts.append("수신함(보관 전)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 보관 계획

    private var archiveSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.s) {
                Text("보관 위치").foregroundStyle(DS.Color.tertiary)
                Text(archive.archiveRoot.path.abbreviatingTilde).font(DS.Typography.monoSmall).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("열기") { archive.openArchiveRoot() }
                Button("변경…") { archive.chooseArchiveRoot() }
            }
            HStack(spacing: DS.Spacing.l) {
                Toggle("연/월 하위 폴더", isOn: Binding(get: { options.dateSubfolders }, set: { on in
                    options.dateSubfolders = on
                    archive.setDateSubfolders(collectionID, on)
                }))
                .help("켜면 모음 폴더 아래에 촬영 연/월 폴더를 만듭니다. 모음은 그대로 하나입니다.")
                if members.contains(where: { $0.lifecycle == .archived }) {
                    Toggle("이미 보관된 파일도 모음 폴더로 옮기기", isOn: $options.relocateArchived)
                        .help("기본은 꺼짐 — 이전 보관 폴더의 파일을 이 모음 폴더로 옮깁니다. 되돌리면 이전 보관 폴더로 돌아갑니다.")
                }
            }
            .toggleStyle(.checkbox)
            if let plan { planSummary(plan) } else { Text("계획 계산 중…").foregroundStyle(DS.Color.tertiary) }
            if let batch = archive.lastBatch, batch.collectionID == collectionID { resultBanner(batch) }
            if let message { Text(message).foregroundStyle(DS.Color.warning) }
        }
        .font(DS.Typography.caption)
    }

    private func planSummary(_ plan: ArchiveCollectionPlan) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("\(plan.root.abbreviatingTilde)/\(plan.expectedFolders.first ?? plan.folder)\(plan.expectedFolders.count > 1 ? " 외 \(plan.expectedFolders.count - 1)개 폴더" : "")",
                  systemImage: "folder")
                .font(DS.Typography.monoSmall)
                .lineLimit(1).truncationMode(.middle)
            if plan.folderDiffersFromName {
                // B3 수리 GUI QA: 예전 문구("이름을 바꿔도 같은 폴더")는 실제 폴더까지 바꾸는 지금 동작과 맞지 않았다.
                Text("이 모음의 실제 보관 폴더는 '\(plan.folder)'입니다 — 이름을 저장하면 이 폴더의 보관 파일을 새 이름 폴더로 옮기는 계획을 먼저 보여 줍니다.")
                    .foregroundStyle(DS.Color.tertiary)
            }
            Text("이동 \(plan.moving.count)개\(plan.movingFolders > 0 ? " — 폴더 \(plan.movingFolders)개(안의 파일 \(plan.movingNestedFiles)개) 포함" : "")(\(ByteCountFormatter.string(fromByteCount: plan.movingBytes, countStyle: .file))) · 이름 충돌 \(plan.renamedCount) · 중복 \(plan.duplicateCount) · 그대로 \(plan.keptCount) · 확인 필요 \(plan.reviewCount)")
                .foregroundStyle(DS.Color.secondary)
            if let issue = plan.blockingIssue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning) }
            Button(showPlan ? "계획 접기" : "계획 자세히(파일별 결과)") { showPlan.toggle() }
                .buttonStyle(.plain).foregroundStyle(DS.Color.accent)
            if showPlan {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(plan.entries) { entry in
                            Text("\(entry.fileName)\(entry.isDirectory ? " [폴더 · 파일 \(entry.nestedFiles)개]" : "") → \(entry.status.willMove ? entry.destinationName : "—") · \(entry.status.label)")
                                .font(DS.Typography.labelMicro)
                                .foregroundStyle(entry.status.needsReview ? DS.Color.warning : DS.Color.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                .frame(maxHeight: 90)
            }
        }
    }

    private func resultBanner(_ batch: SmartArchiveBatchResult) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: batch.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(batch.failures.isEmpty ? DS.Color.success : DS.Color.warning)
            Text(batch.undone ? "되돌렸습니다" : "\(batch.moved)개를 보관했습니다" + (batch.failures.isEmpty ? "" : " · 실패 \(batch.failures.count)"))
                .help(batch.failures.joined(separator: "\n"))
            Spacer()
            if !batch.undone {
                if !batch.failedFileIDs.isEmpty {
                    Button("실패한 \(batch.failedFileIDs.count)개 다시 시도") { retry(batch.failedFileIDs) }
                }
                Button("되돌리기") { archive.undoLastBatch() }
            }
        }
        .padding(DS.Spacing.xs)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    // MARK: 아래 줄

    private var footer: some View {
        let moving = plan?.moving.count ?? 0
        let blocked = plan?.blockingIssue != nil
        return HStack(spacing: DS.Spacing.s) {
            Button("모음 폴더 열기") {
                if let collection { archive.openCollectionFolder(collection, members: members) }
            }
            .buttonStyle(GlassNavChipStyle(isSelected: false))
            Text(nameDirty ? "이름을 저장하거나 취소한 뒤 보관할 수 있습니다"
                 : blocked ? "보관 위치 문제를 먼저 해결해야 합니다(위 경고)"
                 : archive.isWorking ? "다른 작업이 끝나면 보관할 수 있습니다"
                 : moving == 0 ? ((plan?.reviewCount ?? 0) > 0 ? "옮길 수 있는 항목이 없습니다 — 확인 필요 \(plan?.reviewCount ?? 0)개('계획 자세히'에서 이유 확인)" : "옮길 항목이 없습니다(모두 이미 보관됨)")
                 : "계획대로 옮깁니다(덮어쓰지 않음 · 되돌리기 가능)")
                .foregroundStyle(DS.Color.tertiary)
                .lineLimit(1)
            Spacer()
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("보관하기 — \(moving)개 이동") {
                guard let collection, let plan else { return }
                archive.archiveCollection(collection, plan: plan)
            }
            .buttonStyle(BridgeSendButtonStyle(enabled: moving > 0 && !nameDirty && !blocked && !archive.isWorking))
            .disabled(moving == 0 || nameDirty || blocked || archive.isWorking)
        }
        .font(DS.Typography.caption)
    }

    // MARK: 불러오기 · 계획

    private func reload() {
        collection = archive.collection(id: collectionID)
        if let collection {
            if !nameLoaded || !nameDirty { name = collection.name; nameLoaded = true }
            options.dateSubfolders = collection.dateSubfolders
        }
        archive.loadMissingMembers(collectionID) { missing = $0 }
        archive.nestedMembers(of: collectionID) { nestedItems = $0 }
        archive.loadMembers(collectionID) { loaded, loadedSources, loadedPrimaries in
            members = loaded
            sources = loadedSources
            primaries = loadedPrimaries
            selection.formIntersection(Set(loaded.map(\.id)))   // B3: 파일마다 전체 목록을 훑던 O(n²) 재필터
            if let open = browsing, !loaded.contains(where: { $0.id == open.id && $0.bestPath == open.bestPath }) { browsing = nil }
            measureFolders(loaded)
            replan()
        }
    }

    /// 폴더 항목의 실제 내용을 메인 스레드 밖에서 잰다(표시 전용).
    private func measureFolders(_ records: [ArchiveFileRecord]) {
        let folders = records.filter(\.isDirectory).map { (id: $0.id, path: $0.bestPath) }
        guard !folders.isEmpty else { folderSummaries = [:]; return }
        Task.detached(priority: .utility) {
            var result: [String: ArchiveTreeSummary] = [:]
            for folder in folders { if let s = ArchiveTree.measure(folder.path) { result[folder.id] = s } }
            let measured = result
            await MainActor.run { folderSummaries = measured }
        }
    }

    private func replan() {
        guard let collection = archive.collection(id: collectionID) else { return }
        archive.planCollection(collection, members: members, options: options) { plan = $0 }
    }

    private func retry(_ fileIDs: [String]) {
        guard let collection = archive.collection(id: collectionID) else { return }
        let subset = members.filter { fileIDs.contains($0.id) }
        archive.planCollection(collection, members: subset, options: options) { retryPlan in
            archive.archiveCollection(collection, plan: retryPlan)
        }
    }
}
