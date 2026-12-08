import AVFoundation
import AppKit
import Combine
import CoreImage
import ImageIO           // CGImageDestination — 스레드 안전 이미지 인코딩

// MARK: - CameraManager

class CameraManager: NSObject, ObservableObject {

    @Published var isRunning: Bool         = false
    @Published var permissionGranted: Bool = false
    @Published var isRecording: Bool       = false
    @Published var lastSaveInfo: String?   = nil
    @Published var saveFolderURL: URL

    // MARK: - 저장 폴더 북마크 키 (Security-Scoped Bookmark)
    private static let saveFolderBookmarkKey = "cameraSaveFolderBookmark_v1"

    let session = AVCaptureSession()
    // HandGestureService가 구독하는 실시간 프레임 채널 (비복사, 참조 전달)
    let frameSubject = PassthroughSubject<CVPixelBuffer, Never>()

    private var deviceInput:     AVCaptureDeviceInput?
    private var audioInput:      AVCaptureDeviceInput?
    private var videoDataOutput: AVCaptureVideoDataOutput?
    private var movieFileOutput: AVCaptureMovieFileOutput?

    // ── 전용 직렬 세션 큐 ──────────────────────────────────────────────
    // 근본 원인 수정:
    //   startSession() / stopSession() / startRecording() 이 모두
    //   DispatchQueue.global(concurrent) 에 디스패치되면, 두 작업이
    //   동시에 실행되어 각각 beginConfiguration() 내부 락을 획득한 채
    //   상대방이 해제하길 기다리는 데드락이 발생한다.
    //   이 상태에서 메인 스레드가 session.isRunning 을 읽으려 하면
    //   동일한 내부 락 대기 → 비치볼 → 앱 완전 먹통.
    //
    // 해결: 단일 직렬 큐로 모든 세션 작업을 직렬화
    //   → start / stop 은 절대 동시 실행되지 않음, 데드락 원천 차단.
    private let sessionQueue = DispatchQueue(
        label: "com.notchisland.camera.session",
        qos: .userInitiated
    )

    // 최신 카메라 프레임 — pixelBufferLock 하에서만 읽기/쓰기
    private var latestPixelBuffer: CVPixelBuffer?
    private let pixelBufferLock = NSLock()

    // 진행 중인 capturePhoto 작업 추적 — stopSession() 이 race 없이 대기하기 위함
    private let captureGroup = DispatchGroup()

    // 스틸 캡처 전용 CPU CIContext (static — 앱 수명 동안 1회만 생성)
    // GPU 컨텍스트는 SwiftUI Metal 파이프라인과 GPU 명령 큐를 공유해 사진 촬영 시
    // 메인 스레드 렌더링과 직렬화 충돌을 일으킬 수 있다.
    private static let photoCIContext = CIContext(options: [.useSoftwareRenderer: true])

    private var justGranted: Bool = false

    // MARK: - Init

