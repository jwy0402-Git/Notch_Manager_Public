import AppKit
import SwiftUI

// MARK: - DustState

enum DustState: Equatable {
    case serene    // RAM < 40%  — 여유롭고 느긋함
    case idle      // RAM 40-65% — 정상 작동
    case busy      // RAM 65-80% — 바쁘게 일하는 중
    case stressed  // RAM 80-90% — 압박 주의
    case panic     // RAM 90%+  — 위기 상황

    static func from(frac: Double) -> DustState {
        switch frac {
        case ..<0.40: return .serene
        case ..<0.65: return .idle
        case ..<0.80: return .busy
        case ..<0.90: return .stressed
        default:      return .panic
        }
    }

    var cgColor: CGColor {
        switch self {
        case .serene:   return CGColor(red: 0.353, green: 0.784, blue: 0.980, alpha: 1) // #5AC8FA
        case .idle:     return CGColor(red: 0.039, green: 0.518, blue: 1.000, alpha: 1) // #0A84FF
        case .busy:     return CGColor(red: 1.000, green: 0.584, blue: 0.000, alpha: 1) // #FF9500
        case .stressed: return CGColor(red: 1.000, green: 0.231, blue: 0.188, alpha: 1) // #FF3B30
        case .panic:    return CGColor(red: 1.000, green: 0.231, blue: 0.188, alpha: 1)
        }
    }

    var color: Color {
        switch self {
        case .serene:   return Color(red: 0.353, green: 0.784, blue: 0.980)
        case .idle:     return Color(red: 0.039, green: 0.518, blue: 1.000)
        case .busy:     return Color(red: 1.000, green: 0.584, blue: 0.000)
        case .stressed: return Color(red: 1.000, green: 0.231, blue: 0.188)
        case .panic:    return Color(red: 1.000, green: 0.231, blue: 0.188)
        }
    }

    var label: String {
        switch self {
        case .serene:   return "여유로워요"
        case .idle:     return "괜찮아요"
        case .busy:     return "열심히 해요"
        case .stressed: return "조심해요"
        case .panic:    return "위험해요"
        }
    }

    var sublabel: String {
        switch self {
        case .serene:   return "메모리 여유 충분"
        case .idle:     return "메모리 정상 범위"
        case .busy:     return "메모리 사용 중"
        case .stressed: return "메모리 압박 주의"
        case .panic:    return "메모리 부족 경고"
        }
    }

    var frameInterval: TimeInterval {
        switch self {
        case .serene:   return 0.22
        case .idle:     return 0.15
        case .busy:     return 0.10
        case .stressed: return 0.065
        case .panic:    return 0.035
        }
    }
}

// MARK: - DustRenderer (Menubar NSImage — 18×18pt CGContext)

struct DustRenderer {
    static let size: CGFloat = 18

    static func makeFrame(state: DustState, frameIdx: Int) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return img }
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx, state: state, frameIdx: frameIdx, cx: 9, cy: 9.5, sc: 1)
        return img
    }

    private static func draw(_ ctx: CGContext, state: DustState,
                              frameIdx: Int, cx: CGFloat, cy: CGFloat, sc: CGFloat) {
        let c = state.cgColor

        // 1. Radial glow
        let glowR = 9.0 * sc
        let glowA: CGFloat = state == .panic
            ? CGFloat(0.18 + 0.14 * abs(sin(Double(frameIdx) * 0.4)))
            : 0.22
        let cs = CGColorSpaceCreateDeviceRGB()
        if let gc = c.copy(alpha: glowA), let cc = c.copy(alpha: 0),
           let grad = CGGradient(colorsSpace: cs,
                                  colors: [gc, cc] as CFArray,
                                  locations: [0, 1] as [CGFloat]) {
            ctx.saveGState()
            ctx.drawRadialGradient(grad,
                                   startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                   endCenter:   CGPoint(x: cx, y: cy), endRadius: glowR,
                                   options: [])
            ctx.restoreGState()
        }

        // 2. Body (slightly organic oval)
        ctx.setFillColor(c)
        ctx.fillEllipse(in: CGRect(x: cx-5.4*sc, y: cy-5.7*sc, width: 10.8*sc, height: 11.4*sc))

        // 3. Eyes
        let blink = frameIdx % 28 == 0
        let eyeW  = 1.9 * sc
        let eyeLX = cx - 2.4 * sc
        let eyeRX = cx + 2.4 * sc
        let eyeY  = cy - 1.0 * sc
        let white  = CGColor(red: 1, green: 1, blue: 1, alpha: 1.0)
        let white8 = CGColor(red: 1, green: 1, blue: 1, alpha: 0.85)

        switch state {
        case .serene:
            let h: CGFloat = blink ? 0.25*sc : 0.9*sc
            ctx.setFillColor(white8)
            ctx.fillEllipse(in: CGRect(x: eyeLX-eyeW/2, y: eyeY-h/2, width: eyeW, height: h))
            ctx.fillEllipse(in: CGRect(x: eyeRX-eyeW/2, y: eyeY-h/2, width: eyeW, height: h))
        case .panic:
            let d = 1.1 * sc
            ctx.setStrokeColor(white); ctx.setLineWidth(0.85*sc); ctx.setLineCap(.round)
            for ex in [eyeLX, eyeRX] {
                ctx.move(to: .init(x: ex-d, y: eyeY-d)); ctx.addLine(to: .init(x: ex+d, y: eyeY+d)); ctx.strokePath()
                ctx.move(to: .init(x: ex+d, y: eyeY-d)); ctx.addLine(to: .init(x: ex-d, y: eyeY+d)); ctx.strokePath()
            }
        default:
            let h: CGFloat = blink ? 0.25*sc : 1.9*sc
            ctx.setFillColor(white)
            ctx.fillEllipse(in: CGRect(x: eyeLX-eyeW/2, y: eyeY-h/2, width: eyeW, height: h))
            ctx.fillEllipse(in: CGRect(x: eyeRX-eyeW/2, y: eyeY-h/2, width: eyeW, height: h))
        }

        // 4. Orbit particles
        let angle  = Double(frameIdx) * (.pi / 4.0)
        let oR     = 7.2 * sc
        let p1 = CGPoint(x: cx + oR * CGFloat(cos(angle)),   y: cy + oR * CGFloat(sin(angle)))
        let p2 = CGPoint(x: cx - oR * CGFloat(cos(angle)),   y: cy - oR * CGFloat(sin(angle)))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.72))
        ctx.fillEllipse(in: CGRect(x: p1.x-0.85*sc, y: p1.y-0.85*sc, width: 1.7*sc, height: 1.7*sc))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.40))
        ctx.fillEllipse(in: CGRect(x: p2.x-0.65*sc, y: p2.y-0.65*sc, width: 1.3*sc, height: 1.3*sc))
    }
}

