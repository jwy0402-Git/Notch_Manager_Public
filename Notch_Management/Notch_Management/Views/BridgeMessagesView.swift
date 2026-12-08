import SwiftUI

// MARK: - 텍스트 메시지(v0.1.3 B11) — 파일 트레이 아래 줄의 "텍스트" 칩이 여는 창
//
// 글(보고서·로그·코드)을 원문 그대로 주고받는다. 본문은 다듬지 않는다(앞뒤 공백·빈 줄·탭·줄바꿈 그대로).
// 받은 글은 승인 없이 저장된다(신뢰한 기기만) — 클립보드는 "전체 복사"를 누를 때만 쓴다.
// 기록은 파일 전송 기록과 따로다. 지우는 것은 고른 기록뿐이다.

struct BridgeTextChip: View {
    @ObservedObject var bridge: NotchBridgeController
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            HStack(spacing: DS.Spacing.xxs) {
                Image(systemName: bridge.unreadMessages > 0 ? "text.bubble.fill" : "text.bubble")
                    .foregroundStyle(bridge.unreadMessages > 0 ? DS.Color.accent : DS.Color.secondary)
                Text(bridge.unreadMessages > 0 ? "텍스트 \(bridge.unreadMessages)" : "텍스트")
                    .lineLimit(1)
            }
            .font(DS.Typography.labelMicro)
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, DS.Spacing.xxs)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(GlassNavChipStyle(isSelected: false))
        .help("텍스트 보내기 · 받은 텍스트")
        .accessibilityLabel(bridge.unreadMessages > 0 ? "텍스트, 새로 받은 것 \(bridge.unreadMessages)건" : "텍스트 보내기와 받은 텍스트")
        .popover(isPresented: $show, arrowEdge: .top) {
            BridgeMessagesView(bridge: bridge)
                .onAppear { bridge.markMessagesSeen() }
        }
    }
}

struct BridgeMessagesView: View {
    @ObservedObject var bridge: NotchBridgeController
    @State private var draft = ""
    @State private var target: String?
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var notice: String?
    @State private var pendingDelete: BridgeMessageRecord?
    @FocusState private var composing: Bool

    private var devices: [BridgeDevice] { bridge.trustedDevices }
    private var draftBytes: Int { draft.utf8.count }
    private var tooLarge: Bool { draftBytes > BridgeMessageConstants.maxTextBytes }
    private var canSend: Bool { !draft.isEmpty && !tooLarge && selectedDevice != nil }

    private var selectedDevice: BridgeDevice? {
        devices.first { $0.id == target } ?? (devices.count == 1 ? devices.first : nil)
    }

    private var shown: [BridgeMessageRecord] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return bridge.messages }
        return bridge.messages.filter { $0.body.localizedCaseInsensitiveContains(q) || $0.peerAlias.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            composer
            Divider()
            history
        }
        .padding(DS.Spacing.l)
        .frame(width: 460, height: 560)
        .onAppear { if target == nil { target = devices.first(where: { $0.isOnline() })?.id ?? devices.first?.id } }
    }

    // MARK: 보내기

    private var composer: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("텍스트 보내기")
                    .font(DS.Typography.labelSmall.weight(.semibold))
                Spacer()
                if devices.isEmpty {
                    Text("신뢰한 기기가 없습니다")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.secondary)
                } else {
                    Picker("받는 기기", selection: Binding(get: { selectedDevice?.id ?? "" }, set: { target = $0 })) {
                        ForEach(devices) { device in
                            Text(bridge.displayName(for: device) + (device.isOnline() ? "" : " — 연결 안 됨")).tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                    .accessibilityLabel("받는 기기")
                }
            }
            TextEditor(text: $draft)
                .font(.system(size: 12, design: .monospaced))
                .padding(DS.Spacing.xs)
                .frame(height: 130)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("보고서·로그·코드를 붙여넣거나 여기에 씁니다. 줄바꿈·들여쓰기·공백을 그대로 보냅니다.")
                            .font(DS.Typography.caption)
                            .foregroundStyle(DS.Color.tertiary)
                            .padding(DS.Spacing.s)
                            .allowsHitTesting(false)
                    }
                }
                .focused($composing)
                .accessibilityLabel("보낼 텍스트")
            HStack(spacing: DS.Spacing.s) {
                Button("붙여넣기") {
                    // 누를 때만 클립보드를 읽는다.
                    if let text = NSPasteboard.general.string(forType: .string) { draft += text }
                    composing = true
                }
                .help("클립보드의 글을 끝에 붙입니다")
                if !draft.isEmpty {
                    Button("지우기") { draft = "" }
                }
                Text(counter)
                    .font(DS.Typography.caption)
                    .foregroundStyle(tooLarge ? DS.Color.warning : DS.Color.tertiary)
                    .lineLimit(2)
                Spacer()
                Button("보내기") { send() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)
                    .help("⌘↩ — 본문을 그대로 보냅니다")
            }
            .controlSize(.small)
            if let notice {
                Text(notice)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var counter: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(draftBytes), countStyle: .file)
        return tooLarge ? "\(size) — 1 MB를 넘어 보낼 수 없습니다(자르지 않습니다). 파일로 보내세요." : "\(size) / 1 MB"
    }

    private func send() {
        guard let device = selectedDevice else { return }
        notice = bridge.sendText(draft, to: device)
        if notice == nil { draft = "" }
    }

    // MARK: 기록

    private var history: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            HStack {
                Text("주고받은 텍스트 \(bridge.messages.count)")
                    .font(DS.Typography.labelSmall.weight(.semibold))
                Spacer()
                TextField("내용·기기 검색", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 170)
            }
            if shown.isEmpty {
                Text(bridge.messages.isEmpty ? "아직 주고받은 텍스트가 없습니다." : "검색에 맞는 텍스트가 없습니다.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DS.Spacing.s) {
                        ForEach(shown) { record in
                            BridgeMessageRow(record: record, peer: bridge.displayName(fingerprint: record.peerFingerprint, original: record.peerAlias),
                                             isExpanded: expanded.contains(record.id),
                                             toggle: { if !expanded.insert(record.id).inserted { expanded.remove(record.id) } },
                                             copy: { bridge.copyMessage(record.id); notice = nil },
                                             retry: { bridge.retryMessage(record.id) },
                                             cancel: { bridge.cancelMessage(record.id) },
                                             delete: { pendingDelete = record })
                        }
                    }
                }
            }
        }
        .confirmationDialog("이 텍스트 기록을 지울까요?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), presenting: pendingDelete) { record in
            Button("기록에서 지우기", role: .destructive) { bridge.removeMessages([record.id]) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("이 Mac의 기록에서 내용까지 지워집니다. 상대 기기의 기록은 그대로입니다.")
        }
    }
}

