import CoreGraphics
import Foundation

// MARK: - Proximity-Reactive Navigation — 순수 계산 엔진
//
// Expanded Notch의 Floating Navigation이 클릭·직접 hover 전에 커서 접근 거리에 반응하도록 하는 계산부.
// 뷰·탭 모델을 모른다 — 메뉴는 인덱스와 CGRect(같은 좌표계)로만 다룬다.
//
//   커서 위치 → 메뉴 Hit Rect까지 최단 거리 → 반응 강도(glow)·확장 진행도(expansion) → 뷰가 spring으로 보간
//
// 규칙:
//   - 커서 아래 메뉴는 항상 활성 대상이다. 틈(gap)에서만 기존 대상을 잠시 유지한다(깜빡임 방지).
//     그래서 펼친 캡슐이 이웃을 덮어도 "보이는 대상 = 클릭되는 대상"이 유지된다.
//   - 메뉴명은 가장 가까운 대상 하나만 펼친다. 이웃은 상한(neighborResponse) 안의 미세 반응만 받는다.
//   - 실제 탭 선택과 무관하다(선택은 클릭에서만 바뀐다).

/// 거리·반응 파라미터 — 여러 뷰에 흩지 않고 여기서만 정한다.
nonisolated struct ProximityConfiguration: Equatable, Sendable {
    /// 반응 시작 거리. 이보다 멀면 반응이 없고 뷰도 갱신되지 않는다.
    var reactionRadius: CGFloat = 84
    /// 메뉴명 노출이 시작되는 거리(Pre-hover Zone 바깥 경계).
    var revealDistance: CGFloat = 34
    /// 이 거리 안에서는 캡슐이 완전히 펼쳐진다(Full Expansion Zone).
    var fullExpansionDistance: CGFloat = 12
    /// 활성 대상이 아닌 메뉴에 남기는 미세 반응의 상한(0…1).
    var neighborResponse: Double = 0.35
    /// 메뉴 사이 틈에서 기존 대상을 유지하는 가로 여유(pt). 다른 메뉴의 가로 범위 안에서는 유지하지 않는다.
    var gapHold: CGFloat = 6
    /// 갱신 중복 제거 단위 — 같은 단계 안의 커서 이동은 같은 스냅샷이 된다.
    var quantum: Double = 0.02
    /// 커서가 영역을 벗어난 뒤 Idle로 돌아가기까지의 유예(초).
    var exitGrace: TimeInterval = 0.08

    static let standard = ProximityConfiguration()
}

// MARK: - 거리와 반응 곡선

