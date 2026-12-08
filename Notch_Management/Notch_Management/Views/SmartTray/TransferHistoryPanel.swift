import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 송수신 기록 (File Tray "기록" 모드)
//
// 기본 화면(수신함)을 가리지 않도록 별도 모드로 둔다. 수만 건도 페이지(80건씩)로 읽는다.
// 행: 방향 · 파일명 · 크기 · 시각 · 기기 · 결과 · 아카이브 상태 · 최종 위치. 누르면 상세(전체 경로).

struct TransferHistoryPanel: View {
    @ObservedObject var archive: SmartArchiveController
    @Binding var period: ArchiveHistoryPeriod
    let onOpenRules: () -> Void
    let onManage: () -> Void
    @State private var detail: ArchiveHistoryEntry?
    @State private var customFrom = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var customTo = Date()

    var body: some View {
        VStack(spacing: 0) {
            filterRow
            if case .custom = period { customRangeRow }
            if archive.historyEntries.isEmpty {
                EmptyStateView(icon: "clock.arrow.circlepath", title: "기록이 없습니다",
                               subtitle: archive.historyQuery.text.isEmpty ? "Galaxy와 주고받은 파일이 여기에 남습니다" : "검색 조건에 맞는 기록이 없습니다")
            } else {
                list
            }
        }
        .onChange(of: period) { applyPeriod($0) }
        .sheet(item: $detail) { entry in
            ArchiveFileDetailSheet(archive: archive, entry: entry, fileID: entry.item.fileID)
        }
    }

    private var filterRow: some View {
        HStack(spacing: DS.Spacing.s) {
            SegmentedPicker(selection: filterBinding, options: ArchiveHistoryFilter.allCases, isCompact: true) { filter in
                Self.label(for: filter)
            }
            .fixedSize()
            Spacer(minLength: 0)
            Text("\(archive.historyTotal)건")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .monospacedDigit()
            Menu {
                ForEach(ArchiveHistoryPeriod.presets, id: \.self) { preset in
                    Button(preset.label) { period = preset }
                }
                Divider()
                Button("직접 지정…") { period = .custom(from: customFrom, to: customTo) }
            } label: {
                Label(period.label, systemImage: "calendar")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(DS.Typography.caption)
            Menu {
                Button("아카이브 규칙…", action: onOpenRules)
                Button("기록 관리 · 초기화…", action: onManage)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("규칙 · 기록 관리")
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.bottom, DS.Spacing.xs)
    }

    private var customRangeRow: some View {
        HStack(spacing: DS.Spacing.s) {
            DatePicker("시작", selection: $customFrom, displayedComponents: .date)
            DatePicker("끝", selection: $customTo, displayedComponents: .date)
            Button("적용") { period = .custom(from: customFrom, to: customTo) }
                .buttonStyle(GlassNavChipStyle(isSelected: false))
        }
        .font(DS.Typography.caption)
        .datePickerStyle(.compact)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.bottom, DS.Spacing.xs)
    }

    private var list: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: DS.Spacing.xxxs, pinnedViews: [.sectionHeaders]) {
                ForEach(ArchiveDateSection.group(archive.historyEntries), id: \.section) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            TransferHistoryRow(entry: entry, peerName: archive.peerName(entry))
                                .contentShape(Rectangle())
                                .onTapGesture { detail = entry }
                                .contextMenu { HistoryEntryMenu(entry: entry, onDetail: { detail = entry }) }
                        }
                    } header: {
                        Text(group.section.title)
                            .font(DS.Typography.captionSemibold)
                            .foregroundStyle(DS.Color.tertiary)
                            .padding(.horizontal, DS.Spacing.l)
                            .padding(.vertical, DS.Spacing.xxxs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if archive.historyEntries.count < archive.historyTotal {
                    Button("더 보기 (\(archive.historyTotal - archive.historyEntries.count)건 남음)") { archive.loadMoreHistory() }
                        .buttonStyle(GlassNavChipStyle(isSelected: false))
                        .font(DS.Typography.caption)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.s)
                }
            }
            .padding(.bottom, DS.Spacing.xs)
        }
    }

    private var filterBinding: Binding<ArchiveHistoryFilter> {
        Binding(get: { archive.historyQuery.filter }, set: { archive.historyQuery.filter = $0; archive.historyQuery.limit = 80 })
    }

    private func applyPeriod(_ period: ArchiveHistoryPeriod) {
        let range = period.range()
        archive.historyQuery.from = range?.from
        archive.historyQuery.to = range?.to
        archive.historyQuery.limit = 80
    }

    static func label(for filter: ArchiveHistoryFilter) -> String {
        switch filter {
        case .all: return "전체"
        case .sent: return "보냄"
        case .received: return "받음"
        case .archived: return "정리됨"
        case .failed: return "실패"
        }
    }
}

