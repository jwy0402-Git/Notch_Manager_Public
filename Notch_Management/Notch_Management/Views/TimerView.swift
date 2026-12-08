import SwiftUI

// MARK: - TimerView

struct TimerView: View {

    @ObservedObject var store: TimerStore
    @State private var showAddPreset     = false
    @State private var isEditingPresets  = false
    @State private var showNotifSettings = false
    @State private var editingPreset: TimerPreset? = nil

    private let scrollCardH: CGFloat = 82
    private let btnColW:     CGFloat = 46
    private let loopTint = DS.Color.timerLoop

    var body: some View {
        HStack(spacing: 0) {
            leftPanel.frame(maxWidth: 300)
            Divider().overlay(DS.Color.divider)
            rightPanel.frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showAddPreset) { AddPresetSheet(store: store) }
        .sheet(item: $editingPreset) { preset in AddPresetSheet(store: store, editingPreset: preset) }
    }

    // MARK: ── 좌 패널

    private var leftPanel: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeCtx in
            let t     = timeCtx.date.timeIntervalSinceReferenceDate
            let count = store.instances.count
            Group {
                if store.instances.isEmpty {
                    emptyLeftPanel
                } else if count == 1 {
                    // ── 1개 전용: 세로 레이아웃 카드 ─────────────────
                    singleCard(instance: store.instances[0], animTime: t)
                        .padding(10)
                } else if count <= 5 {
                    if #available(macOS 13.0, *) {
                        EvenStackLayout(spacing: 4) {
                            ForEach(store.instances) { inst in
                                multiCard(instance: inst, animTime: t)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    } else {
                        // Layout 프로토콜은 macOS 13.0+ 전용 — GeometryReader로 동일 효과 재현
                        GeometryReader { geo in
                            let cardH = max((geo.size.height - 4 * CGFloat(count - 1)) / CGFloat(count), 44)
                            VStack(spacing: 4) {
                                ForEach(store.instances) { inst in
                                    multiCard(instance: inst, animTime: t)
                                        .frame(height: cardH)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 4) {
                            ForEach(store.instances) { inst in
                                multiCard(instance: inst, animTime: t)
                                    .frame(height: scrollCardH)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 빈 상태

    private var emptyLeftPanel: some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.04))
                    .frame(width: 72, height: 72)
                Circle()
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.18), .white.opacity(0.04)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1)
                    .frame(width: 72, height: 72)
                Image(systemName: "timer")
                    .font(.system(size: 26, weight: .ultraLight))
                    .foregroundColor(DS.Color.tertiary)
            }
            Text("프리셋을 선택하면\n타이머가 시작됩니다")
                .font(DS.Typography.caption)
                .foregroundColor(DS.Color.tertiary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 1개 전용 카드 (세로: 링 상단 + 정보 하단)

    private func singleCard(instance: TimerInstance, animTime: Double) -> some View {
        let activeColor  = accentColor(instance)
        let remaining    = 1.0 - instance.progress
        let displayLabel = store.displayLabel(for: instance)
        let showTitle    = !displayLabel.isEmpty

        return GeometryReader { geo in
            let w       = geo.size.width
            let h       = geo.size.height
            // 링: 카드 높이의 58%, 너비를 넘지 않도록
            let ringH   = min(h * 0.58, w * 0.72, 200)
            let lw      = max(ringH * 0.095, 7)
            let innerR  = (ringH - lw * 2 - 6) / 2
            let pctFnt  = max(innerR * 0.65, 14)   // % 폰트 크게
            // 하단 정보 폰트: 링보다 작게
            let titleFnt = max(ringH * 0.095, 11)
            let totalFnt = max(ringH * 0.080, 9)
            let timeFnt  = max(ringH * 0.130, 13)
            // 버튼
            let mainBtnSz = max(ringH * 0.18, 26)
            let subBtnSz  = max(ringH * 0.13, 20)

            VStack(spacing: 0) {

                // ── 상단: 링 중앙 배치 ────────────────────────────────
                Spacer(minLength: 0)

                ringView(instance: instance,
                         animTime: animTime,
                         size: ringH,
                         lineWidth: lw,
                         pctFontSize: pctFnt,
                         remaining: remaining)
                    .frame(width: ringH, height: ringH)

                Spacer(minLength: 8)

                // ── 하단: 텍스트 정보 (링보다 작은 비율) ─────────────
                VStack(spacing: 3) {
                    if showTitle {
                        MarqueeText(
                            text: displayLabel,
                            font: .system(size: titleFnt, weight: .semibold),
                            color: Color.primary.opacity(0.55)
                        )
                        .frame(height: ceil(titleFnt * 1.4))
                    }
                    Text(instance.preset.displayString)
                        .font(.system(size: totalFnt, weight: .regular, design: .monospaced))
                        .foregroundColor(DS.Color.tertiary)
                        .monospacedDigit()
                    timeText(instance: instance, fontSize: timeFnt)
                }

                Spacer(minLength: 8)

                // ── 버튼 가로 행 ──────────────────────────────────────
                HStack(spacing: 16) {
                    glassBtn(icon: "arrow.counterclockwise",
                              tint: Color.primary, size: subBtnSz) {
                        store.reset(id: instance.id)
                    }

                    glassBtn(
                        icon: instance.isPaused ? "play.fill" : "pause.fill",
                        tint: instance.isPaused
                            ? .orange
                            : DS.Color.timerActive,
                        size: mainBtnSz, isPrimary: true
                    ) { store.pauseResume(id: instance.id) }

                    Button {
                        withAnimation(.spring(response: 0.25)) {
                            store.toggleLoop(id: instance.id)
                        }
                    } label: {
                        glassBtnLabel(
                            icon: "repeat",
                            tint: instance.isLooping ? loopTint : Color.primary,
                            size: subBtnSz,
                            isPrimary: instance.isLooping
                        )
                    }
                    .buttonStyle(.plain)
                    .help(instance.isLooping ? "반복 끄기" : "반복 켜기")
                    .accessibilityLabel(instance.isLooping ? "반복 끄기" : "반복 켜기")

                    glassBtn(icon: "xmark",
                              tint: Color.primary.opacity(0.5), size: subBtnSz) {
                        store.stop(id: instance.id)
                    }
                    .help("타이머 정지")
                    .accessibilityLabel("타이머 정지")
                }

                Spacer(minLength: 10)
            }
            .frame(width: w, height: h)
            .background(glassCardBackground(
                isActive: instance.isActive,
                isLooping: instance.isLooping,
                activeColor: activeColor))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.white.opacity(0.18), .white.opacity(0.0)],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .animation(.spring(response: 0.3), value: instance.isPaused)
            .animation(.spring(response: 0.3), value: instance.isLooping)
        }
    }

    // MARK: - 2개+ 카드 (가로: 링 좌측 + 정보 우측)

    private func multiCard(instance: TimerInstance, animTime: Double) -> some View {
        let activeColor  = accentColor(instance)
        let remaining    = 1.0 - instance.progress
        let displayLabel = store.displayLabel(for: instance)
        let showTitle    = !displayLabel.isEmpty

        return GeometryReader { geo in
            let cardH      = geo.size.height
            let cardW      = geo.size.width
            let vPad       = CGFloat(5)
            let hPad       = CGFloat(8)
            let ringH      = min(cardH - vPad * 2, cardW * 0.38, 130)
            let lw         = max(ringH * 0.10, 5)
            let innerR     = (ringH - lw * 2 - 6) / 2
            let pctFnt     = max(innerR * 0.62, 9)
            let titleFnt   = max(cardH * 0.115, 9)
            let totalFnt   = max(cardH * 0.095, 8)
            let timeFnt    = max(cardH * 0.155, 11)
            let mainBtnSz  = min(max(cardH * 0.26, 20), 34)
            let subBtnSz   = min(max(cardH * 0.19, 17), 26)
            let btnSpacing = max(cardH * 0.04, 3)

            HStack(spacing: 6) {
                // 링
                ringView(instance: instance,
                         animTime: animTime,
                         size: ringH,
                         lineWidth: lw,
                         pctFontSize: pctFnt,
                         remaining: remaining)
                    .frame(width: ringH, height: ringH)
                    .frame(maxHeight: .infinity)

                // 정보
                VStack(alignment: .leading, spacing: 1) {
                    Spacer(minLength: 0)
                    if showTitle {
                        MarqueeText(
                            text: displayLabel,
                            font: .system(size: titleFnt, weight: .semibold),
                            color: Color.primary.opacity(0.55)
                        )
                        .frame(height: ceil(titleFnt * 1.4))
                    }
                    Text(instance.preset.displayString)
                        .font(.system(size: totalFnt, weight: .regular, design: .monospaced))
                        .foregroundColor(DS.Color.tertiary)
                        .monospacedDigit()
                    timeText(instance: instance, fontSize: timeFnt)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)

                // 버튼
                VStack(spacing: btnSpacing) {
                    Spacer(minLength: 0)
                    glassBtn(
                        icon: instance.isPaused ? "play.fill" : "pause.fill",
                        tint: instance.isPaused
                            ? .orange
                            : DS.Color.timerActive,
                        size: mainBtnSz, isPrimary: true
                    ) { store.pauseResume(id: instance.id) }

                    glassBtn(icon: "arrow.counterclockwise",
                              tint: Color.primary, size: subBtnSz) {
                        store.reset(id: instance.id)
                    }

                    Button {
                        withAnimation(.spring(response: 0.25)) {
                            store.toggleLoop(id: instance.id)
                        }
                    } label: {
                        glassBtnLabel(
                            icon: "repeat",
                            tint: instance.isLooping ? loopTint : Color.primary,
                            size: subBtnSz,
                            isPrimary: instance.isLooping
                        )
                    }
                    .buttonStyle(.plain)

                    glassBtn(icon: "xmark",
                              tint: Color.primary.opacity(0.5), size: subBtnSz) {
                        store.stop(id: instance.id)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: btnColW)
                .padding(.trailing, 4)
            }
            .padding(.horizontal, hPad)
            .frame(width: cardW, height: cardH)
            .background(glassCardBackground(
                isActive: instance.isActive,
                isLooping: instance.isLooping,
                activeColor: activeColor))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(LinearGradient(
                        colors: [.white.opacity(0.18), .white.opacity(0.0)],
                        startPoint: .leading, endPoint: .trailing))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.spring(response: 0.3), value: instance.isPaused)
            .animation(.spring(response: 0.3), value: instance.isLooping)
        }
    }

    // MARK: - Glass 카드 배경

    @ViewBuilder
    private func glassCardBackground(isActive: Bool,
                                      isLooping: Bool,
                                      activeColor: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color.white.opacity(isActive ? 0.11 : 0.08),
                             Color.white.opacity(isActive ? 0.05 : 0.03)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            if isActive && !isLooping {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(activeColor.opacity(0.06))
            }
            if isLooping {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(loopTint.opacity(0.12))
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(loopTint.opacity(0.35), lineWidth: 0.8)
            }
            VStack {
                Spacer()
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.25))
                    .frame(height: 1)
            }
        }
    }