nonisolated enum ProximityField {
    /// 점에서 사각형까지의 최단 거리 — 안쪽이면 0. 넓은 메뉴의 끝부분도 자연스럽게 반응한다.
    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// 가로 거리 — 한 줄로 놓인 메뉴에서 대상 선택의 기준.
    static func horizontalDistance(from x: CGFloat, to rect: CGRect) -> CGFloat {
        max(rect.minX - x, 0, x - rect.maxX)
    }

    static func smoothstep(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 표면 광도·경계광의 강도 — 반응 반경 끝에서 0, 메뉴 위에서 1.
    static func glow(distance: CGFloat, config: ProximityConfiguration = .standard) -> Double {
        guard config.reactionRadius > 0 else { return 0 }
        return smoothstep(Double(1 - distance / config.reactionRadius))
    }

    /// 캡슐 확장·메뉴명 노출 진행도 — revealDistance 밖에서 0, fullExpansionDistance 안에서 1.
    static func expansion(distance: CGFloat, config: ProximityConfiguration = .standard) -> Double {
        let span = config.revealDistance - config.fullExpansionDistance
        guard span > 0 else { return distance <= config.fullExpansionDistance ? 1 : 0 }
        return smoothstep(Double((config.revealDistance - distance) / span))
    }

    static func quantize(_ value: Double, step: Double) -> Double {
        guard step > 0 else { return value }
        return (value / step).rounded() * step
    }
}

// MARK: - 활성 대상 선택 (Single Active Proximity Target)

nonisolated enum ProximityTargeting {
    /// 활성 대상 하나를 고른다.
    /// 1. 커서가 메뉴 안이면 그 메뉴.
    /// 2. 커서가 어떤 메뉴의 가로 범위 안이면(툴바 위·아래) 그 메뉴.
    /// 3. 틈이나 양 끝 밖이면, 기존 대상이 gapHold 안에 있을 때만 유지하고 아니면 가로로 가장 가까운 메뉴.
    /// 가장 가까운 메뉴도 반응 반경 밖이면 대상이 없다.
    static func target(for point: CGPoint, items: [CGRect], current: Int?,
                       config: ProximityConfiguration = .standard) -> Int? {
        guard !items.isEmpty else { return nil }
        let candidate = items.firstIndex { $0.contains(point) }
            ?? items.firstIndex { ProximityField.horizontalDistance(from: point.x, to: $0) == 0 }
            ?? heldOrNearest(point: point, items: items, current: current, config: config)
        guard ProximityField.distance(from: point, to: items[candidate]) <= config.reactionRadius else { return nil }
        return candidate
    }

    private static func heldOrNearest(point: CGPoint, items: [CGRect], current: Int?,
                                      config: ProximityConfiguration) -> Int {
        if let current, items.indices.contains(current),
           ProximityField.horizontalDistance(from: point.x, to: items[current]) <= config.gapHold {
            return current
        }
        let distances = items.map { ProximityField.horizontalDistance(from: point.x, to: $0) }
        return distances.indices.min { distances[$0] < distances[$1] } ?? 0
    }
}

// MARK: - 스냅샷 (뷰가 그리는 목표값)

nonisolated struct ProximitySnapshot: Equatable, Sendable {
    /// 메뉴명을 펼치는 대상(없으면 Idle).
    var active: Int?
    /// 대상의 표면 반응 강도(0…1).
    var activeGlow: Double
    /// 대상의 캡슐 확장·메뉴명 노출 진행도(0…1).
    var activeExpansion: Double
    /// 메뉴별 표면 반응 — 대상은 activeGlow, 이웃은 neighborResponse 이하.
    var glows: [Double]
    /// 툴바 표면 광점의 가로 위치(같은 좌표계). Idle이면 nil.
    var pointerX: CGFloat?

    static func idle(count: Int) -> ProximitySnapshot {
        ProximitySnapshot(active: nil, activeGlow: 0, activeExpansion: 0,
                          glows: Array(repeating: 0, count: count), pointerX: nil)
    }

    var isIdle: Bool { active == nil && pointerX == nil && glows.allSatisfy { $0 == 0 } }
}

nonisolated enum ProximityEngine {
    /// 커서 위치(없으면 nil)와 메뉴 Hit Rect로 목표 스냅샷을 만든다. 값은 quantum 단위로 반올림해
    /// 같은 단계 안의 이동이 같은 스냅샷이 되게 한다(뷰 갱신 중복 제거).
    static func snapshot(point: CGPoint?, items: [CGRect], current: Int?,
                         config: ProximityConfiguration = .standard) -> ProximitySnapshot {
        guard let point, !items.isEmpty else { return .idle(count: items.count) }
        let active = ProximityTargeting.target(for: point, items: items, current: current, config: config)
        guard let active else { return .idle(count: items.count) }
        let q = { ProximityField.quantize($0, step: config.quantum) }
        let activeDistance = ProximityField.distance(from: point, to: items[active])
        let activeGlow = q(ProximityField.glow(distance: activeDistance, config: config))
        // 반응 반경 끝에서 강도가 0으로 반올림되면 Idle과 같다 — 광점 위치만으로 뷰를 갱신하지 않는다.
        guard activeGlow > 0 else { return .idle(count: items.count) }
        let glows = items.indices.map { index -> Double in
            if index == active { return activeGlow }
            let glow = ProximityField.glow(distance: ProximityField.distance(from: point, to: items[index]), config: config)
            return min(q(glow * config.neighborResponse), config.neighborResponse)
        }
        return ProximitySnapshot(active: active, activeGlow: activeGlow,
                                 activeExpansion: q(ProximityField.expansion(distance: activeDistance, config: config)),
                                 glows: glows, pointerX: point.x.rounded())
    }
}

// MARK: - Edge-aware 확장 배치 (Stable Icon Anchors)

/// 칩 치수 — 앱의 칩 레이아웃(아이콘 18pt, 비선택 좌우 8pt, 선택 좌우 12pt, 아이콘-이름 5pt)과 같아야 한다.
nonisolated struct ProximityChipMetrics: Equatable, Sendable {
    var iconWidth: CGFloat = 18
    var compactPadding: CGFloat = 8
    var expandedPadding: CGFloat = 12
    var labelSpacing: CGFloat = 5

    static let standard = ProximityChipMetrics()
}

nonisolated enum ProximityExpansionDirection: Equatable, Sendable {
    /// 메뉴명이 아이콘 오른쪽에 펼쳐진다.
    case trailing
    /// 메뉴명이 아이콘 왼쪽에 펼쳐진다.
    case leading
}

/// 한 메뉴의 확장 배치. 아이콘은 제자리(slot 중앙)에 고정되고, 캡슐과 메뉴명만 한쪽으로 자란다.
nonisolated struct ProximityPlacement: Equatable, Sendable {
    var direction: ProximityExpansionDirection
    /// 아이콘만 있는 칩(레이아웃상의 고정 위치).
    var collapsed: CGRect
    /// 완전히 펼친 캡슐.
    var expanded: CGRect
    /// 완전히 드러난 메뉴명의 위치.
    var labelFrame: CGRect

    /// 진행도 p(0…1)에서의 캡슐 — 접힌 칩에서 펼친 캡슐로 양 끝을 보간한다.
    func capsule(progress: Double) -> CGRect {
        let p = CGFloat(min(max(progress, 0), 1))
        let minX = collapsed.minX + (expanded.minX - collapsed.minX) * p
        let maxX = collapsed.maxX + (expanded.maxX - collapsed.maxX) * p
        return CGRect(x: minX, y: collapsed.minY, width: maxX - minX, height: collapsed.height)
    }
}

nonisolated enum ProximityExpansionLayout {
    static func iconRect(in slot: CGRect, metrics: ProximityChipMetrics = .standard) -> CGRect {
        CGRect(x: slot.midX - metrics.iconWidth / 2, y: slot.minY, width: metrics.iconWidth, height: slot.height)
    }

    /// 펼침 방향을 고른다 — 툴바 왼쪽 절반은 오른쪽으로, 오른쪽 절반은 왼쪽으로(툴바 안쪽을 향해) 펼친다.
    /// 그 방향이 보이는 범위(bounds)를 더 많이 넘으면 반대쪽을 쓰고, 그래도 넘치면 캡슐만 범위 안으로 민다.
    /// `obstacle`(선택 칩)과 부딪히면, 반대쪽이 범위 안이고 부딪히지 않을 때 반대쪽으로 펼친다
    /// (B2 실측: 선택 칩 옆 메뉴의 이름이 선택 칩 글자 위에 겹쳐 "도타이머"로 보였다).
    static func placement(slot: CGRect, labelWidth: CGFloat, bounds: ClosedRange<CGFloat>, avoiding obstacle: CGRect? = nil,
                          metrics: ProximityChipMetrics = .standard) -> ProximityPlacement {
        let icon = iconRect(in: slot, metrics: metrics)
        let reveal = metrics.labelSpacing + max(labelWidth, 0)
        let trailing = CGRect(x: icon.minX - metrics.expandedPadding, y: slot.minY,
                              width: metrics.iconWidth + reveal + metrics.expandedPadding * 2, height: slot.height)
        let leading = trailing.offsetBy(dx: -reveal, dy: 0)
        let prefersTrailing = slot.midX <= (bounds.lowerBound + bounds.upperBound) / 2
        let (preferred, other) = prefersTrailing ? (trailing, leading) : (leading, trailing)
        var useOther = overflow(of: other, in: bounds) < overflow(of: preferred, in: bounds)
        if let obstacle, collides(useOther ? other : preferred, with: obstacle, metrics: metrics),
           !collides(useOther ? preferred : other, with: obstacle, metrics: metrics),
           overflow(of: useOther ? preferred : other, in: bounds) == 0 {
            useOther.toggle()
        }
        let chosen = useOther ? other : preferred
        let direction: ProximityExpansionDirection = (chosen == trailing) ? .trailing : .leading
        let labelX = direction == .trailing ? icon.maxX + metrics.labelSpacing : icon.minX - reveal
        return ProximityPlacement(direction: direction, collapsed: slot,
                                  expanded: clamp(chosen, to: bounds),
                                  labelFrame: CGRect(x: labelX, y: slot.minY, width: max(labelWidth, 0), height: slot.height))
    }

    /// 이미 메뉴명을 품은 칩(선택된 탭) — 확장 없이 제자리 칩이 곧 캡슐이다.
    static func inlinePlacement(slot: CGRect, metrics: ProximityChipMetrics = .standard) -> ProximityPlacement {
        let labelX = inlineIconRect(in: slot, metrics: metrics).maxX + metrics.labelSpacing
        return ProximityPlacement(direction: .trailing, collapsed: slot, expanded: slot,
                                  labelFrame: CGRect(x: labelX, y: slot.minY,
                                                     width: max(slot.maxX - metrics.expandedPadding - labelX, 0),
                                                     height: slot.height))
    }

    /// 메뉴명을 품은 칩(선택된 탭)의 내용(아이콘+이름) — 다른 캡슐이 여기에 닿으면 칩 전체가 비킨다(글자 겹침 방지).
    static func inlineContentRect(in slot: CGRect, metrics: ProximityChipMetrics = .standard) -> CGRect {
        slot.insetBy(dx: metrics.expandedPadding, dy: 0)
    }

    /// 메뉴명을 품은 칩(선택된 탭)의 아이콘 — 가운데가 아니라 왼쪽 여백(expandedPadding) 뒤에 있다.
    static func inlineIconRect(in slot: CGRect, metrics: ProximityChipMetrics = .standard) -> CGRect {
        CGRect(x: slot.minX + metrics.expandedPadding, y: slot.minY, width: metrics.iconWidth, height: slot.height)
    }

    /// 다른 메뉴의 펼친 캡슐이 이 칩의 아이콘을 덮는 정도(0…1) — 1이면 아이콘이 완전히 비킨다.
    /// 일부만 덮인 아이콘이 캡슐 끝에서 반쯤 비쳐 보이지 않도록(B2 실측: "웹" 캡슐 끝에 카메라 아이콘이 걸침)
    /// fullOcclusionOverlap(3pt) 이상 겹치면 완전히 가린 것으로 본다.
    static let fullOcclusionOverlap: CGFloat = 3

    static func occlusion(of slot: CGRect, by capsule: CGRect, metrics: ProximityChipMetrics = .standard) -> Double {
        occlusion(ofIcon: iconRect(in: slot, metrics: metrics), by: capsule)
    }

    static func occlusion(ofIcon icon: CGRect, by capsule: CGRect) -> Double {
        let overlap = min(icon.maxX, capsule.maxX) - max(icon.minX, capsule.minX)
        guard overlap > 0, icon.width > 0 else { return 0 }
        return Double(min(overlap / min(fullOcclusionOverlap, icon.width), 1))
    }

    /// 이웃 칩의 내용(여백 안쪽)에 닿을 때만 충돌로 본다 — 펼친 캡슐은 아이콘 쪽으로 여백만큼(4pt) 칩 밖에 나온다.
    private static func collides(_ frame: CGRect, with obstacle: CGRect, metrics: ProximityChipMetrics) -> Bool {
        let content = obstacle.insetBy(dx: metrics.compactPadding, dy: 0)
        return min(frame.maxX, content.maxX) - max(frame.minX, content.minX) > 0
    }

    private static func overflow(of frame: CGRect, in bounds: ClosedRange<CGFloat>) -> CGFloat {
        max(bounds.lowerBound - frame.minX, 0) + max(frame.maxX - bounds.upperBound, 0)
    }

    private static func clamp(_ frame: CGRect, to bounds: ClosedRange<CGFloat>) -> CGRect {
        let available = bounds.upperBound - bounds.lowerBound
        guard frame.width <= available else {
            return CGRect(x: bounds.lowerBound, y: frame.minY, width: available, height: frame.height)
        }
        if frame.minX < bounds.lowerBound { return frame.offsetBy(dx: bounds.lowerBound - frame.minX, dy: 0) }
        if frame.maxX > bounds.upperBound { return frame.offsetBy(dx: bounds.upperBound - frame.maxX, dy: 0) }
        return frame
    }
}

// MARK: - 포인터 종료 유예 (Pointer Exit Grace)

/// 커서가 영역을 벗어나도 exitGrace 동안은 마지막 위치를 유지한다. 그 사이 다시 움직이면 종료를 취소한다.
/// 시간은 주입한다 — 뷰는 유예 시점에 `settle(at:)`을 부른다.
nonisolated struct ProximityPointerState: Equatable, Sendable {
    private(set) var point: CGPoint?
    private(set) var exitRequestedAt: TimeInterval?

    mutating func move(to point: CGPoint) {
        self.point = point
        exitRequestedAt = nil
    }

    mutating func exit(at time: TimeInterval) {
        guard point != nil, exitRequestedAt == nil else { return }
        exitRequestedAt = time
    }

    /// 유예가 지났으면 Idle로 돌아가고 true를 돌려준다.
    @discardableResult
    mutating func settle(at time: TimeInterval, grace: TimeInterval) -> Bool {
        guard let requested = exitRequestedAt, time - requested >= grace else { return false }
        reset()
        return true
    }

    /// 패널 접힘·창 이탈·표시 변경 — 즉시 Idle.
    mutating func reset() {
        point = nil
        exitRequestedAt = nil
    }
}

// MARK: - 표시 정책

nonisolated enum ProximityPresentation {
    /// 활성 대상 — 커서 반응이 키보드 포커스보다 우선하고, 커서가 없으면 포커스된 메뉴의 이름을 보인다.
    static func activeTarget(pointerTarget: Int?, focusTarget: Int?) -> Int? {
        pointerTarget ?? focusTarget
    }

    /// 선택된 탭의 메뉴명 불투명도. 다른 메뉴가 펼쳐지는 동안만 흐려지고(Hover 우선), 끝나면 돌아온다.
    /// 폭은 바꾸지 않는다 — 폭을 줄이면 모든 이웃이 움직인다(Icon Anchor Jump).
    static func selectedLabelOpacity(selectedIsActive: Bool, activeExpansion: Double) -> Double {
        guard !selectedIsActive else { return 1 }
        return 1 - 0.55 * min(max(activeExpansion, 0), 1)
    }

    /// 동작 줄이기에서는 거리에 따라 폭이 계속 변하지 않고 절반 지점에서 펼침/접힘만 바뀐다(짧은 페이드로 전환).
    static func presentedExpansion(_ expansion: Double, reduceMotion: Bool) -> Double {
        guard reduceMotion else { return expansion }
        return expansion >= 0.5 ? 1 : 0
    }

    /// 메뉴명 글자 불투명도 — 캡슐이 먼저 열리고 글자가 뒤따른다(같은 진행도에서 파생).
    static func labelOpacity(progress: Double) -> Double {
        ProximityField.smoothstep((progress - 0.2) / 0.8)
    }

    /// 펼쳐질 캡슐이 덮을 이웃 아이콘의 흐려짐 진행 — 진행도 앞쪽 45%에서 끝나 메뉴명 글자가 닿기 전에 비켜난다
    /// (실측: 이웃이 캡슐 경계와 함께 흐려지면 드러나는 글자와 아이콘이 겹쳐 보였다).
    static func neighborFade(expansion: Double) -> Double {
        ProximityField.smoothstep(expansion / 0.45)
    }
}

/// 모션 파라미터 — 앱이 SwiftUI 애니메이션으로 옮긴다. Reduce Motion이면 확대·이동 없이 짧은 페이드만 쓴다.
nonisolated struct ProximityMotion: Equatable, Sendable {
    /// spring 응답(초) — SwiftUI `.spring(response:dampingFraction:)`의 response.
    var expandResponse: Double
    var collapseResponse: Double
    var dampingFraction: Double
    /// Reduce Motion에서 쓰는 페이드 길이(초).
    var fadeDuration: Double
    /// 활성 아이콘의 최대 시각 배율.
    var maxIconScale: Double
    /// 메뉴명을 가로 마스크로 드러낼지(아니면 불투명도만).
    var revealsWithMask: Bool
    var usesSpring: Bool

    static let standard = ProximityMotion(expandResponse: 0.22, collapseResponse: 0.28, dampingFraction: 0.86,
                                          fadeDuration: 0.10, maxIconScale: 1.04, revealsWithMask: true, usesSpring: true)
    static let reduced = ProximityMotion(expandResponse: 0.10, collapseResponse: 0.10, dampingFraction: 1,
                                         fadeDuration: 0.10, maxIconScale: 1.0, revealsWithMask: false, usesSpring: false)

    static func resolve(reduceMotion: Bool) -> ProximityMotion { reduceMotion ? .reduced : .standard }
}
