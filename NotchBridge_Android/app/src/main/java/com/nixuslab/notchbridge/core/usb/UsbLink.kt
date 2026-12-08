package com.nixuslab.notchbridge.core.usb

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.protocol.NbJson
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.serialization.Serializable

/**
 * USB 직접 연결(v0.1.3 B12) — 케이블 위의 바이트 통로에 기존 전송을 그대로 싣는 다중화 계층.
 * Mac(Swift `BridgeUSBLink.swift`)·Windows(Rust)와 같은 틀이다: 계약 `NotchBridge_Shared/contracts/usb_link_frames.json`.
 *
 * - 양쪽은 자기 루프백에 "문"(TCP 리스너)을 연다. 엔진이 그 문으로 접속하면 통로 건너편의 엔진 서버로 이어진다.
 * - 엔진은 평소대로 mTLS로 말한다 — 신뢰 기기 지문 고정·SHA-256 확인이 그대로다. 이 계층은 바이트만 나른다.
 * - HELLO의 지문·이름은 화면에 보일 힌트일 뿐이다(믿는 근거는 엔진의 mTLS).
 * - 흐름 번호: 호스트(Mac·PC)는 홀수, 액세서리(휴대폰)는 짝수. 흐름마다 받는 쪽이 허락한 만큼만 보낸다(WINDOW).
 */
object UsbFrames {
    val PREFACE: ByteArray = "NBUSB1\n".toByteArray(Charsets.US_ASCII)
    const val MAX_PAYLOAD = 16384
    const val INITIAL_WINDOW = 262_144
    const val HEADER = 9

    const val HELLO = 1
    const val OPEN = 2
    const val DATA = 3
    const val CLOSE = 4
    const val RESET = 5
    const val PING = 6
    const val PONG = 7
    const val WINDOW = 8

    fun encode(type: Int, stream: Int, payload: ByteArray = ByteArray(0), offset: Int = 0, length: Int = payload.size): ByteArray {
        val out = ByteArray(HEADER + length)
        out[0] = type.toByte()
        putInt(out, 1, stream)
        putInt(out, 5, length)
        System.arraycopy(payload, offset, out, HEADER, length)
        return out
    }

    fun putInt(b: ByteArray, at: Int, v: Int) {
        b[at] = (v ushr 24).toByte(); b[at + 1] = (v ushr 16).toByte(); b[at + 2] = (v ushr 8).toByte(); b[at + 3] = v.toByte()
    }

    fun getInt(b: ByteArray, at: Int): Int =
        ((b[at].toInt() and 0xFF) shl 24) or ((b[at + 1].toInt() and 0xFF) shl 16) or ((b[at + 2].toInt() and 0xFF) shl 8) or (b[at + 3].toInt() and 0xFF)
}

class UsbFrame(val type: Int, val stream: Int, val payload: ByteArray)

/** 통로에서 프레임을 하나씩 읽는다. Android 액세서리 통로는 16384바이트 이상의 버퍼로 읽어야 한다 — 그래서 큰 버퍼로 읽어 모은다. */
class UsbFrameReader(private val input: InputStream) {
    private val chunk = ByteArray(16384)
    private var buffer = ByteArray(0)

    private fun take(count: Int): ByteArray {
        while (buffer.size < count) {
            val n = input.read(chunk)
            if (n < 0) throw EOFException("usb link closed")
            buffer += chunk.copyOf(n)
        }
        val head = buffer.copyOf(count)
        buffer = buffer.copyOfRange(count, buffer.size)
        return head
    }

    fun readPreface() {
        if (!take(UsbFrames.PREFACE.size).contentEquals(UsbFrames.PREFACE)) throw IOException("bad usb link preface")
    }

    fun next(): UsbFrame {
        val h = take(UsbFrames.HEADER)
        val type = h[0].toInt() and 0xFF
        if (type !in UsbFrames.HELLO..UsbFrames.WINDOW) throw IOException("bad usb frame type $type")
        val length = UsbFrames.getInt(h, 5)
        if (length < 0 || length > UsbFrames.MAX_PAYLOAD) throw IOException("bad usb frame length $length")
        return UsbFrame(type, UsbFrames.getInt(h, 1), if (length > 0) take(length) else ByteArray(0))
    }
}

