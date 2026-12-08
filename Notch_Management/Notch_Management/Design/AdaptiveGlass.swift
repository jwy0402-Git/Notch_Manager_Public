import SwiftUI
import AppKit
import Combine

// MARK: - Adaptive Glass Design System
// macOS 12.3+ 호환: SwiftUI Material 기반 단일 Shell + 토큰 기반 내부 표면 (GlassDesignTokens.swift)

/// Glass 텍스처 프리셋
enum GlassTexture: String, CaseIterable, Identifiable {
    case clear   = "clear"
    case frosted = "frosted"
    case deep    = "deep"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .clear:   return "Clear"
        case .frosted: return "Frosted"
        case .deep:    return "Deep"
        }
    }

    var description: String {
        switch self {
        case .clear:   return "가장 높은 배경 투과 · 얇고 선명한 Rim · 가벼운 Floating"
        case .frosted: return "배경 형태는 흐리고 색·광도는 유지하는 균형 재질 (기본)"
        case .deep:    return "배경 상세를 강하게 억제하는 두꺼운 층 · 깊은 음영과 반사광"
        }
    }

    /// Shell Material 두께 — 공개 Material 단계만 쓴다(블러 반경을 임의 값으로 조절하지 않는다).
    /// 실측(비활성 패널, 밝은 배경 위 다크): ultraThin 0.19 > thin 0.15 > regular 0.11 > thick 0.07 투과 휘도.
    var materialThickness: GlassMaterialThickness {
        switch self {
        case .clear:   return .ultraThin
        case .frosted: return .thin
        case .deep:    return .thick
        }
    }

    /// 해당 텍스처에 사용할 SwiftUI Material
    var material: Material { materialThickness.material }

    /// Edge Highlight 강도 — Clear는 얇고 선명하게, Deep은 두꺼운 유리의 강한 반사로
    var edgeHighlightOpacity: Double {
        switch self {
        case .clear:   return 0.34
        case .frosted: return 0.22
        case .deep:    return 0.30
        }
    }

    /// Shell Rim 두께 (pt)
    var rimWidth: CGFloat {
        switch self {
        case .clear:   return 0.75
        case .frosted: return 1.0
        case .deep:    return 1.25
        }
    }

    /// 내부 콘텐츠 대비 보정 계수 (0~1) — 투과가 큰 텍스처일수록 보조 글자를 더 밝힌다.
    var contrastBoost: Double {
        switch self {
        case .clear:   return 0.25
        case .frosted: return 0.10
        case .deep:    return 0.0
        }
    }

    /// Tint 오버레이 강도 — 프리셋별 차등
    var tintOverlayOpacity: Double {
        switch self {
        case .clear:   return 0.10
        case .frosted: return 0.14
        case .deep:    return 0.18
        }
    }

    /// 사용자 불투명도 30%→95%에 대응하는 밀도 scrim 범위. 텍스처는 Material 두께와 하한을,
    /// 불투명도는 범위 안의 위치를 맡는다. 같은 불투명도에서 Clear < Frosted < Deep.
    /// 다크 하한은 밝은 중성 배경(0.93) 위에서 Shell 위 소제목(labelColor)이 4.5:1을 넘는 선이다 —
    /// B3 1차 실측에서 Clear 하한 0.27은 3.86:1이라 0.37로 올렸다(카드 글자는 카드 밀도가 보탠다).
    /// B2는 보조 글자까지 Shell만으로 맞추려 0.58~0.90을 깔아 Material 차이가 사라졌다.
    func scrimRange(isDark: Bool) -> ClosedRange<Double> {
        switch (self, isDark) {
        case (.clear, true):    return 0.37...0.63
        case (.frosted, true):  return 0.40...0.66
        case (.deep, true):     return 0.43...0.70
        case (.clear, false):   return 0.35...0.70
        case (.frosted, false): return 0.38...0.74
        case (.deep, false):    return 0.41...0.78
        }
    }

    /// 사용자 불투명도(0.30~0.95)를 표면 밀도로 바꾼다.
    /// Material 자체에는 alpha를 주지 않는다 — 주면 블러되지 않은 배경이 그대로 비쳐 글자가 겹쳐 보인다.
    func scrimOpacity(for opacity: Double,
                      isDark: Bool = true,
                      reduceTransparency: Bool = false,
                      increaseContrast: Bool = false) -> Double {
        let range = scrimRange(isDark: isDark)
        let t = min(max((opacity - 0.30) / 0.65, 0), 1)
        var value = range.lowerBound + t * (range.upperBound - range.lowerBound)
        // 대비 증가: 투과보다 가독성 우선 — B2 수준의 짙은 하한
        if increaseContrast { value = max(value + 0.12, 0.72) }
        return reduceTransparency ? min(value + 0.2, 0.95) : min(value, 0.95)
    }

    /// 패널 내부 표면(카드·섹션·툴바)의 fill 강도 — Material 없이 루트 유리 위에 얹는다.
    var innerFillOpacity: Double {
        switch self {
        case .clear:   return 0.06
        case .frosted: return 0.08
        case .deep:    return 0.10
        }
    }
}