    override init() {
        // ── 저장 폴더 초기화 (Phase C1: SecureFolderStorage로 통합) ──
        saveFolderURL = SecureFolderStorage.resolveOrFallback(
            key: Self.saveFolderBookmarkKey,
            fallback: SecureFolderStorage.applicationSupportURL(appending: "NotchIsland/Camera")
        )

        super.init()
        checkPermission()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        // AVCaptureSession 런타임 오류/인터럽션 핸들러 등록
        // macOS 15 에서 notification 이름 API 변경 → #available 으로 분기
        let runtimeErrNote: NSNotification.Name
        let wasInterruptedNote: NSNotification.Name
        let interruptionEndedNote: NSNotification.Name
        if #available(macOS 15.0, *) {
            runtimeErrNote        = AVCaptureSession.runtimeErrorNotification
            wasInterruptedNote    = AVCaptureSession.wasInterruptedNotification
            interruptionEndedNote = AVCaptureSession.interruptionEndedNotification
        } else {
            runtimeErrNote        = .AVCaptureSessionRuntimeError
            wasInterruptedNote    = .AVCaptureSessionWasInterrupted
            interruptionEndedNote = .AVCaptureSessionInterruptionEnded
        }
        NotificationCenter.default.addObserver(self, selector: #selector(handleSessionRuntimeError),
                                               name: runtimeErrNote, object: session)
        NotificationCenter.default.addObserver(self, selector: #selector(handleSessionWasInterrupted),
                                               name: wasInterruptedNote, object: session)
        NotificationCenter.default.addObserver(self, selector: #selector(handleSessionInterruptionEnded),
                                               name: interruptionEndedNote, object: session)
    }

    @objc private func appDidBecomeActive() { checkPermission() }

    // MARK: - AVCaptureSession 런타임 이벤트 핸들러
    // 모두 sessionQueue 를 통해 직렬 실행 → 다른 start/stop 과 충돌 없음

    @objc private func handleSessionRuntimeError(_ notification: Notification) {
        let err = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
        NSLog("[Notch] AVCaptureSession runtime error: %@", err?.localizedDescription ?? "unknown")
        sessionQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.permissionGranted, !self.session.isRunning else { return }
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
        }
    }

    @objc private func handleSessionWasInterrupted(_ notification: Notification) {
        NSLog("[Notch] AVCaptureSession was interrupted")
        DispatchQueue.main.async { [weak self] in self?.isRunning = false }
    }

    @objc private func handleSessionInterruptionEnded(_ notification: Notification) {
        NSLog("[Notch] AVCaptureSession interruption ended — restarting")
        sessionQueue.async { [weak self] in
            guard let self, self.permissionGranted, !self.session.isRunning else { return }
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
        }
    }

    // MARK: - 권한 확인

    func checkPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.permissionGranted = true }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.justGranted = true }
                    self?.permissionGranted = granted
                }
            }
        default:
            DispatchQueue.main.async { self.permissionGranted = false }
        }
    }

    // MARK: - 세션 제어

    func startSession() {
        guard permissionGranted else { return }
        let delay: Double = justGranted ? 0.8 : 0.0
        justGranted = false

        // sessionQueue(직렬)에 디스패치 → stopSession() 과 절대 동시 실행 안 됨.
        // session.isRunning 체크를 큐 내부로 이동해 TOCTOU 레이스도 제거.
        sessionQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.configureSession()
            self.session.startRunning()
            DispatchQueue.main.async { self.isRunning = self.session.isRunning }
        }
    }

    private func configureSession() {
        // 이 메서드는 항상 sessionQueue 에서만 호출된다.
        session.beginConfiguration()
        session.sessionPreset = .high

        let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                  ?? AVCaptureDevice.default(for: .video)

        guard let camera,
              let vInput = try? AVCaptureDeviceInput(device: camera) else {
            session.commitConfiguration()
            return
        }
        if session.canAddInput(vInput) {
            session.addInput(vInput)
            deviceInput = vInput
        }

        let vdo = AVCaptureVideoDataOutput()
        vdo.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        vdo.alwaysDiscardsLateVideoFrames = true
        vdo.setSampleBufferDelegate(
            self,
            queue: DispatchQueue(label: "com.notchisland.camera.frames", qos: .utility)
        )
        if session.canAddOutput(vdo) {
            session.addOutput(vdo)
            videoDataOutput = vdo
        }

        let mfo = AVCaptureMovieFileOutput()
        if session.canAddOutput(mfo) {
            session.addOutput(mfo)
            movieFileOutput = mfo
        }

        session.commitConfiguration()
    }

    func stopSession() {
        // isRecording / movieFileOutput 은 메인 스레드에서 안전하게 읽음
        if isRecording { movieFileOutput?.stopRecording() }

        let group = captureGroup
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }

            // capturePhoto 완료 대기 (최대 1초) — 이미지 처리 도중 세션을 끊지 않기 위함
            _ = group.wait(timeout: .now() + 1.0)

            // ━━━ 교착 방지: inputs/outputs 을 stopRunning() 보다 먼저 제거 ━━━
            //
            // stopRunning() 내부에서 AVCaptureSession 은 @synchronized 락을 보유한 채로
            // 각 output 에 graphWillStopForSession:error: 를 호출한다.
            // AVCaptureMovieFileOutput 은 이 콜백에서
            //   performSelector:onThread:mainThread:waitUntilDone:YES
            // 로 메인 스레드 작업을 동기 대기한다.
            //
            // 한편 메인 스레드는 CA 트랜잭션 flush 중 AVCaptureVideoPreviewLayer.dealloc →
            // setSession:nil → removeVideoPreviewLayer: → commitConfiguration →
            // _doSessionUpdates → objc_sync_enter 로 동일한 세션 락을 기다린다.
            //
            // 결과: sessionQueue ↔ 메인 스레드가 서로를 기다리는 교착 → 비치볼.
            //
            // 해결: stopRunning() 호출 전에 beginConfiguration/commitConfiguration 으로
            // 모든 inputs/outputs 를 제거한다. 그러면 graphWillStopForSession: 콜백 대상이
            // 없어져 performSelector:onThread:mainThread:waitUntilDone:YES 가 발생하지 않는다.
            self.session.beginConfiguration()
            [self.videoDataOutput, self.movieFileOutput]
                .compactMap { $0 }
                .forEach { self.session.removeOutput($0) }
            [self.deviceInput, self.audioInput]
                .compactMap { $0 }
                .forEach { self.session.removeInput($0) }
            self.videoDataOutput = nil
            self.movieFileOutput = nil
            self.deviceInput     = nil
            self.audioInput      = nil
            self.session.commitConfiguration()

            // inputs/outputs 가 없으므로 stopRunning() 은 메인 스레드를 기다리지 않음
            self.session.stopRunning()

            DispatchQueue.main.async { self.isRunning = false }
        }
    }

    func toggleSession() { isRunning ? stopSession() : startSession() }

    // MARK: - 사진 캡처
    //
    // ▶ 흐름
    //   capturePhoto()        [main]      — captureGroup.enter 후 즉시 반환
    //     └─ global.async     [background] — 버퍼 복사 → CIContext 렌더 → PNG 인코딩 → 저장
    //          └─ main.async  [main]       — 토스트 표시
    //
    // capturePhoto 는 session 설정을 변경하지 않으므로 sessionQueue 외부에서 실행해도 안전.
    // captureGroup 으로 stopSession(sessionQueue) 과의 순서를 보장한다.

    func capturePhoto() {
        let group = captureGroup
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { group.leave() }
            guard let self else { return }

            // pb 수명을 IIFE 안으로 한정 → copyPixelBuffer 직후 IOSurface 풀 즉시 반환
            let pbCopy: CVPixelBuffer? = {
                self.pixelBufferLock.lock()
                defer { self.pixelBufferLock.unlock() }
                guard let pb = self.latestPixelBuffer else { return nil }
                return Self.copyPixelBuffer(pb)
            }()
            guard let pbCopy else {
                NSLog("[Notch] capturePhoto: 프레임 없음 또는 버퍼 복사 실패")
                return
            }

            let ci = CIImage(cvPixelBuffer: pbCopy)
            guard let cg = Self.photoCIContext.createCGImage(ci, from: ci.extent) else {
                NSLog("[Notch] capturePhoto: CIContext.createCGImage 실패")
                return
            }

            guard let url = self.makeFileURL(ext: "png") else {
                NSLog("[Notch] capturePhoto: 저장 경로 생성 실패")
                return
            }
            guard let data = Self.pngDataThreadSafe(from: cg) else {
                NSLog("[Notch] capturePhoto: PNG 인코딩 실패")
                return
            }

            do {
                try data.write(to: url, options: .atomic)
                NSLog("[Notch] capturePhoto: 저장 완료 → %@", url.path)
                DispatchQueue.main.async { self.showToast("사진 저장됨: \(url.lastPathComponent)") }
            } catch {
                NSLog("[Notch] capturePhoto: 파일 쓰기 실패 — %@", error.localizedDescription)
            }
        }
    }

    // MARK: - PNG 인코딩 (ImageIO — 스레드 안전)

    private static func pngDataThreadSafe(from cg: CGImage) -> Data? {
        let buf = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buf, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest) ? (buf as Data) : nil
    }

    // MARK: - 픽셀 버퍼 독립 복사

    private static func copyPixelBuffer(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let w   = CVPixelBufferGetWidth(src)
        let h   = CVPixelBufferGetHeight(src)
        let fmt = CVPixelBufferGetPixelFormatType(src)

        var dst: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, fmt, nil, &dst) == kCVReturnSuccess,
              let dst else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }

        if CVPixelBufferIsPlanar(src) {
            let planes = CVPixelBufferGetPlaneCount(src)
            for i in 0..<planes {
                guard let s = CVPixelBufferGetBaseAddressOfPlane(src, i),
                      let d = CVPixelBufferGetBaseAddressOfPlane(dst, i) else { continue }
                memcpy(d, s, CVPixelBufferGetBytesPerRowOfPlane(src, i)
                             * CVPixelBufferGetHeightOfPlane(src, i))
            }
        } else {
            guard let s = CVPixelBufferGetBaseAddress(src),
                  let d = CVPixelBufferGetBaseAddress(dst) else { return nil }
            memcpy(d, s, CVPixelBufferGetBytesPerRow(src) * h)
        }
        return dst
    }

    // MARK: - 동영상 녹화

    func startRecording() {
        // isRecording / movieFileOutput 은 메인 스레드에서 안전하게 읽음
        guard !isRecording, let mfo = movieFileOutput else { return }

        // sessionQueue 로 직렬화 → stopSession 과 beginConfiguration 충돌 방지
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.audioInput == nil,
               let mic = AVCaptureDevice.default(for: .audio),
               let ai  = try? AVCaptureDeviceInput(device: mic) {
                self.session.beginConfiguration()
                if self.session.canAddInput(ai) { self.session.addInput(ai); self.audioInput = ai }
                self.session.commitConfiguration()
            }
            guard let url = self.makeFileURL(ext: "mov") else { return }
            mfo.startRecording(to: url, recordingDelegate: self)
            DispatchQueue.main.async { self.isRecording = true }
        }
    }

    func stopRecording() {
        guard isRecording, let mfo = movieFileOutput else { return }
        mfo.stopRecording()
    }

    func toggleRecording() { isRecording ? stopRecording() : startRecording() }

    // MARK: - 저장 폴더 관리

    /// Finder 에서 저장 폴더 열기 (폴더가 없으면 생성 후 열기)
    func openSaveFolder() {
        let url = saveFolderURL
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// NSOpenPanel 로 저장 폴더 변경 — Security-Scoped Bookmark 저장
    func chooseSaveFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title                = "카메라 저장 폴더 선택"
        panel.canChooseFiles       = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Security-Scoped Bookmark 저장 (샌드박스 재시작 후에도 접근 유지)
        if let bm = try? url.bookmarkData(options: .withSecurityScope,
                                          includingResourceValuesForKeys: nil,
                                          relativeTo: nil) {
            UserDefaults.standard.set(bm, forKey: Self.saveFolderBookmarkKey)
        }

        saveFolderURL = url
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    // MARK: - 파일 경로 생성

    private func makeFileURL(ext: String) -> URL? {
        let now     = Date()
        let dayFmt  = DateFormatter(); dayFmt.dateFormat  = "yyyy-MM-dd"
        let timeFmt = DateFormatter(); timeFmt.dateFormat = "HHmmss"
        // 날짜별 하위 폴더: <saveFolderURL>/<yyyy-MM-dd>/
        let folder  = saveFolderURL.appendingPathComponent(dayFmt.string(from: now),
                                                           isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            NSLog("[Notch] makeFileURL: 폴더 생성 실패 — %@", error.localizedDescription)
            return nil
        }
        let prefix = (ext == "mov") ? "video" : "photo"
        return folder.appendingPathComponent("\(prefix)_\(timeFmt.string(from: now)).\(ext)")
    }

    // MARK: - 토스트

    private func showToast(_ message: String) {
        lastSaveInfo = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.lastSaveInfo == message { self?.lastSaveInfo = nil }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        pixelBufferLock.lock()
        latestPixelBuffer = pb
        pixelBufferLock.unlock()
        frameSubject.send(pb)  // HandGestureService 구독 — 복사 없이 참조 전달
    }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        DispatchQueue.main.async {
            self.isRecording = false
            if error == nil {
                self.showToast("동영상 저장됨: \(url.lastPathComponent)")
            } else {
                NSLog("[Notch] recording error: %@", error!.localizedDescription)
            }
        }
    }
}

