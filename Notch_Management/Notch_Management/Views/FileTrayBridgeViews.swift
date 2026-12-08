import SwiftUI
import AppKit

// MARK: - File Tray × NotchBridge
//
// 기존 File Tray의 보조 요소만 둔다: 하단 기기 상태 칩(+기기 관리 팝오버), 수신 승인 카드, 전송 진행 줄.
// 별도 탭·보관함은 만들지 않는다. 드롭은 지금처럼 보관만 하고, Galaxy 전송은 선택 후 "보내기"로만 시작한다.

// MARK: 상태 칩 + 기기 관리

struct BridgeStatusChip: View {
    @ObservedObject var bridge: NotchBridgeController
    @State private var showDevices = false

    var body: some View {
        Button { showDevices.toggle() } label: {
            HStack(spacing: DS.Spacing.xxs) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Text(label)
                    .lineLimit(1)
            }
            .font(DS.Typography.labelMicro)
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, DS.Spacing.xxs)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(GlassNavChipStyle(isSelected: false))
        .help("NotchBridge — Galaxy·Windows 기기 관리")
        .accessibilityLabel("NotchBridge: \(label)")
        .popover(isPresented: $showDevices, arrowEdge: .top) {
            BridgeDevicesPopover(bridge: bridge)
        }
    }

    private var onlineTrusted: Int {
        let remote = bridge.remote.onlineFingerprints
        return bridge.snapshot.devices.filter { $0.isTrusted && ($0.isOnline() || remote.contains($0.id)) }.count
    }

    /// 시작 실패(키체인 등)는 엔진 상태가 `.stopped`로 남으므로 컨트롤러의 `startFailed`도 본다.
    private var failed: Bool {
        if bridge.startFailed { return true }
        if case .failed = bridge.snapshot.status { return true }
        return false
    }

    private var symbol: String {
        guard bridge.isEnabled else { return "iphone.slash" }
        if failed { return "exclamationmark.triangle" }
        return onlineTrusted > 0 ? "iphone.radiowaves.left.and.right" : "iphone"
    }

    private var tint: Color {
        guard bridge.isEnabled else { return DS.Color.tertiary }
        if failed { return DS.Color.warning }
        return onlineTrusted > 0 ? DS.Color.success : DS.Color.secondary
    }

    private var label: String {
        guard bridge.isEnabled else { return "NotchBridge 꺼짐" }
        if bridge.isStarting { return "연결 준비 중" }
        if failed { return "연결 오류" }
        switch bridge.snapshot.status {
        case .failed: return "연결 오류"
        case .stopped: return "NotchBridge"
        case .running: return onlineTrusted > 0 ? "기기 \(onlineTrusted)대 연결" : "기기 찾는 중"
        }
    }
}

struct BridgeDevicesPopover: View {
    @ObservedObject var bridge: NotchBridgeController
    @State private var host = ""
    @State private var port = "\(BridgeProtocol.defaultPort)"
    @State private var isAdding = false
    @State private var showReleaseNotes = false

    var body: some View {
        // 릴리스 노트는 같은 팝오버 안에 펼친다(노치 패널의 팝오버 위에 팝오버를 겹치지 않는다).
        if showReleaseNotes {
            ReleaseNotesView(onClose: { showReleaseNotes = false }, compact: true)
        } else {
            devicesContent
        }
    }

