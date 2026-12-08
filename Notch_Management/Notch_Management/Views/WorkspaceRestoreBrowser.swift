import SwiftUI

// Phase C5: WorkspaceRestoreView 분리 — idle/saving 단계 (스냅샷 브라우저) + 권한 상태.

// MARK: - Snapshot browser (idle / saving phase)

struct SnapshotBrowserView: View {
    @ObservedObject var vm: RestoreViewModel
    @State private var showingMetadataEditor = false
    @State private var editingURL: URL?
    @State private var draftTitle = ""
    @State private var draftTags = ""

    var body: some View {
        VStack(spacing: 0) {
            browserHeader
            ErrorBannerView(message: $vm.lastError)
            Divider().overlay(DS.Color.divider)
            if vm.snapshotURLs.isEmpty {
                emptyState
            } else {
                snapshotList
            }
            Divider().overlay(DS.Color.divider)
            PermissionStatusSection(vm: vm)
        }
        .sheet(isPresented: $showingMetadataEditor, onDismiss: clearMetadataDraft) {
            WorkspaceMetadataEditorSheet(
                heading: editingURL == nil ? "현재 워크스페이스 저장" : "워크스페이스 정보 편집",
                title: $draftTitle,
                tags: $draftTags,
                onCancel: { showingMetadataEditor = false },
                onSave: saveMetadata
            )
        }
    }

    private var browserHeader: some View {
        HStack {
            Text("저장된 워크스페이스")
                .font(DS.Typography.labelMedium)
                .foregroundStyle(DS.Color.primary)
            Spacer()
            Button {
                beginNewSnapshot()
            } label: {
                HStack(spacing: DS.Spacing.xxs) {
                    if case .saving = vm.phase {
                        ProgressView().scaleEffect(0.6)
                    } else {
                        Image(systemName: "plus.circle.fill").font(DS.Typography.labelMicro)
                    }
                    Text(vm.canSave ? "현재 저장" : "저장 중...")
                        .font(DS.Typography.labelMicro)
                }
                .foregroundStyle(DS.Color.accent)
            }
            .buttonStyle(.plain)
            .disabled(!vm.canSave)
        }
        .padding(.horizontal, DS.Spacing.xl)
        .frame(height: 36)
    }

    // Phase B2: 공통 EmptyStateView + CTA — 바로 저장으로 이어지는 행동 안내
    private var emptyState: some View {
        EmptyStateView(
            icon: "clock.arrow.circlepath",
            title: "저장된 워크스페이스 없음",
            subtitle: "현재 열려 있는 창 배치를 저장하면\n나중에 그대로 복원할 수 있습니다.",
            actionLabel: "현재 워크스페이스 저장",
            action: beginNewSnapshot
        )
    }

    private var snapshotList: some View {
        ScrollView {
            LazyVStack(spacing: DS.Spacing.xs) {
                ForEach(vm.snapshotURLs, id: \.absoluteString) { url in
                    SnapshotRowView(url: url, snapshot: vm.snapshotCache[url],
                                    topologyResult: vm.topologyStatus(for: url),
                                    onEdit: { beginEditing(url) },
                                    onDelete: { vm.deleteSnapshot(url) })
                        .contentShape(Rectangle())
                        .onTapGesture { vm.selectSnapshot(url) }
                }
            }
            .padding(DS.Spacing.m)
        }
    }

    private func beginNewSnapshot() {
        clearMetadataDraft()
        showingMetadataEditor = true
    }

    private func beginEditing(_ url: URL) {
        let snapshot = vm.snapshotCache[url]
        editingURL = url
        draftTitle = snapshot?.title ?? ""
        draftTags = snapshot?.tags.map { "#\($0)" }.joined(separator: " ") ?? ""
        showingMetadataEditor = true
    }

    private func saveMetadata() {
        let tags = parsedTags(draftTags)
        if let editingURL {
            vm.updateSnapshotMetadata(editingURL, title: draftTitle, tags: tags)
        } else {
            vm.saveCurrentWorkspace(title: draftTitle, tags: tags)
        }
        showingMetadataEditor = false
    }

