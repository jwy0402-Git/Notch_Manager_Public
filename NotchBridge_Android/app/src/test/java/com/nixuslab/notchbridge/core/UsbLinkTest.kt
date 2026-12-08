package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.usb.UsbFrameReader
import com.nixuslab.notchbridge.core.usb.UsbFrames
import com.nixuslab.notchbridge.core.usb.UsbHello
import com.nixuslab.notchbridge.core.usb.UsbMux
import com.nixuslab.notchbridge.core.usb.UsbServiceOpen
import com.nixuslab.notchbridge.core.usb.UsbServiceStream
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * USB 직접 연결(v0.1.3 B12)의 다중화 계층 — 케이블 대신 파이프로 확인한다(실제 USB·액세서리는 실기).
 * 틀이 공통 계약과 같다, 여러 흐름이 섞이지 않는다, 큰 데이터가 손상 없이 간다, 통로가 끊기면 닫힌다.
 */
class UsbLinkTest {
    private fun contract() = NbJson.parseToJsonElement(run {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        repeat(6) {
            val f = File(dir, "NotchBridge_Shared/contracts/usb_link_frames.json")
            if (f.isFile) return@run f.readText(Charsets.UTF_8)
            dir = dir?.parentFile
        }
        throw AssertionError("usb_link_frames.json not found")
    }).jsonObject

    private fun hex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    @Test
    fun framesMatchTheSharedContract() {
        val c = contract()
        assertArrayEquals(hex(c["preface"]!!.jsonPrimitive.content), UsbFrames.PREFACE)
        assertEquals(c["maxPayload"]!!.jsonPrimitive.int, UsbFrames.MAX_PAYLOAD)
        assertEquals(c["initialWindow"]!!.jsonPrimitive.int, UsbFrames.INITIAL_WINDOW)
        var wire = UsbFrames.PREFACE
        val frames = c["frames"]!!.jsonArray.map { it.jsonObject }
        for (f in frames) {
            val name = f["name"]!!.jsonPrimitive.content
            val encoded = UsbFrames.encode(f["type"]!!.jsonPrimitive.int, f["stream"]!!.jsonPrimitive.int, hex(f["payloadHex"]!!.jsonPrimitive.content))
            assertArrayEquals(name, hex(f["hex"]!!.jsonPrimitive.content), encoded)
            wire += encoded
        }
        val reader = UsbFrameReader(ByteArrayInputStream(wire))
        reader.readPreface()
        for (f in frames) {
            val got = reader.next()
            assertEquals(f["type"]!!.jsonPrimitive.int, got.type)
            assertEquals(f["stream"]!!.jsonPrimitive.int, got.stream)
            assertArrayEquals(hex(f["payloadHex"]!!.jsonPrimitive.content), got.payload)
        }
        val hello = NbJson.decodeFromString(UsbHello.serializer(), String(hex(frames[0]["payloadHex"]!!.jsonPrimitive.content), Charsets.UTF_8))
        assertEquals("MacBook Pro" to 53317, hello.alias to hello.serverPort)
        try { UsbFrameReader(ByteArrayInputStream("HELLO!!".toByteArray())).readPreface(); fail("bad preface accepted") } catch (e: IOException) { }
        try { UsbFrameReader(ByteArrayInputStream(byteArrayOf(99, 0, 0, 0, 1, 0, 0, 0, 0))).next(); fail("bad type accepted") } catch (e: IOException) { }
        try { UsbFrameReader(ByteArrayInputStream(byteArrayOf(3, 0, 0, 0, 1, 0, 1, 0, 0))).next(); fail("oversize accepted") } catch (e: IOException) { }
    }

    private class Echo : AutoCloseable {
        val server = ServerSocket(0, 50, InetAddress.getLoopbackAddress())
        val port: Int get() = server.localPort
        init {
            thread(isDaemon = true) {
                runCatching {
                    while (true) {
                        val s = server.accept()
                        thread(isDaemon = true) {
                            runCatching {
                                val buf = ByteArray(65536)
                                while (true) { val n = s.getInputStream().read(buf); if (n < 0) break; s.getOutputStream().write(buf, 0, n) }
                                s.close()
                            }
                        }
                    }
                }
            }
        }
        override fun close() = server.close()
    }

    private fun roundTrip(port: Int, payload: ByteArray): ByteArray {
        Socket(InetAddress.getLoopbackAddress(), port).use { s ->
            s.soTimeout = 30_000
            val writer = thread { runCatching { s.getOutputStream().write(payload); s.getOutputStream().flush() } }
            val out = ByteArray(payload.size)
            var got = 0
            try {
                while (got < out.size) { val n = s.getInputStream().read(out, got, out.size - got); if (n < 0) break; got += n }
            } catch (e: IOException) { }
            writer.join(5_000)
            return out.copyOf(got)
        }
    }

