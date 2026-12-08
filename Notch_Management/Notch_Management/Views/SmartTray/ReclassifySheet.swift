import SwiftUI
import AppKit

// MARK: - 재분류 검토 — 이동 · 새 모음 · 통합 · 이름 바꾸기 (v0.1.2_B3 동일 빌드 수리)
//
// 실제 파일을 옮기기 전에 원래/대상 모음, 파일별 원래 경로 → 최종 경로, 충돌·중복, 공간·권한, 소속 변화를 보여 준다.
// 사용자는 파일을 하나씩 뺄 수 있다. 승인 버튼을 누르기 전에는 파일 시스템을 바꾸지 않는다(계획은 Dry Run).
// 실행은 컨트롤러 → Core 실행기(저널 이동기) 한 경로 — 덮어쓰기 없음 · SHA-256 검증 · 중단 복구 · 되돌리기.

struct ReclassifySheet: View {
    @ObservedObject var archive: SmartArchiveController
    let request: ReclassifyRequest
    /// 결과에서 대상 모음을 여는 동작 — 넘겨준 화면(File Tray)에서만 버튼을 보인다(모음 상세 안에서는 열 수 없어 숨김).
    var onOpenCollection: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var sources: [String]
    @State private var targetChoice: String?
    @State private var newName: String
    @State private var options = ArchiveReclassifyOptions()
    @State private var fileIDs: [String] = []
    @State private var plan: ArchiveReclassifyPlan?
    @State private var planning = false
    @State private var planTask: DispatchWorkItem?
    @State private var result: ArchiveReclassifyResult?
    @State private var errorText: String?

    private static let newTarget = "__new__"

