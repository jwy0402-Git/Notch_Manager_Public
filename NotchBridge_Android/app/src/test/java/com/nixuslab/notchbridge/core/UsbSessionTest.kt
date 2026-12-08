package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.usb.UsbFrames
import com.nixuslab.notchbridge.core.usb.UsbHello
import com.nixuslab.notchbridge.core.usb.UsbLinkRunner
import com.nixuslab.notchbridge.core.usb.UsbSync
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * USB 통로 동기화(v0.1.3 B12) — 케이블 대신 소켓 한 쌍으로 확인한다.
 * 실기에서 본 문제: 앱이 꺼졌다 켜지면 건너편이 이전에 써 둔 바이트가 새 연결의 첫머리에 섞였다.
 */
class UsbSessionTest {
    private fun pair(): Pair<Socket, Socket> {
        ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { server ->
            val a = Socket("127.0.0.1", server.localPort)
            return a to server.accept()
        }
    }

    @Test
    fun syncDiscardsBytesLeftByAnEarlierSession() {
        val (a, b) = pair()
        // b가 꺼지기 전에 써 둔 것들(서문·HELLO·옛 SYNC/ACK), a의 옛 바이트.
        b.getOutputStream().write(UsbFrames.PREFACE + UsbFrames.encode(UsbFrames.HELLO, 0, "{\"stale\":true}".toByteArray()))
        b.getOutputStream().write(UsbSync.SYNC + ByteArray(16) { 9 } + UsbSync.ACK + ByteArray(16) { 8 })
        a.getOutputStream().write(ByteArray(300) { 0xEE.toByte() })
        var leftA: ByteArray? = null
        var leftB: ByteArray? = null
        val ta = thread { leftA = UsbSync.perform(a.getInputStream(), a.getOutputStream()) }
        val tb = thread { leftB = UsbSync.perform(b.getInputStream(), b.getOutputStream()) }
        ta.join(10_000); tb.join(10_000)
        assertEquals(0, leftA!!.size)
        assertEquals(0, leftB!!.size)
        a.getOutputStream().write("fresh-a".toByteArray())
        val got = ByteArray(7)
        var n = 0
        while (n < 7) n += b.getInputStream().read(got, n, 7 - n)
        assertArrayEquals("fresh-a".toByteArray(), got)
        a.close(); b.close()
    }

    @Test
    fun relinksOnTheSameChannelAndEndsWhenTheChannelDies() {
        val (a, b) = pair()
        val hostUp = Semaphore(0)
        val phoneUp = Semaphore(0)
        val ended = Semaphore(0)
        val downs = AtomicInteger()
        val host = UsbLinkRunner(a.getInputStream(), a.getOutputStream(), true, { UsbHello(fingerprint = "AA", alias = "mac", platform = "macos", serverPort = 0) }, { 0 }, { a.close() })
        host.onPeer = { peer, door -> assertTrue(door > 0 && peer.alias == "phone"); hostUp.release() }
        host.onDown = { downs.incrementAndGet() }
        host.onEnded = { ended.release() }
        val phone = UsbLinkRunner(b.getInputStream(), b.getOutputStream(), false, { UsbHello(fingerprint = "BB", alias = "phone", platform = "android", serverPort = 0) }, { 0 }, { b.close() })
        phone.onPeer = { _, _ -> phoneUp.release() }
        host.start(); phone.start()
        assertTrue(hostUp.tryAcquire(10, TimeUnit.SECONDS) && phoneUp.tryAcquire(10, TimeUnit.SECONDS))
        // 통로에 프레임이 아닌 바이트가 끼어든다(건너편 앱이 다시 시작해 보낸 것과 같은 상황).
        b.getOutputStream().write(ByteArray(9) { 0xFF.toByte() })
        assertTrue(hostUp.tryAcquire(10, TimeUnit.SECONDS) && phoneUp.tryAcquire(10, TimeUnit.SECONDS))
        assertEquals(1, downs.get())
        phone.close()
        assertTrue(ended.tryAcquire(10, TimeUnit.SECONDS))
        assertEquals(2, downs.get())
        host.close()
    }
}
