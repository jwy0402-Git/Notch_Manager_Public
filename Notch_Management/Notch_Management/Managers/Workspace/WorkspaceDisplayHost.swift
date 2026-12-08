import CoreGraphics
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

// MARK: - 확장·비추기 디스플레이 호스트(v0.1.4 B1 케이블 · B2 같은 네트워크)
//
// Galaxy Tab이 화면을 요청하면: 가상 디스플레이를 만들고(확장) 또는 주 화면을 골라(비추기) → 그 화면만 캡처해 → 인코딩해 →
// 화면 흐름(USB 서비스 흐름 또는 같은 네트워크의 연결 — `BridgeDisplayStream`)으로 보낸다.
// 태블릿이 보낸 터치·펜은 그 디스플레이의 자리로 옮겨 넣는다.
//
// 지연을 지키는 규칙:
//   · 흐름에 밀린 바이트(`backlog`)가 한 프레임 반을 넘으면 새 프레임을 인코더에 넣지 않는다(쌓지 않고 버린다 — 인코더에 넣기 전이라 화면이 깨지지 않는다).
//   · 파일 전송은 링크의 더 낮은 차선에서 간다(`BridgeUSBMux`) — 화면이 먼저다.
// 창 배치를 지키는 규칙:
//   · 흐름이 끊겨도(모드 전환·케이블 흔들림·태블릿 앱 전환) 가상 디스플레이는 `graceSeconds` 동안 남긴다 — 그 안에 다시 붙으면 창이 그대로다.
//   · 사용자가 끄거나 허용을 끄면 바로 없앤다. 창은 시스템이 남은 화면으로 옮긴다.
// 화면 기록 권한이 없으면 디스플레이를 만들지 않는다(빈 모니터만 생기는 것을 막는다).

