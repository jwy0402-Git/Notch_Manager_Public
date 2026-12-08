import AppKit
import Foundation
import ImageIO

// MARK: - 캐시 키

/// 썸네일 캐시 키.
///
/// URL만으로는 부족하다. 같은 경로의 파일이 편집으로 교체되면(주석 저장, 덮어쓰기)
/// 내용이 달라지므로 **수정 시각**을 포함해야 낡은 썸네일을 보여주지 않는다.
/// 표시 크기도 포함해 카드/플로팅 썸네일 등 서로 다른 크기를 각각 캐시한다.
struct ScreenshotThumbnailKey: Hashable {
    let path: String
    /// 파일 수정 시각(초 정밀도). 편집 후 캐시를 자동 무효화한다.
    let modifiedAtEpoch: Int
    /// 요청된 최대 픽셀 변(정수화).
    let maxPixelSize: Int

    init(url: URL, modifiedAt: Date, maxPixelSize: Int) {
        self.path = url.standardizedFileURL.path
        self.modifiedAtEpoch = Int(modifiedAt.timeIntervalSince1970)
        self.maxPixelSize = maxPixelSize
    }
}

// MARK: - 디코더

/// 이미지 디코딩 경계. 실제 디코드 없이 캐시 동작만 검증할 수 있도록 분리한다.
protocol ScreenshotThumbnailDecoding {
    /// 원본을 전량 디코드하지 않고 `maxPixelSize` 이하의 썸네일만 만든다.
    func decodeThumbnail(url: URL, maxPixelSize: Int) -> NSImage?
    /// 디코드 없이 원본 픽셀 크기만 읽는다.
    func pixelSize(url: URL) -> NSSize?
}

/// ImageIO 기반 실제 디코더.
struct ImageIOThumbnailDecoder: ScreenshotThumbnailDecoding {

    func decodeThumbnail(url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // 핵심: kCGImageSourceThumbnailMaxPixelSize.
        // 이전 구현은 CGImageSourceCreateImageAtIndex로 **원본 전량**을 디코드한 뒤
        // CGContext로 축소했다. Retina 5K 스크린샷 수백 장이면 수 GB가 상주했다.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    func pixelSize(url: URL) -> NSSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return NSSize(width: width, height: height)
    }
}

// MARK: - 캐시

/// 썸네일 LRU 캐시.
///
/// 이전에는 `ScreenshotItem.thumbnail`이 computed property였고
/// `Image(nsImage: item.thumbnail)`가 SwiftUI body 평가마다 전체 다운스케일을 재실행했다.
/// 스크롤 시 프레임 드롭이 구조적으로 보장되던 원인이다. 여기서 결과를 재사용한다.
///
/// 스레드 안전: 스캔이 `Task.detached`에서 돌고 렌더는 메인에서 돌기 때문에
/// 두 컨텍스트가 동시에 접근한다. `NSLock`으로 보호한다.
final class ScreenshotThumbnailCache: @unchecked Sendable {

    static let shared = ScreenshotThumbnailCache()

    /// 캐시 상한(항목 수). 초과하면 가장 오래 쓰지 않은 항목부터 버린다.
    private let capacity: Int
    private let decoder: ScreenshotThumbnailDecoding
    private let lock = NSLock()

    private var storage: [ScreenshotThumbnailKey: NSImage] = [:]
    /// 최근 사용 순서. 마지막 원소가 가장 최근.
    private var recency: [ScreenshotThumbnailKey] = []

    private(set) var hitCount = 0
    private(set) var missCount = 0

    init(capacity: Int = 240, decoder: ScreenshotThumbnailDecoding = ImageIOThumbnailDecoder()) {
        self.capacity = max(1, capacity)
        self.decoder = decoder
    }

    /// 현재 캐시된 항목 수.
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return storage.count
    }

    /// 캐시에서 찾거나, 없으면 썸네일만 디코드해 채운다.
    func thumbnail(url: URL, modifiedAt: Date, maxPixelSize: Int) -> NSImage? {
        let key = ScreenshotThumbnailKey(url: url, modifiedAt: modifiedAt, maxPixelSize: maxPixelSize)

        lock.lock()
        if let cached = storage[key] {
            touch(key)
            hitCount += 1
            lock.unlock()
            return cached
        }
        missCount += 1
        lock.unlock()

        // 디코드는 락 밖에서 — 느린 I/O가 렌더 스레드를 막지 않는다.
        guard let image = decoder.decodeThumbnail(url: url, maxPixelSize: maxPixelSize) else {
            return nil
        }

        lock.lock()
        storage[key] = image
        touch(key)
        evictIfNeeded()
        lock.unlock()
        return image
    }

    /// 특정 파일의 모든 크기 썸네일을 무효화한다. 편집 저장 후 호출한다.
    func invalidate(url: URL) {
        let path = url.standardizedFileURL.path
        lock.lock(); defer { lock.unlock() }
        let stale = storage.keys.filter { $0.path == path }
        for key in stale {
            storage.removeValue(forKey: key)
            recency.removeAll { $0 == key }
        }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
        recency.removeAll()
        hitCount = 0
        missCount = 0
    }

    // MARK: 내부 (락 보유 상태에서 호출)

    private func touch(_ key: ScreenshotThumbnailKey) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func evictIfNeeded() {
        while storage.count > capacity, let oldest = recency.first {
            recency.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }
}

// MARK: - 전체 이미지 지연 로딩

/// 원본 해상도 이미지를 **필요할 때만** 읽는다.
///
/// 클립보드 복사·드래그·주석 편집은 원본이 필요하지만, 보드 목록 표시는 필요 없다.
/// 이전에는 스캔 시점에 모든 파일을 원본 해상도로 디코드해 `@Published` 배열에 담았다.
enum ScreenshotFullImageLoader {

    /// 파일에서 원본 이미지를 읽는다. 캐시하지 않는다 — 큰 객체를 붙잡아 두지 않기 위함.
    static func load(url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - 표시 크기 정책

/// 썸네일 요청 크기 정책. 화면 배율을 반영한 최대 픽셀 변을 계산한다.
enum ScreenshotThumbnailSizing {

    /// 보드 카드 썸네일의 표시 크기(pt).
    static let cardDisplaySize = NSSize(width: 320, height: 200)

    /// 표시 크기와 배율에서 `kCGImageSourceThumbnailMaxPixelSize` 값을 만든다.
    ///
    /// 긴 변만 지정하면 ImageIO가 종횡비를 유지한다.
    static func maxPixelSize(displaySize: NSSize, scale: CGFloat) -> Int {
        let longestEdge = max(displaySize.width, displaySize.height)
        return Int((longestEdge * max(1, scale)).rounded())
    }

    /// 보드 카드용 기본값 (Retina 2x 가정).
    static func cardMaxPixelSize(scale: CGFloat = 2.0) -> Int {
        maxPixelSize(displaySize: cardDisplaySize, scale: scale)
    }
}
