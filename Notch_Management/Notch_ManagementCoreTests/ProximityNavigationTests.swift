import CoreGraphics
import Foundation
import Testing

// Proximity-Reactive Floating Navigation — 순수 엔진 회귀.
// 비호스팅 타깃이라 앱·사용자 설정 없이 거리·대상 선택·배치·종료 유예·표시 정책만 확인한다.

/// 실제 툴바와 같은 치수의 고정 레이아웃 — 좌우 5pt 여백, 칩 34pt(아이콘 18 + 8·8), 간격 2pt, 높이 30pt.
/// `selected` 칩은 메뉴명을 품어 넓다(97pt).
private enum Toolbar {
    static let count = 11
    static let gap: CGFloat = 2
    static let chipY: CGFloat = 4
    static let chipHeight: CGFloat = 30

    static func slots(selected: Int? = 0, selectedWidth: CGFloat = 97) -> [CGRect] {
        var x: CGFloat = 5
        return (0..<count).map { index in
            let width = index == selected ? selectedWidth : 34
            defer { x += width + gap }
            return CGRect(x: x, y: chipY, width: width, height: chipHeight)
        }
    }

    static func bounds(_ slots: [CGRect]) -> ClosedRange<CGFloat> {
        3...((slots.last?.maxX ?? 0) + 5 - 3)
    }

    /// 툴바 아래 `below`pt 지점.
    static func point(x: CGFloat, below: CGFloat) -> CGPoint {
        CGPoint(x: x, y: chipY + chipHeight + below)
    }
}

@Suite("Proximity — 거리와 반응 곡선")
struct ProximityFieldTests {
    let rect = CGRect(x: 100, y: 10, width: 34, height: 30)

    @Test("Hit Rect 안은 0, 바깥은 가장 가까운 변·모서리까지의 거리")
    func distanceToRect() {
        #expect(ProximityField.distance(from: CGPoint(x: 117, y: 25), to: rect) == 0)
        #expect(ProximityField.distance(from: CGPoint(x: 100, y: 40), to: rect) == 0)  // 경계 포함
        #expect(ProximityField.distance(from: CGPoint(x: 120, y: 60), to: rect) == 20)  // 바로 아래
        #expect(ProximityField.distance(from: CGPoint(x: 90, y: 25), to: rect) == 10)   // 왼쪽
        #expect(ProximityField.distance(from: CGPoint(x: 97, y: 44), to: rect) == 5)    // 모서리 대각선 3-4-5
    }

    @Test("넓은 메뉴의 끝부분은 중심점 거리보다 가깝다 — 끝에서도 반응한다")
    func wideItemEdgeReacts() {
        let wide = CGRect(x: 0, y: 0, width: 200, height: 30)
        let nearEnd = CGPoint(x: 195, y: 50)
        let centreDistance = hypot(nearEnd.x - wide.midX, nearEnd.y - wide.midY)
        #expect(ProximityField.distance(from: nearEnd, to: wide) == 20)
        #expect(centreDistance > 90)
    }