    private fun bytes(n: Int, seed: Int) = ByteArray(n) { (it * 31 + seed).toByte() }

    @Test
    fun streamsCrossTheLinkBothWaysWithoutMixingAndABrokenLinkClosesBothSides() {
        Echo().use { hostEcho -> Echo().use { phoneEcho ->
            val hostToPhone = PipedOutputStream(); val phoneIn = PipedInputStream(hostToPhone, 1 shl 16)
            val phoneToHost = PipedOutputStream(); val hostIn = PipedInputStream(phoneToHost, 1 shl 16)
            val peers = CountDownLatch(2)
            val closedCount = CountDownLatch(2)
            val host = UsbMux(hostIn, hostToPhone, host = true, hello = UsbHello(fingerprint = "AA", alias = "Mac", platform = "macos", serverPort = hostEcho.port), localServerPort = { hostEcho.port })
            val phone = UsbMux(phoneIn, phoneToHost, host = false, hello = UsbHello(fingerprint = "BB", alias = "Galaxy", platform = "android", serverPort = phoneEcho.port), localServerPort = { phoneEcho.port },
                closeChannel = { runCatching { phoneToHost.close() }; runCatching { phoneIn.close() } })
            host.onPeer = { _, _ -> peers.countDown() }; phone.onPeer = { _, _ -> peers.countDown() }
            host.onClosed = { closedCount.countDown() }; phone.onClosed = { closedCount.countDown() }
            host.start(); phone.start()
            assertTrue(peers.await(10, TimeUnit.SECONDS))
            assertEquals("Galaxy", host.peer!!.alias)
            assertEquals("Mac", phone.peer!!.alias)

            val results = arrayOfNulls<ByteArray>(4)
            val jobs = listOf(
                thread { results[0] = roundTrip(host.doorPort, bytes(70_000, 1)) },
                thread { results[1] = roundTrip(phone.doorPort, bytes(90_000, 2)) },
                thread { results[2] = roundTrip(host.doorPort, bytes(6 shl 20, 3)) },
                thread { results[3] = roundTrip(phone.doorPort, bytes(1, 4)) },
            )
            jobs.forEach { it.join(60_000) }
            assertArrayEquals(bytes(70_000, 1), results[0])
            assertArrayEquals(bytes(90_000, 2), results[1])
            assertArrayEquals(bytes(6 shl 20, 3), results[2])
            assertArrayEquals(bytes(1, 4), results[3])

            // 케이블 분리: 한쪽 통로를 닫으면 양쪽이 닫히고 문이 사라진다.
            hostToPhone.close(); hostIn.close()
            assertTrue(closedCount.await(10, TimeUnit.SECONDS))
            assertTrue(host.isClosed && phone.isClosed)
            assertTrue(runCatching { Socket(InetAddress.getLoopbackAddress(), host.doorPort).close() }.isFailure)
        } }
    }

    // --- 서비스 흐름과 쓰기 차선(v0.1.4 B1) ---

    private class Link(hostServices: List<String>? = listOf(UsbHello.SERVICE_STREAMS), phonePort: Int = 0, private val slowMs: Long = 0) : AutoCloseable {
        private val hostToPhone = PipedOutputStream(); private val phoneIn = PipedInputStream(hostToPhone, 1 shl 16)
        private val phoneToHost = PipedOutputStream(); private val hostIn = PipedInputStream(phoneToHost, 1 shl 16)
        private fun slow(out: java.io.OutputStream) = if (slowMs <= 0) out else object : java.io.OutputStream() {
            override fun write(b: Int) = out.write(b)
            override fun write(b: ByteArray, off: Int, len: Int) { Thread.sleep(slowMs); out.write(b, off, len) }
            override fun flush() = out.flush()
        }
        val host = UsbMux(hostIn, slow(hostToPhone), host = true, hello = UsbHello(fingerprint = "AA", alias = "Mac", platform = "macos", serverPort = 0, services = hostServices), localServerPort = { 0 })
        val phone = UsbMux(phoneIn, slow(phoneToHost), host = false, hello = UsbHello(fingerprint = "BB", alias = "Tab", platform = "android", serverPort = phonePort, services = listOf(UsbHello.SERVICE_STREAMS)), localServerPort = { phonePort })
        fun start() {
            val peers = CountDownLatch(2)
            host.onPeer = { _, _ -> peers.countDown() }; phone.onPeer = { _, _ -> peers.countDown() }
            host.start(); phone.start()
            assertTrue(peers.await(10, TimeUnit.SECONDS))
        }
        override fun close() { host.close(); phone.close(); runCatching { hostToPhone.close() }; runCatching { phoneToHost.close() } }
    }