struct TransferHistoryRow: View {
    let entry: ArchiveHistoryEntry
    /// 사용자 별칭이 반영된 상대 기기 이름.
    var peerName: String? = nil

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: entry.direction == .sent ? "arrow.up.right.circle.fill" : "arrow.down.left.circle.fill")
                .font(DS.Typography.labelMedium)
                .foregroundStyle(entry.direction == .sent ? DS.Color.accent : DS.Color.success)
                .accessibilityLabel(entry.direction == .sent ? "보냄" : "받음")
            VStack(alignment: .leading, spacing: DS.Spacing.xxxs) {
                Text(entry.item.fileName)
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(DS.Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            ArchiveStatusBadge(entry: entry)
        }
        .padding(.horizontal, DS.Spacing.l)
        .padding(.vertical, DS.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [ByteCountFormatter.string(fromByteCount: entry.item.size, countStyle: .file),
                     ArchiveDetailFormat.time(entry.item.transferredAt), peerName ?? entry.peerAlias]
        if entry.isArchived, let location = entry.finalLocation {
            parts.append("→ \(ArchiveDetailFormat.shortPath(location))")
        }
        return parts.joined(separator: " · ")
    }
}

/// 결과 · 아카이브 · 위치 상태 배지.
struct ArchiveStatusBadge: View {
    let entry: ArchiveHistoryEntry

    var body: some View {
        if let (text, color) = badge {
            Text(text)
                .font(DS.Typography.captionMedium)
                .foregroundStyle(color)
                .padding(.horizontal, DS.Spacing.xs)
                .padding(.vertical, 2)
                .background(Capsule().fill(color.opacity(0.14)))
        }
    }

    private var badge: (String, Color)? {
        switch entry.item.status {
        case .failed: return ("실패", DS.Color.destructive)
        case .cancelled: return ("취소", DS.Color.tertiary)
        case .completed: break
        }
        switch entry.locationStatus {
        case .offline: return ("저장소 분리됨", DS.Color.warning)
        case .missing: return ("파일 없음", DS.Color.warning)
        default: break
        }
        if entry.isArchived { return ("정리됨", DS.Color.success) }
        switch entry.lifecycle {
        case .removed: return ("트레이에서 지움", DS.Color.tertiary)
        case .leftTray: return ("트레이 밖", DS.Color.tertiary)
        case .quarantined: return ("중복 격리", DS.Color.warning)
        case .deleted: return ("중복 삭제", DS.Color.tertiary)
        default: return nil
        }
    }
}

struct HistoryEntryMenu: View {
    let entry: ArchiveHistoryEntry
    let onDetail: () -> Void

    var body: some View {
        Button("정보 보기", action: onDetail)
        if let path = entry.finalLocation {
            Button("열기") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                .disabled(!FileManager.default.fileExists(atPath: path))
            Button("Finder에서 보기") { ArchiveDetailFormat.reveal(path) }
            Button("경로 복사") { ArchiveDetailFormat.copy(path) }
        }
    }
}

enum ArchiveDetailFormat {
    static func label(_ kind: ArchiveOperationKind) -> String {
        switch kind {
        case .archive: return "정리"
        case .undo: return "되돌림"
        case .relocate: return "모음 폴더로 옮김"
        case .relocateUndo: return "이전 보관 위치로 되돌림"
        case .reassign: return "모음만 바꿈(위치 그대로)"
        case .reassignUndo: return "모음 바꾸기 되돌림"
        case .quarantine: return "중복 정리 보관함으로 격리"
        case .quarantineRestore: return "격리본 복원"
        case .purge: return "격리본 최종 삭제"
        }
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
        return formatter.string(from: date)
    }

    static func full(_ date: Date?) -> String {
        guard let date else { return "알 수 없음" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// 홈은 ~로, 긴 경로는 마지막 두 폴더만.
    static func shortPath(_ path: String) -> String {
        let tilde = (path as NSString).abbreviatingWithTildeInPath
        let parts = (tilde as NSString).deletingLastPathComponent.split(separator: "/")
        return parts.count > 2 ? "…/" + parts.suffix(2).joined(separator: "/") : (tilde as NSString).deletingLastPathComponent
    }

    static func reveal(_ path: String) {
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: (path as NSString).deletingLastPathComponent))
        }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func location(_ status: ArchiveLocationStatus?) -> String {
        switch status {
        case .verified: return "위치 확인됨"
        case .updated: return "위치 갱신됨(바깥에서 이동·이름 변경)"
        case .offline: return "저장소가 연결되지 않음 — 삭제로 보지 않습니다"
        case .unknown: return "현재 위치 모름"
        case .missing: return "파일을 찾을 수 없음"
        case nil: return "추적하지 않는 파일"
        }
    }

    static func capture(_ metadata: ArchiveMetadata) -> String {
        guard let date = metadata.captureDate else { return "알 수 없음(촬영 정보 없음)" }
        let source: String
        switch metadata.captureSource {
        case .exifWithOffset: source = "EXIF \(metadata.captureOffset ?? "")"
        case .exifLocal: source = "EXIF · 시간대 정보 없음"
        case .quickTime: source = "동영상 메타데이터"
        case .filename: source = "파일명에서 추정"
        case .unknown: source = "알 수 없음"
        }
        return "\(full(date)) (\(source))"
    }
}
