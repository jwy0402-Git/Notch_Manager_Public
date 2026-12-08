import SwiftUI
import AppKit

// MARK: - Floating Navigation — Proximity-Reactive Fluid Glass
//
// Expanded Notch 상단의 탭 바. 커서가 다가오면 가까운 메뉴의 유리 캡슐이 거리에 비례해 밝아지고 펼쳐지며
// 메뉴명이 드러난다. 클릭 전에는 선택이 바뀌지 않는다.
//
// 구조 (콘텐츠 좌표계 하나로 그린다):
//   배경  — 툴바 표면 광점 + 공유 Proximity 캡슐 하나(대상 사이를 이동 = Highlight Transfer)
//   칩    — 레이아웃상의 고정 위치(Stable Icon Anchors). 선택 탭만 메뉴명을 품는다(기존 규칙 유지).
//   위    — 활성 대상의 메뉴명(가로 마스크로 드러남). 히트 테스트 없음.
// 포인터 상태는 이 뷰 안에만 둔다 — 루트 뷰나 컨트롤러에 올리면 커서 이동마다 탭 콘텐츠가 다시 그려진다.
// 계산은 `ProximityEngine`(Core), 추적은 `ProximityTrackingArea`(AppKit)가 맡는다.

struct FloatingNavigationBar: View {
    let tabs: [NotchTab]
    let selectedTab: NotchTab
    let maxWidth: CGFloat
    let barHeight: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    /// 탭 바 위쪽으로 추적할 높이(Shell 위끝까지).
    let topReach: CGFloat
    let onSelect: (NotchTab) -> Void

    @ObservedObject private var glass = GlassAppearanceSettings.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @FocusState private var focusedTab: NotchTab?

    @State private var layout = NavLayout()
    @State private var snapshot = ProximitySnapshot.idle(count: 0)
    /// 마지막 활성 대상 — Idle로 돌아갈 때 캡슐이 제자리에서 사라지게 한다.
    @State private var highlightIndex: Int?
    @State private var spotX: CGFloat = 0
    @State private var pointer = NavPointerBox()

    static let fieldSpace = "floatingNavField"
    static let contentSpace = "floatingNavContent"
    private let config = ProximityConfiguration.standard
    private let metrics = ProximityChipMetrics.standard

    private var isDark: Bool { colorScheme == .dark }
    private var motion: ProximityMotion { .resolve(reduceMotion: systemReduceMotion || glass.reduceMotion) }

