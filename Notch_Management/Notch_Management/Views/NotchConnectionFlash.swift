import SwiftUI

// MARK: - 기기 연결·해제 섬광(v0.1.3 B13 실기 수리 2차)
//
// 사용자 요청: 케이블·온라인으로 기기가 이어지면 노치에 그라데이션 섬광으로 알린다.
// 셸 테두리를 한 바퀴 도는 그라데이션 + 알약 아래로 번지는 빛(하드웨어 노치가 얇은 테두리 대부분을 가리므로) — 1.4~2.4초 뒤 사라진다.
// 감지(케이블만 꽂힘)는 약한 흰빛이 숨 쉬듯 이어지다가 연결 섬광이 뜨는 순간 바뀐다(최대 60초, 4차 수리 — 사용자 요청).
// 연결은 시원한 색, 해제는 따뜻한 색, 응답 없음(케이블은 꽂힘)은 흐린 따뜻한 색. 동작 줄이기면 돌지 않고 나타났다 사라진다.
// 섬광이 있는 동안만 타임라인이 돈다 — 평소에는 뷰가 없다. 누를 수 없다(표시 전용).

struct NotchConnectionFlash: View {
    @ObservedObject var center: NotchActivityCenter
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        ZStack {
            if let flash = center.flash {
                FlashBurst(flash: flash, reduceMotion: systemReduceMotion || center.settings.reduceMotion,
                           intensity: center.settings.intensity, width: width, height: height, cornerRadius: cornerRadius)
                    .id(flash.id)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .animation(.easeOut(duration: 0.25), value: center.flash?.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct FlashBurst: View {
    let flash: NotchConnectionFlashState
    let reduceMotion: Bool
    let intensity: Double
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let progress = min(max(context.date.timeIntervalSince(flash.startedAt) / flash.duration, 0), 1)
            frame(progress: progress)
        }
    }

    private var palette: [Color] {
        let rgb: [(Double, Double, Double)]
        switch flash.event.kind {
        case .connected: rgb = [(0.30, 0.85, 1.00), (0.36, 0.96, 0.72), (0.64, 0.52, 1.00)]
        case .disconnected: rgb = [(1.00, 0.70, 0.30), (1.00, 0.44, 0.50), (1.00, 0.84, 0.48)]
        case .detected: rgb = [(0.86, 0.92, 1.00), (0.60, 0.74, 0.96), (0.86, 0.92, 1.00)]
        case .silent: rgb = [(0.92, 0.70, 0.46), (0.80, 0.56, 0.52), (0.92, 0.70, 0.46)]
        }
        return rgb.map { Color(.sRGB, red: $0.0, green: $0.1, blue: $0.2, opacity: 1) }
    }

    /// 빠르게 켜지고, 잠시 머물고, 천천히 사라진다(0…1).
    private func envelope(_ p: Double) -> Double {
        // 8초 섬광(v0.1.3 B13 수리): 빠르게 켜지고 앞 70%는 밝게, 끝 30%에 사라진다.
        if p < 0.04 { return p / 0.04 }
        if p > 0.7 { return max(0, (1 - p) / 0.3) }
        return 1
    }

    /// 감지: 0.3초 동안 켜지고 숨 쉬듯 이어진다(동작 줄이기면 그대로 켜져 있다).
    private func breathing(_ elapsed: Double) -> Double {
        let rise = min(1, elapsed / 0.3)
        return reduceMotion ? rise : rise * (0.7 + 0.3 * sin(elapsed * 2 * .pi / 1.8))
    }

    @ViewBuilder
    private func frame(progress p: Double) -> some View {
        let detected = flash.event.kind == .detected
        let strength = detected ? 0.55 : flash.event.kind == .silent ? 0.7 : 1.0
        let shape = detected ? breathing(p * flash.duration) : envelope(p)
        let level = shape * strength * (0.55 + 0.45 * intensity)
        let colors = palette
        // 8초 동안 두 바퀴 돈다(한 바퀴면 너무 느려 움직임이 안 보인다).
        let angle = reduceMotion || detected ? 0 : p * 720
        ZStack {
            // 알약 아래로 번지는 빛 — 하드웨어 노치에 가려지지 않는 쪽.
            Ellipse()
                .fill(RadialGradient(colors: [colors[0].opacity(0.55 * level), colors[1].opacity(0.25 * level), .clear],
                                     center: .center, startRadius: 0, endRadius: width * 0.55))
                .frame(width: width * 1.45, height: height * 3.2)
                .offset(y: height * 0.9)
                .blur(radius: 16)
            // 은은한 빛(노치 Glow와 같은 세 겹): 넓게 번지는 그라데이션 · 색 띠 · 가는 밝은 심.
            let ring = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).inset(by: 2.5)
            let gradient = AngularGradient(colors: colors + [colors[0]], center: .center, angle: .degrees(angle))
            ring.stroke(gradient, lineWidth: 13)
                .blur(radius: 8)
                .opacity(0.55 * level)
            ring.stroke(gradient, lineWidth: 5)
                .opacity(0.85 * level)
            ring.stroke(Color.white.opacity(0.45 * level), lineWidth: 1)
        }
    }
}

/// 접힌 노치 아래 한 줄 — 섬광이 있으면 그 기기·상태, 없으면 작업 진행(기존 캡션).
struct NotchCollapsedCaption: View {
    @ObservedObject var center: NotchActivityCenter

    var body: some View {
        if let flash = center.flash {
            Text(flash.event.caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.72)))
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityIdentifier("notchConnectionCaption")
        } else {
            NotchActivityCaption(center: center, compact: true)
        }
    }
}