nonisolated final class WorkspaceDisplayHost: NSObject, BridgeWorkspaceHost, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Status: Equatable, Sendable {
        var fingerprint: String
        var width: Int
        var height: Int
        var fps: Int
        var codec: String
        /// 화면 흐름이 붙어 있다(아니면 다시 붙기를 기다리는 중).
        var streaming: Bool
        /// 주 화면을 비추는 중(가상 디스플레이 없음).
        var mirror = false
        /// 최근 1초의 보낸 프레임·버린 프레임·비트레이트.
        var sentPerSecond = 0
        var droppedPerSecond = 0
        var bitsPerSecond = 0
    }

    static let graceSeconds: TimeInterval = 20

    private let queue = DispatchQueue(label: "workspace.display", qos: .userInteractive)
    private let lock = NSLock()
    private var current: Status?
    private var failure: String?

    // 아래는 `queue`에서만 만진다.
    private var fingerprint: String?
    private var offer: BridgeDisplayOffer?
    private var display: NBVirtualDisplay?
    /// 캡처·입력의 대상 — 확장이면 가상 디스플레이, 비추기면 주 화면.
    private var targetID: CGDirectDisplayID = 0
    private var capture: SCStream?
    private var encoder: WorkspaceVideoEncoder?
    private var injector: WorkspaceInputInjector?
    private var stream: BridgeDisplayStream?
    private var parser = BridgeDisplayParser()
    private var teardown: DispatchWorkItem?
    private var counters = (sent: 0, dropped: 0, bytes: 0, since: Date())
    /// 흐름마다 하나씩 늘어난다 — 늦게 온 콜백이 새 흐름을 건드리지 않게.
    private var generation = 0
    /// 지금 흐름의 목표 비트레이트(길에 따라 다르다).
    private var bitrate = 8_000_000

    /// 상태가 바뀌었다(화면 표시용) · 기기가 허용을 요청했다.
    var onChange: (@Sendable () -> Void)?
    var onAccessRequest: (@Sendable (_ fingerprint: String, _ alias: String) -> Void)?

    var status: Status? { lock.lock(); defer { lock.unlock() }; return current }
    /// 마지막으로 화면을 열지 못한 이유(사용자에게 보일 말).
    var lastFailure: String? { lock.lock(); defer { lock.unlock() }; return failure }

    private func publish(_ status: Status?, failure: String? = nil) {
        lock.lock(); current = status; if failure != nil || status != nil { self.failure = failure }; lock.unlock()
        onChange?()
    }

    // MARK: BridgeWorkspaceHost

    var displayAvailable: Bool { NBVirtualDisplay.isAvailable }
    var activeDisplayFingerprint: String? { status?.fingerprint }

    func workspaceAccessRequested(fingerprint: String, alias: String) { onAccessRequest?(fingerprint, alias) }

    func prepareDisplay(for fingerprint: String, offer: BridgeDisplayOffer, completion: @escaping @Sendable (BridgeDisplayOffer?) -> Void) {
        queue.async { [self] in
            guard CGPreflightScreenCaptureAccess() else {
                // 시스템 설정의 "화면 및 시스템 오디오 기록"에 이 앱이 올라가게 한다(창은 시스템이 띄운다).
                DispatchQueue.main.async { _ = CGRequestScreenCaptureAccess() }
                publish(nil, failure: "화면 기록 권한이 필요합니다. 시스템 설정 › 개인정보 보호 및 보안 › 화면 및 시스템 오디오 기록에서 Notch Manager를 켠 뒤 다시 시도해 주세요.")
                completion(nil); return
            }
            teardown?.cancel(); teardown = nil
            if offer.isMirror {
                // 비추기: 가상 디스플레이를 만들지 않는다 — 주 화면을 태블릿에 들어가는 크기로 줄여 보낸다.
                let main = CGMainDisplayID()
                guard let size = BridgeDisplayPlanner.fit(source: (CGDisplayPixelsWide(main), CGDisplayPixelsHigh(main)), into: offer) else {
                    publish(nil, failure: "주 화면의 크기를 읽지 못했습니다.")
                    completion(nil); return
                }
                var mirrored = offer
                (mirrored.width, mirrored.height) = (size.width, size.height)
                destroy()
                targetID = main
                self.fingerprint = fingerprint
                self.offer = mirrored
                publish(Status(fingerprint: fingerprint, width: mirrored.width, height: mirrored.height, fps: mirrored.fps, codec: mirrored.codec, streaming: false, mirror: true))
                NSLog("[Workspace] mirroring display %u as %dx%d@%d", main, mirrored.width, mirrored.height, mirrored.fps)
                completion(mirrored); return
            }
            // 같은 기기·같은 모드의 디스플레이가 남아 있으면 그대로 쓴다(창 배치 유지).
            if self.fingerprint == fingerprint, let existing = self.offer, existing == offer, let display, display.displayID != 0 {
                completion(offer); return
            }
            destroy()
            // 기기마다 같은 일련번호 — 시스템이 그 태블릿을 어느 쪽에 붙였는지 기억한다.
            let serial = UInt32(truncatingIfNeeded: fingerprint.utf8.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) }) | 1
            // 태블릿 크기는 화면에 "몇 인치"로 보일 뿐이다 — 12.4인치(16:10) 근처로 둔다.
            let millimeters = CGSize(width: 267, height: 267 * Double(offer.height) / Double(offer.width))
            guard let created = NBVirtualDisplay(name: "Galaxy Tab (NotchBridge)", pixelWidth: UInt(offer.width), pixelHeight: UInt(offer.height),
                                                 scale: UInt(offer.scale), refreshRate: Double(offer.fps), sizeMillimeters: millimeters, serial: serial) else {
                publish(nil, failure: "가상 디스플레이를 만들지 못했습니다.")
                completion(nil); return
            }
            // 시스템이 디스플레이를 올릴 때까지 잠깐 기다린다.
            let deadline = Date().addingTimeInterval(3)
            while CGDisplayBounds(created.displayID).width <= 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            guard CGDisplayBounds(created.displayID).width > 0 else {
                created.invalidate()
                publish(nil, failure: "가상 디스플레이가 켜지지 않았습니다.")
                completion(nil); return
            }
            display = created
            targetID = created.displayID
            self.fingerprint = fingerprint
            self.offer = offer
            publish(Status(fingerprint: fingerprint, width: offer.width, height: offer.height, fps: offer.fps, codec: offer.codec, streaming: false))
            NSLog("[Workspace] display %u created %dx%d@%d scale %d", created.displayID, offer.width, offer.height, offer.fps, offer.scale)
            completion(offer)
        }
    }

    func attachDisplay(_ stream: BridgeDisplayStream, fingerprint: String, offer: BridgeDisplayOffer) -> Bool {
        // 통로를 읽는 스레드다 — 콜백만 달고 나머지는 큐에서 한다.
        let incoming = Incoming()
        stream.onData = { [weak self] data in incoming.append(data); self?.queue.async { self?.drain(incoming, from: stream) } }
        stream.onClosed = { [weak self] in self?.queue.async { self?.detach(stream) } }
        queue.async { [self] in
            let targetID = targetID
            guard self.fingerprint == fingerprint, self.offer == offer, targetID != 0 else { stream.close(); return }
            teardown?.cancel(); teardown = nil
            stopCapture()
            self.stream = stream
            generation += 1
            parser = BridgeDisplayParser()
            var config = offer; config.token = nil
            stream.send(BridgeDisplayMessage(type: BridgeDisplayMessageType.config, payload: (try? BridgeJSON.encoder().encode(config)) ?? Data()).encoded)
            let bitrate = BridgeDisplayPlanner.bitrate(offer, overNetwork: stream.overNetwork)
            self.bitrate = bitrate
            NSLog("[Workspace] display stream attached over %@ at %d kbit/s", stream.overNetwork ? "network" : "usb", bitrate / 1000)
            guard let encoder = WorkspaceVideoEncoder(offer: offer, bitrate: bitrate) else {
                fail("영상 인코더를 열지 못했습니다."); return
            }
            self.encoder = encoder
            injector = WorkspaceInputInjector(displayID: targetID)
            counters = (0, 0, 0, Date())
            startCapture(displayID: targetID, offer: offer, generation: generation)
        }
        return true
    }

    func stopDisplay(for fingerprint: String) {
        queue.async { [self] in
            guard self.fingerprint == fingerprint else { return }
            teardown?.cancel(); teardown = nil
            destroy()
            publish(nil)
        }
    }

    /// 앱이 끝난다 — 가상 디스플레이를 남기지 않는다.
    func shutdown() {
        queue.sync {
            teardown?.cancel(); teardown = nil
            destroy()
        }
        publish(nil)
    }

    // MARK: 캡처

    private func startCapture(displayID: CGDirectDisplayID, offer: BridgeDisplayOffer, generation: Int) {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            guard let self else { return }
            self.queue.async {
                guard self.generation == generation, self.stream != nil else { return }
                // 가상 디스플레이가 여럿이거나 다시 붙으면 엉뚱한 화면이 잡힌 사례가 있다 — 번호로 정확히 고른다.
                guard let target = content?.displays.first(where: { $0.displayID == displayID }) else {
                    self.fail("캡처할 화면을 찾지 못했습니다\(error.map { " (\($0.localizedDescription))" } ?? "")."); return
                }
                let configuration = SCStreamConfiguration()
                configuration.width = offer.width
                configuration.height = offer.height
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(offer.fps))
                configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                configuration.showsCursor = true
                configuration.queueDepth = 3
                let capture = SCStream(filter: SCContentFilter(display: target, excludingWindows: []), configuration: configuration, delegate: self)
                do {
                    try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
                } catch {
                    self.fail("화면 캡처를 열지 못했습니다 (\(error.localizedDescription))."); return
                }
                self.capture = capture
                capture.startCapture { error in
                    guard let error else { return }
                    self.queue.async { if self.generation == generation { self.fail("화면 캡처가 시작되지 않았습니다 (\(error.localizedDescription)).") } }
                }
                if var status = self.status { status.streaming = true; self.publish(status) }
            }
        }
    }

    private func stopCapture() {
        capture?.stopCapture { _ in }
        capture = nil
        encoder?.invalidate(); encoder = nil
        injector?.reset(); injector = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stream === capture, let encoder, let output = self.stream, let offer else { return }
        // 화면이 바뀌지 않은 프레임(idle)에는 그림이 없다.
        guard let attachments = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = attachments[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        rollCounters()
        // 길(케이블·Wi-Fi)이 못 따라오면 쌓지 않고 버린다 — 한 프레임 반 분량이 한도다.
        let limit = max(bitrate / 8 / offer.fps * 3 / 2, 96 * 1024)
        if output.backlog > limit { counters.dropped += 1; return }
        let generation = generation
        encoder.encode(pixels, presentation: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) { [weak self] frame in
            let header = BridgeDisplayVideoHeader(keyframe: frame.keyframe, hasParameterSets: frame.keyframe, presentationMicros: frame.presentationMicros)
            let message = BridgeDisplayVideoHeader.message(header, annexB: frame.annexB).encoded
            output.send(message)
            self?.queue.async { if self?.generation == generation { self?.counters.sent += 1; self?.counters.bytes += message.count } }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stopped = ObjectIdentifier(stream)
        queue.async { [self] in
            guard capture.map(ObjectIdentifier.init) == stopped else { return }
            fail("화면 캡처가 멈췄습니다 (\(error.localizedDescription)).")
        }
    }

    private func rollCounters() {
        let elapsed = Date().timeIntervalSince(counters.since)
        guard elapsed >= 1 else { return }
        if var status {
            status.sentPerSecond = Int((Double(counters.sent) / elapsed).rounded())
            status.droppedPerSecond = Int((Double(counters.dropped) / elapsed).rounded())
            status.bitsPerSecond = Int(Double(counters.bytes) * 8 / elapsed)
            publish(status)
        }
        counters = (0, 0, 0, Date())
    }

    // MARK: 태블릿 → 호스트

    private final class Incoming: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [Data] = []
        func append(_ data: Data) { lock.lock(); chunks.append(data); lock.unlock() }
        func take() -> [Data] { lock.lock(); defer { chunks.removeAll() ; lock.unlock() }; return chunks }
    }

    private func drain(_ incoming: Incoming, from source: BridgeDisplayStream) {
        guard source === stream else { return }
        for chunk in incoming.take() {
            guard let messages = try? parser.append(chunk) else { source.close(); return }
            for message in messages {
                switch message.type {
                case BridgeDisplayMessageType.input:
                    if let input = BridgeDisplayInput.decode(message.payload) { injector?.handle(input) }
                case BridgeDisplayMessageType.keyframe:
                    encoder?.requestKeyframe()
                default:
                    break
                }
            }
        }
    }

    private func detach(_ source: BridgeDisplayStream) {
        guard source === stream else { return }
        stream = nil
        stopCapture()
        if var status { status.streaming = false; status.sentPerSecond = 0; status.droppedPerSecond = 0; status.bitsPerSecond = 0; publish(status) }
        // 다시 붙을 시간을 준다 — 지나면 디스플레이를 없앤다.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.stream == nil else { return }
            self.destroy()
            self.publish(nil)
        }
        teardown = work
        queue.asyncAfter(deadline: .now() + Self.graceSeconds, execute: work)
    }

    private func fail(_ message: String) {
        NSLog("[Workspace] display failed: %@", message)
        let bye = (try? BridgeJSON.encoder().encode(["reason": message])) ?? Data()
        stream?.send(BridgeDisplayMessage(type: BridgeDisplayMessageType.bye, payload: bye).encoded)
        let ended = stream
        stream = nil
        // BYE가 나갈 틈을 준 뒤 닫는다.
        queue.asyncAfter(deadline: .now() + 0.3) { ended?.close() }
        destroy()
        publish(nil, failure: message)
    }

    private func destroy() {
        stopCapture()
        stream?.close(); stream = nil
        if let display { NSLog("[Workspace] display %u removed", display.displayID); display.invalidate() }
        display = nil
        targetID = 0
        fingerprint = nil
        offer = nil
        generation += 1
    }
}
