import SwiftUI

// MARK: - Notch Activity Glow — 노치 셸 테두리 효과 (v0.1.2 Build 4)
//
// 셸(접힘: 알약 · 펼침: 패널)과 같은 둥근 경로 위에만 그린다. 창 프레임·노치 기준점·클릭 영역은 바꾸지 않는다(allowsHitTesting false).
// 정적인 전체 점등은 타임라인 없이 한 번만 그리고, 순환·호흡·완료 사라짐만 TimelineView로 다시 그린다 — 작업이 없으면 뷰 자체가 없다.
// 시스템 "동작 줄이기" 또는 앱 설정의 움직임 줄이기가 켜지면 순환·호흡 대신 전체 점등.
// Glow는 표시 전용이다 — 누를 수 없고, 작업 상세는 펼친 패널(File Tray·모음 검토)에서 본다.

struct NotchActivityGlow: View {
    @ObservedObject var center: NotchActivityCenter
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        ZStack {
            if let glow = center.glow {
                let mode = center.settings.effectiveMode(for: glow.entry.kind, systemReduceMotion: systemReduceMotion)
                GlowStroke(entry: glow.entry, color: glow.profile.color, mode: mode,
                           intensity: center.settings.intensity, period: center.settings.speed.period,
                           cornerRadius: cornerRadius, reduceMotion: systemReduceMotion || center.settings.reduceMotion)
                    .id(glow.entry.id)   // 작업이 바뀌면 시간축을 새로 시작
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .animation(.easeOut(duration: 0.35), value: center.glow?.entry.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GlowStroke: View {
    let entry: NotchActivityEntry
    let color: NotchGlowColor
    let mode: NotchGlowMode
    let intensity: Double
    let period: Double
    let cornerRadius: CGFloat
    let reduceMotion: Bool

    /// 테두리 두께 — v0.1.3 B13 수리(사용자: 잘 안 띈다)로 2 → 4pt(하드웨어 노치에 가려지지 않는 아래쪽이 더 보이게).
    private static let lineWidth: CGFloat = 4

    var body: some View {
        if NotchGlowMath.animates(kind: entry.kind, mode: mode) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                frame(elapsed: context.date.timeIntervalSince(entry.startedAt), animated: true)
            }
        } else {
            frame(elapsed: 0, animated: false)
        }
    }

    private var colors: [Color] {
        color.palette.map { Color(.sRGB, red: $0.0, green: $0.1, blue: $0.2, opacity: 1) }
    }

    private var shape: some InsettableShape {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).inset(by: Self.lineWidth / 2)
    }

    /// 은은한 빛(v0.1.3 B13 — 사용자: 단색이라 촌스럽다): 이웃 색 그라데이션이 테두리를 따라 천천히 흐르고,
    /// 넓게 번지는 빛 · 색 띠 · 가는 밝은 심 세 겹으로 그린다. 밝기는 아주 조금씩 숨 쉰다. 동작 줄이기면 흐름·숨쉬기 없이 그대로.
    @ViewBuilder
    private func frame(elapsed: Double, animated: Bool) -> some View {
        let level = NotchGlowMath.level(kind: entry.kind, mode: mode, elapsed: elapsed, period: period) * intensity
        let moving = animated && !reduceMotion
        let drift = moving ? elapsed / max(period, 0.1) * 90 : 0
        let shimmer = moving ? 0.86 + 0.14 * sin(elapsed * 2 * .pi / 2.6) : 1
        let c = colors
        // 띠는 진한 색끼리만 섞는다(밝은 색이 반투명하게 섞이면 회색빛으로 탁해진다 — 미리보기로 확인). 밝은 색은 심·꼬리에만.
        let gradient = AngularGradient(colors: [c[0], c[1], c[0], c[2], c[0]], center: .center, angle: .degrees(drift))
        let orbit = mode == .orbit
        ZStack {
            // 1. 넓게 번지는 빛
            shape.stroke(gradient, lineWidth: Self.lineWidth * 3.2)
                .blur(radius: 9)
                .opacity((orbit ? 0.45 : 0.7) * level * shimmer)
            // 2. 색 띠
            shape.stroke(gradient, lineWidth: Self.lineWidth)
                .opacity((orbit ? 0.6 : 0.95) * level)
            // 3. 가는 밝은 심 — 빛나는 느낌
            shape.stroke(c[3].opacity(0.55 * level * shimmer), lineWidth: 1.2)
            if orbit {
                // 경로를 따라 도는 밝은 꼬리(이웃 색 번짐 + 밝은 심)
                let segments = NotchGlowMath.orbitSegments(phase: NotchGlowMath.phase(elapsed: elapsed, period: period))
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    shape.trim(from: seg.from, to: seg.to)
                        .stroke(c[1].opacity(0.85 * level), style: StrokeStyle(lineWidth: Self.lineWidth * 3, lineCap: .round))
                        .blur(radius: 7)
                    shape.trim(from: seg.from, to: seg.to)
                        .stroke(c[3].opacity(level), style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                }
            }
        }
    }
}

/// 진행 상황 한 줄(예: "Auto-Review 분석 중 · 42%"). 실제 진행률이 있을 때만 %를 쓴다.
struct NotchActivityCaption: View {
    @ObservedObject var center: NotchActivityCenter
    /// 접힌 상태에서는 진행률이 있거나 실패일 때만 보인다(검토 대기 같은 긴 상태가 화면을 계속 가리지 않게).
    let compact: Bool

    var body: some View {
        if let glow = center.glow, !compact || glow.entry.progress != nil || glow.entry.kind == .failed {
            let (r, g, b) = glow.profile.color.rgb
            HStack(spacing: 6) {
                Circle().fill(Color(.sRGB, red: r, green: g, blue: b, opacity: 1)).frame(width: 6, height: 6)
                Text(Self.text(glow.entry, compact: compact))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.72)))
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("notchActivityCaption")
        }
    }

    static func text(_ entry: NotchActivityEntry, compact: Bool) -> String {
        var parts = [entry.kind.label]
        if let percent = entry.progressText { parts.append(percent) }
        if !compact, !entry.detail.isEmpty { parts.append(entry.detail) }
        return parts.joined(separator: " · ")
    }
}