/// 공개 SwiftUI Material 단계 — 순서가 곧 두께(투과 감소)다.
enum GlassMaterialThickness: Int, Comparable {
    case ultraThin, thin, regular, thick, ultraThick

    var material: Material {
        switch self {
        case .ultraThin:  return .ultraThinMaterial
        case .thin:       return .thinMaterial
        case .regular:    return .regularMaterial
        case .thick:      return .thickMaterial
        case .ultraThick: return .ultraThickMaterial
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Glass Tint 프리셋
enum GlassTint: String, CaseIterable, Identifiable {
    case systemAuto = "systemAuto"
    case graphite   = "graphite"
    case silver     = "silver"
    case oceanBlue  = "oceanBlue"
    case violet     = "violet"
    case sageGreen  = "sageGreen"
    case custom     = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemAuto: return "System Auto"
        case .graphite:   return "Graphite"
        case .silver:     return "Silver"
        case .oceanBlue:  return "Ocean Blue"
        case .violet:     return "Violet"
        case .sageGreen:  return "Sage Green"
        case .custom:     return "Custom"
        }
    }

    /// 시스템 accentColor를 제외한 고정 색상 반환
    /// systemAuto인 경우 nil 반환 (시스템 accentColor 사용)
    func color(for colorScheme: ColorScheme) -> Color? {
        switch self {
        case .systemAuto: return nil
        case .graphite:   return Color(NSColor(white: 0.35, alpha: 1.0))
        case .silver:     return Color(NSColor(white: 0.65, alpha: 1.0))
        case .oceanBlue:  return Color(NSColor(red: 0.10, green: 0.40, blue: 0.85, alpha: 1.0))
        case .violet:     return Color(NSColor(red: 0.50, green: 0.25, blue: 0.85, alpha: 1.0))
        case .sageGreen:  return Color(NSColor(red: 0.30, green: 0.55, blue: 0.30, alpha: 1.0))
        case .custom:     return nil
        }
    }
}

/// Glass Appearance 설정 (영속 저장용)
final class GlassAppearanceSettings: ObservableObject {
    static let shared = GlassAppearanceSettings()

    // UserDefaults 키
    private enum Keys {
        static let texture = "glassAppearance.texture"
        static let opacity = "glassAppearance.opacity"
        static let tint = "glassAppearance.tint"
        static let customTintColor = "glassAppearance.customTintColor"
    }

    private let defaults: UserDefaults

    // objectWillChange는 직접 선언하지 않는다 — 합성된 ObservableObjectPublisher여야
    // @Published 변경이 SwiftUI에 전달된다 (직접 선언하면 설정 변경이 화면에 반영되지 않음).

    @Published var texture: GlassTexture = .frosted {
        didSet { defaults.set(texture.rawValue, forKey: Keys.texture) }
    }

    @Published var opacity: Double = 0.72 { // 30% ~ 95%
        didSet { defaults.set(opacity, forKey: Keys.opacity) }
    }

    @Published var tint: GlassTint = .systemAuto {
        didSet { defaults.set(tint.rawValue, forKey: Keys.tint) }
    }

