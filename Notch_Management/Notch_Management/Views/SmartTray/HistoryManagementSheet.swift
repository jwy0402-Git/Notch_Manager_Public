import SwiftUI

// MARK: - Smart Transfer Shelf — 기록 관리 · 초기화
//
// 지우기 전에 영향 범위(건수)를 보이고 한 번 더 확인한다. 실제 파일(수신함·아카이브)은 어떤 경우에도 지우지 않는다.
// 이력 삭제(Mode A)는 파일 레코드·아카이브 정보·규칙·수신함을 남긴다. 전체 초기화(Mode B)는 관리 정보만 지운다.

struct HistoryManagementSheet: View {
    @ObservedObject var archive: SmartArchiveController
    @Environment(\.dismiss) private var dismiss
    @State private var pending: Action?
    @State private var from = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var message: String?

    enum Action: Equatable {
        case range, sent, received, all, resetAll

        var title: String {
            switch self {
            case .range: return "기간 기록 삭제"
            case .sent: return "보낸 기록 모두 삭제"
            case .received: return "받은 기록 모두 삭제"
            case .all: return "전송 기록 전체 삭제"
            case .resetAll: return "관리 정보 전체 초기화"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text("기록 관리").font(DS.Typography.sectionHeader)
            Label("실제 파일(수신함·아카이브)은 지우지 않습니다. 수신함에 파일이 남아 있으면 정리 알림도 그대로입니다.",
                  systemImage: "lock.shield")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.secondary)
            if let reason = archive.resetBlockReason {
                Label(reason, systemImage: "exclamationmark.triangle").font(DS.Typography.caption).foregroundStyle(DS.Color.warning)
            }
            row(.range, detail: "선택한 기간에 주고받은 기록") {
                HStack {
                    DatePicker("", selection: $from, displayedComponents: .date).labelsHidden()
                    Text("~")
                    DatePicker("", selection: $to, displayedComponents: .date).labelsHidden()
                }
                .datePickerStyle(.compact)
            }
            row(.sent, detail: "Mac에서 보낸 기록") { EmptyView() }
            row(.received, detail: "Galaxy에서 받은 기록") { EmptyView() }
            row(.all, detail: "모든 송수신 기록과 검색 색인") { EmptyView() }
            Divider()
            row(.resetAll, detail: "기록 · 분류 제안과 숨김 결정 · 모음 · 규칙 · 아카이브 색인 · 분석 캐시. 수신함 목록과 파일은 남습니다(보관 폴더의 파일도 그대로).") { EmptyView() }
            if let message {
                Text(message).font(DS.Typography.caption).foregroundStyle(DS.Color.success)
            }
            Spacer()
            HStack {
                Spacer()
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 520, height: 470)
    }

    private func row<Extra: View>(_ action: Action, detail: String, @ViewBuilder extra: () -> Extra) -> some View {
        let impact = impactText(action)
        return HStack(alignment: .center, spacing: DS.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.title).font(DS.Typography.labelSmall)
                Text(detail).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
                extra()
            }
            Spacer()
            if pending == action {
                Text(impact).font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
                Button("취소") { pending = nil }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                Button("확인 — 삭제") { perform(action) }
                    .buttonStyle(GlassNavChipStyle(isSelected: true))
                    .foregroundStyle(DS.Color.destructive)
            } else {
                Button("삭제…") { pending = action; message = nil }
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
                    .disabled(archive.resetBlockReason != nil)
            }
        }
        .font(DS.Typography.caption)
    }

    private func scope(_ action: Action) -> ArchiveHistoryScope {
        switch action {
        case .range:
            let range = ArchiveHistoryPeriod.custom(from: from, to: to).range()
            return .dateRange(range?.from ?? from, range?.to ?? to)
        case .sent: return .direction(.sent)
        case .received: return .direction(.received)
        case .all, .resetAll: return .all
        }
    }

    private func impactText(_ action: Action) -> String {
        let impact = archive.impact(of: scope(action))
        return action == .resetAll ? "기록 \(impact.items)건 + 관리 정보" : "기록 \(impact.items)건 · 세션 \(impact.sessions)개"
    }

    private func perform(_ action: Action) {
        pending = nil
        let result = action == .resetAll ? archive.resetAllManagementMetadata() : archive.deleteHistory(scope(action))
        if let result { message = "\(action.title) — 기록 \(result.items)건을 지웠습니다" }
    }
}
