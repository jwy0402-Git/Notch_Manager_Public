package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.client.CallHandle
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.client.OutboxSender
import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.SendListener
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.client.SendTarget
import com.nixuslab.notchbridge.core.client.Sender
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.Outbox
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ServerConfig
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.BufferedReader
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.InetAddress
import java.nio.file.Files
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Android(Kotlin core) ↔ Windows Agent 엔진(Rust `nb-localsend`) 상호운용 — 같은 Mac의 127.0.0.1에서 실제 mTLS로(v0.1.3 B3).
 * Galaxy·Windows 실기, Windows 방화벽, 실제 Wi-Fi·핫스팟은 증명하지 않는다.
 *
 *   cargo build -p nb-localsend --example interop_peer
 *   NB_RUST_PEER=<repo>/target/debug/examples/interop_peer ./gradlew testDebugUnitTest --tests '*RustInteropTest*'
 *   (2GB 넘는 파일: NB_INTEROP_LARGE_MB=2200 추가)
 * NB_RUST_PEER가 없으면 건너뛴다.
 */
class RustInteropTest {
    private class Peer(bin: String, work: File) {
        val proc: Process = ProcessBuilder(bin, work.absolutePath).redirectErrorStream(false).start()
        private val lines = LinkedBlockingQueue<String>()
        val log = CopyOnWriteArrayList<String>()

        init {
            Thread {
                proc.inputStream.bufferedReader().use { r: BufferedReader -> r.lineSequence().forEach { log += it; lines.put(it) } }
            }.apply { isDaemon = true }.start()
        }

        fun send(line: String) {
            proc.outputStream.write((line + "\n").toByteArray())
            proc.outputStream.flush()
        }

        fun await(prefix: String, seconds: Long = 120): String {
            val deadline = System.currentTimeMillis() + seconds * 1000
            while (System.currentTimeMillis() < deadline) {
                val l = lines.poll(200, TimeUnit.MILLISECONDS) ?: continue
                if (l.startsWith(prefix)) return l
            }
            throw AssertionError("timed out waiting for $prefix; log=$log")
        }

        fun close() {
            runCatching { send("QUIT") }
            if (!proc.waitFor(5, TimeUnit.SECONDS)) proc.destroyForcibly()
        }
    }

    private class FileSource(val file: File, override val displayName: String = file.name) : SendSource {
        override val sizeHint: Long = file.length()
        override val mimeType = "application/octet-stream"
        override val modified: String? = null
        override fun open(): InputStream = file.inputStream()
    }

    private val trusted: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val requests = CopyOnWriteArrayList<IncomingRequest>()
    @Volatile private var trustOnAccept = false
    private lateinit var outDir: File

