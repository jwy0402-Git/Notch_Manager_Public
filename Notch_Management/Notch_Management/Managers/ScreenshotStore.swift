import AppKit
import Combine
import ImageIO   // CGImageSource — 스레드 안전 이미지 로딩

// MARK: - ScreenshotStore

@MainActor
final class ScreenshotStore: ObservableObject {

    // MARK: - Models

    struct ScreenshotItem: Identifiable {
        let id         : UUID
        let url        : URL
        let capturedAt : Date
        /// 파일 수정 시각 — 썸네일 캐시 무효화 키. 편집 후 낡은 썸네일을 막는다.
        let modifiedAt : Date
        /// 디코드 없이 읽은 원본 픽셀 크기. 레이아웃 계산에 원본 디코드가 필요 없게 한다.
        let pixelSize  : NSSize

        /// 캡처 직후처럼 이미 메모리에 원본이 있는 경우에만 채워진다.
        /// 스캔 경로에서는 `nil`이며, 원본이 필요할 때 파일에서 지연 로딩한다.
        private let preloadedImage: NSImage?

        /// 캡처 직후 경로 — 원본이 이미 메모리에 있다.
        nonisolated init(url: URL, image: NSImage, capturedAt: Date) {
            self.id = Self.stableID(for: url)
            self.url = url
            self.capturedAt = capturedAt
            self.modifiedAt = Self.modificationDate(of: url) ?? capturedAt
            self.pixelSize = image.size
            self.preloadedImage = image
        }

        /// 스캔 경로 — 메타데이터만 읽고 픽셀은 읽지 않는다.
        ///
        /// 이전에는 스캔 시점에 날짜 폴더의 **모든** PNG를 원본 해상도로 디코드해
        /// `@Published` 배열에 상주시켰다. 상한도 페이지네이션도 없었다.
        nonisolated init(url: URL, capturedAt: Date, modifiedAt: Date, pixelSize: NSSize) {
            self.id = Self.stableID(for: url)
            self.url = url
            self.capturedAt = capturedAt
            self.modifiedAt = modifiedAt
            self.pixelSize = pixelSize
            self.preloadedImage = nil
        }

        /// 원본 해상도 이미지. 클립보드 복사·드래그·편집처럼 실제로 원본이 필요할 때만 읽는다.
        /// 캐시하지 않으므로 큰 객체를 붙잡아 두지 않는다.
        var image: NSImage {
            if let preloadedImage { return preloadedImage }
            return ScreenshotFullImageLoader.load(url: url)
                ?? NSImage(size: pixelSize == .zero ? NSSize(width: 1, height: 1) : pixelSize)
        }

        /// 원본이 이미 메모리에 있는지. 지연 로딩 동작 검증용.
        var hasPreloadedImage: Bool { preloadedImage != nil }

        // ── 썸네일 ────────────────────────────────────────────────────────
        // 이전 구현은 computed property로 매 접근마다 CGContext 전체 다운스케일을
        // 재실행했고, `Image(nsImage: item.thumbnail)`가 SwiftUI body 평가마다 이를 호출했다.
        // 이제 ImageIO 썸네일 디코드 결과를 URL+수정시각+표시크기 기준으로 캐시한다.
        var thumbnail: NSImage {
            thumbnail(maxPixelSize: ScreenshotThumbnailSizing.cardMaxPixelSize())
        }

        func thumbnail(maxPixelSize: Int) -> NSImage {
            if let cached = ScreenshotThumbnailCache.shared.thumbnail(
                url: url, modifiedAt: modifiedAt, maxPixelSize: maxPixelSize
            ) {
                return cached
            }
            // 파일을 읽을 수 없으면(삭제·권한) 원본 경로로 폴백한다.
            return image
        }

        nonisolated static func modificationDate(of url: URL) -> Date? {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }

        private nonisolated static func stableID(for url: URL) -> UUID {
            var bytes = stableIDBytes(for: url.standardizedFileURL.path)
            bytes[6] = (bytes[6] & 0x0f) | 0x50
            bytes[8] = (bytes[8] & 0x3f) | 0x80
            return UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            ))
        }

        private nonisolated static func stableIDBytes(for text: String) -> [UInt8] {
            let source = Array(text.utf8)
            let a = fnv1a64(source, seed: 0xcbf29ce484222325)
            let b = fnv1a64(source, seed: 0x84222325cbf29ce4)
            return a.bigEndianBytes + b.bigEndianBytes
        }

        private nonisolated static func fnv1a64(_ bytes: [UInt8], seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in bytes {
                hash ^= UInt64(byte)
                hash &*= 0x100000001b3
            }
            return hash
        }
    }

    struct DateGroup: Identifiable {
        var id        : String { dateString }
        let dateString: String
        let folderURL : URL
        var items     : [ScreenshotItem]
    }

    // MARK: - Published state

    @Published var saveFolderURL: URL
    @Published var groups: [DateGroup] = []
    @Published var lastError: String? = nil

    private static let bookmarkKey = "screenshotSaveBookmark_v2"
    private let fm = FileManager.default

    /// 모든 이미지 파일 쓰기는 이 경계를 통과한다 — 원자적 저장 보장.
    private let imageStore = ScreenshotImageStore()

    /// 스캔 시 헤더만 파싱해 픽셀 크기를 얻는 디코더. 원본 디코드를 하지 않는다.
    fileprivate static let metadataDecoder: ScreenshotThumbnailDecoding = ImageIOThumbnailDecoder()

    // 진행 중인 scan Task — 연속 호출 시 이전 작업 취소
    private var scanTask: Task<Void, Never>?

    // MARK: - Init

    init() {
        // Phase C1: SecureFolderStorage로 통합
        saveFolderURL = SecureFolderStorage.resolveOrFallback(
            key: Self.bookmarkKey,
            fallback: SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/Screenshots")
        )

        ensureFolder()
        scan()
    }

    // MARK: - 폴더 선택

    func chooseSaveFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title                = "스크린샷 저장 폴더 선택"
        panel.canChooseFiles       = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if let bm = try? url.bookmarkData(options: .withSecurityScope,
                                          includingResourceValuesForKeys: nil,
                                          relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: Self.bookmarkKey)
        }

        saveFolderURL = url
        ensureFolder()
        scan()
    }

    // MARK: - 이미지 추가

    @discardableResult
    func addImage(_ image: NSImage) -> ScreenshotItem? {
        ensureFolder()
        let today   = dateString(from: Date())
        let dateDir = saveFolderURL.appendingPathComponent(today, isDirectory: true)
        do {
            try fm.createDirectory(at: dateDir, withIntermediateDirectories: true)
        } catch {
            lastError = "스크린샷 날짜 폴더를 만들지 못했습니다."
            return nil
        }

        let capturedAt = Date()
        let ts  = Int(capturedAt.timeIntervalSince1970 * 1000)
        let url = dateDir.appendingPathComponent("screenshot_\(ts).png")
        guard let data = pngData(from: image) else {
            lastError = "스크린샷 이미지를 PNG로 변환하지 못했습니다."
            return nil
        }
        do {
            // 원자적 저장 — 도중에 종료돼도 부분 기록 PNG가 남지 않는다.
            try imageStore.save(data: data, to: url)
        } catch {
            lastError = "스크린샷 파일을 저장하지 못했습니다."
            return nil
        }
        let item = ScreenshotItem(url: url, image: image, capturedAt: capturedAt)
        insertItem(item, dateString: today, folderURL: dateDir)
        scan()
        return item
    }

    func makeTransientItem(_ image: NSImage) -> ScreenshotItem? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotchManagerDrag", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let url = directory.appendingPathComponent("notch_capture_\(stamp).png")
            guard let data = pngData(from: image) else { return nil }
            try data.write(to: url, options: .atomic)
            return ScreenshotItem(url: url, image: image, capturedAt: Date())
        } catch {
            lastError = "Drag/Clipboard용 임시 이미지를 만들지 못했습니다."
            return nil
        }
    }

    // MARK: - 삭제

    func deleteItem(_ item: ScreenshotItem) {
        do {
            try fm.removeItem(at: item.url)
        } catch {
            lastError = "스크린샷을 삭제하지 못했습니다."
            return
        }
        let parent = item.url.deletingLastPathComponent()
        if let contents = try? fm.contentsOfDirectory(atPath: parent.path), contents.isEmpty {
            try? fm.removeItem(at: parent)
        }
        scan()
    }

    func deleteDateGroup(_ group: DateGroup) {
        do {
            try fm.removeItem(at: group.folderURL)
        } catch {
            lastError = "날짜별 스크린샷 폴더를 삭제하지 못했습니다."
        }
        scan()
    }

    func deleteAll() {
        var failureCount = 0
        for group in groups {
            do {
                try fm.removeItem(at: group.folderURL)
            } catch {
                failureCount += 1
            }
        }
        if failureCount > 0 {
            lastError = "\(failureCount)개 스크린샷 폴더를 삭제하지 못했습니다."
        }
        scan()
    }

    // MARK: - 클립보드 복사

    func copyToClipboard(_ item: ScreenshotItem) {
        guard ScreenshotPasteboard.write(url: item.url, image: item.image) else {
            lastError = "스크린샷을 클립보드에 기록하지 못했습니다."
            return
        }
    }

    func copyImageToClipboard(_ image: NSImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([image])
    }

    // MARK: - 덮어씌우기 저장

    func overwrite(item: ScreenshotItem, with newImage: NSImage) {
#if DEBUG
        NSLog("[ScreenshotEdit] save invoked store-overwrite")
        NSLog("[ScreenshotEdit] output image size %@", NSStringFromSize(newImage.size))
#endif
        if let data = pngData(from: newImage) {
            do {
                // 원자적 교체 — 편집 저장이 중단돼도 원본이 손상되지 않는다.
                try imageStore.save(data: data, to: item.url)
                // 같은 경로의 낡은 썸네일을 즉시 버린다.
                ScreenshotThumbnailCache.shared.invalidate(url: item.url)
            } catch {
                lastError = "수정한 스크린샷을 저장하지 못했습니다."
            }
#if DEBUG
            NSLog("[ScreenshotEdit] saved URL %@", item.url.path)
#endif
        } else {
            lastError = "수정한 이미지를 PNG로 변환하지 못했습니다."
        }
        scan()
    }

    // MARK: - 스캔 (비동기 — 메인 스레드 차단 없음)
    //
    // Bug Fix: 기존 scan() 은 @MainActor 에서 NSImage(contentsOf:) × N 을
    // 동기 실행 → 스크린샷이 많을수록 수백 ms ~ 수초 동안 앱 전체가 프리즈.
    //
    // ▶ 수정 후 흐름
    //   scan()               [@MainActor]  — scanTask 발행 후 즉시 반환
    //     └─ Task.detached   [.utility BG] — 파일 I/O + CGImageSource 디코딩
    //          └─ MainActor.run            — groups 갱신 (UI 업데이트)
    //
    // ✓ NSImage(contentsOf:) → CGImageSourceCreateWithURL (ImageIO, 스레드 안전)
    // ✓ 연속 호출 시 이전 Task 취소 → 불필요한 디스크 접근 최소화

    func scan() {
        scanTask?.cancel()
        let url = saveFolderURL
        scanTask = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }

            let result = Self.loadGroupsSync(at: url)

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.groups = result
            }
        }
    }

    /// 완전 동기 구현 — Task.detached 안에서만 호출 (백그라운드 전용)
    private nonisolated static func loadGroupsSync(at saveFolderURL: URL) -> [DateGroup] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: saveFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ) else { return [] }

        let dateRE = #"^\d{4}-\d{2}-\d{2}$"#
        var result: [DateGroup] = []

        for dir in entries {
            guard !Task.isCancelled else { return [] }
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let name = dir.lastPathComponent
            guard name.range(of: dateRE, options: .regularExpression) != nil else { continue }

            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey],
                options: .skipsHiddenFiles
            ) else { continue }

            let imageFiles = files
                .filter { ["png","jpg","jpeg"].contains($0.pathExtension.lowercased()) }
                .sorted {
                    let a = (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                    let b = (try? $1.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                    return a > b
                }

            let items: [ScreenshotItem] = imageFiles.compactMap { fileURL in
                guard !Task.isCancelled else { return nil }
                // 픽셀을 읽지 않는다. CGImageSourceCopyPropertiesAtIndex는 헤더만 파싱하므로
                // 파일 수와 무관하게 메모리 사용이 일정하다.
                // 이전에는 여기서 CGImageSourceCreateImageAtIndex로 원본을 전량 디코드해
                // 모든 스크린샷을 원본 해상도로 상주시켰다.
                let values = try? fileURL.resourceValues(
                    forKeys: [.creationDateKey, .contentModificationDateKey])
                let created  = values?.creationDate ?? Date()
                let modified = values?.contentModificationDate ?? created
                let pixelSize = Self.metadataDecoder.pixelSize(url: fileURL) ?? .zero
                guard pixelSize != .zero else { return nil }   // 이미지로 읽히지 않는 파일 제외
                return ScreenshotItem(url: fileURL, capturedAt: created,
                                      modifiedAt: modified, pixelSize: pixelSize)
            }

            if !items.isEmpty {
                result.append(DateGroup(dateString: name, folderURL: dir, items: items))
            }
        }

        return result.sorted { $0.dateString > $1.dateString }
    }

    // MARK: - 헬퍼

    private func ensureFolder() {
        do {
            try fm.createDirectory(at: saveFolderURL, withIntermediateDirectories: true)
        } catch {
            lastError = "스크린샷 저장 폴더를 만들지 못했습니다."
        }
    }

    private func dateString(from date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date)
    }

    private func insertItem(_ item: ScreenshotItem, dateString: String, folderURL: URL) {
        if let groupIndex = groups.firstIndex(where: { $0.dateString == dateString }) {
            groups[groupIndex].items.removeAll { $0.id == item.id }
            groups[groupIndex].items.insert(item, at: 0)
        } else {
            groups.insert(DateGroup(dateString: dateString, folderURL: folderURL, items: [item]), at: 0)
        }
    }

    // Bug Fix: NSBitmapImageRep.representation() 은 AppKit Lock 을 획득하므로
    // 메인 스레드에서 호출 시 다른 AppKit 작업과 직렬화 충돌 가능.
    // CGImageDestination(ImageIO) 으로 교체 — AppKit Lock 과 완전히 무관.
    func pngData(from image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let buf = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buf, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest) ? (buf as Data) : nil
    }
}

private extension UInt64 {
    nonisolated var bigEndianBytes: [UInt8] {
        var value = bigEndian
        return withUnsafeBytes(of: &value) { Array($0) }
    }
}

// MARK: - URL helper

extension URL {
    var abbreviatingWithTilde: String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}
