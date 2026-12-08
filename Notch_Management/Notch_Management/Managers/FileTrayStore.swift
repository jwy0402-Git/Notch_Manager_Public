import AppKit
import Combine
import CryptoKit
import UniformTypeIdentifiers

// MARK: - FileBehavior

enum FileBehavior: String, Codable, CaseIterable {
    case copy = "copy"
    case move = "move"

    var label: String {
        switch self {
        case .copy: return "복사 (원본 유지)"
        case .move: return "이동 (원본 삭제)"
        }
    }

    var icon: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .move: return "arrow.right.doc.on.clipboard"
        }
    }
}

// MARK: - FileTrayItem

struct FileTrayItem: Identifiable, Equatable {
    /// 경로에서 만든 고정 ID — 다시 스캔해도(예: Galaxy에서 파일이 들어올 때) 사용자의 선택이 유지된다.
    let id      : UUID
    let url     : URL
    let name    : String
    let fileSize: Int64
    let addedAt : Date
    let isDir   : Bool
    /// NotchBridge로 받은 파일이면 보낸 기기 이름(파일의 확장 속성), 아니면 nil.
    let origin  : String?
    /// 트레이 폴더에 들어온 시각(addedToDirectoryDate) — 보관 기간의 근거. `addedAt`(생성일)은 이동·복사로 보존되므로 쓰지 않는다.
    let addedToDirectoryAt: Date?

    init(url: URL, name: String, fileSize: Int64, addedAt: Date, isDir: Bool, origin: String? = nil,
         addedToDirectoryAt: Date? = nil) {
        self.id = Self.stableID(for: url)
        self.url = url
        self.name = name
        self.fileSize = fileSize
        self.addedAt = addedAt
        self.isDir = isDir
        self.origin = origin
        self.addedToDirectoryAt = addedToDirectoryAt
    }

    static func stableID(for url: URL) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    var formattedSize: String {
        isDir ? "—" : ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    /// Finder 아이콘
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

// MARK: - 폴더 항목 요약 (v0.1.3 B4)

/// 트레이의 폴더 항목(드롭한 폴더·NotchBridge로 받은 폴더)의 파일 수·크기. 링크는 따라가지 않는다.
/// `FileTrayItem.fileSize`는 폴더에서 0 그대로 둔다(Smart Archive 수신함 크기에 쓰인다) — 이 값은 표시 전용이다.
nonisolated struct FileTrayFolderSummary: Equatable, Sendable {
    let fileCount: Int
    let totalBytes: Int64
    /// 폴더 자신의 수정 시각 — 바뀌지 않았으면 다시 세지 않는다.
    let modified: Date?
    /// 센 항목이 상한을 넘어 일부만 셌다.
    let truncated: Bool

    static let entryLimit = 200_000

    var text: String {
        let size = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "폴더 · 파일 \(fileCount)\(truncated ? "+" : "")개 · \(size)"
    }

    nonisolated static func measure(_ url: URL, modified: Date?, isCancelled: () -> Bool = { Task.isCancelled }) -> FileTrayFolderSummary? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                                              errorHandler: { _, _ in true }) else { return nil }
        var count = 0, bytes: Int64 = 0, seen = 0
        for case let child as URL in enumerator {
            seen += 1
            if seen > entryLimit { return FileTrayFolderSummary(fileCount: count, totalBytes: bytes, modified: modified, truncated: true) }
            if seen % 512 == 0, isCancelled() { return nil }
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            count += 1
            bytes += Int64(values.fileSize ?? 0)
        }
        return FileTrayFolderSummary(fileCount: count, totalBytes: bytes, modified: modified, truncated: false)
    }
}

// MARK: - FileTrayStore

@MainActor
final class FileTrayStore: ObservableObject {

    // MARK: - Published State