    private val delegate = object : ReceiveDelegate {
        override fun trustLevel(fingerprint: String) = if (fingerprint.uppercase() in trusted) TrustLevel.TRUSTED else TrustLevel.UNKNOWN
        override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) {
            requests += request
            handle.accept(trustOnAccept)
        }
        override fun availableBytes(): Long = Long.MAX_VALUE / 4
        override fun commit(request: CommitRequest): String {
            // 폴더 파일은 relativeDir 아래(앱은 MediaStore Download/NotchBridge/<relativeDir>/).
            val dir = request.relativeDir?.let { File(outDir, it).apply { mkdirs() } } ?: outDir
            val f = File(dir, request.safeName)
            request.partial.copyTo(f, overwrite = true)
            return f.absolutePath
        }
        override fun uniqueFolderRoot(root: String, taken: Set<String>): String {
            val existing = outDir.list()?.map { FolderPaths.fold(it) }?.toSet() ?: emptySet()
            var c = root
            var n = 1
            while (FolderPaths.fold(c) in existing || FolderPaths.fold(c) in taken) c = "$root (${n++})"
            return c
        }
    }

    private fun sha(f: File) = Hashing.sha256Hex(f).sha256

    /**
     * Control Deck(v0.1.4 B1) — 태블릿(Kotlin 서버·대기열) ↔ Windows 엔진(Rust): PC가 태블릿에 먼저 접속해 요청을 받아 가고 답을 돌려준다.
     * 태블릿은 PC에 접속하지 않는다(들어오는 연결이 막힌 회사 PC). 허용 전에는 403, PC에서 허용을 켠 뒤에만 목록·상태·실행이 된다.
     */
    @Test
    fun theDeckReachesAPcThatOnlyMakesOutgoingConnections() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-deck").toFile()
        outDir = File(tmp, "tab-recv").apply { mkdirs() }
        val tab = IdentityGenerator.generate("NotchBridge Interop Tab")
        val queue = com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue()
        val server = LocalSendServer(
            tab, { SelfDevice("Interop Tab", "SM-TEST", "mobile", tab.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.workspaceHost = queue
        val tabPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val winFp = peer.await("READY").split(" ")[2].uppercase()
            peer.send("TRUST ${tab.fingerprint} 127.0.0.1 $tabPort android"); peer.await("TRUSTED")
            peer.send("WSDECK"); peer.await("WSDECK")
            // 태블릿이 PC를 신뢰하기 전: PC의 물음은 403 — 붙지 못한다.
            peer.send("WSPOLL ${tab.fingerprint} 127.0.0.1 $tabPort"); peer.await("WSPOLLING")
            Thread.sleep(600)
            assertFalse(queue.attached(winFp))
            trusted += winFp
            val deadline = System.currentTimeMillis() + 10_000
            while (!queue.attached(winFp) && System.currentTimeMillis() < deadline) Thread.sleep(20)
            assertTrue("the PC attaches once the tablet trusts it", queue.attached(winFp))

            // 주소 없이(직접 접속 불가) 대기열로만 간다.
            val ws = com.nixuslab.notchbridge.core.workspace.WorkspaceClient(LocalSendClient(tab), queue)
            fun <T> ok(r: com.nixuslab.notchbridge.core.workspace.WorkspaceResult<T>) = (r as com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Ok<T>).value
            val status = ok(ws.status(null, winFp))
            assertTrue(!status.granted && status.deck && status.platform == "windows" && !status.display)
            assertEquals(com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Failed(com.nixuslab.notchbridge.core.workspace.WorkspaceFailure.NOT_ALLOWED), ws.deckCatalog(null, winFp))
            assertTrue(ok(ws.requestAccess(null, winFp)).pending)
            peer.send("WSGRANT ${tab.fingerprint}"); peer.await("GRANTED")
            assertTrue(ok(ws.status(null, winFp)).granted)

            val catalog = ok(ws.deckCatalog(null, winFp))
            assertEquals(listOf("메모장"), catalog.apps.map { it.name })
            assertTrue(catalog.keys && catalog.platform == "windows" && catalog.hostAlias == "Interop Windows PC")
            val stats = ok(ws.deckStats(null, winFp))
            assertEquals(0.25, stats.cpu!!, 0.0)
            assertEquals("메모장", stats.frontApp)
            assertNull(stats.battery)
            assertArrayEquals(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47), ws.deckIcon(null, winFp, catalog.apps[0].id))

            fun run(kind: String, target: String) = ws.runDeck(null, winFp, com.nixuslab.notchbridge.core.deck.DeckAction(kind, target))
            assertTrue(ok(run("keys", "win+d")).ok)
            assertTrue(peer.await("DECKRAN").contains("Keys"))
            assertTrue(ok(run("app", catalog.apps[0].id)).ok)
            assertTrue(peer.await("DECKRAN").contains("App"))
            // 목록에 없는 앱·모르는 종류는 PC가 실행하지 않는다.
            assertEquals(com.nixuslab.notchbridge.core.workspace.WorkspaceFailure.UNSUPPORTED, (run("app", "ffffffffffffffff") as com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Failed).reason)
            assertEquals(com.nixuslab.notchbridge.core.workspace.WorkspaceFailure.INVALID, (run("shell", "calc.exe") as com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Failed).reason)
            // 연달아 보내도 차례로 답이 온다(요청마다 PC가 다시 접속한다).
            val started = System.currentTimeMillis()
            repeat(5) { assertTrue(ok(run("media", "volumeUp")).ok); peer.await("DECKRAN") }
            println("[deck interop] 5 commands in ${System.currentTimeMillis() - started} ms")
        } finally {
            peer.close()
            server.stop()
            tmp.deleteRecursively()
        }
    }

    /**
     * 화면 공유(v0.1.4 B1) — 태블릿(Kotlin 서버) ↔ Windows 엔진(Rust): 요청은 PC가 받아 가고, 화면 흐름은 PC가 태블릿의 서버에 여는 연결로 온다.
     * 토큰이 맞는 연결만 받는다. 영상 바이트는 그대로 오고, 입력·키프레임 요청은 PC에 닿는다. 끝내면 PC도 멈춘다.
     */
    @Test
    fun thePcSendsItsScreenOverAConnectionItOpens() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-display").toFile()
        outDir = File(tmp, "tab-recv").apply { mkdirs() }
        val tab = IdentityGenerator.generate("NotchBridge Interop Tab")
        val queue = com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue()
        val inbound = com.nixuslab.notchbridge.core.display.DisplayInbound()
        val server = LocalSendServer(
            tab, { SelfDevice("Interop Tab", "SM-TEST", "mobile", tab.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.workspaceHost = queue
        server.displayInbound = inbound
        val tabPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val winFp = peer.await("READY").split(" ")[2].uppercase()
            peer.send("TRUST ${tab.fingerprint} 127.0.0.1 $tabPort android"); peer.await("TRUSTED")
            trusted += winFp
            val ws = com.nixuslab.notchbridge.core.workspace.WorkspaceClient(LocalSendClient(tab), queue)
            fun <T> ok(r: com.nixuslab.notchbridge.core.workspace.WorkspaceResult<T>) = (r as com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Ok<T>).value
            peer.send("WSPOLL ${tab.fingerprint} 127.0.0.1 $tabPort"); peer.await("WSPOLLING")
            val deadline = System.currentTimeMillis() + 10_000
            while (!queue.attached(winFp) && System.currentTimeMillis() < deadline) Thread.sleep(20)
            // 화면을 보낼 줄 모르는 PC: 상태에 display=false.
            assertFalse(ok(ws.status(null, winFp)).display)
            peer.send("WSDISPLAY"); peer.await("WSDISPLAY")
            assertTrue(ok(ws.status(null, winFp)).display)
            val request = com.nixuslab.notchbridge.core.display.DisplayRequest(2800, 1752, 120.0, 266, listOf("hevc", "h264"))
            // 허용 전에는 화면을 주지 않는다.
            assertEquals(com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Failed(com.nixuslab.notchbridge.core.workspace.WorkspaceFailure.NOT_ALLOWED), ws.startDisplay(null, winFp, request))
            peer.send("WSGRANT ${tab.fingerprint}"); peer.await("GRANTED")

            val offer = ok(ws.startDisplay(null, winFp, request))
            assertEquals(listOf(1920, 1080, 30), listOf(offer.width, offer.height, offer.fps))
            assertEquals("h264", offer.codec)
            assertEquals(false, offer.extended)
            // 토큰이 다른 자리에는 붙지 못한다(PC는 409를 받고 다시 해 본다) — 맞는 자리를 걸면 붙는다.
            assertNull(inbound.expect(winFp, "wrong-token", 400))
            val link = inbound.expect(winFp, offer.token!!, 10_000)!!
            val messages = java.util.concurrent.LinkedBlockingQueue<com.nixuslab.notchbridge.core.display.DisplayMessage>()
            val closed = java.util.concurrent.CountDownLatch(1)
            val parser = com.nixuslab.notchbridge.core.display.DisplayParser()
            link.onData = { data -> parser.append(data) { messages += it } }
            link.onClosed = { closed.countDown() }
            link.arm()
            fun next() = messages.poll(10, java.util.concurrent.TimeUnit.SECONDS)!!
            val types = com.nixuslab.notchbridge.core.display.DisplayMessages
            val config = next()
            assertEquals(types.CONFIG, config.type)
            val told = com.nixuslab.notchbridge.core.protocol.NbJson.decodeFromString(com.nixuslab.notchbridge.core.display.DisplayOffer.serializer(), String(config.payload))
            assertEquals(offer.copy(token = null), told)
            val video = next()
            assertEquals(types.VIDEO, video.type)
            val header = com.nixuslab.notchbridge.core.display.DisplayVideoHeader.decode(video.payload)!!
            assertTrue(header.keyframe && header.hasParameterSets && header.presentationMicros == 1000L)
            assertArrayEquals(byteArrayOf(0, 0, 0, 1, 0x67, 1, 0, 0, 0, 1, 0x65, 1), video.payload.copyOfRange(types.VIDEO_HEADER, video.payload.size))
            // 입력과 키프레임 요청이 PC에 닿는다.
            link.send(com.nixuslab.notchbridge.core.display.DisplayInput(action = 0, buttons = 1, x = 32768, y = 100).message())
            assertEquals("DISPLAYINPUT 0 32768 100 0", peer.await("DISPLAYINPUT"))
            link.send(com.nixuslab.notchbridge.core.display.DisplayInput(action = 5, tool = 2, x = 0, y = 0, deltaY = -40).message())
            assertEquals("DISPLAYINPUT 5 0 0 -40", peer.await("DISPLAYINPUT"))
            link.send(types.encode(types.KEYFRAME))
            assertEquals(2000L, com.nixuslab.notchbridge.core.display.DisplayVideoHeader.decode(next().payload)!!.presentationMicros)
            // 태블릿이 끝내면 PC도 멈추고(이유를 알린 뒤) 연결이 닫힌다.
            ws.stopDisplay(null, winFp)
            peer.await("DISPLAYEND")
            assertEquals(types.BYE, next().type)
            assertTrue(closed.await(10, java.util.concurrent.TimeUnit.SECONDS))
            assertFalse(ok(ws.status(null, winFp)).displayActive)
        } finally {
            peer.close()
            server.stop()
            tmp.deleteRecursively()
        }
    }

    /**
     * 텍스트 메시지(v0.1.3 B11) — Galaxy(Kotlin) ↔ Windows 엔진(Rust): 공통 벡터 전부를 양방향으로, 그리고 Windows가 Galaxy의 대기 목록에서 가져가기.
     * 양쪽 모두 "저장된 본문"에서 다시 계산한 SHA-256·바이트 수를 견준다.
     */
    @Test
    fun textMessagesKeepEveryByteBothWaysAndThroughTheOutbox() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-message").toFile()
        outDir = File(tmp, "galaxy-recv").apply { mkdirs() }
        val galaxy = IdentityGenerator.generate("NotchBridge Interop Galaxy")
        val received = CopyOnWriteArrayList<com.nixuslab.notchbridge.core.message.MessageRecord>()
        val center = com.nixuslab.notchbridge.core.message.MessageCenter(
            com.nixuslab.notchbridge.core.message.MessageStore(File(tmp, "messages.json")),
            localAlias = { "Interop Galaxy" }, aliasOf = { "Interop Windows PC" }, onReceived = { received += it },
        )
        val server = LocalSendServer(
            galaxy, { SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.outbox = Outbox()
        server.messages = center
        val galaxyPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val ready = peer.await("READY").split(" ")
            val (winPort, winFp) = ready[1].toInt() to ready[2].uppercase()
            peer.send("TRUST ${galaxy.fingerprint} 127.0.0.1 $galaxyPort android")
            peer.await("TRUSTED")
            val client = LocalSendClient(galaxy)
            val win = Endpoint("127.0.0.1", winPort)
            val vectors = MessageTest.vectors
            val hex = { b: String -> b.toByteArray(Charsets.UTF_8).joinToString("") { "%02x".format(it) } }

            val p = com.nixuslab.notchbridge.core.message.MessageProtocol
            fun dto(body: String) = com.nixuslab.notchbridge.core.message.MessageDto(id = p.newId(), body = body, bytes = p.byteCount(body).toLong(), sha256 = p.sha256(body), createdAt = 1, senderAlias = "Interop Galaxy")
            fun post(d: com.nixuslab.notchbridge.core.message.MessageDto) =
                client.extension(win, winFp, "POST", p.PATH, com.nixuslab.notchbridge.core.protocol.NbJson.encodeToString(com.nixuslab.notchbridge.core.message.MessageDto.serializer(), d))
            // Windows는 위에서 Galaxy를 신뢰했다. Galaxy가 Windows를 신뢰하기 전에는 Windows → Galaxy가 거부된다(저장하지 않음).
            peer.send("SENDTEXT ${galaxy.fingerprint} ${hex("신뢰 전")}")
            assertEquals("UNTRUSTED_DEVICE", peer.await("MSGRESULT").split(" ")[3])
            assertTrue(center.store.all().isEmpty())
            trusted += winFp

            // Galaxy → Windows: 벡터마다 Rust가 저장한 본문의 해시·바이트 수가 같다.
            for (v in vectors) {
                val d = dto(v.body)
                val r = post(d)
                assertEquals(v.name, 200, r.status)
                val line = peer.await("MESSAGE ${d.id}").split(" ")
                assertEquals(v.name, v.sha256, line[2])
                assertEquals(v.name, v.bytes.toString(), line[3])
            }
            // Windows → Galaxy: Kotlin이 저장한 본문이 바이트 단위로 같다.
            for (v in vectors) {
                peer.send("SENDTEXT ${galaxy.fingerprint} ${hex(v.body)}")
                val result = peer.await("MSGRESULT").split(" ")
                assertEquals(v.name + " " + result, "RECEIVED_AND_PERSISTED", result[2])
                val stored = center.store.get(result[1])!!
                assertArrayEquals(v.name, v.body.toByteArray(Charsets.UTF_8), stored.body.toByteArray(Charsets.UTF_8))
                assertEquals(v.name, v.sha256, stored.sha256)
            }
            assertEquals(vectors.size, received.size)
            // 가져가기: Galaxy의 대기 목록에 둔 글을 Windows가 가져가 저장하고 확인한다.
            val body = "PC가 가져가는 글\r\n\t탭과 CRLF  \n"
            val queued = com.nixuslab.notchbridge.core.message.MessageRecord(
                id = p.newId(), direction = com.nixuslab.notchbridge.core.message.MessageDirection.OUTGOING, peerFingerprint = winFp, peerAlias = "Interop Windows PC",
                body = body, bytes = p.byteCount(body).toLong(), sha256 = p.sha256(body), createdAt = System.currentTimeMillis(), state = com.nixuslab.notchbridge.core.message.MessageState.QUEUED,
            )
            center.store.upsert(queued)
            peer.send("PULLMSG ${galaxy.fingerprint} 127.0.0.1 $galaxyPort")
            assertEquals("PULLED 1", peer.await("PULLED"))
            // 받은 줄은 "PULLED"보다 먼저 찍힌다 — 기록에서 찾는다.
            val got = peer.log.first { it.startsWith("MESSAGE ${queued.id}") }.split(" ")
            assertEquals(p.sha256(body), got[2])
            assertEquals("local-pull", got[4])
            val done = center.store.get(queued.id)!!
            assertEquals(com.nixuslab.notchbridge.core.message.MessageState.RECEIVED_AND_PERSISTED, done.state)
            assertEquals("local-pull", done.route)
            peer.send("PULLMSG ${galaxy.fingerprint} 127.0.0.1 $galaxyPort")
            assertEquals("PULLED 0", peer.await("PULLED"))
        } finally {
            peer.close()
            server.stop()
            tmp.deleteRecursively()
        }
    }

    @Test
    fun galaxyAndWindowsBothWaysIncludingPullAndPairingRequired() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-interop").toFile()
        outDir = File(tmp, "galaxy-recv").apply { mkdirs() }
        val galaxy = IdentityGenerator.generate("NotchBridge Interop Galaxy")
        val outbox = Outbox()
        val server = LocalSendServer(
            galaxy, { SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.outbox = outbox
        val galaxyPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val ready = peer.await("READY").split(" ")
            val (winPort, winFp) = ready[1].toInt() to ready[2].uppercase()
            // Windows가 Galaxy를 신뢰(IP로 추가 → 지문 확인 → 신뢰와 같음, 플랫폼 android)
            peer.send("TRUST ${galaxy.fingerprint} 127.0.0.1 $galaxyPort android")
            peer.await("TRUSTED")

            // 1) 페어링 필요: Galaxy가 아직 Windows를 신뢰하지 않았고 "이번만 수락"하면 거절된다(파일 없음).
            val one = File(tmp, "win-to-galaxy.bin").apply { writeBytes(Random(1).nextBytes(250_000)) }
            trustOnAccept = false
            peer.send("SEND ${galaxy.fingerprint} ${one.absolutePath}")
            assertEquals("RESULT FAILED CONNECTION_REJECTED", peer.await("RESULT"))
            assertEquals(TrustLevel.UNKNOWN, requests.last().trust)
            assertTrue(outDir.listFiles()!!.isEmpty())

            // 2) Windows → Galaxy(신뢰 뒤): 받고 SHA-256 일치
            trusted += winFp
            peer.send("SEND ${galaxy.fingerprint} ${one.absolutePath}")
            assertEquals("RESULT COMPLETED", peer.await("RESULT"))
            assertEquals(sha(one), sha(File(outDir, one.name)))

            // 3) Galaxy → Windows 밀어 넣기: Windows가 신뢰한 Galaxy → 승인 창(자동 수락) → 받음
            val client = LocalSendClient(galaxy)
            val self = SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint)
            val push = File(tmp, "galaxy-push.jpg").apply { writeBytes(Random(2).nextBytes(400_000)) }
            val pf = OutgoingFile("p1", FileSource(push))
            val sender = Sender(client) { self.register(galaxyPort) }
            sender.hashAll(listOf(pf), object : SendListener {}, CallHandle())
            assertTrue(pf.moveTo(TransferState.QUEUED))
            sender.send(SendTarget(Endpoint("127.0.0.1", winPort), winFp, "Interop Windows PC"), listOf(pf), CallHandle(), object : SendListener {})
            assertEquals(pf.status.toString(), TransferState.COMPLETED, pf.status.state)
            assertTrue(peer.await("INCOMING").contains("trusted=true"))
            val pushed = File(peer.await("RECEIVED").removePrefix("RECEIVED "))
            assertEquals(sha(push), sha(pushed))

            // 4) Galaxy → Windows 가져가기: Windows가 Galaxy 목록을 확인 → 승인 → 내려받기 → 확정 알림 → Galaxy 쪽 COMPLETED
            peer.send("POLL")
            peer.await("POLLING")
            val deadline = System.currentTimeMillis() + 15_000
            while (!outbox.isPullClient(winFp) && System.currentTimeMillis() < deadline) Thread.sleep(100)
            assertTrue("Windows polls the Galaxy inbox (outbound from Windows only)", outbox.isPullClient(winFp))
            val pullFiles = listOf(
                File(tmp, "회의자료_pull.pdf").apply { writeBytes(Random(3).nextBytes(3 shl 20)) },
                File(tmp, "second.bin").apply { writeBytes(Random(4).nextBytes(77_777)) },
            )
            val outgoing = pullFiles.mapIndexed { i, f -> OutgoingFile("q$i", FileSource(f)) }
            sender.hashAll(outgoing, object : SendListener {}, CallHandle())
            outgoing.forEach { assertTrue(it.moveTo(TransferState.QUEUED)) }
            OutboxSender(outbox).send(winFp, OutboxSender.Self("Interop Galaxy", galaxy.fingerprint), outgoing, CallHandle(), object : SendListener {})
            outgoing.forEach { assertEquals(it.status.toString(), TransferState.COMPLETED, it.status.state) }
            val got = (1..2).map { File(peer.await("RECEIVED").removePrefix("RECEIVED ")) }
            assertEquals(pullFiles.map { sha(it) }.toSet(), got.map { sha(it) }.toSet())
            assertTrue(outbox.isEmpty)

            // 5) Galaxy가 Windows 신뢰를 해제하면 목록을 볼 수 없다 → 올린 건은 가져가지 못하고 끝난다(DEVICE_OFFLINE)
            trusted -= winFp
            val late = OutgoingFile("z", FileSource(pullFiles[1]))
            sender.hashAll(listOf(late), object : SendListener {}, CallHandle())
            assertTrue(late.moveTo(TransferState.QUEUED))
            OutboxSender(outbox).send(winFp, OutboxSender.Self("Interop Galaxy", galaxy.fingerprint), listOf(late), CallHandle(), object : SendListener {}, firstPollTimeoutMs = 4_000)
            assertEquals(ErrorCode.DEVICE_OFFLINE, late.status.errorCode)
        } finally {
            peer.close()
            server.stop()
        }
    }

    /**
     * 폴더 트리(v0.1.3 B4): Windows → Galaxy 밀어 넣기(Rust가 capabilities를 묻고 nbFolder, Galaxy는 빈 폴더 미지원),
     * Galaxy → Windows 밀어 넣기(Kotlin이 묻고 nbFolder — Windows는 루트를 한 번에 확정), Galaxy → Windows 가져가기(caps=folder1 뒤에만 folder).
     */
    @Test
    fun folderTreeBothWaysIncludingPull() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-folder").toFile()
        outDir = File(tmp, "galaxy-recv").apply { mkdirs() }
        val galaxy = IdentityGenerator.generate("NotchBridge Interop Galaxy")
        val outbox = Outbox()
        val server = LocalSendServer(
            galaxy, { SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.outbox = outbox
        val galaxyPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val ready = peer.await("READY").split(" ")
            val (winPort, winFp) = ready[1].toInt() to ready[2].uppercase()
            peer.send("TRUST ${galaxy.fingerprint} 127.0.0.1 $galaxyPort android"); peer.await("TRUSTED")
            trusted += winFp

            // 1) Windows → Galaxy: 공백 없는 이름(하네스 명령 줄), 한글·중첩·빈 폴더(Galaxy는 빈 폴더를 만들지 않는다)
            val tree = File(tmp, "Win_Pkg").apply { mkdirs() }
            File(tree, "README.md").writeBytes("readme".toByteArray())
            File(tree, "sub/깊은").mkdirs()
            File(tree, "sub/깊은/데이터.bin").writeBytes(Random(5).nextBytes(300_000))
            File(tree, "empty").mkdirs()
            File(outDir, "Win_Pkg").mkdirs() // 같은 이름이 이미 있다 → "Win_Pkg (1)"
            peer.send("SEND ${galaxy.fingerprint} ${tree.absolutePath}")
            assertEquals("RESULT COMPLETED", peer.await("RESULT"))
            val got = File(outDir, "Win_Pkg (1)")
            assertEquals(sha(File(tree, "README.md")), sha(File(got, "README.md")))
            assertEquals(sha(File(tree, "sub/깊은/데이터.bin")), sha(File(got, "sub/깊은/데이터.bin")))
            assertTrue("no empty dirs on Android (emptyDirectories:false)", !File(got, "empty").exists())
            assertEquals(listOf("Win_Pkg"), requests.last().folders.map { it.root })

            // 2) Galaxy → Windows 밀어 넣기: Kotlin이 Rust capabilities를 확인하고 nbFolder를 싣는다
            val client = LocalSendClient(galaxy)
            val self = SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint)
            val caps = client.capabilities(Endpoint("127.0.0.1", winPort), winFp)
            assertTrue("Rust advertises folderManifest", caps != null && caps.folderManifest >= 1 && caps.emptyDirectories)
            val a = File(tmp, "ga.bin").apply { writeBytes(Random(6).nextBytes(120_000)) }
            val b = File(tmp, "gb.txt").apply { writeBytes("한글 본문".toByteArray()) }
            val files = listOf(OutgoingFile("f0", FileSource(a, "a.bin")), OutgoingFile("f1", FileSource(b, "본문.txt")))
            val plan = FolderPlan("GALAXY-BATCH", mapOf("f0" to "Galaxy_Pkg/a.bin", "f1" to "Galaxy_Pkg/문서/본문.txt"), listOf("Galaxy_Pkg/빈폴더"))
            val sender = Sender(client) { self.register(galaxyPort) }
            sender.hashAll(files, object : SendListener {}, CallHandle())
            files.forEach { assertTrue(it.moveTo(TransferState.QUEUED)) }
            sender.send(SendTarget(Endpoint("127.0.0.1", winPort), winFp, "Interop Windows PC"), files, CallHandle(), object : SendListener {}, plan, includeEmptyDirs = true)
            files.forEach { assertEquals(it.status.toString(), TransferState.COMPLETED, it.status.state) }
            assertTrue(peer.await("INCOMING").contains("folders=Galaxy_Pkg:2"))
            val root = File(peer.await("RECEIVED").removePrefix("RECEIVED "))
            assertTrue("Windows reports the committed folder root: $root", root.isDirectory && root.name == "Galaxy_Pkg")
            assertEquals(sha(a), sha(File(root, "a.bin")))
            assertEquals(sha(b), sha(File(root, "문서/본문.txt")))
            assertTrue("empty dir kept on Windows", File(root, "빈폴더").isDirectory)

            // 3) Galaxy → Windows 가져가기: Windows가 caps=folder1로 확인 → 제안에 folder → Windows가 구조대로 확정
            peer.send("POLL"); peer.await("POLLING")
            val deadline = System.currentTimeMillis() + 15_000
            while (!outbox.isPullClient(winFp) && System.currentTimeMillis() < deadline) Thread.sleep(100)
            assertTrue(outbox.isPullClient(winFp))
            val pullFiles = listOf(OutgoingFile("p0", FileSource(a, "a.bin")), OutgoingFile("p1", FileSource(b, "본문.txt")))
            val pullPlan = FolderPlan("PULL-BATCH", mapOf("p0" to "Pull_Pkg/x/a.bin", "p1" to "Pull_Pkg/본문.txt"))
            sender.hashAll(pullFiles, object : SendListener {}, CallHandle())
            pullFiles.forEach { assertTrue(it.moveTo(TransferState.QUEUED)) }
            OutboxSender(outbox).send(winFp, OutboxSender.Self("Interop Galaxy", galaxy.fingerprint), pullFiles, CallHandle(), object : SendListener {}, folder = pullPlan)
            pullFiles.forEach { assertEquals(it.status.toString(), TransferState.COMPLETED, it.status.state) }
            val pulled = File(peer.await("RECEIVED").removePrefix("RECEIVED "))
            assertTrue("pulled folder root: $pulled", pulled.isDirectory && pulled.name == "Pull_Pkg")
            assertEquals(sha(a), sha(File(pulled, "x/a.bin")))
            assertEquals(sha(b), sha(File(pulled, "본문.txt")))
        } finally {
            peer.close()
            server.stop()
        }
    }

    /** 2GB 넘는 파일: Galaxy → Windows 가져가기와 Windows → Galaxy 밀어 넣기(64비트 크기·스트리밍). NB_INTEROP_LARGE_MB로 켠다. */
    @Test
    fun largeFileBothWays() {
        val bin = System.getenv("NB_RUST_PEER")
        val mb = System.getenv("NB_INTEROP_LARGE_MB")?.toLongOrNull()
        assumeTrue("set NB_RUST_PEER and NB_INTEROP_LARGE_MB", bin != null && File(bin).canExecute() && mb != null)
        val tmp = Files.createTempDirectory("nb-rust-large").toFile()
        outDir = File(tmp, "galaxy-recv").apply { mkdirs() }
        val big = File(tmp, "big.bin")
        RandomAccessFile(big, "rw").use { raf ->
            raf.setLength(mb!! * 1024 * 1024)
            // 처음·중간·끝에 무작위 바이트(나머지는 0) — SHA-256이 위치까지 확인하게
            for (pos in listOf(0L, raf.length() / 2, raf.length() - 4096)) { raf.seek(pos); raf.write(Random(pos.toInt()).nextBytes(4096)) }
        }
        assertTrue("above 2 GiB", big.length() > (2L shl 30))
        val galaxy = IdentityGenerator.generate("NotchBridge Interop Galaxy")
        val outbox = Outbox()
        val server = LocalSendServer(
            galaxy, { SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.outbox = outbox
        val galaxyPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        try {
            val ready = peer.await("READY").split(" ")
            val winFp = ready[2].uppercase()
            peer.send("TRUST ${galaxy.fingerprint} 127.0.0.1 $galaxyPort android"); peer.await("TRUSTED")
            trusted += winFp
            val expected = sha(big)
            // Galaxy → Windows(가져가기)
            peer.send("POLL"); peer.await("POLLING")
            val f = OutgoingFile("big", FileSource(big))
            val sender = Sender(LocalSendClient(galaxy)) { SelfDevice("Interop Galaxy", "SM-TEST", "mobile", galaxy.fingerprint).register(galaxyPort) }
            sender.hashAll(listOf(f), object : SendListener {}, CallHandle())
            assertEquals(big.length(), f.size)
            assertTrue(f.moveTo(TransferState.QUEUED))
            val t0 = System.currentTimeMillis()
            OutboxSender(outbox).send(winFp, OutboxSender.Self("Interop Galaxy", galaxy.fingerprint), listOf(f), CallHandle(), object : SendListener {})
            assertEquals(f.status.toString(), TransferState.COMPLETED, f.status.state)
            val received = File(peer.await("RECEIVED", 900).removePrefix("RECEIVED "))
            assertEquals(big.length(), received.length())
            assertEquals(expected, sha(received))
            println("[large] Galaxy→Windows pull ${big.length()} bytes in ${(System.currentTimeMillis() - t0) / 1000}s")
            received.delete()
            // Windows → Galaxy(밀어 넣기)
            val t1 = System.currentTimeMillis()
            peer.send("SEND ${galaxy.fingerprint} ${big.absolutePath}")
            assertEquals("RESULT COMPLETED", peer.await("RESULT", 900))
            val back = File(outDir, big.name)
            assertEquals(big.length(), back.length())
            assertEquals(expected, sha(back))
            println("[large] Windows→Galaxy push ${big.length()} bytes in ${(System.currentTimeMillis() - t1) / 1000}s")
        } finally {
            peer.close()
            server.stop()
            tmp.deleteRecursively()
        }
    }

    /**
     * USB 직접 연결(v0.1.4 B1, Windows A안) — 태블릿(Kotlin 다중화기, 액세서리) ↔ Windows 엔진(Rust 다중화기, 호스트).
     * 케이블은 TCP 소켓으로 흉내 낸다. 네트워크 주소로는 닿지 않게 해 두고(죽은 포트), 케이블의 문으로만:
     * PC가 태블릿의 요청을 받아 가고(PC → 태블릿), 태블릿이 PC의 서버에 닿는다(태블릿 → PC). 둘 다 그 위에서 mTLS(지문 고정)다.
     */
    @Test
    fun thePcAndTheTabletReachEachOtherOverTheCableLink() {
        val bin = System.getenv("NB_RUST_PEER")
        assumeTrue("set NB_RUST_PEER to the interop_peer binary", bin != null && File(bin).canExecute())
        val tmp = Files.createTempDirectory("nb-rust-usb").toFile()
        outDir = File(tmp, "tab-recv").apply { mkdirs() }
        val tab = IdentityGenerator.generate("NotchBridge Interop Tab")
        val queue = com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue()
        val server = LocalSendServer(
            tab, { SelfDevice("Interop Tab", "SM-TEST", "mobile", tab.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getByAddress("localhost", byteArrayOf(127, 0, 0, 1)), requirePairing = true),
        )
        server.workspaceHost = queue
        val tabPort = server.start().port
        val peer = Peer(bin!!, File(tmp, "windows"))
        val cable = java.net.ServerSocket(0, 1, InetAddress.getByAddress("localhost", byteArrayOf(127, 0, 0, 1)))
        var runner: com.nixuslab.notchbridge.core.usb.UsbLinkRunner? = null
        try {
            val winFp = peer.await("READY").split(" ")[2].uppercase()
            // 네트워크로는 닿지 않는 주소(포트 9)로 신뢰해 둔다 — 닿는다면 케이블의 문으로 간 것이다.
            peer.send("TRUST ${tab.fingerprint} 127.0.0.1 9 android"); peer.await("TRUSTED")
            trusted += winFp
            peer.send("USBLINK 127.0.0.1 ${cable.localPort}")
            val socket = cable.accept()
            val up = java.util.concurrent.LinkedBlockingQueue<Pair<com.nixuslab.notchbridge.core.usb.UsbHello, Int>>()
            runner = com.nixuslab.notchbridge.core.usb.UsbLinkRunner(
                socket.getInputStream(), socket.getOutputStream(), host = false,
                hello = { com.nixuslab.notchbridge.core.usb.UsbHello(fingerprint = tab.fingerprint, alias = "Interop Tab", platform = "android", serverPort = tabPort, services = listOf(com.nixuslab.notchbridge.core.usb.UsbHello.SERVICE_STREAMS)) },
                localServerPort = { tabPort }, closeChannel = { socket.close() },
            ).also { r -> r.onPeer = { hello, door -> up += hello to door }; r.start() }
            val (hello, door) = up.poll(15, TimeUnit.SECONDS) ?: throw AssertionError("the link did not come up; log=${peer.log}")
            assertEquals("windows", hello.platform)
            assertEquals(winFp, hello.fingerprint.uppercase())
            assertFalse("the PC does not take service streams", hello.supportsServiceStreams)
            assertEquals(tab.fingerprint.uppercase(), peer.await("USBUP").split(" ")[1].uppercase())

            // PC → 태블릿: 케이블의 문이 첫 번째 주소다.
            peer.send("WSPOLLUSB ${tab.fingerprint}"); peer.await("WSPOLLING")
            assertEquals("WSUSBROUTE usb 127.0.0.1", peer.await("WSUSBROUTE", 20))
            val deadline = System.currentTimeMillis() + 10_000
            while (!queue.attached(winFp) && System.currentTimeMillis() < deadline) Thread.sleep(20)
            assertTrue(queue.attached(winFp))
            val ws = com.nixuslab.notchbridge.core.workspace.WorkspaceClient(LocalSendClient(tab), queue)
            assertTrue(ws.status(null, winFp) is com.nixuslab.notchbridge.core.workspace.WorkspaceResult.Ok)

            // 태블릿 → PC: 태블릿의 문으로 PC의 서버에 닿는다(PC의 지문으로 고정).
            val caps = LocalSendClient(tab).capabilities(Endpoint("127.0.0.1", door), winFp, 8_000)
            assertTrue("the tablet reaches the PC's server through its door", caps != null)
            // 다른 지문으로는 같은 문에서도 통하지 않는다 — 케이블이라고 인증을 건너뛰지 않는다.
            assertNull(LocalSendClient(tab).capabilities(Endpoint("127.0.0.1", door), "AB".repeat(32), 3_000))
        } finally {
            runner?.close()
            cable.close()
            peer.close()
            server.stop()
            tmp.deleteRecursively()
        }
    }

    /**
     * 같은 네트워크의 화면 흐름(v0.1.4 B2) — 이 기기가 호스트의 서버에 Upgrade로 연결을 연다(Mac의 길).
     * 호스트 자리에 이 앱의 서버(PC가 여는 길과 같은 101 응답)를 세워 클라이언트 쪽을 확인한다: 101 뒤의 바이트를 먼저 읽어 가지 않고,
     * 양쪽 바이트가 그대로 오가며, 토큰이 틀리면·지문이 다르면 열리지 않는다. Rust 피어가 필요 없다.
     */
    @Test
    fun theTabletOpensADisplayStreamOnTheHostsServer() {
        val tmp = Files.createTempDirectory("nb-upgrade").toFile()
        outDir = File(tmp, "recv").apply { mkdirs() }
        val host = IdentityGenerator.generate("NotchBridge Upgrade Host")
        val tab = IdentityGenerator.generate("NotchBridge Upgrade Tab")
        val inbound = com.nixuslab.notchbridge.core.display.DisplayInbound()
        val server = LocalSendServer(
            host, { SelfDevice("Host", "TEST", "desktop", host.fingerprint) }, delegate, File(tmp, "partials"),
            ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), requirePairing = true),
        )
        server.workspaceHost = com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue()
        server.displayInbound = inbound
        val endpoint = Endpoint("127.0.0.1", server.start().port)
        trusted += tab.fingerprint.uppercase()
        val client = LocalSendClient(tab)
        val path = com.nixuslab.notchbridge.core.workspace.HostPaths.DISPLAY
        val upgrade = com.nixuslab.notchbridge.core.display.SocketDisplayLink.UPGRADE
        try {
            // 기다리는 토큰이 없으면·지문이 다르면 열리지 않는다.
            assertNull(client.upgrade(endpoint, host.fingerprint, "$path?token=nobody", upgrade, 3_000))
            assertNull(client.upgrade(endpoint, "AB".repeat(32), "$path?token=t", upgrade, 3_000))
            val waiting = java.util.concurrent.Executors.newSingleThreadExecutor().submit<com.nixuslab.notchbridge.core.display.SocketDisplayLink?> { inbound.expect(tab.fingerprint, "t", 10_000) }
            Thread.sleep(200)
            val opened = client.upgrade(endpoint, host.fingerprint, "$path?token=t", upgrade)
            assertTrue("the connection is handed over", opened != null)
            val hostSide = waiting.get(10, TimeUnit.SECONDS)!!
            val fromTablet = LinkedBlockingQueue<ByteArray>()
            hostSide.onData = { fromTablet += it }
            hostSide.arm()
            // 호스트 → 태블릿: 101 바로 뒤에 온 메시지를 잃지 않는다.
            val config = com.nixuslab.notchbridge.core.display.DisplayMessages.encode(com.nixuslab.notchbridge.core.display.DisplayMessages.CONFIG, "{}".toByteArray())
            hostSide.send(config)
            opened!!.configure(com.nixuslab.notchbridge.core.display.SocketDisplayLink.IDLE_TIMEOUT_MS)
            val got = ByteArray(config.size)
            var n = 0
            while (n < got.size) n += opened.input.read(got, n, got.size - n).also { check(it >= 0) }
            assertArrayEquals(config, got)
            // 태블릿 → 호스트.
            val keyframe = com.nixuslab.notchbridge.core.display.DisplayMessages.encode(com.nixuslab.notchbridge.core.display.DisplayMessages.KEYFRAME)
            opened.output.write(keyframe); opened.output.flush()
            assertArrayEquals(keyframe, fromTablet.poll(5, TimeUnit.SECONDS))
            opened.close()
            hostSide.close()
        } finally {
            server.stop()
            tmp.deleteRecursively()
        }
    }
}