    @Published var customTintColor: Color = .accentColor {
        didSet {
            if let nsColor = NSColor(customTintColor).usingColorSpace(.sRGB) {
                do {
                    let data = try NSKeyedArchiver.archivedData(withRootObject: nsColor, requiringSecureCoding: false)
                    defaults.set(data, forKey: Keys.customTintColor)
                } catch {
                    NSLog("[Glass] Failed to archive custom tint color: \(error)")
                }
            }
        }
    }

    // Reduce Transparency 대응
    @Published var reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

    // Reduce Motion 대응
    @Published var reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    // Increase Contrast 대응 — 투과보다 가독성을 우선해 Shell 밀도 하한을 올린다
    @Published var increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    /// 테스트는 격리된 suite를 주입한다 — 앱 호스트 테스트의 `.standard`는 사용자 실제 설정 도메인이다.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
        NotificationCenter.default.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAccessibilitySettings()
        }
    }

    private func load() {
        if let rawTexture = defaults.string(forKey: Keys.texture),
           let texture = GlassTexture(rawValue: rawTexture) {
            self.texture = texture
        }
        let savedOpacity = defaults.double(forKey: Keys.opacity)
        if savedOpacity > 0 {
            self.opacity = min(max(savedOpacity, 0.30), 0.95)
        }
        if let rawTint = defaults.string(forKey: Keys.tint),
           let tint = GlassTint(rawValue: rawTint) {
            self.tint = tint
        }
        if let data = defaults.data(forKey: Keys.customTintColor),
           let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            self.customTintColor = Color(nsColor)
        }
        updateAccessibilitySettings()
    }

    private func updateAccessibilitySettings() {
        // `-NotchForceReduceTransparency YES` 실행 인자(NSArgumentDomain, 비영속)로 시스템 설정을
        // 바꾸지 않고 불투명 대체 표면을 검증할 수 있다.
        reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || defaults.bool(forKey: "NotchForceReduceTransparency")
        // `-NotchForceReduceMotion YES`(비영속)로 시스템 설정을 바꾸지 않고 동작 줄이기 경로를 검증한다.
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || defaults.bool(forKey: "NotchForceReduceMotion")
        increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            || defaults.bool(forKey: "NotchForceIncreaseContrast")
    }

    /// Floating Navigation에 Liquid Glass(macOS 26+)를 쓸지 여부.
    /// 투명도 감소 중이거나 `-NotchGlassFallback YES`면 토큰 기반 대체 표면을 쓴다.
    var allowsLiquidGlass: Bool {
        !reduceTransparency && !defaults.bool(forKey: "NotchGlassFallback")
    }

    /// 기본값으로 리셋
    func resetToDefaults() {
        texture = .frosted
        opacity = 0.72
        tint = .systemAuto
        customTintColor = .accentColor
    }

    /// 현재 설정에 따른 효과적인 Material 반환 (Reduce Transparency 고려)
    func effectiveMaterial(for texture: GlassTexture? = nil) -> Material {
        let t = texture ?? self.texture
        return reduceTransparency ? GlassMaterialThickness.thick.material : t.material
    }

    /// 현재 설정된 텍스처에 대한 효과적인 Material (편의 메서드)
    func effectiveMaterial() -> Material {
        effectiveMaterial(for: texture)
    }

    /// 현재 설정의 Tint 색상 반환
    func effectiveTintColor(for colorScheme: ColorScheme) -> Color? {
        switch tint {
        case .systemAuto: return nil
        case .custom:     return customTintColor
        default:          return tint.color(for: colorScheme)
        }
    }
}

/// Semantic Foreground Colors for Glass Surfaces
/// Glass Material 위의 텍스트/아이콘 대비를 보장하기 위한 동적 색상 시스템
struct GlassForeground {
    let colorScheme: ColorScheme
    let texture: GlassTexture
    let reduceTransparency: Bool

    /// Primary text — 최고 대비 보장
    var primary: Color {
        baseColor(for: .primary)
    }

    /// Secondary text — 보조 정보용
    var secondary: Color {
        baseColor(for: .secondary)
    }

    /// Tertiary text — 메타데이터, 캡션용
    var tertiary: Color {
        baseColor(for: .tertiary)
    }

