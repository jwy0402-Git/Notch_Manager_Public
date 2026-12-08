import SwiftUI
import AppKit

// MARK: - 중복 정리 보관함 — 격리본 보기 · 복원 · 최종 삭제 (v0.1.2_B3 동일 빌드 수리 2차)
//
// 격리는 삭제가 아니다(보관 위치의 `_중복 정리 보관함/`에 있고 복원 가능). 최종 삭제는 한 번 승인하면 묶음으로 실행하되,
// 파일마다 대표본 존재·해시를 다시 확인해 통과한 것만 지운다(실패·보류 항목은 그대로 남기고 이유를 보인다).
// 용량: 격리 중(논리 크기) · 최종 삭제 시 예상 확보 · 실제 확보(삭제 전후 볼륨 여유 공간 차이) — APFS 복제·압축 때문에 다를 수 있다.

struct QuarantineSheet: View {
    @ObservedObject var archive: SmartArchiveController
    let collectionID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ArchiveQuarantineEntry] = []
    @State private var summary = ArchiveQuarantineSummary()
    @State private var representatives: [String: ArchiveFileRecord] = [:]
    @State private var selection: Set<String> = []
    @State private var confirm: [String]?
    @State private var message: String?

    private var title: String { collectionID.flatMap { archive.collection(id: $0)?.name }.map { "중복 정리 보관함 — '\($0)'" } ?? "중복 정리 보관함" }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Image(systemName: "tray.full").foregroundStyle(DS.Color.secondary)
                Text(title).font(DS.Typography.sectionHeader)
                Spacer()
                Button("보관함 폴더 열기") { _ = archive.open(.folder(ArchiveQuarantine.folder(root: archive.archiveRoot.path))) }
            }
            summaryRow
            Text("격리본은 복원할 수 있습니다. 최종 삭제는 되돌릴 수 없으며, 삭제 직전에 보존 대표본이 있고 내용이 같은지 다시 확인합니다.")
                .foregroundStyle(DS.Color.tertiary).fixedSize(horizontal: false, vertical: true)
            if let message { Text(message).foregroundStyle(DS.Color.warning).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(entries) { entry in row(entry) }
                }
            }
            .frame(maxHeight: .infinity)
            .overlay { if entries.isEmpty { Text("격리된 파일이 없습니다").foregroundStyle(DS.Color.tertiary) } }
            HStack(spacing: DS.Spacing.s) {
                Button(selection.count == entries.count && !entries.isEmpty ? "선택 해제" : "모두 선택") {
                    selection = selection.count == entries.count ? [] : Set(entries.map(\.fileID))
                }
                Button("선택 복원 \(selection.count)") { restore(Array(selection)) }.disabled(selection.isEmpty || archive.isWorking)
                Button("전체 복원") { restore(entries.map(\.fileID)) }.disabled(entries.isEmpty || archive.isWorking)
                Spacer()
                Button("선택 최종 삭제…", role: .destructive) { confirm = Array(selection) }.disabled(selection.isEmpty || archive.isWorking)
                Button("격리본 전체 삭제…", role: .destructive) { confirm = entries.map(\.fileID) }.disabled(entries.isEmpty || archive.isWorking)
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.xl)
        .frame(width: 720, height: 560)
        .onAppear(perform: load)
        .confirmationDialog("격리본을 영구 삭제할까요?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("\(confirm?.count ?? 0)개 영구 삭제", role: .destructive) { purge(confirm ?? []) }
            Button("취소", role: .cancel) { confirm = nil }
        } message: {
            let ids = Set(confirm ?? [])
            let bytes = entries.filter { ids.contains($0.fileID) }.reduce(Int64(0)) { $0 + $1.size }
            Text("대상 \(ids.count)개 · 예상 확보 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))(실제와 다를 수 있음)\n삭제 직전에 파일마다 보존 대표본의 존재와 해시를 다시 확인하고, 확인되지 않은 파일은 지우지 않습니다.\n영구 삭제는 되돌릴 수 없습니다.")
        }
    }

    private var summaryRow: some View {
        HStack(spacing: DS.Spacing.l) {
            stat("격리 파일", "\(summary.files)")
            stat("중복 그룹", "\(summary.groups)")
            stat("격리 중 용량", ByteCountFormatter.string(fromByteCount: summary.quarantinedBytes, countStyle: .file))
            stat("최종 삭제 시 예상 확보", ByteCountFormatter.string(fromByteCount: summary.quarantinedBytes, countStyle: .file))
            stat("실제 확보(삭제 완료)", ByteCountFormatter.string(fromByteCount: summary.reclaimedBytes, countStyle: .file))
            stat("복원·삭제", "\(summary.restored) · \(summary.deleted)")
        }
        .padding(DS.Spacing.xs)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(DS.Typography.captionSemibold)
            Text(label).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ entry: ArchiveQuarantineEntry) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Toggle("", isOn: Binding(get: { selection.contains(entry.fileID) }, set: { on in
                if on { selection.insert(entry.fileID) } else { selection.remove(entry.fileID) }
            }))
            .toggleStyle(.checkbox).labelsHidden()
            .accessibilityLabel("\(entry.fileName) 선택")
            TrayThumbnail(url: URL(fileURLWithPath: entry.quarantinePath), size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.fileName).lineLimit(1).truncationMode(.middle)
                Text("\(entry.reason == "exact" ? "완전 동일(SHA-256)" : "유사 사진 — 사용자 선택") · 보존본: \(representatives[entry.representativeID ?? ""]?.fileName ?? "확인 필요") · 원래 위치 \(entry.originalPath.abbreviatingTilde)")
                    .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text("\(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)) · \(ArchiveDetailFormat.time(entry.quarantinedAt))")
                .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
            Button("Finder") { _ = archive.open(.files([entry.quarantinePath])) }.buttonStyle(.plain).foregroundStyle(DS.Color.accent)
        }
    }

    private func load() {
        archive.loadQuarantine(collectionID: collectionID) { loaded, loadedSummary, reps in
            entries = loaded
            summary = loadedSummary
            representatives = reps
            selection.formIntersection(Set(loaded.map(\.fileID)))
        }
    }

    private func restore(_ ids: [String]) {
        archive.restoreQuarantined(ids) { restored, failures in
            message = failures.isEmpty ? "\(restored)개를 원래 위치로 복원했습니다." : "복원 \(restored)개 · 실패 \(failures.count)개(원래 위치에 다른 파일이 있으면 덮어쓰지 않음)\n" + failures.prefix(5).joined(separator: "\n")
            load()
        }
    }

    private func purge(_ ids: [String]) {
        confirm = nil
        archive.purgeQuarantined(ids) { result in
            var text = "영구 삭제 \(result.deleted.count)개(논리 크기 \(ByteCountFormatter.string(fromByteCount: result.logicalBytes, countStyle: .file)))"
            if let reclaimed = result.reclaimedBytes { text += " · 실제 확보 \(ByteCountFormatter.string(fromByteCount: reclaimed, countStyle: .file))" }
            if !result.kept.isEmpty {
                text += "\n남긴 파일 \(result.kept.count)개: " + result.kept.prefix(5).map { $0.reason }.joined(separator: " · ")
            }
            message = text
            selection.removeAll()
            load()
        }
    }
}