// MARK: - DustCardView (SwiftUI Canvas, self-animating — for popover & system tab)

struct DustCardView: View {
    let state: DustState

    var body: some View {
        TimelineView(.animation(minimumInterval: state.frameInterval)) { tl in
            Canvas { ctx, size in
                let t  = tl.date.timeIntervalSinceReferenceDate
                let fi = Int(t / state.frameInterval) % 256
                drawCard(ctx: ctx, size: size, frameIdx: fi)
            }
        }
    }

    private func drawCard(ctx: GraphicsContext, size: CGSize, frameIdx: Int) {
        let cx = size.width / 2
        let cy = size.height / 2
        let sc = size.width / 18.0
        let c  = state.color

        // 1. Glow
        let glowR = 9.0 * sc
        let glowA: Double = state == .panic
            ? 0.18 + 0.14 * abs(sin(Double(frameIdx) * 0.4))
            : 0.22
        ctx.fill(
            Path(ellipseIn: CGRect(x: cx-glowR, y: cy-glowR, width: glowR*2, height: glowR*2)),
            with: .radialGradient(Gradient(colors: [c.opacity(glowA), .clear]),
                                  center: .init(x: cx, y: cy),
                                  startRadius: 0, endRadius: glowR)
        )

        // 2. Body
        ctx.fill(Path(ellipseIn: CGRect(x: cx-5.4*sc, y: cy-5.7*sc,
                                        width: 10.8*sc, height: 11.4*sc)),
                 with: .color(c))

        // 3. Eyes
        let blink  = frameIdx % 28 == 0
        let eyeW   = 1.9 * sc
        let eyeLX  = cx - 2.4 * sc; let eyeRX = cx + 2.4 * sc
        let eyeY   = cy - 1.0 * sc

        switch state {
        case .serene:
            let h = blink ? 0.25*sc : 0.9*sc
            for ex in [eyeLX, eyeRX] {
                ctx.fill(Path(ellipseIn: CGRect(x: ex-eyeW/2, y: eyeY-h/2, width: eyeW, height: h)),
                         with: .color(.white.opacity(0.85)))
            }
        case .panic:
            let d = 1.1 * sc
            for ex in [eyeLX, eyeRX] {
                var p = Path()
                p.move(to: .init(x: ex-d, y: eyeY-d)); p.addLine(to: .init(x: ex+d, y: eyeY+d))
                p.move(to: .init(x: ex+d, y: eyeY-d)); p.addLine(to: .init(x: ex-d, y: eyeY+d))
                ctx.stroke(p, with: .color(.white),
                           style: StrokeStyle(lineWidth: 0.85*sc, lineCap: .round))
            }
        default:
            let h = blink ? 0.25*sc : 1.9*sc
            for ex in [eyeLX, eyeRX] {
                ctx.fill(Path(ellipseIn: CGRect(x: ex-eyeW/2, y: eyeY-h/2, width: eyeW, height: h)),
                         with: .color(.white))
            }
        }

        // 4. Orbit particles
        let angle = Double(frameIdx) * (.pi / 4.0)
        let oR    = 7.2 * sc
        let p1 = CGPoint(x: cx + oR * CGFloat(cos(angle)),  y: cy + oR * CGFloat(sin(angle)))
        let p2 = CGPoint(x: cx - oR * CGFloat(cos(angle)),  y: cy - oR * CGFloat(sin(angle)))
        ctx.fill(Path(ellipseIn: CGRect(x: p1.x-0.85*sc, y: p1.y-0.85*sc, width: 1.7*sc, height: 1.7*sc)),
                 with: .color(.white.opacity(0.72)))
        ctx.fill(Path(ellipseIn: CGRect(x: p2.x-0.65*sc, y: p2.y-0.65*sc, width: 1.3*sc, height: 1.3*sc)),
                 with: .color(.white.opacity(0.40)))
    }
}
