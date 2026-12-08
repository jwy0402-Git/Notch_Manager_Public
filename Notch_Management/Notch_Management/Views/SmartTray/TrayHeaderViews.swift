import SwiftUI
import AppKit
import QuickLookThumbnailing

// MARK: - Smart Transfer Shelf — File Tray 머리 줄
//
// [수신함 | 기록] 전환 + (수신함) Galaxy로 보내기 / (기록) 검색·기간·관리.
// 보내기는 선택 바 안의 작은 글자 버튼이 아니라 머리 줄 오른쪽의 고정된 주 버튼이다(사용자 요청 — 더 구분되고 누르기 쉽게).
// 전송은 여전히 이 명시적 동작으로만 시작한다(드롭만으로는 보내지 않는다).

enum TrayMode: String, CaseIterable, Hashable {
    case inbox, collections, history
    /// Smart Backup(v0.1.3 B7) — 선반 안의 백업 영역(전체 흐름은 독립 창).
    case backup

    var label: String {
        switch self {
        case .inbox: return "수신함"
        case .collections: return "모음"
        case .history: return "기록"
        case .backup: return "백업"
        }
    }
}

/// 수신함 보기(수리 2차) — 미정리(기본): 숨기지 않은 파일 · 숨긴 항목 · 전체.
enum InboxFilter: String, CaseIterable, Hashable {
    case pending, hidden, all

    var label: String {
        switch self {
        case .pending: return "미정리"
        case .hidden: return "숨긴 항목"
        case .all: return "전체"
        }
    }
}

/// 파일 출처 보기(v0.1.3 B6) — 선반(직접 올린·보낼 파일)과 NotchBridge로 받은 파일을 나눠 본다. 정리 상태 보기(`InboxFilter`)보다 먼저 적용한다.
enum TraySourceScope: String, CaseIterable, Hashable {
    case all, shelf, received

    var label: String {
        switch self {
        case .all: return "전체"
        case .shelf: return "선반"
        case .received: return "받은 파일"
        }
    }

    /// 판정은 `TrayLayout.isReceived` 하나만 쓴다(받은 파일 폴더 안 · 또는 이전 빌드 수신 표시).
    func includes(_ item: FileTrayItem, root: URL) -> Bool {
        switch self {
        case .all: return true
        case .received: return TrayLayout.isReceived(item.url, root: root, origin: item.origin)
        case .shelf: return !TrayLayout.isReceived(item.url, root: root, origin: item.origin)
        }
    }
}

/// 목록 선택 규칙 — Shift-클릭은 기준 행부터 범위를 더한다(기존 선택 유지). 화면과 분리해 테스트한다.
enum TraySelection {
    static func range<ID: Hashable>(ids: [ID], from anchor: Int, to target: Int) -> Set<ID> {
        guard !ids.isEmpty else { return [] }
        let lo = max(0, min(anchor, target)), hi = min(ids.count - 1, max(anchor, target))
        guard lo <= hi else { return [] }
        return Set(ids[lo...hi])
    }
}

/// 보내기 버튼의 판단 — 대상 기기(온라인 먼저), 활성 여부, 안내 표시. 화면과 분리해 테스트한다.
struct BridgeSendState: Equatable {
    var primary: BridgeDevice?
    var others: [BridgeDevice]
    var enabled: Bool
    /// Bridge는 켜져 있지만 신뢰한 기기가 없을 때 안내를 보인다.
    var showsNoDeviceHint: Bool

    static func resolve(running: Bool, trusted: [BridgeDevice], selectionCount: Int, now: Date = Date()) -> BridgeSendState {
        guard running else { return BridgeSendState(primary: nil, others: [], enabled: false, showsNoDeviceHint: false) }
        let ordered = NotchBridgeController.orderedForSending(trusted, now: now)
        return BridgeSendState(primary: ordered.first, others: Array(ordered.dropFirst()),
                               enabled: !ordered.isEmpty && selectionCount > 0, showsNoDeviceHint: ordered.isEmpty)
    }

    /// 보이는 이름(사용자 별칭 반영)이 같은 기기가 둘이면 지문 앞 4자로 구분한다(신뢰는 이름이 아니라 지문 기준).
    static func name(of device: BridgeDevice, among devices: [BridgeDevice],
                     displayName: (BridgeDevice) -> String = { $0.alias }) -> String {
        let name = displayName(device)
        return devices.filter { displayName($0) == name }.count > 1 ? "\(name) (\(device.fingerprint.prefix(4)))" : name
    }

