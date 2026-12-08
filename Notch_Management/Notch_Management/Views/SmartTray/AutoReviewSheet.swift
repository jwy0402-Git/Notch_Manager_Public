import SwiftUI
import AppKit

// MARK: - Auto-Review 검토 — [완전 동일 (N)] [유사 사진 (N)] 고정 탭 · 세로 연속 검토 (v0.1.2 Build 4)
//
// 유사 사진: 모든 그룹을 세로 카드로 잇는다(LazyVStack · 그룹 키가 고정 ID). 사진마다 보존 / 격리 대상 / 미결정 — 추천 보존본은 표시만 하고 강제하지 않는다.
// "검토 확정" → 선택 검증·저장 → 카드 축소 → 아래 카드가 올라오고 → 다음 미검토 그룹이 화면 밖이면 필요한 만큼만 스크롤(이미 보이면 그대로,
// 사용자가 방금 스크롤했으면 하지 않음). 확정은 상태만 저장하고 파일을 옮기지 않는다 — 실제 격리는 위의 "선택한 N개 격리하기"(확인) 때만.
// 완전 동일: 대표본별 압축 목록(이미 자동 격리한 그룹도 보여 0건으로 오인하지 않게, 복원·삭제는 이력).

struct AutoReviewSheet: View {
    enum Tab: String { case exact, similar }
    enum Filter: String, CaseIterable { case all, unreviewed
        var label: String { self == .all ? "전체(완료는 접힘)" : "미검토만" }
    }

    @ObservedObject var archive: SmartArchiveController
    let collectionID: String
    @State var tab: Tab
    /// 독립 창으로 열었을 때 창 닫기(Build 4). nil이면 시트로 열린 것 — 시트 닫기.
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var groups: [ArchiveReviewGroup] = []
    @State private var exact: [ArchiveExactReviewGroup] = []
    @State private var loaded = false
    @State private var filter: Filter = .all
    @State private var message: String?
    @State private var busy: Set<String> = []
    @State private var applyPlan: ArchiveSimilarApplyPlan?
    @State private var showQuarantine = false
    @State private var applying = false
    @State private var initialScrollDone = false
    // 스크롤 제어
    @State private var scrollTarget: String?
    @State private var scrollAnchor: UnitPoint = .top
    @State private var animateScroll = false
    /// 카드 위치(스크롤마다 갱신) — 화면 상태가 아닌 참조 상자에 둔다(스크롤 틱마다 1,000개 그룹 화면을 다시 계산하지 않게).
    @State private var cardFrames = CardFrameBox()
    @State private var viewport: CGFloat = 0
    @State private var lastUserScroll = Date.distantPast
    @State private var scrollMonitor: Any?