    var body: some View {
        let presented = presentation()
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                chipRow(presented)
            }
            .background(GeometryReader { geo in
                Color.clear.preference(key: NavViewportKey.self, value: geo.frame(in: .named(Self.fieldSpace)))
            })
            .onAppear { proxy.scrollTo(selectedTab, anchor: .center) }
            .onChange(of: selectedTab) { tab in
                withAnimation(DS.Animation.interactive) { proxy.scrollTo(tab, anchor: .center) }
            }
        }
        .frame(width: layout.content.width > 0 ? min(layout.content.width, maxWidth) : nil, height: barHeight)
        .clipShape(Capsule(style: .continuous))
        .glassFloating(in: Capsule(style: .continuous), texture: glass.texture)
        .animation(DS.Animation.interactive, value: layout.content.width)
        .frame(maxWidth: .infinity)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .coordinateSpace(name: Self.fieldSpace)
        .background(trackingLayer)
        .onPreferenceChange(NavSlotFramesKey.self) { frames in updateLayout { $0.slots = frames } }
        .onPreferenceChange(NavContentFrameKey.self) { frame in updateLayout { $0.content = frame } }
        .onPreferenceChange(NavViewportKey.self) { frame in updateLayout { $0.viewport = frame } }
        .onChange(of: focusedTab) { _ in focusChanged() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("탭 바")
    }

    // MARK: - 레이어

    private var trackingLayer: some View {
        ProximityTrackingArea { handle($0) }
            .padding(.top, -topReach)
            .padding(.bottom, -config.reactionRadius)
            .accessibilityHidden(true)
    }

    private func chipRow(_ p: NavPresentation) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(tabs.enumerated()), id: \.element.rawValue) { index, tab in
                chipButton(tab, index: index, presented: p)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: barHeight)
        .coordinateSpace(name: Self.contentSpace)
        .background(alignment: .topLeading) { highlightLayer(p) }
        .overlay(alignment: .topLeading) { labelLayer(p) }
        .background(GeometryReader { geo in
            Color.clear.preference(key: NavContentFrameKey.self, value: geo.frame(in: .named(Self.fieldSpace)))
        })
        .animation(focusAnimation, value: focusedTab)
    }

    private func chipButton(_ tab: NotchTab, index: Int, presented p: NavPresentation) -> some View {
        let isSelected = tab == selectedTab
        let isActive = index == p.active
        return Button { onSelect(tab) } label: {
            NavChipLabel(tab: tab, isSelected: isSelected, metrics: metrics,
                         labelOpacity: isSelected ? p.selectedLabelOpacity : 1,
                         iconScale: isActive ? 1 + CGFloat(motion.maxIconScale - 1) * CGFloat(p.expansion) : 1)
        }
        .buttonStyle(GlassProximityChipStyle(isSelected: isSelected,
                                             glow: p.glows.indices.contains(index) ? p.glows[index] : 0,
                                             occlusion: p.occlusions.indices.contains(index) ? p.occlusions[index] : 0))
        .focused($focusedTab, equals: tab)
        .id(tab)
        .background(GeometryReader { geo in
            Color.clear.preference(key: NavSlotFramesKey.self, value: [tab.rawValue: geo.frame(in: .named(Self.contentSpace))])
        })
        .accessibilityLabel(tab.label)
        .accessibilityHint("탭 열기")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func highlightLayer(_ p: NavPresentation) -> some View {
        ZStack(alignment: .topLeading) {
            if !glass.reduceTransparency {
                Ellipse()
                    .fill(RadialGradient(colors: [.white.opacity(isDark ? 0.10 : 0.45), .white.opacity(0)],
                                         center: .center, startRadius: 0, endRadius: 60))
                    .frame(width: 120, height: barHeight)
                    .offset(x: spotX - 60)
                    .opacity(p.glow * 0.8)
            }
            if let capsule = p.capsule {
                GlassProximityCapsule(lift: p.expansion, texture: glass.texture,
                                      tint: glass.effectiveTintColor(for: colorScheme),
                                      tokens: GlassProximityTokens(texture: glass.texture, isDark: isDark,
                                                                   increaseContrast: glass.increaseContrast,
                                                                   reduceTransparency: glass.reduceTransparency),
                                      isDark: isDark)
                    .frame(width: capsule.width, height: capsule.height)
                    .offset(x: capsule.minX, y: capsule.minY)
                    .opacity(p.glow)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func labelLayer(_ p: NavPresentation) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(tabs.enumerated()), id: \.element.rawValue) { index, tab in
                if tab != selectedTab, p.placements.indices.contains(index) {
                    let placement = p.placements[index]
                    Text(tab.label)
                        .font(DS.Typography.tabLabel)
                        .fixedSize()
                        .foregroundStyle(isDark ? Color.white : Color.black)
                        .frame(width: placement.labelFrame.width, height: placement.labelFrame.height,
                               alignment: placement.direction == .trailing ? .leading : .trailing)
                        .modifier(ProximityLabelReveal(progress: index == p.active ? p.expansion : 0,
                                                       direction: placement.direction,
                                                       revealsWithMask: motion.revealsWithMask))
                        .offset(x: placement.labelFrame.minX, y: placement.labelFrame.minY)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 상태 갱신

extension FloatingNavigationBar {
    private var focusIndex: Int? { focusedTab.flatMap { tabs.firstIndex(of: $0) } }

    /// 슬롯 프레임을 탭 순서대로 — 하나라도 아직 측정되지 않았으면 nil.
    private var orderedSlots: [CGRect]? {
        let frames = tabs.compactMap { layout.slots[$0.rawValue] }
        return frames.count == tabs.count && !frames.isEmpty ? frames : nil
    }

    private func handle(_ event: ProximityTrackingEvent) {
        switch event {
        case .moved(let point):
            pointer.state.move(to: CGPoint(x: point.x, y: point.y - topReach))
            pointer.cancelExit()
            recompute()
        case .exited:
            pointer.state.exit(at: ProcessInfo.processInfo.systemUptime)
            // 유예가 끝나면 그때의 뷰 값(탭 목록·레이아웃)으로 다시 계산한다 — 이 클로저는 최신 body에서 만들어진다.
            pointer.onSettle = { recompute() }
            pointer.scheduleExit(after: config.exitGrace)
        }
    }

    /// 마지막 커서 위치로 스냅샷을 다시 계산한다(이동·레이아웃 변경·종료 유예 만료).
    private func recompute() {
        if pointer.state.exitRequestedAt != nil {
            pointer.state.settle(at: ProcessInfo.processInfo.systemUptime, grace: config.exitGrace)
        }
        guard let slots = orderedSlots, let field = pointer.state.point else {
            apply(.idle(count: tabs.count))
            return
        }
        let point = CGPoint(x: field.x - layout.content.minX, y: field.y - layout.content.minY)
        apply(ProximityEngine.snapshot(point: point, items: slots, current: snapshot.active, config: config))
    }

    private func apply(_ next: ProximitySnapshot) {
        guard next != snapshot else { return }
        let wasVisible = snapshot.activeGlow > 0 || focusIndex != nil
        // 동작 줄이기: 대상이 바뀌어도 캡슐이 미끄러지지 않는다 — 새 자리에서 짧게 페이드한다.
        let jumps = !motion.usesSpring && next.active != nil && next.active != snapshot.active
        if !wasVisible || jumps {
            // 보이지 않던 캡슐은 새 대상에서 바로 나타난다 — 이전 위치에서 미끄러져 오지 않게.
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                if let target = next.active { highlightIndex = target }
                if let x = next.pointerX { spotX = x }
            }
        }
        withAnimation(animation(collapsing: next.active == nil)) {
            snapshot = next
            if let target = next.active { highlightIndex = target }
            if let x = next.pointerX { spotX = x }
        }
    }

    private func focusChanged() {
        guard snapshot.active == nil, let index = focusIndex else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { highlightIndex = index }
    }

    private func updateLayout(_ change: (inout NavLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        recompute()
    }

    private func animation(collapsing: Bool) -> Animation {
        let m = motion
        guard m.usesSpring else { return .easeInOut(duration: m.fadeDuration) }
        return .spring(response: collapsing ? m.collapseResponse : m.expandResponse,
                       dampingFraction: m.dampingFraction, blendDuration: 0)
    }

    private var focusAnimation: Animation { animation(collapsing: focusedTab == nil) }
}

// MARK: - 표시값 계산

extension FloatingNavigationBar {
    /// 스냅샷·포커스·레이아웃에서 이번 프레임의 목표값을 만든다. 모든 시각값이 같은 진행도에서 파생된다.
    private func presentation() -> NavPresentation {
        var p = NavPresentation()
        guard let slots = orderedSlots else { return p }
        let focus = snapshot.active == nil ? focusIndex : nil
        p.active = ProximityPresentation.activeTarget(pointerTarget: snapshot.active, focusTarget: focus)
        p.expansion = ProximityPresentation.presentedExpansion(
            snapshot.active != nil ? snapshot.activeExpansion : (focus != nil ? 1 : 0),
            reduceMotion: !motion.usesSpring)
        p.glow = snapshot.active != nil ? snapshot.activeGlow : (focus != nil ? 0.85 : 0)
        p.glows = snapshot.glows.count == slots.count ? snapshot.glows : Array(repeating: 0, count: slots.count)
        if let focus { p.glows[focus] = p.glow }
        p.placements = placements(for: slots)
        let selectedIndex = tabs.firstIndex(of: selectedTab)
        p.selectedLabelOpacity = ProximityPresentation.selectedLabelOpacity(selectedIsActive: p.active == selectedIndex,
                                                                             activeExpansion: p.expansion)
        guard let index = p.active ?? highlightIndex, p.placements.indices.contains(index) else { return p }
        p.capsule = p.placements[index].capsule(progress: p.expansion).insetBy(dx: -2 * CGFloat(p.glow), dy: 0)
        // 덮일 이웃은 펼친 최종 캡슐 기준으로 고르고, 메뉴명 글자가 닿기 전에 먼저 흐린다.
        let destination = p.placements[index].expanded
        let fade = ProximityPresentation.neighborFade(expansion: p.expansion)
        p.occlusions = slots.indices.map { other in
            guard other != index else { return 0 }
            let icon = other == selectedIndex
                ? ProximityExpansionLayout.inlineContentRect(in: slots[other], metrics: metrics)
                : ProximityExpansionLayout.iconRect(in: slots[other], metrics: metrics)
            return ProximityExpansionLayout.occlusion(ofIcon: icon, by: destination) * fade
        }
        return p
    }

    private func placements(for slots: [CGRect]) -> [ProximityPlacement] {
        let lower = max(layout.viewport.minX - layout.content.minX, 0) + 3
        let upper = min(layout.viewport.maxX - layout.content.minX, layout.content.width) - 3
        let bounds = lower...max(upper, lower)
        let selectedSlot = tabs.firstIndex(of: selectedTab).map { slots[$0] }
        return zip(tabs, slots).map { tab, slot in
            tab == selectedTab
                ? ProximityExpansionLayout.inlinePlacement(slot: slot, metrics: metrics)
                : ProximityExpansionLayout.placement(slot: slot, labelWidth: NavLabelMetrics.width(of: tab.label),
                                                     bounds: bounds, avoiding: selectedSlot, metrics: metrics)
        }
    }
}

// MARK: - 지원 타입

private struct NavLayout: Equatable {
    /// 칩 프레임(콘텐츠 좌표, 탭 rawValue 키).
    var slots: [String: CGRect] = [:]
    /// 칩 줄(콘텐츠)의 프레임 — 필드 좌표.
    var content: CGRect = .zero
    /// 보이는 툴바(스크롤 뷰) 프레임 — 필드 좌표.
    var viewport: CGRect = .zero
}

private struct NavPresentation {
    var active: Int?
    var expansion: Double = 0
    var glow: Double = 0
    var glows: [Double] = []
    var placements: [ProximityPlacement] = []
    var capsule: CGRect?
    var occlusions: [Double] = []
    var selectedLabelOpacity: Double = 1
}

/// 렌더링과 무관한 포인터 상태 — @State에 참조로 두어 변경이 다시 그리기를 일으키지 않는다.
private final class NavPointerBox {
    var state = ProximityPointerState()
    var onSettle: (() -> Void)?
    private var exitWork: DispatchWorkItem?

    func scheduleExit(after delay: TimeInterval) {
        exitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.onSettle?() }
        }
        exitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.005, execute: work)
    }

    func cancelExit() {
        exitWork?.cancel()
        exitWork = nil
    }
}

/// 메뉴명 폭 — 칩의 `DS.Typography.tabLabel`(시스템 12pt semibold)과 같은 글꼴로 잰다.
enum NavLabelMetrics {
    /// 칩 아이콘 프레임 높이 — 가장 큰 글리프(13pt)를 담는다. 칩 높이 = 17 + 위아래 7.
    static let iconHeight: CGFloat = 17
    private static var cache: [String: CGFloat] = [:]

    static func width(of label: String) -> CGFloat {
        if let cached = cache[label] { return cached }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = ceil((label as NSString).size(withAttributes: [.font: font]).width) + 1
        cache[label] = width
        return width
    }
}

private struct NavChipLabel: View {
    let tab: NotchTab
    let isSelected: Bool
    let metrics: ProximityChipMetrics
    let labelOpacity: Double
    let iconScale: CGFloat

    var body: some View {
        HStack(spacing: metrics.labelSpacing) {
            // 높이를 고정해 글리프마다 칩 높이(27~31pt)가 달라지지 않게 한다 — 캡슐·선택 칩 높이가 모든 탭에서 같다.
            Image(systemName: tab.rawValue)
                .font(DS.Typography.tabIcon)
                .frame(width: metrics.iconWidth, height: NavLabelMetrics.iconHeight)
                .scaleEffect(iconScale)
            if isSelected {
                Text(tab.label)
                    .font(DS.Typography.tabLabel)
                    .fixedSize()
                    .opacity(labelOpacity)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, isSelected ? metrics.expandedPadding : metrics.compactPadding)
        .contentShape(Capsule())
        .animation(DS.Animation.interactive, value: isSelected)
    }
}

/// 메뉴명 노출 — 진행도 하나가 마스크 폭·불투명도·미세 이동을 함께 정한다(Animatable이라 spring 보간 중에도 일치).
private struct ProximityLabelReveal: ViewModifier, Animatable {
    var progress: Double
    let direction: ProximityExpansionDirection
    let revealsWithMask: Bool

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let p = CGFloat(min(max(progress, 0), 1))
        let towardIcon: CGFloat = direction == .trailing ? -1 : 1
        let anchor: Alignment = direction == .trailing ? .leading : .trailing
        content
            .opacity(ProximityPresentation.labelOpacity(progress: Double(p)))
            .offset(x: revealsWithMask ? towardIcon * 4 * (1 - p) : 0)
            .mask(alignment: anchor) {
                GeometryReader { geo in
                    Rectangle()
                        .frame(width: (geo.size.width + 6) * (revealsWithMask ? p : 1))
                        .frame(maxWidth: .infinity, alignment: anchor)
                }
            }
    }
}

private struct NavSlotFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 프레임 하나를 나르는 키 — 값을 보고하지 않은 형제(.zero)가 측정값을 지우지 않게 한다.
private protocol NavFrameKey: PreferenceKey where Value == CGRect {}
extension NavFrameKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct NavContentFrameKey: NavFrameKey {}
private struct NavViewportKey: NavFrameKey {}