/// 상태 문구와 위계(평상시가 아닌 것만 색을 쓴다).
enum BridgeMessagePresentation {
    static func state(_ record: BridgeMessageRecord) -> (text: String, isProblem: Bool, needsAction: Bool) {
        switch record.state {
        case .received: return ("받음", false, false)
        case .receivedAndPersisted: return ("상대가 받음", false, false)
        case .connecting, .sending: return ("보내는 중", false, false)
        case .queued: return ("상대가 가져가기를 기다림", false, true)
        case .cancelled: return ("취소됨", false, false)
        case .unknownDelivery: return ("도착 확인 안 됨 — 다시 보내도 중복되지 않습니다", true, false)
        case .failed: return (failure(record.error), true, false)
        }
    }

    static func failure(_ code: String?) -> String {
        switch code {
        case "UNTRUSTED_DEVICE": return "실패 — 상대가 이 Mac을 신뢰하지 않습니다"
        case "MESSAGE_UNSUPPORTED": return "실패 — 상대 앱이 텍스트를 지원하지 않습니다(업데이트 필요)"
        case "DEVICE_OFFLINE": return "실패 — 상대 기기에 닿지 않습니다"
        case "MESSAGE_TOO_LARGE": return "실패 — 1 MB를 넘습니다"
        case "CHECKSUM_MISMATCH": return "실패 — 전송 중 내용이 달라졌습니다"
        case "RECEIVER_STORAGE": return "실패 — 받는 쪽이 저장하지 못했습니다"
        default: return "실패"
        }
    }

    /// "MacBook Pro로 보냄" · "Galaxy에서 받음"
    static func sentence(_ record: BridgeMessageRecord, peer: String) -> String {
        record.direction == .outgoing ? "\(peer)(으)로 보냄" : "\(peer)에서 받음"
    }
}

private struct BridgeMessageRow: View {
    let record: BridgeMessageRecord
    let peer: String
    let isExpanded: Bool
    let toggle: () -> Void
    let copy: () -> Void
    let retry: () -> Void
    let cancel: () -> Void
    let delete: () -> Void

    var body: some View {
        let state = BridgeMessagePresentation.state(record)
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(alignment: .top, spacing: DS.Spacing.s) {
                // 방향: 화살표 모양 + 문장(색만으로 구분하지 않는다).
                Image(systemName: record.direction == .outgoing ? "arrow.up.square" : "arrow.down.square")
                    .foregroundStyle(record.direction == .outgoing ? DS.Color.accent : DS.Color.success)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.preview.isEmpty ? "(공백뿐인 글)" : record.preview)
                        .font(DS.Typography.labelSmall.weight(.semibold))
                        .lineLimit(2)
                    Text("\(BridgeMessagePresentation.sentence(record, peer: peer)) · \(ByteCountFormatter.string(fromByteCount: Int64(record.bytes), countStyle: .file)) · \(record.listedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Color.secondary)
                    HStack(spacing: DS.Spacing.xxs) {
                        if state.isProblem || state.needsAction {
                            Image(systemName: state.isProblem ? "exclamationmark.triangle" : "clock")
                                .accessibilityHidden(true)
                        }
                        Text(state.text)
                    }
                    .font(DS.Typography.caption)
                    .foregroundStyle(state.isProblem ? DS.Color.warning : (state.needsAction ? DS.Color.accent : DS.Color.tertiary))
                }
                Spacer(minLength: 0)
            }
            if isExpanded {
                ScrollView {
                    Text(record.body)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(DS.Spacing.xs)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
            HStack(spacing: DS.Spacing.s) {
                Button("전체 복사", action: copy).help("글 전체를 그대로 클립보드에 복사합니다")
                Button(isExpanded ? "접기" : "내용 보기", action: toggle)
                if record.direction == .outgoing, record.state == .failed || record.state == .unknownDelivery {
                    Button("다시 보내기", action: retry).help("같은 메시지로 다시 보냅니다 — 상대가 이미 받았으면 중복되지 않습니다")
                }
                if record.state == .queued {
                    Button("보내기 취소", action: cancel)
                }
                Spacer()
                Menu("더 보기") {
                    Button("기록에서 지우기…", role: .destructive, action: delete)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(record.state.isInFlight)
            }
            .controlSize(.small)
        }
        .padding(DS.Spacing.s)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        .accessibilityElement(children: .contain)
    }
}