    /// Disabled / 비활성 상태
    var disabled: Color {
        baseColor(for: .disabled)
    }

    /// Interactive elements (icons, buttons)
    var interactive: Color {
        baseColor(for: .interactive)
    }

    /// Selected state
    var selected: Color {
        colorScheme == .dark ? Color.white : Color.black
    }

    /// Destructive actions
    var destructive: Color {
        Color(NSColor.systemRed)
    }

    /// Focus ring
    var focus: Color {
        Color.accentColor
    }

    private func baseColor(for role: ForegroundRole) -> Color {
        let isDark = colorScheme == .dark
        let boost = texture.contrastBoost
        let rtBoost = reduceTransparency ? 0.15 : 0.0
        let totalBoost = boost + rtBoost

        switch role {
        case .primary:
            return isDark
                ? Color.white.opacity(0.95 + totalBoost * 0.05)
                : Color.black.opacity(0.92 + totalBoost * 0.08)
        case .secondary:
            // DS.Color.secondary와 같은 하한 — 투과가 큰 텍스처는 contrastBoost로 더 밝힌다
            return isDark
                ? Color.white.opacity(min(0.78 + totalBoost * 0.15, 0.92))
                : Color.black.opacity(min(0.70 + totalBoost * 0.15, 0.90))
        case .tertiary:
            // DS.Color.tertiary와 같은 하한 — 유리 위 메타데이터도 기본 설정에서 4.5:1 이상을 목표로 한다
            return isDark
                ? Color.white.opacity(min(0.66 + totalBoost * 0.15, 0.85))
                : Color.black.opacity(min(0.68 + totalBoost * 0.15, 0.85))
        case .disabled:
            return isDark
                ? Color.white.opacity(0.30)
                : Color.black.opacity(0.25)
        case .interactive:
            return isDark
                ? Color.white.opacity(0.85 + totalBoost * 0.10)
                : Color.black.opacity(0.80 + totalBoost * 0.15)
        }
    }

    private enum ForegroundRole { case primary, secondary, tertiary, disabled, interactive }
}

// MARK: - Glass Surface ViewModifier

/// L1 Shell — 패널 배경 전용. 화면에서 유일한 Material 층이다.
/// 내부 카드는 `GlassInnerSurface`(L3), Navigation은 `GlassFloatingSurface`(L4)를 써서 블러가 겹치지 않게 한다.
struct GlassSurface: ViewModifier {
    let texture: GlassTexture
    let opacity: Double           // 사용자 설정 불투명도 (0.30~0.95) → scrim 밀도
    let tintColor: Color?
    let cornerRadius: CGFloat
    let isInteractive: Bool
    let reduceTransparency: Bool

