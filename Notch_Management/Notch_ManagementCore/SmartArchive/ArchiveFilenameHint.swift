import Foundation

// MARK: - Smart Archive — 파일명 단서 (Travel Atlas `filename-patterns.ts`를 옮김)
//
// 휴대폰·카메라·메신저의 파일명 규칙. 단서일 뿐이다 — 촬영 시각은 EXIF가 없을 때만 낮은 신뢰도로 쓴다.
// 패턴은 구체적인 것부터 검사한다.

nonisolated struct ArchiveFilenameHint: Equatable, Sendable {
    enum Source: String, Sendable { case shared, screenshot }

    var source: Source?
    var app: String?
    /// 파일명에서 읽은 현지 시각(시간대 없음) "yyyy-MM-dd'T'HH:mm:ss".
    var captureLocal: String?
    /// IMG_1234 · DSC_0001 · PXL_… 같은 카메라 연번.
    var cameraLike: Bool
    var pattern: String?
    /// 연번 묶음용 — 숫자를 뺀 접두어와 끝 번호(IMG_1201 → "IMG_", 1201).
    var sequencePrefix: String?
    var sequenceNumber: Int?

    static func parse(_ name: String) -> ArchiveFilenameHint {
        let base = (name as NSString).deletingPathExtension
        var hint = classify(base)
        if let match = firstMatch(#"^(.*?)(\d{2,})$"#, in: base), let number = Int(match[2]), !match[1].isEmpty {
            hint.sequencePrefix = match[1]
            hint.sequenceNumber = number
        }
        return hint
    }

    private static func classify(_ base: String) -> ArchiveFilenameHint {
        if let m = firstMatch(#"^KakaoTalk_(?:Photo_|Video_|Image_)?(\d{4})-?(\d{2})-?(\d{2})[-_ ]?(\d{2})-?(\d{2})-?(\d{2})"#, in: base, caseInsensitive: true) {
            return make(.shared, "kakaotalk", iso(m, 1), pattern: "kakaotalk")
        }
        if matches(#"^KakaoTalk"#, base, caseInsensitive: true) { return make(.shared, "kakaotalk", nil, pattern: "kakaotalk") }
        if matches(#"^(LINE_|line_)"#, base) || matches(#"^\d{13}\.?$"#, base) { return make(.shared, "line", nil, pattern: "line") }
        if matches(#"^(FB_IMG_|received_|Messenger_|WhatsApp Image|IMG-\d{8}-WA\d{4}|Telegram|photo_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2})"#, base, caseInsensitive: true) {
            let app = matches(#"WA\d{4}|WhatsApp"#, base, caseInsensitive: true) ? "whatsapp"
                : matches(#"FB_IMG|Messenger"#, base, caseInsensitive: true) ? "facebook"
                : matches(#"Telegram|photo_\d{4}"#, base, caseInsensitive: true) ? "telegram" : "messenger"
            let m = firstMatch(#"(\d{4})-?(\d{2})-?(\d{2})(?:[-_ ](\d{2})-?(\d{2})-?(\d{2}))?"#, in: base)
            return make(.shared, app, m.flatMap { iso($0, 1) }, pattern: app)
        }
        if matches(#"^(Screenshot|Screen Shot|스크린샷|Simulator Screen|Capture\b)"#, base, caseInsensitive: true) {
            let m = firstMatch(#"(\d{4})-?(\d{2})-?(\d{2})[ _T-]+(?:at[ _-]+)?(\d{2})[.:_-]?(\d{2})[.:_-]?(\d{2})"#, in: base, caseInsensitive: true)
            return make(.screenshot, nil, m.flatMap { iso($0, 1) }, pattern: "screenshot")
        }
        if matches(#"^(IMG|DSC|DSCF|DSCN|P\d{7}|_DSC|PXL|MVI|DJI|GOPR|GX|VID|MOV|IMG_E|IMG_\d{4}|RPReplay)"#, base, caseInsensitive: true),
           !matches(#"\d{8}_\d{6}"#, base) {
            return ArchiveFilenameHint(source: nil, app: nil, captureLocal: nil, cameraLike: true, pattern: "camera-seq")
        }
        if let m = firstMatch(#"(?:^|[_-])(20\d{2})(\d{2})(\d{2})[_-](\d{2})(\d{2})(\d{2})"#, in: base) {
            return ArchiveFilenameHint(source: nil, app: nil, captureLocal: iso(m, 1),
                                       cameraLike: matches(#"^(IMG|PXL|VID)"#, base, caseInsensitive: true), pattern: "datetime-name")
        }
        if let m = firstMatch(#"^(20\d{2})-(\d{2})-(\d{2})[ _T](\d{2})[.:-](\d{2})[.:-](\d{2})"#, in: base) {
            return make(nil, nil, iso(m, 1), pattern: "datetime-name")
        }
        if matches(#"^(Photo|Image|Video)[ _-]?\d+$"#, base, caseInsensitive: true)
            || matches(#"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}"#, base, caseInsensitive: true)
            || matches(#"^[0-9A-F]{32}$"#, base, caseInsensitive: true) {
            return make(.shared, nil, nil, pattern: "exported-generic")
        }
        return ArchiveFilenameHint(source: nil, app: nil, captureLocal: nil, cameraLike: false, pattern: nil)
    }

    private static func make(_ source: Source?, _ app: String?, _ capture: String?, pattern: String) -> ArchiveFilenameHint {
        ArchiveFilenameHint(source: source, app: app, captureLocal: capture, cameraLike: false, pattern: pattern)
    }

    /// 그룹 1…6(연월일시분초)을 ISO 현지 시각으로. 시분초가 없으면 00. 달력에 없는 날짜는 nil.
    private static func iso(_ m: [String], _ first: Int) -> String? {
        func part(_ i: Int, _ fallback: String) -> String { m.indices.contains(i) && !m[i].isEmpty ? m[i] : fallback }
        let text = "\(part(first, "0000"))-\(part(first + 1, "00"))-\(part(first + 2, "00"))T\(part(first + 3, "00")):\(part(first + 4, "00")):\(part(first + 5, "00"))"
        return localDate(text) == nil ? nil : text
    }

    /// 현지 시각 문자열을 주어진 시간대(기본: 현재)의 Date로. 시간대 정보가 없으므로 신뢰도는 낮다.
    static func localDate(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.isLenient = false
        return formatter.date(from: text)
    }

    private static func matches(_ pattern: String, _ text: String, caseInsensitive: Bool = false) -> Bool {
        firstMatch(pattern, in: text, caseInsensitive: caseInsensitive) != nil
    }

    private static func firstMatch(_ pattern: String, in text: String, caseInsensitive: Bool = false) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