    /// 버튼에 보일 이름 — 글자 수로 줄인다(글꼴과 무관하게 결정적). 전체 이름은 도움말에 있다.
    static let buttonNameLimit = 16

    static func shortName(_ name: String, limit: Int = buttonNameLimit) -> String {
        name.count > limit ? String(name.prefix(limit - 1)) + "…" : name
    }

    /// 긴 별칭은 버튼에서 줄이고, 전체 이름·원래 이름은 도움말로 보인다.
    static func helpText(name: String, original: String, selectionCount: Int) -> String {
        let target = name == original ? name : "\(name) (원래 이름: \(original))"
        return selectionCount == 0 ? "\(target) — 보낼 파일을 목록에서 선택하세요" : "\(target)로 \(selectionCount)개 보내기"
    }
}

/// Mac → Galaxy 보내기 — 신뢰한 기기가 있을 때 항상 같은 자리에 보인다. 선택이 없으면 흐리게 두고 안내한다.
struct BridgeSendButton: View {
    @ObservedObject var bridge: NotchBridgeController
    let selectedURLs: [URL]

    private var state: BridgeSendState {
        let running: Bool = { if case .running = bridge.snapshot.status { return true } else { return false } }()
        return .resolve(running: running, trusted: bridge.snapshot.devices, selectionCount: selectedURLs.count)
    }

    private var devices: [BridgeDevice] { state.primary.map { [$0] + state.others } ?? [] }

    var body: some View {
        let state = self.state
        if let primary = state.primary {
            HStack(spacing: 1) {
                Button { send(to: primary) } label: { label(for: primary) }
                    .buttonStyle(BridgeSendButtonStyle(enabled: state.enabled, trailingFlat: !state.others.isEmpty))
                    .disabled(!state.enabled)
                    .help(BridgeSendState.helpText(name: name(of: primary), original: primary.alias, selectionCount: selectedURLs.count))
                    .accessibilityLabel("\(name(of: primary))로 보내기")
                    .accessibilityValue(selectedURLs.isEmpty ? "선택한 파일 없음" : "\(selectedURLs.count)개 선택")
                if !state.others.isEmpty {
                    Menu {
                        ForEach(devices) { device in
                            Button("\(name(of: device))로 보내기") { send(to: device) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(DS.Typography.captionSemibold)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 26, height: 30)
                    .background(BridgeSendButtonStyle.fill(enabled: state.enabled).clipShape(TrailingCapsule()))
                    .disabled(!state.enabled)
                    .help("다른 기기로 보내기")
                }
            }
        } else if state.showsNoDeviceHint {
            Label("신뢰한 기기 없음", systemImage: "iphone.slash")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .help("아래 기기 버튼에서 Galaxy를 추가하고 신뢰하면 여기서 보낼 수 있습니다")
        }
    }

    private func label(for device: BridgeDevice) -> some View {
        HStack(spacing: DS.Spacing.xs) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "paperplane.fill")
                    .font(DS.Typography.captionSemibold)
                Circle()
                    .fill(device.isOnline(now: Date()) ? DS.Color.success : DS.Color.tertiary)
                    .frame(width: 5, height: 5)
                    .offset(x: 3, y: 2)
            }
            Text("\(BridgeSendState.shortName(name(of: device)))로 보내기")
                .font(DS.Typography.captionSemibold)
                .lineLimit(1)
            if !selectedURLs.isEmpty {
                Text("\(selectedURLs.count)")
                    .font(DS.Typography.captionSemibold)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.white.opacity(0.25)))
            }
        }
    }

    private func name(of device: BridgeDevice) -> String {
        BridgeSendState.name(of: device, among: devices, displayName: bridge.displayName(for:))
    }

    private func send(to device: BridgeDevice) {
        guard !selectedURLs.isEmpty else { return }
        bridge.send(selectedURLs, to: device)
    }
}

struct BridgeSendButtonStyle: ButtonStyle {
    let enabled: Bool
    var trailingFlat = false

