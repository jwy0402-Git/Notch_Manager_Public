import SwiftUI

// MARK: - DustAnimatedCardView
// frameNames.count == 1 → 정적 PNG + 호흡 애니메이션
// frameNames.count  > 1 → TimelineView로 N장 프레임 순차 재생

struct DustAnimatedCardView: View {

    let variant: DustVariant

    @State private var breathScale: CGFloat = 1.0

    var body: some View {
        let frames = variant.frameNames
        if frames.count > 1 {
            TimelineView(.animation(minimumInterval: 1.0 / variant.animationFPS)) { tl in
                let t  = tl.date.timeIntervalSinceReferenceDate
                let fi = Int(t * variant.animationFPS) % frames.count
                Image(frames[fi])
                    .resizable()
                    .scaledToFit()
            }
            .id(variant)
            .transition(.opacity)
        } else {
            Image(variant.imageName)
                .resizable()
                .scaledToFit()
                .scaleEffect(breathScale)
                .id(variant)
                .transition(.opacity)
                .onAppear(perform: startBreathing)
        }
    }

    private func startBreathing() {
        withAnimation(
            .easeInOut(duration: 2.0).repeatForever(autoreverses: true)
        ) {
            breathScale = 1.03
        }
    }
}
