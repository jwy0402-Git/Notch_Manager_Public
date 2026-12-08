import SwiftUI

// MARK: - ShortcutChip
// 단축키 표시 / 녹화 시작 / 삭제 — SystemInfoView · SettingsView 공유 컴포넌트

struct ShortcutChip: View {

    let action: AppAction
    @ObservedObject var manager: HotkeyManager

    private var isRecording: Bool      { manager.recordingAction == action }
    private var binding: ShortcutBinding? { manager.bindings[action.id] }

    var body: some View {
        HStack(spacing: 4) {
            recordButton
            if binding != nil && !isRecording { clearButton }
        }
        .animation(DS.Animation.micro, value: isRecording)
        .animation(DS.Animation.micro, value: binding != nil)
    }

    private var recordButton: some View {
        Button {
            if isRecording { manager.cancelRecording() }
            else           { manager.startRecording(action: action) }
        } label: {
            chipContent
                .padding(.horizontal, DS.Spacing.s)
                .padding(.vertical, DS.Spacing.xxs + 1)
                .background(chipBg)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var chipContent: some View {
        if isRecording {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini).tint(.white)
                Text("입력…").font(.system(size: 11)).foregroundStyle(DS.Color.secondary)
            }
        } else if let b = binding {
            Text(b.displayText)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(DS.Color.primary)
        } else {
            HStack(spacing: 3) {
                Image(systemName: "plus").font(.system(size: 9, weight: .semibold))
                Text("단축키").font(.system(size: 11))
            }
            .foregroundStyle(DS.Color.tertiary)
        }
    }

    private var chipBg: some View {
        RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
            .fill(isRecording ? DS.Color.accent.opacity(0.18) : DS.Color.surfacePrimary)
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.tag, style: .continuous)
                    .stroke(
                        isRecording ? DS.Color.accent.opacity(0.6) : DS.Color.surfaceBorder,
                        lineWidth: isRecording ? 1.0 : 0.5
                    )
            )
    }

    private var clearButton: some View {
        Button { manager.clearBinding(for: action) } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(DS.Color.tertiary)
        }
        .buttonStyle(.plain)
    }
}
