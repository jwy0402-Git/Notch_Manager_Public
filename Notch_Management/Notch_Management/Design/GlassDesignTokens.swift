import SwiftUI
import AppKit

// MARK: - Glass Design System V2 — 공통 토큰
//
// 계층 (L0은 데스크톱 배경):
//   L1 shell    — 루트 패널. 화면에서 유일한 Material 층 (`GlassSurface`). 텍스처 = Material 두께, 불투명도 = scrim
//   L2 content  — Shell 위 콘텐츠. 별도 표면 없이 Shell에 바로 놓인다
//   L3 card     — 떠 있는 카드. Material 없이 광도 차·안쪽 하이라이트·확산 그림자로 분리 (`GlassInnerSurface`)
//   L4 floating — Floating Navigation·컨트롤. macOS 26+는 Liquid Glass, 그 이전은 토큰 기반 대체 표면
//   L5 overlay  — 팝오버·툴팁 (시스템 표면 사용)
//
// 깊이는 Material을 겹쳐서가 아니라 광도·테두리·그림자로 만든다 — 겹친 블러는 표면을 탁하게 한다.

enum GlassSurfaceLevel {
    case shell, content, card, floating, overlay

    /// 계층별 모서리 — 바깥에서 안으로 갈수록 작아져 동심원처럼 보이게 한다.
    var cornerRadius: CGFloat {
        switch self {
        case .shell:    return 24
        case .content:  return 18
        case .card:     return 14
        case .floating: return 20
        case .overlay:  return 12
        }
    }
}

/// Warm Neutral 팔레트 — 순수 흑백 대신 아주 약하게 따뜻한 중성색을 쓴다.
enum GlassPalette {
    /// Shell 밀도 scrim의 바탕색.
    static func scrimBase(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.078, green: 0.070, blue: 0.064)
            : Color(red: 0.985, green: 0.972, blue: 0.952)
    }

    /// System Auto Tint — 환경색을 덮지 않을 만큼만 얹는 따뜻한 중성 색조.
    static func autoTint(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.66, green: 0.55, blue: 0.44)
            : Color(red: 1.00, green: 0.90, blue: 0.78)
    }

    /// Reduce Transparency용 불투명 Shell.
    static func solidShell(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.115, green: 0.105, blue: 0.098)
            : Color(red: 0.955, green: 0.945, blue: 0.928)
    }

    /// L3 카드 바탕 광도 — 라이트는 하얗게 띄운다. 다크는 Shell이 이미 짙은 Deep에서만 한 단계 밝히고,
    /// 투과가 큰 Clear·Frosted에서는 밝히지 않는다 — 밝히면 밝은 배경 위 카드 글자 대비가 떨어진다(실측).
    static func cardFill(isDark: Bool, texture: GlassTexture, reduceTransparency: Bool) -> Color {
        let warmWhite = Color(red: 1.0, green: 0.97, blue: 0.93)
        if isDark {
            if reduceTransparency { return warmWhite.opacity(0.10) }
            switch texture {
            case .clear:   return .clear
            case .frosted: return warmWhite.opacity(0.02)
            case .deep:    return warmWhite.opacity(0.05)
            }
        }
        let boost = reduceTransparency ? 1.6 : 1.0
        return Color.white.opacity(min(0.42 + texture.innerFillOpacity * 2 * boost, 0.85))
    }

    /// L3 카드 밀도(검정 alpha) — 다크에서 Shell 투과가 클수록 카드가 글자 뒤 밀도를 보탠다.
    /// 깊이는 상단 반사광·테두리·그림자가 맡는다.
    static func cardDensity(isDark: Bool, texture: GlassTexture, reduceTransparency: Bool) -> Double {
        guard isDark, !reduceTransparency else { return 0 }
        switch texture {
        case .clear:   return 0.20
        case .frosted: return 0.10
        case .deep:    return 0
        }
    }

    /// L4 Floating 대체 표면 바탕 (Liquid Glass를 쓰지 않을 때).
    static func floatingFill(isDark: Bool) -> Color {
        isDark
            ? Color(red: 1.0, green: 0.97, blue: 0.93).opacity(0.10)
            : Color.white.opacity(0.70)
    }
}

