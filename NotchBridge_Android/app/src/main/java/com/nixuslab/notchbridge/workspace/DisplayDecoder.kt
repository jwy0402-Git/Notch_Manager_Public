package com.nixuslab.notchbridge.workspace

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.display.DisplayMessages
import com.nixuslab.notchbridge.core.display.DisplayOffer
import com.nixuslab.notchbridge.core.display.DisplayVideoHeader
import java.util.concurrent.atomic.AtomicInteger

/**
 * 화면 디코더(v0.1.4 B1) — 받은 프레임을 가장 빨리 화면에 올린다.
 * 하드웨어 디코더를 저지연 모드로, 출력은 Surface에 곧바로(복사 없음), 나오는 대로 바로 그린다.
 * 밀리면 쌓지 않는다: 대기 프레임이 [MAX_PENDING]을 넘으면 모두 버리고 키프레임을 다시 달라고 한다(늦은 화면보다 건너뛴 화면이 낫다).
 */
class DisplayDecoder(private val offer: DisplayOffer, surface: Surface, private val requestKeyframe: () -> Unit, private val onFailed: (String) -> Unit) {
    private val thread = HandlerThread("nb-display-decode").apply { start() }
    private val codec: MediaCodec = MediaCodec.createDecoderByType(offer.mime)
    private val lock = Object()
    private val inputs = ArrayDeque<Int>()
    private val frames = ArrayDeque<ByteArray>()
    private var waitingForKey = true
    private var released = false
    private var lastKeyRequest = 0L
    /** 그린 프레임·버린 프레임(성능 표시용). */
    val rendered = AtomicInteger()
    val dropped = AtomicInteger()

    init {
        val format = MediaFormat.createVideoFormat(offer.mime, offer.width, offer.height).apply {
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 shl 20)
            setInteger(MediaFormat.KEY_PRIORITY, 0)
            setInteger(MediaFormat.KEY_OPERATING_RATE, offer.fps)
            if (Build.VERSION.SDK_INT >= 30) setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        }
        codec.setCallback(object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(c: MediaCodec, index: Int) { synchronized(lock) { if (!released) { inputs.addLast(index); pump() } } }
            override fun onOutputBufferAvailable(c: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                runCatching { c.releaseOutputBuffer(index, true) }
                rendered.incrementAndGet()
            }
            override fun onError(c: MediaCodec, e: MediaCodec.CodecException) {
                NbLog.w(TAG, "decoder error", e)
                onFailed(e.diagnosticInfo ?: "decoder error")
            }
            override fun onOutputFormatChanged(c: MediaCodec, format: MediaFormat) = Unit
        }, Handler(thread.looper))
        codec.configure(format, surface, null, 0)
        codec.start()
        askForKeyframe()
    }

    /** VIDEO 본문(머리 9바이트 + Annex-B)을 넣는다. 통로를 읽는 스레드에서 불린다 — 막지 않는다. */
    fun submit(payload: ByteArray) {
        val header = DisplayVideoHeader.decode(payload) ?: return
        synchronized(lock) {
            if (released) return
            if (waitingForKey) {
                // 디코더를 새로 만들었거나 프레임을 버렸다 — 파라미터 세트가 든 키프레임부터 다시 시작한다.
                if (!(header.keyframe && header.hasParameterSets)) { dropped.incrementAndGet(); askForKeyframe(); return }
                waitingForKey = false
            }
            if (frames.size >= MAX_PENDING) {
                dropped.addAndGet(frames.size + 1)
                frames.clear()
                waitingForKey = true
                askForKeyframe()
                return
            }
            frames.addLast(payload)
            pump()
        }
    }

    /** 잠금 안에서: 빈 입력 버퍼와 대기 프레임을 짝지어 넣는다. */
    private fun pump() {
        while (inputs.isNotEmpty() && frames.isNotEmpty()) {
            val index = inputs.removeFirst()
            val payload = frames.removeFirst()
            val header = DisplayVideoHeader.decode(payload) ?: continue
            val length = payload.size - DisplayMessages.VIDEO_HEADER
            try {
                val buffer = codec.getInputBuffer(index) ?: continue
                if (buffer.capacity() < length) { dropped.incrementAndGet(); waitingForKey = true; askForKeyframe(); inputs.addFirst(index); continue }
                buffer.clear()
                buffer.put(payload, DisplayMessages.VIDEO_HEADER, length)
                codec.queueInputBuffer(index, 0, length, header.presentationMicros, if (header.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
            } catch (e: IllegalStateException) {
                NbLog.w(TAG, "decoder input failed", e)
                return
            }
        }
    }

    private fun askForKeyframe() {
        val now = System.nanoTime()
        if (now - lastKeyRequest < 250_000_000L) return   // 요청이 쏟아지지 않게
        lastKeyRequest = now
        requestKeyframe()
    }

    fun release() {
        synchronized(lock) {
            if (released) return
            released = true
            frames.clear(); inputs.clear()
        }
        runCatching { codec.stop() }
        runCatching { codec.release() }
        thread.quitSafely()
    }

    companion object {
        const val TAG = "NB/Display"
        const val MAX_PENDING = 4
    }
}