/** 건너편이 알린 자기소개(힌트 — 인증 근거가 아니다). JSON 이름은 Mac·Windows와 같다. */
@Serializable
data class UsbHello(
    val version: Int = 1,
    val fingerprint: String,
    val alias: String,
    val platform: String,
    val serverPort: Int,
    /** 이 쪽이 아는 링크 확장(v0.1.4 B1). 없으면 v0.1.3 — 그 상대에게는 본문 있는 OPEN을 보내지 않는다(엔진 서버로 흘러가 버린다). */
    val services: List<String>? = null,
) {
    val supportsServiceStreams: Boolean get() = services?.contains(SERVICE_STREAMS) == true

    companion object {
        /** 서비스 흐름(본문 있는 OPEN — 엔진 서버가 아닌 앱 안의 서비스로 바로 가는 흐름)을 안다. */
        const val SERVICE_STREAMS = "svc1"
    }
}

/**
 * 서비스 흐름을 여는 OPEN의 본문(v0.1.4 B1). 계약 `usb_link_frames.json`의 `serviceOpen`.
 * [token]은 엔진의 mTLS 요청으로 받은 일회용 값이다 — 서비스 흐름은 mTLS 밖이라, 이 값이 "이 흐름은 그 인증된 기기의 것"임을 잇는다.
 */
@Serializable
data class UsbServiceOpen(val service: String, val token: String? = null)

/**
 * 서비스 흐름 하나(v0.1.4 B1) — 화면·입력처럼 지연이 중요한 바이트를 엔진 서버를 거치지 않고 나른다.
 * 보내기는 막지 않는다: 건너편 허락(WINDOW)이 모자라면 [backlog]에 쌓이므로 보내는 쪽이 보고 덜 보내야 한다.
 */
class UsbServiceStream internal constructor(val id: Int, val request: UsbServiceOpen, private val mux: UsbMux) {
    /** 통로를 읽는 스레드에서 불린다 — 오래 붙잡지 않는다. */
    @Volatile var onData: (ByteArray) -> Unit = {}
    @Volatile var onClosed: () -> Unit = {}

    /** 아직 케이블에 쓰지 못한 바이트. */
    val backlog: Int get() = mux.backlog(id)
    fun send(data: ByteArray) = mux.sendService(id, data)
    fun close() = mux.closeService(id)
}

/**
 * 다중화기 하나 = 케이블 하나. [host]=true면 호스트(홀수 흐름), false면 액세서리(짝수 흐름).
 * [localServerPort]: 건너편이 연 흐름을 이을 이쪽 엔진 서버의 포트(0이면 서버 없음 — 흐름을 바로 끊는다).
 */