/// 방향성 Specular Edge — 좌상단 광원을 가정해 위·왼쪽 테두리만 밝고 아래로 사라진다.
/// 모든 변에 같은 흰 선을 두르는 방식보다 유리의 두께감이 드러난다.
enum GlassEdgeHighlight {
    static func gradient(isDark: Bool, intensity: Double) -> LinearGradient {
        let colors: [Color] = isDark
            ? [.white.opacity(0.30 * intensity), .white.opacity(0.07 * intensity), .white.opacity(0.02)]
            : [.white.opacity(0.95), .white.opacity(0.45 * intensity), .black.opacity(0.06)]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Shell 안쪽 두 번째 반사선 — Deep은 두꺼운 유리처럼 더 밝게.
    static func innerRim(isDark: Bool, texture: GlassTexture) -> Color {
        let deep = texture == .deep
        return Color.white.opacity(isDark ? (deep ? 0.10 : 0.04) : (deep ? 0.55 : 0.35))
    }

    /// Deep Shell의 내부 광도 경사 — 위는 빛을 받고 아래는 두께만큼 짙어진다.
    static func depthGradient(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [.white.opacity(0.05), .clear, .black.opacity(0.12)]
                : [.white.opacity(0.22), .clear, .black.opacity(0.05)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 카드 상단의 얇은 안쪽 반사광.
    static func innerTop(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: [.white.opacity(isDark ? 0.16 : 0.90), .white.opacity(0)],
            startPoint: .top, endPoint: .center
        )
    }
}

/// 넓고 부드러운 Ambient Shadow — 계층과 텍스처별로 깊이를 다르게 준다.
struct GlassAmbientShadow {
    let color: Color
    let radius: CGFloat
    let y: CGFloat

    /// Shell 확산 그림자 — 두꺼운 텍스처일수록 짙고 넓다. 창 아래 여백(`NotchGeometry.shadowMargin`) 안에 머문다.
    static func shell(isDark: Bool, texture: GlassTexture = .frosted) -> GlassAmbientShadow {
        switch texture {
        case .clear:   return GlassAmbientShadow(color: .black.opacity(isDark ? 0.34 : 0.12), radius: 22, y: 10)
        case .frosted: return GlassAmbientShadow(color: .black.opacity(isDark ? 0.45 : 0.16), radius: 26, y: 12)
        case .deep:    return GlassAmbientShadow(color: .black.opacity(isDark ? 0.55 : 0.20), radius: 26, y: 13)
        }
    }

    /// Shell 접촉 그림자 — 확산 그림자와 겹쳐 가장자리를 또렷하게 띄운다(Dual-layer).
    static func shellContact(isDark: Bool) -> GlassAmbientShadow {
        GlassAmbientShadow(color: .black.opacity(isDark ? 0.30 : 0.10), radius: 3, y: 1)
    }

    static func card(isDark: Bool, texture: GlassTexture) -> GlassAmbientShadow {
        let depth: Double
        switch texture {
        case .clear:   depth = 0.7
        case .frosted: depth = 1.0
        case .deep:    depth = 1.35
        }
        return GlassAmbientShadow(
            color: .black.opacity((isDark ? 0.20 : 0.07) * depth),
            radius: 6 + 4 * depth,
            y: 2 + 2 * depth
        )
    }

    static func floating(isDark: Bool) -> GlassAmbientShadow {
        GlassAmbientShadow(color: .black.opacity(isDark ? 0.32 : 0.10), radius: 14, y: 5)
    }
}

extension View {
    func glassShadow(_ shadow: GlassAmbientShadow) -> some View {
        self.shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
    }
}

// MARK: - L4 Floating Surface

/// 패널 위에 떠 있는 Navigation·컨트롤 표면. 텍스처(유리 종류)와 불투명도(밀도 scrim)를 Shell과 함께 따른다.
/// macOS 26 이상에서는 Liquid Glass를 쓰고, 그 이전이거나 `NotchGlassFallback` 실행 인자가 있으면
/// 토큰 기반 대체 표면(광도 fill + Specular Edge + 그림자)을 쓴다.
struct GlassFloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let texture: GlassTexture

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var settings = GlassAppearanceSettings.shared

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let tint = settings.effectiveTintColor(for: colorScheme)
        // `Glass` 타입은 macOS 26 SDK(Xcode 26 / Swift 6.2)에만 있다. `#available`은 런타임 검사라
        // 컴파일 게이트가 아니므로, 그 SDK가 없는 툴체인에서는 아래 분기를 아예 컴파일하지 않는다.
        // (이 가드가 없으면 Xcode 16 CI에서 `cannot find type 'Glass' in scope`로 빌드가 죽는다.)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), settings.allowsLiquidGlass {
            let glass: Glass = texture == .clear ? .clear : .regular
            // Shell과 같은 밀도 scrim을 유리 위·글자 아래에 깐다 — Floating 컨트롤도 불투명도를 따르고,
            // 밝은 배경 위 다크 모드에서 유리가 밝아져 흰 글자가 2.8~4.4:1로 떨어지던 문제를 막는다(B3 실측).
            let density = texture.scrimOpacity(for: settings.opacity,
                                               isDark: isDark,
                                               increaseContrast: settings.increaseContrast)
            content
                .background(shape.fill(GlassPalette.scrimBase(isDark: isDark).opacity(density)))
                .glassEffect(tint.map { glass.tint($0.opacity(0.22)) } ?? glass, in: shape)
                .glassShadow(.floating(isDark: isDark))
        } else {
            fallbackSurface(content, isDark: isDark, tint: tint)
        }
        #else
        fallbackSurface(content, isDark: isDark, tint: tint)
        #endif
    }

    /// 토큰 기반 대체 표면(광도 fill + Specular Edge + 그림자) — Liquid Glass를 쓸 수 없거나 사용자가 끈 경우.
    /// 컴파일러 분기 양쪽에서 같은 모양을 쓰도록 한 곳에 둔다.
    private func fallbackSurface(_ content: Content, isDark: Bool, tint: Color?) -> some View {
        content
            .background(
                shape
                    .fill(settings.reduceTransparency ? GlassPalette.solidShell(isDark: isDark) : GlassPalette.floatingFill(isDark: isDark))
                    .overlay(tint.map { shape.fill($0.opacity(texture.tintOverlayOpacity * 0.6)) })
                    .overlay(shape.strokeBorder(GlassEdgeHighlight.gradient(isDark: isDark, intensity: 1.0), lineWidth: 0.75))
                    .glassShadow(.floating(isDark: isDark))
            )
    }
}

