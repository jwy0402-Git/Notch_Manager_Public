import SwiftUI

// MARK: - 기기 팝오버 · 원격(다른 네트워크) 구역 (v0.1.3 Build 1)
//
// 다른 네트워크의 Windows PC를 등록하는 곳. 서버 주소는 운영 주체가 정해질 때까지 비어 있다(원격 꺼짐).
// 등록: 이 Mac이 코드를 만들고 Windows의 NotchBridge에 입력 → 두 화면의 확인 코드가 같으면 양쪽에서 승인.
// IP·포트를 입력하지 않는다. 경로 표시는 실제 연결 경로만 쓴다(P2P 직접 / 암호화 중계) — 확인 전에는 Direct라 하지 않는다.

struct BridgeRemoteSection: View {
    @ObservedObject var remote: NotchBridgeRemoteController
    @State private var showServer = false
    @State private var url = ""
    @State private var accessKey = ""
    @State private var pin = ""
    @State private var joinCode = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("다른 네트워크 (원격)")
                    .font(DS.Typography.captionSemibold)
                    .foregroundStyle(DS.Color.secondary)
                Spacer()
                Button(showServer ? "닫기" : "서버") {
                    url = remote.serverURL
                    showServer.toggle()
                }
                .font(DS.Typography.caption)
                .buttonStyle(.plain)
                .help("원격 연결 서버(Signaling·중계) 주소")
            }
            Label(statusText, systemImage: statusSymbol)
                .font(DS.Typography.caption)
                .foregroundStyle(remote.signal == .connected ? DS.Color.success : DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if showServer { serverEditor }
            if remote.signal == .connected { pairingArea }
        }
    }

    private var statusText: String {
        if !remote.helperAvailable { return "원격 연결 구성요소가 이 빌드에 없습니다" }
        if !remote.isConfigured { return "원격 서버 미설정 — 같은 Wi-Fi 전송은 그대로 됩니다" }
        switch remote.signal {
        case .connected: return remote.turnAvailable ? "서버 연결됨 · P2P 우선, 막히면 암호화 중계" : "서버 연결됨 · P2P만(중계 없음)"
        case .connecting: return "서버에 연결 중…"
        case .offline: return "서버에 연결할 수 없음" + (remote.signalDetail.map { " — \($0)" } ?? "")
        case .disabled: return remote.signalDetail ?? "원격 꺼짐"
        }
    }

    private var statusSymbol: String {
        switch remote.signal {
        case .connected: return "network"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .offline: return "network.slash"
        case .disabled: return "network.slash"
        }
    }

    private var serverEditor: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            TextField("wss://relay.example.org/v1/signal", text: $url)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("원격 서버 주소")
            SecureField("접근 키(선택)", text: $accessKey)
                .textFieldStyle(.roundedBorder)
            TextField("자체 서명 인증서 SHA-256(선택)", text: $pin)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("저장") {
                    remote.configure(serverURL: url, accessKey: accessKey.isEmpty ? nil : accessKey, certSHA256: pin.isEmpty ? nil : pin)
                    showServer = false
                }
                .keyboardShortcut(.defaultAction)
                if remote.isConfigured {
                    Button("원격 끄기") {
                        remote.configure(serverURL: "", accessKey: nil, certSHA256: nil)
                        showServer = false
                    }
                }
            }
            Text("서버는 연결 정보만 중개합니다. 파일은 기기끼리 암호화된 P2P로 가고, 직접 연결이 안 될 때만 서버가 암호문을 중계합니다(서버는 내용을 볼 수 없음).")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(DS.Typography.caption)
    }

    @ViewBuilder private var pairingArea: some View {
        switch remote.pairing {
        case .idle:
            HStack(spacing: DS.Spacing.xs) {
                Button("등록 코드 만들기") { remote.pairStart() }
                    .help("Windows NotchBridge 창에 입력할 일회용 코드를 만듭니다(10분). Windows에서 만든 코드는 오른쪽 칸에 입력합니다")
                TextField("코드 입력", text: $joinCode)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .onSubmit { join() }
                Button("등록") { join() }
                    .disabled(joinCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .font(DS.Typography.caption)
        case .waiting:
            Label("서버와 주고받는 중…", systemImage: "hourglass")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.secondary)
        case .showCode(let code, let expiresAt):
            VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                Text(code)
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel("등록 코드 \(code)")
                Text("Windows NotchBridge 창 › 기기 › 코드로 등록에 입력하세요 · \(expiresAt.formatted(date: .omitted, time: .shortened))까지 한 번만 쓸 수 있습니다")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("취소") { remote.pairCancel() }
                    .font(DS.Typography.caption)
            }
        case .verify(let peer, let sas):
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("\(peer.alias) (\(platformName(peer.platform)) · 지문 \(BridgeFingerprint.shortCode(peer.fingerprint)))")
                    .font(DS.Typography.labelMicro.weight(.medium))
                HStack(spacing: DS.Spacing.xs) {
                    Text("확인 코드")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.secondary)
                    Text(sas)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                }
                Text("두 화면의 확인 코드가 같을 때만 승인하세요. 양쪽 모두 승인해야 등록됩니다.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("거부") { remote.pairDecide(false) }
                    Button("승인") { remote.pairDecide(true) }
                        .keyboardShortcut(.defaultAction)
                }
                .font(DS.Typography.caption)
            }
        case .done(let alias):
            HStack {
                Label("\(alias) 등록됨 — 다른 네트워크에서도 보낼 수 있습니다", systemImage: "checkmark.seal")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.success)
                Spacer()
                Button("확인") { remote.dismissPairing() }.font(DS.Typography.caption)
            }
        case .failed(let reason):
            HStack {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("확인") { remote.dismissPairing() }.font(DS.Typography.caption)
            }
        }
    }

    private func join() {
        let code = joinCode.trimmingCharacters(in: .whitespaces)
        guard !code.isEmpty else { return }
        remote.pairJoin(code)
        joinCode = ""
    }

    private func platformName(_ platform: String) -> String {
        switch platform {
        case "windows": return "Windows"
        case "macos": return "Mac"
        case "android": return "Android"
        default: return platform
        }
    }
}