    private var progress: ArchiveReviewProgress { ArchiveStore.reviewProgress(groups) }
    private var visibleGroups: [ArchiveReviewGroup] { filter == .all ? groups : groups.filter { $0.status == .unreviewed } }
    private var exactQuarantined: Int { exact.reduce(0) { $0 + $1.quarantined } }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            tabs
            Divider()
            if tab == .similar { similarTab } else { exactTab }
            if let message { Text(message).foregroundStyle(DS.Color.warning).font(DS.Typography.caption).lineLimit(2) }
            HStack {
                Button("중복 정리 보관함") { showQuarantine = true }
                Spacer()
                Button("닫기") { if let onClose { onClose() } else { dismiss() } }.keyboardShortcut(.cancelAction)
            }
            .font(DS.Typography.caption)
        }
        .padding(DS.Spacing.xl)
        // 독립 창: 사용자가 정한 크기를 채운다(최소 640×480) · 시트: 고정 크기
        .frame(minWidth: onClose == nil ? 860 : 600, idealWidth: 860, maxWidth: onClose == nil ? 860 : .infinity,
               minHeight: onClose == nil ? 700 : 440, idealHeight: 700, maxHeight: onClose == nil ? 700 : .infinity)
        .onAppear { load(); installScrollMonitor() }
        .onDisappear { removeScrollMonitor() }
        .sheet(isPresented: $showQuarantine, onDismiss: load) { QuarantineSheet(archive: archive, collectionID: collectionID) }
        .confirmationDialog("선택한 격리 대상을 정리 보관함으로 옮길까요?", isPresented: Binding(get: { applyPlan != nil }, set: { if !$0 { applyPlan = nil } })) {
            if let plan = applyPlan, plan.fileCount > 0 {
                Button("\(plan.fileCount)개 격리하기") { apply(plan) }
            }
            Button("취소", role: .cancel) { applyPlan = nil }
        } message: {
            if let plan = applyPlan {
                Text("검토 완료 그룹 \(plan.items.count)개의 격리 대상 \(plan.fileCount)개(\(ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)))를 보관 위치의 정리 보관함으로 옮깁니다. 그룹마다 실제로 있는 보존 사진을 대표본으로 다시 확인하며, 언제든 복원할 수 있습니다." + (plan.skipped.isEmpty ? "" : "\n보존 사진이 없어 건너뛰는 그룹 \(plan.skipped.count)개"))
            }
        }
    }

    // MARK: 탭

    private var tabs: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(DS.Color.secondary)
            Text("Auto-Review — '\(archive.collection(id: collectionID)?.name ?? "")'").font(DS.Typography.sectionHeader)
            Spacer()
            Picker("", selection: $tab) {
                Text("완전 동일 (\(exact.count))").tag(Tab.exact)
                Text("유사 사진 (\(groups.count))").tag(Tab.similar)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)
            .accessibilityLabel("검토 유형")
            .help("숫자는 그룹 수입니다(파일 수가 아님)")
        }
    }

    // MARK: 유사 사진

    private var similarTab: some View {
        let progress = self.progress   // 한 번만 계산(그룹 수만큼 순회)
        return VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.m) {
                Text("검토 완료 \(progress.reviewed) / \(progress.total)").font(DS.Typography.captionSemibold)
                if progress.skipped > 0 { Text("건너뜀 \(progress.skipped)").foregroundStyle(DS.Color.tertiary) }
                Text("격리 예정 \(progress.planned)개").foregroundStyle(progress.planned > 0 ? DS.Color.warning : DS.Color.tertiary)
                if progress.quarantined > 0 { Text("격리됨 \(progress.quarantined)개").foregroundStyle(DS.Color.tertiary) }
                Spacer()
                Picker("보기", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().fixedSize()
                if applying {
                    ProgressView().controlSize(.small)
                    Text("격리 중…").foregroundStyle(DS.Color.warning)
                }
                Button("선택한 \(progress.planned)개 격리하기") {
                    archive.similarApplyPlan(collectionID) { applyPlan = $0 }
                }
                .disabled(progress.planned == 0 || archive.isWorking || applying)
                .accessibilityIdentifier("autoReview.applyQuarantine")
                .help("검토 확정한 그룹의 '격리 대상' 사진만 옮깁니다(확인 후)")
            }
            .font(DS.Typography.caption)
            Text("검토 확정은 선택만 저장합니다 — 미결정은 보존으로 기록되고, 파일은 '격리하기'를 눌러 확인할 때만 옮깁니다. 숫자는 그룹 수입니다.")
                .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
            if !loaded {
                ProgressView("불러오는 중…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                Text("검토할 유사 사진 그룹이 없습니다").foregroundStyle(DS.Color.tertiary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
    }

    private var list: some View {
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.s) {
                        ForEach(visibleGroups) { g in
                            card(g)
                                .id(g.key)
                                .background(GeometryReader { geo in
                                    Color.clear.preference(key: CardFrameKey.self, value: [g.key: geo.frame(in: .named("review-scroll"))])
                                })
                        }
                    }
                    .padding(.vertical, DS.Spacing.xxs)
                }
                .coordinateSpace(name: "review-scroll")
                .onPreferenceChange(CardFrameKey.self) { cardFrames.frames = $0 }
                .onAppear { viewport = outer.size.height }
                .onChange(of: outer.size.height) { viewport = $0 }
                .onChange(of: scrollTarget) { target in
                    guard let target else { return }
                    if animateScroll && !reduceMotion {
                        withAnimation(.easeInOut(duration: 0.32)) { proxy.scrollTo(target, anchor: scrollAnchor) }
                    } else {
                        proxy.scrollTo(target, anchor: scrollAnchor)
                    }
                    scrollTarget = nil
                }
            }
        }
    }

    @ViewBuilder
    private func card(_ g: ArchiveReviewGroup) -> some View {
        if g.status == .unreviewed {
            expandedCard(g)
        } else {
            collapsedCard(g)
        }
    }

    private func collapsedCard(_ g: ArchiveReviewGroup) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: g.status == .reviewed ? "checkmark.circle.fill" : "forward.circle")
                .foregroundStyle(g.status == .reviewed ? DS.Color.success : DS.Color.tertiary)
            Text("그룹 \(g.ordinal + 1)").font(DS.Typography.captionSemibold)
            Text(g.status == .reviewed
                 ? "보존 \(g.keepCount) · 격리 예정 \(g.plannedCount)\(g.quarantinedCount > 0 ? " · 격리됨 \(g.quarantinedCount)" : "")"
                 : "건너뜀 — 파일 그대로")
                .foregroundStyle(DS.Color.secondary)
            Spacer()
            Button("재검토") { act(g, .reopen) }.disabled(busy.contains(g.key))
        }
        .font(DS.Typography.caption)
        .padding(.horizontal, DS.Spacing.s)
        .padding(.vertical, 6)
        .glassSurface(cornerRadius: DS.Radius.surface)
        .accessibilityElement(children: .combine)
    }

    private func expandedCard(_ g: ArchiveReviewGroup) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.s) {
                Text("그룹 \(g.ordinal + 1)").font(DS.Typography.captionSemibold)
                Text("\(g.kind.label) · \(g.files.count)장\(g.firstCapture.map { " · 촬영 \(ArchiveDetailFormat.time($0))" } ?? "")")
                    .foregroundStyle(DS.Color.secondary)
                Spacer()
                Text("보존 \(g.keepCount) · 격리 대상 \(g.plannedCount) · 미결정 \(g.undecidedCount)").foregroundStyle(DS.Color.tertiary)
            }
            Text("추천 보존본 근거: " + (g.reasons.isEmpty ? "근거 없음" : g.reasons.joined(separator: " · ")))
                .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tile + 8), spacing: DS.Spacing.s)], alignment: .leading, spacing: DS.Spacing.s) {
                ForEach(g.files) { f in photo(f, group: g) }
            }
            HStack(spacing: DS.Spacing.s) {
                Text("확정하면 미결정은 보존으로 기록됩니다").font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
                Spacer()
                Button("모두 보존") { act(g, .keepAll) }
                Button("건너뛰기") { act(g, .skip) }.help("파일을 그대로 두고 다음 그룹으로(검토 완료가 아님)")
                // 카드마다 Return 단축키를 두지 않는다 — 여러 카드가 보일 때 엉뚱한 그룹이 확정되지 않게.
                Button("검토 확정") { act(g, .confirm) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy.contains(g.key))
                    .accessibilityIdentifier("autoReview.confirm.\(g.ordinal + 1)")
            }
            .disabled(busy.contains(g.key))
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private static let tile: CGFloat = 160

    private func photo(_ f: ArchiveReviewFile, group g: ArchiveReviewGroup) -> some View {
        let recommended = f.fileID == g.recommendedID
        let border: Color = f.selection == .keep ? DS.Color.success : f.selection == .quarantine ? DS.Color.warning : .clear
        let editable = f.status.isPresent
        let locked = !editable || busy.contains(g.key)
        return VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topLeading) {
                TrayThumbnail(url: URL(fileURLWithPath: f.path ?? ""), size: Self.tile - 8)
                    .frame(width: Self.tile, height: Self.tile)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: 2.5))
                    .opacity(f.status == .quarantined || f.status == .deleted ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    if recommended { badge("추천 보존본", DS.Color.accent) }
                    if let label = f.status.label { badge(label, f.status == .quarantined ? DS.Color.tertiary : DS.Color.warning) }
                }
                .padding(4)
            }
            Text(f.fileName).lineLimit(1).truncationMode(.middle).frame(width: Self.tile, alignment: .leading)
            Text(info(f)).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).frame(width: Self.tile, alignment: .leading).lineLimit(1)
            // 현재 선택(상태 문구) + 바꿀 수 있는 동작만 버튼으로 — 보존 / 격리 대상으로 선택
            Text(selectionText(f))
                .font(DS.Typography.labelMicro)
                .foregroundStyle(f.selection == .keep ? DS.Color.success : f.selection == .quarantine ? DS.Color.warning : DS.Color.tertiary)
                .frame(width: Self.tile, alignment: .leading).lineLimit(1)
            HStack(spacing: 4) {
                if f.selection != .keep {
                    Button("보존") { act(g, .select(f.fileID, .keep)) }
                        .accessibilityIdentifier("autoReview.keep.\(f.fileName)")
                }
                if f.selection != .quarantine {
                    Button("격리 대상으로 선택") { act(g, .select(f.fileID, .quarantine)) }
                        .accessibilityIdentifier("autoReview.quarantine.\(f.fileName)")
                }
            }
            .controlSize(.small)
            .font(DS.Typography.labelMicro)
            .frame(width: Self.tile, alignment: .leading)
            .disabled(locked)
        }
        .contextMenu {
            if editable && f.selection != .undecided { Button("미결정으로 되돌리기") { act(g, .select(f.fileID, .undecided)) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(f.fileName), \(f.selection == .quarantine && f.status != .quarantined ? "격리 대상으로 선택됨, 아직 옮기지 않음" : selectionText(f))\(recommended ? ", 추천 보존본" : "")")
    }

    private func selectionText(_ f: ArchiveReviewFile) -> String {
        switch f.selection {
        case .keep: return "보존 선택됨"
        case .quarantine: return f.status == .quarantined ? "격리 완료" : "격리 대상 · 이동 전"
        case .undecided: return "미결정 — 확정하면 보존"
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(DS.Typography.labelMicro).padding(.horizontal, 4).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.85))).foregroundStyle(.white)
    }

    private func info(_ f: ArchiveReviewFile) -> String {
        var parts = [ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)]
        if let w = f.width, let h = f.height { parts.append("\(w)×\(h)") }
        if let d = f.captureDate { parts.append(ArchiveDetailFormat.time(d)) }
        return parts.joined(separator: " · ")
    }

    // MARK: 완전 동일

    private var exactTab: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text("완전 동일(SHA-256) 파일은 보관 직후 대표본 하나만 남기고 정리 보관함으로 자동 격리합니다(복원 가능).")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
            // 이번 분석 결과(새로 격리한 수)와 이전 자동 격리 기록을 나눠 보인다 — 기록이 있어도 "이번 0건"을 숨기지 않는다.
            let latest = archive.reviews[collectionID]?.summary
            if let latest {
                if latest.exactGroups == 0 {
                    Text("이번 분석에서 확인된 새로운 완전 동일 중복 그룹이 없습니다.")
                        .font(DS.Typography.captionSemibold)
                        .accessibilityIdentifier("autoReview.exact.none")
                } else if latest.exactQuarantined > 0 {
                    Text("이번 분석: 완전 동일 \(latest.exactGroups)그룹 — 파일 \(latest.exactQuarantined)개를 정리 보관함으로 옮겼습니다(복원 가능).")
                        .font(DS.Typography.captionSemibold)
                } else {
                    // 찾았지만 옮기지 않음(보존 고정·태그 차이·재시작 재개 분석 등) — "없음"으로 표시하지 않는다.
                    Text("이번 분석: 완전 동일 \(latest.exactGroups)그룹을 찾았지만 자동으로 옮기지 않았습니다.")
                        .font(DS.Typography.captionSemibold)
                    ForEach(latest.notes.filter { $0.contains("완전 동일") || $0.contains("중복") }, id: \.self) { note in
                        Text(note).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary)
                    }
                }
            }
            if let latest, latest.exactHeld > 0 {
                Text("자동 격리하지 않고 검토로 남긴 파일 \(latest.exactHeld)개(보존 고정·태그 차이·변경 감지 등)").font(DS.Typography.caption).foregroundStyle(DS.Color.warning)
            }
            if exact.isEmpty {
                Spacer()
                Text("이 모음의 자동 격리 기록이 없습니다.").foregroundStyle(DS.Color.tertiary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                Text("자동 격리 기록 — \(exact.count)개 그룹 · 대표본 \(exact.count)개 · 격리 파일 \(exactQuarantined)개\(exact.contains { $0.restored + $0.deleted > 0 } ? " · 복원·삭제 이력 포함" : "")")
                    .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(exact) { g in
                            HStack(spacing: DS.Spacing.s) {
                                Image(systemName: g.representativeExists ? "doc.on.doc" : "exclamationmark.triangle")
                                    .foregroundStyle(g.representativeExists ? DS.Color.secondary : DS.Color.warning)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(g.representativeName).lineLimit(1).truncationMode(.middle)
                                    Text("동일 \(g.memberCount)개 · 1개 보존 · \(g.quarantined)개 격리\(g.restored > 0 ? " · 복원 \(g.restored)" : "")\(g.deleted > 0 ? " · 삭제 \(g.deleted)" : "")")
                                        .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: g.bytes, countStyle: .file)).foregroundStyle(DS.Color.tertiary)
                            }
                            .font(DS.Typography.caption)
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: 동작

    private func load() {
        archive.loadSimilarReview(collectionID) { loadedGroups, anchor in
            groups = loadedGroups
            loaded = true
            // 처음 열 때만 이어서 볼 위치로(마지막으로 검토한 그룹 다음의 미검토 그룹) — 다시 불러올 때는 스크롤을 건드리지 않는다.
            guard !initialScrollDone else { return }
            initialScrollDone = true
            if let target = Self.resumeTarget(loadedGroups, anchor: anchor), target != loadedGroups.first?.key {
                animateScroll = false
                DispatchQueue.main.async { scrollTarget = target }
            }
        }
        archive.exactReviewGroups(collectionID) { exact = $0 }
        archive.acknowledgeReview(collectionID)
    }

    /// 이어서 볼 그룹 — 기준 그룹(마지막 동작) 뒤의 첫 미검토, 없으면 처음부터 첫 미검토.
    static func resumeTarget(_ groups: [ArchiveReviewGroup], anchor: String?) -> String? {
        if let anchor, let index = groups.firstIndex(where: { $0.key == anchor }) {
            if let next = groups[index...].first(where: { $0.status == .unreviewed }) { return next.key }
        }
        return groups.first { $0.status == .unreviewed }?.key
    }

    private func act(_ g: ArchiveReviewGroup, _ action: SimilarReviewAction) {
        guard !busy.contains(g.key) else { return }   // 빠른 연속 클릭 방지
        busy.insert(g.key)
        message = nil
        archive.updateReview(collectionID, group: g, action: action) { refreshed, error in
            busy.remove(g.key)
            if let error { message = error }
            guard let refreshed, let index = groups.firstIndex(where: { $0.key == g.key }) else { return }
            let collapse = refreshed.status != .unreviewed && g.status == .unreviewed
            if collapse && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.22)) { groups[index] = refreshed }
            } else {
                groups[index] = refreshed
            }
            if collapse { advance(after: g.key) }
        }
    }

    /// 다음 미검토 그룹이 충분히 보이면 그대로, 아니면 필요한 거리만 스크롤한다(사용자가 방금 스크롤했으면 하지 않음).
    private func advance(after key: String) {
        guard let index = groups.firstIndex(where: { $0.key == key }) else { return }
        let next = groups[(index + 1)...].first { $0.status == .unreviewed } ?? groups[..<index].first { $0.status == .unreviewed }
        guard let next else { message = "모든 그룹을 검토했습니다 — '선택한 \(progress.planned)개 격리하기'로 적용할 수 있습니다"; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0.0 : 0.24)) {
            guard Date().timeIntervalSince(lastUserScroll) > 0.8 else { return }
            guard let anchor = Self.advanceScroll(frame: cardFrames.frames[next.key], viewport: viewport) else { return }
            animateScroll = true
            scrollAnchor = anchor == .alignBottom ? .bottom : .top
            scrollTarget = next.key
        }
    }

    enum AdvanceScroll: Equatable { case alignTop, alignBottom }

    /// 다음 카드 스크롤 판단(스크롤 영역 기준 프레임): 전부 보이면 nil(그대로) · 아래만 잘리면 아래를 화면 끝에 맞춤(최소 이동)
    /// · 위가 잘렸거나 화면보다 크거나 아직 그려지지 않았으면 머리를 맨 위에 맞춤. 맨 위로 "점프"하지 않는다 — 대상은 항상 다음 카드.
    static func advanceScroll(frame: CGRect?, viewport: CGFloat, tolerance: CGFloat = 2) -> AdvanceScroll? {
        guard let frame, viewport > 0 else { return .alignTop }
        if frame.minY >= -tolerance && frame.maxY <= viewport + tolerance { return nil }
        if frame.minY < -tolerance || frame.height > viewport { return .alignTop }
        return .alignBottom
    }

    private func apply(_ plan: ArchiveSimilarApplyPlan) {
        applyPlan = nil
        // 컨트롤러와 같은 조건 — 진행 중인 이동이 있으면 시작하지 않는다(완료 콜백이 오지 않아 "격리 중"이 남지 않게).
        guard !archive.isWorking, plan.fileCount > 0 else { message = "다른 이동이 진행 중입니다 — 끝난 뒤 다시 시도하세요"; return }
        applying = true
        archive.applySimilarQuarantine(collectionID, plan: plan) { result in
            applying = false
            message = result.failed.isEmpty ? "\(result.quarantined.count)개를 정리 보관함으로 옮겼습니다(복원 가능)." : "격리 \(result.quarantined.count)개 · 실패 \(result.failed.count)개 — 실패한 사진은 그대로입니다."
            load()
        }
    }

    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
            lastUserScroll = Date()
            return event
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }
}

private final class CardFrameBox {
    var frames: [String: CGRect] = [:]
}

private struct CardFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { $1 }) }
}
