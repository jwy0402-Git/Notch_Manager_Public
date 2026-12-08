import Speech
import AVFoundation
import Combine

// Phase 2 (fix): wake phrase 세션과 command 세션을 분리 실행
// - 활성 세션 중 중복 트리거 무시 (isListening || isTransitioning)
// - wake phrase 매칭 후 세션 종료 → 400ms 딜레이 → 빈 transcript로 command 세션 시작
// - wake phrase 오인식 변형 허용 매칭
final class SpeechRecognitionService: ObservableObject {

    @Published private(set) var isListening    = false
    @Published private(set) var isCommandMode  = false
    @Published private(set) var transcript     = ""
    @Published private(set) var detectedCommand: String? = nil

    private weak var audioTrigger: AudioTriggerService?
    private var cancellables = Set<AnyCancellable>()

    // en-US 우선, 없으면 시스템 기본 locale
    private let recognizer: SFSpeechRecognizer? =
        SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()

    // audio render thread에서 append 호출 — NSLock으로 보호
    private let requestLock = NSLock()
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var timeoutWork: DispatchWorkItem?

    // 세션 전환 중 플래그 — 300~500ms 딜레이 구간의 중복 트리거 / 잔류 결과 차단
    private var isTransitioning = false

    private let wakeTimeout: TimeInterval = 7
    private let commandTimeout: TimeInterval = 5

    // 오인식 변형 허용 목록 — 긴 것부터 (부분 매칭 오탐 방지)
    private let wakeVariants: [String] = [
        "dust wake up",
        "just wake up",
        "does wake up",
        "dust wake",
        "wake up",
    ]

    init() {
        let avail = recognizer?.isAvailable == true
        NSLog("[Speech] init — recognizer available: %d, locale: %@",
              avail, recognizer?.locale.identifier ?? "nil")
    }

