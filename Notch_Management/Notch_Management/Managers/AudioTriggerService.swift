import AppKit
import AVFoundation
import Accelerate
import Combine

// Double-clap detector using AVAudioEngine input tap.
// Runs entirely independently of CameraManager's AVCaptureSession.
// All @Published mutations dispatched to main thread.
final class AudioTriggerService: ObservableObject {

    @Published private(set) var state: AudioTriggerState = .idle {
        didSet { NSLog("[Assistant] State → %@", "\(state)") }
    }
    @Published private(set) var isSleeping: Bool = false

    // 실시간 오디오 레벨 — UI 미터용 (주 스레드, ~10Hz 업데이트)
    @Published private(set) var currentRMS: Float = 0
    // 최근 1초 이내 peak — 박수 후 얼마나 올라갔는지 확인용
    @Published private(set) var peakRMS: Float = 0

    // MARK: - Diagnostic State (UI 표시용)
    @Published private(set) var micPermStatus: Int = -1      // AVAuthorizationStatus raw
    @Published private(set) var engineRunning: Bool = false
    @Published private(set) var tapFiring: Bool = false
    @Published private(set) var lastBufferDate: Date? = nil

    // MARK: - Calibration Constants
    // 실측 박수 RMS: 0.0298–0.0436 / 배경 소음: 0.0001–0.0004
    // energyThreshold: 0.028 → 실측 최솟값(0.0298)보다 낮아 모든 박수를 포착 (검증 단계)
    let    energyThreshold:  Float        = 0.028  // 박수 감지 기준 (UI 미터 표시용 public)
    private let diagThreshold:    Float        = 0.005  // 로그 출력 최소 기준
    private let minClapGap:       TimeInterval = 0.15   // 박수 간 최소 간격 (에코 방지)
    private let maxClapGap:       TimeInterval = 0.80   // 박수 간 최대 간격 (0.60→0.80 검증용 완화)
    private let cooldown:         TimeInterval = 1.50   // 더블 클랩 인식 후 재감지 억제 시간

    // MARK: - Private State

    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var tapCallbackCount = 0

    // 오디오 렌더 스레드 전용 — lock 없이 안전
    private var peakOnAudioThread: Float = 0
    private var peakResetCounter  = 0

    private let clapLock = NSLock()
    private var firstClapTime: CFAbsoluteTime?
    private var lastTriggerTime: CFAbsoluteTime = 0

    var bufferHandler: ((AVAudioPCMBuffer) -> Void)?
    /// Mic 권한 팝업 응답 완료(또는 이미 결정된 상태) 후 호출 — Speech 권한 순차 요청에 사용
    var onMicPermissionResolved: (() -> Void)?

    // MARK: - Init

    init() {
        NSLog("[Assistant] AudioTriggerService init — threshold: %.2f", energyThreshold)
    }

    deinit {
        NSLog("[Assistant] AudioTriggerService deinit — DEALLOCATED")
    }

    // MARK: - Public API

    /// 마이크 캡처 중인지. 유휴 상태 검증 테스트가 관찰한다.
    var isCapturing: Bool { tapInstalled || engine.isRunning }

    /// 음성 트리거를 시작한다.
    ///
    /// **기본적으로 아무 일도 하지 않는다.** 사용자가 `VoiceTriggerSettings`로 명시적으로
    /// 켜고, 런타임 모드가 마이크를 허용할 때만 실제로 마이크를 연다.
    /// 패널 표시와 완전히 분리되어 있다 — 패널이 떠도 opt-in 없이는 마이크가 열리지 않는다.
    ///
    /// - Parameter permitted: 캡처 허용 여부. 기본값은 모드 + 사용자 설정 판정.
    func start(permitted: Bool = VoiceTriggerSettings.shouldStartCapture()) {
        guard permitted else {
            NSLog("[Assistant] start() skipped — voice trigger not enabled by user")
            setStateOnMain(.idle)
            return
        }
        // 중복 기동 방지 — start()를 반복 호출해도 tap/engine이 겹치지 않는다.
        guard !isCapturing else {
            NSLog("[Assistant] start() skipped — already capturing")
            return
        }
        requestPermissionAndStart()
    }