    @Environment(\.colorScheme) private var colorScheme
    // Tint/Material은 저장 입력이 아니므로 설정을 직접 관찰해야 변경 즉시 다시 그려진다.
    @ObservedObject private var settings = GlassAppearanceSettings.shared

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let material = settings.effectiveMaterial(for: texture)
        let explicitTint = tintColor ?? settings.effectiveTintColor(for: colorScheme)
        // System Auto는 색조를 비우지 않고 아주 약한 Warm Neutral을 얹는다 (환경색은 Material이 반영).
        let tint = explicitTint ?? GlassPalette.autoTint(isDark: isDark)
        // 다크에서 따뜻한 색조가 표면을 밝히면 대비가 떨어진다 — 다크는 색감만 남길 만큼 약하게.
        let tintStrength = explicitTint == nil
            ? texture.tintOverlayOpacity * (isDark ? 0.2 : 0.55)
            : texture.tintOverlayOpacity
        let scrim = texture.scrimOpacity(for: opacity,
                                         isDark: isDark,
                                         reduceTransparency: reduceTransparency,
                                         increaseContrast: settings.increaseContrast)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .background(
                ZStack {
                    if reduceTransparency {
                        // 투명도 감소: 블러 대신 불투명 Warm Neutral 표면
                        shape.fill(GlassPalette.solidShell(isDark: isDark))
                    } else {
                        // Layer 1: Base Material — 텍스처가 두께를 정한다. 항상 불투명하게 둬 블러를 유지한다
                        shape.fill(AnyShapeStyle(material))
                        // Layer 2: 밀도 scrim — 사용자 불투명도가 여기에만 반영된다
                        shape.fill(GlassPalette.scrimBase(isDark: isDark).opacity(scrim))
                        // Layer 2b: Deep — 위가 밝고 아래가 짙은 내부 광도 경사로 두꺼운 유리처럼 보인다
                        if texture == .deep {
                            shape.fill(GlassEdgeHighlight.depthGradient(isDark: isDark))
                        }
                    }

                    // Layer 3: Tint
                    shape.fill(tint.opacity(tintStrength))

                    // Layer 4: 방향성 Rim — 좌상단이 밝고 우하단으로 사라진다. 두께·강도는 텍스처별
                    shape.strokeBorder(
                        GlassEdgeHighlight.gradient(isDark: isDark, intensity: texture.edgeHighlightOpacity / 0.22),
                        lineWidth: texture.rimWidth
                    )

                    // Layer 5: 안쪽 반사선 — Clear는 얇은 유리라 생략, Deep은 두 번째 반사를 더 밝게
                    if texture != .clear {
                        shape
                            .inset(by: texture.rimWidth + 0.75)
                            .strokeBorder(GlassEdgeHighlight.innerRim(isDark: isDark, texture: texture), lineWidth: 0.5)
                    }

                    // 대비 증가: 경계를 또렷하게
                    if settings.increaseContrast {
                        shape.strokeBorder((isDark ? Color.white : Color.black).opacity(0.35), lineWidth: 1)
                    }
                }
            )
            .clipShape(shape)
    }
}

/// L3 카드 — Material 없이 밀도·광도 차와 안쪽 상단 반사광·확산 그림자로 떠 보이게 한다.
/// 그림자는 배경 도형에만 주고(글자에 번지지 않게) 콘텐츠만 모서리로 자른다.
struct GlassInnerSurface: ViewModifier {
    let texture: GlassTexture
    let cornerRadius: CGFloat
    let tintColor: Color?

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var settings = GlassAppearanceSettings.shared

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let rt = settings.reduceTransparency
        let effectiveTint = tintColor ?? settings.effectiveTintColor(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let border = (isDark ? Color.white : Color.black).opacity(rt ? 0.22 : (isDark ? 0.08 : 0.06))

        content
            .clipShape(shape)
            .background(
                ZStack {
                    // 다크에서 투과가 큰 Shell 위 카드는 글자 뒤 밀도를 보탠다(밝은 배경 위 대비)
                    shape.fill(Color.black.opacity(GlassPalette.cardDensity(isDark: isDark, texture: texture, reduceTransparency: rt)))
                    shape.fill(GlassPalette.cardFill(isDark: isDark, texture: texture, reduceTransparency: rt))
                    if let tint = effectiveTint {
                        shape.fill(tint.opacity(texture.tintOverlayOpacity * 0.5))
                    }
                    shape.strokeBorder(GlassEdgeHighlight.innerTop(isDark: isDark), lineWidth: 1.0)
                    shape.strokeBorder(border, lineWidth: 0.5)
                }
                .compositingGroup()
                .glassShadow(.card(isDark: isDark, texture: texture))
            )
    }
}

/// Glass Toolbar 스타일 — L4 Floating Navigation 표면 (설정 미리보기용 툴바도 같은 모양)
struct GlassToolbarStyle: ViewModifier {
    let texture: GlassTexture
    let opacity: Double
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        content.modifier(GlassFloatingSurface(shape: Capsule(style: .continuous), texture: texture))
    }
}

/// Glass Tab Chip 스타일 (선택된 탭)
struct GlassTabChipStyle: ViewModifier {
    let isSelected: Bool
    let texture: GlassTexture
    let opacity: Double
    let reduceTransparency: Bool

    @Environment(\.colorScheme) private var colorScheme

    // Tint/Material은 저장 입력이 아니므로 설정을 직접 관찰해야 변경 즉시 다시 그려진다.
    @ObservedObject private var settings = GlassAppearanceSettings.shared

