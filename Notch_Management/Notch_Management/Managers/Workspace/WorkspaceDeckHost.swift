import AppKit
import ApplicationServices
import IOKit.ps

/// Control Deck의 실행자(v0.1.4 B1) — 태블릿이 고른 동작을 이 Mac에서 실행한다.
/// 엔진(`BridgeDeckCenter`)이 신뢰·작업 공간 허용·동작 종류를 확인한 뒤에만 여기로 온다. 여기서 하는 일은 다섯 가지뿐이다:
/// 설치된 앱 열기 · http(s) 주소 열기 · 단축키 · 미디어 키 · 화면 잠금/끄기. 누가 무엇을 실행했는지 한 줄씩 남긴다(내용은 종류와 대상 이름만).
nonisolated final class WorkspaceDeckHost: BridgeDeckHost, @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [String: URL] = [:]
    private var catalog: [BridgeDeckApp] = []
    private var scannedAt = Date.distantPast
    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var icons: [String: Data] = [:]

    // MARK: 앱 목록

    /// 응용 프로그램 폴더의 앱(한 단계 아래 폴더까지). 1분 동안은 다시 훑지 않는다.
    private func scan() -> (apps: [String: URL], catalog: [BridgeDeckApp]) {
        lock.lock()
        if Date().timeIntervalSince(scannedAt) < 60 { defer { lock.unlock() }; return (apps, catalog) }
        lock.unlock()
        let fm = FileManager.default
        var found: [String: (url: URL, name: String)] = [:]
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
        func visit(_ dir: URL, depth: Int) {
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] {
                if url.pathExtension == "app" {
                    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, found[id] == nil else { continue }
                    found[id] = (url, fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
                } else if depth > 0, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    visit(url, depth: depth - 1)
                }
            }
        }
        roots.forEach { visit($0, depth: 1) }
        let list = found.map { BridgeDeckApp(id: $0.key, name: $0.value.name) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        lock.lock()
        apps = found.mapValues(\.url); catalog = list; scannedAt = Date()
        lock.unlock()
        return (found.mapValues(\.url), list)
    }

    func deckApps() -> [BridgeDeckApp] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return scan().catalog.map { BridgeDeckApp(id: $0.id, name: $0.name, running: running.contains($0.id) ? true : nil) }
    }

    var deckKeysAvailable: Bool { AXIsProcessTrusted() }

    func deckIcon(appID: String) -> Data? {
        lock.lock(); let cached = icons[appID]; lock.unlock()
        if let cached { return cached }
        guard let url = scan().apps[appID] else { return nil }
        let size = NSSize(width: 128, height: 128)
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        lock.lock(); icons[appID] = png; lock.unlock()
        return png
    }

    // MARK: 상태

    func deckStats() -> BridgeDeckStatsDTO {
        var stats = BridgeDeckStatsDTO()
        stats.cpu = cpuLoad()
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        stats.memoryTotal = total
        stats.memoryUsed = memoryUsed()
        if let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            stats.diskFree = values.volumeAvailableCapacityForImportantUsage
            stats.diskTotal = values.volumeTotalCapacity.map(Int64.init)
        }
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
                stats.battery = Double(now) / Double(max)
                stats.charging = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
                break
            }
        }
        stats.uptimeSeconds = Int64(ProcessInfo.processInfo.systemUptime)
        stats.frontApp = NSWorkspace.shared.frontmostApplication?.localizedName
        return stats
    }

    /// 지난번 물음 뒤의 CPU 사용 비율(0…1). 처음에는 알 수 없다.
    private func cpuLoad() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) } }
        guard result == KERN_SUCCESS else { return nil }
        let busy = UInt64(info.cpu_ticks.0) + UInt64(info.cpu_ticks.1) + UInt64(info.cpu_ticks.3)
        let total = busy + UInt64(info.cpu_ticks.2)
        lock.lock(); let last = lastTicks; lastTicks = (busy, total); lock.unlock()
        guard let last, total > last.total, busy >= last.busy else { return nil }
        return min(1, Double(busy - last.busy) / Double(total - last.total))
    }

    private func memoryUsed() -> Int64? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        guard result == KERN_SUCCESS else { return nil }
        // 활성 + 고정 + 압축(활동 모니터의 "사용된 메모리"에 가깝다).
        return Int64(info.active_count + info.wire_count + info.compressor_page_count) * Int64(vm_kernel_page_size)
    }

    // MARK: 실행

    func runDeck(_ command: BridgeDeckCommand, from fingerprint: String, completion: @escaping @Sendable (BridgeDeckRunResult) -> Void) {
        let who = String(fingerprint.prefix(8))
        switch command {
        case .app(let id):
            guard let url = scan().apps[id] else { completion(BridgeDeckRunResult(ok: false, message: "앱을 찾지 못했습니다.")); return }
            NSLog("[Deck] %@ app %@", who, id)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                completion(BridgeDeckRunResult(ok: error == nil, message: error == nil ? nil : "앱을 열지 못했습니다."))
            }
        case .url(let url):
            NSLog("[Deck] %@ url host %@", who, url.host ?? "?")
            NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                completion(BridgeDeckRunResult(ok: error == nil, message: error == nil ? nil : "주소를 열지 못했습니다."))
            }
        case .keys(let chord):
            NSLog("[Deck] %@ keys %@", who, chord.canonical)
            completion(press(chord))
        case .media(let key):
            NSLog("[Deck] %@ media %@", who, key.rawValue)
            DispatchQueue.main.async { completion(Self.pressMedia(key)) }
        case .system(let action):
            NSLog("[Deck] %@ system %@", who, action.rawValue)
            switch action {
            case .lockScreen:
                // 화면 잠금의 시스템 단축키(⌃⌘Q)를 보낸다.
                completion(press(BridgeDeckChord(control: true, meta: true, key: "q")))
            case .sleepDisplay:
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                process.arguments = ["displaysleepnow"]
                completion(BridgeDeckRunResult(ok: (try? process.run()) != nil, message: nil))
            }
        }
    }

    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "equal": 24, "9": 25, "7": 26, "minus": 27, "8": 28, "0": 29, "bracketright": 30, "o": 31, "u": 32,
        "bracketleft": 33, "i": 34, "p": 35, "enter": 36, "l": 37, "j": 38, "quote": 39, "k": 40, "semicolon": 41, "backslash": 42, "comma": 43, "slash": 44,
        "n": 45, "m": 46, "period": 47, "tab": 48, "space": 49, "grave": 50, "backspace": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "home": 115, "pageup": 116, "delete": 117, "end": 119, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    private func press(_ chord: BridgeDeckChord) -> BridgeDeckRunResult {
        guard AXIsProcessTrusted() else { return BridgeDeckRunResult(ok: false, message: "이 Mac에서 손쉬운 사용 권한이 없어 단축키를 보낼 수 없습니다.") }
        guard let code = Self.keyCodes[chord.key] else { return BridgeDeckRunResult(ok: false, message: "이 Mac에 없는 키입니다(\(chord.key)).") }
        var flags: CGEventFlags = []
        if chord.control { flags.insert(.maskControl) }
        if chord.alt { flags.insert(.maskAlternate) }
        if chord.shift { flags.insert(.maskShift) }
        if chord.meta { flags.insert(.maskCommand) }
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true), let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else {
            return BridgeDeckRunResult(ok: false, message: "단축키를 만들지 못했습니다.")
        }
        down.flags = flags; up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return BridgeDeckRunResult(ok: true)
    }

    /// 미디어 키(시스템 정의 이벤트) — 키보드의 재생·음량 키와 같다.
    @MainActor private static func pressMedia(_ key: BridgeDeckMediaKey) -> BridgeDeckRunResult {
        let code: Int
        switch key {
        case .volumeUp: code = 0
        case .volumeDown: code = 1
        case .mute: code = 7
        case .playPause: code = 16
        case .next: code = 17
        case .previous: code = 18
        }
        for down in [true, false] {
            let data = (code << 16) | ((down ? 0xA : 0xB) << 8)
            guard let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00), timestamp: 0,
                                                 windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent else {
                return BridgeDeckRunResult(ok: false, message: "미디어 키를 보내지 못했습니다.")
            }
            event.post(tap: .cghidEventTap)
        }
        return BridgeDeckRunResult(ok: true)
    }
}
