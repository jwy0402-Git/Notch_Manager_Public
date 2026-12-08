import SwiftUI
import AVFoundation

// MARK: - MirrorView

struct MirrorView: View {
    @ObservedObject var cameraManager: CameraManager
    @State private var isMirrored: Bool        = true
    @State private var shutterFlash: Bool      = false
    @State private var showFolderPopover: Bool = false

    var body: some View {
        ZStack {
            if !cameraManager.permissionGranted {
                permissionDeniedView
            } else if cameraManager.isRunning {
                cameraContent
            } else {
                startPrompt
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .onAppear {
            cameraManager.checkPermission()
            if cameraManager.permissionGranted {
                cameraManager.startSession()
            }
        }
        .onDisappear {
            cameraManager.stopSession()
        }
    }

    // MARK: - 카메라 실행 중

    private var cameraContent: some View {
        ZStack {
            // ── 프리뷰 ────────────────────────────────────────────
            CameraPreviewView(session: cameraManager.session, mirrored: isMirrored)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // ── 셔터 플래시 효과 ──────────────────────────────────
            Color.white
                .opacity(shutterFlash ? 0.6 : 0)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.25), value: shutterFlash)

            // ── 녹화 중 빨간 점 (좌상단) ──────────────────────────
            if cameraManager.isRecording {
                VStack {
                    HStack {
                        RecordingIndicator()
                            .padding(10)
                        Spacer()
                    }
                    Spacer()
                }
            }

            // ── 저장 완료 토스트 ──────────────────────────────────
            if let info = cameraManager.lastSaveInfo {
                VStack {
                    Spacer()
                    Text(info)
                        .font(DS.Typography.captionMedium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .padding(.bottom, 56)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .animation(.easeInOut(duration: 0.3), value: info)
                }
            }

            // ── 컨트롤 버튼 (하단) ────────────────────────────────
            VStack {
                Spacer()
                HStack(spacing: 14) {
                    // 미러 반전
                    controlButton(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                        isMirrored.toggle()
                    }

                    // 사진 촬영 (셔터)
                    shutterButton

                    // 동영상 녹화 / 정지
                    recordButton

                    // 저장 폴더 (팝오버)
                    folderButton

                    // 카메라 중지
                    controlButton(icon: "xmark.circle.fill", tint: .red.opacity(0.85)) {
                        cameraManager.stopSession()
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 폴더 버튼 (팝오버)

    private var folderButton: some View {
        Button {
            showFolderPopover.toggle()
        } label: {
            Image(systemName: "folder.fill")
                .font(.system(size: 16))
                .foregroundColor(DS.Color.primary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help("저장 위치 설정")
        .accessibilityLabel("저장 위치 설정")
        .popover(isPresented: $showFolderPopover, arrowEdge: .bottom) {
            saveFolderPopoverContent
        }
    }

    private var saveFolderPopoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 헤더 ──────────────────────────────────────────────
            Label("저장 위치", systemImage: "folder")
                .font(DS.Typography.captionSemibold)
                .foregroundColor(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

            Divider()
                .padding(.horizontal, 8)

            // ── 현재 경로 표시 ────────────────────────────────────
            HStack(spacing: 6) {
                Image(systemName: "internaldrive")
                    .font(DS.Typography.labelMicro)
                    .foregroundColor(.secondary)
                Text(cameraManager.saveFolderURL.abbreviatingWithTilde)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(3)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()
                .padding(.horizontal, 8)

            // ── 버튼 ──────────────────────────────────────────────
            VStack(spacing: 4) {
                popoverActionButton(
                    icon: "folder.badge.magnifyingglass",
                    label: "Finder에서 열기"
                ) {
                    cameraManager.openSaveFolder()
                    showFolderPopover = false
                }

                popoverActionButton(
                    icon: "folder.badge.gear",
                    label: "저장 경로 변경…"
                ) {
                    showFolderPopover = false
                    // NSOpenPanel 은 runModal() 이므로 팝오버 닫힌 뒤 실행
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        cameraManager.chooseSaveFolder()
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 260)
    }

    private func popoverActionButton(icon: String, label: String,
                                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: icon)
                .font(DS.Typography.tabIcon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 셔터 버튼

    private var shutterButton: some View {
        Button {
            // 플래시 효과 — Task로 SwiftUI @State 를 안전하게 변경 (뷰가 사라진 뒤 실행돼도 무해)
            shutterFlash = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                shutterFlash = false
            }
            cameraManager.capturePhoto()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(.white, lineWidth: 3)
                    .frame(width: 44, height: 44)
                Circle()
                    .fill(.white)
                    .frame(width: 34, height: 34)
            }
        }
        .buttonStyle(.plain)
        .help("사진 촬영")
        .accessibilityLabel("사진 촬영")
    }

    // MARK: - 녹화 버튼

    private var recordButton: some View {
        Button { cameraManager.toggleRecording() } label: {
            ZStack {
                Circle()
                    .strokeBorder(.white.opacity(0.7), lineWidth: 2.5)
                    .frame(width: 44, height: 44)
                if cameraManager.isRecording {
                    // 정지 아이콘 (사각형)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.red)
                        .frame(width: 16, height: 16)
                } else {
                    // 녹화 시작 아이콘 (빨간 원)
                    Circle()
                        .fill(Color.red)
                        .frame(width: 28, height: 28)
                }
            }
        }
        .buttonStyle(.plain)
        .help(cameraManager.isRecording ? "녹화 중지" : "녹화 시작")
        .accessibilityLabel(cameraManager.isRecording ? "녹화 중지" : "녹화 시작")
    }

    // MARK: - 시작 프롬프트

    private var startPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundStyle(DS.Color.tertiary)
            Text("카메라 미러")
                .font(DS.Typography.labelMedium)
                .foregroundStyle(DS.Color.secondary)
            Text("노치 아래 거울처럼 사용합니다")
                .font(DS.Typography.caption)
                .foregroundColor(DS.Color.tertiary)

            Button("카메라 시작") {
                cameraManager.startSession()
            }
            .buttonStyle(.borderedProminent)
            .font(DS.Typography.tabIcon)

            // ── 저장 경로 ──────────────────────────────────────────
            VStack(spacing: 6) {
                Divider()
                    .background(Color.white.opacity(0.12))

                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(DS.Typography.caption)
                        .foregroundColor(DS.Color.tertiary)
                    Text(cameraManager.saveFolderURL.abbreviatingWithTilde)
                        .font(DS.Typography.monoSmall)
                        .foregroundColor(DS.Color.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 8) {
                    Button {
                        cameraManager.openSaveFolder()
                    } label: {
                        Label("Finder 열기", systemImage: "folder.badge.magnifyingglass")
                            .font(DS.Typography.caption)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        cameraManager.chooseSaveFolder()
                    } label: {
                        Label("경로 변경", systemImage: "folder.badge.gear")
                            .font(DS.Typography.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
    }

    // MARK: - 권한 없음

    private var permissionDeniedView: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.badge.ellipsis")
                .font(.system(size: 36, weight: .ultraLight))
                .foregroundColor(DS.Color.destructive)
            Text("카메라 접근 권한이 없습니다")
                .font(DS.Typography.tabIcon)
                .foregroundStyle(DS.Color.secondary)
            Button("시스템 설정 열기") {
                NSWorkspace.shared.open(
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
                )
            }
            .buttonStyle(.bordered)
            .font(DS.Typography.labelMicro)
        }
    }

    // MARK: - 공통 컨트롤 버튼

    private func controlButton(icon: String,
                                tint: Color = .white,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(tint == .white ? Color.primary : tint)
                .frame(width: 40, height: 40)
                .background(DS.Material.hud)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 녹화 중 표시기

private struct RecordingIndicator: View {
    @State private var visible = true

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .opacity(visible ? 1 : 0.2)
            Text("REC")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.55))
        .clipShape(Capsule())
        .onAppear {
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                visible = false
            }
        }
    }
}
