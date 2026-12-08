package com.nixuslab.notchbridge.core.display

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** 화면 흐름이 지나는 길 하나 — USB 서비스 흐름(Mac)이거나, PC가 이 기기의 서버에 열어 둔 연결(Windows). */
interface DisplayLink {
    /** 받는 스레드에서 불린다 — 오래 붙잡지 않는다. */
    var onData: (ByteArray) -> Unit
    var onClosed: () -> Unit
    /** 막지 않는다(화면 스레드에서 입력을 보낸다). */
    fun send(data: ByteArray)
    fun close()
}

/**
 * PC가 연 연결 위의 화면 흐름(v0.1.4 B1). 들어오는 연결이 막힌 PC는 이 기기의 서버에 먼저 접속해
 * `POST …/workspace/host/display?token=…`(Upgrade: nb-display)로 흐름을 연다 — 그 뒤로는 양쪽이 화면 흐름의 메시지를 그대로 주고받는다.
 * 쓰기는 따로 도는 스레드가 한다. [idleTimeoutMs] 동안 아무것도 오지 않으면 끊긴 것으로 본다(호스트는 2초마다 PING을 보낸다).
 */
class SocketDisplayLink(private val input: InputStream, private val output: OutputStream, private val closeSocket: () -> Unit) : DisplayLink {
    @Volatile override var onData: (ByteArray) -> Unit = {}
    @Volatile override var onClosed: () -> Unit = {}
    private val closed = AtomicBoolean(false)
    private val outgoing = LinkedBlockingQueue<ByteArray>()
    private val writer = Thread({ writeLoop() }, "nb-display-tx").apply { isDaemon = true }
    private val armed = java.util.concurrent.CountDownLatch(1)

    /** 받는 쪽([onData]·[onClosed])을 다 걸었다 — 이제부터 읽는다(그 전에 온 첫 화면을 잃지 않게). */
    fun arm() = armed.countDown()

    override fun send(data: ByteArray) {
        // 입력은 작다(19바이트) — 쌓이면 연결이 죽은 것이다.
        if (!closed.get() && outgoing.size < MAX_QUEUED) outgoing.offer(data)
    }

    private fun writeLoop() {
        try {
            while (!closed.get()) {
                val first = outgoing.poll(500, TimeUnit.MILLISECONDS) ?: continue
                output.write(first)
                while (true) output.write(outgoing.poll() ?: break)
                output.flush()
            }
        } catch (e: IOException) {
            close()
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    /** 흐름이 끝날 때까지 읽는다(부른 스레드를 쓴다 — 서버의 연결 스레드). */
    fun run() {
        writer.start()
        val buffer = ByteArray(64 * 1024)
        try {
            if (!armed.await(10, TimeUnit.SECONDS)) return close()
            while (!closed.get()) {
                val n = input.read(buffer)
                if (n < 0) break
                if (n > 0) onData(buffer.copyOf(n))
            }
        } catch (e: IOException) {
            // 시간 초과·끊김 모두 끝으로 본다.
        } finally {
            close()
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        armed.countDown()
        runCatching { closeSocket() }
        writer.interrupt()
        runCatching { onClosed() }
    }

    companion object {
        const val MAX_QUEUED = 2_000
        const val IDLE_TIMEOUT_MS = 8_000
        const val UPGRADE = "nb-display"
    }
}

/**
 * PC가 열 화면 연결을 기다리는 자리. 화면 쪽이 [expect]로 토큰을 걸어 두면, 서버가 그 토큰의 연결을 [attach]로 넘긴다.
 * 걸어 둔 토큰이 아니면 받지 않는다 — 토큰은 PC가 준 1회용이고, 그 PC(지문)의 것만 맞는다.
 */
class DisplayInbound {
    private class Slot(val fingerprint: String, val token: String) {
        var link: SocketDisplayLink? = null
    }

    private val lock = Object()
    private var slot: Slot? = null

    /** [token]의 연결을 [timeoutMs]까지 기다린다. 오지 않으면 null. */
    fun expect(fingerprint: String, token: String, timeoutMs: Long): SocketDisplayLink? {
        val mine = Slot(fingerprint.uppercase(), token)
        val deadline = System.currentTimeMillis() + timeoutMs
        synchronized(lock) {
            slot = mine
            while (mine.link == null) {
                val left = deadline - System.currentTimeMillis()
                if (left <= 0) break
                lock.wait(left)
            }
            if (slot === mine) slot = null
            return mine.link
        }
    }

    /** 서버: 그 PC가 그 토큰으로 연 연결인가. 맞으면 길을 만들어 기다리는 쪽에 넘긴다(토큰은 한 번만 쓴다). */
    fun attach(fingerprint: String, token: String?, input: InputStream, output: OutputStream, closeSocket: () -> Unit): SocketDisplayLink? = synchronized(lock) {
        val waiting = slot ?: return null
        if (token.isNullOrEmpty() || waiting.link != null || waiting.token != token || waiting.fingerprint != fingerprint.uppercase()) return null
        SocketDisplayLink(input, output, closeSocket).also { waiting.link = it; slot = null; lock.notifyAll() }
    }
}

/** USB 서비스 흐름(Mac ↔ 태블릿의 케이블)을 같은 모양으로. */
class UsbDisplayLink(private val stream: com.nixuslab.notchbridge.core.usb.UsbServiceStream) : DisplayLink {
    override var onData: (ByteArray) -> Unit
        get() = stream.onData
        set(value) { stream.onData = value }
    override var onClosed: () -> Unit
        get() = stream.onClosed
        set(value) { stream.onClosed = value }
    override fun send(data: ByteArray) { stream.send(data) }
    override fun close() = stream.close()
}
