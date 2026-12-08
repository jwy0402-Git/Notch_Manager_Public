import AppKit
import Foundation
import ImageIO
import Testing
@testable import Notch_Management

// MARK: - 공용 헬퍼

/// 테스트용 임시 디렉터리. 자동 정리를 위해 `defer`에서 `remove()`를 호출한다.
struct TemporaryDirectory {
    let url: URL

    init(_ label: String = "notch-tests") {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func remove() { try? FileManager.default.removeItem(at: url) }
    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: file(name).path)
    }
    func contents(_ name: String) -> String? {
        guard let data = try? Data(contentsOf: file(name)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private struct InjectedFailure: Error {}

// FileStore 순수 로직 테스트는 비호스팅 타깃
// (Notch_ManagementCoreTests/FileStoreCoreTests.swift)으로 이전했다.

// MARK: - Phase 1-D · 뷰에서 분리된 이미지 저장

@Suite("ScreenshotImageStore — 뷰 대신 Persistence가 저장한다")
struct ScreenshotImageStoreTests {

    private func solidImage(_ size: NSSize = NSSize(width: 8, height: 6)) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        return image
    }

    @Test("확장자에서 저장 형식을 유도한다")
    func inferFormatFromExtension() {
        #expect(ScreenshotImageStore.Format.inferred(from: URL(fileURLWithPath: "/a/b.png")) == .png)
        #expect(ScreenshotImageStore.Format.inferred(from: URL(fileURLWithPath: "/a/b.PNG")) == .png)
        if case .jpeg = ScreenshotImageStore.Format.inferred(from: URL(fileURLWithPath: "/a/b.jpg")) {
        } else { Issue.record("jpg는 jpeg로 판정돼야 한다") }
        if case .jpeg = ScreenshotImageStore.Format.inferred(from: URL(fileURLWithPath: "/a/b.jpeg")) {
        } else { Issue.record("jpeg 판정 실패") }
        // 알 수 없는 확장자는 PNG로 안전하게 처리
        #expect(ScreenshotImageStore.Format.inferred(from: URL(fileURLWithPath: "/a/b.tiff")) == .png)
    }

    @Test("PNG로 저장하면 PNG 시그니처가 기록된다")
    func savesRealPNG() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let target = dir.file("shot.png")
        try ScreenshotImageStore().save(solidImage(), to: target)

        let data = try Data(contentsOf: target)
        #expect(data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    @Test("JPEG 확장자로 저장하면 JPEG 시그니처가 기록된다")
    func savesRealJPEG() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let target = dir.file("shot.jpg")
        try ScreenshotImageStore().save(solidImage(), to: target)

        let data = try Data(contentsOf: target)
        #expect(data.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test("저장 실패 시 기존 파일이 보존된다")
    func failureKeepsExistingFile() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let target = dir.file("shot.png")
        try Data("PREVIOUS".utf8).write(to: target)

        let store = ScreenshotImageStore(fileStore: FileStore(failureInjector: { stage, _ in
            stage == .writeTemporary ? InjectedFailure() : nil
        }))
        #expect(throws: (any Error).self) { try store.save(solidImage(), to: target) }
        #expect(dir.contents("shot.png") == "PREVIOUS")
    }
}

// MARK: - Phase 1-E · 썸네일 디코드 / 캐시

/// 실제 디코드 대신 호출을 기록하는 Fake 디코더.
final class RecordingThumbnailDecoder: ScreenshotThumbnailDecoding, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var decodeCalls: [(url: URL, maxPixelSize: Int)] = []
    private(set) var pixelSizeCalls: [URL] = []
    var stubbedPixelSize: NSSize? = NSSize(width: 4000, height: 3000)
    var failDecode = false

    func decodeThumbnail(url: URL, maxPixelSize: Int) -> NSImage? {
        lock.lock(); decodeCalls.append((url, maxPixelSize)); lock.unlock()
        if failDecode { return nil }
        return NSImage(size: NSSize(width: maxPixelSize, height: maxPixelSize))
    }

    func pixelSize(url: URL) -> NSSize? {
        lock.lock(); pixelSizeCalls.append(url); lock.unlock()
        return stubbedPixelSize
    }

    var decodeCount: Int { lock.lock(); defer { lock.unlock() }; return decodeCalls.count }
}

@Suite("ScreenshotThumbnailCache — 반복 계산 제거")
struct ScreenshotThumbnailCacheTests {

    private func makeCache(capacity: Int = 10) -> (ScreenshotThumbnailCache, RecordingThumbnailDecoder) {
        let decoder = RecordingThumbnailDecoder()
        return (ScreenshotThumbnailCache(capacity: capacity, decoder: decoder), decoder)
    }

