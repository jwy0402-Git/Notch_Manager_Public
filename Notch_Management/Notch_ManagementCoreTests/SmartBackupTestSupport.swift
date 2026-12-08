import Foundation

// Smart Backup 시험 공통 도우미 — 임시 폴더·파일 쓰기·희소 파일·실제 디스크 이미지(APFS·exFAT·FAT32).
// 모든 경로는 realpath(`/var` → `/private/var`)로 돌려준다 — `mountedVolumeURLs`·`BackupRealPath`가 그렇게 보고하기 때문.

enum BackupTestSupport {
    /// 새 임시 폴더(실제 경로). 끝나면 `remove`로 지운다.
    static func tempDir(_ name: String = "backup") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nmbk-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return URL(fileURLWithPath: BackupRealPath.resolve(url), isDirectory: true)
    }

    @discardableResult
    static func write(_ text: String, to url: URL) -> URL { write(Data(text.utf8), to: url) }

    @discardableResult
    static func write(_ data: Data, to url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
        return url
    }

    /// 희소 파일(ftruncate — 실제로 쓰지 않는다). APFS 임시 폴더에 만들 것: FAT 계열은 희소 파일이 없어 0으로 채운다.
    @discardableResult
    static func sparseFile(at url: URL, size: Int64) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw BackupError.io("open errno \(errno)") }
        defer { close(fd) }
        guard ftruncate(fd, off_t(size)) == 0 else { throw BackupError.io("ftruncate errno \(errno)") }
        return url
    }

    /// 폴더 안의 모든 항목(숨김 포함, 거르지 않음) — 상대 경로. 남은 검사·임시 파일을 확인할 때 쓴다.
    static func listAll(_ directory: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil, options: []) else { return [] }
        let base = BackupRealPath.resolve(directory)
        return enumerator.compactMap { item -> String? in
            guard let url = item as? URL else { return nil }
            let path = BackupRealPath.resolve(url)
            return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
        }.sorted()
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// 디스크 이미지 시험 본문을 한 번에 하나씩 돌린다 — 이 프로세스 안(재진입 가능)과 다른 시험 프로세스 사이(파일 잠금) 모두.
    /// 근거(2026-11-18 전체 실행 2회): 다른 묶음이 사용 중인 APFS 볼륨을 `detach -force`하는 순간 시작한 `hdiutil create -fs APFS`의
    /// `newfs_apfs`가 몇 분씩 멈췄다(단독 실행에서는 재현되지 않음). 디스크 이미지를 쓰는 시험은 이 안에서 만들고 분리한다.
    static func exclusiveDiskImages<T>(_ body: () throws -> T) rethrows -> T {
        DiskImageGate.shared.enter()
        defer { DiskImageGate.shared.leave() }
        return try body()
    }
}

/// 디스크 이미지 시험 문(프로세스 안 재진입 잠금 + 사용자 임시 폴더의 flock). 다른 프로세스가 오래 쥐고 있으면 10분 뒤 그냥 진행한다.
final class DiskImageGate: @unchecked Sendable {
    static let shared = DiskImageGate()
    private let lock = NSRecursiveLock()
    private var depth = 0
    private var fd: Int32 = -1
    private let path = FileManager.default.temporaryDirectory.appendingPathComponent("nmbk-diskimage-tests.lock").path

    func enter() {
        lock.lock()
        depth += 1
        guard depth == 1 else { return }
        fd = open(path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return }
        let deadline = Date().addingTimeInterval(600)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Date() > deadline { print("[SmartBackupTest] 디스크 이미지 잠금을 10분 기다렸지만 풀리지 않아 그냥 진행"); break }
            usleep(200_000)
        }
    }

    func leave() {
        depth -= 1
        if depth == 0, fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
        lock.unlock()
    }
}

/// @Sendable 클로저에서 값을 옮기는 상자.
final class BackupTestBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// hdiutil로 만든 실제 디스크 이미지(희소, 기본 64MB). 임시 폴더의 마운트 지점에 `-nobrowse`로 붙인다(Finder·Spotlight에 보이지 않음).
/// 끝나면 반드시 분리된다 — `deinit`이 강제 분리하고 이미지를 지운다(시험은 `defer { disk.destroy() }`로 즉시 정리).
final class BackupDiskImage {
    enum Format: String, CaseIterable {
        case apfs = "APFS"
        case exfat = "ExFAT"
        case fat32 = "MS-DOS FAT32"
        /// statfs `f_fstypename`.
        var fileSystemType: String {
            switch self {
            case .apfs: return "apfs"
            case .exfat: return "exfat"
            case .fat32: return "msdos"
            }
        }
    }

