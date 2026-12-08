import AppKit
import SwiftUI

// 모음 안 폴더 항목의 안을 읽기 전용으로 보여 준다(v0.1.3 B8) — 경로 표시(Breadcrumb)·뒤로·하위 폴더 이동·Finder에서 보기.
// 아무것도 옮기거나 바꾸지 않는다. 목록은 메인 스레드 밖에서 읽는다(ArchiveFolderBrowser).

struct CollectionFolderBrowser: View {
    /// 폴더 항목의 실제 경로(탐색의 루트 — 이 밖으로 나가지 않는다).
    let root: String
    var onClose: () -> Void

    @State private var current: String
    @State private var listing: ArchiveFolderListing = .loading
    @State private var summary: ArchiveTreeSummary?
    @State private var selected: String?

    init(root: String, onClose: @escaping () -> Void) {
        self.root = root
        self.onClose = onClose
        _current = State(initialValue: root)
    }

    private var crumbs: [ArchiveFolderCrumb] { ArchiveFolderBrowser.crumbs(root: root, current: current) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { load() }
        .onChange(of: current) { _ in load() }
    }

    private var header: some View {
        HStack(spacing: DS.Spacing.xs) {
            Button { back() } label: { Label(crumbs.count > 1 ? "뒤로" : "모음으로", systemImage: "chevron.left") }
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityIdentifier("folderBrowser.back")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                        if index > 0 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(DS.Color.tertiary) }
                        Button(crumb.name) { current = crumb.path }
                            .buttonStyle(.plain)
                            .foregroundStyle(index == crumbs.count - 1 ? DS.Color.primary : DS.Color.accent)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: DS.Spacing.s)
            Text(summaryText).foregroundStyle(DS.Color.tertiary).lineLimit(1)
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: current)]) }
        }
        .font(DS.Typography.caption)
    }

    private var summaryText: String {
        guard case .loaded(let entries, let truncated) = listing else { return "" }
        let folders = entries.filter(\.isDirectory).count
        var text = "파일 \(entries.count - folders)\(truncated ? "+" : "") · 폴더 \(folders)"
        if let summary { text += " · 전체 파일 \(summary.fileCount)개 · \(ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file))" }
        return text
    }

    @ViewBuilder private var content: some View {
        switch listing {
        case .loading:
            ProgressView("폴더 읽는 중…")
        case .loaded(let entries, let truncated):
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: DS.Spacing.s)], spacing: DS.Spacing.s) {
                    ForEach(entries) { entry in tile(entry) }
                }
                if truncated {
                    Text("항목이 많아 \(ArchiveFolderBrowser.entryLimit)개까지만 보입니다 — 전체는 Finder에서 확인하세요.")
                        .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
                }
            }
        default:
            EmptyStateView(icon: listing == .emptyDirectory ? "folder" : "exclamationmark.triangle",
                           title: listing == .emptyDirectory ? "빈 폴더" : "폴더를 열 수 없습니다", subtitle: listing.message ?? "")
        }
    }

    private func tile(_ entry: ArchiveFolderEntry) -> some View {
        VStack(spacing: 2) {
            TrayThumbnail(url: URL(fileURLWithPath: entry.path), size: 72).frame(width: 80, height: 80)
            Text(entry.name).font(DS.Typography.labelMicro).lineLimit(1).truncationMode(.middle)
            Text(entry.isSymbolicLink ? "링크" : entry.isDirectory ? "폴더" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary).lineLimit(1)
        }
        .padding(DS.Spacing.xxs)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected == entry.id ? DS.Color.accent.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { selected = entry.id }
        .simultaneousGesture(TapGesture(count: 2).onEnded { open(entry) })
        .contextMenu {
            Button(entry.isDirectory ? "폴더 열기" : "열기") { open(entry) }
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)]) }
        }
        .help(entry.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.isDirectory ? "폴더 \(entry.name)" : entry.name)
    }

    private func open(_ entry: ArchiveFolderEntry) {
        if entry.isDirectory {
            if ArchiveFolderBrowser.canOpen(entry, root: root) { current = entry.path }
        } else if !entry.isSymbolicLink {
            NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
        }
    }

    private func back() {
        if crumbs.count > 1 { current = crumbs[crumbs.count - 2].path } else { onClose() }
    }

    private func load() {
        let path = current, rootPath = root
        listing = .loading
        selected = nil
        Task.detached(priority: .userInitiated) {
            let result = ArchiveFolderBrowser.list(path, root: rootPath)
            let measured = ArchiveTree.measure(path)
            await MainActor.run {
                guard path == current else { return }
                listing = result
                summary = measured
            }
        }
    }
}
