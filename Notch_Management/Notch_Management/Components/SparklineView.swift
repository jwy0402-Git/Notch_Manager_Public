import SwiftUI

// MARK: - SparklineView
// Catmull-Rom 근사 bezier + 기준선 + 동적 색상

struct SparklineView: View {

    let history: [Double]
    let frac: Double

    private var lineColor: Color {
        switch frac {
        case ..<0.50: return .accentColor
        case ..<0.75: return Color(red: 1, green: 0.65, blue: 0.1)
        default:      return Color(red: 1, green: 0.25, blue: 0.15)
        }
    }

    var body: some View {
        Canvas { ctx, size in
            guard history.count > 1 else { return }
            let w = size.width / CGFloat(history.count - 1)

            for ref: CGFloat in [0.5, 0.8] {
                let ry = size.height * (1 - ref)
                let line = Path { p in
                    p.move(to: .init(x: 0, y: ry))
                    p.addLine(to: .init(x: size.width, y: ry))
                }
                ctx.stroke(line, with: .color(.white.opacity(0.07)),
                           style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
            }

            var curve = Path()
            curve.move(to: CGPoint(x: 0, y: size.height * (1 - CGFloat(history[0]))))
            for i in 1..<history.count {
                let x0 = CGFloat(i-1) * w;  let y0 = size.height * (1 - CGFloat(history[i-1]))
                let x1 = CGFloat(i)   * w;  let y1 = size.height * (1 - CGFloat(history[i]))
                curve.addCurve(to: CGPoint(x: x1, y: y1),
                               control1: CGPoint(x: x0 + w*0.5, y: y0),
                               control2: CGPoint(x: x1 - w*0.5, y: y1))
            }
            ctx.stroke(curve, with: .color(lineColor.opacity(0.85)),
                       style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))

            var fill = curve
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(
                Gradient(colors: [lineColor.opacity(0.28), .clear]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint:   CGPoint(x: 0, y: size.height)
            ))
        }
        // Phase B5: VoiceOver가 추이 그래프 수치를 읽을 수 있도록
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("메모리 사용 추이")
        .accessibilityValue(String(format: "현재 %.0f퍼센트", frac * 100))
    }
}
