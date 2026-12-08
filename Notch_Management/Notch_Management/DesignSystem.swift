import SwiftUI
import AppKit

// MARK: - DS (Design System)
// 앱 전체의 디자인 토큰을 단일 출처(single source of truth)로 관리합니다.

enum DS {

    // MARK: - Color
    enum Color {
        static let primary:   SwiftUI.Color = .primary
        /// 보조 글자. 시스템 secondaryLabel(다크 약 55%)은 B3의 투과 Shell이 밝은 배경 위에서
        /// 회색(약 rgb 70~90)이 되면 4.5:1 밑으로 떨어진다 — 다크 78% · 라이트 70%로 고정한다.
        static let secondary: SwiftUI.Color = labelTone(dark: 0.78, light: 0.70)
        /// 메타데이터·캡션. 시스템 tertiaryLabel(약 25%)은 유리 패널 위에서 실측 2.6~2.8:1이라
        /// 본문 대비 기준(4.5:1)에 못 미친다 — 다크 66% · 라이트 68%(B3 실측: 다크 62%는 밝은 배경 위
        /// Clear 66% 카드에서 4.7:1, 라이트 64%는 어두운 배경 위 Clear 30% Timer 캡션이 4.49:1이었다).
        static let tertiary:  SwiftUI.Color = labelTone(dark: 0.66, light: 0.68)

        private static func labelTone(dark: CGFloat, light: CGFloat) -> SwiftUI.Color {
            SwiftUI.Color(NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(dark)
                    : NSColor.black.withAlphaComponent(light)
            })
        }

        // 표면·경계 토큰: 다크는 기존 흰색 알파 그대로, 라이트는 같은 역할의 검정 알파.
        // 고정 흰색이면 라이트 모드의 밝은 유리 위에서 표면과 경계가 사라진다.
        static let surfacePrimary:      SwiftUI.Color = adaptive(dark: 0.08, light: 0.05)
        static let surfaceSecondary:    SwiftUI.Color = adaptive(dark: 0.05, light: 0.035)
        static let surfaceSelected:     SwiftUI.Color = adaptive(dark: 0.14, light: 0.09)
        static let surfaceBorder:       SwiftUI.Color = adaptive(dark: 0.10, light: 0.09)
        static let surfaceBorderStrong: SwiftUI.Color = adaptive(dark: 0.28, light: 0.20)

        static let panelBorder: SwiftUI.Color = adaptive(dark: 0.14, light: 0.10)
        static let divider:     SwiftUI.Color = adaptive(dark: 0.12, light: 0.10)