    init(archive: SmartArchiveController, request: ReclassifyRequest, onOpenCollection: ((String) -> Void)? = nil) {
        self.archive = archive
        self.request = request
        self.onOpenCollection = onOpenCollection
        _sources = State(initialValue: request.sources)
        switch request.kind {
        case .rename(_, let name): _newName = State(initialValue: name); _targetChoice = State(initialValue: nil)
        case .newCollection: _newName = State(initialValue: ""); _targetChoice = State(initialValue: Self.newTarget)
        default: _newName = State(initialValue: ""); _targetChoice = State(initialValue: request.presetTarget)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            header
            if case .rename = request.kind { renameRow } else { sourceRow; targetRow }
            optionsRow
            if let plan { summary(plan) } else { Text(planning ? "계획 계산 중…" : "대상을 고르면 계획을 계산합니다").foregroundStyle(DS.Color.tertiary) }
            Divider()
            entryList
            Divider()
            if let result { resultBanner(result) } else { confirmation }
            if let errorText { Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning) }
            footer
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.xl)
        .frame(width: 720, height: 660)
        .onAppear(perform: loadFiles)
        .onChange(of: options) { _ in schedulePlan() }
        .onChange(of: targetChoice) { _ in schedulePlan() }
        .onChange(of: newName) { _ in schedulePlan(delay: 0.3) }
        .onChange(of: sources) { _ in loadFiles() }
    }

    // MARK: 머리 · 원래 · 대상

    private var header: some View {
        HStack {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(DS.Color.secondary)
            Text(request.title).font(DS.Typography.sectionHeader)
            Spacer()
            if planning { ProgressView().controlSize(.small) }
        }
    }

    private func name(_ id: String) -> String { archive.collections.first { $0.id == id }?.collection.name ?? "모음" }

    private var sourceRow: some View {
        HStack(spacing: DS.Spacing.xs) {
            Text("원래 모음").foregroundStyle(DS.Color.tertiary)
            ForEach(sources, id: \.self) { id in
                HStack(spacing: 2) {
                    Text(name(id)).lineLimit(1)
                    if request.kind == .merge && sources.count > 1 {
                        Button { sources.removeAll { $0 == id } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("\(name(id)) 빼기")
                    }
                }
                .padding(.horizontal, DS.Spacing.xs)
                .background(Capsule().fill(DS.Color.surfaceSelected))
            }
            if request.kind == .merge {
                Menu("통합할 모음 추가") {
                    ForEach(archive.collections.filter { !sources.contains($0.id) && $0.id != targetChoice }) { s in
                        Button("\(s.collection.name) (\(s.count)개)") { sources.append(s.id) }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Spacer()
            Text("\(fileIDs.count)개").foregroundStyle(DS.Color.secondary)
        }
    }

    private var targetRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Text("대상 모음").foregroundStyle(DS.Color.tertiary)
            if request.kind != .newCollection {
                Picker("", selection: $targetChoice) {
                    Text("고르세요…").tag(String?.none)
                    ForEach(archive.collections.filter { !sources.contains($0.id) }) { s in
                        Text("\(s.collection.name) (\(s.count)개)").tag(Optional(s.id))
                    }
                    Text("새 모음…").tag(Optional(Self.newTarget))
                }
                .labelsHidden()
                .frame(width: 260)
                .accessibilityLabel("대상 모음")
            }
            if targetChoice == Self.newTarget {
                TextField("새 모음 이름 (예: 주말 여행)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .accessibilityLabel("새 모음 이름")
            }
            Spacer()
        }
    }

    private var renameRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Text("이름").foregroundStyle(DS.Color.tertiary)
            if case .rename(let id, _) = request.kind { Text(name(id)).lineLimit(1) }
            Image(systemName: "arrow.right").foregroundStyle(DS.Color.tertiary)
            TextField("새 이름", text: $newName).textFieldStyle(.roundedBorder).frame(width: 260).accessibilityLabel("새 모음 이름")
            Spacer()
            Text("보관된 파일 \(fileIDs.count)개").foregroundStyle(DS.Color.secondary)
        }
    }

    // MARK: 정책

    private var optionsRow: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack(spacing: DS.Spacing.l) {
                Toggle("연/월 하위 폴더", isOn: $options.dateSubfolders)
                    .help("기본은 꺼짐 — 모음 폴더 하나에 모읍니다. 켜면 모음 폴더 아래 촬영 연/월 폴더를 만듭니다.")
                Toggle("비게 된 원래 폴더 정리", isOn: $options.cleanEmptyFolders)
                    .help("옮긴 뒤 완전히 빈 폴더만 지웁니다(다른 파일이 남은 폴더·보관 위치 자체는 그대로).")
            }
            .toggleStyle(.checkbox)
            HStack(spacing: DS.Spacing.l) {
                Picker("같은 이름·다른 내용", selection: $options.nameConflict) {
                    ForEach(ArchiveConflictPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .frame(width: 300)
                Picker("같은 이름·같은 내용", selection: $options.duplicate) {
                    ForEach(ArchiveConflictPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .frame(width: 300)
            }
            .help("어떤 경우에도 기존 파일을 덮어쓰지 않습니다.")
        }
    }

    // MARK: 요약

    private func summary(_ plan: ArchiveReclassifyPlan) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label("\(plan.root.abbreviatingTilde)/\(plan.expectedFolders.first ?? plan.folder)/\(plan.expectedFolders.count > 1 ? " 외 \(plan.expectedFolders.count - 1)개 폴더" : "")",
                  systemImage: "folder")
                .font(DS.Typography.monoSmall).lineLimit(1).truncationMode(.middle)
            if let previous = plan.previousFolder, previous != plan.folder {
                Text("실제 폴더: \(previous)/ → \(plan.folder)/").foregroundStyle(DS.Color.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text("선택 \(plan.entries.count)개 · 총 \(bytes(plan.totalBytes)) · 이동 \(plan.moving.count)개(\(bytes(plan.movingBytes))) · 모음만 바꿈 \(plan.reassigning.count) · 새 이름 \(plan.renamedCount) · 건너뜀 \(plan.skippedCount) · 확인 필요 \(plan.reviewCount) · 뺌 \(plan.excludedCount)")
                .foregroundStyle(DS.Color.secondary)
            Text("공간: \(plan.availableBytes.map { "남음 \(bytes($0))" } ?? "확인 불가")\(plan.crossVolumeBytes > 0 ? " · 다른 볼륨 복사 \(bytes(plan.crossVolumeBytes))" : " · 같은 볼륨(복사 없이 이름 바꾸기)") · 쓰기 권한 \(plan.blockingIssues.contains { $0.contains("권한") } ? "없음" : "확인됨")")
                .foregroundStyle(DS.Color.tertiary)
            ForEach(plan.blockingIssues, id: \.self) { Label($0, systemImage: "exclamationmark.octagon").foregroundStyle(DS.Color.warning) }
            ForEach(plan.warnings, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(DS.Color.tertiary) }
        }
    }

    private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    // MARK: 파일별

    private var entryList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(plan?.entries ?? []) { entry in entryRow(entry) }
            }
        }
        .frame(maxHeight: .infinity)
        .overlay { if (plan?.entries ?? []).isEmpty && !planning { Text("옮길 파일이 없습니다").foregroundStyle(DS.Color.tertiary) } }
    }

    private func entryRow(_ entry: ArchiveReclassifyEntry) -> some View {
        let included = !options.excluded.contains(entry.fileID)
        return HStack(spacing: DS.Spacing.s) {
            Toggle("", isOn: Binding(get: { included }, set: { on in
                if on { options.excluded.remove(entry.fileID) } else { options.excluded.insert(entry.fileID) }
            }))
            .toggleStyle(.checkbox).labelsHidden()
            .accessibilityLabel("\(entry.fileName) 포함")
            TrayThumbnail(url: URL(fileURLWithPath: entry.sourcePath ?? entry.destinationPath), size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.fileName).font(DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
                Text("\(shortDir(entry.sourcePath)) → \(entry.status.changes ? relative(entry.destinationPath) : "그대로")")
                    .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
                if let same = entry.sameContentAs {
                    Text("같은 내용이 이미 있음: \(relative(same))").font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1)
                }
            }
            Spacer()
            Text(entry.renamed ? "새 이름 \(entry.destinationName)" : entry.status.label)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(entry.status.needsReview ? DS.Color.warning : DS.Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, DS.Spacing.xs)
        .opacity(entry.status.changes ? 1 : 0.6)
        .help(entry.currentPrimaryName.map { "지금 실제 위치: '\($0)' 모음 폴더" } ?? "")
    }

    private func relative(_ path: String) -> String {
        let root = archive.archiveRoot.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path.abbreviatingTilde
    }

    private func shortDir(_ path: String?) -> String {
        guard let path else { return "위치 없음" }
        let dir = (path as NSString).deletingLastPathComponent
        return dir.hasPrefix(archive.archiveRoot.path) ? relative(dir) + "/" : "수신함"
    }

    // MARK: 확인 · 결과

    private var targetLabel: String {
        if let plan { return plan.targetName.isEmpty ? "새 모음" : plan.targetName }
        return "대상 모음"
    }

    @ViewBuilder
    private var confirmation: some View {
        if plan == nil {
            Text(planning ? "계획을 계산하는 중입니다 — 아직 아무것도 바뀌지 않았습니다."
                          : "대상 모음을 고르면 옮길 파일과 파일별 최종 경로를 먼저 보여 줍니다 — 아직 아무것도 바뀌지 않았습니다.")
                .foregroundStyle(DS.Color.tertiary)
        } else {
            confirmationText
        }
    }

    private var confirmationText: some View {
        let n = plan?.changing.count ?? 0
        let moving = plan?.moving.count ?? 0
        let text: String
        if case .rename = request.kind {
            text = plan?.isNameOnly == true
                ? "모음 이름만 '\(plan?.previousName ?? "")'에서 '\(targetLabel)'(으)로 바꿉니다 — 이 모음 폴더에 실제로 보관된 파일이 없습니다."
                : "모음 이름을 '\(plan?.previousName ?? "")'에서 '\(targetLabel)'(으)로 바꾸고, 이 모음 폴더에 보관된 \(moving)개 파일을 '\(plan?.folder ?? "")/' 폴더로 옮깁니다. 같은 폴더의 다른 파일은 그대로 둡니다."
        } else {
            text = "선택한 \(n)개 파일을 '\(targetLabel)' 모음으로 이동합니다. 기존 폴더에서 파일이 이동되며, Finder에서도 새로운 보관 위치에 표시됩니다."
                + " 원래 모음에서는 빠지고(다시 제안되지 않음) 다른 모음의 가상 소속은 그대로입니다."
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(text).foregroundStyle(DS.Color.primary).fixedSize(horizontal: false, vertical: true)
            Text("덮어쓰지 않습니다 · 다른 볼륨은 복사 → SHA-256 확인 → 원본 재확인 후 정리 · 중간에 앱이 꺼져도 다음 실행 때 복구 · 되돌리기 가능")
                .foregroundStyle(DS.Color.tertiary)
        }
    }

    private func resultBanner(_ result: ArchiveReclassifyResult) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.failures.isEmpty ? DS.Color.success : DS.Color.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.renamedOnly ? "이름을 바꿨습니다" : "\(result.succeeded.count)개 완료 · 실패 \(result.failures.count)")
                if !result.cleanup.removed.isEmpty || !result.cleanup.keptDSStoreOnly.isEmpty {
                    Text("빈 폴더 정리 \(result.cleanup.removed.count)개\(result.cleanup.keptDSStoreOnly.isEmpty ? "" : " · .DS_Store만 남은 폴더 \(result.cleanup.keptDSStoreOnly.count)개는 그대로")")
                        .foregroundStyle(DS.Color.tertiary)
                }
                ForEach(result.failures.prefix(3), id: \.fileID) { Text($0.error?.description ?? "").foregroundStyle(DS.Color.warning).lineLimit(1) }
            }
            Spacer()
            if !result.renamedOnly, archive.lastBatch?.batchID == result.batchID, archive.lastBatch?.undone == false {
                Button("되돌리기") { archive.undoLastBatch() }
            }
            if let id = result.targetCollectionID, let onOpenCollection {
                Button("대상 모음 열기") { dismiss(); onOpenCollection(id) }
            }
        }
        .padding(DS.Spacing.xs)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private var footer: some View {
        let canRun = plan?.canExecute == true && result == nil && !archive.isWorking && !planning
        return HStack {
            Text(result == nil ? "승인 전에는 파일을 바꾸지 않습니다" : "기록 화면의 '이동 기록'에서도 확인할 수 있습니다").foregroundStyle(DS.Color.tertiary)
            Spacer()
            Button(result == nil ? "취소" : "닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            if result == nil {
                Button(approveLabel) { execute() }
                    .buttonStyle(BridgeSendButtonStyle(enabled: canRun))
                    .disabled(!canRun)
                    .accessibilityLabel("승인하고 실행")
            }
        }
    }

    private var approveLabel: String {
        guard let plan else { return "승인" }
        if case .rename = request.kind { return plan.isNameOnly ? "이름 바꾸기" : "이름 바꾸고 \(plan.moving.count)개 옮기기" }
        return plan.moving.isEmpty ? "모음 \(plan.changing.count)개 바꾸기" : "\(plan.changing.count)개 이동 — 승인"
    }

    // MARK: 동작

    private var mode: ArchiveReclassifyMode {
        if case .rename = request.kind { return .rename(newName: newName) }
        return .move(sources: sources)
    }

    private var targetID: String? {
        switch request.kind {
        case .rename(let id, _): return id
        case .newCollection: return nil
        default: return targetChoice == Self.newTarget ? nil : targetChoice
        }
    }

    private func loadFiles() {
        if case .rename(let id, _) = request.kind {
            archive.storedFileIDs(in: id) { ids in fileIDs = ids; schedulePlan(delay: 0) }
            return
        }
        if let ids = request.fileIDs { fileIDs = ids; schedulePlan(delay: 0); return }
        archive.memberIDs(of: sources) { ids in fileIDs = ids; schedulePlan(delay: 0) }
    }

    private func schedulePlan(delay: TimeInterval = 0.05) {
        planTask?.cancel()
        guard result == nil else { return }
        if targetChoice == nil, request.kind == .move || request.kind == .merge { plan = nil; return }
        let item = DispatchWorkItem { replan() }
        planTask = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func replan() {
        planning = true
        let newTargetName = (targetChoice == Self.newTarget || request.kind == .newCollection) ? newName : nil
        archive.planReclassification(mode: mode, targetID: targetID, newName: newTargetName, fileIDs: fileIDs, options: options) { planned in
            planning = false
            plan = planned
        }
    }

    private func execute() {
        guard let plan, plan.canExecute else { return }
        errorText = nil
        archive.executeReclassification(plan) { outcome, failure in
            result = outcome
            errorText = failure
        }
    }
}
