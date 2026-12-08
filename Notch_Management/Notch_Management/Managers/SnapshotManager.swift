import Foundation
import AppKit
import ApplicationServices

// Phase 4C: 현재 실행 중인 앱/창 상태를 JSON으로 캡처. 복원 로직 없음.
final class SnapshotManager {

    static let shared = SnapshotManager()

    /// 모든 파일 쓰기는 이 경계를 통과한다 — 원자성과 다중 파일 일관성을 한 곳에서 보장.
    private let fileStore: FileStore

    private init() {
        self.fileStore = FileStore()
    }

    /// 테스트에서 실패 주입이 가능한 FileStore를 넣기 위한 생성자.
    init(fileStore: FileStore) {
        self.fileStore = fileStore
    }

    // MARK: - Public API

    func captureCurrentWorkspace(title: String? = nil, tags: [String] = []) -> WorkspaceSnapshot {
        print("[Snapshot] Capturing workspace")
        let apps = captureAllApps()
        let topology = captureDisplayTopology()
        print("[Snapshot] Total captured windows: \(apps.count), displays: \(topology.displays.count)")
        return WorkspaceSnapshot(
            id: UUID(), timestamp: Date(), apps: apps, displayTopology: topology,
            title: normalizedTitle(title), tags: normalizedTags(tags)
        )
    }

    func save(_ snapshot: WorkspaceSnapshot) throws {
        try save(snapshot, aliases: nil)
    }

    /// 스냅샷과 디스플레이 앨리어스를 **함께** 저장한다.
    ///
    /// 두 파일은 논리적으로 하나의 단위다. 이전에는 각각 별도로 `.atomicWrite`했기 때문에
    /// 개별 파일은 온전하지만 "스냅샷만 있고 앨리어스는 이전 세대" 같은 중간 상태가
    /// 만들어질 수 있었다. 이제 `FileStore.commit`으로 묶어, 중간 실패 시 둘 다 원래 상태로
    /// 되돌린다.
    ///
    /// - Parameter aliases: `nil`이면 앨리어스 파일을 건드리지 않는다.
    func save(_ snapshot: WorkspaceSnapshot, aliases: [String: String]?) throws {
        let dir = snapshotsDirectory()
        let url = dir.appendingPathComponent(fileName(for: snapshot.timestamp))

        var writes = [FileWrite(url: url, data: try JSONEncoder().encode(snapshot))]
        if let aliases {
            writes.append(FileWrite(url: aliasesURL(for: url),
                                    data: try JSONEncoder().encode(aliases)))
        }
        try fileStore.commit(writes)
        print("[Snapshot] Saved: \(url.lastPathComponent) (\(snapshot.apps.count) windows, schema v\(snapshot.schemaVersion))")
    }

    func load(from url: URL) throws -> WorkspaceSnapshot {
        let data = try Data(contentsOf: url)
        let snapshot = try JSONDecoder().decode(WorkspaceSnapshot.self, from: data)
        print("[Snapshot] Loaded: \(url.lastPathComponent) (\(snapshot.apps.count) windows, schema v\(snapshot.schemaVersion))")
        return snapshot
    }

    @discardableResult
    func updateMetadata(for url: URL, title: String?, tags: [String]) throws -> WorkspaceSnapshot {
        let current = try load(from: url)
        let updated = WorkspaceSnapshot(
            id: current.id,
            timestamp: current.timestamp,
            apps: current.apps,
            displayTopology: current.displayTopology,
            schemaVersion: current.schemaVersion,
            title: normalizedTitle(title),
            tags: normalizedTags(tags)
        )
        try fileStore.write(try JSONEncoder().encode(updated), to: url)
        return updated
    }

    /// 스냅샷과 그 앨리어스 사이드카를 **함께** 삭제한다.
    /// 하나만 지워져 고아 앨리어스가 남는 상태를 만들지 않는다.
    func delete(_ url: URL) throws {
        try fileStore.commitDeletions([url, aliasesURL(for: url)])
    }

