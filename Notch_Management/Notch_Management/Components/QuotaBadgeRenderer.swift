import AppKit

extension CodingProvider {
    var badgeLetter: String {
        switch self {
        case .claude: return "C"
        case .codex:  return "X"
        }
    }

    /// 브랜드 색 — macOS 배터리 아이콘(회색 윤곽)과 서로 다른 툴끼리 한눈에 구분되도록
    /// 채도 높은 고유색을 사용한다.
    var brandColor: NSColor {
        switch self {
        case .claude: return NSColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1) // #D97757 테라코타
        case .codex:  return NSColor(red: 0.063, green: 0.639, blue: 0.498, alpha: 1) // #10A37F 틸
        }
    }
}

// MARK: - QuotaIconInput

struct QuotaIconInput {
    var fiveHourRemaining: Double?
    var sevenDayRemaining: Double?
    /// 데이터가 오래됐거나(폴링 주기 대비) 파일 자체가 없을 때 true.
    var stale: Bool

    var hasData: Bool { fiveHourRemaining != nil || sevenDayRemaining != nil }
}

// MARK: - QuotaBadgeRenderer (Menubar NSImage — 18×18pt CGContext)

/// 메뉴바 배터리형 쿼터 아이콘. macOS 배터리(가로형, 회색 윤곽 + 단색 충전바)와
/// 명확히 구분되도록 세로형 2단 게이지(위=5시간, 아래=1주)로 그리고,
/// 좌상단에 브랜드색 원형 글자 배지(C/X)를 얹는다.
struct QuotaBadgeRenderer {
    static let size: CGFloat = 18

    private static let criticalColor = NSColor(red: 1.000, green: 0.231, blue: 0.188, alpha: 1) // #FF3B30
    private static let warningColor  = NSColor(red: 1.000, green: 0.584, blue: 0.000, alpha: 1) // #FF9500

    static func makeIcon(provider: CodingProvider? = nil, input: QuotaIconInput) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return img }
        draw(ctx, provider: provider, input: input)
        return img
    }

    private static func draw(_ ctx: CGContext, provider: CodingProvider?, input: QuotaIconInput) {
        let alpha: CGFloat = input.hasData ? (input.stale ? 0.45 : 1.0) : 0.32

        let pillRect = CGRect(x: 2.2, y: 2.0, width: 9.8, height: 14.6)
        let brandColor = provider?.brandColor ?? .labelColor
        let outline = brandColor.withAlphaComponent(alpha)
        let outlinePath = CGPath(roundedRect: pillRect, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil)
        ctx.setStrokeColor(outline.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(outlinePath)
        ctx.strokePath()

        let gap: CGFloat = 1.0
        let cellH = (pillRect.height - gap) / 2
        let topCell    = CGRect(x: pillRect.minX, y: pillRect.minY + cellH + gap, width: pillRect.width, height: cellH)
        let bottomCell = CGRect(x: pillRect.minX, y: pillRect.minY, width: pillRect.width, height: cellH)

        drawCell(ctx, rect: topCell, remainingPercent: input.fiveHourRemaining, alpha: alpha)
        drawCell(ctx, rect: bottomCell, remainingPercent: input.sevenDayRemaining, alpha: alpha)

        // 우하단 코너 배지 — Dropbox/iCloud류 파일 동기화 배지와 같은 위치 관례.
        drawBadge(ctx, letter: provider?.badgeLetter ?? "Q", color: brandColor, alpha: alpha)
    }

    private static func drawCell(_ ctx: CGContext, rect: CGRect, remainingPercent: Double?, alpha: CGFloat) {
        guard let remaining = remainingPercent else { return }
        let clamped = max(0, min(100, remaining))
        let inner = rect.insetBy(dx: 1.0, dy: 1.0)
        guard inner.width > 0, inner.height > 0 else { return }
        let fillH = inner.height * CGFloat(clamped / 100.0)
        let fillRect = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: fillH)
        let color = severityColor(remaining: clamped).withAlphaComponent(alpha)
        ctx.setFillColor(color.cgColor)
        ctx.fill(fillRect)
    }

    private static func severityColor(remaining: Double) -> NSColor {
        switch CodingQuotaTone(remainingPercent: remaining) {
        case .healthy: return .systemGreen
        case .watch: return .systemYellow
        case .warning: return warningColor
        case .critical: return criticalColor
        }
    }

    private static func drawBadge(_ ctx: CGContext, letter: String, color: NSColor, alpha: CGFloat) {
        let radius: CGFloat = 3.6
        let center = CGPoint(x: 13.6, y: 4.4)
        ctx.setFillColor(color.withAlphaComponent(alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 6, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ]
        let str = NSAttributedString(string: letter, attributes: attrs)
        let strSize = str.size()
        str.draw(at: CGPoint(x: center.x - strSize.width / 2, y: center.y - strSize.height / 2))
    }
}
