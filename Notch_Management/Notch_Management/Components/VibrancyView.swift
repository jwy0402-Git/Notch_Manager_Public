import SwiftUI
import AppKit

// MARK: - VibrancyView
// NSVisualEffectView를 SwiftUI로 감싸 내부 콘텐츠에 macOS vibrancy 효과를 적용합니다.
// 탭 콘텐츠 영역에 사용하여 텍스트/아이콘이 배경 블러와 함께 진동(vibrant)하게 렌더링됩니다.

struct VibrancyView<Content: View>: NSViewRepresentable {
    let blendingMode: NSVisualEffectView.BlendingMode
    let material: NSVisualEffectView.Material
    let content: Content

    init(
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        material: NSVisualEffectView.Material = .sidebar,
        @ViewBuilder content: () -> Content
    ) {
        self.blendingMode = blendingMode
        self.material = material
        self.content = content()
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.blendingMode = blendingMode
        effect.material = material
        effect.state = .active

        let hosting = NSHostingView(rootView: content)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.autoresizingMask = [.width, .height]
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