    let format: Format
    let volumeName: String
    /// 마지막으로 붙인 마운트 지점(실제 경로).
    private(set) var mountURL: URL
    private(set) var isAttached = false
    private(set) var device: String?
    private var destroyed = false
    private let base: URL
    private let imageURL: URL

    /// 만들고 붙인다. FAT 계열 볼륨 이름은 대문자 ASCII 11자 이내로.
    init(format: Format, volumeName: String, sizeMB: Int = 64, readOnly: Bool = false) throws {
        self.format = format
        self.volumeName = volumeName
        base = BackupTestSupport.tempDir("disk")
        imageURL = base.appendingPathComponent("image.sparseimage")
        mountURL = base.appendingPathComponent("mnt", isDirectory: true)
        let created = Self.run(["create", "-size", "\(sizeMB)m", "-fs", format.rawValue, "-volname", volumeName, "-type", "SPARSE",
                                "-quiet", imageURL.path])
        guard created.status == 0 else {
            Self.forceDetachAll(imagePath: imageURL.path)   // 만드는 도중 멈췄으면 임시로 붙은 장치가 남을 수 있다
            BackupTestSupport.remove(base)
            throw BackupError.io("hdiutil create 실패(\(format.rawValue)): \(created.error)")
        }
        do { try attach(readOnly: readOnly) } catch {
            Self.forceDetachAll(imagePath: imageURL.path)
            BackupTestSupport.remove(base)
            throw error
        }
    }

    /// 만들고 붙인다(한 번 실패하면 정리 뒤 한 번 더). 그래도 안 되면 이유를 출력하고 nil(시험은 건너뛴다).
    static func make(_ format: Format, name: String, sizeMB: Int = 64, readOnly: Bool = false) -> BackupDiskImage? {
        var lastError: Error?
        for attempt in 1...2 {
            do { return try BackupDiskImage(format: format, volumeName: name, sizeMB: sizeMB, readOnly: readOnly) } catch {
                lastError = error
                print("[SmartBackupTest] 디스크 이미지 만들기 실패(\(attempt)/2): \(error)")
            }
        }
        print("[SmartBackupTest] 디스크 이미지를 만들 수 없어 건너뜀: \(String(describing: lastError))")
        return nil
    }