extension View {
    func glassFloating<S: InsettableShape>(in shape: S, texture: GlassTexture = GlassAppearanceSettings.shared.texture) -> some View {
        modifier(GlassFloatingSurface(shape: shape, texture: texture))
    }
}

// MARK: - Proximity Capsule (Floating Navigation)

/// 커서 접근에 반응하는 유리 캡슐의 재질값 — 텍스처·라이트/다크·접근성 설정을 따른다.
/// 강도(0…1)는 뷰가 불투명도 하나로 곱해 표면 광도·경계광·안쪽 반사광이 함께 변하게 한다.
struct GlassProximityTokens {
    let fill: Double
    let edge: Double
    let innerHighlight: Double
    let shadowOpacity: Double
    let shadowRadius: CGFloat
    let shadowY: CGFloat
    let contrastBorder: Double

    init(texture: GlassTexture, isDark: Bool, increaseContrast: Bool, reduceTransparency: Bool) {
        let depth: Double
        switch texture {
        case .clear:   depth = 0.7
        case .frosted: depth = 1.0
        case .deep:    depth = 1.35
        }
        // 다크: 밝힘으로 띄운다. 라이트: 하얀 유리판 + 그림자로 들어 올린다(선택 칩 0.92보다 옅게).
        let baseFill = isDark ? 0.085 + 0.03 * depth : 0.42 + 0.14 * depth
        fill = reduceTransparency ? (isDark ? 0.20 : 0.90) : (increaseContrast ? baseFill * 1.4 : baseFill)
        edge = (texture == .clear ? 1.25 : 1.0) * (increaseContrast ? 1.3 : 1.0)
        innerHighlight = texture == .clear ? 0 : (texture == .deep ? 0.9 : 0.6)
        shadowOpacity = (isDark ? 0.26 : 0.09) * depth
        shadowRadius = 3 + 3 * CGFloat(depth)
        shadowY = 1 + CGFloat(depth)
        contrastBorder = increaseContrast ? 0.35 : 0
    }
}

/// Floating Navigation의 Proximity 캡슐 — 하나의 캡슐이 대상 사이를 이동하며 펼쳐진다(Highlight Transfer).
/// `lift`(확장 진행도)가 깊이(그림자·안쪽 반사광)를, 바깥의 불투명도가 반응 강도를 맡는다.
/// System Auto Tint에서는 색을 얹지 않는다 — 기본 파란 Accent를 hover에 쓰지 않는다.
struct GlassProximityCapsule: View {
    let lift: Double
    let texture: GlassTexture
    let tint: Color?
    let tokens: GlassProximityTokens
    let isDark: Bool

