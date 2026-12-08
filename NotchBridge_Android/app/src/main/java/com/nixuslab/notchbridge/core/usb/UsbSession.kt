package com.nixuslab.notchbridge.core.usb

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.SecureRandom
import java.util.concurrent.CountDownLatch

/**
 * USB 직접 연결(v0.1.3 B12) — 통로 동기화와 연결 유지. Mac `BridgeUSBSession.swift`와 같은 규칙(계약 `usb_link_frames.json`의 `sync`).
 *
 * 케이블 통로에는 "연결"이 없다. 한쪽 앱이 꺼졌다 켜지면 건너편이 이전에 써 둔 바이트가 남아 새 연결의 첫머리에 섞인다(실기 확인 2026-11-23).
 * 그래서 다중화기를 올리기 전에 새 난수를 주고받아 "여기부터 새 연결"인 자리를 맞춘다.
 *   SYNC = "NBSYNC1\n" + 내 난수(16) · ACK = "NBSACK1\n" + 건너편 난수(16)
 */
object UsbSync {
    val SYNC: ByteArray = "NBSYNC1\n".toByteArray(Charsets.US_ASCII)
    val ACK: ByteArray = "NBSACK1\n".toByteArray(Charsets.US_ASCII)
    const val NONCE = 16

    fun randomNonce(): ByteArray = ByteArray(NONCE).also { SecureRandom().nextBytes(it) }

    private fun indexOf(haystack: ByteArray, needle: ByteArray): Int {
        outer@ for (i in 0..haystack.size - needle.size) {
            for (j in needle.indices) if (haystack[i + j] != needle[j]) continue@outer
            return i
        }
        return -1
    }

    /** 통로를 맞춘다. 돌려주는 값: ACK 바로 뒤에 이미 읽힌 새 연결의 바이트. */
    fun perform(input: InputStream, output: OutputStream, nonce: ByteArray = randomNonce()): ByteArray {
        var buffer = ByteArray(0)
        var lastPeer: ByteArray? = null
        val chunk = ByteArray(16384)   // Android 액세서리 통로는 16384바이트 이상의 버퍼로 읽어야 한다
        output.write(SYNC + nonce); output.flush()
        while (true) {
            while (true) {
                val s = indexOf(buffer, SYNC)
                val a = indexOf(buffer, ACK)
                val at = listOf(s, a).filter { it >= 0 }.minOrNull()
                if (at == null) {
                    if (buffer.size >= SYNC.size) buffer = buffer.copyOfRange(buffer.size - (SYNC.size - 1), buffer.size)
                    break
                }
                val end = at + SYNC.size + NONCE
                if (buffer.size < end) {
                    buffer = buffer.copyOfRange(at, buffer.size)
                    break
                }
                val value = buffer.copyOfRange(at + SYNC.size, end)
                buffer = buffer.copyOfRange(end, buffer.size)
                if (at == s) {
                    if (lastPeer == null || !value.contentEquals(lastPeer)) {
                        lastPeer = value
                        output.write(SYNC + nonce); output.flush()
                        output.write(ACK + value); output.flush()
                    }
                } else if (value.contentEquals(nonce)) {
                    return buffer
                }
            }
            val n = input.read(chunk)
            if (n < 0) throw EOFException("usb link closed")
            buffer += chunk.copyOf(n)
        }
    }
}

/** 한 번의 연결이 쓰는 읽기 길: 먼저 읽힌 바이트를 내주고, 바탕 통로에 읽기가 걸려 있는지 알려 준다. */
private class SessionInput(private val base: InputStream, private var pending: ByteArray) : InputStream() {
    @Volatile var reading = false
        private set
    @Volatile var ended = false

    override fun read(): Int {
        val one = ByteArray(1)
        return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xFF
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (ended) throw IOException("usb session ended")
        if (pending.isNotEmpty()) {
            val n = minOf(len, pending.size)
            pending.copyInto(b, off, 0, n)
            pending = pending.copyOfRange(n, pending.size)
            return n
        }
        reading = true
        try {
            return base.read(b, off, len)
        } finally {
            reading = false
        }
    }
}