    func body(content: Content) -> some View {
        let effectiveTint = settings.effectiveTintColor(for: colorScheme)
        let fg = GlassForeground(colorScheme: colorScheme, texture: texture, reduceTransparency: reduceTransparency)
        let isDark = colorScheme == .dark
        // Floating Navigation 칩과 같은 선택 표현 — 표면 광도 + 미세한 강조 테두리
        let selectedFill = isDark ? Color.white.opacity(0.17) : Color.white.opacity(0.92)

        content
            .foregroundStyle(isSelected ? fg.selected : fg.secondary)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? selectedFill : Color.clear)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected ? (effectiveTint ?? Color.accentColor).opacity(isDark ? 0.45 : 0.35) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

/// Glass Card 스타일 (썸네일 카드 등)
struct GlassCardStyle: ViewModifier {
    let texture: GlassTexture
    let opacity: Double
    let isSelected: Bool
    let isHovered: Bool
    let reduceTransparency: Bool

    @Environment(\.colorScheme) private var colorScheme

    // Tint/Material은 저장 입력이 아니므로 설정을 직접 관찰해야 변경 즉시 다시 그려진다.
    @ObservedObject private var settings = GlassAppearanceSettings.shared

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let effectiveTint = settings.effectiveTintColor(for: colorScheme)
        let edgeOpacity = texture.edgeHighlightOpacity * opacity
        let base = isDark ? Color.white : Color.black

        let hoverBoost = isHovered && !isSelected ? 0.03 : 0.0
        let selectBoost = isSelected ? 0.05 : 0.0

        content
            .background(
                ZStack {
                    // 카드는 루트 유리 위의 내부 표면 — Material 없이 fill만 쓴다
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(base.opacity(texture.innerFillOpacity + hoverBoost + selectBoost))

                    if let tint = effectiveTint {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tint.opacity(texture.tintOverlayOpacity * 0.5))
                    }

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected
                            ? (effectiveTint ?? Color.accentColor).opacity(0.9)
                            : Color.white.opacity(edgeOpacity),
                            lineWidth: isSelected ? 2.0 : 0.5
                        )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(
                color: Color.black.opacity(isHovered ? 0.12 : 0.04),
                radius: isHovered ? 6 : 3,
                x: 0,
                y: isHovered ? 3 : 1
            )
            .scaleEffect(isHovered && !isSelected ? 1.015 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isHovered)
            .animation(.spring(response: 0.2, dampingFraction: 0.85), value: isSelected)
    }
}

/// Glass Preview 컴포넌트 (설정창용) — 독립적 렌더링, 카드 중첩 없음
struct GlassPreview: View {
    let texture: GlassTexture
    let opacity: Double
    let tintColor: Color?
    let reduceTransparency: Bool
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fg = GlassForeground(colorScheme: colorScheme, texture: texture, reduceTransparency: reduceTransparency)

        VStack(spacing: 12) {
            // Toolbar Preview
            HStack(spacing: 8) {
                ForEach(0..<3) { i in
                    Text("Tab \(i + 1)")
                        .font(.system(size: 11, weight: i == 1 ? .semibold : .regular))
                        .foregroundStyle(i == 1 ? fg.primary : fg.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .modifier(GlassTabChipStyle(
                            isSelected: i == 1,
                            texture: texture,
                            opacity: opacity,
                            reduceTransparency: reduceTransparency
                        ))
                }
                Spacer()
            }
            .padding(10)
            .modifier(GlassToolbarStyle(
                texture: texture,
                opacity: opacity,
                reduceTransparency: reduceTransparency
            ))

            Divider().overlay(Color.white.opacity(0.12))

            // Content Preview
            HStack(spacing: 10) {
                // Thumbnail Preview
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.gray.opacity(0.25))
                    .frame(width: 80, height: 55)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.system(size: 20))
                            .foregroundStyle(fg.tertiary)
                    )
                    .modifier(GlassCardStyle(
                        texture: texture,
                        opacity: opacity,
                        isSelected: true,
                        isHovered: false,
                        reduceTransparency: reduceTransparency
                    ))