class UsbMux(
    private val input: InputStream,
    private val output: OutputStream,
    private val host: Boolean,
    private val hello: UsbHello,
    private val localServerPort: () -> Int,
    private val closeChannel: () -> Unit = {},
) {
    private val tag = "NB/Usb"
    private val closed = AtomicBoolean(false)
    private val streams = ConcurrentHashMap<Int, Stream>()
    /**
     * 쓰기 차선(v0.1.4 B1): 0 링크 제어(HELLO·OPEN·WINDOW·…) → 1 서비스 흐름(화면·입력) → 2 엔진 흐름(파일·텍스트).
     * 파일을 보내는 중에도 화면·입력 프레임은 최대 프레임 하나(16KB) 뒤에 나간다. 2번 차선만 길이를 막는다(이전의 256과 같다).
     */
    private class Outgoing(val bytes: ByteArray, val service: Int = 0)
    private val laneLock = Object()
    private val lanes = arrayOf(ArrayDeque<Outgoing>(), ArrayDeque<Outgoing>(), ArrayDeque<Outgoing>())
    private val services = ConcurrentHashMap<Int, Service>()
    /** 건너편이 연 서비스 흐름을 받을지 — 받으면 그 자리에서 `onData`·`onClosed`를 단다(바로 뒤에 데이터가 온다). */
    @Volatile var onService: (UsbServiceStream) -> Boolean = { false }

    private class Service(val stream: UsbServiceStream) {
        var credit = UsbFrames.INITIAL_WINDOW
        var consumed = 0
        /** 허락을 기다리는 바이트와, 차선에 올라 아직 쓰이지 않은 바이트. */
        val pending = ArrayDeque<ByteArray>()
        var pendingBytes = 0
        var queued = 0
    }
    private var door: ServerSocket? = null
    private var nextStream = if (host) 1 else 2

    @Volatile var peer: UsbHello? = null
        private set
    @Volatile var doorPort = 0
        private set
    /** 건너편 소개가 왔다(문이 준비된 뒤). */
    var onPeer: (UsbHello, doorPort: Int) -> Unit = { _, _ -> }
    var onClosed: () -> Unit = {}

    val isClosed: Boolean get() = closed.get()

    private inner class Stream(val id: Int, val socket: Socket) {
        private val lock = Object()
        private var credit = UsbFrames.INITIAL_WINDOW
        private var consumed = 0

        fun grant(n: Int) = synchronized(lock) { credit += n; lock.notifyAll() }

        /** 이쪽 소켓에서 읽어 건너편으로 — 허락받은 만큼만. */
        fun pump() {
            val buf = ByteArray(UsbFrames.MAX_PAYLOAD)
            try {
                val src = socket.getInputStream()
                while (!isClosed) {
                    val allow = synchronized(lock) {
                        while (credit <= 0 && !isClosed && streams[id] === this) lock.wait(500)
                        minOf(credit, buf.size)
                    }
                    if (isClosed || streams[id] !== this) return
                    val n = src.read(buf, 0, allow)
                    if (n < 0) { send(UsbFrames.encode(UsbFrames.CLOSE, id)); return }
                    synchronized(lock) { credit -= n }
                    send(UsbFrames.encode(UsbFrames.DATA, id, buf, 0, n))
                }
            } catch (e: IOException) {
                drop(id, notify = true)
            } catch (e: InterruptedException) {
                drop(id, notify = true)
            }
        }

        /** 건너편에서 온 데이터를 이쪽 소켓에 쓰고, 비운 만큼 다시 허락한다. */
        fun deliver(data: ByteArray) {
            try {
                socket.getOutputStream().write(data)
                val give = synchronized(lock) {
                    consumed += data.size
                    if (consumed >= UsbFrames.INITIAL_WINDOW / 4) consumed.also { consumed = 0 } else 0
                }
                if (give > 0) send(UsbFrames.encode(UsbFrames.WINDOW, id, ByteArray(4).also { UsbFrames.putInt(it, 0, give) }))
            } catch (e: IOException) {
                drop(id, notify = true)
            }
        }
    }

    /** 문을 열고 통로를 읽기 시작한다. */
    fun start() {
        val server = ServerSocket()
        server.reuseAddress = true
        server.bind(InetSocketAddress(LOOPBACK_V4, 0))
        door = server
        doorPort = server.localPort
        thread("nb-usb-write") { writeLoop() }
        send(UsbFrames.PREFACE)
        send(UsbFrames.encode(UsbFrames.HELLO, 0, NbJson.encodeToString(UsbHello.serializer(), hello).toByteArray(Charsets.UTF_8)))
        thread("nb-usb-read") { readLoop() }
        thread("nb-usb-door") { acceptLoop(server) }
    }

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        runCatching { door?.close() }
        streams.values.forEach { runCatching { it.socket.close() } }
        streams.clear()
        val ended = services.values.toList()
        services.clear()
        synchronized(laneLock) { lanes.forEach { it.clear() }; laneLock.notifyAll() }   // 쓰는 스레드를 깨운다
        ended.forEach { runCatching { it.stream.onClosed() } }
        runCatching { closeChannel() }
        runCatching { onClosed() }
    }

    private fun thread(name: String, block: () -> Unit) = Thread(block, name).apply { isDaemon = true; start() }

    /** 링크 제어는 0번 차선, 엔진 흐름의 데이터는 2번 차선. CLOSE는 같은 흐름의 데이터를 앞지르면 안 되므로 데이터와 같은 차선이다. */
    private fun send(bytes: ByteArray) {
        val type = if (bytes.size >= UsbFrames.HEADER && !bytes.contentEquals(UsbFrames.PREFACE)) bytes[0].toInt() and 0xFF else 0
        enqueue(Outgoing(bytes), if (type == UsbFrames.DATA || type == UsbFrames.CLOSE) 2 else 0)
    }

    private fun enqueue(item: Outgoing, lane: Int) {
        if (isClosed) return
        try {
            synchronized(laneLock) {
                while (lane == 2 && lanes[2].size >= BULK_LANE_LIMIT && !isClosed) laneLock.wait(500)
                if (isClosed) return
                lanes[lane].addLast(item)
                laneLock.notifyAll()
            }
        } catch (e: InterruptedException) {
            close()
        }
    }

    private fun writeLoop() {
        try {
            while (!isClosed) {
                val item = synchronized(laneLock) {
                    while (!isClosed && lanes.all { it.isEmpty() }) laneLock.wait(500)
                    val next = lanes.firstOrNull { it.isNotEmpty() }?.removeFirst()
                    laneLock.notifyAll()
                    next
                } ?: continue
                output.write(item.bytes)
                output.flush()
                if (item.service != 0) services[item.service]?.let { s -> synchronized(s) { s.queued -= item.bytes.size - UsbFrames.HEADER } }
            }
        } catch (e: IOException) {
            close()
        } catch (e: InterruptedException) {
            close()
        }
    }

    // --- 서비스 흐름(v0.1.4 B1) ---

    /** 건너편의 서비스로 흐름을 연다. 건너편이 서비스 흐름을 모르면(v0.1.3) null — 본문 있는 OPEN을 보내지 않는다. */
    fun openService(request: UsbServiceOpen): UsbServiceStream? {
        if (isClosed || peer?.supportsServiceStreams != true) return null
        val payload = NbJson.encodeToString(UsbServiceOpen.serializer(), request).toByteArray(Charsets.UTF_8)
        if (payload.size > UsbFrames.MAX_PAYLOAD) return null
        val id = synchronized(this) { nextStream.also { nextStream += 2 } }
        val stream = UsbServiceStream(id, request, this)
        services[id] = Service(stream)
        send(UsbFrames.encode(UsbFrames.OPEN, id, payload))
        return stream
    }

    internal fun backlog(id: Int): Int = services[id]?.let { s -> synchronized(s) { s.pendingBytes + s.queued } } ?: 0

    internal fun sendService(id: Int, data: ByteArray) {
        if (data.isEmpty()) return
        val s = services[id] ?: return
        synchronized(s) { s.pending.addLast(data); s.pendingBytes += data.size }
        flushService(id)
    }

    /** 허락받은 만큼만 1번 차선에 올린다. */
    private fun flushService(id: Int) {
        val s = services[id] ?: return
        while (!isClosed) {
            val chunk = synchronized(s) {
                if (s.credit <= 0 || s.pending.isEmpty()) return
                val head = s.pending.removeFirst()
                val count = minOf(s.credit, UsbFrames.MAX_PAYLOAD, head.size)
                if (count < head.size) s.pending.addFirst(head.copyOfRange(count, head.size))
                s.pendingBytes -= count
                s.credit -= count
                s.queued += count
                UsbFrames.encode(UsbFrames.DATA, id, head, 0, count)
            }
            enqueue(Outgoing(chunk, id), 1)
        }
    }

    internal fun closeService(id: Int) {
        val s = services.remove(id) ?: return
        send(UsbFrames.encode(UsbFrames.RESET, id))
        runCatching { s.stream.onClosed() }
    }

    private fun deliverService(s: Service, data: ByteArray) {
        // 서비스가 받아 갔다 — 곧바로 다시 허락한다(쌓지 않는 것은 서비스의 몫이다).
        runCatching { s.stream.onData(data) }
        val give = synchronized(s) {
            s.consumed += data.size
            if (s.consumed >= UsbFrames.INITIAL_WINDOW / 4) s.consumed.also { s.consumed = 0 } else 0
        }
        if (give > 0) send(UsbFrames.encode(UsbFrames.WINDOW, s.stream.id, ByteArray(4).also { UsbFrames.putInt(it, 0, give) }))
    }

    private fun readLoop() {
        try {
            val reader = UsbFrameReader(input)
            reader.readPreface()
            while (!isClosed) handle(reader.next())
        } catch (e: IOException) {
            NbLog.i(tag, "usb link ended: ${e.message}")
        } finally {
            close()
        }
    }

    private fun handle(f: UsbFrame) {
        when (f.type) {
            UsbFrames.HELLO -> {
                val h = runCatching { NbJson.decodeFromString(UsbHello.serializer(), String(f.payload, Charsets.UTF_8)) }.getOrNull() ?: throw IOException("bad hello")
                peer = h
                onPeer(h, doorPort)
            }
            UsbFrames.OPEN -> {
                // 건너편이 연 흐름 → 이쪽 엔진 서버로. 번호의 홀짝이 건너편 역할과 맞아야 한다.
                val fromHost = f.stream % 2 == 1
                val port = localServerPort()
                if (f.stream == 0 || fromHost == host || streams.containsKey(f.stream) || services.containsKey(f.stream)) {
                    send(UsbFrames.encode(UsbFrames.RESET, f.stream)); return
                }
                if (f.payload.isNotEmpty()) {
                    // 서비스 흐름 — 엔진 서버가 아니라 앱 안의 서비스로. 모르는 서비스면 끊는다.
                    val request = runCatching { NbJson.decodeFromString(UsbServiceOpen.serializer(), String(f.payload, Charsets.UTF_8)) }.getOrNull()
                    val stream = request?.let { UsbServiceStream(f.stream, it, this) }
                    if (stream != null) services[f.stream] = Service(stream)
                    if (stream == null || !runCatching { onService(stream) }.getOrDefault(false)) {
                        services.remove(f.stream)
                        send(UsbFrames.encode(UsbFrames.RESET, f.stream))
                    }
                    return
                }
                if (port <= 0) {
                    send(UsbFrames.encode(UsbFrames.RESET, f.stream)); return
                }
                // 데이터가 바로 뒤따라온다 — 이쪽 서버에 먼저 붙인 뒤에 흐름을 등록한다(루프백이라 곧바로 붙는다).
                val socket = Socket()
                try {
                    socket.connect(InetSocketAddress(LOOPBACK_V4, port), 5_000)
                } catch (e: IOException) {
                    runCatching { socket.close() }
                    send(UsbFrames.encode(UsbFrames.RESET, f.stream)); return
                }
                val stream = Stream(f.stream, socket)
                streams[f.stream] = stream
                thread("nb-usb-in-${f.stream}") { stream.pump() }
            }
            UsbFrames.DATA -> services[f.stream]?.let { deliverService(it, f.payload) } ?: streams[f.stream]?.deliver(f.payload)
            UsbFrames.WINDOW -> if (f.payload.size == 4) {
                val grant = UsbFrames.getInt(f.payload, 0)
                val s = services[f.stream]
                if (s != null) { synchronized(s) { s.credit += grant }; flushService(f.stream) } else streams[f.stream]?.grant(grant)
            }
            UsbFrames.CLOSE -> if (services.containsKey(f.stream)) drop(f.stream, notify = false) else streams[f.stream]?.let { runCatching { it.socket.shutdownOutput() } }
            UsbFrames.RESET -> drop(f.stream, notify = false)
            UsbFrames.PING -> send(UsbFrames.encode(UsbFrames.PONG, 0, f.payload))
            UsbFrames.PONG -> Unit
        }
    }

    private fun acceptLoop(server: ServerSocket) {
        try {
            while (!isClosed) {
                val socket = server.accept()
                val id = synchronized(this) { nextStream.also { nextStream += 2 } }
                val stream = Stream(id, socket)
                streams[id] = stream
                send(UsbFrames.encode(UsbFrames.OPEN, id))
                thread("nb-usb-out-$id") { stream.pump() }
            }
        } catch (e: IOException) {
            // 문이 닫혔다(통로 종료).
        }
    }

    private fun drop(id: Int, notify: Boolean) {
        services.remove(id)?.let { svc ->
            runCatching { svc.stream.onClosed() }
            if (notify) send(UsbFrames.encode(UsbFrames.RESET, id))
            return
        }
        val s = streams.remove(id) ?: return
        runCatching { s.socket.close() }
        if (notify) send(UsbFrames.encode(UsbFrames.RESET, id))
    }
}

private const val BULK_LANE_LIMIT = 256

/** IPv4 루프백. Android의 `InetAddress.getLoopbackAddress()`는 `::1`을 줘서, 127.0.0.1로 오는 연결이 거절된다(실기 확인 2026-11-23). */
internal val LOOPBACK_V4: InetAddress = InetAddress.getByAddress("localhost", byteArrayOf(127, 0, 0, 1))
