import SwiftUI

// MARK: - 설정 › 작업 상태 Glow (v0.1.2 Build 4)
//
// 사용 여부 · 밝기(10–100%) · 속도 · 움직임 줄이기 · 작업별 색/효과(기본값으로 되돌리기) · 미리보기(3초, 진행률 없음).
// Glow는 표시 전용이다 — 누를 수 없고, 작업 상세는 펼친 패널(File Tray·모음 검토)에서 본다.

struct NotchGlowSettingsView: View {
    @ObservedObject var center: NotchActivityCenter
    let fg: GlassForeground
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var previewTask: Task<Void, Never>?

    private static let previewID = "settings-preview"

    var body: some View {
        VStack(spacing: DS.Spacing.l) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("작업 중일 때 노치 테두리 Glow 표시", isOn: $center.settings.enabled)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)
                    .accessibilityIdentifier("glow.enabled")
                Text("전송·보관·중복 정리·복원·Auto-Review 같은 실제 작업이 있을 때만 켜집니다. 누를 수 없는 표시이며, 작업 상세는 File Tray에서 확인합니다.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("기기 연결·해제 때 노치 섬광", isOn: $center.settings.connectionFlash)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(fg.primary)
                    .accessibilityIdentifier("glow.connectionFlash")
                Text("케이블·USB·원격·같은 네트워크로 기기가 실제로 응답하면 그라데이션 섬광으로 알립니다. 케이블을 꽂기만 하면 약하게 '감지'만, 케이블·USB·원격이 끊기면 따뜻한 색으로 알립니다.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassSurface()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("밝기").font(DS.Typography.labelMicro).foregroundStyle(fg.primary)
                    Spacer()
                    Text("\(Int((center.settings.intensity * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(fg.secondary)
                }
                Slider(value: $center.settings.intensity, in: NotchGlowSettings.intensityRange, step: 0.05)
                    .accessibilityIdentifier("glow.intensity")
                HStack {
                    Text("속도").font(DS.Typography.labelMicro).foregroundStyle(fg.primary)
                    Picker("속도", selection: $center.settings.speed) {
                        ForEach(NotchGlowSpeed.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Toggle("움직임 줄이기(순환·호흡 대신 전체 점등)", isOn: $center.settings.reduceMotion)
                    .font(DS.Typography.caption)
                    .foregroundStyle(fg.secondary)
                if systemReduceMotion {
                    Text("시스템의 '동작 줄이기'가 켜져 있어 모든 효과를 전체 점등으로 표시합니다.")
                        .font(DS.Typography.caption)
                        .foregroundStyle(fg.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassSurface()
            .disabled(!center.settings.enabled)

            VStack(alignment: .leading, spacing: 6) {
                Text("작업별 색·효과").font(DS.Typography.labelMicro).foregroundStyle(fg.primary)
                ForEach(NotchActivityKind.configurable, id: \.self) { kind in row(kind) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .glassSurface()
            .disabled(!center.settings.enabled)
        }
        .onDisappear { stopPreview() }
    }

    private func row(_ kind: NotchActivityKind) -> some View {
        let profile = center.settings.profile(for: kind)
        let (r, g, b) = profile.color.rgb
        return HStack(spacing: 8) {
            Circle().fill(Color(.sRGB, red: r, green: g, blue: b, opacity: 1)).frame(width: 8, height: 8)
            Text(kind.label)
                .font(DS.Typography.caption)
                .foregroundStyle(fg.secondary)
                .frame(width: 118, alignment: .leading)
            Picker("색", selection: binding(kind, \.color)) {
                ForEach(NotchGlowColor.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 84)
            Picker("효과", selection: binding(kind, \.mode)) {
                ForEach(NotchGlowMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 104)
            Spacer(minLength: 0)
            if center.settings.overrides[kind] != nil {
                Button("기본값") { center.settings.overrides.removeValue(forKey: kind) }
                    .buttonStyle(.borderless)
                    .font(DS.Typography.caption)
            }
            Button("미리보기") { preview(kind) }
                .buttonStyle(.borderless)
                .font(DS.Typography.caption)
                .accessibilityIdentifier("glow.preview.\(kind.rawValue)")
        }
    }

    private func binding<T>(_ kind: NotchActivityKind, _ keyPath: WritableKeyPath<NotchGlowProfile, T>) -> Binding<T> {
        Binding(
            get: { center.settings.profile(for: kind)[keyPath: keyPath] },
            set: { value in
                var profile = center.settings.profile(for: kind)
                profile[keyPath: keyPath] = value
                center.settings.overrides[kind] = profile == NotchGlowSettings.defaultProfiles[kind] ? nil : profile
            }
        )
    }

    /// 3초 미리보기 — 진행률 없이 "미리보기"로만 표시하고 끝나면 지운다(완료·실패 항목을 남기지 않음).
    private func preview(_ kind: NotchActivityKind) {
        stopPreview()
        center.begin(kind, id: Self.previewID, detail: "미리보기")
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            center.end(id: Self.previewID, outcome: nil)
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        center.end(id: Self.previewID, outcome: nil)
    }
}
