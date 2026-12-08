import CoreMedia
import Foundation
import VideoToolbox

// MARK: - 화면 인코더(v0.1.4 B1) — 캡처한 프레임을 지연 없이 H.264/HEVC로
//
// 유선 확장 모니터는 지연이 전부다. 그래서: 실시간 모드, B 프레임 없음(프레임 순서 = 표시 순서),
// 키프레임은 처음과 태블릿이 요청할 때만(주기적 키프레임은 크기가 튀어 프레임 시간을 흔든다),
// 하드웨어 인코더의 저지연 비트레이트 제어(프레임을 붙잡지 않는다 — 켤 수 없으면 일반 모드로).
// 출력은 Annex-B(시작 코드) — 태블릿의 MediaCodec이 그대로 먹는다. 키프레임 앞에 파라미터 세트를 붙인다.

nonisolated final class WorkspaceVideoEncoder: @unchecked Sendable {
    struct Frame: Sendable {
        var annexB: Data
        var keyframe: Bool
        var presentationMicros: UInt64
    }

    private var session: VTCompressionSession?
    private let hevc: Bool
    private let lock = NSLock()
    private var wantsKeyframe = true
    /// 저지연 비트레이트 제어로 만들어졌는가(성능 보고용).
    private(set) var lowLatency = false

    init?(offer: BridgeDisplayOffer, bitrate: Int) {
        hevc = offer.codec == BridgeDisplayPlanner.codecHEVC
        let codec = hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        func make(_ specification: [CFString: Any]) -> VTCompressionSession? {
            var created: VTCompressionSession?
            let status = VTCompressionSessionCreate(allocator: nil, width: Int32(offer.width), height: Int32(offer.height), codecType: codec,
                                                    encoderSpecification: specification as CFDictionary, imageBufferAttributes: nil,
                                                    compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
            return status == noErr ? created : nil
        }
        let hardware: [CFString: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        var lowLatencySpecification = hardware
        lowLatencySpecification[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true
        if let created = make(lowLatencySpecification) {
            session = created; lowLatency = true
        } else if let created = make(hardware) {
            session = created
        } else {
            return nil
        }
        guard let session else { return nil }
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ProfileLevel, hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, offer.fps)
        // 주기적 키프레임을 사실상 끈다(1시간) — 필요하면 태블릿이 요청한다.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, offer.fps * 3600)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 3600)
        if !lowLatency {
            // 일반 모드에서는 순간 비트레이트가 튀지 않게 1초 창으로 묶는다.
            set(kVTCompressionPropertyKey_DataRateLimits, [bitrate / 8 * 2, 1] as [NSNumber])
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    deinit { invalidate() }

    func invalidate() {
        lock.lock(); let current = session; session = nil; lock.unlock()
        if let current { VTCompressionSessionInvalidate(current) }
    }

    /// 다음 프레임을 키프레임으로 만든다(태블릿이 디코더를 새로 만들었거나 깨진 프레임을 봤다).
    func requestKeyframe() { lock.lock(); wantsKeyframe = true; lock.unlock() }

    /// 프레임 하나를 넣는다. 결과는 인코더의 스레드에서 `output`으로 온다.
    func encode(_ pixelBuffer: CVPixelBuffer, presentation: CMTime, output: @escaping @Sendable (Frame) -> Void) {
        lock.lock()
        let current = session
        let forceKey = wantsKeyframe
        wantsKeyframe = false
        lock.unlock()
        guard let current else { return }
        let properties: CFDictionary? = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let hevc = hevc
        let status = VTCompressionSessionEncodeFrame(current, imageBuffer: pixelBuffer, presentationTimeStamp: presentation, duration: .invalid,
                                                     frameProperties: properties, infoFlagsOut: nil) { status, _, sample in
            guard status == noErr, let sample, let frame = Self.annexB(sample, hevc: hevc) else { return }
            output(frame)
        }
        if status != noErr, forceKey { requestKeyframe() }
    }

    /// 인코더 출력(길이 접두 NAL)을 Annex-B로. 키프레임이면 파라미터 세트(VPS·SPS·PPS)를 앞에 붙인다.
    static func annexB(_ sample: CMSampleBuffer, hevc: Bool) -> Frame? {
        guard let block = CMSampleBufferGetDataBuffer(sample), let format = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let attachments = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
        let keyframe = (attachments?[kCMSampleAttachmentKey_NotSync] as? Bool) != true
        let startCode = Data([0, 0, 0, 1])
        var out = Data()
        if keyframe {
            var count = 0
            var index = 0
            repeat {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let status = hevc
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                guard status == noErr, let pointer else { return nil }
                out.append(startCode)
                out.append(pointer, count: size)
                index += 1
            } while index < count
        }
        var length = 0
        var total = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &length, totalLengthOut: &total, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer, length == total else {
            // 조각난 블록은 한 덩어리로 복사해 다시 본다.
            var contiguous: CMBlockBuffer?
            guard CMBlockBufferCreateContiguous(allocator: nil, sourceBuffer: block, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                dataLength: 0, flags: 0, blockBufferOut: &contiguous) == kCMBlockBufferNoErr, let contiguous,
                  CMBlockBufferGetDataPointer(contiguous, atOffset: 0, lengthAtOffsetOut: &length, totalLengthOut: &total, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                  let pointer else { return nil }
            return finish(pointer, total)
        }
        return finish(pointer, total)

        func finish(_ pointer: UnsafeMutablePointer<CChar>, _ total: Int) -> Frame? {
            let bytes = UnsafeRawPointer(pointer)
            var offset = 0
            while offset + 4 <= total {
                let nal = Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                guard nal > 0, offset + 4 + nal <= total else { return nil }
                out.append(startCode)
                out.append(bytes.advanced(by: offset + 4).assumingMemoryBound(to: UInt8.self), count: nal)
                offset += 4 + nal
            }
            let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            return Frame(annexB: out, keyframe: keyframe, presentationMicros: seconds.isFinite && seconds > 0 ? UInt64(seconds * 1_000_000) : 0)
        }
    }
}