    var body: some View {
        let shape = Capsule(style: .continuous)
        let base = Color.white
        shape
            .fill(base.opacity(tokens.fill))
            .overlay(tint.map { shape.fill($0.opacity(texture.tintOverlayOpacity * 0.9)) })
            .overlay(shape.strokeBorder(GlassEdgeHighlight.gradient(isDark: isDark, intensity: tokens.edge),
                                        lineWidth: 0.75))
            .overlay(shape.strokeBorder(GlassEdgeHighlight.innerTop(isDark: isDark), lineWidth: 1)
                        .opacity(tokens.innerHighlight * lift))
            .overlay(shape.strokeBorder((isDark ? Color.white : Color.black).opacity(tokens.contrastBorder), lineWidth: 1))
            .shadow(color: .black.opacity(tokens.shadowOpacity * (0.35 + 0.65 * lift)),
                    radius: tokens.shadowRadius * CGFloat(0.5 + 0.5 * lift), x: 0, y: tokens.shadowY * CGFloat(lift))
    }
}

/// Floating Navigation 탭 칩 — 선택·눌림만 그린다. Hover는 칩이 아니라 공유 Proximity 캡슐이 맡는다
/// (`GlassNavChipStyle`의 개별 hover 채움을 쓰면 두 겹으로 반응한다).
/// `glow`는 아이콘 존재감을, `occlusion`은 다른 메뉴의 펼친 캡슐에 덮인 정도(그만큼 흐려진다)를 뜻한다.
struct GlassProximityChipStyle: ButtonStyle {
    let isSelected: Bool
    let glow: Double
    let occlusion: Double

    func makeBody(configuration: Configuration) -> some View {
        ProximityChip(configuration: configuration, isSelected: isSelected, glow: glow, occlusion: occlusion)
    }

    private struct ProximityChip: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let glow: Double
        let occlusion: Double
        @Environment(\.colorScheme) private var colorScheme
        @ObservedObject private var settings = GlassAppearanceSettings.shared

        var body: some View {
            let isDark = colorScheme == .dark
            let accent = settings.effectiveTintColor(for: colorScheme) ?? Color.accentColor
            let restOpacity = isDark ? 0.80 : 0.70
            let foreground: Color = isSelected
                ? (isDark ? .white : .black)
                : (isDark ? Color.white : Color.black).opacity(restOpacity + (1 - restOpacity) * glow)
            let pressedFill = (isDark ? Color.white : Color.black).opacity(isDark ? 0.12 : 0.08)
            configuration.label
                .foregroundStyle(foreground)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? (isDark ? Color.white.opacity(0.17) : Color.white.opacity(0.92))
                                         : (configuration.isPressed ? pressedFill : .clear))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(isSelected ? accent.opacity(isDark ? 0.45 : 0.35) : .clear, lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(isSelected ? (isDark ? 0.25 : 0.10) : 0), radius: 4, y: 1)
                )
                .opacity(1 - occlusion)
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

// MARK: - Interactive State (Navigation chip)

/// Floating Navigation의 탭 칩 — Normal / Hover / Pressed / Selected / Focused.
/// 선택은 파란 테두리 대신 표면 광도·미세한 강조 테두리·전경 대비로 구분한다.
struct GlassNavChipStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        GlassNavChip(configuration: configuration, isSelected: isSelected)
    }

    private struct GlassNavChip: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        @State private var isHovering = false
        @Environment(\.colorScheme) private var colorScheme
        @ObservedObject private var settings = GlassAppearanceSettings.shared

        var body: some View {
            let isDark = colorScheme == .dark
            let accent = settings.effectiveTintColor(for: colorScheme) ?? Color.accentColor
            let fill: Color = {
                if isSelected { return isDark ? Color.white.opacity(0.17) : Color.white.opacity(0.92) }
                if configuration.isPressed { return (isDark ? Color.white : Color.black).opacity(isDark ? 0.12 : 0.08) }
                if isHovering { return (isDark ? Color.white : Color.black).opacity(isDark ? 0.07 : 0.05) }
                return .clear
            }()
            configuration.label
                .foregroundStyle(isSelected
                                 ? (isDark ? Color.white : Color.black)
                                 : (isDark ? Color.white.opacity(0.80) : Color.black.opacity(0.70)))
                .background(
                    Capsule(style: .continuous)
                        .fill(fill)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(isSelected ? accent.opacity(isDark ? 0.45 : 0.35) : .clear, lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(isSelected ? (isDark ? 0.25 : 0.10) : 0), radius: 4, y: 1)
                )
                .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .onHover { isHovering = $0 }
        }
    }
}
