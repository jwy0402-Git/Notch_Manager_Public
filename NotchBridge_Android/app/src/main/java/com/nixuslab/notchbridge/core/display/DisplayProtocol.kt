package com.nixuslab.notchbridge.core.display

import java.io.IOException
import kotlinx.serialization.Serializable

/**
 * 유선 확장 디스플레이(v0.1.4 B1) — 화면 흐름의 규약. Mac(Swift `BridgeDisplayProtocol.swift`)과 바이트 단위로 같다:
 * 계약 `NotchBridge_Shared/contracts/display_stream.json`.
 *
 *   메시지 = 종류(1) + 길이(4, BE) + 본문
 *   호스트 → 태블릿   1 CONFIG(JSON)   2 VIDEO(플래그 1 + 표시 시각 µs 8 + Annex-B)   3 BYE(JSON: 이유)   4 PING
 *   태블릿 → 호스트  16 INPUT(14바이트)  17 KEYFRAME(키프레임 요청)                    18 STATS(JSON)
 * 모르는 종류는 건너뛴다. 이 흐름은 USB 서비스 흐름("display") 위에서만 간다 — 화면을 Wi-Fi로 돌리지 않는다.
 */
object DisplayMessages {
    const val SERVICE = "display"
    const val CONFIG = 1
    const val VIDEO = 2
    const val BYE = 3
    /** 호스트가 조용할 때(화면이 그대로일 때) 2초마다 보내는 살아 있음 표시 — 본문 없음. */
    const val PING = 4
    const val INPUT = 16
    const val KEYFRAME = 17
    const val STATS = 18
    const val HEADER = 5
    /** 프레임 하나의 상한 — 넘으면 규약 위반으로 본다. */
    const val MAX_PAYLOAD = 8 shl 20
    const val VIDEO_HEADER = 9

    fun encode(type: Int, payload: ByteArray = ByteArray(0)): ByteArray {
        val out = ByteArray(HEADER + payload.size)
        out[0] = type.toByte()
        putInt(out, 1, payload.size)
        System.arraycopy(payload, 0, out, HEADER, payload.size)
        return out
    }

    internal fun putInt(b: ByteArray, at: Int, v: Int) {
        b[at] = (v ushr 24).toByte(); b[at + 1] = (v ushr 16).toByte(); b[at + 2] = (v ushr 8).toByte(); b[at + 3] = v.toByte()
    }

    internal fun getInt(b: ByteArray, at: Int): Int =
        ((b[at].toInt() and 0xFF) shl 24) or ((b[at + 1].toInt() and 0xFF) shl 16) or ((b[at + 2].toInt() and 0xFF) shl 8) or (b[at + 3].toInt() and 0xFF)
}

class DisplayMessage(val type: Int, val payload: ByteArray)

/** 흐름의 바이트(임의의 조각)를 메시지로 자른다. 버퍼는 필요한 만큼만 늘리고 다시 쓴다(영상은 초당 수 MB다). */
class DisplayParser {
    private var buffer = ByteArray(1 shl 16)
    private var start = 0
    private var end = 0

    /** [data]를 잇고, 다 모인 메시지마다 [emit]을 부른다. 너무 큰 길이면 던진다. */
    fun append(data: ByteArray, emit: (DisplayMessage) -> Unit) {
        if (buffer.size - end < data.size) {
            val live = end - start
            val next = if (live + data.size > buffer.size) ByteArray(maxOf(buffer.size * 2, live + data.size)) else buffer
            System.arraycopy(buffer, start, next, 0, live)
            buffer = next; start = 0; end = live
        }
        System.arraycopy(data, 0, buffer, end, data.size)
        end += data.size
        while (end - start >= DisplayMessages.HEADER) {
            val length = DisplayMessages.getInt(buffer, start + 1)
            if (length < 0 || length > DisplayMessages.MAX_PAYLOAD) throw IOException("display message too large: $length")
            val total = DisplayMessages.HEADER + length
            if (end - start < total) break
            emit(DisplayMessage(buffer[start].toInt() and 0xFF, buffer.copyOfRange(start + DisplayMessages.HEADER, start + total)))
            start += total
        }
        if (start == end) { start = 0; end = 0 }
    }
}

/** VIDEO 본문의 머리(9바이트) — 그 뒤가 Annex-B. */
data class DisplayVideoHeader(val keyframe: Boolean, val hasParameterSets: Boolean, val presentationMicros: Long) {
    companion object {
        fun decode(payload: ByteArray): DisplayVideoHeader? {
            if (payload.size < DisplayMessages.VIDEO_HEADER) return null
            val flags = payload[0].toInt()
            var pts = 0L
            for (i in 1..8) pts = (pts shl 8) or (payload[i].toLong() and 0xFF)
            return DisplayVideoHeader(flags and 1 != 0, flags and 2 != 0, pts)
        }
    }
}