    @Published var items          : [FileTrayItem] = []
    @Published var saveFolderURL  : URL
    @Published var dropInBehavior : FileBehavior  = .copy   // 드롭 수신 시 동작
    @Published var dragOutBehavior: FileBehavior  = .move   // 드래그 아웃 시 동작
    @Published var lastError      : String?       = nil
    /// 폴더 항목의 파일 수·크기 — 스캔 뒤 메인 밖에서 센다(키: 표준화 경로).
    @Published private(set) var folderSummaries: [String: FileTrayFolderSummary] = [:]
    private var folderSummaryTask: Task<Void, Never>?

    // MARK: - Private

    private static let bookmarkKey      = "fileTrayFolderBookmark_v1"
    private static let dropInBehaviorKey  = "fileTrayDropInBehavior_v1"
    private static let dragOutBehaviorKey = "fileTrayDragOutBehavior_v1"
    private let fm = FileManager.default
    private let defaults: UserDefaults

    /// 스캔이 끝날 때마다 — Smart Archive가 수신함 레코드를 맞춘다(목록 표시와 무관하게 항상 호출).
    var onScanned: (([FileTrayItem], URL) -> Void)?
    /// 사용자가 ✕·비우기로 지운 파일 — 이력은 남기고 파일 레코드만 "지움"으로 표시한다.
    var onRemoved: (([URL]) -> Void)?
    private var bridgeSubscription: AnyCancellable?

    // MARK: - Init

    /// 저장 폴더 해석 — File Tray와 NotchBridge(수신 파일 목적지)가 같은 규칙을 쓴다.
    static func resolvedSaveFolderURL() -> URL {
        SecureFolderStorage.resolveOrFallback(
            key: bookmarkKey,
            fallback: SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/FileTray")
        )
    }

    /// 테스트는 임시 폴더와 격리된 설정을 주입한다(앱 호스트의 `.standard`는 사용자 실제 설정이다).
    init(saveFolder: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 저장 폴더 복원 (Phase C1: SecureFolderStorage로 통합)
        saveFolderURL = saveFolder ?? Self.resolvedSaveFolderURL()

        // 동작 설정 복원
        if let raw = defaults.string(forKey: Self.dropInBehaviorKey),
           let b   = FileBehavior(rawValue: raw) { dropInBehavior = b }
        if let raw = defaults.string(forKey: Self.dragOutBehaviorKey),
           let b   = FileBehavior(rawValue: raw) { dragOutBehavior = b }

        // 폴더 생성 + 스캔
        do {
            try fm.createDirectory(at: saveFolderURL, withIntermediateDirectories: true)
        } catch {
            lastError = "파일 트레이 폴더를 만들지 못했습니다."
        }
        scan()
    }

    // MARK: - NotchBridge 수신 반영