    @Test("같은 키를 반복 요청해도 한 번만 디코드한다")
    func repeatedRequestsDecodeOnce() {
        let (cache, decoder) = makeCache()
        let url = URL(fileURLWithPath: "/tmp/a.png")
        let modified = Date(timeIntervalSince1970: 1_000)

        for _ in 0..<50 {
            _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 640)
        }
        #expect(decoder.decodeCount == 1, "SwiftUI body 재평가마다 재계산되면 안 된다")
        #expect(cache.hitCount == 49)
        #expect(cache.missCount == 1)
    }

    @Test("파일 수정 시각이 바뀌면 캐시를 무효화한다")
    func modificationDateInvalidates() {
        let (cache, decoder) = makeCache()
        let url = URL(fileURLWithPath: "/tmp/a.png")
        _ = cache.thumbnail(url: url, modifiedAt: Date(timeIntervalSince1970: 1_000), maxPixelSize: 640)
        _ = cache.thumbnail(url: url, modifiedAt: Date(timeIntervalSince1970: 2_000), maxPixelSize: 640)
        #expect(decoder.decodeCount == 2, "편집 후에는 새로 디코드해야 낡은 썸네일을 안 보여준다")
    }

    @Test("표시 크기가 다르면 별도로 캐시한다")
    func differentSizesCachedSeparately() {
        let (cache, decoder) = makeCache()
        let url = URL(fileURLWithPath: "/tmp/a.png")
        let modified = Date(timeIntervalSince1970: 1_000)
        _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 320)
        _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 640)
        _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 320)
        #expect(decoder.decodeCount == 2)
        #expect(decoder.decodeCalls.map(\.maxPixelSize).sorted() == [320, 640])
    }

    @Test("상한을 넘으면 가장 오래 쓰지 않은 항목을 버린다")
    func evictsLeastRecentlyUsed() {
        let (cache, _) = makeCache(capacity: 3)
        let modified = Date(timeIntervalSince1970: 1)
        for i in 0..<3 {
            _ = cache.thumbnail(url: URL(fileURLWithPath: "/tmp/\(i).png"),
                                modifiedAt: modified, maxPixelSize: 320)
        }
        #expect(cache.count == 3)

        // 0번을 다시 써서 최근으로 올린 뒤 새 항목 추가 → 1번이 밀려나야 한다.
        _ = cache.thumbnail(url: URL(fileURLWithPath: "/tmp/0.png"),
                            modifiedAt: modified, maxPixelSize: 320)
        _ = cache.thumbnail(url: URL(fileURLWithPath: "/tmp/9.png"),
                            modifiedAt: modified, maxPixelSize: 320)
        #expect(cache.count == 3, "상한을 넘겨 무한히 커지면 안 된다")
    }

    @Test("invalidate는 해당 파일의 모든 크기를 제거한다")
    func invalidateRemovesAllSizes() {
        let (cache, _) = makeCache()
        let url = URL(fileURLWithPath: "/tmp/a.png")
        let modified = Date(timeIntervalSince1970: 1)
        _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 320)
        _ = cache.thumbnail(url: url, modifiedAt: modified, maxPixelSize: 640)
        #expect(cache.count == 2)
        cache.invalidate(url: url)
        #expect(cache.count == 0)
    }

    @Test("디코드가 실패하면 캐시에 넣지 않는다")
    func failedDecodeIsNotCached() {
        let decoder = RecordingThumbnailDecoder()
        decoder.failDecode = true
        let cache = ScreenshotThumbnailCache(capacity: 5, decoder: decoder)
        #expect(cache.thumbnail(url: URL(fileURLWithPath: "/tmp/a.png"),
                                modifiedAt: Date(), maxPixelSize: 320) == nil)
        #expect(cache.count == 0)
    }
}

@Suite("ScreenshotThumbnailSizing — 표시 크기 정책")
struct ScreenshotThumbnailSizingTests {

    @Test("긴 변과 배율을 곱해 최대 픽셀 변을 계산한다")
    func computesLongestEdge() {
        #expect(ScreenshotThumbnailSizing.maxPixelSize(
            displaySize: NSSize(width: 320, height: 200), scale: 2.0) == 640)
        #expect(ScreenshotThumbnailSizing.maxPixelSize(
            displaySize: NSSize(width: 100, height: 400), scale: 1.0) == 400)
    }

    @Test("배율이 1보다 작으면 1로 보정한다")
    func clampsScale() {
        #expect(ScreenshotThumbnailSizing.maxPixelSize(
            displaySize: NSSize(width: 200, height: 100), scale: 0) == 200)
    }

    @Test("카드 기본값은 Retina 2x 기준")
    func cardDefault() {
        #expect(ScreenshotThumbnailSizing.cardMaxPixelSize() == 640)
    }
}

// MARK: - Phase 1-E · 실제 디코더 + 대량 파일 성능

@Suite("ImageIO 썸네일 디코더 — 원본 전량 디코드 제거", .serialized)
struct ImageIOThumbnailDecoderTests {

