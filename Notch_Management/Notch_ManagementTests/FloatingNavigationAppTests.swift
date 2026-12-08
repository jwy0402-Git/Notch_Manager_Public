import AppKit
import Foundation
import Testing
@testable import Notch_Management

// Floating Navigation (Proximity) — 앱 쪽 계약. 사용자 설정(UserDefaults.standard)은 건드리지 않는다.

@Suite("Floating Navigation — 접근성·메뉴명·칩 치수")
struct FloatingNavigationAppTests {

    @Test("모든 탭은 비어 있지 않고 서로 다른 접근성 레이블(= 메뉴명)을 갖는다")
    func everyTabHasUniqueLabel() {
        let labels = NotchTab.allCases.map(\.label)
        #expect(labels.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        #expect(Set(labels).count == labels.count)
    }

    @Test("모든 탭 아이콘은 시스템 심볼로 존재한다 — 아이콘만 보이는 칩이 빈칸이 되지 않는다")
    func everyTabIconResolves() {
        for tab in NotchTab.allCases {
            #expect(NSImage(systemSymbolName: tab.rawValue, accessibilityDescription: tab.label) != nil, "\(tab)")
        }
    }

    @Test("메뉴명 폭 — 칩 글꼴로 재고, 줄바꿈 없이 한 줄로 펼친 캡슐이 툴바 폭을 넘지 않는다")
    func labelWidthsFitToolbar() {
        let metrics = ProximityChipMetrics.standard
        let maxToolbar = NotchGeometry.shellWidth - 24
        for tab in NotchTab.allCases {
            let width = NavLabelMetrics.width(of: tab.label)
            #expect(width > 0 && width < 120, "\(tab.label) \(width)")
            let expanded = metrics.iconWidth + metrics.labelSpacing + width + metrics.expandedPadding * 2
            #expect(expanded < maxToolbar / 3)
        }
        // 같은 글꼴로 잰 값은 캐시와 같다
        #expect(NavLabelMetrics.width(of: NotchTab.workspaceRestore.label) == NavLabelMetrics.width(of: "워크스페이스"))
    }

    @Test("칩 높이 고정 — 아이콘 프레임 높이가 가장 큰 탭 글리프를 담는다")
    func iconFrameHoldsTallestGlyph() {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        for tab in NotchTab.allCases {
            let image = NSImage(systemSymbolName: tab.rawValue, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            #expect((image?.size.height ?? 0) <= NavLabelMetrics.iconHeight, "\(tab) \(image?.size.height ?? 0)")
        }
    }

    @Test("동작 줄이기 강제 인자는 격리된 설정 도메인에서만 읽힌다 — 실행 인자가 없으면 시스템 값 그대로")
    func reduceMotionOverrideIsIsolated() {
        let suite = "floating-nav-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let system = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #expect(GlassAppearanceSettings(defaults: defaults).reduceMotion == system)
        defaults.set(true, forKey: "NotchForceReduceMotion")
        #expect(GlassAppearanceSettings(defaults: defaults).reduceMotion == true)
        #expect(ProximityMotion.resolve(reduceMotion: true) == .reduced)
    }
}