    /// 수신 파일이 확정될 때마다 다시 스캔한다. 예전에는 이 구독이 File Tray 화면(.onChange)에만 있어,
    /// 다른 탭을 보거나 노치가 접힌 동안 끝난 수신(예: 수 분 걸린 2.6GB MKV)은 앱을 다시 켤 때까지 목록에 나타나지 않았다.
    func follow(_ bridge: NotchBridgeController) {
        bridgeSubscription = bridge.$receivedFileCounter
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.scan() }
    }

    // MARK: - 파일 추가 (드롭 수신)

    func addFiles(_ urls: [URL]) {
        let today    = dateDirURL()
        let behavior = dropInBehavior
        do {
            try fm.createDirectory(at: today, withIntermediateDirectories: true)
        } catch {
            lastError = "파일을 받을 날짜 폴더를 만들지 못했습니다."
            return
        }
        // 대상 경로는 main thread에서 미리 계산 (uniqueDestURL이 fs 확인 필요)
        let pairs: [(URL, URL)] = urls.map { ($0, uniqueDestURL(in: today, filename: $0.lastPathComponent)) }

        // 파일 I/O는 백그라운드에서 수행해 메인 스레드 블로킹 방지
        Task.detached(priority: .userInitiated) { [weak self] in
            let bgFM = FileManager()
            var failedNames: [String] = []
            for (src, dst) in pairs {
                _ = src.startAccessingSecurityScopedResource()
                defer { src.stopAccessingSecurityScopedResource() }
                do {
                    if behavior == .move { try bgFM.moveItem(at: src, to: dst) }
                    else                 { try bgFM.copyItem(at: src, to: dst) }
                    // 선반에 올린 파일은 받은 파일이 아니다(v0.1.3 B6) — 받은 파일을 끌어냈다 다시 올려도 선반으로 분류되게, 올린 쪽에서만 수신 표시를 지운다.
                    BridgeStaging.clearOrigin(at: dst)
                } catch {
                    failedNames.append(src.lastPathComponent)
                    NSLog("[FileTray] addFiles error: %@", error.localizedDescription)
                }
            }
            await self?.finishAddingFiles(failureCount: failedNames.count)
        }
    }

    private func finishAddingFiles(failureCount: Int) {
        if failureCount > 0 {
            lastError = "\(failureCount)개 파일을 추가하지 못했습니다."
        }
        scan()
    }

    // MARK: - 실제 파일 삭제 (휴지통)
    //
    // 수리 2차: 이전의 ✕·삭제·비우기는 확인 없이 FileManager.removeItem(영구 삭제)이었다 — 모음 소속이 파일 없는 레코드를 가리키는
    // Ghost의 원인. 이제 수신함에서 빼는 기본 동작은 "숨기기"(SmartArchiveController, DB 표시만)이고, 실제 삭제는 화면에서 확인한 뒤
    // 휴지통으로 보낸다(복구 가능). 테스트는 `trash`를 임시 폴더로 바꿔 사용자 휴지통을 쓰지 않는다.

    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// 고른 항목을 휴지통으로 — 실패한 수. 사용자가 삭제 확인을 승인한 뒤에만 부른다.
    @discardableResult
    func trashItems(_ ids: Set<UUID>) -> Int {
        var removed: [URL] = []
        var failures = 0
        for item in items where ids.contains(item.id) {
            do {
                try trash(item.url)
                removed.append(item.url)
            } catch {
                failures += 1
            }
        }
        if !removed.isEmpty { onRemoved?(removed) }
        for parent in Set(removed.map { $0.deletingLastPathComponent() }) {
            if let contents = try? fm.contentsOfDirectory(atPath: parent.path), contents.isEmpty { try? fm.removeItem(at: parent) }
        }
        if failures > 0 { lastError = "\(failures)개 파일을 휴지통으로 옮기지 못했습니다." }
        scan()
        return failures
    }

    // MARK: - 저장 폴더 관리

    func openSaveFolder() {
        do {
            try fm.createDirectory(at: saveFolderURL, withIntermediateDirectories: true)
        } catch {
            lastError = "저장 폴더를 열 수 있도록 준비하지 못했습니다."
            return
        }
        NSWorkspace.shared.open(saveFolderURL)
    }

    func chooseSaveFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title                = "파일 트레이 저장 폴더 선택"
        panel.canChooseFiles       = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let bm = try url.bookmarkData(options: .withSecurityScope,
                                          includingResourceValuesForKeys: nil,
                                          relativeTo: nil)
            defaults.set(bm, forKey: Self.bookmarkKey)
        } catch {
            lastError = "저장 폴더 권한을 저장하지 못했습니다."
        }
        saveFolderURL = url
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            lastError = "선택한 저장 폴더를 만들지 못했습니다."
        }
        scan()
    }

    // MARK: - 설정 영속화

    func saveSettings() {
        defaults.set(dropInBehavior.rawValue,  forKey: Self.dropInBehaviorKey)
        defaults.set(dragOutBehavior.rawValue, forKey: Self.dragOutBehaviorKey)
    }

    // MARK: - 스캔 (동기, 아이템 수가 많지 않음)

    func scan() {
        guard let dirs = try? fm.contentsOfDirectory(
            at: saveFolderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: .skipsHiddenFiles
        ) else {
            items = []
            lastError = "파일 트레이 폴더를 읽지 못했습니다."
            return
        }

        var result: [FileTrayItem] = []

        // 받은 파일 폴더(v0.1.3 B6)는 날짜 폴더가 아니다 — 그 안의 날짜 폴더를 한 단계 더 연다. 받은 파일 폴더·그 날짜 폴더 자체는 항목이 아니다.
        var dateDirs: [URL] = []
        for dir in dirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                // 최상위 파일도 허용 (날짜 폴더 없이 직접 놓인 경우)
                if let item = makeItem(url: dir) { result.append(item) }
                continue
            }
            if TrayLayout.isReceivedFolderName(dir.lastPathComponent) {
                for child in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] {
                    if (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        dateDirs.append(child)
                    } else if let item = makeItem(url: child) {
                        result.append(item)   // 받은 파일 폴더 바로 아래에 놓인 파일
                    }
                }
            } else {
                dateDirs.append(dir)
            }
        }
        // 날짜 서브폴더 내 파일
        for dir in dateDirs {
            if let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey, .fileSizeKey, .isDirectoryKey],
                options: .skipsHiddenFiles
            ) {
                for f in files {
                    if let item = makeItem(url: f) { result.append(item) }
                }
            }
        }

        // 최신 파일 먼저
        items = result.sorted { $0.addedAt > $1.addedAt }
        onScanned?(items, saveFolderURL)
        refreshFolderSummaries()
    }

    func folderSummary(for item: FileTrayItem) -> FileTrayFolderSummary? {
        folderSummaries[item.url.standardizedFileURL.path]
    }

    /// 폴더 항목을 메인 밖에서 센다 — 수정 시각이 같으면 이전 값을 쓴다. 다음 스캔이 오면 이전 작업은 멈춘다.
    private func refreshFolderSummaries() {
        let folders = items.filter(\.isDir).map(\.url)
        folderSummaryTask?.cancel()
        guard !folders.isEmpty else {
            if !folderSummaries.isEmpty { folderSummaries = [:] }
            return
        }
        let known = folderSummaries
        folderSummaryTask = Task.detached(priority: .utility) { [weak self] in
            var next: [String: FileTrayFolderSummary] = [:]
            for url in folders {
                if Task.isCancelled { return }
                let key = url.standardizedFileURL.path
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let cached = known[key], cached.modified == modified { next[key] = cached; continue }
                if let measured = FileTrayFolderSummary.measure(url, modified: modified) { next[key] = measured }
            }
            if Task.isCancelled { return }
            await self?.applyFolderSummaries(next)
        }
    }

    private func applyFolderSummaries(_ next: [String: FileTrayFolderSummary]) {
        if next != folderSummaries { folderSummaries = next }
    }

    // MARK: - Private Helpers

    private func makeItem(url: URL) -> FileTrayItem? {
        let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .isDirectoryKey, .addedToDirectoryDateKey])
        let size  = Int64(rv?.fileSize ?? 0)
        let date  = rv?.creationDate ?? Date()
        let isDir = rv?.isDirectory ?? false
        return FileTrayItem(url: url, name: url.lastPathComponent,
                            fileSize: size, addedAt: date, isDir: isDir,
                            origin: BridgeStaging.origin(of: url), addedToDirectoryAt: rv?.addedToDirectoryDate)
    }

    private func dateDirURL() -> URL {
        TrayLayout.shelfDirectory(root: saveFolderURL)
    }

    /// 같은 이름의 파일이 있으면 (1), (2) … 순으로 suffix 추가
    private func uniqueDestURL(in dir: URL, filename: String) -> URL {
        var dest = dir.appendingPathComponent(filename)
        if !fm.fileExists(atPath: dest.path) { return dest }

        let base = (filename as NSString).deletingPathExtension
        let ext  = (filename as NSString).pathExtension
        var i = 1
        repeat {
            let newName = ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)"
            dest = dir.appendingPathComponent(newName)
            i += 1
        } while fm.fileExists(atPath: dest.path)
        return dest
    }
}
