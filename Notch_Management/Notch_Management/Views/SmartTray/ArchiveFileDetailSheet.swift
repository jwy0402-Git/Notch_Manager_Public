import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 파일 상세 (기록·수신함 공용)
//
// 전체 경로(전송 당시·현재·아카이브·마지막으로 알려진), 위치 상태, 메타데이터(촬영일과 수신일 구분), 아카이브 이력.
// 동작: 열기 · Finder에서 보기 · 경로 복사 · 위치 다시 확인 · 다시 연결 · 이 기록 삭제(파일은 그대로).

struct ArchiveFileDetailSheet: View {
    @ObservedObject var archive: SmartArchiveController
    var entry: ArchiveHistoryEntry?
    var fileID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var record: ArchiveFileRecord?
    @State private var operations: [ArchiveOperation] = []
    @State private var confirmDelete = false
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.l) {
                    if let entry { transferSection(entry) }
                    locationSection
                    if let record { metadataSection(record) }
                    if !operations.isEmpty { operationsSection }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(DS.Spacing.xl)
        .frame(width: 520, height: 480)
        .onAppear(perform: load)
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.m) {
            if let path = bestPath { TrayThumbnail(url: URL(fileURLWithPath: path), size: 40) }
            VStack(alignment: .leading, spacing: DS.Spacing.xxxs) {
                Text(entry?.item.fileName ?? record?.fileName ?? "파일")
                    .font(DS.Typography.sectionHeader)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(ByteCountFormatter.string(fromByteCount: entry?.item.size ?? record?.size ?? 0, countStyle: .file))
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
            }
            Spacer()
        }
    }

    private func transferSection(_ entry: ArchiveHistoryEntry) -> some View {
        DetailSection(title: "전송") {
            DetailRow(label: "방향", value: entry.direction == .sent ? "Mac → \(archive.peerName(entry))" : "\(archive.peerName(entry)) → Mac")
            if archive.peerName(entry) != entry.peerAlias { DetailRow(label: "기기 원래 이름", value: entry.peerAlias) }
            DetailRow(label: "시각", value: ArchiveDetailFormat.full(entry.item.transferredAt))
            DetailRow(label: "결과", value: resultText(entry))
            if let path = entry.item.sourcePath { DetailRow(label: "보낼 때 경로", value: path, copyable: true) }
            if let path = entry.item.destinationPath { DetailRow(label: "받았을 때 경로", value: path, copyable: true) }
            if let sha = entry.item.sha256 { DetailRow(label: "SHA-256", value: sha, copyable: true) }
        }
    }

    private var locationSection: some View {
        DetailSection(title: "위치") {
            DetailRow(label: "상태", value: ArchiveDetailFormat.location(record?.locationStatus))
            if let path = record?.archivePath { DetailRow(label: "아카이브", value: path, copyable: true) }
            if let path = record?.currentPath, path != record?.archivePath { DetailRow(label: "현재", value: path, copyable: true) }
            if let record, record.currentPath == nil { DetailRow(label: "마지막 경로", value: record.lastKnownPath, copyable: true) }
            if let record, record.originalPath != record.archivePath { DetailRow(label: "처음 경로", value: record.originalPath, copyable: true) }
            if let verified = record?.lastVerified { DetailRow(label: "확인 시각", value: ArchiveDetailFormat.full(verified)) }
            if record != nil {
                HStack(spacing: DS.Spacing.s) {
                    Button(checking ? "확인 중…" : "위치 다시 확인") { verify() }
                        .disabled(checking)
                    Button("다시 연결…") { reconnect() }
                }
                .buttonStyle(GlassNavChipStyle(isSelected: false))
                .font(DS.Typography.caption)
            }
        }
    }

    private func metadataSection(_ record: ArchiveFileRecord) -> some View {
        let m = record.metadata
        return DetailSection(title: "메타데이터") {
            DetailRow(label: "촬영", value: ArchiveDetailFormat.capture(m))
            // 보관 기간의 기준 — 생성일과 섞지 않고 근거를 함께 보인다(확인 안 된 시각을 실제 수신 시각처럼 보이지 않게).
            DetailRow(label: "수신함에 들어온 시각",
                      value: record.inboxEnteredAt.map { "\(ArchiveDetailFormat.full($0)) · \(record.inboxEnteredSource?.label ?? "근거 없음")" }
                        ?? "확인 중")
            DetailRow(label: "파일 생성 · 수정", value: "\(ArchiveDetailFormat.full(m.fsCreated)) · \(ArchiveDetailFormat.full(m.fsModified))")
            if let w = m.width, let h = m.height { DetailRow(label: "크기", value: "\(w) × \(h)") }
            if let duration = m.duration { DetailRow(label: "길이", value: String(format: "%.0f초", duration)) }
            if m.hasGPS, let lat = m.latitude, let lon = m.longitude {
                DetailRow(label: "위치(GPS)", value: String(format: "%.4f, %.4f", lat, lon))
            }
            DetailRow(label: "분석", value: analysisText(record))
            if let device = record.sourceDevice { DetailRow(label: "보낸 기기", value: device) }
            if let names = archive.collectionNamesByFile[record.id], !names.isEmpty {
                DetailRow(label: "모음", value: names.joined(separator: ", "))
            }
        }
    }

    private var operationsSection: some View {
        DetailSection(title: "아카이브 이력") {
            ForEach(operations) { op in
                DetailRow(label: "\(ArchiveDetailFormat.label(op.kind)) · \(ArchiveDetailFormat.time(op.updatedAt))",
                          value: "\(ArchiveDetailFormat.shortPath(op.sourcePath)) → \(ArchiveDetailFormat.shortPath(op.destinationPath)) · \(stateText(op))")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: DS.Spacing.s) {
            if let path = bestPath {
                Button("열기") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    .disabled(!FileManager.default.fileExists(atPath: path))
                Button("Finder에서 보기") { ArchiveDetailFormat.reveal(path) }
                Button("경로 복사") { ArchiveDetailFormat.copy(path) }
            }
            Spacer()
            if let entry {
                if confirmDelete {
                    Text("기록만 지웁니다(파일은 그대로)")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                    Button("삭제") {
                        archive.deleteHistory(.items([entry.id]))
                        dismiss()
                    }
                    .foregroundStyle(DS.Color.destructive)
                } else {
                    Button("이 기록 삭제…") { confirmDelete = true }
                }
            }
            Button("닫기") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(GlassNavChipStyle(isSelected: false))
        .font(DS.Typography.caption)
    }

    // MARK: 동작

    private var bestPath: String? {
        record?.currentPath ?? entry?.finalLocation ?? record?.lastKnownPath
    }

    private func load() {
        record = archive.record(id: fileID ?? entry?.item.fileID)
        operations = record.map { archive.operations(forFile: $0.id) } ?? []
    }

    private func verify() {
        guard let id = record?.id else { return }
        checking = true
        archive.verifyLocation(fileID: id) { updated in
            checking = false
            if let updated { record = updated }
        }
    }

    private func reconnect() {
        guard let id = record?.id else { return }
        archive.reconnect(fileID: id) { updated in
            if let updated { record = updated }
        }
    }

    private func resultText(_ entry: ArchiveHistoryEntry) -> String {
        switch entry.item.status {
        case .completed: return "완료"
        case .failed: return "실패\(entry.item.errorCode.map { " (\($0))" } ?? "")"
        case .cancelled: return "취소"
        }
    }

    private func analysisText(_ record: ArchiveFileRecord) -> String {
        switch record.analysisState {
        case .pending: return "대기 중"
        case .done: return "완료"
        case .failed: return "실패(\(record.analysisAttempts)회) \(record.analysisError ?? "")"
        case .skipped: return "해당 없음(폴더)"
        }
    }

    private func stateText(_ op: ArchiveOperation) -> String {
        switch op.state {
        case .committed: return op.undoneBy == nil ? "완료" : "완료(되돌림)"
        case .failed: return "실패 — \(op.error ?? "")"
        case .rolledBack: return "되돌림"
        default: return "진행 중(\(op.state.rawValue))"
        }
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text(title)
                .font(DS.Typography.captionSemibold)
                .foregroundStyle(DS.Color.tertiary)
            content
        }
    }
}

struct DetailRow: View {
    let label: String
    let value: String
    var copyable = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
            Text(label)
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(copyable ? DS.Typography.monoSmall : DS.Typography.caption)
                .foregroundStyle(DS.Color.secondary)
                .textSelection(.enabled)
                .lineLimit(3)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if copyable {
                Button { ArchiveDetailFormat.copy(value) } label: { Image(systemName: "doc.on.doc").font(DS.Typography.caption) }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.Color.tertiary)
                    .help("복사")
            }
        }
    }
}