// MARK: - AVCaptureVideoPreviewLayer SwiftUI Wrapper

import SwiftUI

final class CameraPreviewHostView: NSView {
    var previewLayer: AVCaptureVideoPreviewLayer?

    override func layout() {
        super.layout()
        previewLayer?.frame = bounds
    }
}

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    var mirrored: Bool = true

    func makeNSView(context: Context) -> CameraPreviewHostView {
        let view = CameraPreviewHostView()
        view.wantsLayer = true

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = view.bounds

        if mirrored {
            previewLayer.transform = CATransform3DMakeScale(-1, 1, 1)
        }

        view.layer?.addSublayer(previewLayer)
        view.previewLayer = previewLayer
        return view
    }

    func updateNSView(_ nsView: CameraPreviewHostView, context: Context) {
        guard let previewLayer = nsView.previewLayer else { return }
        previewLayer.transform = mirrored
            ? CATransform3DMakeScale(-1, 1, 1)
            : CATransform3DIdentity
    }

    // Belt-and-suspenders: SwiftUI 가 뷰를 해체할 때 CA 트랜잭션이
    // AVCaptureVideoPreviewLayer 를 해제하기 전에 session 연결을 직접 끊는다.
    // 이렇게 하면 main thread 측 deadlock 진입점인
    //   AVCaptureVideoPreviewLayer.dealloc → setSession:nil → _doSessionUpdates
    //   → objc_sync_enter (@synchronized 세션 락 대기)
    // 경로가 완전히 차단된다.
    static func dismantleNSView(_ nsView: CameraPreviewHostView, coordinator: Coordinator) {
        nsView.previewLayer?.session = nil
        nsView.previewLayer?.removeFromSuperlayer()
        nsView.previewLayer = nil
    }
}