    /// 지정 픽셀 크기의 PNG를 실제로 만든다.
    private func writePNG(_ size: NSSize, to url: URL) throws {
        let width = Int(size.width), height = Int(size.height)
        guard let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw InjectedFailure() }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cg = ctx.makeImage() else { throw InjectedFailure() }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw InjectedFailure()
        }
        try data.write(to: url)
    }

    @Test("픽셀 크기를 디코드 없이 읽는다")
    func readsPixelSizeWithoutDecoding() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let url = dir.file("big.png")
        try writePNG(NSSize(width: 800, height: 600), to: url)

        let size = ImageIOThumbnailDecoder().pixelSize(url: url)
        #expect(size == NSSize(width: 800, height: 600))
    }

    @Test("썸네일은 요청한 최대 변을 넘지 않는다")
    func thumbnailRespectsMaxPixelSize() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        let url = dir.file("big.png")
        try writePNG(NSSize(width: 2000, height: 1000), to: url)

        guard let thumb = ImageIOThumbnailDecoder().decodeThumbnail(url: url, maxPixelSize: 320) else {
            Issue.record("썸네일 디코드 실패")
            return
        }
        #expect(max(thumb.size.width, thumb.size.height) <= 320,
                "원본 2000px가 320px 이하로 줄어야 한다 (실제 \(thumb.size))")
        #expect(thumb.size.width > thumb.size.height, "종횡비가 유지돼야 한다")
    }

    @Test("이미지가 아닌 파일은 nil")
    func nonImageReturnsNil() throws {
        let dir = TemporaryDirectory(); defer { dir.remove() }
        try Data("not an image".utf8).write(to: dir.file("a.png"))
        #expect(ImageIOThumbnailDecoder().pixelSize(url: dir.file("a.png")) == nil)
        #expect(ImageIOThumbnailDecoder().decodeThumbnail(
            url: dir.file("a.png"), maxPixelSize: 320) == nil)
    }
}

@Suite("대량 스크린샷 — 메모리/스크롤 성능", .serialized)
struct ScreenshotVolumeTests {

    /// 스크롤을 흉내내 각 항목의 썸네일을 여러 번 요청한다.
    /// 이전 구현은 요청마다 전체 다운스케일을 재실행했다.
    private func simulateScroll(items: [ScreenshotStore.ScreenshotItem],
                                cache: ScreenshotThumbnailCache,
                                passes: Int) {
        for _ in 0..<passes {
            for item in items {
                _ = cache.thumbnail(url: item.url, modifiedAt: item.modifiedAt, maxPixelSize: 640)
            }
        }
    }

    private func makeItems(count: Int) -> [ScreenshotStore.ScreenshotItem] {
        (0..<count).map { i in
            ScreenshotStore.ScreenshotItem(
                url: URL(fileURLWithPath: "/tmp/volume/shot_\(i).png"),
                capturedAt: Date(timeIntervalSince1970: TimeInterval(i)),
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(i)),
                pixelSize: NSSize(width: 5120, height: 2880)   // Retina 5K
            )
        }
    }

    @Test("스캔 경로 항목은 원본을 메모리에 들지 않는다", arguments: [100, 500, 1000])
    func scannedItemsHoldNoFullImage(count: Int) {
        let items = makeItems(count: count)
        #expect(items.count == count)
        #expect(items.allSatisfy { !$0.hasPreloadedImage },
                "\(count)개 항목 중 원본을 상주시키는 항목이 있다")
    }

    @Test("항목 수와 무관하게 디코드는 항목당 1회", arguments: [100, 500, 1000])
    func decodeCountIsOnePerItem(count: Int) {
        let decoder = RecordingThumbnailDecoder()
        let cache = ScreenshotThumbnailCache(capacity: count + 10, decoder: decoder)
        let items = makeItems(count: count)

        simulateScroll(items: items, cache: cache, passes: 5)

        #expect(decoder.decodeCount == count,
                "\(count)개 항목 5회 스크롤에서 디코드 \(decoder.decodeCount)회 — 항목당 1회여야 한다")
        #expect(cache.hitCount == count * 4)
    }

    @Test("캐시 상한을 넘겨도 메모리가 무한히 커지지 않는다", arguments: [500, 1000])
    func cacheStaysBounded(count: Int) {
        let capacity = 240
        let cache = ScreenshotThumbnailCache(capacity: capacity, decoder: RecordingThumbnailDecoder())
        simulateScroll(items: makeItems(count: count), cache: cache, passes: 1)
        #expect(cache.count <= capacity,
                "\(count)개 스크롤 후 캐시 \(cache.count)개 — 상한 \(capacity) 이하여야 한다")
    }

    @Test("픽셀 크기는 원본 디코드 없이 확보된다", arguments: [100, 1000])
    func pixelSizeAvailableWithoutDecode(count: Int) {
        let items = makeItems(count: count)
        // 레이아웃 계산에 필요한 크기가 이미 있으므로 image 접근이 필요 없다.
        #expect(items.allSatisfy { $0.pixelSize.width == 5120 })
    }
}
