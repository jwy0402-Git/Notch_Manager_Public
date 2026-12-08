import SwiftUI
import AppKit

// MARK: - 모음 상세의 Auto-Review · 파일 없는 소속 영역 (v0.1.2_B3 동일 빌드 수리 2차)
//
// 한 줄 요약을 우선한다(좁은 창): 상태 · 완전 동일 정리 결과(압축 요약) · 유사 사진 검토 대기 · 세부 분류 제안 · 보관함.
// 기존 모음은 자동으로 분석하지 않는다 — "중복 검사·세부 분류 시작"을 눌러야 시작한다(완전 동일 파일은 보관함으로 옮김, 복원 가능).
// 파일 없는 소속은 숨기지 않고 알리며, 정리는 확인 후 저널 reassign(되돌리기 가능)으로만 한다.

struct CollectionReviewPanel: View {
    @ObservedObject var archive: SmartArchiveController
    let collectionID: String
    let missing: [ArchiveMissingMember]
    var onChanged: () -> Void = {}
    @State private var sheet: PanelSheet?
    @State private var confirmCleanup = false
    @State private var confirmStart = false
    @State private var message: String?
    @Environment(\.dismiss) private var dismissDetail

    enum PanelSheet: String, Identifiable { case similar, exact, subgroups, quarantine; var id: String { rawValue } }

    private var review: ArchiveCollectionReview? { archive.reviews[collectionID] }
    private var busy: Bool { review?.state == .queued || review?.state == .analyzing }
    private var withTwin: Int { missing.filter(\.twinInCollection).count }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            if !missing.isEmpty { missingRow }
            reviewRow
            if let review, review.summary != nil, review.algorithmVersion < ArchiveAutoReviewRunner.algorithmVersion, !busy {
                // 예전 방식으로 분석한 모음 — 저장된 그룹 목록은 그대로 두고, 다시 분석할 때 새 방식으로 묶는다(Build 4).
                Text("유사 사진 묶음 방식이 바뀌었습니다 — '다시 분석'하면 서로 직접 비슷한 사진끼리 다시 묶습니다(사진별 선택은 유지).")
                    .foregroundStyle(DS.Color.tertiary).lineLimit(2)
                    .accessibilityIdentifier("autoReview.algorithmNotice")
            }
            if let message { Text(message).foregroundStyle(DS.Color.warning).lineLimit(2) }
        }
        .font(DS.Typography.caption)
        .sheet(item: $sheet, onDismiss: onChanged) { s in
            switch s {
            case .similar: AutoReviewSheet(archive: archive, collectionID: collectionID, tab: .similar)
            case .exact: AutoReviewSheet(archive: archive, collectionID: collectionID, tab: .exact)
            case .subgroups: SubgroupSuggestionSheet(archive: archive, collectionID: collectionID)
            case .quarantine: QuarantineSheet(archive: archive, collectionID: collectionID)
            }
        }
        .confirmationDialog("파일 없는 항목 \(missing.count)개를 모음에서 뺄까요?", isPresented: $confirmCleanup) {
            Button("모음에서 빼기(\(missing.count)개)") {
                archive.removeMissingMembers(collectionID, fileIDs: missing.map(\.fileID)) { removed, failures in
                    message = failures.isEmpty ? "파일 없는 항목 \(removed)개를 모음에서 뺐습니다 — 이동 기록에서 되돌릴 수 있습니다." : failures.prefix(3).joined(separator: "\n")
                    onChanged()
                }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("실제 파일이 없는 기록의 모음 소속만 뺍니다(파일·전송 기록은 그대로).\n같은 내용의 파일이 이 모음에 있는 항목: \(withTwin)개 · 같은 내용이 남아 있지 않은 항목: \(missing.count - withTwin)개")
        }
        .confirmationDialog("이 모음의 중복 검사·세부 분류를 시작할까요?", isPresented: $confirmStart) {
            Button("시작") { archive.queueAutoReview(collectionID, trigger: "manual") }
            Button("취소", role: .cancel) {}
        } message: {
            Text("완전히 같은 파일(SHA-256)은 대표본 하나만 두고 정리 보관함으로 옮깁니다(복원 가능, 예외는 검토로 남김). 유사 사진과 세부 분류는 제안만 하며 승인해야 바뀝니다.")
        }
    }

    /// 검토 화면은 노치 패널과 분리된 독립 창으로 연다(크기·위치 조절, Build 4). 창을 열면 모음 상세 시트를 닫아
    /// 노치 패널이 접힐 수 있게 한다. 창을 열 수 없는 환경(미리보기 등)에서만 시트로.
    private func openReview(_ tab: AutoReviewSheet.Tab) {
        if let present = archive.presentAutoReview {
            present(collectionID, tab)
            dismissDetail()
        } else {
            sheet = tab == .exact ? .exact : .similar
        }
    }

    private var missingRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Color.warning)
            Text("파일 없는 항목 \(missing.count)개" + (withTwin > 0 ? " · 같은 내용이 이 모음에 있음 \(withTwin)" : ""))
                .help(missing.prefix(8).map { "\($0.fileName) — \($0.lifecycle == .removed ? "수신함에서 삭제됨" : "파일을 찾을 수 없음")\($0.twinInCollection ? " · 같은 내용 보관됨" : "")" }.joined(separator: "\n"))
            Spacer()
            Button("정리…") { confirmCleanup = true }
        }
    }

    private var reviewRow: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(DS.Color.secondary)
            Text("Auto-Review: \(review?.state.label ?? ArchiveReviewState.notAnalyzed.label)")
            if busy { ProgressView().controlSize(.small) }
            if let s = review?.summary, !busy {
                Text("완전 동일 \(s.exactGroups)그룹 · 격리 \(s.exactQuarantined)(\(ByteCountFormatter.string(fromByteCount: s.exactBytes, countStyle: .file)))\(s.exactHeld > 0 ? " · 검토 \(s.exactHeld)" : "")")
                    .foregroundStyle(DS.Color.tertiary).lineLimit(1)
            }
            if review?.state == .failed, let error = review?.error { Text(error).foregroundStyle(DS.Color.warning).lineLimit(1) }
            Spacer()
            if let s = review?.summary, !busy {
                // 검토 화면(Build 4): [완전 동일] [유사 사진] 탭 — 0개여도 열 수 있다(이전 자동 정리 기록·빈 상태 안내).
                Button("완전 동일") { openReview(.exact) }
                    .accessibilityIdentifier("autoReview.open.exact")
                Button("유사 사진 \(s.similarGroups)") { openReview(.similar) }
                    .accessibilityIdentifier("autoReview.open.similar")
            }
            // 세부 분류는 Auto-Review·보관 여부와 무관하게 언제든 열 수 있다(v0.1.3 B9) — 폴더 안 파일은 화면에서 분석한다.
            Button("세부 분류\((review?.summary?.subgroupMethods ?? 0) > 0 ? "안 \(review?.summary?.subgroupMethods ?? 0)" : "")") { sheet = .subgroups }
                .disabled(busy)
                .help("숫자는 추천 분류 방법 수입니다(파일 수가 아님). 낱개 파일과 폴더 항목 안의 파일을 세부 모음으로 나눕니다 — 보관하지 않은 항목도, 옮길 파일이 없어도 분류할 수 있습니다.")
                .accessibilityIdentifier("collection.openClassification")
            Button("보관함") { sheet = .quarantine }
            Button(review == nil || review?.state == .notAnalyzed ? "중복 검사·세부 분류 시작" : "다시 분석") { confirmStart = true }
                .disabled(busy)
        }
    }
}
