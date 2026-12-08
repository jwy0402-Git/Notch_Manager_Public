import SwiftUI

// MARK: - 커스텀 균등 분할 레이아웃

// SwiftUI Layout 프로토콜 자체가 macOS 13.0+ 전용 — 사용처(TimerView.swift)에서
// #available 분기로 macOS 12.3~12.x는 GeometryReader 기반 폴백을 사용한다.
@available(macOS 13.0, *)
struct EvenStackLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count    = CGFloat(subviews.count)
        let totalGap = spacing * (count - 1)
        let cardH    = max((bounds.height - totalGap) / count, 44)
        var y        = bounds.minY
        for view in subviews {
            view.place(at: CGPoint(x: bounds.minX, y: y),
                       proposal: ProposedViewSize(width: bounds.width, height: cardH))
            y += cardH + spacing
        }
    }
}

// MARK: - MarqueeText
// 텍스트가 넘칠 때 호버 시 원형 벨트 방식으로 순환 스크롤, 넘치지 않으면 중앙 정렬

private struct _TextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct MarqueeText: View {
    let text : String
    let font : Font
    let color: Color
    var speed: CGFloat = 44    // pts / sec

    @State private var offset        : CGFloat = 0
    @State private var textWidth     : CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var scrollTask    : Task<Void, Never>? = nil

    private let gap: CGFloat = 40   // 마지막 글자와 다음 순환 첫 글자 사이 간격

    private var overflows: Bool { textWidth > containerWidth + 2 }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                // 측정용 숨김 텍스트 — fixedSize 로 전체 너비 확보
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background(GeometryReader { tg in
                        Color.clear
                            .preference(key: _TextWidthKey.self, value: tg.size.width)
                    })

                if overflows {
                    // 원형 순환: [원본][gap][복사본] — 복사본이 원본 위치에 오는 순간 리셋
                    HStack(spacing: gap) {
                        Text(text)
                            .font(font).foregroundColor(color)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Text(text)
                            .font(font).foregroundColor(color)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    .offset(x: offset)
                } else {
                    // 텍스트가 충분히 짧으면 중앙 정렬, 스크롤 없음
                    Text(text)
                        .font(font)
                        .foregroundColor(color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .frame(width: w, alignment: .leading)
            .clipped()
            .onPreferenceChange(_TextWidthKey.self) { textWidth = $0 }
            .onAppear    { containerWidth = w }
            .onChange(of: w) { containerWidth = $0 }
        }
        .onHover { hovering in
            if hovering && overflows { startScroll() } else { stopScroll() }
        }
    }

    private func startScroll() {
        scrollTask?.cancel()
        offset = 0
        let cycle = textWidth + gap   // 한 사이클 = 원본 길이 + 간격
        scrollTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)   // 시작 전 대기
            while !Task.isCancelled {
                let dur = Double(cycle / speed)
                withAnimation(.linear(duration: dur)) { offset = -cycle }
                try? await Task.sleep(nanoseconds: UInt64(dur * 1_000_000_000))
                guard !Task.isCancelled else { break }
                // 복사본이 원본 위치에 정확히 도달 → 순간 리셋 (시각적 점프 없음)
                offset = 0
                try? await Task.sleep(nanoseconds: 40_000_000)   // 한 프레임 여유
            }
        }
    }

    private func stopScroll() {
        scrollTask?.cancel()
        scrollTask = nil
        withAnimation(.spring(response: 0.25)) { offset = 0 }
    }
}

