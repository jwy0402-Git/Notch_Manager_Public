package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.client.CallHandle
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.client.OutboxSender
import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.PrepareResult
import com.nixuslab.notchbridge.core.client.SendListener
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.client.SendTarget
import com.nixuslab.notchbridge.core.client.Sender
import com.nixuslab.notchbridge.core.client.TransferException
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.http.HttpRequestWriter
import com.nixuslab.notchbridge.core.http.HttpResponse
import com.nixuslab.notchbridge.core.http.HttpResponseParser
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.FolderEntryDto
import com.nixuslab.notchbridge.core.protocol.FolderManifestDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.Outbox
import com.nixuslab.notchbridge.core.server.PullInboxDto
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.server.ServerConfig
import com.nixuslab.notchbridge.core.server.SessionEndReason
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.tls.PinningTrustManager
import com.nixuslab.notchbridge.core.tls.SoftwareIdentity
import com.nixuslab.notchbridge.core.tls.TlsContexts
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.file.Files
import java.text.Normalizer
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.SSLSocket
import kotlin.random.Random
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/**
 * v0.1.3 B4 폴더 전송 — JVM loopback mTLS 위에서 Android core(수신 서버·Sender·OutboxSender)를 확인한다.
 * 시험 delegate는 MediaStore 대신 outDir/<relativeDir>/<이름>에 넣는다(앱은 Download/NotchBridge/<relativeDir>/).
 */
class FolderTransferTest {
    companion object {
        lateinit var serverId: SoftwareIdentity
        lateinit var clientId: SoftwareIdentity

        @BeforeClass
        @JvmStatic
        fun identities() {
            serverId = IdentityGenerator.generate("NotchBridge Folder Receiver")
            clientId = IdentityGenerator.generate("NotchBridge Folder Sender")
        }

        private fun nfd(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD)
    }