    private var devicesContent: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Toggle(isOn: Binding(get: { bridge.isEnabled }, set: { bridge.setEnabled($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NotchBridge (Galaxy · Windows)")
                        .font(DS.Typography.labelSmall.weight(.semibold))
                    // 이 Mac의 NotchBridge 버전·빌드(v0.1.3 B5) — Windows·Galaxy 화면의 "v0.1.3 (Build N)"과 같은 표기.
                    // B6: 눈에 띄게, 누르면 이 빌드의 릴리스 노트(개발 사항).
                    Button { showReleaseNotes = true } label: {
                        Text("v\(ReleaseNotesSource.bundleVersion) (Build \(ReleaseNotesSource.bundleBuild)) · 릴리스 노트")
                            .font(DS.Typography.caption.weight(.semibold))
                            .foregroundStyle(DS.Color.accent)
                    }
                    .buttonStyle(.plain)
                    .help("이 빌드의 릴리스 노트를 봅니다")
                    Text(statusText)
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.secondary)
                }
            }
            .toggleStyle(.switch)

            if let error = bridge.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if case .running = bridge.snapshot.status {
                Divider()
                HStack {
                    Text("기기")
                        .font(DS.Typography.captionSemibold)
                        .foregroundStyle(DS.Color.secondary)
                    Spacer()
                    Button { bridge.refresh() } label: { Label("새로고침", systemImage: "arrow.clockwise") }
                        .font(DS.Typography.caption)
                        .buttonStyle(.plain)
                        .help("같은 Wi-Fi의 기기에 이 Mac을 다시 알립니다")
                }
                if bridge.snapshot.devices.isEmpty {
                    Text("아직 찾은 기기가 없습니다. Galaxy에서 NotchBridge 수신을 켜거나 아래에 IP를 입력하세요.")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(bridge.snapshot.devices) { device in
                        BridgeDeviceRow(device: device, bridge: bridge)
                    }
                }

                Divider()
                Text("IP로 직접 연결 (멀티캐스트가 막힌 Wi-Fi)")
                    .font(DS.Typography.captionSemibold)
                    .foregroundStyle(DS.Color.secondary)
                HStack(spacing: DS.Spacing.xs) {
                    TextField("192.168.0.10", text: $host)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("기기 IP 주소")
                    TextField("포트", text: $port)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                        .accessibilityLabel("포트")
                    Button(isAdding ? "연결 중…" : "연결") { addDevice() }
                        .disabled(host.isEmpty || Int(port) == nil || isAdding)
                }
                Text("처음 연결할 때 이 Mac과 Galaxy 화면의 지문 코드가 같은지 확인한 뒤 신뢰하세요.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()
                // 연결 파일(같은 네트워크·케이블) — 원격 구역 밖(v0.1.3 B13 개선)
                BridgeWindowsConnectSection(remote: bridge.remote, localAlias: bridge.snapshot.localAlias)
                Divider()
                BridgeRemoteSection(remote: bridge.remote)
            }
        }
        .padding(DS.Spacing.l)
        .frame(width: 384)
    }

    private var statusText: String {
        guard bridge.isEnabled else { return "꺼짐 · LAN 포트를 열지 않습니다" }
        if bridge.isStarting { return "준비 중…" }
        if bridge.startFailed { return "시작하지 못했습니다 · 아래 안내를 확인하세요" }
        switch bridge.snapshot.status {
        case .running(let port, let discovery):
            let code = BridgeFingerprint.shortCode(bridge.snapshot.localFingerprint)
            return "이 Mac 지문 \(code) · 포트 \(port)" + (discovery ? "" : " · 자동 탐색 꺼짐")
        case .failed(let code): return code.message
        case .stopped: return "중지됨"
        }
    }

    private func addDevice() {
        guard let portNumber = Int(port) else { return }
        isAdding = true
        Task {
            _ = await bridge.addDevice(host: host, port: portNumber)
            isAdding = false
        }
    }
}

struct BridgeDeviceRow: View {
    let device: BridgeDevice
    @ObservedObject var bridge: NotchBridgeController
    @ObservedObject private var remote: NotchBridgeRemoteController
    @State private var editing = false
    @State private var draft = ""

    init(device: BridgeDevice, bridge: NotchBridgeController) {
        self.device = device
        self.bridge = bridge
        self.remote = bridge.remote
    }