    private func requestPermissionAndStart() {
        // ── 프로세스 진단 ──────────────────────────────────────────────
        NSLog("[Assistant] start() — thread: %@", Thread.current.description)
        NSLog("[Assistant] bundle identifier: %@", Bundle.main.bundleIdentifier ?? "nil")
        NSLog("[Assistant] bundle path: %@", Bundle.main.bundlePath)
        NSLog("[Assistant] process name: %@", ProcessInfo.processInfo.processName)
        NSLog("[Assistant] executable: %@",
              ProcessInfo.processInfo.arguments.first ?? "nil")
        let hasMicKey = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
        let hasLSUI   = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") != nil
        NSLog("[Assistant] plist — NSMicrophoneUsageDescription: %d  LSUIElement: %d", hasMicKey, hasLSUI)

        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        NSLog("[Assistant] current authorizationStatus: %d (0=notDetermined 1=restricted 2=denied 3=authorized)",
              status.rawValue)
        DispatchQueue.main.async { self.micPermStatus = status.rawValue }

        switch status {
        case .authorized:
            NSLog("[Assistant] Mic already authorized — proceeding to engine start")
            DispatchQueue.main.async {
                self.installAndStart()
                self.onMicPermissionResolved?()
            }

        case .notDetermined:
            // TCC 다이얼로그가 보이도록 .regular로 일시 전환하되,
            // 응답 후에는 기존 activation policy를 정확히 복원합니다.
            DispatchQueue.main.async {
                let previousPolicy = NSApp.activationPolicy()
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                NSLog("[Assistant] Triggering AVCaptureDevice.requestAccess (policy=regular)")
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    let postStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                    NSLog("[Assistant] requestAccess callback — granted: %d  postStatus: %d",
                          granted, postStatus.rawValue)
                    DispatchQueue.main.async {
                        self?.micPermStatus = postStatus.rawValue
                        NSApp.setActivationPolicy(previousPolicy)
                        if granted {
                            self?.installAndStart()
                        } else {
                            NSLog("[Assistant] Mic denied — engine will not start")
                        }
                        // activation policy 복원 후 Speech 권한 요청 (팝업 충돌 방지)
                        self?.onMicPermissionResolved?()
                    }
                }
            }

        default:
            NSLog("[Assistant] Mic permission DENIED — go to Privacy & Security > Microphone")
            setStateOnMain(.error("마이크 권한 없음"))
            DispatchQueue.main.async { self.onMicPermissionResolved?() }
        }
    }

    func stop() {
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        if engine.isRunning { engine.stop() }
        setStateOnMain(.idle)
    }

    func advanceToListening() {
        guard state == .triggered else { return }
        setStateOnMain(.listening)
    }

    func advanceToCommandReady() {
        guard state == .listening else { return }
        NSLog("[Assistant] advanceToCommandReady — entering commandReady state")
        setStateOnMain(.commandReady)
    }

    func enterSleep(duration: TimeInterval) {
        NSLog("[Assistant] enterSleep — disabling trigger for %.0fs", duration)
        isSleeping = true
        setStateOnMain(.idle)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            NSLog("[Assistant] Sleep ended — resuming trigger detection")
            self?.isSleeping = false
        }
    }

    func resetToIdle() {
        setStateOnMain(.idle)
    }

    // UI 파이프라인 검증용 디버그 버튼에서 호출
    func simulateDoubleClapForDebug() {
        NSLog("[Assistant] DEBUG: simulating double clap — calling onDoubleClapDetected()")
        DispatchQueue.main.async { self.onDoubleClapDetected() }
    }

    // MARK: - Engine Setup

    private func installAndStart() {
        guard !tapInstalled else { NSLog("[Assistant] Tap already installed"); return }

        let input  = engine.inputNode
        // tap 중복 설치 방지 — 권한 콜백이 두 번 도착하거나 start()가 겹쳐도
        // AVAudioEngine에 tap이 두 개 걸리지 않는다.
        guard !tapInstalled else {
            NSLog("[Assistant] installAndStart skipped — tap already installed")
            return
        }
        let format = input.outputFormat(forBus: 0)
        NSLog("[Assistant] Format — %.0f Hz, %d ch", format.sampleRate, format.channelCount)
        guard format.sampleRate > 0 else {
            setStateOnMain(.error("Invalid audio format"))
            return
        }

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, _ in
            self?.processTap(buf)
        }
        tapInstalled = true

        do {
            try engine.start()
            let running = engine.isRunning
            NSLog("[Assistant] Engine running — isRunning: %d", running)
            DispatchQueue.main.async { self.engineRunning = running }
        } catch {
            NSLog("[Assistant] Engine start FAILED: %@", error.localizedDescription)
            input.removeTap(onBus: 0); tapInstalled = false
            setStateOnMain(.error(error.localizedDescription))
        }
    }

    // MARK: - Audio Render Thread

    private func processTap(_ buf: AVAudioPCMBuffer) {
        tapCallbackCount += 1
        guard let ch = buf.floatChannelData, buf.frameLength > 0 else {
            NSLog("[Assistant] Tap #%d — empty buffer (frameLength=0 or no channelData)", tapCallbackCount)
            return
        }

        var rms: Float = 0
        vDSP_rmsqv(ch[0], 1, &rms, vDSP_Length(buf.frameLength))

        // Peak tracking (리셋: 100버퍼 ≈ 10초)
        if rms > peakOnAudioThread { peakOnAudioThread = rms }
        peakResetCounter += 1
        if peakResetCounter >= 100 { peakOnAudioThread = 0; peakResetCounter = 0 }

        // UI 미터 + 진단 상태 업데이트 — 매 3번째 버퍼 (≈3Hz)
        if tapCallbackCount % 3 == 0 {
            let rmsSnapshot  = rms
            let peakSnapshot = peakOnAudioThread
            let now          = Date()
            DispatchQueue.main.async { [weak self] in
                self?.currentRMS     = rmsSnapshot
                self?.peakRMS        = peakSnapshot
                self?.tapFiring      = true
                self?.lastBufferDate = now
            }
        }

        // 주기적 alive 로그 (처음 5번 + 매 200번째) — 첫 5개는 버퍼 상세 포함
        let shouldLog = tapCallbackCount <= 5 || tapCallbackCount % 200 == 0
        if shouldLog {
            let firstSample = ch[0][0]
            NSLog("[Assistant] Tap #%d — frameLen: %u  sample[0]: %.6f  RMS: %.6f",
                  tapCallbackCount, buf.frameLength, firstSample, rms)
        }

        // 서브임계 (배경 소음 이상, 임계 미만) — 박수 후보 추적
        if rms > diagThreshold && rms <= energyThreshold {
            NSLog("[Assistant] [CLAP?] Sub-threshold — RMS: %.4f (%.0f%% of threshold %.4f)",
                  rms, rms / energyThreshold * 100, energyThreshold)
        }

        // 임계 초과 → 더블 클랩 타이밍 검사
        if rms > energyThreshold {
            NSLog("[Assistant] [CLAP!] Threshold crossed — RMS: %.4f (threshold: %.4f)", rms, energyThreshold)
            checkClapTiming()
        }

        bufferHandler?(buf)
    }

    private func checkClapTiming() {
        let now = CFAbsoluteTimeGetCurrent()
        clapLock.lock()
        defer { clapLock.unlock() }

        // ① 쿨다운 중 → 무시
        let sinceTrigger = now - lastTriggerTime
        guard sinceTrigger > cooldown else {
            NSLog("[Assistant] [CLAP] Ignored — cooldown active (%.2fs remaining)", cooldown - sinceTrigger)
            return
        }

        if let first = firstClapTime {
            let gap = now - first

            if gap < minClapGap {
                // ② 너무 빠름 — 에코·공명 가능성
                NSLog("[Assistant] [CLAP] ② Ignored — too soon (gap %.3fs < min %.2fs, likely echo)", gap, minClapGap)

            } else if gap > maxClapGap {
                // ③ 너무 늦음 — 첫 박수로 리셋
                NSLog("[Assistant] [CLAP] ② Ignored — too late (gap %.3fs > max %.2fs) → reset, treating as ①", gap, maxClapGap)
                firstClapTime = now

            } else {
                // ④ 유효 간격 → 더블 클랩 확정
                firstClapTime = nil; lastTriggerTime = now
                NSLog("[Assistant] [CLAP] ② Second clap confirmed — gap %.3fs (valid %.2f–%.2f) → DOUBLE CLAP ✓",
                      gap, minClapGap, maxClapGap)
                DispatchQueue.main.async { [weak self] in self?.onDoubleClapDetected() }
            }
        } else {
            // ⑤ 첫 번째 박수 기록
            NSLog("[Assistant] [CLAP] ① First clap detected — RMS exceeded threshold, waiting for second")
            firstClapTime = now
        }
    }

    // MARK: - Main Thread

    private func onDoubleClapDetected() {
        guard !isSleeping else {
            NSLog("[Assistant] onDoubleClapDetected() — suppressed (sleep mode active)")
            return
        }
        NSLog("[Assistant] onDoubleClapDetected() — setting state = .triggered")
        state = .triggered
        DustEventBus.shared.post(.clapDetected)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard self?.state == .triggered else { return }
            NSLog("[Assistant] Trigger timeout — reverting to idle")
            self?.state = .idle
        }
    }

    private func setStateOnMain(_ newState: AudioTriggerState) {
        DispatchQueue.main.async { [weak self] in self?.state = newState }
    }
}
