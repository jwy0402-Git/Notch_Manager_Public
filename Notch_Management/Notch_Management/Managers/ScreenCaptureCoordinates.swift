import CoreGraphics

// AppKit은 주 화면 좌하단 기준 y-up, ScreenCaptureKit은 주 화면 좌상단 기준 y-down을 사용합니다.
// 두 프레임을 직접 비교하면 외부 화면의 세로 위치와 scale을 잘못 선택할 수 있습니다.
enum ScreenCaptureCoordinates {
    static func quartzRect(fromCocoa rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: primaryDisplayHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    static func sourceRect(
        forCocoaSelection selection: CGRect,
        inQuartzDisplay display: CGRect,
        primaryDisplayHeight: CGFloat
    ) -> CGRect {
        let quartzSelection = quartzRect(
            fromCocoa: selection,
            primaryDisplayHeight: primaryDisplayHeight
        )
        return quartzSelection.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    static func matchingDisplayIndex(
        forCocoaScreen screen: CGRect,
        quartzDisplayFrames: [CGRect],
        primaryDisplayHeight: CGFloat
    ) -> Int? {
        let target = quartzRect(fromCocoa: screen, primaryDisplayHeight: primaryDisplayHeight)
        return bestFrameIndex(for: target, candidates: quartzDisplayFrames)
    }

    static func matchingScreenIndex(
        forQuartzRect rect: CGRect,
        cocoaScreenFrames: [CGRect],
        primaryDisplayHeight: CGFloat
    ) -> Int? {
        let frames = cocoaScreenFrames.map {
            quartzRect(fromCocoa: $0, primaryDisplayHeight: primaryDisplayHeight)
        }
        return bestFrameIndex(for: rect, candidates: frames)
    }

    private static func bestFrameIndex(for target: CGRect, candidates: [CGRect]) -> Int? {
        guard !candidates.isEmpty else { return nil }
        let point = CGPoint(x: target.midX, y: target.midY)
        if let index = candidates.firstIndex(where: { $0.contains(point) }) { return index }
        return candidates.indices.max { lhs, rhs in
            candidates[lhs].intersection(target).area < candidates[rhs].intersection(target).area
        }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
