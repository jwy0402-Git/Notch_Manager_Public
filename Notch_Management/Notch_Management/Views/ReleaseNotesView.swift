import SwiftUI

// MARK: - Release Notes — Version · Build를 누르면 보이는 이 빌드의 릴리스 노트 (v0.1.2_B3)
//
// 출처는 앱 번들에 들어 있는 저장소의 RELEASES.md 하나다(빌드 때 Resources로 복사). 내용을 만들지 않고 머리말만 분류해 보인다.
// 번들의 Version·Build와 정확히 같은 항목만 "이 빌드"로 보이고, 없으면 없다고 알린다(가까운 항목으로 대신하지 않음).

enum ReleaseNotesSource {
    static var bundleVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var bundleBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }

    static func load(bundle: Bundle = .main) -> (entries: [ReleaseNoteEntry], error: String?) {
        guard let url = bundle.url(forResource: "RELEASES", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ([], "이 빌드에 릴리스 노트 파일(RELEASES.md)이 들어 있지 않습니다")
        }
        return (ReleaseNotesParser.parse(text), nil)
    }
}

struct ReleaseNotesView: View {
    var version = ReleaseNotesSource.bundleVersion
    var build = ReleaseNotesSource.bundleBuild
    var loaded = ReleaseNotesSource.load()
    /// 다른 화면 안에 펼쳐 보일 때(v0.1.3 B6 — NotchBridge 기기 화면): 닫기를 그 화면이 처리하고 크기를 줄인다.
    var onClose: (() -> Void)? = nil
    var compact = false
    @Environment(\.dismiss) private var dismiss

    private var current: ReleaseNoteEntry? {
        Int(build).flatMap { ReleaseNotesParser.entry(in: loaded.entries, version: version, build: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Image(systemName: "doc.text").foregroundStyle(DS.Color.secondary)
                Text("Version \(version) · Build \(build)").font(DS.Typography.sectionHeader)
                Spacer()
                Button("닫기") { if let onClose { onClose() } else { dismiss() } }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.m) {
                    if let error = loaded.error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DS.Color.warning)
                    } else if let current {
                        ReleaseEntryView(entry: current, expanded: true)
                    } else {
                        Label("이 빌드(v\(version)_B\(build))의 릴리스 노트 항목이 없습니다 — 아래는 다른 빌드의 기록입니다.", systemImage: "info.circle")
                            .foregroundStyle(DS.Color.warning)
                    }
                    let others = loaded.entries.filter { $0.id != current?.id }
                    if !others.isEmpty {
                        Text("이전 빌드").font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary)
                        ForEach(others) { entry in ReleaseEntryView(entry: entry, expanded: false) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(DS.Typography.caption)
        .padding(compact ? DS.Spacing.l : DS.Spacing.xl)
        .frame(width: compact ? 384 : 640, height: compact ? 460 : 600)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("릴리스 노트")
    }
}

private struct ReleaseEntryView: View {
    let entry: ReleaseNoteEntry
    @State var expanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Button { expanded.toggle() } label: {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").foregroundStyle(DS.Color.tertiary)
                    Text(entry.identity).font(DS.Typography.labelSmall).foregroundStyle(DS.Color.primary)
                    if let title = entry.title { Text(title).foregroundStyle(DS.Color.secondary).lineLimit(1) }
                    Spacer()
                    Text(entry.releaseDate.map { "게시 \($0)" } ?? "게시 날짜 기록 없음").foregroundStyle(DS.Color.tertiary)
                }
            }
            .buttonStyle(.plain)
            if expanded {
                section("Release Status", entry.status)
                section("Added", entry.added)
                section("Improved", entry.improved)
                section("Fixed", entry.fixed)
                section("Known Issues", entry.knownIssues)
                if !entry.details.isEmpty {
                    sectionTitle("세부")
                    ForEach(Array(entry.details.enumerated()), id: \.offset) { _, detail in
                        itemView(ReleaseNoteItem(qualifier: [detail.label, detail.item.qualifier].compactMap { $0 }.joined(separator: " · "), text: detail.item.text))
                    }
                }
            }
        }
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [ReleaseNoteItem]) -> some View {
        if !items.isEmpty {
            sectionTitle(title)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in itemView(item) }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(DS.Typography.captionSemibold).foregroundStyle(DS.Color.secondary).padding(.top, DS.Spacing.xxs)
    }

    private func itemView(_ item: ReleaseNoteItem) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if item.isRepairCandidate {
                Text("동일 빌드 수리 후보 — 같은 Version·Build의 게시본에는 없음")
                    .font(DS.Typography.labelMicro).foregroundStyle(DS.Color.warning)
            } else if let q = item.qualifier, !q.isEmpty {
                Text(q).font(DS.Typography.labelMicro).foregroundStyle(DS.Color.tertiary)
            }
            Text(item.text).foregroundStyle(DS.Color.primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.leading, DS.Spacing.m)
    }
}