    // MARK: - Glass 버튼

    private func glassBtn(icon: String, tint: Color, size: CGFloat,
                           isPrimary: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            glassBtnLabel(icon: icon, tint: tint, size: size, isPrimary: isPrimary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func glassBtnLabel(icon: String, tint: Color,
                                size: CGFloat, isPrimary: Bool) -> some View {
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: isPrimary
                        ? [tint.opacity(0.85), tint.opacity(0.55)]
                        : [Color.white.opacity(0.12), Color.white.opacity(0.05)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle()
                .fill(LinearGradient(
                    colors: [.white.opacity(isPrimary ? 0.30 : 0.18), .clear],
                    startPoint: .top, endPoint: .center))
                .padding(1)
            Circle()
                .stroke(LinearGradient(
                    colors: [.white.opacity(0.28), .white.opacity(0.06)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.5)
            Image(systemName: icon)
                .font(.system(size: size * 0.40,
                              weight: isPrimary ? .semibold : .medium))
                .foregroundColor(isPrimary ? .white : tint.opacity(0.85))
        }
        .frame(width: size, height: size)
        .shadow(color: isPrimary ? tint.opacity(0.40) : .clear, radius: 4, x: 0, y: 2)
    }

    // MARK: - 잔량 색상

    private func remainingColor(remaining: Double) -> Color {
        switch remaining {
        case 0.75...1.0:  return Color(red: 0.20, green: 0.85, blue: 0.45)
        case 0.50..<0.75: return Color(red: 0.10, green: 0.78, blue: 0.75)
        case 0.25..<0.50: return Color(red: 0.95, green: 0.78, blue: 0.10)
        default:          return Color(red: 1.00, green: 0.35, blue: 0.15)
        }
    }

    // MARK: - 링 뷰

    @ViewBuilder
    private func ringView(instance: TimerInstance,
                          animTime: Double,
                          size: CGFloat,
                          lineWidth: CGFloat,
                          pctFontSize: CGFloat,
                          remaining: Double) -> some View {
        // Apple Activity Ring 원칙: 단색 트랙 + 단색 진행 + 큰 숫자.
        // 다중 베벨/글로우/도트 장식을 제거해 "미니멀의 극치"에 맞춘다.
        let pad      = lineWidth * 0.5 + 2
        let remColor = instance.isPaused
            ? DS.Color.timerPaused
            : remainingColor(remaining: remaining)

        ZStack {
            // 트랙 (잔잔한 단색)
            Circle()
                .stroke(remColor.opacity(0.18), lineWidth: lineWidth)
                .padding(pad)

            // 진행 (둥근 끝단, 단색)
            Circle()
                .trim(from: 0, to: instance.progress)
                .stroke(remColor,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(pad)
                .animation(.linear(duration: 0.05), value: instance.progress)

            // 중앙 퍼센트
            Text(String(format: "%.0f%%", remaining * 100))
                .font(.system(size: pctFontSize, weight: .semibold, design: .monospaced))
                .foregroundColor(remColor)
                .monospacedDigit()
                .animation(.easeInOut(duration: 0.8), value: remaining)
        }
        .frame(width: size, height: size)
    }

    // MARK: - 시간 텍스트

    @ViewBuilder
    private func timeText(instance: TimerInstance, fontSize: CGFloat) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 1) {
            if instance.displayHours > 0 {
                Text(String(format: "%d:", instance.displayHours))
                    .font(.system(size: fontSize, weight: .light, design: .monospaced))
                    .foregroundColor(instance.isPaused ? .orange : Color.primary)
            }
            Text(String(format: "%02d", instance.displayMinutes))
                .font(.system(size: fontSize, weight: .light, design: .monospaced))
                .foregroundColor(instance.isPaused ? .orange : Color.primary)
            Text(":")
                .font(.system(size: fontSize * 0.7, weight: .thin))
                .foregroundColor(DS.Color.tertiary).offset(y: 1)
            Text(String(format: "%02d", instance.displaySeconds))
                .font(.system(size: fontSize, weight: .light, design: .monospaced))
                .foregroundColor(instance.isPaused ? .orange : Color.primary)
        }
        .monospacedDigit()
    }

    // MARK: - 색상

    private func accentColor(_ instance: TimerInstance) -> Color {
        instance.isPaused ? DS.Color.timerPaused : DS.Color.timerActive
    }

    // MARK: ── 우 패널

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("타이머 프리셋")
                    .font(DS.Typography.captionSemibold)
                    .foregroundColor(DS.Color.tertiary)
                    .tracking(0.6)
                Spacer()
                Button { showNotifSettings.toggle() } label: {
                    Image(systemName: store.notifPrefs.soundEnabled || store.notifPrefs.bannerEnabled
                          ? "bell.fill" : "bell.slash")
                        .font(DS.Typography.tabIcon)
                        .foregroundColor(
                            store.notifPrefs.soundEnabled || store.notifPrefs.bannerEnabled
                            ? Color.primary.opacity(0.55) : Color.primary.opacity(0.40))
                }
                .buttonStyle(.plain)
                .help("알림 설정")
                .accessibilityLabel("알림 설정")
                .popover(isPresented: $showNotifSettings, arrowEdge: .bottom) {
                    notifSettingsPopover
                }
                Button(isEditingPresets ? "완료" : "편집") {
                    withAnimation(.spring(response: 0.28)) { isEditingPresets.toggle() }
                }
                .font(DS.Typography.caption)
                .foregroundColor(DS.Color.tertiary)
                .buttonStyle(.plain)
                Button { showAddPreset = true } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(DS.Color.tertiary)
                }
                .buttonStyle(.plain)
                .help("프리셋 추가")
                .accessibilityLabel("프리셋 추가")
            }
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)

