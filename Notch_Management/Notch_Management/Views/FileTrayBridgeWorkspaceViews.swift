import SwiftUI

// MARK: - Connected Workspace(v0.1.4 B1) — 기기 줄 아래의 작업 공간 상태
//
// 신뢰한 휴대폰·태블릿마다: 허용 스위치(확장 화면·제어·파일 선반을 이 Mac에 쓸 수 있는가),
// 허용을 기다리는 요청, 지금 보내는 확장 화면의 상태와 끄기. 신뢰와 허용은 따로다 — 허용은 여기서 사용자가 켠다.

struct BridgeWorkspaceRow: View {
    let device: BridgeDevice
    @ObservedObject var bridge: NotchBridgeController

    private var fingerprint: String { device.fingerprint.uppercased() }
    private var pending: Bool { bridge.workspaceAccessRequests[fingerprint] != nil }
    private var status: WorkspaceDisplayHost.Status? {
        bridge.workspaceDisplayStatus.flatMap { $0.fingerprint.uppercased() == fingerprint ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            if pending && !bridge.allowsWorkspace(fingerprint) {
                HStack(spacing: DS.Spacing.xs) {
                    Text("이 기기가 작업 공간(확장 화면·제어) 사용을 요청했습니다.")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Spacing.xs)
                    Button("허용") { bridge.setWorkspaceAccess(fingerprint: fingerprint, allowed: true) }
                    Button("거절") { bridge.declineWorkspaceAccess(fingerprint: fingerprint) }
                }
                .font(DS.Typography.caption)
            }
            Toggle(isOn: Binding(get: { bridge.allowsWorkspace(fingerprint) },
                                 set: { bridge.setWorkspaceAccess(fingerprint: fingerprint, allowed: $0) })) {
                Text("작업 공간 허용")
                    .font(DS.Typography.caption)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("켜면 이 기기가 케이블로 이 Mac의 확장 모니터가 되고, 앱·단축키를 실행하고, 파일 선반을 볼 수 있습니다. 신뢰를 해제하면 함께 꺼집니다.")
            .accessibilityIdentifier("bridgeWorkspaceToggle")
            if let status {
                HStack(spacing: DS.Spacing.xs) {
                    Image(systemName: "display.2")
                        .foregroundStyle(status.streaming ? DS.Color.success : DS.Color.tertiary)
                    Text(Self.displayLine(status))
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: DS.Spacing.xs)
                    Button("화면 끄기") { bridge.stopWorkspaceDisplay() }
                        .font(DS.Typography.caption)
                        .help("확장 화면을 끕니다. 그 화면에 있던 창은 다른 모니터로 옮겨집니다.")
                }
            } else if let failure = bridge.workspaceDisplayFailure, bridge.allowsWorkspace(fingerprint) {
                Text(failure)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 26)
    }

    /// 확장 화면 한 줄: 크기 · 실제로 보낸 프레임 · 비트레이트. 흐름이 떨어져 있으면 다시 붙기를 기다린다고 말한다.
    static func displayLine(_ status: WorkspaceDisplayHost.Status) -> String {
        let size = "\(status.mirror ? "화면 비추기" : "확장 화면") \(status.width)×\(status.height)"
        guard status.streaming else { return "\(size) · 다시 연결 대기" }
        guard status.sentPerSecond > 0 || status.bitsPerSecond > 0 else { return "\(size) · \(status.fps)Hz · \(status.codec.uppercased())" }
        let megabits = Double(status.bitsPerSecond) / 1_000_000
        let dropped = status.droppedPerSecond > 0 ? " · 버림 \(status.droppedPerSecond)" : ""
        return "\(size) · \(status.sentPerSecond)fps · \(String(format: "%.1f", megabits))Mbit\(dropped)"
    }
}