    private func clearMetadataDraft() {
        editingURL = nil
        draftTitle = ""
        draftTags = ""
    }

    private func parsedTags(_ input: String) -> [String] {
        input.components(separatedBy: .whitespacesAndNewlines.union(.init(charactersIn: ",")))
            .filter { !$0.isEmpty }
    }
}

// MARK: - Snapshot row

struct SnapshotRowView: View {
    let url: URL
    let snapshot: WorkspaceSnapshot?
    let topologyResult: TopologyValidationResult?
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 14))
                .foregroundStyle(DS.Color.accent)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot?.title ?? displayDate)
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(DS.Color.primary)
                if let snap = snapshot {
                    let displayCount = snap.displayTopology?.displays.count ?? 1
                    Text(snapshotDetail(snap, displayCount: displayCount))
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.tertiary)
                    if !snap.tags.isEmpty { tagList(snap.tags) }
                } else {
                    Text("로드 중...")
                        .font(DS.Typography.labelMicro)
                        .foregroundStyle(DS.Color.tertiary)
                }
            }

            Spacer()

            topologyBadge

            if snapshot != nil {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(DS.Typography.captionMedium)
                        .foregroundStyle(DS.Color.secondary)
                }
                .buttonStyle(.plain)
                .help("제목과 해시태그 편집")
            }

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(DS.Typography.captionMedium)
                    .foregroundStyle(DS.Color.tertiary)
            }
            .buttonStyle(.plain)
            .help("워크스페이스 삭제")
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .fill(DS.Color.surfacePrimary)
        )
    }

    private func snapshotDetail(_ snapshot: WorkspaceSnapshot, displayCount: Int) -> String {
        let layout = "\(snapshot.apps.count)개 앱  •  모니터 \(displayCount)개"
        return snapshot.title == nil ? layout : "\(displayDate)  •  \(layout)"
    }

    private func tagList(_ tags: [String]) -> some View {
        HStack(spacing: DS.Spacing.xxs) {
            ForEach(Array(tags.prefix(4)), id: \.self) { tag in
                Text("#\(tag)")
                    .font(DS.Typography.captionMedium)
                    .foregroundStyle(DS.Color.accent)
                    .padding(.horizontal, DS.Spacing.xs)
                    .padding(.vertical, 1)
                    .background(DS.Color.accent.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous))
            }
            if tags.count > 4 {
                Text("+\(tags.count - 4)")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
            }
        }
    }

    @ViewBuilder
    private var topologyBadge: some View {
        if case .degradedMatch = topologyResult {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.warning)
        } else if case .abort = topologyResult {
            Image(systemName: "xmark.circle.fill")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.destructive)
        }
    }

    private var displayDate: String {
        guard let d = dateFromSnapshotURL(url) else {
            return url.deletingPathExtension().lastPathComponent
        }
        return snapshotDisplayFmt.string(from: d)
    }
}

// MARK: - Permission status section

struct PermissionStatusSection: View {
    @ObservedObject var vm: RestoreViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("권한 상태")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
                Spacer()
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.top, DS.Spacing.s)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: DS.Spacing.xs) {
                PermissionRow(label: "손쉬운 사용",  granted: vm.isAccessibilityGranted,
                              settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                PermissionRow(label: "화면 기록",   granted: vm.screenRecordingGranted,
                              settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                PermissionRow(label: "마이크",       granted: vm.micGranted,
                              settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                PermissionRow(label: "음성 인식",   granted: vm.speechGranted,
                              settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.bottom, DS.Spacing.s)
        }
    }
}

struct PermissionRow: View {
    let label: String
    let granted: Bool
    let settingsURL: String

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            Circle()
                .fill(granted ? DS.Color.success : DS.Color.warning)
                .frame(width: 7, height: 7)
            Text(label)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.secondary)
                .lineLimit(1)
            Spacer()
            if !granted {
                Button("열기") {
                    NSWorkspace.shared.open(URL(string: settingsURL)!)
                }
                .font(DS.Typography.caption)
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.accent)
            }
        }
        .padding(.vertical, DS.Spacing.xxs)
    }
}