    @Test("Smoothstep — 끝점 0·1, 중간 0.5, 단조 증가, 범위 밖 고정")
    func smoothstep() {
        #expect(ProximityField.smoothstep(0) == 0)
        #expect(ProximityField.smoothstep(1) == 1)
        #expect(ProximityField.smoothstep(0.5) == 0.5)
        #expect(ProximityField.smoothstep(-3) == 0)
        #expect(ProximityField.smoothstep(7) == 1)
        let samples = stride(from: 0.0, through: 1.0, by: 0.05).map(ProximityField.smoothstep)
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test("Glow — 반경 밖 0, 메뉴 위 1, 거리에 따라 단조 감소")
    func glowFalloff() {
        let config = ProximityConfiguration.standard
        #expect(ProximityField.glow(distance: config.reactionRadius, config: config) == 0)
        #expect(ProximityField.glow(distance: config.reactionRadius + 40, config: config) == 0)
        #expect(ProximityField.glow(distance: 0, config: config) == 1)
        let values = [80, 60, 40, 20, 0].map { ProximityField.glow(distance: CGFloat($0), config: config) }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test("Expansion — 80·40pt에서는 펼치지 않고, 20pt에서 일부, 메뉴 위에서 완전")
    func expansionZones() {
        let config = ProximityConfiguration.standard
        #expect(ProximityField.expansion(distance: 80, config: config) == 0)
        #expect(ProximityField.expansion(distance: 40, config: config) == 0)
        let mid = ProximityField.expansion(distance: 20, config: config)
        #expect(mid > 0.4 && mid < 0.9)
        #expect(ProximityField.expansion(distance: config.fullExpansionDistance, config: config) == 1)
        #expect(ProximityField.expansion(distance: 0, config: config) == 1)
        // 40pt는 반응(glow)은 있지만 메뉴명은 아직 — Proximity와 Pre-hover 단계가 나뉜다.
        #expect(ProximityField.glow(distance: 40, config: config) > 0.3)
    }

    @Test("Quantize — 같은 단계 안의 값은 같아진다")
    func quantize() {
        #expect(ProximityField.quantize(0.501, step: 0.02) == ProximityField.quantize(0.509, step: 0.02))
        #expect(ProximityField.quantize(0.37, step: 0) == 0.37)
    }
}

@Suite("Proximity — 활성 대상 선택과 틈 유지")
struct ProximityTargetingTests {
    let slots = Toolbar.slots()

    @Test("커서 아래 메뉴는 기존 대상과 상관없이 항상 대상이다")
    func pointerInsideWins() {
        for (index, slot) in slots.enumerated() {
            let inside = CGPoint(x: slot.midX, y: slot.midY)
            #expect(ProximityTargeting.target(for: inside, items: slots, current: (index + 1) % slots.count) == index)
            // 경계 바로 안쪽 1pt — 틈 유지가 다른 메뉴 위를 덮지 않는다.
            let edge = CGPoint(x: slot.minX + 1, y: slot.midY)
            #expect(ProximityTargeting.target(for: edge, items: slots, current: max(index - 1, 0)) == index)
        }
    }

    @Test("툴바 아래에서는 가로 범위로 고른다 — 세로 거리가 같으면 유클리드 거리 히스테리시스가 끈적해지지 않는다")
    func belowBarUsesColumn() {
        let third = slots[3]
        for below in [10, 40, 70] as [CGFloat] {
            let point = Toolbar.point(x: third.minX + 2, below: below)
            #expect(ProximityTargeting.target(for: point, items: slots, current: 2) == 3)
        }
    }

    @Test("틈에서는 기존 대상을 유지하고, gapHold를 넘으면 가장 가까운 메뉴로 바뀐다")
    func gapHoldsCurrent() {
        let left = slots[4], right = slots[5]
        let gapX = (left.maxX + right.minX) / 2
        #expect(ProximityTargeting.target(for: CGPoint(x: gapX, y: left.midY), items: slots, current: 4) == 4)
        #expect(ProximityTargeting.target(for: CGPoint(x: gapX, y: left.midY), items: slots, current: 5) == 5)
        // 양 끝 밖: 기존 대상이 멀면 가장 가까운 메뉴
        let beyondLeft = CGPoint(x: slots[0].minX - 20, y: slots[0].midY)
        #expect(ProximityTargeting.target(for: beyondLeft, items: slots, current: 6) == 0)
    }

    @Test("가장 가까운 메뉴도 반응 반경 밖이면 대상이 없다")
    func outsideRadius() {
        let config = ProximityConfiguration.standard
        let far = Toolbar.point(x: slots[2].midX, below: config.reactionRadius + 1)
        #expect(ProximityTargeting.target(for: far, items: slots, current: 2, config: config) == nil)
        #expect(ProximityTargeting.target(for: .zero, items: [], current: nil) == nil)
    }

    @Test("천천히 가로지르면 대상이 순서대로 한 번씩만 바뀐다 — 진동 없음")
    func slowTraverseIsMonotonic() {
        var current: Int?
        var sequence: [Int] = []
        let start = slots[0].minX - 10, end = slots[slots.count - 1].maxX + 10
        for x in stride(from: start, through: end, by: 0.5) {
            current = ProximityTargeting.target(for: Toolbar.point(x: x, below: 12), items: slots, current: current)
            if let current, sequence.last != current { sequence.append(current) }
        }
        #expect(sequence == Array(0..<slots.count))
        // 되돌아가도 같은 순서의 역순
        var back: [Int] = []
        for x in stride(from: end, through: start, by: -0.5) {
            current = ProximityTargeting.target(for: Toolbar.point(x: x, below: 12), items: slots, current: current)
            if let current, back.last != current { back.append(current) }
        }
        #expect(back == Array((0..<slots.count).reversed()))
    }

    @Test("경계의 1pt 떨림은 틈 안에서 대상을 바꾸지 않는다 — Flicker 없음")
    func boundaryJitterDoesNotFlicker() {
        let left = slots[6], right = slots[7]
        let centre = (left.maxX + right.minX) / 2
        var current: Int? = 6
        var changes = 0
        for step in 0..<40 {
            let x = centre + (step.isMultiple(of: 2) ? -0.9 : 0.9)
            let next = ProximityTargeting.target(for: CGPoint(x: x, y: left.midY), items: slots, current: current)
            if next != current { changes += 1 }
            current = next
        }
        #expect(changes == 0)
    }
}

@Suite("Proximity — 스냅샷과 갱신 중복 제거")
struct ProximitySnapshotTests {
    let slots = Toolbar.slots()

    @Test("커서가 없거나 반경 밖이면 Idle — 멀리서 움직여도 같은 스냅샷(뷰 갱신 0)")
    func idleOutside() {
        #expect(ProximityEngine.snapshot(point: nil, items: slots, current: nil).isIdle)
        let a = ProximityEngine.snapshot(point: Toolbar.point(x: 120, below: 100), items: slots, current: nil)
        let b = ProximityEngine.snapshot(point: Toolbar.point(x: 260, below: 140), items: slots, current: nil)
        #expect(a.isIdle && a == b && a == .idle(count: slots.count))
    }

    @Test("메뉴명은 하나만 펼친다 — 이웃은 neighborResponse 이하의 미세 반응만")
    func singleActiveTarget() {
        let config = ProximityConfiguration.standard
        let snapshot = ProximityEngine.snapshot(point: CGPoint(x: slots[4].midX, y: slots[4].midY),
                                                items: slots, current: nil, config: config)
        #expect(snapshot.active == 4)
        #expect(snapshot.activeExpansion == 1 && snapshot.activeGlow == 1)
        for (index, glow) in snapshot.glows.enumerated() where index != 4 {
            #expect(glow <= config.neighborResponse)
        }
        #expect(snapshot.glows[3] > 0 && snapshot.glows[3] > snapshot.glows[1])  // 가까운 이웃이 더 반응
    }

    @Test("접근 단계 — 80pt 미약, 40pt 반응만, 20pt 일부 펼침, 아이콘 위 완전")
    func approachStages() {
        let x = slots[5].midX
        let stages = [80, 40, 20, 0].map { below in
            ProximityEngine.snapshot(point: Toolbar.point(x: x, below: CGFloat(below)), items: slots, current: nil)
        }
        #expect(stages.dropFirst().allSatisfy { $0.active == 5 })
        // 80pt는 반응 반경(84pt)의 끝 — 강도가 0으로 반올림되면 Idle(뷰 갱신 없음)
        #expect(stages[0].activeGlow < 0.05 && stages[0].activeExpansion == 0)
        #expect(ProximityEngine.snapshot(point: Toolbar.point(x: x, below: 60), items: slots, current: nil).active == 5)
        #expect(stages[1].activeGlow > 0.3 && stages[1].activeExpansion == 0)
        #expect(stages[2].activeExpansion > 0.4 && stages[2].activeExpansion < 0.9)
        #expect(stages[3].activeExpansion == 1)
        let glows = stages.map(\.activeGlow)
        #expect(zip(glows, glows.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test("quantum 안의 미세 이동은 같은 강도 — 표면 광점 위치만 정수 pt로 따라간다")
    func dedupeWithinQuantum() {
        let base = Toolbar.point(x: slots[2].midX, below: 30)
        let a = ProximityEngine.snapshot(point: base, items: slots, current: nil)
        let b = ProximityEngine.snapshot(point: CGPoint(x: base.x, y: base.y + 0.05), items: slots, current: 2)
        #expect(a == b)
    }

    @Test("스냅샷에는 선택이 없다 — 접근·hover는 탭 선택을 바꾸지 못한다")
    func snapshotCarriesNoSelection() {
        let labels = Mirror(reflecting: ProximitySnapshot.idle(count: 1)).children.compactMap(\.label)
        #expect(Set(labels) == ["active", "activeGlow", "activeExpansion", "glows", "pointerX"])
    }
}

@Suite("Proximity — Edge-aware 확장 배치")
struct ProximityLayoutTests {
    let slots = Toolbar.slots(selected: nil)
    var bounds: ClosedRange<CGFloat> { Toolbar.bounds(slots) }

    @Test("아이콘은 제자리 — 펼쳐도 아이콘 중심은 칩 중심 그대로다")
    func iconAnchorIsStable() {
        for slot in slots {
            let placement = ProximityExpansionLayout.placement(slot: slot, labelWidth: 50, bounds: bounds)
            let icon = ProximityExpansionLayout.iconRect(in: slot)
            #expect(icon.midX == slot.midX)
            for p in [0.0, 0.3, 0.7, 1.0] {
                let capsule = placement.capsule(progress: p)
                #expect(capsule.minX <= icon.minX && capsule.maxX >= icon.maxX)  // 아이콘을 늘 품는다
            }
        }
    }

    @Test("왼쪽 끝은 오른쪽으로, 오른쪽 끝은 왼쪽으로 펼치고 툴바 밖으로 나가지 않는다")
    func edgeAwareDirection() {
        let first = ProximityExpansionLayout.placement(slot: slots[0], labelWidth: 75, bounds: bounds)
        let last = ProximityExpansionLayout.placement(slot: slots[slots.count - 1], labelWidth: 75, bounds: bounds)
        #expect(first.direction == .trailing && last.direction == .leading)
        for placement in [first, last] {
            #expect(placement.expanded.minX >= bounds.lowerBound && placement.expanded.maxX <= bounds.upperBound)
        }
        #expect(first.labelFrame.minX > ProximityExpansionLayout.iconRect(in: slots[0]).maxX)
        #expect(last.labelFrame.maxX < ProximityExpansionLayout.iconRect(in: slots[slots.count - 1]).minX)
    }

    @Test("선호 방향이 넘치면 반대쪽으로, 둘 다 넘치면 캡슐만 범위 안으로")
    func overflowFallback() {
        let narrow: ClosedRange<CGFloat> = 0...160
        let slot = CGRect(x: 40, y: 4, width: 34, height: 30)  // 왼쪽 절반 → 선호 trailing
        let placement = ProximityExpansionLayout.placement(slot: slot, labelWidth: 120, bounds: narrow)
        #expect(placement.direction == .leading || placement.expanded.maxX <= narrow.upperBound)
        #expect(placement.expanded.minX >= narrow.lowerBound && placement.expanded.maxX <= narrow.upperBound)
        let tiny = ProximityExpansionLayout.placement(slot: slot, labelWidth: 400, bounds: narrow)
        #expect(tiny.expanded.width == narrow.upperBound - narrow.lowerBound)
    }

    @Test("진행도 0은 칩 그대로, 1은 펼친 캡슐 — 양 끝이 연속으로 보간된다")
    func capsuleInterpolates() {
        let placement = ProximityExpansionLayout.placement(slot: slots[3], labelWidth: 50, bounds: bounds)
        #expect(placement.capsule(progress: 0) == slots[3])
        #expect(placement.capsule(progress: 1) == placement.expanded)
        let widths = stride(from: 0.0, through: 1.0, by: 0.1).map { placement.capsule(progress: $0).width }
        #expect(zip(widths, widths.dropFirst()).allSatisfy { $0 < $1 })
        #expect(placement.capsule(progress: -1) == slots[3] && placement.capsule(progress: 2) == placement.expanded)
    }

    @Test("펼친 캡슐이 덮는 이웃 아이콘만 흐려진다")
    func occlusion() {
        let placement = ProximityExpansionLayout.placement(slot: slots[2], labelWidth: 50, bounds: bounds)
        let capsule = placement.capsule(progress: 1)
        let covered = ProximityExpansionLayout.occlusion(of: slots[3], by: capsule)
        let far = ProximityExpansionLayout.occlusion(of: slots[8], by: capsule)
        #expect(placement.direction == .trailing)
        #expect(covered == 1 && far == 0)
        #expect(ProximityExpansionLayout.occlusion(of: slots[1], by: capsule) == 0)  // 반대쪽 이웃은 그대로
        // 일부만 걸쳐도 3pt 이상이면 완전히 비킨다 — 캡슐 끝에 아이콘이 반쯤 비치지 않게
        let icon = ProximityExpansionLayout.iconRect(in: slots[5])
        let partial = CGRect(x: icon.minX - 40, y: 0, width: 40 + 5, height: 30)   // 5pt 겹침
        let graze = CGRect(x: icon.minX - 40, y: 0, width: 40 + 1.5, height: 30)   // 1.5pt 겹침
        #expect(ProximityExpansionLayout.occlusion(ofIcon: icon, by: partial) == 1)
        #expect(ProximityExpansionLayout.occlusion(ofIcon: icon, by: graze) == 0.5)
    }

    @Test("선택 칩과 부딪히면 반대쪽으로 펼친다 — 이름이 선택 칩 글자 위에 겹치지 않게")
    func avoidsSelectedChip() {
        let slots = Toolbar.slots(selected: 5)
        let bounds = Toolbar.bounds(slots)
        // 칩 6은 오른쪽 절반이라 원래 왼쪽(선택 칩 쪽)으로 펼친다
        let plain = ProximityExpansionLayout.placement(slot: slots[6], labelWidth: 50, bounds: bounds)
        #expect(plain.direction == .leading)
        let avoided = ProximityExpansionLayout.placement(slot: slots[6], labelWidth: 50, bounds: bounds, avoiding: slots[5])
        #expect(avoided.direction == .trailing)
        let content = ProximityExpansionLayout.inlineContentRect(in: slots[5])
        #expect(ProximityExpansionLayout.occlusion(ofIcon: content, by: avoided.expanded) == 0)
        // 반대쪽이 범위를 넘으면 원래 방향을 유지한다(칩은 가림 계산으로 비킨다)
        let last = slots.count - 1
        let edge = ProximityExpansionLayout.placement(slot: slots[last], labelWidth: 50, bounds: bounds, avoiding: slots[last - 1])
        #expect(edge.direction == .leading)
        #expect(edge.expanded.maxX <= bounds.upperBound)
    }

    @Test("동작 줄이기 — 펼침은 0/1로만 바뀐다")
    func reducedMotionExpansionIsBinary() {
        #expect(ProximityPresentation.presentedExpansion(0.3, reduceMotion: true) == 0)
        #expect(ProximityPresentation.presentedExpansion(0.5, reduceMotion: true) == 1)
        #expect(ProximityPresentation.presentedExpansion(0.3, reduceMotion: false) == 0.3)
    }

    @Test("선택 칩은 실제 아이콘(왼쪽 여백 뒤) 기준으로 가림을 계산한다")
    func selectedChipOcclusion() {
        let slots = Toolbar.slots(selected: 3)
        let icon = ProximityExpansionLayout.inlineIconRect(in: slots[3])
        #expect(icon.minX == slots[3].minX + 12 && icon.width == 18)
        let placement = ProximityExpansionLayout.placement(slot: slots[2], labelWidth: 50, bounds: Toolbar.bounds(slots))
        #expect(ProximityExpansionLayout.occlusion(ofIcon: icon, by: placement.capsule(progress: 1)) == 1)
        #expect(ProximityExpansionLayout.occlusion(ofIcon: icon, by: placement.capsule(progress: 0)) == 0)
    }

    @Test("선택된 칩(이름 포함)은 제자리 칩이 곧 캡슐이다")
    func inlinePlacement() {
        let selected = Toolbar.slots(selected: 0)[0]
        let placement = ProximityExpansionLayout.inlinePlacement(slot: selected)
        #expect(placement.expanded == selected && placement.capsule(progress: 0.5) == selected)
        #expect(placement.labelFrame.minX == selected.minX + 12 + 18 + 5)
    }
}

@Suite("Proximity — 종료 유예·표시 정책·모션")
struct ProximityPolicyTests {
    @Test("영역을 벗어나도 유예 동안은 유지하고, 그 사이 움직이면 종료를 취소한다")
    func exitGrace() {
        var state = ProximityPointerState()
        state.move(to: CGPoint(x: 10, y: 10))
        state.exit(at: 1.00)
        #expect(state.settle(at: 1.05, grace: 0.08) == false)
        #expect(state.point == CGPoint(x: 10, y: 10))
        state.move(to: CGPoint(x: 12, y: 10))             // 다시 접근
        #expect(state.settle(at: 1.20, grace: 0.08) == false)
        state.exit(at: 2.00)
        state.exit(at: 2.05)                               // 중복 종료는 시작 시각을 늦추지 않는다
        #expect(state.settle(at: 2.08, grace: 0.08) == true)
        #expect(state.point == nil && state == ProximityPointerState())
    }

    @Test("reset은 즉시 Idle — 패널 접힘·창 이탈에서 Hover가 남지 않는다")
    func resetClearsState() {
        var state = ProximityPointerState()
        state.move(to: .zero)
        state.exit(at: 0)
        state.reset()
        #expect(state.point == nil)
        #expect(state.settle(at: 10, grace: 0.08) == false)
    }

    @Test("커서 반응이 포커스보다 우선하고, 커서가 없으면 포커스된 메뉴")
    func pointerOverridesFocus() {
        #expect(ProximityPresentation.activeTarget(pointerTarget: 3, focusTarget: 5) == 3)
        #expect(ProximityPresentation.activeTarget(pointerTarget: nil, focusTarget: 5) == 5)
        #expect(ProximityPresentation.activeTarget(pointerTarget: nil, focusTarget: nil) == nil)
    }

    @Test("선택 탭 메뉴명 — 다른 메뉴가 펼쳐질 때만 흐려지고 사라지지 않는다")
    func selectedLabelPolicy() {
        #expect(ProximityPresentation.selectedLabelOpacity(selectedIsActive: true, activeExpansion: 1) == 1)
        #expect(ProximityPresentation.selectedLabelOpacity(selectedIsActive: false, activeExpansion: 0) == 1)
        let dimmed = ProximityPresentation.selectedLabelOpacity(selectedIsActive: false, activeExpansion: 1)
        #expect(dimmed > 0.3 && dimmed < 0.6)
    }

    @Test("메뉴명 글자는 캡슐이 열린 뒤 따라온다")
    func labelFollowsCapsule() {
        #expect(ProximityPresentation.labelOpacity(progress: 0.1) == 0)
        #expect(ProximityPresentation.labelOpacity(progress: 1) == 1)
        #expect(ProximityPresentation.labelOpacity(progress: 0.6) < 0.6)
    }

    @Test("덮일 이웃 아이콘은 글자보다 먼저 흐려진다 — 글자와 아이콘이 겹쳐 보이지 않게")
    func neighborFadesBeforeLabel() {
        #expect(ProximityPresentation.neighborFade(expansion: 0) == 0)
        #expect(ProximityPresentation.neighborFade(expansion: 0.45) == 1)
        let samples = stride(from: 0.0, through: 1.0, by: 0.05).map { ProximityPresentation.neighborFade(expansion: $0) }
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 })
        for p in stride(from: 0.05, through: 0.95, by: 0.05) {
            #expect(ProximityPresentation.neighborFade(expansion: p) >= ProximityPresentation.labelOpacity(progress: p))
        }
    }

    @Test("모션 — 기본은 감쇠 0.8~0.9 spring, 확장 180~260ms·축소가 더 느림. Reduce Motion은 확대·마스크 없이 짧은 페이드")
    func motionParameters() {
        let standard = ProximityMotion.resolve(reduceMotion: false)
        #expect(standard.usesSpring && standard.revealsWithMask)
        #expect((0.8...0.9).contains(standard.dampingFraction))
        #expect((0.18...0.26).contains(standard.expandResponse))
        #expect(standard.collapseResponse > standard.expandResponse && standard.collapseResponse <= 0.32)
        #expect(standard.maxIconScale > 1 && standard.maxIconScale <= 1.05)
        let reduced = ProximityMotion.resolve(reduceMotion: true)
        #expect(!reduced.usesSpring && !reduced.revealsWithMask)
        #expect(reduced.maxIconScale == 1 && reduced.fadeDuration <= 0.12)
    }

    @Test("설정값은 지시서 범위 안 — 반응 70~90pt, Pre-hover 20~40pt, 완전 확장 0~20pt, 종료 유예 60~100ms")
    func configurationRanges() {
        let config = ProximityConfiguration.standard
        #expect((70...90).contains(config.reactionRadius))
        #expect((20...40).contains(config.revealDistance))
        #expect((0...20).contains(config.fullExpansionDistance))
        #expect((0.06...0.10).contains(config.exitGrace))
    }
}
