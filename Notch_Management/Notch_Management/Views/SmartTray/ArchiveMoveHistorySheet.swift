import SwiftUI
import AppKit

// MARK: - 이동 기록 — 보관 · 재분류 · 되돌리기 (v0.1.2_B3 동일 빌드 수리)
//
// 저널(archive_operations)을 묶음(batch)별로 보인다: 이전 위치 → 현재 위치, 시각, 바뀐 모음, 성공·실패·확인 필요·되돌림.
// 되돌리기는 가장 최근의 되돌리지 않은 묶음만(Undo도 같은 저널 이동기 — 덮어쓰지 않음). 화면은 기록을 바꾸지 않는다.

struct ArchiveMoveHistorySheet: View {
    @ObservedObject var archive: SmartArchiveController
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ArchiveMoveHistoryRow] = []
    @State private var undoable: String?
    @State private var onlyAttention = false
    @State private var message: String?

    private struct Batch: Identifiable {
        var id: String
        var rows: [ArchiveMoveHistoryRow]
        var time: Date { rows.map(\.operation.createdAt).max() ?? .distantPast }
    }

    private var batches: [Batch] {
        let filtered = onlyAttention ? rows.filter { $0.operation.state == .recoveryRequired || $0.operation.state == .failed || !$0.operation.state.isTerminal } : rows
        return Dictionary(grouping: filtered, by: \.operation.batchID).map { Batch(id: $0.key, rows: $0.value) }.sorted { $0.time > $1.time }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(DS.Color.secondary)
                Text("이동 기록").font(DS.Typography.sectionHeader)
                Spacer()
                Toggle("확인 필요·실패만", isOn: $onlyAttention).toggleStyle(.checkbox)
                Button("새로 고침", action: load)
            }
            Text("보관·모음 이동·이름 바꾸기·되돌리기를 작업 단위로 보여 줍니다. 경로는 보관 위치 기준입니다.")
                .foregroundStyle(DS.Color.tertiary)
            if let message { Text(message).foregroundStyle(DS.Color.warning) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Spacing.s) {
                    ForEach(batches) { batch in batchView(batch) }
                }
            }
            .frame(maxHeight: .infinity)
            .overlay { if batches.isEmpty { Text("기록이 없습니다").foregroundStyle(DS.Color.tertiary) } }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.xl)
        .frame(width: 720, height: 600)
        .onAppear(perform: load)
    }

    private func load() {
        archive.loadMoveHistory { loaded, batch in
            rows = loaded
            undoable = batch
        }
    }

    private func batchView(_ batch: Batch) -> some View {
        let first = batch.rows.first?.operation
        let done = batch.rows.filter { $0.operation.state == .committed }.count
        let attention = batch.rows.filter { $0.operation.state == .recoveryRequired }.count
        let failed = batch.rows.filter { $0.operation.state == .failed || $0.operation.state == .rolledBack }.count
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DS.Spacing.s) {
                Text(ArchiveDetailFormat.time(batch.time)).font(DS.Typography.captionSemibold)
                Text(first.map { ArchiveDetailFormat.label($0.kind) } ?? "")
                if let name = collectionName(first) { Text("→ '\(name)'").foregroundStyle(DS.Color.secondary) }
                Text("\(batch.rows.count)개 · 완료 \(done)\(failed > 0 ? " · 실패 \(failed)" : "")\(attention > 0 ? " · 확인 필요 \(attention)" : "")")
                    .foregroundStyle(attention > 0 ? DS.Color.warning : DS.Color.tertiary)
                Spacer()
                if batch.id == undoable {
                    Button("이 묶음 되돌리기") {
                        archive.undoBatch(batch.id) { failures in
                            message = failures.isEmpty ? nil : failures.joined(separator: "\n")
                            load()
                        }
                    }
                    .disabled(archive.isWorking)
                }
            }
            ForEach(batch.rows) { row in opRow(row) }
        }
        .padding(DS.Spacing.xs)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private func opRow(_ row: ArchiveMoveHistoryRow) -> some View {
        let op = row.operation
        return HStack(spacing: DS.Spacing.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.fileName).font(DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
                Text(op.kind.isReassign ? "위치 그대로: \(relative(op.sourcePath))" : "이전 \(relative(op.sourcePath)) → \(relative(op.destinationPath))")
                    .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
                if let error = op.error, op.state != .committed {
                    Text(error).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.warning).lineLimit(2)
                }
            }
            Spacer()
            Text(stateLabel(op)).font(DS.Typography.labelMicro)
                .foregroundStyle(op.state == .recoveryRequired || op.state == .failed ? DS.Color.warning : DS.Color.secondary)
            Button("Finder에서 보기") {
                let path = [row.currentPath, op.destinationPath, op.sourcePath].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) }
                archive.open(path.map { .files([$0]) } ?? .missing)
            }
            .buttonStyle(.plain).foregroundStyle(DS.Color.accent)
        }
    }

    private func stateLabel(_ op: ArchiveOperation) -> String {
        if op.undoneBy != nil { return "되돌림" }
        switch op.state {
        case .committed: return "완료"
        case .failed: return "실패(원본 유지)"
        case .rolledBack: return "되돌려짐"
        case .recoveryRequired: return "확인 필요"
        default: return "진행 중"
        }
    }

    private func collectionName(_ op: ArchiveOperation?) -> String? {
        guard let after = op?.change?.after else { return nil }
        if let renamed = after.collections.first?.name { return renamed }
        let id = after.primaryCollectionID ?? after.memberships.first { $0.source != nil }?.collectionID
        return id.flatMap { id in archive.collections.first { $0.id == id }?.collection.name }
    }

    private func relative(_ path: String) -> String {
        let root = archive.archiveRoot.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path.abbreviatingTilde
    }
}