    private var remoteStatus: BridgeRemotePeerStatus? { remote.status(for: device.fingerprint) }
    private var reachable: Bool { BridgeDevicePresentation.isReachable(device: device, remote: remoteStatus) }
    /// 케이블은 꽂혔지만 아직 응답이 없다(2차 수리) — 온라인이 아니다.
    private var checking: Bool { !reachable && device.link == .checking && !device.isRevoked }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.s) {
                Circle()
                    .fill(reachable ? DS.Color.success : checking ? DS.Color.warning : DS.Color.tertiary.opacity(0.5))
                    .frame(width: 7, height: 7)
                    .accessibilityLabel(reachable ? (device.link?.isVerified == true ? "케이블 연결됨" : "온라인") : checking ? "케이블 확인 중" : "오프라인")
                Image(systemName: BridgeDevicePresentation.symbol(for: device))
                    .foregroundStyle(DS.Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(bridge.displayName(for: device))
                        .font(DS.Typography.labelMicro.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(bridge.displayName(for: device))
                    if let detail = Self.detailLine(device: device, hasAlias: bridge.alias(for: device) != nil) {
                        Text(detail)
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Color.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help(detail)
                    }
                    Text(Self.stateLine(device: device, reachable: reachable))
                        .font(DS.Typography.caption)
                        .foregroundStyle(device.isTrusted ? DS.Color.secondary : DS.Color.warning)
                        .lineLimit(1)
                        .help(device.address.isEmpty ? "" : "주소 \(device.address):\(device.port)")
                    Text(BridgeDevicePresentation.pathLine(device: device, remote: remoteStatus))
                        .font(DS.Typography.caption)
                        .foregroundStyle(device.isRevoked ? DS.Color.warning : DS.Color.tertiary)
                        .lineLimit(1)
                        .help(remoteStatus?.detail ?? "")
                }
                Spacer(minLength: DS.Spacing.xs)
                if device.isTrusted {
                    Button {
                        draft = bridge.alias(for: device) ?? ""
                        editing.toggle()
                    } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain)
                        .help("이 기기의 별칭 편집")
                        .accessibilityLabel("별칭 편집")
                    Button("신뢰 해제") { bridge.untrust(device) }
                        .font(DS.Typography.caption)
                        .help("이 기기와의 신뢰를 해제합니다(별칭도 지웁니다). 다시 연결하면 지문을 다시 확인합니다.")
                } else if device.isRevoked {
                    Button("다시 신뢰") { bridge.trust(device) }
                        .font(DS.Typography.caption)
                        .help("신뢰를 해제한 기기입니다. 지문 코드를 다시 확인한 뒤에만 다시 신뢰하세요(원격 연결은 코드로 다시 등록).")
                } else {
                    Button("신뢰") { bridge.trust(device) }
                        .font(DS.Typography.caption)
                        .help("지문 코드가 상대 기기 화면과 같을 때만 신뢰하세요")
                }
            }
            if editing && device.isTrusted { aliasEditor }
            // 작업 공간(v0.1.4 B1) — 신뢰한 휴대폰·태블릿에만.
            if device.isTrusted && device.deviceType == .mobile { BridgeWorkspaceRow(device: device, bridge: bridge) }
        }
    }

    private var aliasEditor: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack(spacing: DS.Spacing.xs) {
                TextField("별칭 (예: S25 Ultra)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                    .accessibilityLabel("기기 별칭")
                Button("저장", action: save)
                    .keyboardShortcut(.defaultAction)
                if bridge.alias(for: device) != nil {
                    Button("초기화") {
                        bridge.setAlias(nil, for: device)
                        editing = false
                    }
                    .help("원래 이름(\(device.alias))으로 되돌립니다")
                }
                Button("취소") { editing = false }
            }
            .font(DS.Typography.caption)
            Text("최대 \(NotchBridgeController.maxAliasLength)자 · 이 Mac에만 저장되며 기기 인증서(지문)에 묶입니다. IP가 바뀌어도 유지됩니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 26)
    }

    private func save() {
        bridge.setAlias(draft, for: device)
        editing = false
    }

    /// 원래 이름(별칭이 있을 때)·모델 — 둘 다 없으면 줄을 두지 않는다. 지문은 다음 줄에 따로 둔다(잘리지 않게).
    static func detailLine(device: BridgeDevice, hasAlias: Bool) -> String? {
        var parts: [String] = []
        if hasAlias { parts.append("원래 이름 \(device.alias)") }
        if let model = device.deviceModel, !model.isEmpty { parts.append(model) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 지문 · 연결 · 신뢰 — 짧아서 잘리지 않는다(주소는 도움말).
    /// `reachable`: 원격 연결까지 포함한 도달 여부(없으면 LAN 기준). 해제한 기기는 "신뢰 해제됨"으로 한 번만 보인다.
    /// 케이블로 지금 이어진 기기는 "케이블 연결됨"으로 무선(온라인)과 구분한다(v0.1.3 B13 실기 수리).
    static func stateLine(device: BridgeDevice, reachable: Bool? = nil, now: Date = Date()) -> String {
        let online = reachable ?? device.isOnline(now: now)
        let state: String
        switch (device.isRevoked ? nil : device.link, online) {
        case (.usb?, _), (.cable?, _): state = "케이블 연결됨"
        case (_, true): state = "온라인"
        case (.checking?, false): state = "케이블 확인 중"
        default: state = "오프라인"
        }
        let trust = device.isTrusted ? "신뢰함" : device.isRevoked ? "신뢰 해제됨" : "신뢰 안 함"
        return "지문 \(BridgeFingerprint.shortCode(device.fingerprint)) · \(state) · \(trust)"
    }
}

// MARK: 수신 승인 카드

struct BridgeIncomingCard: View {
    let request: BridgeIncomingRequest
    @ObservedObject var bridge: NotchBridgeController

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack(spacing: DS.Spacing.s) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(DS.Typography.labelLarge)
                    .foregroundStyle(DS.Color.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(bridge.displayName(fingerprint: request.senderFingerprint, original: request.senderAlias))에서 \(Self.headline(request))")
                        .font(DS.Typography.labelSmall.weight(.semibold))
                        .lineLimit(2)
                    ForEach(Array(Self.detailLines(request).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if !request.isTrusted {
                Label("처음 보는 기기입니다 · 지문 \(BridgeFingerprint.shortCode(request.senderFingerprint)) — 보낸 기기 화면의 코드와 같은지 확인하세요",
                      systemImage: "exclamationmark.shield")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Spacing.s) {
                Spacer()
                Button("거부") { bridge.resolveIncoming(.reject) }
                    .keyboardShortcut(.cancelAction)
                if request.isTrusted {
                    Button("받기") { bridge.resolveIncoming(.acceptOnce) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("이번만 받기") { bridge.resolveIncoming(.acceptOnce) }
                    Button("신뢰하고 받기") { bridge.resolveIncoming(.trustAndAccept) }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .font(DS.Typography.labelMicro)
        }
        .padding(DS.Spacing.m)
        .glassSurface(cornerRadius: GlassSurfaceLevel.card.cornerRadius)
        .padding(.horizontal, DS.Spacing.l)
        .padding(.top, DS.Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("파일 수신 요청")
    }

    /// "파일 3개를 보내려고 합니다" / 폴더가 있으면 "폴더 1개(파일 148개)를 보내려고 합니다".
    static func headline(_ request: BridgeIncomingRequest) -> String {
        guard !request.folders.isEmpty else { return "파일 \(request.files.count)개를 보내려고 합니다" }
        let loose = request.looseFiles.count
        return "폴더 \(request.folders.count)개(파일 \(request.folderFileIDs.count)개)" + (loose > 0 ? "와 파일 \(loose)개" : "") + "를 보내려고 합니다"
    }

    /// 폴더는 묶어서 "폴더 Project_Package · 파일 148개 · 2.3 GB"(최대 2줄), 낱개 파일은 크기 · 이름.
    static func detailLines(_ request: BridgeIncomingRequest) -> [String] {
        let loose = request.looseFiles
        func names(_ files: [BridgeFileDTO]) -> String {
            let head = files.prefix(2).map(\.fileName).joined(separator: ", ")
            return files.count > 2 ? "\(head) 외 \(files.count - 2)개" : head
        }
        guard !request.folders.isEmpty else {
            return [ByteCountFormatter.string(fromByteCount: request.totalBytes, countStyle: .file) + " · " + names(loose)]
        }
        var lines = request.folders.prefix(2).map(\.summary)
        if request.folders.count > 2 { lines.append("외 폴더 \(request.folders.count - 2)개") }
        if !loose.isEmpty {
            let bytes = loose.reduce(Int64(0)) { $0 + $1.size }
            lines.append("파일 \(loose.count)개 · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " · " + names(loose))
        }
        return lines
    }
}

// MARK: 전송 진행 줄

struct BridgeTransferStrip: View {
    @ObservedObject var bridge: NotchBridgeController

    /// 한 번에 보이는 줄 수 — 패널 높이가 고정이라 더 쌓이면 파일 목록이 가려진다(B2 GUI에서 3줄일 때 목록 1줄).
    static let maxRows = 2

    /// 진행 중·실패 항목, 그리고 끝난 지 30초가 안 된 항목. 진행 중 → 실패 → 끝난 순서로 앞에 둔다.
    /// 폴더 안내(구조 없이 보냄·건너뛴 항목)가 있는 완료 기록은 사용자가 닫을 때까지 남긴다 — 조용히 "완료"로 사라지지 않게(v0.1.3 B4).
    static func visibleRecords(_ transfers: [BridgeTransferRecord], now: Date = Date()) -> [BridgeTransferRecord] {
        let shown = transfers.filter { record in
            switch record.state {
            case .completed where record.folderNote != nil: return true
            case .completed, .cancelled: return now.timeIntervalSince(record.updatedAt) < 30
            default: return true
            }
        }
        func rank(_ r: BridgeTransferRecord) -> Int { r.state.isActive ? 0 : (r.state == .failed ? 1 : 2) }
        return shown.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    var body: some View {
        let all = Self.visibleRecords(bridge.snapshot.transfers)
        let records = Array(all.prefix(Self.maxRows))
        if !records.isEmpty {
            VStack(spacing: DS.Spacing.xxs) {
                ForEach(records) { record in
                    BridgeTransferRow(record: record, bridge: bridge)
                }
                if all.count > records.count {
                    Text("전송 \(all.count - records.count)건 더 — 기록에서 볼 수 있습니다")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DS.Spacing.m)
                }
            }
            .padding(.horizontal, DS.Spacing.l)
            .padding(.top, DS.Spacing.xs)
            .animation(DS.Animation.contentFade, value: records.map(\.state))
        }
    }
}

struct BridgeTransferRow: View {
    let record: BridgeTransferRecord
    @ObservedObject var bridge: NotchBridgeController

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: icon)
                .foregroundStyle(iconTint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Spacing.xxs) {
                    Text(fileTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(targetTitle)
                        .lineLimit(1)
                        .fixedSize()
                }
                .font(DS.Typography.labelMicro.weight(.medium))
                if record.state == .transferring {
                    ProgressView(value: record.progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
                Text(subtitle)
                    .font(DS.Typography.caption)
                    .foregroundStyle(record.state == .failed ? DS.Color.warning : DS.Color.tertiary)
                    .lineLimit(2)
            }
            Spacer()
            if record.state.isActive {
                Button { bridge.cancel(record.id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.plain)
                    .help("전송 취소")
                    .accessibilityLabel("전송 취소")
            } else {
                if record.state == .failed && record.direction == .outgoing {
                    Button { bridge.retry(record.id) } label: { Label("다시 시도", systemImage: "arrow.clockwise") }
                        .font(DS.Typography.caption)
                        .buttonStyle(.plain)
                }
                if record.state.isTerminal || record.state == .failed {
                    // 실패한 전송도 사용자가 닫을 수 있어야 한다 — 닫지 못하면 트레이 목록을 가린다.
                    Button { bridge.dismiss(record.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .help("이 기록 닫기")
                        .accessibilityLabel("이 기록 닫기")
                }
            }
        }
        .font(DS.Typography.labelMicro)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.xs)
        .glassSurface(cornerRadius: GlassSurfaceLevel.overlay.cornerRadius)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch record.state {
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .cancelled: return "xmark.circle"
        default: return record.direction == .outgoing ? "arrow.up.circle" : "arrow.down.circle"
        }
    }

    private var iconTint: Color {
        switch record.state {
        case .completed: return DS.Color.success
        case .failed: return DS.Color.warning
        default: return DS.Color.secondary
        }
    }

    /// 폴더는 한 항목으로 묶어 보인다(v0.1.3 B4) — "폴더 Project_Package · 파일 148개 · 2.3 GB".
    private var fileTitle: String {
        if let folder = record.folderTitle { return folder }
        return record.files.count == 1 ? (record.files.first?.fileName ?? "") : "파일 \(record.files.count)개"
    }

    private var targetTitle: String {
        let peer = BridgeSendState.shortName(bridge.displayName(fingerprint: record.peerFingerprint, original: record.peerAlias))
        return record.direction == .outgoing ? "→ \(peer)" : "← \(peer)"
    }

    private var subtitle: String {
        if record.state == .failed, let notice = record.notice { return notice }
        if let code = record.errorCode, record.state == .failed || record.state == .cancelled {
            return record.state == .failed ? "\(code.message) — \(code.recovery)" : code.message
        }
        // 폴더: 구조 없이 보냈거나 건너뛴 항목이 있으면 "완료"만 보이지 않게 함께 적는다.
        if let note = record.folderNote, record.state == .completed || record.state == .transferring || record.state == .waitingForApproval {
            return baseSubtitle + " · " + note
        }
        return baseSubtitle
    }

    private var baseSubtitle: String {
        switch record.state {
        case .ready, .queued: return "대기 중"
        case .waitingForDevice: return "기기 확인 · SHA-256 계산 중"
        case .waitingForApproval:
            return record.direction == .outgoing ? "상대 기기에서 수락을 기다리는 중" : "수락을 기다리는 중"
        case .transferring:
            return "\(Int(record.progress * 100))% · " + ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file)
        case .verifying: return "SHA-256 검증 중"
        case .completed: return record.direction == .outgoing ? "보냈습니다 · SHA-256 확인됨" : "받았습니다 · 파일 트레이에 추가됨"
        case .failed: return "실패"
        case .cancelled: return "취소됨"
        }
    }
}