// MARK: - Windows PC 연결 파일(v0.1.3 B13 개선 — 이전 "개인용 Windows 설치")
//
// 이전에는 버튼이 사전 설정만 만들고 "저장소에서 ./make_app.sh --windows-personal을 실행하라"고 안내했다(개발자만 쓸 수 있었다).
// 이제 연결 파일을 사용자가 고른 곳에 저장하고, PC의 NotchBridge가 "연결 파일 열기"로 불러오면 입력 없이 이 Mac에 등록을 요청한다.
// 같은 네트워크·케이블에서 쓰는 기능이라 "원격" 구역 밖에 둔다. 등록 요청 승인도 여기서 한다.

struct BridgeWindowsConnectSection: View {
    @ObservedObject var remote: NotchBridgeRemoteController
    let localAlias: String
    @State private var savedName: String?
    @State private var prepareError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if let request = remote.enrollmentRequest { enrollmentApproval(request) }
            windowsInstallerArea
        }
    }

    private func enrollmentApproval(_ request: WindowsEnrollmentRequest) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text("새 Windows PC 등록 요청")
                .font(DS.Typography.captionSemibold)
            Text("\(request.peer.alias) · 지문 \(BridgeFingerprint.shortCode(request.peer.fingerprint)) · \(request.transport == "lan" ? "같은 네트워크" : "다른 네트워크")")
                .font(DS.Typography.labelMicro.weight(.medium))
            HStack(spacing: DS.Spacing.xs) {
                Text("확인 코드")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.secondary)
                Text(request.sas)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .accessibilityLabel("확인 코드 \(request.sas)")
            }
            Text("이 Mac에서 만든 연결 파일을 불러온 PC입니다. Windows NotchBridge 창의 확인 코드와 같을 때만 승인하세요.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("거부") { remote.decideEnrollment(false) }
                Button("승인") { remote.decideEnrollment(true) }
                    .keyboardShortcut(.defaultAction)
            }
            .font(DS.Typography.caption)
        }
        .padding(DS.Spacing.xs)
        .background(RoundedRectangle(cornerRadius: 8).fill(DS.Color.secondary.opacity(0.08)))
    }

    private var windowsInstallerArea: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            HStack {
                Text("Windows PC 연결 파일")
                    .font(DS.Typography.captionSemibold)
                    .foregroundStyle(DS.Color.secondary)
                Spacer()
                Button("연결 파일 만들기…") { makeConnectionFile() }
                    .font(DS.Typography.caption)
                    .help("PC에서 입력 없이 이 Mac에 등록하는 파일을 저장합니다(72시간 · PC 한 대)")
            }
            Text("PC의 NotchBridge › 기기 › '연결 파일 열기…'로 불러오면(창에 끌어 놓아도 됩니다) IP·코드 입력 없이 이 Mac에 등록을 요청합니다. 72시간 동안 PC 한 대에만 쓸 수 있고 한 번 쓰는 비밀이 들어 있으니 다른 사람에게 주지 마세요.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = remote.enrollmentNotice {
                HStack {
                    Label(notice, systemImage: "info.circle")
                        .font(DS.Typography.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("확인") { remote.dismissEnrollmentNotice() }.font(DS.Typography.caption)
                }
            }
            ForEach(remote.provisioningRecords.filter { $0.isActive(at: Date()) }, id: \.id) { record in
                HStack {
                    Text(Self.recordLine(record))
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.tertiary)
                    Spacer()
                    if record.usedBy == nil {
                        Button("취소") { remote.withdrawProvisioning(record.id) }.font(DS.Typography.caption)
                    }
                }
            }
            if let savedName {
                Label("저장했습니다: \(savedName) — PC로 옮겨 NotchBridge에서 여세요.", systemImage: "checkmark.circle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.success)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let prepareError {
                Label(prepareError, systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
            }
        }
    }

    private func makeConnectionFile() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "Windows PC 연결 파일 저장"
        panel.message = "PC로 옮겨 NotchBridge › 기기 › '연결 파일 열기…'로 여세요. 72시간 · PC 한 대 · 다른 사람에게 주지 마세요."
        panel.nameFieldStringValue = "\(Self.safeName(localAlias)) 연결.nbconnect"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try remote.saveConnectionFile(to: url)
            savedName = url.lastPathComponent
            prepareError = nil
        } catch {
            savedName = nil
            prepareError = "연결 파일을 만들지 못했습니다 — NotchBridge가 켜져 있는지, 저장 위치에 쓸 수 있는지 확인하세요"
        }
    }

    /// 파일 이름에 쓸 수 없는 글자를 뺀다.
    static func safeName(_ alias: String) -> String {
        let cleaned = alias.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined().trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Mac" : cleaned
    }

    static func recordLine(_ record: BridgeProvisioningRecord, now: Date = Date()) -> String {
        if let used = record.usedBy { return "등록됨 · \(BridgeFingerprint.shortCode(used))" }
        let hours = max(0, (record.expiresAt - Int(now.timeIntervalSince1970)) / 3600)
        return "대기 중 · \(hours)시간 남음"
    }

}

