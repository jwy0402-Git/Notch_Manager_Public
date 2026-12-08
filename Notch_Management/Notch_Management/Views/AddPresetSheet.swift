import SwiftUI

// MARK: - AddPresetSheet

struct AddPresetSheet: View {
    @ObservedObject var store: TimerStore
    var editingPreset: TimerPreset? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var label   = ""
    @State private var hours   = 0
    @State private var minutes = 5
    @State private var seconds = 0

    private var isEditing: Bool { editingPreset != nil }
    var totalSeconds: Int { hours * 3600 + minutes * 60 + seconds }
    var previewDisplay: String {
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.secondary.opacity(0.35))
                .frame(width: 32, height: 4).padding(.top, 10).padding(.bottom, 14)
            Text(isEditing ? "타이머 프리셋 수정" : "새 타이머 프리셋")
                .font(.system(size: 15, weight: .semibold)).padding(.bottom, 16)
            HStack {
                Text("이름").font(DS.Typography.labelMicro).foregroundColor(.secondary)
                    .frame(width: 32, alignment: .trailing)
                TextField("선택 사항", text: $label).textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
            HStack(spacing: 0) {
                drumUnit("시간", value: $hours,   range: 0...23)
                Text(":").font(.system(size: 28, weight: .thin))
                    .foregroundColor(.secondary.opacity(0.5)).offset(y: -8)
                drumUnit("분",   value: $minutes, range: 0...59)
                Text(":").font(.system(size: 28, weight: .thin))
                    .foregroundColor(.secondary.opacity(0.5)).offset(y: -8)
                drumUnit("초",   value: $seconds, range: 0...59)
            }
            .padding(.horizontal, 24).padding(.bottom, 8)
            Text(previewDisplay)
                .font(.system(size: 26, weight: .thin, design: .monospaced))
                .foregroundColor(totalSeconds > 0 ? .primary : .secondary)
                .monospacedDigit().padding(.bottom, 16)
            Divider().padding(.horizontal, 16)
            HStack(spacing: 12) {
                Button("취소") { dismiss() }.buttonStyle(.bordered)
                Button(isEditing ? "저장" : "추가") {
                    let trimmed = label.trimmingCharacters(in: .whitespaces)
                    if let p = editingPreset {
                        store.updatePreset(id: p.id, label: trimmed,
                                           hours: hours, minutes: minutes, seconds: seconds)
                    } else {
                        store.addPreset(label: trimmed, hours: hours,
                                        minutes: minutes, seconds: seconds)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).disabled(totalSeconds == 0)
            }
            .padding(.vertical, 16)
        }
        .frame(width: 320)
        .onAppear {
            guard let p = editingPreset else { return }
            label   = p.label
            let t   = Int(p.duration)
            hours   = t / 3600
            minutes = (t % 3600) / 60
            seconds = t % 60
        }
    }

    private func drumUnit(_ unit: String, value: Binding<Int>,
                          range: ClosedRange<Int>) -> some View {
        VStack(spacing: 6) {
            Button {
                let v = value.wrappedValue
                value.wrappedValue = v < range.upperBound ? v + 1 : range.lowerBound
            } label: {
                Image(systemName: "chevron.up").font(DS.Typography.tabLabel)
                    .foregroundColor(.secondary).frame(width: 44, height: 20)
            }.buttonStyle(.plain)
            Text(String(format: "%02d", value.wrappedValue))
                .font(.system(size: 32, weight: .thin, design: .monospaced))
                .frame(width: 54).monospacedDigit()
            Button {
                let v = value.wrappedValue
                value.wrappedValue = v > range.lowerBound ? v - 1 : range.upperBound
            } label: {
                Image(systemName: "chevron.down").font(DS.Typography.tabLabel)
                    .foregroundColor(.secondary).frame(width: 44, height: 20)
            }.buttonStyle(.plain)
            Text(unit).font(DS.Typography.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
