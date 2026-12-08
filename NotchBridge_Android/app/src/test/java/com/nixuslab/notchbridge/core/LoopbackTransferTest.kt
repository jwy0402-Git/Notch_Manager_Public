package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.client.CallHandle
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.PrepareResult
import com.nixuslab.notchbridge.core.client.SendListener
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.client.SendTarget
import com.nixuslab.notchbridge.core.client.Sender
import com.nixuslab.notchbridge.core.client.TransferException
import com.nixuslab.notchbridge.core.http.HttpResponseParser
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.PeerContact
import com.nixuslab.notchbridge.core.server.PortConflictException
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.server.ServerConfig
import com.nixuslab.notchbridge.core.server.SessionEndReason
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.tls.SoftwareIdentity
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager
import kotlin.random.Random
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/**
 * JVM loopback TLS 통합 테스트: 소프트웨어 신원으로 서버와 클라이언트를 띄워
 * register → prepare-upload(테스트 훅으로 자동 승인) → upload를 실제 mTLS 위에서 확인한다.
 */
class LoopbackTransferTest {
    companion object {
        lateinit var serverId: SoftwareIdentity
        lateinit var clientId: SoftwareIdentity
        lateinit var strangerId: SoftwareIdentity

        @BeforeClass
        @JvmStatic
        fun identities() {
            serverId = IdentityGenerator.generate("NotchBridge Test Receiver")
            clientId = IdentityGenerator.generate("NotchBridge Test Sender")
            strangerId = IdentityGenerator.generate("NotchBridge Stranger")
        }
    }

    enum class Mode { ACCEPT, REJECT, NEVER }