/** 입력 하나(14바이트). 좌표·필압은 0…65535로 정규화한다 — 호스트가 가상 디스플레이의 자리로 옮긴다. */
data class DisplayInput(
    val action: Int,
    val tool: Int = TOOL_FINGER,
    val pointer: Int = 0,
    /** 비트 0 주 버튼(펜 끝·왼쪽) · 1 보조 버튼(펜 옆 버튼·오른쪽). */
    val buttons: Int = 0,
    val x: Int,
    val y: Int,
    val pressure: Int = 0,
    /** 휠(scroll): 가로·세로 움직임(호스트의 점 단위). */
    val deltaX: Int = 0,
    val deltaY: Int = 0,
) {
    fun encode(): ByteArray {
        val out = ByteArray(LENGTH)
        out[0] = action.toByte(); out[1] = tool.toByte(); out[2] = pointer.toByte(); out[3] = buttons.toByte()
        putShort(out, 4, x); putShort(out, 6, y); putShort(out, 8, pressure); putShort(out, 10, deltaX); putShort(out, 12, deltaY)
        return out
    }

    fun message(): ByteArray = DisplayMessages.encode(DisplayMessages.INPUT, encode())

    companion object {
        const val LENGTH = 14
        const val DOWN = 0
        const val MOVE = 1
        const val UP = 2
        const val CANCEL = 3
        const val HOVER = 4
        const val SCROLL = 5
        const val TOOL_FINGER = 0
        const val TOOL_STYLUS = 1
        const val TOOL_MOUSE = 2
        const val TOOL_ERASER = 3

        private fun putShort(b: ByteArray, at: Int, v: Int) { b[at] = (v ushr 8).toByte(); b[at + 1] = v.toByte() }
        private fun u16(b: ByteArray, at: Int) = ((b[at].toInt() and 0xFF) shl 8) or (b[at + 1].toInt() and 0xFF)

        fun decode(payload: ByteArray): DisplayInput? {
            if (payload.size != LENGTH) return null
            val action = payload[0].toInt() and 0xFF
            val tool = payload[1].toInt() and 0xFF
            if (action > SCROLL || tool > TOOL_ERASER) return null
            return DisplayInput(action, tool, payload[2].toInt() and 0xFF, payload[3].toInt() and 0xFF, u16(payload, 4), u16(payload, 6), u16(payload, 8),
                u16(payload, 10).toShort().toInt(), u16(payload, 12).toShort().toInt())
        }

        /** 화면 안의 자리(픽셀)를 0…65535로. 화면 밖으로 나간 손가락은 가장자리에 붙인다. */
        fun normalize(position: Float, size: Int): Int =
            if (size <= 1) 0 else ((position / (size - 1)).coerceIn(0f, 1f) * 65535f + 0.5f).toInt().coerceIn(0, 65535)
    }
}

/** 태블릿이 알리는 자기 화면(시작 요청의 본문). */
@OptIn(kotlinx.serialization.ExperimentalSerializationApi::class)
@Serializable
data class DisplayRequest(
    val widthPixels: Int, val heightPixels: Int, val refreshRate: Double, val densityDpi: Int, val codecs: List<String>,
    /** "extend"(확장 모니터) · "mirror"(호스트의 주 화면을 그대로) — v0.1.4 B2. 없으면 호스트가 정한다(Mac: 확장, PC: 가상 모니터가 있으면 확장). 고르지 않으면 보내지 않는다. */
    @kotlinx.serialization.EncodeDefault(kotlinx.serialization.EncodeDefault.Mode.NEVER) val mode: String? = null,
) {
    companion object {
        const val MODE_EXTEND = "extend"
        const val MODE_MIRROR = "mirror"
    }
}

/** 호스트가 정한 화면과 서비스 흐름을 여는 토큰. CONFIG 메시지도 같은 모양이다(토큰 없이). */
@Serializable
data class DisplayOffer(
    val token: String? = null, val width: Int, val height: Int, val fps: Int, val codec: String, val scale: Int = 1,
    /** Windows PC: true면 확장 화면(가상 모니터), false면 PC의 모니터를 그대로 비춘다. Mac은 늘 확장 화면이다(값을 보내지 않는다). */
    val extended: Boolean? = null,
    /** Mac: "mirror"면 주 화면을 비춘다(v0.1.4 B2). 없으면 확장. */
    val mode: String? = null,
) {
    val mime: String get() = if (codec == CODEC_HEVC) "video/hevc" else "video/avc"

    companion object {
        const val CODEC_HEVC = "hevc"
        const val CODEC_H264 = "h264"
    }
}

/**
 * 두 손가락 끌기를 휠로 바꾼다(호스트는 받은 것을 그대로 옮긴다). 손가락 사이의 가운데가 움직인 만큼을
 * 호스트의 점 단위로(태블릿 픽셀 ÷ 배율) 내보내고, 1점이 안 되는 나머지는 다음으로 넘긴다 — 천천히 끌어도 움직임이 사라지지 않는다.
 */
class TwoFingerScroll(private val scale: Int) {
    private var lastX = 0f
    private var lastY = 0f
    private var restX = 0f
    private var restY = 0f
    private var active = false

    fun begin(centerX: Float, centerY: Float) { lastX = centerX; lastY = centerY; restX = 0f; restY = 0f; active = true }
    fun end() { active = false }

    /** 움직인 만큼(가로, 세로) — 내보낼 것이 없으면 null. */
    fun move(centerX: Float, centerY: Float): Pair<Int, Int>? {
        if (!active) return null
        restX += (centerX - lastX) / scale
        restY += (centerY - lastY) / scale
        lastX = centerX; lastY = centerY
        val dx = restX.toInt()
        val dy = restY.toInt()
        if (dx == 0 && dy == 0) return null
        restX -= dx; restY -= dy
        return dx.coerceIn(-32768, 32767) to dy.coerceIn(-32768, 32767)
    }
}