            if store.presets.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "plus.circle.dashed")
                        .font(.system(size: 26, weight: .ultraLight))
                        .foregroundColor(DS.Color.tertiary)
                    Text("'+' 버튼으로 프리셋을 추가하세요")
                        .font(DS.Typography.caption)
                        .foregroundColor(DS.Color.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(store.presets) { preset in presetRow(preset) }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 12)
                }
            }
        }
    }

    // MARK: - 알림 팝오버

    private var notifSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("알림 설정")
                .font(DS.Typography.tabLabel)
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
            Divider()
            Toggle(isOn: Binding(
                get: { store.notifPrefs.soundEnabled },
                set: { store.notifPrefs.soundEnabled = $0; store.saveNotifPrefs() }
            )) {
                Label("소리 알림", systemImage: "speaker.wave.2.fill").font(DS.Typography.labelMicro)
            }
            .toggleStyle(.switch).padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            Toggle(isOn: Binding(
                get: { store.notifPrefs.bannerEnabled },
                set: { store.notifPrefs.bannerEnabled = $0; store.saveNotifPrefs() }
            )) {
                Label("배너 알림", systemImage: "bell.fill").font(DS.Typography.labelMicro)
            }
            .toggleStyle(.switch).padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            Text("패널이 닫혀 있을 때도\n백그라운드에서 알림이 도착합니다.")
                .font(DS.Typography.caption).foregroundColor(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 210)
    }

    // MARK: - 프리셋 행

    @ViewBuilder
    private func presetRow(_ preset: TimerPreset) -> some View {
        let count    = store.instanceCount(presetID: preset.id)
        let isActive = count > 0
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.displayString)
                    .font(DS.Typography.numericDisplay)
                    .foregroundColor(isActive ? Color.primary : Color.primary.opacity(0.75))
                    .monospacedDigit()
                if !preset.label.isEmpty {
                    Text(preset.label)
                        .font(DS.Typography.caption)
                        // 캡션은 실측으로 대비를 맞춘 DS 메타데이터 토큰을 쓴다 (임의 알파는 라이트에서 3.5:1이었다)
                        .foregroundStyle(isActive ? DS.Color.secondary : DS.Color.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if isEditingPresets {
                HStack(spacing: 10) {
                    Button {
                        editingPreset = preset
                    } label: {
                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 18)).foregroundColor(DS.Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("프리셋 편집")
                    .accessibilityLabel("프리셋 편집")
                    .transition(.scale.combined(with: .opacity))
                    Button {
                        withAnimation(.spring(response: 0.25)) { store.removePreset(id: preset.id) }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 18)).foregroundColor(DS.Color.destructive)
                    }
                    .buttonStyle(.plain)
                    .help("프리셋 삭제")
                    .accessibilityLabel("프리셋 삭제")
                    .transition(.scale.combined(with: .opacity))
                }
            } else if isActive {
                HStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .font(DS.Typography.labelSmall)
                        .foregroundColor(DS.Color.active)
                        .modifier(VariableColorSymbolEffectIfAvailable())
                    if count > 1 {
                        Text("×\(count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(DS.Color.active.opacity(0.8))
                    }
                }
            } else {
                Image(systemName: "play.fill")
                    .font(DS.Typography.labelMicro).foregroundColor(DS.Color.tertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isActive
                      ? DS.Color.timerActive.opacity(0.15)
                      : Color.white.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            isActive
                                ? DS.Color.timerActive.opacity(0.45)
                                : Color.white.opacity(0.08),
                            lineWidth: isActive ? 1.0 : 0.5))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isEditingPresets {
                editingPreset = preset
            } else {
                withAnimation(.spring(response: 0.3)) { store.addInstance(preset) }
            }
        }
        .contextMenu {
            if !isEditingPresets {
                Button {
                    withAnimation(.spring(response: 0.3)) {
                        store.addInstance(preset, looping: true)
                    }
                } label: { Label("반복 모드로 시작", systemImage: "repeat") }
            }
        }
        .animation(.spring(response: 0.25), value: count)
    }
}

// .symbolEffect(.variableColor...)는 macOS 14.0+ 전용 — 배포 타깃 12.3에서는 정적 아이콘 유지
private struct VariableColorSymbolEffectIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.symbolEffect(.variableColor.iterative, isActive: true)
        } else {
            content
        }
    }
}