private class SessionOutput(private val base: OutputStream) : OutputStream() {
    @Volatile var ended = false
    private val lock = Any()

    override fun write(b: Int) = write(byteArrayOf(b.toByte()), 0, 1)

    override fun write(b: ByteArray, off: Int, len: Int) = synchronized(lock) {
        if (ended) throw IOException("usb session ended")
        base.write(b, off, len)
    }

    override fun flush() = base.flush()

    /** 진행 중인 쓰기가 끝날 때까지 기다린다. */
    fun drain() = synchronized(lock) { }
}

/**
 * 통로 하나(= 꽂힌 케이블 하나)를 맡아, 맞추고 → 다중화기를 올리고 → 끊기면 다시 맞춘다. 통로 자체가 죽으면 끝난다.
 * [closeChannel]은 끝날 때 한 번 부른다.
 */
class UsbLinkRunner(
    private val input: InputStream,
    private val output: OutputStream,
    private val host: Boolean,
    private val hello: () -> UsbHello,
    private val localServerPort: () -> Int,
    private val closeChannel: () -> Unit = {},
) {
    @Volatile private var stopped = false
    @Volatile private var mux: UsbMux? = null
    /** 건너편과 이어졌다(문 포트). */
    var onPeer: (UsbHello, doorPort: Int) -> Unit = { _, _ -> }
    /** 이어졌던 연결이 끊겼다(통로는 살아 있을 수 있다). */
    var onDown: (UsbHello) -> Unit = {}
    /** 통로가 끝났다(케이블이 뽑혔거나 [close]). */
    var onEnded: () -> Unit = {}
    /** 건너편이 서비스 흐름을 열었다(v0.1.4 B1) — 받으면 true. */
    @Volatile var onService: (UsbServiceStream) -> Boolean = { false }

    /** 지금 이어진 연결에서 건너편 서비스로 흐름을 연다(v0.1.4 B1). 이어져 있지 않거나 건너편이 모르면 null. */
    fun openService(request: UsbServiceOpen): UsbServiceStream? = mux?.openService(request)
    /** 지금 이어진 건너편이 서비스 흐름을 아는가. */
    val peerSupportsServices: Boolean get() = mux?.peer?.supportsServiceStreams == true

    val isClosed: Boolean get() = stopped

    fun start() {
        Thread({ run() }, "nb-usb-link").apply { isDaemon = true; start() }
    }

    fun close() {
        if (stopped) return
        stopped = true
        mux?.close()
        runCatching { closeChannel() }
    }

    private fun run() {
        var barren = 0
        try {
            while (!stopped && barren < MAX_BARREN) {
                val leftover = UsbSync.perform(input, output)
                val sessionIn = SessionInput(input, leftover)
                val sessionOut = SessionOutput(output)
                val done = CountDownLatch(1)
                val m = UsbMux(sessionIn, sessionOut, host, hello(), localServerPort)
                m.onPeer = { peer, door -> onPeer(peer, door) }
                m.onService = { stream -> onService(stream) }
                m.onClosed = { done.countDown() }
                mux = m
                m.start()
                done.await()
                mux = null
                sessionIn.ended = true
                sessionOut.ended = true
                val peer = m.peer
                if (peer != null) {
                    barren = 0
                    runCatching { onDown(peer) }
                } else {
                    barren++
                }
                sessionOut.drain()
                if (sessionIn.reading) break
            }
        } catch (e: IOException) {
            // 통로가 죽었다(케이블 분리).
        } catch (e: InterruptedException) {
            // 끝낸다.
        }
        val already = stopped
        stopped = true
        if (!already) runCatching { closeChannel() }
        runCatching { onEnded() }
    }

    companion object {
        const val MAX_BARREN = 8
    }
}