    /** 시험 훅: 자동 승인, 폴더 파일은 relativeDir 아래에, 루트 이름 중복은 "(n)", 되돌리기는 파일 삭제. */
    inner class FolderDelegate : ReceiveDelegate {
        @Volatile var trust = TrustLevel.TRUSTED
        val requests = CopyOnWriteArrayList<IncomingRequest>()
        val committed = CopyOnWriteArrayList<CommitRequest>()
        val discarded = CopyOnWriteArrayList<String>()
        val ended = CopyOnWriteArrayList<SessionEndReason>()
        val failCommit: MutableSet<String> = Collections.synchronizedSet(HashSet())

        override fun trustLevel(fingerprint: String) = trust
        override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) {
            requests += request
            handle.accept()
        }
        override fun availableBytes(): Long = Long.MAX_VALUE / 4
        override fun commit(request: CommitRequest): String {
            if (failCommit.remove(request.safeName)) throw java.io.IOException("simulated MediaStore error")
            committed += request
            val dir = request.relativeDir?.let { File(outDir, it) } ?: outDir
            dir.mkdirs()
            val out = File(dir, request.safeName)
            request.partial.copyTo(out, overwrite = false)
            return out.absolutePath
        }
        override fun uniqueFolderRoot(root: String, taken: Set<String>): String {
            val existing = outDir.list()?.map { FolderPaths.fold(it) }?.toSet() ?: emptySet()
            var c = root
            var n = 1
            while (FolderPaths.fold(c) in existing || FolderPaths.fold(c) in taken) c = "$root (${n++})"
            return c
        }
        override fun discard(location: String) {
            discarded += location
            File(location).delete()
        }
        override fun onSessionEnded(snapshot: ReceiveSnapshot, reason: SessionEndReason) { ended += reason }
    }

    private lateinit var tmp: File
    private lateinit var outDir: File
    private lateinit var partialDir: File
    private lateinit var delegate: FolderDelegate
    private lateinit var server: LocalSendServer
    private lateinit var client: LocalSendClient
    private lateinit var endpoint: Endpoint
    private val clientSelf by lazy { SelfDevice("Folder Sender", "JVM", "mobile", clientId.fingerprint) }

    private fun startServer(config: ServerConfig = ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), approvalTimeoutMs = 3_000)) {
        server = LocalSendServer(serverId, { SelfDevice("Folder Receiver", "JVM", "mobile", serverId.fingerprint) }, delegate, partialDir, config)
        endpoint = Endpoint("127.0.0.1", server.start().port)
    }

    @Before
    fun setUp() {
        tmp = Files.createTempDirectory("nb-folder").toFile()
        outDir = File(tmp, "out").apply { mkdirs() }
        partialDir = File(tmp, "partial")
        delegate = FolderDelegate()
        client = LocalSendClient(clientId)
        startServer()
    }

    @After
    fun tearDown() {
        server.stop()
        tmp.deleteRecursively()
    }

    private class Src(val file: File, override val displayName: String = file.name) : SendSource {
        override val sizeHint: Long = file.length()
        override val mimeType = "application/octet-stream"
        override val modified: String? = "2026-11-16T10:00:00Z"
        override fun open(): InputStream = file.inputStream()
    }

    private data class Item(val relativePath: String?, val bytes: ByteArray)

    /** 상대 경로(NFD로 보낼 수 있음) → OutgoingFile + FolderPlan. relativePath가 null이면 낱개 파일. */
    private fun build(items: List<Item>): Pair<List<OutgoingFile>, FolderPlan> {
        val files = ArrayList<OutgoingFile>()
        val paths = HashMap<String, String>()
        items.forEachIndexed { i, it ->
            val name = it.relativePath?.substringAfterLast('/') ?: "loose$i.bin"
            val f = File(tmp, "src$i").apply { writeBytes(it.bytes) }
            val id = "f$i"
            files += OutgoingFile(id, Src(f, name))
            it.relativePath?.let { p -> paths[id] = p }
        }
        return files to FolderPlan("SENDER-BATCH", paths)
    }

    private fun sendAll(files: List<OutgoingFile>, plan: FolderPlan?, includeDirs: Boolean = false, c: LocalSendClient = client) {
        val s = Sender(c) { clientSelf.register(53317) }
        val l = object : SendListener {}
        val call = CallHandle()
        s.hashAll(files, l, call)
        files.forEach { it.moveTo(TransferState.QUEUED) }
        s.send(SendTarget(endpoint, serverId.fingerprint, "Folder Receiver"), files, call, l, plan, includeDirs)
    }

    private fun bytes(n: Int, seed: Int) = Random(seed).nextBytes(n)

    private fun outFiles(): List<String> =
        outDir.walkTopDown().filter { it.isFile }.map { it.relativeTo(outDir).invariantSeparatorsPath }.sorted().toList()

    private fun waitFor(timeoutMs: Long = 5_000, cond: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) {
            if (cond()) return true
            Thread.sleep(30)
        }
        return cond()
    }

    // ---------- 기능 협상 ----------

    @Test
    fun capabilitiesEndpointAnswersAndroidValuesWithoutTrust() {
        delegate.trust = TrustLevel.UNKNOWN
        val caps = client.capabilities(endpoint, serverId.fingerprint)
        assertNotNull(caps)
        assertEquals(NbExtensions.ANDROID_CAPABILITIES, caps)
        assertFalse("MediaStore cannot create empty folders", caps!!.emptyDirectories)
        assertFalse(caps.atomicCommit)
        assertTrue(caps.hashVerification)
        // 응답 JSON 키는 계약과 같다.
        val raw = rawRequest("GET", NbExtensions.PATH_CAPABILITIES)
        assertEquals(200, raw.status)
        assertEquals(
            setOf("protocol", "version", "folderManifest", "emptyDirectories", "hashVerification", "resume", "atomicCommit", "textMessage", "maxTextBytes", "messageAck"),
            NbJson.parseToJsonElement(raw.bodyText).let { (it as kotlinx.serialization.json.JsonObject).keys },
        )
        // 다른 인증서 지문을 고정하면 미지원으로 본다(null).
        assertNull(client.capabilities(endpoint, "00".repeat(32)))
    }

    @Test
    fun peerWithoutCapabilitiesGetsFlattenedFilesAndNoNbFolder() {
        server.stop()
        startServer(ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), approvalTimeoutMs = 3_000, capabilities = null))
        assertEquals(404, rawRequest("GET", NbExtensions.PATH_CAPABILITIES).status)
        val caps = client.capabilities(endpoint, serverId.fingerprint)
        assertNull("404 = folder structure unsupported", caps)
        val (files, plan) = build(listOf(Item("Root/a/x.txt", bytes(10, 1)), Item("Root/b/y.txt", bytes(20, 2))))
        // 보내는 쪽 규칙: 미지원이면 구조 없이(nbFolder 없이) 펼쳐 보낸다.
        sendAll(files, if (caps != null) plan else null)
        assertTrue(files.all { it.status.state == TransferState.COMPLETED })
        assertEquals(listOf("x.txt", "y.txt"), outFiles())
        assertTrue(delegate.requests.single().folders.isEmpty())
        assertTrue(delegate.committed.all { it.relativeDir == null })
    }

    // ---------- 받기(밀어 넣기) ----------

    @Test
    fun folderPushPlacesNestedKoreanTreeOnlyAfterAllFilesVerified() {
        val root = nfd("프로젝트")
        val items = listOf(
            Item("$root/README.md", bytes(12, 1)),
            Item("$root/${nfd("자료")}/${nfd("한글 파일.txt")}", bytes(70_000, 2)),
            Item("$root/src/utils/parser.ts", bytes(1_000, 3)),
            Item("$root/src/.hidden", bytes(0, 4)),
            Item(null, bytes(33, 5)),
        )
        val (files, plan) = build(items)
        sendAll(files, plan)
        files.forEach { assertEquals("${it.id}: ${it.status}", TransferState.COMPLETED, it.status.state) }
        assertEquals(
            listOf("loose4.bin", "프로젝트/README.md", "프로젝트/src/.hidden", "프로젝트/src/utils/parser.ts", "프로젝트/자료/한글 파일.txt"),
            outFiles(),
        )
        assertArrayEquals(items[1].bytes, File(outDir, "프로젝트/자료/한글 파일.txt").readBytes())
        // 승인 창은 폴더를 묶어 보인다.
        val req = delegate.requests.single()
        assertEquals(1, req.folders.size)
        assertEquals("프로젝트", req.folders[0].root)
        assertEquals(4, req.folders[0].fileCount)
        assertEquals(1, req.looseFiles.size)
        assertEquals("SENDER-BATCH", req.folderBatchId)
        // 폴더 파일 반영은 마지막 폴더 파일 확인 뒤 한꺼번에(주는 경로는 최종 루트 기준).
        val folderCommits = delegate.committed.filter { it.relativeDir != null }
        assertEquals(4, folderCommits.size)
        assertEquals(setOf("프로젝트", "프로젝트/자료", "프로젝트/src/utils", "프로젝트/src"), folderCommits.map { it.relativeDir }.toSet())
        assertTrue(folderCommits.all { it.folderRoot == "프로젝트" && it.sha256Verified })
        assertFalse("sender batchId never becomes a path", outFiles().any { it.contains("SENDER-BATCH") })
        assertTrue(partialDir.listFiles().isNullOrEmpty())
        assertTrue(waitFor { delegate.ended.contains(SessionEndReason.COMPLETED) })
    }

    @Test
    fun existingRootGetsNumberedSuffixCaseInsensitively() {
        File(outDir, "project").mkdirs()
        val (files, plan) = build(listOf(Item("Project/a.txt", bytes(5, 1))))
        sendAll(files, plan)
        assertEquals(TransferState.COMPLETED, files[0].status.state)
        assertEquals(listOf("Project (1)/a.txt"), outFiles())
        val (again, plan2) = build(listOf(Item("Project/a.txt", bytes(5, 2))))
        sendAll(again, plan2)
        assertEquals(listOf("Project (1)/a.txt", "Project (2)/a.txt"), outFiles())
    }

    @Test
    fun invalidManifestIsRejectedWith400BeforeApprovalAndNothingIsCommitted() {
        val f = FileDto(id = "f0", fileName = "x.txt", size = 3, sha256 = Hashing.sha256Hex(byteArrayOf(1, 2, 3)))
        val bad = FolderManifestDto(1, "B", listOf("Root"), listOf(FolderEntryDto("f0", "file", "Root/../x.txt", 3, null, f.sha256)), 3)
        try {
            client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("f0" to f), bad), CallHandle())
            throw AssertionError("expected 400")
        } catch (e: TransferException) {
            assertEquals(400, e.httpStatus)
            assertEquals(ErrorCode.PROTOCOL_INCOMPATIBLE, e.code)
        }
        val raw = rawRequest(
            "POST", "/api/localsend/v2/prepare-upload",
            NbJson.encodeToString(PrepareUploadRequestDto.serializer(), PrepareUploadRequestDto(clientSelf.register(53317), mapOf("f0" to f), bad.copy(totalBytes = 4))),
        )
        assertEquals(400, raw.status)
        assertTrue(raw.bodyText, raw.bodyText.contains("invalid folder manifest: "))
        assertTrue("no approval prompt", delegate.requests.isEmpty())
        assertTrue(delegate.committed.isEmpty())
        assertNull(server.activeSnapshot())
    }

    @Test
    fun commitFailureMidFolderRemovesWhatWasCommittedAndFailsEverything() {
        val (files, plan) = build(
            listOf(
                Item("Root/a.txt", bytes(10, 1)),
                Item("Root/sub/b.txt", bytes(10, 2)),
                Item("Root/sub/c.txt", bytes(10, 3)),
                Item(null, bytes(10, 4)),
            ),
        )
        delegate.failCommit += "c.txt"
        sendAll(files, plan)
        // 낱개 파일은 지금처럼 반영, 폴더는 하나도 남지 않는다.
        assertEquals(listOf("loose3.bin"), outFiles())
        assertEquals(2, delegate.discarded.size)
        assertTrue(files.take(3).all { it.status.state == TransferState.FAILED })
        assertEquals(TransferState.COMPLETED, files[3].status.state)
        assertTrue(partialDir.listFiles().isNullOrEmpty())
        assertTrue(waitFor { server.activeSnapshot() == null })
    }

    @Test
    fun checksumFailureOfOneFolderFileStopsTheFolderAndCommitsNothing() {
        val good = FileDto(id = "f0", fileName = "a.txt", size = 3, sha256 = Hashing.sha256Hex(byteArrayOf(1, 2, 3)))
        val wrong = FileDto(id = "f1", fileName = "b.txt", size = 3, sha256 = "0".repeat(64))
        val m = FolderManifestDto(
            1, "B", listOf("Root"),
            listOf(FolderEntryDto("f0", "file", "Root/a.txt", 3, null, good.sha256), FolderEntryDto("f1", "file", "Root/b.txt", 3, null, wrong.sha256)), 6,
        )
        val accepted = (client.prepareUpload(endpoint, serverId.fingerprint, PrepareUploadRequestDto(clientSelf.register(53317), mapOf("f0" to good, "f1" to wrong), m), CallHandle()) as PrepareResult.Accepted).response
        client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "f0", accepted.files["f0"]!!, 3, { byteArrayOf(1, 2, 3).inputStream() }, CallHandle())
        assertTrue("verified folder file waits as .partial", partialDir.listFiles()!!.size == 1)
        assertTrue(outFiles().isEmpty())
        try {
            client.upload(endpoint, serverId.fingerprint, accepted.sessionId, "f1", accepted.files["f1"]!!, 3, { byteArrayOf(1, 2, 3).inputStream() }, CallHandle())
            throw AssertionError("expected 422")
        } catch (e: TransferException) {
            assertEquals(422, e.httpStatus)
        }
        assertTrue(outFiles().isEmpty())
        assertTrue(delegate.committed.isEmpty())
        assertTrue(partialDir.listFiles().isNullOrEmpty())
        assertTrue(waitFor { server.activeSnapshot() == null })
    }

    // ---------- 가져가기(Android가 제안하는 쪽) ----------

    private fun rawRequest(method: String, target: String, body: String? = null): HttpResponse {
        val ctx = TlsContexts.clientContext(clientId, PinningTrustManager(serverId.fingerprint))
        (ctx.socketFactory.createSocket() as SSLSocket).use { s ->
            s.connect(InetSocketAddress(endpoint.host, endpoint.port), 3_000)
            s.soTimeout = 5_000
            s.startHandshake()
            val out = BufferedOutputStream(s.outputStream)
            val bytes = body?.toByteArray(Charsets.UTF_8)
            val headers = if (bytes != null) listOf("Content-Type" to "application/json", "Content-Length" to bytes.size.toString()) else emptyList()
            HttpRequestWriter.writeHead(out, method, target, endpoint.host, endpoint.port, headers)
            if (bytes != null) out.write(bytes)
            out.flush()
            return HttpResponseParser.read(BufferedInputStream(s.inputStream))
        }
    }

    private fun inbox(caps: String?): PullInboxDto {
        val r = rawRequest("GET", "/api/notchbridge/v1/inbox" + (caps?.let { "?caps=$it" } ?: ""))
        assertEquals(200, r.status)
        return NbJson.decodeFromString(PullInboxDto.serializer(), r.bodyText)
    }

    private fun hashed(files: List<OutgoingFile>) {
        Sender(client) { clientSelf.register(53317) }.hashAll(files, object : SendListener {}, CallHandle())
        files.forEach { it.moveTo(TransferState.QUEUED) }
    }

    @Test
    fun pullOfferIncludesFolderOnlyAfterCapsFolder1() {
        val outbox = Outbox()
        server.outbox = outbox
        val (files, plan) = build(listOf(Item("Root/a.txt", bytes(4, 1)), Item("Root/d/b.txt", bytes(5, 2))))
        hashed(files)
        val structure = CopyOnWriteArrayList<Boolean>()
        val pc = clientId.fingerprint.uppercase()
        val sender = Thread {
            OutboxSender(outbox, sleep = { Thread.sleep(10) }).send(pc, OutboxSender.Self("Galaxy", serverId.fingerprint), files, CallHandle(), object : SendListener {}, folder = plan, onStructure = { structure += it })
        }.apply { start() }
        assertTrue(waitFor { !outbox.isEmpty })
        // caps 없이 확인 → 펼친 제안(folder 키 없음)
        val flat = inbox(null).offers.single()
        assertNull(flat.folder)
        assertFalse(rawRequest("GET", "/api/notchbridge/v1/inbox").bodyText.contains("\"folder\""))
        // caps=folder1로 확인 → 같은 제안에 folder
        val offer = inbox("folder1").offers.single()
        val folder = offer.folder!!
        assertEquals(listOf("Root"), folder.roots)
        assertEquals(setOf("Root/a.txt", "Root/d/b.txt"), folder.entries.map { it.relativePath }.toSet())
        assertEquals(9L, folder.totalBytes)
        assertEquals(offer.files.map { it.id }.toSet(), folder.entries.map { it.id }.toSet())
        // 승인 → 내려받기 → 확정. 폴더는 모든 파일이 확정된 뒤에만 완료.
        assertEquals(204, rawRequest("POST", "/api/notchbridge/v1/inbox/decision", "{\"id\":\"${offer.id}\",\"accept\":true}").status)
        val first = offer.files[0]
        assertEquals(200, rawRequest("GET", "/api/notchbridge/v1/inbox/file?id=${offer.id}&file=${first.id}").status)
        assertEquals(204, rawRequest("POST", "/api/notchbridge/v1/inbox/done", "{\"id\":\"${offer.id}\",\"file\":\"${first.id}\",\"ok\":true}").status)
        Thread.sleep(150)
        assertEquals("held until the whole folder is confirmed", TransferState.VERIFYING, files.first { it.id == first.id }.status.state)
        val second = offer.files[1]
        assertEquals(204, rawRequest("POST", "/api/notchbridge/v1/inbox/done", "{\"id\":\"${offer.id}\",\"file\":\"${second.id}\",\"ok\":true}").status)
        sender.join(5_000)
        assertTrue(files.all { it.status.state == TransferState.COMPLETED })
        assertEquals(listOf(true), structure)
    }

    @Test
    fun pullWithoutFolderCapsIsReportedAsFlattened() {
        val outbox = Outbox()
        server.outbox = outbox
        val (files, plan) = build(listOf(Item("Root/a.txt", bytes(4, 1))))
        hashed(files)
        val structure = CopyOnWriteArrayList<Boolean>()
        val pc = clientId.fingerprint.uppercase()
        val sender = Thread {
            OutboxSender(outbox, sleep = { Thread.sleep(10) }).send(pc, OutboxSender.Self("Galaxy", serverId.fingerprint), files, CallHandle(), object : SendListener {}, folder = plan, onStructure = { structure += it })
        }.apply { start() }
        assertTrue(waitFor { !outbox.isEmpty })
        inbox("folder1")
        val offer = inbox("other").offers.single() // 마지막 확인에 folder1이 없다
        assertNull(offer.folder)
        assertEquals(204, rawRequest("POST", "/api/notchbridge/v1/inbox/decision", "{\"id\":\"${offer.id}\",\"accept\":true}").status)
        assertEquals(204, rawRequest("POST", "/api/notchbridge/v1/inbox/done", "{\"id\":\"${offer.id}\",\"file\":\"${offer.files[0].id}\",\"ok\":true}").status)
        sender.join(5_000)
        assertEquals(TransferState.COMPLETED, files[0].status.state)
        assertEquals(listOf(false), structure)
    }
}