    func listSavedSnapshots() -> [URL] {
        let dir = snapshotsDirectory()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else { return [] }
        return entries
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("snapshot_") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func normalizedTitle(_ rawTitle: String?) -> String? {
        guard let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    private func normalizedTags(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        for rawTag in rawTags {
            let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "#")))
            guard !tag.isEmpty, !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { continue }
            result.append(tag)
        }
        return result
    }

    // MARK: - Display Aliases (sidecar per snapshot)

    func loadAliases(forSnapshotURL url: URL) -> [String: String] {
        let aliasURL = aliasesURL(for: url)
        guard let data = try? Data(contentsOf: aliasURL),
              let aliases = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return aliases
    }

    func saveAliases(_ aliases: [String: String], forSnapshotURL url: URL) throws {
        try fileStore.write(try JSONEncoder().encode(aliases), to: aliasesURL(for: url))
    }

    func deleteAliases(forSnapshotURL url: URL) {
        try? FileManager.default.removeItem(at: aliasesURL(for: url))
    }

    private func aliasesURL(for snapshotURL: URL) -> URL {
        let stem = snapshotURL.deletingPathExtension().lastPathComponent
        return profilesDirectory().appendingPathComponent("\(stem).aliases.json")
    }

    // MARK: - Capture Helpers

    private func captureAllApps() -> [AppWindowSnapshot] {
        let all = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { captureApp($0) }
            .flatMap { $0 }

        // 진단: 동일 bundleID + 동일 frame 중복 감지 (dedup 아님, 원인 파악용)
        var seenKeys = Set<String>()
        for snap in all {
            // -0.0 == 0.0 정규화
            let nx = snap.windowFrame.x == 0 ? 0.0 : snap.windowFrame.x
            let ny = snap.windowFrame.y == 0 ? 0.0 : snap.windowFrame.y
            let key = "\(snap.bundleID)|\(nx)|\(ny)|\(snap.windowFrame.width)|\(snap.windowFrame.height)"
            if seenKeys.contains(key) {
                print("[Snapshot] DIAG: same-frame candidate — \(snap.appName) title='\(snap.windowTitle ?? "")' minimized=\(snap.isMinimized)")
            }
            seenKeys.insert(key)
        }

        return all
    }

    private func captureApp(_ app: NSRunningApplication) -> [AppWindowSnapshot]? {
        guard let bundleID = app.bundleIdentifier else { return nil }
        // 자기 자신(노치 패널)은 캡처하지 않는다 — 복원 중 자기 UI를 움직이게 된다.
        if bundleID == Bundle.main.bundleIdentifier { return nil }
        let appName = app.localizedName ?? bundleID
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        let axResult = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
        guard axResult == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            if axResult == .apiDisabled {
                print("[Snapshot] AX permission denied — \(appName) skipped (grant in Privacy & Security > Accessibility)")
            }
            return nil
        }
        return windows.enumerated().compactMap { (idx, window) in
            captureWindow(window, bundleID: bundleID, appName: appName, windowIndex: idx)
        }
    }

    private func captureWindow(
        _ window: AXUIElement,
        bundleID: String,
        appName: String,
        windowIndex: Int
    ) -> AppWindowSnapshot? {
        guard let frame = axWindowFrame(window) else { return nil }

        let title       = axStringAttr(window, kAXTitleAttribute as CFString)
        let role        = axStringAttr(window, kAXRoleAttribute as CFString)
        let subrole     = axStringAttr(window, kAXSubroleAttribute as CFString)
        let isMinimized = axBoolAttr(window, kAXMinimizedAttribute as CFString)

        guard shouldCaptureWindow(bundleID: bundleID, frame: frame,
                                   subrole: subrole, title: title) else {
            print("[Snapshot] Skip \(appName) | subrole=\(subrole ?? "-") | title='\(title ?? "")' | w=\(frame.width) h=\(frame.height)")
            return nil
        }

        let displayID            = resolveDisplayIdentifier(for: frame)
        let displayInfo          = resolveDisplayInfo(for: frame)
        let displayRelativeFrame = SnapshotManager.computeDisplayRelativeFrame(for: frame, screens: NSScreen.screens.map(\.proxy))

        print("[Snapshot] + \(appName) | idx=\(windowIndex) | title='\(title ?? "")' | role=\(role ?? "-") | subrole=\(subrole ?? "-") | minimized=\(isMinimized) | x=\(frame.x) y=\(frame.y) w=\(frame.width) h=\(frame.height)")

        return AppWindowSnapshot(
            bundleID:             bundleID,
            appName:              appName,
            windowFrame:          frame,
            displayIdentifier:    displayID,
            windowTitle:          title,
            windowRole:           role,
            isMinimized:          isMinimized,
            displayInfo:          displayInfo,
            subrole:              subrole,
            windowIndex:          windowIndex,
            displayRelativeFrame: displayRelativeFrame
        )
    }

    // MARK: - Window Filtering

    private func shouldCaptureWindow(
        bundleID: String,
        frame: SnapshotFrame,
        subrole: String?,
        title: String?
    ) -> Bool {
        SnapshotManager.isCapturableWindow(
            bundleID: bundleID, frame: frame, subrole: subrole, title: title,
            selfBundleID: Bundle.main.bundleIdentifier,
            containingDisplayWidth: SnapshotManager.containingDisplayWidth(
                for: frame, screens: NSScreen.screens.map(\.proxy)
            )
        )
    }

    /// 캡처/복원 양쪽에서 쓰는 순수 판정 함수. AX·NSScreen 호출이 없어 unit test 가능.
    /// `containingDisplayWidth`는 창이 속한 **개별 디스플레이**의 너비 — 전체 너비 합이 아니다.
    /// 합계를 쓰면 다중 모니터 환경에서 Finder desktop canvas가 임계값을 넘지 못해 통과한다.
    static func isCapturableWindow(
        bundleID: String,
        frame: SnapshotFrame,
        subrole: String?,
        title: String?,
        selfBundleID: String?,
        containingDisplayWidth: Double?
    ) -> Bool {
        // 1. 자기 자신(노치 패널) 제외 — 복원 중 자기 UI를 움직이는 것을 막는다.
        if let selfBundleID, bundleID == selfBundleID { return false }

        // 2. 좌표 유효성 (inf/nan 방어)
        guard frame.x.isFinite, frame.y.isFinite,
              frame.width.isFinite, frame.height.isFinite else { return false }

        // 3. 최소 크기 (axWindowFrame에서 이미 > 0 체크하나 이중 방어)
        guard frame.width >= 50, frame.height >= 50 else { return false }

        // 4. AXDesktopWindow subrole — Finder desktop canvas 및 유사 시스템 창 제외
        if subrole == "AXDesktopWindow" { return false }

        // 5. Finder desktop canvas 폴백 방어:
        //    - Finder 앱 + 빈 title + 소속 디스플레이 너비의 90% 이상 커버
        //    - 일반 Finder window는 항상 title이 있으므로 false positive 위험 없음
        if bundleID == "com.apple.finder" {
            let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespaces)
            if trimmedTitle.isEmpty,
               let displayWidth = containingDisplayWidth, displayWidth > 0,
               frame.width >= displayWidth * 0.9 {
                return false
            }
        }

        return true
    }

    /// AX frame 중심이 속한 디스플레이의 너비. 어느 화면에도 속하지 않으면 가장 넓은 화면 너비.
    static func containingDisplayWidth(for frame: SnapshotFrame, screens: [ScreenProxy]) -> Double? {
        guard let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
                         ?? screens.first else { return nil }
        let midX = frame.x + frame.width  / 2
        let midY = Double(primary.frame.height) - (frame.y + frame.height / 2)
        if let screen = screens.first(where: { $0.frame.contains(CGPoint(x: midX, y: midY)) }) {
            return Double(screen.frame.width)
        }
        return screens.map { Double($0.frame.width) }.max()
    }

    // MARK: - AX Attribute Helpers

    private func axStringAttr(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    private func axBoolAttr(_ element: AXUIElement, _ attribute: CFString) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success,
              let val = ref as? Bool else { return false }
        return val
    }

    // MARK: - Frame / Display Helpers

    private func axWindowFrame(_ window: AXUIElement) -> SnapshotFrame? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let rawPos = posRef, let rawSize = sizeRef else { return nil }
        var point = CGPoint.zero
        var size  = CGSize.zero
        AXValueGetValue(unsafeBitCast(rawPos,  to: AXValue.self), .cgPoint, &point)
        AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize,  &size)
        guard size.width > 0, size.height > 0 else { return nil }
        return SnapshotFrame(x: Double(point.x), y: Double(point.y),
                             width: Double(size.width), height: Double(size.height))
    }

    private func resolveDisplayIdentifier(for frame: SnapshotFrame) -> String? {
        let cocoaMid = axToCocoaMidpoint(frame, screens: NSScreen.screens)
        for screen in NSScreen.screens {
            if screen.frame.contains(cocoaMid),
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                return "\(num.uint32Value)"
            }
        }
        if let main = NSScreen.main,
           let num = main.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return "\(num.uint32Value)"
        }
        return nil
    }

    // 기존 displayIdentifier와 함께 저장되는 composite descriptor.
    private func resolveDisplayInfo(for frame: SnapshotFrame) -> DisplayInfo? {
        let cocoaMid = axToCocoaMidpoint(frame, screens: NSScreen.screens)
        for screen in NSScreen.screens {
            if screen.frame.contains(cocoaMid),
               let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                let sf = screen.frame
                return DisplayInfo(
                    rawID:  num.uint32Value,
                    name:   screen.localizedName,
                    bounds: SnapshotFrame(x: Double(sf.minX), y: Double(sf.minY),
                                         width: Double(sf.width), height: Double(sf.height))
                )
            }
        }
        if let main = NSScreen.main,
           let num = main.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let sf = main.frame
            return DisplayInfo(
                rawID:  num.uint32Value,
                name:   main.localizedName,
                bounds: SnapshotFrame(x: Double(sf.minX), y: Double(sf.minY),
                                     width: Double(sf.width), height: Double(sf.height))
            )
        }
        return nil
    }

    // AX 중심점을 Cocoa 좌표계로 변환. (AX: top-left origin, y↓) → (Cocoa: bottom-left origin, y↑)
    private func axToCocoaMidpoint(_ frame: SnapshotFrame, screens: [NSScreen]) -> CGPoint {
        let primaryH = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
                               .map { Double($0.frame.height) } ?? 0
        return CGPoint(
            x: frame.x + frame.width  / 2,
            y: primaryH - (frame.y + frame.height / 2)
        )
    }

    // AX 좌표 기준 디스플레이 내 정규화 좌표 계산. AX 호출 없는 pure helper.
    static func computeDisplayRelativeFrame(for frame: SnapshotFrame, screens: [ScreenProxy]) -> SnapshotFrame? {
        guard let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
                         ?? screens.first else { return nil }
        let primaryH  = Double(primary.frame.height)
        let cocoaMidX = frame.x + frame.width  / 2
        let cocoaMidY = primaryH - (frame.y + frame.height / 2)
        guard let screen = screens.first(where: { $0.frame.contains(CGPoint(x: cocoaMidX, y: cocoaMidY)) })
        else { return nil }
        let sx = Double(screen.frame.minX), sy = Double(screen.frame.minY)
        let sw = Double(screen.frame.width), sh = Double(screen.frame.height)
        guard sw > 0, sh > 0 else { return nil }
        let displayAXOriginY = primaryH - sy - sh
        return SnapshotFrame(
            x:      (frame.x - sx)              / sw,
            y:      (frame.y - displayAXOriginY) / sh,
            width:   frame.width                 / sw,
            height:  frame.height                / sh
        )
    }

    // MARK: - WorkspaceProfile

    func makeProfile(from snapshot: WorkspaceSnapshot, name: String) -> WorkspaceProfile {
        let allDisplays = snapshot.displayTopology?.displays ?? []
        let primaryRawID = snapshot.displayTopology?.primaryRawID

        // Primary (rawID match → origin 0,0 fallback → first available)
        let primarySig = allDisplays.first { $0.rawID != nil && $0.rawID == primaryRawID }
            ?? allDisplays.first { ($0.frameOriginX ?? 1) == 0 && ($0.frameOriginY ?? 1) == 0 }
            ?? allDisplays.first

        let required: [DisplaySignature] = primarySig.map { [$0] } ?? []
        let optional: [DisplaySignature] = primarySig.map { prim in
            allDisplays.filter { $0 != prim }
        } ?? []

        let preferredTopology: TopologyDescriptor? = primarySig.map { prim in
            let placements = allDisplays.map { sig in
                DisplayPlacement(
                    displaySignature: sig,
                    role: SnapshotManager.deriveRole(for: sig, relativeTo: prim)
                )
            }
            return TopologyDescriptor(primaryRawID: primaryRawID, arrangement: placements)
        }

        let hasSidecar = allDisplays.contains { $0.isPhysical == false }

        let profile = WorkspaceProfile(
            name: name,
            snapshotID: snapshot.id,
            requiredDisplays: required,
            optionalDisplays: optional,
            preferredTopology: preferredTopology,
            displayCount: allDisplays.count,
            sidecarRelevant: hasSidecar ? true : nil
        )
        print("[Snapshot] Profile '\(name)': required=\(required.count) optional=\(optional.count) display(s)")
        return profile
    }

    func saveProfile(_ profile: WorkspaceProfile) throws {
        let dir = profilesDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(profileFileName(for: profile))
        let data = try JSONEncoder().encode(profile)
        try data.write(to: url, options: .atomicWrite)
        print("[Snapshot] Profile saved: \(url.lastPathComponent)")
    }

    func loadProfile(from url: URL) throws -> WorkspaceProfile {
        let data = try Data(contentsOf: url)
        let profile = try JSONDecoder().decode(WorkspaceProfile.self, from: data)
        print("[Snapshot] Profile loaded: \(url.lastPathComponent)")
        return profile
    }

    func listSavedProfiles() -> [URL] {
        let dir = profilesDirectory()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else { return [] }
        return entries
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // center 기반 방향 분류 — Cocoa 좌표계 (y-up, primary origin 0,0)
    private static func deriveRole(for sig: DisplaySignature, relativeTo primary: DisplaySignature) -> DisplayRole {
        if let sRaw = sig.rawID, let pRaw = primary.rawID, sRaw == pRaw { return .primary }
        let sx = (sig.frameOriginX ?? 0) + (sig.widthPts ?? 0) / 2
        let sy = (sig.frameOriginY ?? 0) + (sig.heightPts ?? 0) / 2
        let px = (primary.frameOriginX ?? 0) + (primary.widthPts ?? 0) / 2
        let py = (primary.frameOriginY ?? 0) + (primary.heightPts ?? 0) / 2
        let dx = sx - px
        let dy = sy - py
        guard abs(dx) > 1 || abs(dy) > 1 else { return .primary }
        if abs(dx) >= abs(dy) { return dx > 0 ? .rightOf : .leftOf }
        return dy > 0 ? .above : .below
    }

    private func profilesDirectory() -> URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Notch_Management/Profiles", isDirectory: true)
    }

    private func profileFileName(for profile: WorkspaceProfile) -> String {
        "profile_\(profile.id.uuidString).json"
    }

    // MARK: - Display Topology Capture

    private func captureDisplayTopology() -> DisplayTopologySnapshot {
        let screens = NSScreen.screens
        let primary = screens.first(where: { $0.frame.minX == 0 && $0.frame.minY == 0 })
        let signatures = screens.map(\.displaySignature)
        let primaryRawID = primary?.screenNumber
        for sig in signatures {
            print("[Snapshot] Display: '\(sig.name ?? "?")' rawID=\(sig.rawID.map(String.init) ?? "nil") uuid=\(sig.uuid?.prefix(8) ?? "nil")… \(Int(sig.widthPts ?? 0))×\(Int(sig.heightPts ?? 0))@\(sig.scaleFactor ?? 1)x origin=(\(Int(sig.frameOriginX ?? 0)),\(Int(sig.frameOriginY ?? 0)))")
        }
        return DisplayTopologySnapshot(displays: signatures, primaryRawID: primaryRawID, capturedAt: Date())
    }

    // MARK: - File System Helpers

    private func snapshotsDirectory() -> URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Notch_Management/Snapshots", isDirectory: true)
    }

    private func fileName(for date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "snapshot_\(fmt.string(from: date)).json"
    }
}
