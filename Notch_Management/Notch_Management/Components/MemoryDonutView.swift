import SwiftUI

// MARK: - MemoryDonutView
// 애니메이션 도넛: 압박별 색상 전환 + round lineCap

struct MemoryDonutView: View {

    @ObservedObject var mem: MemoryMonitor

    @State private var animUsed:  Double = 0
    @State private var animWired: Double = 0
    @State private var animComp:  Double = 0

    var body: some View {
        Canvas { ctx, size in
            let cx = size.width / 2;  let cy = size.height / 2
            let r  = min(cx, cy) - 4
            let lw = max(7, min(11, size.height * 0.125))
            let total = max(mem.totalGB, 0.01)

            var bg = Path()
            bg.addArc(center: CGPoint(x: cx, y: cy), radius: r,
                      startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
            ctx.stroke(bg, with: .color(.gray.opacity(0.12)),
                       style: StrokeStyle(lineWidth: lw, lineCap: .round))

            let segs: [(Double, Color)] = [
                (animUsed,           pressureColor(animUsed)),
                (animWired / total,  .orange),
                (animComp  / total,  .purple),
            ]
            var start = -CGFloat.pi / 2
            for (frac, color) in segs {
                let sweep = CGFloat(frac) * 2 * .pi
                var path = Path()
                path.addArc(center: CGPoint(x: cx, y: cy), radius: r,
                            startAngle: Angle(radians: Double(start)),
                            endAngle:   Angle(radians: Double(start + sweep)),
                            clockwise: false)
                ctx.stroke(path, with: .color(color.opacity(0.9)),
                           style: StrokeStyle(lineWidth: lw, lineCap: .round))
                start += sweep
            }

            let usedTotal = segs.reduce(0) { $0 + $1.0 }
            let freeSweep = CGFloat(max(0, 1 - usedTotal)) * 2 * .pi
            var freePath = Path()
            freePath.addArc(center: CGPoint(x: cx, y: cy), radius: r,
                            startAngle: Angle(radians: Double(start)),
                            endAngle:   Angle(radians: Double(start + freeSweep)),
                            clockwise: false)
            ctx.stroke(freePath, with: .color(.gray.opacity(0.20)),
                       style: StrokeStyle(lineWidth: lw, lineCap: .round))
        }
        .overlay(
            VStack(spacing: 1) {
                Text(String(format: "%.1f", mem.usedGB))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(pressureColor(mem.usedFrac))
                Text("/ \(String(format: "%.0f", mem.totalGB))G")
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(DS.Color.tertiary)
            }
        )
        .onChange(of: mem.usedFrac)     { v in withAnimation(.easeOut(duration: 0.55)) { animUsed  = v } }
        .onChange(of: mem.wiredGB)      { v in withAnimation(.easeOut(duration: 0.55)) { animWired = v } }
        .onChange(of: mem.compressedGB) { v in withAnimation(.easeOut(duration: 0.55)) { animComp  = v } }
        .onAppear {
            animUsed  = mem.usedFrac
            animWired = mem.wiredGB
            animComp  = mem.compressedGB
        }
        // Phase B5: VoiceOver가 도넛 차트 수치를 읽을 수 있도록
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("메모리 사용량")
        .accessibilityValue(String(format: "%.0fGB 중 %.1fGB 사용, %.0f퍼센트",
                                   mem.totalGB, mem.usedGB, mem.usedFrac * 100))
    }

    func pressureColor(_ f: Double) -> Color {
        switch f {
        case ..<0.50: return Color(red: 0.25, green: 0.55, blue: 1.00)
        case ..<0.70: return Color(red: 0.30, green: 0.75, blue: 0.60)
        case ..<0.85: return Color(red: 1.00, green: 0.60, blue: 0.10)
        default:      return Color(red: 1.00, green: 0.22, blue: 0.18)
        }
    }
}