    var isRecognizerAvailable: Bool { recognizer?.isAvailable == true }
    var modelDescription: String {
        guard let recognizer else { return "Unavailable" }
        if #available(macOS 13, *), recognizer.supportsOnDeviceRecognition {
            return "On-device Speech"
        }
        return "Apple Speech"
    }
    var recognitionDescription: String {
        "\(recognizer?.locale.identifier ?? "Unknown locale") · live STT"
    }

    // MARK: - Public API

    func wire(to trigger: AudioTriggerService) {
        audioTrigger = trigger
        trigger.bufferHandler = { [weak self] buf in self?.appendBuffer(buf) }
        trigger.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.handleTriggerState(state) }
            .store(in: &cancellables)
        NSLog("[Speech] Wired to AudioTriggerService")
    }

    func requestAuthorization() {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard PermissionRequestPolicy.shouldRequest(status.permissionState) else {
            NSLog("[Speech] Authorization already determined: %d", status.rawValue)
            return
        }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                NSLog("[Speech] Authorization: %d (3=authorized)", status.rawValue)
            }
        }
    }

    func appendBuffer(_ buf: AVAudioPCMBuffer) {
        requestLock.lock()
        let req = activeRequest
        requestLock.unlock()
        req?.append(buf)
    }

    // MARK: - Trigger State Handling

    private func handleTriggerState(_ state: AudioTriggerState) {
        switch state {
        case .triggered:         startWakeSession()
        case .idle, .error:      stopRecognition()
        default:                 break
        }
    }

    // MARK: - Session Lifecycle

    private func startWakeSession() {
        guard !isListening, !isTransitioning else {
            NSLog("[Speech] Recognition session already active — ignoring trigger")
            return
        }
        guard let rec = recognizer, rec.isAvailable else {
            NSLog("[Speech] Recognizer unavailable — skipping")
            AssistantEventBus.shared.post(.pipelineFailed(
                stage: .listening,
                reason: "Speech recognizer is unavailable."
            ))
            return
        }
        NSLog("[Speech] Resetting recognition session for wake phrase")

        transcript      = ""
        detectedCommand = nil
        isCommandMode   = false

        let req = makeRequest(for: rec)
        requestLock.lock(); activeRequest = req; requestLock.unlock()

        isListening = true
        recognitionTask = rec.recognitionTask(with: req) { [weak self] r, e in
            DispatchQueue.main.async { self?.handleResult(r, error: e) }
        }
        audioTrigger?.advanceToListening()
        scheduleTimeout(wakeTimeout, label: "wake phrase")
        NSLog("[Speech] Wake phrase listening started")
        AssistantEventBus.shared.post(.listening)
    }

    private func startCommandSession() {
        guard let rec = recognizer, rec.isAvailable else {
            AssistantEventBus.shared.post(.pipelineFailed(
                stage: .recognizing,
                reason: "Speech recognizer became unavailable."
            ))
            return
        }

        let req = makeRequest(for: rec)
        requestLock.lock(); activeRequest = req; requestLock.unlock()

        transcript    = ""
        isListening   = true
        isCommandMode = true

        recognitionTask = rec.recognitionTask(with: req) { [weak self] r, e in
            DispatchQueue.main.async { self?.handleResult(r, error: e) }
        }
        scheduleTimeout(commandTimeout, label: "command")
        NSLog("[Speech] Command listening started — timeout: %.0fs", commandTimeout)
    }

    private func makeRequest(for rec: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if #available(macOS 13, *) {
            req.requiresOnDeviceRecognition = rec.supportsOnDeviceRecognition
            NSLog("[Speech] On-device recognition: %d", rec.supportsOnDeviceRecognition)
        }
        return req
    }

    func stopRecognition() {
        guard isListening || recognitionTask != nil || isTransitioning else { return }
        NSLog("[Speech] Recognition stopped — final transcript: \"%@\"", transcript)
        cancelSession()
        isTransitioning = false
        isListening     = false
        isCommandMode   = false
    }

    // 현재 task/request만 종료 — 모드 플래그는 건드리지 않음
    private func cancelSession() {
        timeoutWork?.cancel()
        timeoutWork = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        requestLock.lock()
        let req = activeRequest
        activeRequest = nil
        requestLock.unlock()
        req?.endAudio()
    }

    // MARK: - Wake → Command Transition

    private func transitionToCommandMode() {
        NSLog("[Speech] Resetting recognition session for wake phrase")
        cancelSession()
        isListening     = false
        isTransitioning = true

        audioTrigger?.advanceToCommandReady()
        DustEventBus.shared.post(.listeningActive)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isTransitioning else { return }
            self.isTransitioning = false
            self.startCommandSession()
        }
    }

    // MARK: - Transcript Processing

    private func handleResult(_ result: SFSpeechRecognitionResult?, error: Error?) {
        guard !isTransitioning else { return }   // 세션 전환 중 잔류 결과 무시

        if let error {
            let code = (error as NSError).code
            if code == 216 || code == 203 || code == 209 { return }  // cancelled / no speech — 정상
            NSLog("[Speech] Error (%d): %@", code, error.localizedDescription)
            AssistantEventBus.shared.post(.pipelineFailed(
                stage: isCommandMode ? .recognizing : .listening,
                reason: error.localizedDescription
            ))
            stopRecognition()
            audioTrigger?.resetToIdle()
            return
        }
        guard let result else { return }

        let text = result.bestTranscription.formattedString
        transcript = text
        AssistantEventBus.shared.post(.recognizing(transcript: text))
        let normalized = text.lowercased()
        NSLog("[Speech] Partial transcript: \"%@\"", text)

        if !isCommandMode {
            checkForWakePhrase(normalized)
        } else {
            checkForCommand(normalized)
        }
    }

    private func checkForWakePhrase(_ normalized: String) {
        NSLog("[Speech] Wake phrase candidate: \"%@\"", normalized)
        guard let variant = wakeVariants.first(where: { normalized.contains($0) }) else { return }
        NSLog("[Speech] Wake phrase matched by variant: \"%@\"", variant)
        transitionToCommandMode()
    }

    private func checkForCommand(_ normalized: String) {
        let cmdText = commandText(from: normalized)
        NSLog("[Speech] Command candidate: \"%@\"", cmdText)
        guard let workflowID = IntentParser.parse(cmdText) else {
            NSLog("[Speech] No command matched — waiting")
            return
        }
        AssistantEventBus.shared.post(.routing(command: cmdText))
        NSLog("[Speech] Matched workflowID: \"%@\"", workflowID)
        handleDispatchResult(CommandDispatcher.dispatch(workflowID))
    }

    private func handleDispatchResult(_ result: DispatchResult) {
        switch result {
        case .executed(let cmd):
            NSLog("[Speech] Command recognized: %@", cmd.displayName)
            detectedCommand = cmd.displayName
            DustEventBus.shared.post(.commandExecuting)
            stopRecognition()
            audioTrigger?.resetToIdle()
            AutomationEngine.shared.execute(workflowID: cmd.workflowID)
        case .cancel:
            NSLog("[Speech] Cancel — returning to idle immediately")
            stopRecognition()
            audioTrigger?.resetToIdle()
        case .sleep(let duration):
            NSLog("[Speech] Sleep — entering sleep mode for %.0fs", duration)
            stopRecognition()
            audioTrigger?.enterSleep(duration: duration)
        case .unknown(let id):
            NSLog("[Speech] Unknown command '%@' — still listening", id)
        }
    }

    // wake phrase 변형 전체를 제거해 순수 커맨드 텍스트 추출
    private func commandText(from normalized: String) -> String {
        wakeVariants
            .reduce(normalized) { $0.replacingOccurrences(of: $1, with: "") }
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Timeout

    private func scheduleTimeout(_ duration: TimeInterval, label: String) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSLog("[Speech] Timeout — %@ mode (%.0fs) → returning to idle", label, duration)
            AssistantEventBus.shared.post(.pipelineFailed(
                stage: self?.isCommandMode == true ? .recognizing : .listening,
                reason: "Speech input timed out during \(label)."
            ))
            self?.stopRecognition()
            self?.audioTrigger?.resetToIdle()
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        NSLog("[Speech] Timeout set — %.0fs (%@ mode)", duration, label)
    }
}

private extension SFSpeechRecognizerAuthorizationStatus {
    var permissionState: PermissionAuthorizationState {
        switch self {
        case .authorized:    return .authorized
        case .denied:        return .denied
        case .restricted:    return .restricted
        case .notDetermined: return .notDetermined
        @unknown default:    return .restricted
        }
    }
}