    static func fill(enabled: Bool) -> some View {
        Group {
            if enabled {
                LinearGradient(colors: [DS.Color.accent, DS.Color.accent.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            } else {
                DS.Color.surfaceSelected
            }
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        SendBody(configuration: configuration, enabled: enabled, trailingFlat: trailingFlat)
    }

    private struct SendBody: View {
        let configuration: ButtonStyleConfiguration
        let enabled: Bool
        let trailingFlat: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(enabled ? Color.white : DS.Color.tertiary)
                .padding(.horizontal, DS.Spacing.m)
                .frame(height: 30)
                .background(
                    BridgeSendButtonStyle.fill(enabled: enabled)
                        .brightness(enabled && hovering ? 0.06 : 0)
                        .clipShape(trailingFlat ? AnyShape(LeadingCapsule()) : AnyShape(Capsule(style: .continuous)))
                )
                .shadow(color: .black.opacity(enabled ? 0.22 : 0), radius: 3, y: 1)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// 왼쪽만 둥근 캡슐(기기 선택 메뉴와 붙을 때).
struct LeadingCapsule: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.height / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.midY), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

struct TrailingCapsule: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.height / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.midY), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// macOS 12에는 AnyShape가 없어(13+) 직접 둔다.
struct AnyShape: Shape {
    private let make: (CGRect) -> Path
    init<S: Shape>(_ shape: S) { make = { shape.path(in: $0) } }
    func path(in rect: CGRect) -> Path { make(rect) }
}

// MARK: - 검색 캡슐 (Text Memory와 같은 모양)

struct TraySearchField: View {
    @Binding var text: String
    let placeholder: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: DS.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.primary)
                .focused($focused)
                .accessibilityLabel("송수신 기록 검색")
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .font(DS.Typography.labelMicro)
                            .foregroundStyle(DS.Color.secondary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                }
                .buttonStyle(.plain)
                .help("검색어 지우기")
            }
        }
        .padding(.horizontal, DS.Spacing.m)
        .frame(height: 30)
        .glassFloating(in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(DS.Color.accent.opacity(focused ? 0.7 : 0), lineWidth: 1))
    }
}

// MARK: - 지연 썸네일 (Quick Look)

/// 이미지·PDF·MP4/MOV·지원되는 문서는 Quick Look 썸네일, 그 밖(MKV 포함, 실패 시)은 Finder 아이콘.
/// 보이는 행만 요청하고 파일 전체를 메모리에 올리지 않는다(Quick Look이 스트리밍으로 만든다).
struct TrayThumbnail: View {
    let url: URL
    var size: CGFloat = 28
    @State private var image: NSImage?

    var body: some View {
        // 수리 2차: 파일이 없으면 빈 아이콘(Ghost처럼 보임) 대신 "파일 없음". 존재 여부는 그릴 때마다 다시 본다 —
        // 이동 도중 한 번 "없음"으로 판정한 뒤 같은 경로에 파일이 돌아와도 경고가 남던 결함(GUI QA) 방지.
        let missing = !FileManager.default.fileExists(atPath: url.path)
        Group {
            if let image, !missing {
                Image(nsImage: image).resizable().scaledToFill()
            } else if missing {
                Image(systemName: "exclamationmark.triangle").resizable().scaledToFit().padding(size * 0.22)
                    .foregroundStyle(DS.Color.warning)
                    .accessibilityLabel("파일 없음")
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.thumb, style: .continuous))
        .task(id: "\(url.path)|\(missing)") {
            image = nil
            guard !missing else { return }
            TrayThumbnailCache.shared.thumbnail(for: url, size: size) { image = $0 }
        }
    }
}

@MainActor
final class TrayThumbnailCache {
    static let shared = TrayThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private static let previewable: Set<ArchiveFileKind> = [.photo, .video, .document]

    func thumbnail(for url: URL, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let ext = url.pathExtension.lowercased()
        guard Self.previewable.contains(ArchiveFileKind.of(ext: ext)), ext != "mkv" else { return }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(modified)|\(Int(size))"
        if let cached = cache.object(forKey: key as NSString) { completion(cached); return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            guard let cgImage = representation?.cgImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let image = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
                    TrayThumbnailCache.shared.cache.setObject(image, forKey: key as NSString)
                    completion(image)
                }
            }
        }
    }
}