                VStack(alignment: .leading, spacing: 6) {
                    Text("Preview Item")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(fg.primary)
                    Text("Screenshot thumbnail preview")
                        .font(.system(size: 11))
                        .foregroundStyle(fg.secondary)
                    HStack(spacing: 8) {
                        Button("Primary") {}
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        Button("Secondary") {}
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                Spacer()
            }
            .padding(12)
            .modifier(GlassSurface(
                texture: texture,
                opacity: opacity,
                tintColor: tintColor,
                cornerRadius: 12,
                isInteractive: false,
                reduceTransparency: reduceTransparency
            ))

            // Text Contrast Test
            VStack(alignment: .leading, spacing: 4) {
                Text("Primary Text")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(fg.primary)
                Text("Secondary Text")
                    .font(.system(size: 12))
                    .foregroundStyle(fg.secondary)
                Text("Tertiary Text")
                    .font(.system(size: 11))
                    .foregroundStyle(fg.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .modifier(GlassSurface(
                texture: texture,
                opacity: opacity,
                tintColor: tintColor,
                cornerRadius: 10,
                isInteractive: false,
                reduceTransparency: reduceTransparency
            ))
        }
        .padding(14)
        // Preview는 별도 배경 카드 없이 직접 렌더링 — 중첩 방지
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.3))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
    }
}

// MARK: - View Extensions

extension View {
    /// Glass Surface 적용
    /// 패널 안의 카드·섹션 표면. 루트 패널만 Material을 갖고, 여기서는 블러를 다시 깔지 않는다.
    func glassSurface(
        texture: GlassTexture = GlassAppearanceSettings.shared.texture,
        tintColor: Color? = nil,
        cornerRadius: CGFloat = 12
    ) -> some View {
        modifier(GlassInnerSurface(texture: texture, cornerRadius: cornerRadius, tintColor: tintColor))
    }

    /// Glass Toolbar 적용
    func glassToolbar(
        texture: GlassTexture = GlassAppearanceSettings.shared.texture,
        opacity: Double = GlassAppearanceSettings.shared.opacity
    ) -> some View {
        let settings = GlassAppearanceSettings.shared
        return modifier(GlassToolbarStyle(
            texture: texture,
            opacity: opacity,
            reduceTransparency: settings.reduceTransparency
        ))
    }

    /// Glass Tab Chip 적용
    func glassTabChip(
        isSelected: Bool,
        texture: GlassTexture = GlassAppearanceSettings.shared.texture,
        opacity: Double = GlassAppearanceSettings.shared.opacity
    ) -> some View {
        let settings = GlassAppearanceSettings.shared
        return modifier(GlassTabChipStyle(
            isSelected: isSelected,
            texture: texture,
            opacity: opacity,
            reduceTransparency: settings.reduceTransparency
        ))
    }

    /// Glass Card 적용
    func glassCard(
        texture: GlassTexture = GlassAppearanceSettings.shared.texture,
        opacity: Double = GlassAppearanceSettings.shared.opacity,
        isSelected: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        let settings = GlassAppearanceSettings.shared
        return modifier(GlassCardStyle(
            texture: texture,
            opacity: opacity,
            isSelected: isSelected,
            isHovered: isHovered,
            reduceTransparency: settings.reduceTransparency
        ))
    }

    /// Glass Foreground 색상 접근용 헬퍼
    func glassForeground(
        texture: GlassTexture = GlassAppearanceSettings.shared.texture,
        reduceTransparency: Bool = GlassAppearanceSettings.shared.reduceTransparency
    ) -> GlassForeground {
        GlassForeground(
            colorScheme: .dark, // 기본값, 실제 사용 시 Environment에서 주입
            texture: texture,
            reduceTransparency: reduceTransparency
        )
    }
}

// MARK: - Environment Key for Glass Foreground

private struct GlassForegroundKey: EnvironmentKey {
    static let defaultValue = GlassForeground(
        colorScheme: .dark,
        texture: .frosted,
        reduceTransparency: false
    )
}

extension EnvironmentValues {
    var glassForeground: GlassForeground {
        get { self[GlassForegroundKey.self] }
        set { self[GlassForegroundKey.self] = newValue }
    }
}