    /// 붙인다. `mountPoint`를 주면 그 폴더에(다른 이미지가 쓰던 자리에 바꿔 붙이는 시험용).
    func attach(readOnly: Bool = false, at mountPoint: URL? = nil) throws {
        if isAttached { _ = detach(force: true) }
        let target = mountPoint ?? base.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var arguments = ["attach", "-nobrowse", "-noautoopen", "-plist", "-mountpoint", target.path]
        if readOnly { arguments.append("-readonly") }
        arguments.append(imageURL.path)
        let result = Self.run(arguments)
        guard result.status == 0 else { throw BackupError.io("hdiutil attach 실패: \(result.error)") }
        let entities = (try? PropertyListSerialization.propertyList(from: result.output, format: nil) as? [String: Any])?["system-entities"]
            as? [[String: Any]] ?? []
        let mounted = entities.compactMap { $0["mount-point"] as? String }.first
        let wholeDisks = entities.compactMap { $0["dev-entry"] as? String }.filter { $0.range(of: #"^/dev/disk\d+$"#, options: .regularExpression) != nil }
        device = wholeDisks.min { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }
        mountURL = URL(fileURLWithPath: BackupRealPath.resolve(URL(fileURLWithPath: mounted ?? target.path)), isDirectory: true)
        isAttached = true
    }

    /// 분리한다(마운트 지점 → 실패하면 장치). 성공하면 true.
    @discardableResult
    func detach(force: Bool = false) -> Bool {
        guard isAttached else { return true }
        let flags = force ? ["-force"] : []
        var ok = Self.run(["detach", mountURL.path, "-quiet"] + flags).status == 0
        if !ok, let device { ok = Self.run(["detach", device, "-quiet", "-force"]).status == 0 }
        if !ok, !force { ok = Self.run(["detach", mountURL.path, "-quiet", "-force"]).status == 0 }
        if ok { isAttached = false }
        return ok
    }

    /// 분리하고 이미지·마운트 폴더를 지운다. 이 이미지의 마운트 폴더에 다른 볼륨이 아직 붙어 있으면 지우지 않는다
    /// (지우기가 그 볼륨 안으로 내려가지 않게 — 다른 이미지를 이 자리에 바꿔 붙인 시험은 그 이미지를 먼저 정리한다).
    func destroy() {
        guard !destroyed else { return }
        if !detach(force: true) { Self.forceDetachAll(imagePath: imageURL.path) }   // 분리가 실패해도 이 이미지 파일을 쓰는 장치는 모두 뗀다
        let ownMount = base.appendingPathComponent("mnt", isDirectory: true)
        guard !Self.isMountPoint(ownMount) else {
            print("[SmartBackupTest] 마운트 폴더에 다른 볼륨이 붙어 있어 지우지 않음: \(ownMount.path)")
            return
        }
        BackupTestSupport.remove(base)
        destroyed = true
    }

    static func isMountPoint(_ url: URL) -> Bool {
        var value = statfs()
        guard statfs(url.path, &value) == 0 else { return false }
        let mountedOn = withUnsafeBytes(of: value.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return mountedOn == BackupRealPath.resolve(url)
    }

    deinit { destroy() }

    /// 이 이미지 파일로 붙은 장치를 모두 강제로 뗀다(`hdiutil info`의 image-path 기준).
    static func forceDetachAll(imagePath: String) {
        let info = run(["info", "-plist"], timeout: 30)
        guard info.status == 0,
              let plist = try? PropertyListSerialization.propertyList(from: info.output, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return }
        let target = BackupRealPath.resolve(URL(fileURLWithPath: imagePath))
        for image in images {
            guard let path = image["image-path"] as? String, BackupRealPath.resolve(URL(fileURLWithPath: path)) == target else { continue }
            let devices = (image["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["dev-entry"] as? String }
                .filter { $0.range(of: #"^/dev/disk\d+$"#, options: .regularExpression) != nil }
            for device in devices.sorted() { run(["detach", device, "-quiet", "-force"], timeout: 60) }
        }
    }

    /// hdiutil 실행(시간 제한). 멈추면 자식(예: newfs_apfs)부터 끝내고, 그래도 안 끝나면 모두 강제 종료한다 — 시험 전체가 멈추지 않게.
    @discardableResult
    static func run(_ arguments: [String], timeout: TimeInterval = 60) -> (status: Int32, output: Data, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return (-1, Data(), "\(error)") }
        let output = BackupTestBox(Data()), errorOutput = BackupTestBox(Data())
        let readers = DispatchGroup()
        for (pipe, box) in [(out, output), (err, errorOutput)] {
            readers.enter()
            DispatchQueue.global().async { box.value = pipe.fileHandleForReading.readDataToEndOfFile(); readers.leave() }
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            print("[SmartBackupTest] hdiutil 시간 초과(\(Int(timeout))초) — 중단: \(arguments.joined(separator: " "))")
            terminate(process.processIdentifier, finished: finished)
            _ = readers.wait(timeout: .now() + 5)
            return (-2, Data(), "timeout after \(Int(timeout))s")
        }
        _ = readers.wait(timeout: .now() + 10)
        return (process.terminationStatus, output.value, String(decoding: errorOutput.value, as: UTF8.self))
    }

    /// 자손 중 맨 끝(자식이 없는) 프로세스부터 SIGTERM → 15초 안에 hdiutil이 끝나지 않으면 자손·본인 모두 SIGKILL.
    private static func terminate(_ pid: pid_t, finished: DispatchSemaphore) {
        let tree = descendants(of: pid)
        for leaf in tree where descendants(of: leaf).isEmpty { kill(leaf, SIGTERM) }
        if finished.wait(timeout: .now() + 15) == .success { return }
        for child in tree.reversed() { kill(child, SIGKILL) }
        kill(pid, SIGKILL)
        _ = finished.wait(timeout: .now() + 10)
    }

    private static func descendants(of pid: pid_t) -> [pid_t] {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", "\(pid)"]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        guard (try? pgrep.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        pgrep.waitUntilExit()
        let children = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t(String($0)) }
        return children.flatMap { [$0] + descendants(of: $0) }
    }
}
