import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - ToolsView

struct ToolsView: View {

    @ObservedObject var store: UserTabStore
    @ObservedObject var pins: MenuBarPinStore
    @StateObject private var glassSettings = GlassAppearanceSettings.shared
    @State private var draggingApp: UserApp? = nil

    @Environment(\.colorScheme) private var colorScheme
    private var fg: GlassForeground {
        GlassForeground(
            colorScheme: colorScheme,
            texture: glassSettings.texture,
            reduceTransparency: glassSettings.reduceTransparency
        )
    }

    private var toolsPageId: UUID {
        store.pages.first?.id ?? UUID()
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                NotchSectionHeader(title: "기본 앱", icon: "square.grid.2x2.fill")
                    .padding(.bottom, DS.Spacing.m)

                LazyVGrid(columns: gridColumns, spacing: DS.Spacing.m) {
                    ForEach(BuiltinTool.catalog) { tool in
                        appTile(name: tool.name, icon: tool.icon, color: fg.interactive,
                                pin: .application(path: tool.path, name: tool.name)) {
                            NSWorkspace.shared.openApplication(
                                at: URL(fileURLWithPath: tool.path),
                                configuration: NSWorkspace.OpenConfiguration()
                            ) { _, _ in }
                        }
                    }
                }
                .padding(.bottom, DS.Spacing.xxl)

                NotchSectionHeader(title: "내 앱", icon: "person.crop.square")
                    .padding(.bottom, DS.Spacing.m)

                userAppsGrid
                    .padding(.bottom, DS.Spacing.xxl)
            }
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, DS.Spacing.l)
        }
        .onAppear { addToolsPageIfNeeded() }
    }

    // MARK: - 사용자 앱 그리드

    @ViewBuilder
    private var userAppsGrid: some View {
        let page = store.pages.first

        LazyVGrid(columns: gridColumns, spacing: DS.Spacing.m) {
            if let page {
                ForEach(page.apps) { app in
                    userAppTile(app: app, pageId: page.id)
                        .opacity(draggingApp?.id == app.id ? 0.45 : 1.0)
                        .onDrag {
                            draggingApp = app
                            return NSItemProvider(object: app.id.uuidString as NSString)
                        }
                        .onDrop(of: [UTType.text],
                                delegate: AppDropDelegate(
                                    target: app, pageId: page.id,
                                    store: store, dragging: $draggingApp
                                ))
                }
            }
            addAppButton(pageId: page?.id ?? toolsPageId)
        }
    }

    // MARK: - 타일 뷰

    private func appTile(name: String, icon: String, color: Color, pin: QuickLaunchPin,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(color.opacity(0.85))
                    .frame(width: 40, height: 40)
                    .background(color.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
                    .overlay(alignment: .topLeading) { pinnedBadge(pin) }

                Text(name)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Spacing.m)
        }
        .buttonStyle(.plain)
        .glassSurface()
        .contextMenu { pinMenuItem(pin) }
        .accessibilityLabel(name)
        .accessibilityHint("클릭하여 열기")
    }

    private func userAppTile(app: UserApp, pageId: UUID) -> some View {
        VStack(spacing: 7) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
                    .overlay(alignment: .topLeading) { pinnedBadge(pin(for: app)) }

                Button { removeUserApp(app, from: pageId) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Typography.tabIcon)
                        .foregroundStyle(fg.secondary)
                        .background(Color.black.opacity(0.4).clipShape(Circle()))
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel("\(app.name) 삭제")
            }

            Text(app.name)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(fg.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Spacing.m)
        .glassSurface()
        .onTapGesture { app.launch() }
        .contextMenu { pinMenuItem(pin(for: app)) }
        .accessibilityLabel(app.name)
        .accessibilityHint("클릭하여 열기")
    }

    private func addAppButton(pageId: UUID) -> some View {
        Button { store.presentAppPicker(for: pageId) } label: {
            VStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(fg.tertiary)
                    .frame(width: 40, height: 40)
                    .background(DS.Color.surfacePrimary)
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))

                Text("추가")
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, DS.Spacing.m)
        }
        .buttonStyle(.plain)
        .glassSurface()
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous)
                .stroke(DS.Color.surfaceBorder, lineWidth: 1)
        )
        .accessibilityLabel("앱 추가")
    }

    // MARK: - 헬퍼

    private func pin(for app: UserApp) -> QuickLaunchPin {
        .application(path: app.bundlePath, name: app.name)
    }

    private func pinMenuItem(_ pin: QuickLaunchPin) -> some View {
        Button { pins.toggle(pin) } label: {
            if pins.isPinned(pin) {
                Label("메뉴바 고정 해제", systemImage: "pin.slash")
            } else {
                Label("메뉴바에 고정", systemImage: "pin")
            }
        }
    }

    @ViewBuilder
    private func pinnedBadge(_ pin: QuickLaunchPin) -> some View {
        if pins.isPinned(pin) {
            Image(systemName: "pin.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .padding(3)
                .background(Circle().fill(Color.black.opacity(0.7)))
                .offset(x: -5, y: -5)
                .accessibilityLabel("메뉴바에 고정됨")
        }
    }

    private func removeUserApp(_ app: UserApp, from pageId: UUID) {
        store.removeApp(appId: app.id, from: pageId)
        let stillListed = BuiltinTool.catalog.contains { $0.path == app.bundlePath }
            || store.pages.contains { $0.apps.contains { $0.bundlePath == app.bundlePath } }
        if !stillListed { pins.unpin(id: pin(for: app).id) }
    }

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 80, maximum: 110), spacing: DS.Spacing.m)]
    }

    private func addToolsPageIfNeeded() {
        if store.pages.isEmpty { store.addPage(named: "내 앱") }
    }
}

// MARK: - AppDropDelegate

private struct AppDropDelegate: DropDelegate {

    let target: UserApp
    let pageId: UUID
    let store: UserTabStore
    @Binding var dragging: UserApp?

    func dropEntered(info: DropInfo) {
        guard let src = dragging, src.id != target.id,
              let page = store.pages.first(where: { $0.id == pageId }),
              let from = page.apps.firstIndex(where: { $0.id == src.id }),
              let to   = page.apps.firstIndex(where: { $0.id == target.id })
        else { return }

        withAnimation(DS.Animation.interactive) {
            store.moveApps(from: IndexSet(integer: from),
                           to: to > from ? to + 1 : to, in: pageId)
        }
    }

    func performDrop(info: DropInfo) -> Bool { dragging = nil; return true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
}