    private class Collected {
        private val out = java.io.ByteArrayOutputStream()
        @Volatile var closed = 0
        @Volatile var firstAt = 0L
        @Synchronized fun add(b: ByteArray) { if (firstAt == 0L) firstAt = System.nanoTime(); out.write(b) }
        @Synchronized fun bytes(): ByteArray = out.toByteArray()
    }

    private fun waitUntil(seconds: Int = 20, condition: () -> Boolean): Boolean {
        val end = System.nanoTime() + seconds * 1_000_000_000L
        while (System.nanoTime() < end) { if (condition()) return true; Thread.sleep(10) }
        return condition()
    }

    @Test
    fun serviceStreamsCarryBytesBothWaysPastTheWindowAndReportTheirEnd() {
        Link().use { link ->
            val atHost = Collected(); val atPhone = Collected()
            var reply: UsbServiceStream? = null
            link.host.onService = { s ->
                if (s.request.service != "display") false else {
                    reply = s; s.onData = { atHost.add(it) }; s.onClosed = { atHost.closed++ }; true
                }
            }
            link.start()
            val opened = link.phone.openService(UsbServiceOpen("display", "t-1"))!!
            opened.onData = { atPhone.add(it) }; opened.onClosed = { atPhone.closed++ }
            assertEquals(0, opened.id % 2)
            val up = bytes(50_000, 7)
            opened.send(up)
            assertTrue(waitUntil { atHost.bytes().size == up.size })
            assertArrayEquals(up, atHost.bytes())
            assertEquals(UsbServiceOpen("display", "t-1"), reply!!.request)
            // 1MB는 처음 허락(256KB)의 네 배다 — 받는 쪽이 허락을 돌려줘야 끝까지 간다.
            val down = bytes(1 shl 20, 9)
            reply!!.send(down)
            assertTrue(waitUntil { atPhone.bytes().size == down.size })
            assertArrayEquals(down, atPhone.bytes())
            assertTrue(waitUntil { reply!!.backlog == 0 })
            // 모르는 서비스는 바로 끊긴다.
            val refused = link.phone.openService(UsbServiceOpen("nope"))!!
            var refusedClosed = false
            refused.onClosed = { refusedClosed = true }
            assertTrue(waitUntil { refusedClosed })
            opened.close()
            assertTrue(waitUntil { atHost.closed == 1 && atPhone.closed == 1 })
        }
    }

    @Test
    fun serviceStreamsAreNotOpenedTowardOldPeersAndOldHellosStillParse() {
        Link(hostServices = null).use { link ->
            link.start()
            assertFalse(link.phone.peer!!.supportsServiceStreams)
            assertTrue(link.host.peer!!.supportsServiceStreams)
            assertNull(link.phone.openService(UsbServiceOpen("display")))
        }
        val old = NbJson.decodeFromString(UsbHello.serializer(), """{"version":1,"fingerprint":"AA","alias":"x","platform":"macos","serverPort":1}""")
        assertNull(old.services)
        // Mac(Swift)의 서비스 흐름 OPEN 본문과 같은 이름이다.
        assertEquals(UsbServiceOpen("display", "t"), NbJson.decodeFromString(UsbServiceOpen.serializer(), """{"service":"display","token":"t"}"""))
    }

    @Test
    fun serviceFramesOvertakeBulkTransfers() {
        Echo().use { sink ->
            Link(phonePort = sink.port, slowMs = 2).use { link ->
                val atPhone = Collected()
                link.phone.onService = { s -> s.onData = { atPhone.add(it) }; true }
                link.start()
                val stream = link.host.openService(UsbServiceOpen("display"))!!
                val payload = bytes(4 shl 20, 5)
                var echoed: ByteArray? = null
                var bulkDone = 0L
                val bulk = thread { echoed = roundTrip(link.host.doorPort, payload); bulkDone = System.nanoTime() }
                Thread.sleep(150)   // 파일이 차선을 채운 뒤에
                val sent = System.nanoTime()
                stream.send("frame".toByteArray())
                assertTrue(waitUntil { atPhone.bytes().contentEquals("frame".toByteArray()) })
                val waited = (atPhone.firstAt - sent) / 1e9
                bulk.join(60_000)
                assertArrayEquals(payload, echoed)
                assertTrue("the frame waited ${waited}s behind bulk data", waited < 0.25)
                assertTrue("bulk was still running when the frame arrived", (bulkDone - atPhone.firstAt) / 1e9 > 0.3)
            }
        }
    }
}