        private static func adaptive(dark: CGFloat, light: CGFloat) -> SwiftUI.Color {
            SwiftUI.Color(NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.white.withAlphaComponent(dark)
                    : NSColor.black.withAlphaComponent(light)
            })
        }
        static let pillShadow:  SwiftUI.Color = .black.opacity(0.55)

        static let accent:      SwiftUI.Color = .accentColor
        static let destructive: SwiftUI.Color = SwiftUI.Color(NSColor.systemRed)
        static let warning:     SwiftUI.Color = SwiftUI.Color(NSColor.systemOrange)
        static let success:     SwiftUI.Color = SwiftUI.Color(NSColor.systemGreen)

        // MARK: 의미 기반(semantic) 토큰
        // 각 뷰가 직접 정의하던 하드코딩 색상을 단일 출처로 통합.
        // Apple 감성의 핵심인 "절제된 일관성"을 위해 모든 뷰가 이 토큰을 참조한다.
        static let timerActive:  SwiftUI.Color = SwiftUI.Color(red: 0.20, green: 0.50, blue: 1.00)
        static let timerPaused:  SwiftUI.Color = SwiftUI.Color(NSColor.systemOrange)
        static let timerLoop:    SwiftUI.Color = SwiftUI.Color(red: 0.55, green: 0.30, blue: 1.00)
        static let recording:    SwiftUI.Color = SwiftUI.Color(NSColor.systemRed)
        static let active:       SwiftUI.Color = SwiftUI.Color(red: 0.10, green: 0.85, blue: 0.70)

        // 메모리/잔량 압력 단계 — 4단계 공통 팔레트
        static let pressureLow:    SwiftUI.Color = SwiftUI.Color(red: 0.25, green: 0.55, blue: 1.00)
        static let pressureMid:    SwiftUI.Color = SwiftUI.Color(red: 0.30, green: 0.75, blue: 0.60)
        static let pressureHigh:   SwiftUI.Color = SwiftUI.Color(NSColor.systemOrange)
        static let pressureUrgent: SwiftUI.Color = SwiftUI.Color(red: 1.00, green: 0.22, blue: 0.18)
    }

    // MARK: - Typography
    // Apple HIG 기반: 최소 Body 13pt, 보조 12pt, 극소 11pt
    enum Typography {
        static let sectionHeader: Font = .system(size: 13, weight: .semibold)
        static let labelLarge:    Font = .system(size: 16, weight: .semibold)
        static let labelMedium:   Font = .system(size: 14, weight: .medium)
        static let labelSmall:    Font = .system(size: 13, weight: .regular)
        static let labelMicro:    Font = .system(size: 12, weight: .regular)
        // HIG 극소 11pt — 기존 10/11pt 하드코딩 텍스트의 통합 목적지
        static let caption:         Font = .system(size: 11, weight: .regular)
        static let captionMedium:   Font = .system(size: 11, weight: .medium)
        static let captionSemibold: Font = .system(size: 11, weight: .semibold)
        static let tabLabel:      Font = .system(size: 12, weight: .semibold)
        static let tabIcon:       Font = .system(size: 13)
        static let monoMedium:    Font = .system(size: 14, weight: .semibold, design: .monospaced)
        static let monoSmall:     Font = .system(size: 12, weight: .medium,   design: .monospaced)
        static let numericDisplay: Font = .system(size: 15, weight: .bold,    design: .monospaced)
    }

    // MARK: - Spacing
    enum Spacing {
        static let xxxs: CGFloat = 2
        static let xxs:  CGFloat = 4
        static let xs:   CGFloat = 6
        static let s:    CGFloat = 8
        static let m:    CGFloat = 10
        static let l:    CGFloat = 14
        static let xl:   CGFloat = 16
        static let xxl:  CGFloat = 20
        static let xxxl: CGFloat = 24
    }

    // MARK: - Radius
    enum Radius {
        static let pill:    CGFloat = 100
        static let card:    CGFloat = 12
        static let surface: CGFloat = 10
        static let input:   CGFloat = 8
        static let icon:    CGFloat = 7
        static let tag:     CGFloat = 6
        static let thumb:   CGFloat = 4
    }

    // MARK: - Animation
    // Apple Motion Design 원칙: "Container establishes space first; content reveals into the space."
    // 열기: width 먼저 확장(초대감) → height 따라 성장 → content 출현
    // 닫기: content 즉시 사라짐 → height 먼저 수축(단호하게) → width 따라 닫힘
    enum Animation {
        // 열기 전용 — 즉시 시작, spring 자연 가속으로 부드러운 곡선
        static let expand: SwiftUI.Animation =
            .spring(response: 0.30, dampingFraction: 0.82, blendDuration: 0)

        // 닫기 전용 — 빠르고 단호하게 수축
        static let collapse: SwiftUI.Animation =
            .spring(response: 0.24, dampingFraction: 0.90, blendDuration: 0)

        // 인터랙션 — 버튼 누름, 토글
        static let interactive: SwiftUI.Animation =
            .spring(response: 0.22, dampingFraction: 0.82, blendDuration: 0)

        // 마이크로 — hover, opacity
        static let micro: SwiftUI.Animation =
            .easeInOut(duration: 0.12)

        // 탭 전환 크로스페이드
        static let contentFade: SwiftUI.Animation =
            .easeInOut(duration: 0.15)

        // Reduced-motion fallbacks
        private static let expandAccessible:    SwiftUI.Animation = .easeInOut(duration: 0.18)
        private static let collapseAccessible:  SwiftUI.Animation = .easeInOut(duration: 0.14)
        private static let interactiveAccessible: SwiftUI.Animation = .easeInOut(duration: 0.10)

        static func expand(reducedMotion: Bool) -> SwiftUI.Animation {
            reducedMotion ? expandAccessible : expand
        }

        static func collapse(reducedMotion: Bool) -> SwiftUI.Animation {
            reducedMotion ? collapseAccessible : collapse
        }

        static func interactive(reducedMotion: Bool) -> SwiftUI.Animation {
            reducedMotion ? interactiveAccessible : interactive
        }
    }

    // MARK: - Shadow
    enum Shadow {
        struct Style {
            let color: SwiftUI.Color
            let radius: CGFloat
            let x: CGFloat
            let y: CGFloat
        }

        static let panel = Style(color: .black.opacity(0.55), radius: 24, x: 0, y: 8)
        static let card  = Style(color: .black.opacity(0.22), radius: 8,  x: 0, y: 3)
        static let glow  = Style(color: .white.opacity(0.12), radius: 6,  x: 0, y: 0)
    }

    // MARK: - Material
    enum Material {
        static let pill:    SwiftUI.Material = .ultraThinMaterial
        static let panel:   SwiftUI.Material = .regularMaterial
        static let overlay: SwiftUI.Material = .thickMaterial
        static let hud:     SwiftUI.Material = .ultraThinMaterial
    }
}

// MARK: - View Extensions

extension View {
    func glassBackground(
        material: Material = DS.Material.panel,
        cornerRadius: CGFloat = DS.Radius.card,
        borderOpacity: Double = 0.14
    ) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(AnyShapeStyle(material))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(DS.Color.panelBorder.opacity(borderOpacity), lineWidth: 0.5)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func dsShadow(_ style: DS.Shadow.Style) -> some View {
        shadow(color: style.color, radius: style.radius, x: style.x, y: style.y)
    }
}