    /** 테스트 훅: 승인 결정을 자동으로 내리고, 확정 파일을 outDir에 복사한다. */
    inner class TestDelegate : ReceiveDelegate {
        @Volatile var mode = Mode.ACCEPT
        @Volatile var trust = TrustLevel.UNKNOWN
        val requests = CopyOnWriteArrayList<IncomingRequest>()
        val registered = CopyOnWriteArrayList<PeerContact>()
        val committed = CopyOnWriteArrayList<CommitRequest>()
        val ended = CopyOnWriteArrayList<SessionEndReason>()
        val failCommitOnce: MutableSet<String> = Collections.synchronizedSet(HashSet())
        @Volatile var commitDelayMs = 0L
        @Volatile var approvalLatch = CountDownLatch(1)

        override fun trustLevel(fingerprint: String) = trust
        override fun onPeerRegistered(peer: PeerContact) { registered += peer }
        override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) {
            requests += request
            approvalLatch.countDown()
            when (mode) {
                Mode.ACCEPT -> handle.accept()
                Mode.REJECT -> handle.reject()
                Mode.NEVER -> Unit
            }
        }
        override fun availableBytes(): Long = Long.MAX_VALUE / 4
        override fun commit(request: CommitRequest): String {
            if (failCommitOnce.remove(request.safeName)) throw java.io.IOException("simulated disk error")
            if (commitDelayMs > 0) Thread.sleep(commitDelayMs)
            committed += request
            val out = File(outDir, request.safeName)
            request.partial.copyTo(out, overwrite = true)
            return out.absolutePath
        }
        override fun onSessionEnded(snapshot: ReceiveSnapshot, reason: SessionEndReason) { ended += reason }
    }

    private lateinit var tmp: File
    private lateinit var outDir: File
    private lateinit var partialDir: File
    private lateinit var delegate: TestDelegate
    private lateinit var server: LocalSendServer
    private lateinit var client: LocalSendClient
    private lateinit var endpoint: Endpoint
    private val clientSelf by lazy { SelfDevice("Test Sender", "JVM", "mobile", clientId.fingerprint) }

    @Before
    fun setUp() {
        tmp = Files.createTempDirectory("nb-loopback").toFile()
        outDir = File(tmp, "out").apply { mkdirs() }
        partialDir = File(tmp, "partial")
        delegate = TestDelegate()
        server = LocalSendServer(
            identity = serverId,
            selfDevice = { SelfDevice("Test Receiver", "JVM", "desktop", serverId.fingerprint) },
            delegate = delegate,
            partialDir = partialDir,
            config = ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), approvalTimeoutMs = 3_000),
        )
        val start = server.start()
        endpoint = Endpoint("127.0.0.1", start.port)
        client = LocalSendClient(clientId)
    }

    @After
    fun tearDown() {
        server.stop()
        tmp.deleteRecursively()
    }

    private class FileSource(val file: File, override val mimeType: String = "application/octet-stream") : SendSource {
        override val displayName: String = file.name
        override val sizeHint: Long = file.length()
        override val modified: String? = "2026-10-31T12:34:56Z"
        override fun open(): InputStream = file.inputStream()
    }

    private fun makeFile(name: String, size: Int, seed: Int): File =
        File(tmp, name).apply { writeBytes(Random(seed).nextBytes(size)) }

    private fun target() = SendTarget(endpoint, serverId.fingerprint, "Test Receiver")
    private fun sender() = Sender(client) { clientSelf.register(53317) }

    @Test
    fun registerReturnsServerInfoAndRecordsTlsFingerprint() {
        val r = client.register(endpoint, clientSelf.register(53317), pin = null)
        assertEquals(serverId.fingerprint, r.observedFingerprint)
        assertEquals(serverId.fingerprint, r.info.fingerprint)
        assertEquals("2.2", r.info.version)
        assertEquals(1, delegate.registered.size)
        assertEquals(clientId.fingerprint, delegate.registered[0].tlsFingerprint)

        val pinned = client.info(endpoint, pin = serverId.fingerprint.lowercase())
        assertEquals("Test Receiver", pinned.info.alias)
    }

    @Test
    fun registerPrepareUploadThreeFilesIncluding5MB() {
        client.register(endpoint, clientSelf.register(53317), pin = serverId.fingerprint)
        val sources = listOf(
            makeFile("note.txt", 37, 1),
            makeFile("photo.jpg", 200_000, 2),
            makeFile("video.bin", 5 * 1024 * 1024 + 123, 3),
        )
        val files = sources.mapIndexed { i, f -> OutgoingFile("id$i", FileSource(f)) }
        val events = CopyOnWriteArrayList<String>()
        val listener = object : SendListener {
            override fun onStatus(file: OutgoingFile) { events += "${file.id}:${file.status.state}" }
        }
        val s = sender()
        val call = CallHandle()
        s.hashAll(files, listener, call)
        files.forEach { assertTrue(it.moveTo(TransferState.QUEUED)) }
        s.send(target(), files, call, listener)

        files.forEach { assertEquals("${it.id}: ${it.status}", TransferState.COMPLETED, it.status.state) }
        // 수신 측 바이트·SHA-256 일치
        for (src in sources) {
            val got = File(outDir, src.name)
            assertTrue("${src.name} saved", got.exists())
            assertArrayEquals(src.readBytes(), got.readBytes())
            assertEquals(Hashing.sha256Hex(src).sha256, Hashing.sha256Hex(got).sha256)
        }
        assertTrue(delegate.committed.all { it.sha256Verified })
        // 승인 프롬프트의 지문은 TLS로 관측한 클라이언트 인증서 지문
        val req = delegate.requests.single()
        assertEquals(clientId.fingerprint, req.fingerprint)
        assertFalse(req.fingerprintMismatch)
        assertEquals(3, req.fileCount)
        // COMPLETED 앞에는 반드시 VERIFYING
        for (f in files) {
            val seq = events.filter { it.startsWith("${f.id}:") }.map { it.substringAfter(':') }
            assertEquals(seq.indexOf("COMPLETED") - 1, seq.indexOf("VERIFYING"))
        }
        // .partial이 남지 않는다
        assertTrue(partialDir.listFiles().isNullOrEmpty())
        assertTrue(waitFor { delegate.ended.contains(SessionEndReason.COMPLETED) })
        assertNull(server.activeSnapshot())
    }

    @Test
    fun wrongSha256Gives422AndSessionFrees() {
        val f = makeFile("bad.bin", 4096, 7)
        val dto = FileDto(id = "x", fileName = f.name, size = f.length(), sha256 = "0".repeat(64))
        val prep = client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("x" to dto)), CallHandle())
        val accepted = (prep as PrepareResult.Accepted).response
        try {
            client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "x", accepted.files["x"]!!, f.length(), f::inputStream, CallHandle())
            fail("expected 422")
        } catch (e: TransferException) {
            assertEquals(422, e.httpStatus)
            assertEquals(ErrorCode.CHECKSUM_MISMATCH, e.code)
        }
        assertFalse(File(outDir, f.name).exists())
        assertTrue(partialDir.listFiles().isNullOrEmpty())
        assertTrue(waitFor { server.activeSnapshot() == null })
    }

    @Test
    fun missingSha256IsSizeOnlyVerification() {
        val f = makeFile("nohash.bin", 1000, 9)
        val dto = FileDto(id = "n", fileName = f.name, size = f.length(), sha256 = null)
        val accepted = (client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("n" to dto)), CallHandle()) as PrepareResult.Accepted).response
        client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "n", accepted.files["n"]!!, f.length(), f::inputStream, CallHandle())
        assertFalse(delegate.committed.single().sha256Verified)
        assertArrayEquals(f.readBytes(), File(outDir, f.name).readBytes())
    }

    @Test
    fun wrongTokenOrOtherCertificateGives403() {
        val f = makeFile("t.bin", 2048, 11)
        val dto = FileDto(id = "t", fileName = f.name, size = f.length(), sha256 = Hashing.sha256Hex(f).sha256)
        val accepted = (client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("t" to dto)), CallHandle()) as PrepareResult.Accepted).response
        try {
            client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "t", "deadbeef", f.length(), f::inputStream, CallHandle())
            fail("expected 403")
        } catch (e: TransferException) {
            assertEquals(403, e.httpStatus)
            assertEquals(ErrorCode.CONNECTION_REJECTED, e.code)
        }
        // 올바른 토큰이라도 다른 클라이언트 인증서면 403(같은 IP)
        val stranger = LocalSendClient(strangerId)
        try {
            stranger.upload(endpoint, serverId.fingerprint, accepted.sessionId, "t", accepted.files["t"]!!, f.length(), f::inputStream, CallHandle())
            fail("expected 403")
        } catch (e: TransferException) {
            assertEquals(403, e.httpStatus)
        }
        // 잘못된 세션 ID → 409, 다른 기기의 prepare-upload → 409(세션은 하나)
        try {
            client.upload(endpoint, serverId.fingerprint, "other-session", "t", accepted.files["t"]!!, f.length(), f::inputStream, CallHandle())
            fail("expected 409")
        } catch (e: TransferException) {
            assertEquals(409, e.httpStatus)
        }
        try {
            stranger.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(SelfDevice("S", "JVM", "mobile", strangerId.fingerprint).register(53317), mapOf("t" to dto)), CallHandle())
            fail("expected 409")
        } catch (e: TransferException) {
            assertEquals(409, e.httpStatus)
        }
        // 정상 토큰은 여전히 동작
        client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "t", accepted.files["t"]!!, f.length(), f::inputStream, CallHandle())
        assertArrayEquals(f.readBytes(), File(outDir, f.name).readBytes())
    }

    /** 수신기는 검증·저장(MediaStore 복사 등)을 마친 뒤 200을 준다. 그 시간이 일반 읽기 timeout보다 길어도 실패로 보면 안 된다. */
    @Test
    fun slowCommitAfterBodyDoesNotTimeOutSender() {
        delegate.commitDelayMs = 1_500
        val shortTimeoutClient = LocalSendClient(clientId, connectTimeoutMs = 3_000, ioTimeoutMs = 500)
        val f = OutgoingFile("slow", FileSource(makeFile("slow.bin", 64 * 1024, 23)))
        val s = Sender(shortTimeoutClient) { clientSelf.register(53317) }
        val l = object : SendListener {}
        s.hashAll(listOf(f), l, CallHandle())
        f.moveTo(TransferState.QUEUED)
        s.send(target(), listOf(f), CallHandle(), l)
        assertEquals("${f.status}", TransferState.COMPLETED, f.status.state)
    }

    @Test
    fun pinningFailsWithWrongFingerprint() {
        for (block in listOf<() -> Unit>(
            { client.register(endpoint, clientSelf.register(53317), pin = clientId.fingerprint) },
            { client.info(endpoint, pin = "00".repeat(32)) },
        )) {
            try {
                block()
                fail("expected TLS_VERIFICATION_FAILED")
            } catch (e: TransferException) {
                assertEquals(ErrorCode.TLS_VERIFICATION_FAILED, e.code)
            }
        }
        // 고정 실패 시 서버에 요청이 닿지 않는다
        assertTrue(delegate.registered.isEmpty())
        // Sender 경로도 같은 코드로 실패
        val f = OutgoingFile("p", FileSource(makeFile("p.bin", 10, 5)))
        val s = sender()
        s.hashAll(listOf(f), object : SendListener {}, CallHandle())
        f.moveTo(TransferState.QUEUED)
        s.send(SendTarget(endpoint, "AB".repeat(32), "x"), listOf(f), CallHandle(), object : SendListener {})
        assertEquals(TransferState.FAILED, f.status.state)
        assertEquals(ErrorCode.TLS_VERIFICATION_FAILED, f.status.errorCode)
        assertTrue(delegate.requests.isEmpty())
    }

    @Test
    fun clientWithoutCertificateIsRefused() {
        val trustAll = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val ctx = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trustAll), SecureRandom()) }
        var gotResponse = false
        try {
            (ctx.socketFactory.createSocket() as SSLSocket).use { s ->
                s.connect(InetSocketAddress(endpoint.host, endpoint.port), 3000)
                s.soTimeout = 3000
                s.startHandshake()
                s.outputStream.write("GET /api/localsend/v2/info HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n".toByteArray())
                s.outputStream.flush()
                HttpResponseParser.read(s.inputStream)
                gotResponse = true
            }
        } catch (e: Exception) {
            // 기대: 핸드셰이크 실패 또는 연결 종료
        }
        assertFalse("server must require a client certificate", gotResponse)
    }

    @Test
    fun rejectionGives403AndRetryOpensNewSession() {
        delegate.mode = Mode.REJECT
        val src = makeFile("r.bin", 3000, 13)
        val f = OutgoingFile("r", FileSource(src))
        val s = sender()
        val l = object : SendListener {}
        s.hashAll(listOf(f), l, CallHandle())
        f.moveTo(TransferState.QUEUED)
        s.send(target(), listOf(f), CallHandle(), l)
        assertEquals(TransferState.FAILED, f.status.state)
        assertEquals(ErrorCode.CONNECTION_REJECTED, f.status.errorCode)

        // 재시도: 같은 항목(retryCount+1), 새 prepare-upload 세션
        delegate.mode = Mode.ACCEPT
        delegate.failCommitOnce += "r.bin"
        assertEquals(listOf(f), s.requeueFailed(listOf(f), l))
        assertEquals(1, f.status.retryCount)
        s.send(target(), listOf(f), CallHandle(), l)
        assertEquals(TransferState.FAILED, f.status.state) // 저장 실패(500)
        assertEquals(ErrorCode.STORAGE_INSUFFICIENT, f.status.errorCode)
        s.requeueFailed(listOf(f), l)
        s.send(target(), listOf(f), CallHandle(), l)
        assertEquals(TransferState.COMPLETED, f.status.state)
        assertEquals(2, f.status.retryCount)
        assertEquals(3, delegate.requests.size) // 시도마다 새 prepare-upload
        assertArrayEquals(src.readBytes(), File(outDir, "r.bin").readBytes())
    }

    @Test
    fun cancelWhileWaitingForApprovalFreesReceiver() {
        delegate.mode = Mode.NEVER
        val f = OutgoingFile("c", FileSource(makeFile("c.bin", 100, 17)))
        val s = sender()
        val l = object : SendListener {}
        s.hashAll(listOf(f), l, CallHandle())
        f.moveTo(TransferState.QUEUED)
        val call = CallHandle()
        val t = Thread { s.send(target(), listOf(f), call, l) }.apply { start() }
        assertTrue(delegate.approvalLatch.await(5, TimeUnit.SECONDS))
        assertEquals(TransferState.WAITING_FOR_APPROVAL, f.status.state)
        call.cancel()
        t.join(10_000)
        assertEquals(TransferState.CANCELLED, f.status.state)
        // 송신자의 /cancel로 승인 대기가 풀려, 바로 다음 요청이 409 없이 진행된다
        delegate.mode = Mode.ACCEPT
        val g = OutgoingFile("g", FileSource(makeFile("g.bin", 100, 19)))
        s.hashAll(listOf(g), l, CallHandle())
        g.moveTo(TransferState.QUEUED)
        assertTrue(waitFor {
            s.send(target(), listOf(g), CallHandle(), l)
            if (g.status.state == TransferState.FAILED) g.moveTo(TransferState.QUEUED)
            g.status.state == TransferState.COMPLETED
        })
    }

    @Test
    fun approvalTimeoutGives403() {
        delegate.mode = Mode.NEVER
        val dto = FileDto(id = "w", fileName = "w.bin", size = 1)
        val started = System.nanoTime()
        try {
            client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("w" to dto)), CallHandle())
            fail("expected 403")
        } catch (e: TransferException) {
            assertEquals(403, e.httpStatus)
        }
        assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) >= 2_900)
    }

    @Test
    fun revokedDeviceGets403WithoutPrompt() {
        delegate.trust = TrustLevel.REVOKED
        val dto = FileDto(id = "v", fileName = "v.bin", size = 1)
        try {
            client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("v" to dto)), CallHandle())
            fail("expected 403")
        } catch (e: TransferException) {
            assertEquals(403, e.httpStatus)
        }
        assertTrue(delegate.requests.isEmpty())
    }

    @Test
    fun emptyFilesGives204AndRateLimitGives429() {
        val empty = client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), emptyMap()), CallHandle())
        assertEquals(PrepareResult.NothingToSend, empty)
        repeat(4) { client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), emptyMap()), CallHandle()) }
        try {
            client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), emptyMap()), CallHandle())
            fail("expected 429")
        } catch (e: TransferException) {
            assertEquals(429, e.httpStatus)
        }
    }

    @Test
    fun portFallbackWhenPreferredIsBusy() {
        ServerSocket().use { blocker ->
            blocker.bind(InetSocketAddress(InetAddress.getLoopbackAddress(), 0))
            val busy = blocker.localPort
            val other = LocalSendServer(
                serverId, { SelfDevice("x", "x", "desktop", serverId.fingerprint) }, TestDelegate(), File(tmp, "p2"),
                ServerConfig(preferredPort = busy, fallbackPorts = (busy + 1)..(busy + 10), bindAddress = InetAddress.getLoopbackAddress()),
            )
            try {
                val start = other.start()
                assertTrue(start.portConflict)
                assertTrue(start.port in (busy + 1)..(busy + 10))
                Socket("127.0.0.1", start.port).close()
            } catch (e: PortConflictException) {
                fail("fallback ports should have been free: ${e.message}")
            } finally {
                other.stop()
            }
        }
    }

    private fun waitFor(timeoutMs: Long = 5_000, cond: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) {
            if (cond()) return true
            Thread.sleep(50)
        }
        return cond()
    }
}