/// 기기 행의 아이콘·경로 문구(시험 가능하게 따로 둔다).
enum BridgeDevicePresentation {
    static func symbol(for device: BridgeDevice) -> String {
        if device.platform == "windows" || (device.deviceModel ?? "").localizedCaseInsensitiveContains("windows") { return "pc" }
        if device.deviceType == .mobile || device.platform == "android" { return "iphone" }
        return "laptopcomputer"
    }

    /// 연결 경로 — 케이블(USB 통로·Thunderbolt·USB4)·LAN(최근 탐색)·원격 P2P 직접·원격 암호화 중계·원격 대기·오프라인.
    /// 확인한 경로만 "직접"이라 쓴다. 케이블은 상대가 그 길로 실제로 요청·알림을 보냈을 때만이다(v0.1.3 B13 실기 수리).
    static func pathLine(device: BridgeDevice, remote: BridgeRemotePeerStatus?, now: Date = Date()) -> String {
        if device.isRevoked { return "연결 차단 — 다시 신뢰하기 전까지" }
        switch device.link {
        case .usb?: return "USB 케이블 직접 연결"
        case .cable?: return "케이블 연결(Thunderbolt·USB)"
        // 케이블이 꽂혔지만 아직 상대가 응답하지 않았다 — 연결로 단정하지 않는다(2차 수리).
        case .checking?: return "케이블 감지 · 확인 중"
        case nil: break
        }
        if device.isOnline(now: now) { return "같은 네트워크(LAN)" }
        guard let remote else { return "오프라인" }
        switch (remote.link, remote.route) {
        case (.connected, "direct"?): return "원격 · P2P 직접 연결"
        case (.connected, "relay"?): return "원격 · 암호화 중계"
        case (.connecting, _): return "원격 · 연결 중"
        case (.failed, _) where remote.online: return "원격 · 다시 연결 중"
        default: return remote.online ? "원격 · 온라인(대기)" : "원격 · 오프라인"
        }
    }

    static func isReachable(device: BridgeDevice, remote: BridgeRemotePeerStatus?, now: Date = Date()) -> Bool {
        !device.isRevoked && (device.isOnline(now: now) || remote?.online == true || remote?.link == .connected)
    }
}
