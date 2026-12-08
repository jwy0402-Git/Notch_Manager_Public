package com.nixuslab.notchbridge.core.server

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.folder.FolderManifest
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.ValidatedFolder
import com.nixuslab.notchbridge.core.http.HttpParseException
import com.nixuslab.notchbridge.core.http.HttpRequest
import com.nixuslab.notchbridge.core.http.HttpRequestParser
import com.nixuslab.notchbridge.core.http.HttpResponseWriter
import com.nixuslab.notchbridge.core.http.HttpIo
import com.nixuslab.notchbridge.core.protocol.CapabilitiesDto
import com.nixuslab.notchbridge.core.protocol.ErrorMessageDto
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.PrepareUploadResponseDto
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.tls.TlsContexts
import com.nixuslab.notchbridge.core.tls.TlsIdentity
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.util.FileNameSanitizer
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.BindException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.SSLException
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import kotlinx.serialization.SerializationException

data class ServerConfig(
    val preferredPort: Int = Protocol.DEFAULT_PORT,
    val fallbackPorts: IntRange = Protocol.FALLBACK_PORTS,
    val bindAddress: InetAddress? = null,
    val approvalTimeoutMs: Long = Protocol.APPROVAL_TIMEOUT_MS,
    val sessionIdleTimeoutMs: Long = 60_000L,
    val maxConnections: Int = 16,
    val handshakeTimeoutMs: Int = 15_000,
    val bodyReadTimeoutMs: Int = 30_000,
    /** prepare-upload 본문 상한. 폴더(최대 파일 10,000개 + manifest)를 받으려면 4MB로는 모자란다(v0.1.3 B4). */
    val maxJsonBody: Int = 16 * 1024 * 1024,
    /** 처음 보는 기기는 신뢰(페어링)해야 받는다 — 신뢰하지 않고 수락하면 거절로 본다(v0.1.3 B3, 앱은 켠다). */
    val requirePairing: Boolean = false,
    /** 보낸 파일 응답 뒤 받는 쪽이 다 읽고 닫을 때까지 기다리는 최대 시간. */
    val streamLingerMs: Int = 30_000,
    /** `GET /api/notchbridge/v1/capabilities` 응답. null이면 404(폴더 구조 미지원 — 이전 버전처럼 보이게, 시험용). */
    val capabilities: CapabilitiesDto? = NbExtensions.ANDROID_CAPABILITIES,
)

/** 53317과 53318~53327이 모두 사용 중(PORT_CONFLICT). */
class PortConflictException(message: String) : IOException(message)

data class ServerStart(val port: Int, val portConflict: Boolean)

/**
 * LocalSend v2.2 수신 서버(§2·§4). HTTPS + 클라이언트 인증서 필수(mTLS), 연결당 요청 하나(`Connection: close`).
 * 업로드 본문은 .partial로 스트리밍하며 메모리에 모으지 않는다.
 */
class LocalSendServer(
    private val identity: TlsIdentity,
    private val selfDevice: () -> SelfDevice,
    private val delegate: ReceiveDelegate,
    private val partialDir: File,
    private val config: ServerConfig = ServerConfig(),
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val tag = NbLog.TAG_SERVER
    private val sessions = ReceiveSessionManager()

    /** 보낼 목록(가져가기). 없으면 목록 경로는 404. */
    @Volatile
    var outbox: Outbox? = null

    /** 텍스트 메시지(v0.1.3 B11). 없으면 메시지 경로는 404. */
    @Volatile
    var messages: com.nixuslab.notchbridge.core.message.MessageCenter? = null

    /** 작업 공간(v0.1.4 B1): 들어오는 연결이 막힌 PC가 요청을 받아 가는 대기열. 없으면 그 경로는 404. */
    @Volatile
    var workspaceHost: com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue? = null

    /** 작업 공간(v0.1.4 B1): PC가 여는 화면 연결을 기다리는 자리. 없으면 그 경로는 404. */
    @Volatile
    var displayInbound: com.nixuslab.notchbridge.core.display.DisplayInbound? = null

    /** 그 기기(지문)가 지금 USB 통로로 이어져 있는가(v0.1.3 B12). */
    @Volatile var usbLinked: (String) -> Boolean = { false }

    /** false면 받기 요청(prepare-upload)을 거절한다 — 받기를 끈 채 보낼 목록만 열어 둘 때(v0.1.3 B3). */
    @Volatile
    var acceptUploads: Boolean = true

    @Volatile
    private var serverSocket: SSLServerSocket? = null

    @Volatile
    private var running = false
    private var acceptThread: Thread? = null
    private var workers: ThreadPoolExecutor? = null
    private var scheduler: ScheduledExecutorService? = null

    @Volatile
    var port: Int = -1
        private set

    @Synchronized
    fun start(): ServerStart {
        check(!running) { "already running" }
        partialDir.mkdirs()
        val ctx = TlsContexts.serverContext(identity, clock)
        val candidates = if (config.preferredPort == 0) listOf(0) else listOf(config.preferredPort) + config.fallbackPorts.toList()
        var bound: SSLServerSocket? = null
        for (p in candidates) {
            val ss = ctx.serverSocketFactory.createServerSocket() as SSLServerSocket
            try {
                ss.bind(InetSocketAddress(config.bindAddress, p), 50)
                bound = ss
                break
            } catch (e: BindException) {
                NbLog.w(tag, "port $p in use")
                runCatching { ss.close() }
            } catch (e: SocketException) {
                NbLog.w(tag, "port $p bind failed: ${e.message}")
                runCatching { ss.close() }
            }
        }
        val ss = bound ?: throw PortConflictException("ports ${candidates.first()}..${candidates.last()} are all in use")
        ss.needClientAuth = true
        ss.enabledProtocols = TlsContexts.restrictProtocols(ss.supportedProtocols)
        serverSocket = ss
        port = ss.localPort
        running = true

        val counter = AtomicInteger()
        workers = ThreadPoolExecutor(0, config.maxConnections, 30, TimeUnit.SECONDS, SynchronousQueue()) { r ->
            Thread(r, "nb-server-${counter.incrementAndGet()}").apply { isDaemon = true }
        }
        scheduler = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "nb-server-idle").apply { isDaemon = true } }
            .also { it.scheduleWithFixedDelay({ expireIdle() }, 5, 5, TimeUnit.SECONDS) }
        acceptThread = Thread({ acceptLoop(ss) }, "nb-server-accept").apply { isDaemon = true; start() }
        val conflict = config.preferredPort != 0 && port != config.preferredPort
        NbLog.i(tag, "listening on port $port (conflict=$conflict) fp=${Hashing.shortCode(identity.fingerprint)}")
        return ServerStart(port, conflict)
    }

    fun stop() {
        synchronized(this) {
            if (!running) return
            running = false
        }
        runCatching { serverSocket?.close() }
        cancelActive(byReceiver = true, reason = SessionEndReason.SERVER_STOPPED)
        workers?.shutdownNow()
        scheduler?.shutdownNow()
        acceptThread = null
        serverSocket = null
        NbLog.i(tag, "stopped")
    }

    val isRunning: Boolean get() = running

    fun activeSnapshot(): ReceiveSnapshot? = sessions.activeSession()?.snapshot()

    /** 수신 측 사용자가 진행 중인 수신(또는 승인 대기)을 취소한다. */
    fun cancelActive(byReceiver: Boolean = true, reason: SessionEndReason = SessionEndReason.CANCELLED_BY_RECEIVER) {
        when (val r = sessions.cancel(null, null)) {
            is CancelResult.Pending -> r.pending.future.complete(ApprovalDecision.Cancelled)
            is CancelResult.Session -> finishCancelled(r.session, if (byReceiver) reason else SessionEndReason.CANCELLED_BY_SENDER)
            else -> Unit
        }
    }

    private fun acceptLoop(ss: SSLServerSocket) {
        while (running) {
            val socket = try {
                ss.accept() as SSLSocket
            } catch (e: IOException) {
                if (running) NbLog.w(tag, "accept failed", e)
                continue
            }
            try {
                workers?.execute { handleConnection(socket) } ?: socket.close()
            } catch (e: RejectedExecutionException) {
                if (running) NbLog.w(tag, "too many connections; dropping ${socket.inetAddress?.hostAddress}")
                runCatching { socket.close() }
            }
        }
    }

    private class Ctx(
        val socket: SSLSocket,
        val input: InputStream,
        val output: OutputStream,
        val request: HttpRequest,
        val sender: SenderKey,
    )

    private fun handleConnection(socket: SSLSocket) {
        var output: OutputStream? = null
        try {
            socket.soTimeout = config.handshakeTimeoutMs
            socket.startHandshake()
            val fp = TlsContexts.peerFingerprint(socket)
            if (fp == null) {
                NbLog.w(tag, "no client certificate from ${socket.inetAddress?.hostAddress}")
                return
            }
            val input = BufferedInputStream(socket.inputStream, 64 * 1024)
            output = BufferedOutputStream(socket.outputStream, 16 * 1024)
            val request = HttpRequestParser.parse(input) ?: return
            val ctx = Ctx(socket, input, output, request, SenderKey(socket.inetAddress, fp))
            route(ctx)
        } catch (e: HttpParseException) {
            NbLog.w(tag, "bad request: ${e.message}")
            output?.let { runCatching { HttpResponseWriter.write(it, 400) } }
        } catch (e: SSLException) {
            NbLog.d(tag, "TLS failure from ${socket.inetAddress?.hostAddress}: ${e.message}")
        } catch (e: IOException) {
            NbLog.d(tag, "connection error from ${socket.inetAddress?.hostAddress}: ${e.message}")
        } catch (e: Exception) {
            NbLog.e(tag, "unexpected server error", e)
            output?.let { runCatching { HttpResponseWriter.write(it, 500) } }
        } finally {
            runCatching { socket.close() }
        }
    }

    private fun route(ctx: Ctx) {
        val r = ctx.request
        when (r.path) {
            Protocol.PATH_REGISTER -> if (r.method == "POST") handleRegister(ctx) else respond(ctx, 405)
            Protocol.PATH_INFO -> if (r.method == "GET" || r.method == "POST") handleInfo(ctx) else respond(ctx, 405)
            Protocol.PATH_PREPARE_UPLOAD -> if (r.method == "POST") handlePrepare(ctx) else respond(ctx, 405)
            Protocol.PATH_UPLOAD -> if (r.method == "POST") handleUpload(ctx) else respond(ctx, 405)
            Protocol.PATH_CANCEL -> if (r.method == "POST") handleCancel(ctx) else respond(ctx, 405)
            NbExtensions.PATH_CAPABILITIES -> when {
                config.capabilities == null -> respond(ctx, 404)
                r.method == "GET" -> handleCapabilities(ctx, config.capabilities)
                else -> respond(ctx, 405)
            }
            com.nixuslab.notchbridge.core.message.MessageProtocol.PATH,
            com.nixuslab.notchbridge.core.message.MessageProtocol.PATH_OUTBOX,
            com.nixuslab.notchbridge.core.message.MessageProtocol.PATH_ACK -> handleMessages(ctx)
            else -> when {
                r.path.startsWith(PullProtocol.PREFIX) -> handleInbox(ctx)
                r.path.startsWith(com.nixuslab.notchbridge.core.workspace.HostPaths.PREFIX) -> handleWorkspaceHost(ctx)
                else -> respond(ctx, 404)
            }
        }
    }

    // ---------- /api/notchbridge/v1/messages (텍스트 메시지, v0.1.3 B11) ----------

    /**
     * 신뢰한(해제되지 않은) 기기만. 받기(POST /messages)는 받기가 켜져 있을 때만 — 꺼져 있으면 파일처럼 거절한다.
     * 대기 목록·확인(가져가기)은 서버가 목록용으로만 켜져 있어도 답한다. 본문은 로그에 쓰지 않는다.
     */
    private fun handleMessages(ctx: Ctx) {
        val center = messages
        if (center == null || config.capabilities?.supportsMessages != true) return respond(ctx, 404)
        val fp = ctx.sender.fingerprint.uppercase()
        when (delegate.trustLevel(fp)) {
            TrustLevel.REVOKED -> { respondAndDrain(ctx, 403, "Device revoked"); return }
            TrustLevel.TRUSTED -> Unit
            else -> { respondAndDrain(ctx, 403, "Pairing required"); return }
        }
        val path = ctx.request.path
        val method = ctx.request.method
        if (path == com.nixuslab.notchbridge.core.message.MessageProtocol.PATH && method == "POST" && !acceptUploads) {
            respondAndDrain(ctx, 403, "receiving is off"); return
        }
        if (path != com.nixuslab.notchbridge.core.message.MessageProtocol.PATH) outbox?.touch(fp)
        val body = if (method == "POST") readJson(ctx) else ""
        // 루프백으로 들어온 요청: USB 통로로 이어진 기기면 "usb", 아니면 원격 터널.
        val route = if (ctx.sender.address.isLoopbackAddress) (if (usbLinked(fp)) "usb" else "remote") else "local"
        val reply = center.handle(method, path, body, fp, route)
        respond(ctx, reply.status, reply.json)
    }

    // ---------- /api/notchbridge/v1/workspace/host (PC가 요청을 받아 간다, v0.1.4 B1) ----------

    /** 신뢰한(해제되지 않은) 기기만. 요청·답의 내용은 로그에 쓰지 않는다. */
    private fun handleWorkspaceHost(ctx: Ctx) {
        val queue = workspaceHost ?: return respond(ctx, 404)
        val fp = ctx.sender.fingerprint.uppercase()
        if (delegate.trustLevel(fp) != TrustLevel.TRUSTED) { respondAndDrain(ctx, 403, "paired device required"); return }
        val paths = com.nixuslab.notchbridge.core.workspace.HostPaths
        when (ctx.request.method to ctx.request.path) {
            "GET" to paths.NEXT -> {
                val wait = (ctx.request.query["wait"]?.toLongOrNull() ?: 0L).coerceIn(0L, paths.MAX_WAIT_SECONDS.toLong())
                val requests = queue.next(fp, wait * 1000)
                respond(ctx, 200, NbJson.encodeToString(com.nixuslab.notchbridge.core.workspace.HostRequests.serializer(), com.nixuslab.notchbridge.core.workspace.HostRequests(requests)))
            }
            "POST" to paths.DISPLAY -> {
                // 화면 흐름: 걸어 둔 토큰의 연결만 받는다. 받으면 이 연결은 HTTP를 떠나 화면 흐름의 메시지만 오간다(끝날 때까지 이 스레드가 읽는다).
                val inbound = displayInbound ?: return respond(ctx, 404)
                val link = inbound.attach(fp, ctx.request.query["token"], ctx.input, ctx.output) { runCatching { ctx.socket.close() } }
                    ?: return respond(ctx, 409)
                val upgrade = com.nixuslab.notchbridge.core.display.SocketDisplayLink.UPGRADE
                ctx.output.write("HTTP/1.1 101 Switching Protocols\r\nUpgrade: $upgrade\r\nConnection: Upgrade\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
                ctx.output.flush()
                ctx.socket.soTimeout = com.nixuslab.notchbridge.core.display.SocketDisplayLink.IDLE_TIMEOUT_MS
                ctx.socket.tcpNoDelay = true
                link.run()
            }
            "POST" to paths.REPLY -> {
                val reply = runCatching { NbJson.decodeFromString(com.nixuslab.notchbridge.core.workspace.HostReply.serializer(), readJson(ctx)) }.getOrNull()
                if (reply == null) respondMessage(ctx, 400, "invalid reply") else { queue.reply(fp, reply); respond(ctx, 200, "{}") }
            }
            else -> respond(ctx, 404)
        }
    }

    // ---------- /api/notchbridge/v1/capabilities ----------

    /** 기능 협상(§1): mTLS(클라이언트 인증서)만 확인하고 신뢰 여부와 무관하게 답한다 — 비밀 없음. */
    private fun handleCapabilities(ctx: Ctx, caps: CapabilitiesDto) {
        respond(ctx, 200, NbJson.encodeToString(CapabilitiesDto.serializer(), caps))
    }

    // ---------- /api/notchbridge/v1/inbox (보낼 목록) ----------

    private fun handleInbox(ctx: Ctx) {
        val ob = outbox ?: return respond(ctx, 404)
        val fp = ctx.sender.fingerprint.uppercase()
        if (delegate.trustLevel(fp) != TrustLevel.TRUSTED) {
            respondAndDrain(ctx, 403, "paired device required"); return
        }
        ob.touch(fp)
        val route = ctx.request.path.removePrefix(PullProtocol.PREFIX)
        when (ctx.request.method to route) {
            "GET" to "", "GET" to "/" -> {
                // 이번 확인에서 알린 기능(caps=folder1)을 기억한다 — 제안에 folder를 넣을지 정한다(§1).
                ob.noteCaps(fp, NbExtensions.parseCaps(ctx.request.query[NbExtensions.CAPS_QUERY]))
                respond(ctx, 200, NbJson.encodeToString(PullInboxDto.serializer(), PullInboxDto(ob.list(fp))))
            }
            "POST" to "/decision" -> {
                val d = runCatching { NbJson.decodeFromString(PullDecisionDto.serializer(), readJson(ctx)) }.getOrNull()
                    ?: return respondMessage(ctx, 400, "invalid body")
                respond(ctx, if (ob.decide(fp, d.id, d.accept)) 204 else 404)
            }
            "GET" to "/file" -> {
                val id = ctx.request.query["id"]
                val fileId = ctx.request.query["file"]
                if (id.isNullOrEmpty() || fileId.isNullOrEmpty()) return respondMessage(ctx, 400, "missing parameters")
                val file = ob.fileFor(fp, id, fileId) ?: return respond(ctx, 404)
                streamFile(ctx, ob, fp, id, file)
            }
            "POST" to "/done" -> {
                val d = runCatching { NbJson.decodeFromString(PullDoneDto.serializer(), readJson(ctx)) }.getOrNull()
                    ?: return respondMessage(ctx, 400, "invalid body")
                respond(ctx, if (ob.done(fp, d.id, d.file, d.ok, d.error)) 204 else 404)
            }
            else -> respond(ctx, 404)
        }
    }

    /** 선언한 크기만큼만 보낸다(원본이 커졌어도 넘겨 보내지 않음, 작아졌으면 짧게 끝나 받는 쪽이 실패로 본다). */
    private fun streamFile(ctx: Ctx, ob: Outbox, fp: String, offerId: String, file: OutboxFile) {
        val input = try {
            file.open()
        } catch (e: Exception) {
            NbLog.w(tag, "outbox source unavailable: ${e.javaClass.simpleName}")
            return respondMessage(ctx, 500, "file unavailable")
        }
        input.use { src ->
            HttpResponseWriter.writeHead(ctx.output, 200, "application/octet-stream", file.size)
            val buf = ByteArray(64 * 1024)
            var sent = 0L
            var lastReport = 0L
            while (sent < file.size) {
                val n = src.read(buf, 0, minOf(buf.size.toLong(), file.size - sent).toInt())
                if (n < 0) break
                ctx.output.write(buf, 0, n)
                sent += n
                if (sent - lastReport >= 256 * 1024 || sent == file.size) {
                    ob.served(fp, offerId, file.id, sent)
                    lastReport = sent
                }
            }
            ctx.output.flush()
            if (sent != file.size) {
                NbLog.w(tag, "outbox source shorter than declared (${sent}/${file.size}) — closing")
                return
            }
        }
        // 바로 닫으면 아직 상대에게 닿지 않은 끝 조각이 버려질 수 있다 — 받는 쪽이 다 읽고 닫을 때까지 기다린다(Mac B2에서 재현·수정한 문제).
        runCatching {
            ctx.socket.soTimeout = config.streamLingerMs
            while (ctx.input.read() >= 0) { /* 남은 바이트 버림 */ }
        }
    }

    // ---------- 응답 도우미 ----------

    private fun respond(ctx: Ctx, status: Int, json: String? = null) {
        HttpResponseWriter.write(ctx.output, status, json?.toByteArray(Charsets.UTF_8), if (json != null) Protocol.JSON_CONTENT_TYPE else null)
    }

    private fun respondMessage(ctx: Ctx, status: Int, message: String) =
        respond(ctx, status, NbJson.encodeToString(ErrorMessageDto.serializer(), ErrorMessageDto(message)))

    /** 본문을 읽지 않고 거절할 때: 응답 후 작은 본문(≤1MB)은 버려서 상대가 응답을 읽을 수 있게 한다. */
    private fun respondAndDrain(ctx: Ctx, status: Int, message: String) {
        respondMessage(ctx, status, message)
        val len = ctx.request.contentLength
        if (ctx.request.chunked || (len != null && len <= DRAIN_LIMIT)) {
            runCatching {
                ctx.socket.soTimeout = 2_000
                val buf = ByteArray(16 * 1024)
                var total = 0L
                while (total < DRAIN_LIMIT) {
                    val n = ctx.request.body.read(buf)
                    if (n < 0) break
                    total += n
                }
            }
        }
    }

    private fun readJson(ctx: Ctx): String {
        maybeContinue(ctx)
        ctx.socket.soTimeout = config.bodyReadTimeoutMs
        return HttpIo.readAll(ctx.request.body, config.maxJsonBody).toString(Charsets.UTF_8)
    }

    private fun maybeContinue(ctx: Ctx) {
        if (ctx.request.headers["expect"]?.equals("100-continue", ignoreCase = true) == true) {
            HttpResponseWriter.writeContinue(ctx.output)
        }
    }

    // ---------- /register, /info ----------

    private fun handleRegister(ctx: Ctx) {
        val dto = try {
            NbJson.decodeFromString(RegisterDto.serializer(), readJson(ctx))
        } catch (e: SerializationException) {
            respondMessage(ctx, 400, "invalid body"); return
        } catch (e: IllegalArgumentException) {
            respondMessage(ctx, 400, "invalid body"); return
        }
        if (!Hashing.fingerprintEquals(dto.fingerprint, ctx.sender.fingerprint)) {
            NbLog.w(tag, "register: claimed fingerprint differs from client certificate; using certificate fingerprint")
        }
        if (!Hashing.fingerprintEquals(dto.fingerprint, identity.fingerprint)) {
            runCatching { delegate.onPeerRegistered(PeerContact(dto, ctx.sender.address, ctx.sender.fingerprint)) }
                .onFailure { NbLog.w(tag, "onPeerRegistered failed", it) }
        }
        respond(ctx, 200, NbJson.encodeToString(com.nixuslab.notchbridge.core.protocol.InfoDto.serializer(), selfDevice().info()))
    }

    private fun handleInfo(ctx: Ctx) {
        respond(ctx, 200, NbJson.encodeToString(com.nixuslab.notchbridge.core.protocol.InfoDto.serializer(), selfDevice().info()))
    }

    // ---------- /prepare-upload ----------

    private fun handlePrepare(ctx: Ctx) {
        val now = clock()
        val body = try {
            readJson(ctx)
        } catch (e: HttpParseException) {
            respondMessage(ctx, 400, "invalid body"); return
        }
        if (!sessions.allowPrepare(ctx.sender.address, now)) {
            respondMessage(ctx, 429, "too many requests"); return
        }
        val dto = try {
            NbJson.decodeFromString(PrepareUploadRequestDto.serializer(), body)
        } catch (e: SerializationException) {
            respondMessage(ctx, 400, "invalid body"); return
        } catch (e: IllegalArgumentException) {
            respondMessage(ctx, 400, "invalid body"); return
        }
        val normalizedFiles = ArrayList<FileDto>()
        for ((key, f) in dto.files) {
            if (key.isBlank() || f.size < 0) {
                respondMessage(ctx, 400, "invalid file entry"); return
            }
            val sha = f.sha256?.trim()?.takeIf { it.isNotEmpty() }
            if (sha != null && !Hashing.isSha256Hex(sha)) {
                respondMessage(ctx, 400, "invalid sha256"); return
            }
            normalizedFiles += f.copy(id = key, sha256 = sha?.lowercase())
        }
        // 폴더 manifest(B4): 승인 창을 띄우기 전에 전체를 검사한다 — 하나라도 어기면 일부만 받지 않고 400(§2).
        val folder: ValidatedFolder? = dto.nbFolder?.let { m ->
            when (val v = FolderManifest.validate(m, dto.files)) {
                is FolderManifest.Result.Ok -> v.folder
                is FolderManifest.Result.Invalid -> {
                    NbLog.w(tag, "prepare-upload: invalid folder manifest: ${v.reason}")
                    respondMessage(ctx, 400, "invalid folder manifest: ${v.reason}"); return
                }
            }
        }
        // 폴더 파일의 이름은 검사를 마친 마지막 구성 요소, 낱개 파일은 지금처럼 정리한 이름.
        val files = normalizedFiles.map { f -> f to (folder?.files?.get(f.id)?.name ?: FileNameSanitizer.sanitize(f.fileName)) }
        if (files.isEmpty()) {
            respond(ctx, 204); return
        }
        if (!acceptUploads) {
            respondMessage(ctx, 403, "receiving is off"); return
        }
        val trust = delegate.trustLevel(ctx.sender.fingerprint)
        if (trust == TrustLevel.REVOKED) {
            NbLog.i(tag, "prepare-upload from revoked device ${Hashing.shortCode(ctx.sender.fingerprint)}")
            respondMessage(ctx, 403, "device not trusted"); return
        }
        val total = files.sumOf { it.first.size }
        val available = runCatching { delegate.availableBytes() }.getOrDefault(0L)
        // 폴더는 모든 .partial을 쥔 채 하나씩 옮기므로 가장 큰 파일 하나만큼 더 필요하다.
        val folderPeak = folder?.sizes?.values?.maxOrNull() ?: 0L
        if (available < total + folderPeak + Protocol.STORAGE_MARGIN_BYTES) {
            respondMessage(ctx, 500, "insufficient storage"); return
        }
        val info = dto.info
        val request = IncomingRequest(
            requestId = UUID.randomUUID().toString(),
            senderAlias = info.alias,
            senderModel = info.deviceModel,
            senderDeviceType = Protocol.normalizeDeviceType(info.deviceType),
            fingerprint = ctx.sender.fingerprint,
            claimedFingerprint = info.fingerprint,
            address = ctx.sender.address.hostAddress ?: "",
            senderPort = info.port,
            trust = trust,
            files = files.map { (f, name) ->
                val fp = folder?.files?.get(f.id)
                IncomingFileSummary(f.id, name, f.size, f.fileType, fp?.relativePath, fp?.root)
            },
            folders = folder?.summaries() ?: emptyList(),
            folderBatchId = folder?.batchId?.take(64),
        )
        val future = CompletableFuture<ApprovalDecision>()
        val pending = PendingApproval(request, ctx.sender, files, future, folder)
        if (!sessions.reservePending(pending)) {
            respondMessage(ctx, 409, "another session is active"); return
        }
        NbLog.i(tag, "prepare-upload: ${files.size} file(s), $total bytes from ${request.senderAlias} [${request.shortCode}] trust=$trust" +
            (folder?.let { " folder roots=${it.roots.size} files=${it.files.size}" } ?: ""))
        runCatching { delegate.onApprovalRequested(request, ApprovalHandle(future)) }
            .onFailure { NbLog.e(tag, "onApprovalRequested failed", it); future.complete(ApprovalDecision.Reject) }
        val decision = try {
            future.get(config.approvalTimeoutMs, TimeUnit.MILLISECONDS)
        } catch (e: TimeoutException) {
            future.complete(ApprovalDecision.Timeout)
            future.getNow(ApprovalDecision.Timeout)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            future.complete(ApprovalDecision.Cancelled)
            future.getNow(ApprovalDecision.Cancelled)
        }
        // 처음 보는 기기: 신뢰하지 않고 수락하면 거절로 본다(페어링 필요).
        val gated = if (decision is ApprovalDecision.Accept && !decision.trustSender && trust == TrustLevel.UNKNOWN && config.requirePairing) ApprovalDecision.Reject else decision
        val session = if (gated is ApprovalDecision.Accept) {
            runCatching { sessions.activate(pending, clock()) }.getOrNull()
        } else {
            sessions.clearPending(pending)
            null
        }
        val effective = if (gated is ApprovalDecision.Accept && session == null) ApprovalDecision.Cancelled else gated
        runCatching { delegate.onApprovalFinished(request, effective) }
        NbLog.i(tag, "prepare-upload decision: ${effective.javaClass.simpleName}")
        if (session == null) {
            respondMessage(ctx, 403, "rejected"); return
        }
        runCatching { delegate.onSessionStarted(session.snapshot()) }
        val response = PrepareUploadResponseDto(session.id, sessions.tokens(session))
        try {
            respond(ctx, 200, NbJson.encodeToString(PrepareUploadResponseDto.serializer(), response))
        } catch (e: IOException) {
            NbLog.w(tag, "sender went away before receiving tokens")
            if (sessions.cancel(session.id, null, ErrorCode.TRANSFER_INTERRUPTED) is CancelResult.Session) {
                finishCancelled(session, SessionEndReason.CANCELLED_BY_SENDER)
            }
        }
    }

    // ---------- /upload ----------

    private fun handleUpload(ctx: Ctx) {
        val q = ctx.request.query
        val sessionId = q["sessionId"]
        val fileId = q["fileId"]
        val token = q["token"]
        if (sessionId.isNullOrEmpty() || fileId.isNullOrEmpty() || token.isNullOrEmpty()) {
            respondAndDrain(ctx, 400, "missing parameters"); return
        }
        val auth = sessions.authorizeUpload(
            sessionId, fileId, token, ctx.sender, ctx.request.contentLength, ctx.request.chunked, clock(),
        )
        when (auth) {
            is UploadAuth.Rejected -> {
                NbLog.w(tag, "upload rejected ${auth.status}: ${auth.message}")
                respondAndDrain(ctx, auth.status, auth.message)
            }
            is UploadAuth.Ok -> receiveFile(ctx, auth.session, auth.file)
        }
    }

    private fun receiveFile(ctx: Ctx, session: ReceiveSession, file: IncomingFile) {
        notifyStatus(session, file)
        val partial = File(partialDir, "${session.id}_${file.index}.partial")
        file.partial = partial
        file.socket = ctx.socket
        var responded = false
        try {
            ctx.socket.soTimeout = config.bodyReadTimeoutMs
            maybeContinue(ctx)
            val md = Hashing.newSha256()
            val size = file.dto.size
            var total = 0L
            var lastReport = 0L
            var lastReportAt = 0L
            FileOutputStream(partial).use { fos ->
                val out = BufferedOutputStream(fos, 64 * 1024)
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = ctx.request.body.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > size) throw HttpParseException("body longer than declared size")
                    md.update(buf, 0, n)
                    out.write(buf, 0, n)
                    file.bytesReceived = total
                    val now = clock()
                    if (total - lastReport >= PROGRESS_BYTES || now - lastReportAt >= PROGRESS_MS) {
                        lastReport = total
                        lastReportAt = now
                        sessions.touch(session, now)
                        runCatching { delegate.onProgress(session.id, file.id, total, size) }
                    }
                }
                out.flush()
                fos.fd.sync()
            }
            if (total != size) throw HttpParseException("body length $total != size $size")
            if (!sessions.update(file, TransferState.VERIFYING)) throw CancelledUpload()
            notifyStatus(session, file)
            val actual = Hashing.hex(md.digest())
            file.actualSha256 = actual
            val expected = file.dto.sha256
            if (expected != null && !expected.equals(actual, ignoreCase = true)) {
                sessions.update(file, TransferState.FAILED, ErrorCode.CHECKSUM_MISMATCH)
                notifyStatus(session, file)
                NbLog.w(tag, "checksum mismatch for file ${file.index}")
                if (file.folderPath != null) failFolder(session, ErrorCode.TRANSFER_INTERRUPTED)
                respondMessage(ctx, 422, "checksum mismatch")
                responded = true
                return
            }
            if (file.folderPath != null) {
                // 폴더 파일: 모든 파일이 확인될 때까지 .partial로 두고, 마지막 파일에서 한꺼번에 반영한다(§4).
                finishFolderFile(ctx, session, file)
                responded = true
                return
            }
            val location = try {
                delegate.commit(
                    CommitRequest(
                        sessionId = session.id,
                        fileId = file.id,
                        safeName = file.safeName,
                        mimeType = file.dto.fileType,
                        size = size,
                        sha256Verified = expected != null,
                        sha256 = actual,
                        partial = partial,
                        modified = file.dto.metadata?.modified,
                    ),
                )
            } catch (e: StorageFullException) {
                sessions.update(file, TransferState.FAILED, ErrorCode.STORAGE_INSUFFICIENT)
                notifyStatus(session, file)
                respondMessage(ctx, 500, "insufficient storage")
                responded = true
                return
            } catch (e: IOException) {
                NbLog.e(tag, "commit failed", e)
                sessions.update(file, TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)
                notifyStatus(session, file)
                respondMessage(ctx, 500, "could not save file")
                responded = true
                return
            }
            file.location = location
            if (!sessions.update(file, TransferState.COMPLETED)) {
                // 저장 직후 세션이 취소됨: 확정은 이미 끝났으므로 위치만 남긴다.
                NbLog.w(tag, "file committed after cancellation: ${file.index}")
            }
            notifyStatus(session, file)
            respond(ctx, 200)
            responded = true
        } catch (e: HttpParseException) {
            sessions.update(file, TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)
            notifyStatus(session, file)
            if (file.folderPath != null) failFolder(session, ErrorCode.TRANSFER_INTERRUPTED)
            runCatching { respondMessage(ctx, 400, e.message ?: "bad body") }
            responded = true
        } catch (e: CancelledUpload) {
            NbLog.i(tag, "upload aborted: session cancelled")
        } catch (e: IOException) {
            if (sessions.update(file, TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)) {
                NbLog.w(tag, "upload interrupted: ${e.message}")
                notifyStatus(session, file)
            }
            if (file.folderPath != null) failFolder(session, ErrorCode.TRANSFER_INTERRUPTED)
        } finally {
            file.socket = null
            // 확인을 마치고 다른 폴더 파일을 기다리는 .partial은 남긴다(반영·실패·취소 때 지운다).
            if (!file.staged) {
                if (partial.exists() && !partial.delete()) NbLog.w(tag, "could not delete partial ${partial.name}")
                file.partial = null
            }
            if (!responded) runCatching { ctx.output.flush() }
            if (sessions.uploadFinished(session, clock())) endSession(session, SessionEndReason.COMPLETED)
        }
    }

    private class CancelledUpload : IOException("cancelled")

    // ---------- 폴더 반영(B4) ----------

    private fun finishFolderFile(ctx: Ctx, session: ReceiveSession, file: IncomingFile) {
        when (sessions.stageFolderFile(session, file)) {
            FolderStep.WAITING -> {
                // 확인 완료(VERIFYING 유지) — 폴더가 다 모이면 반영한다.
                notifyStatus(session, file)
                respond(ctx, 200)
            }
            FolderStep.LAST -> commitFolder(ctx, session)
            FolderStep.FAILED -> {
                sessions.update(file, TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)
                notifyStatus(session, file)
                respondMessage(ctx, 409, "folder transfer already failed")
            }
        }
    }

    /**
     * 모든 폴더 파일이 확인됐다: 루트마다 최종 이름(`Root (1)`…)을 정하고 파일마다 반영한다.
     * 하나라도 실패하거나 그 사이 취소되면 이번에 넣은 항목을 지우고 폴더 전체를 실패로 둔다(일부만 받은 폴더를 완료로 두지 않음).
     */
    private fun commitFolder(ctx: Ctx, session: ReceiveSession) {
        val stage = session.folder ?: return respondMessage(ctx, 500, "no folder")
        val folderFiles = session.files.values.filter { it.folderPath != null }
        val committed = LinkedHashMap<String, String>()
        var error: ErrorCode? = null
        try {
            val taken = HashSet<String>()
            val finalRoots = HashMap<String, String>()
            for (root in stage.folder.roots) {
                if (folderFiles.none { it.folderPath?.root == root }) continue
                val name = delegate.uniqueFolderRoot(root, taken)
                val ok = FolderPaths.check(name)
                if (ok !is FolderPaths.Check.Ok || ok.components.size != 1) throw IOException("invalid final root name")
                taken += FolderPaths.fold(ok.path)
                finalRoots[root] = ok.path
            }
            for (f in folderFiles) {
                if (f.status.state != TransferState.VERIFYING) throw CancelledUpload()
                val p = f.folderPath!!
                val partial = f.partial ?: throw IOException("staged file missing")
                val dir = (listOf(finalRoots.getValue(p.root)) + p.dirs).joinToString("/")
                committed[f.id] = delegate.commit(
                    CommitRequest(
                        sessionId = session.id,
                        fileId = f.id,
                        safeName = p.name,
                        mimeType = f.dto.fileType,
                        size = f.dto.size,
                        sha256Verified = f.dto.sha256 != null,
                        sha256 = f.actualSha256 ?: "",
                        partial = partial,
                        modified = f.dto.metadata?.modified,
                        relativeDir = dir,
                        folderRoot = p.root,
                    ),
                )
                // 공간을 아끼려고 옮긴 .partial은 바로 지운다.
                partial.delete()
                f.partial = null
                f.staged = false
            }
        } catch (e: StorageFullException) {
            error = ErrorCode.STORAGE_INSUFFICIENT
        } catch (e: CancelledUpload) {
            error = ErrorCode.TRANSFER_CANCELLED
        } catch (e: IOException) {
            NbLog.e(tag, "folder commit failed", e)
            error = ErrorCode.TRANSFER_INTERRUPTED
        } catch (e: RuntimeException) {
            NbLog.e(tag, "folder commit failed", e)
            error = ErrorCode.TRANSFER_INTERRUPTED
        }
        if (error == null && !sessions.completeFolder(session, committed)) error = ErrorCode.TRANSFER_CANCELLED
        if (error != null) {
            NbLog.w(tag, "folder not committed ($error) — removing ${committed.size} committed item(s)")
            committed.values.forEach { loc -> runCatching { delegate.discard(loc) }.onFailure { NbLog.w(tag, "discard failed", it) } }
            sessions.failFolder(session, error)
            runCatching { respondMessage(ctx, 500, if (error == ErrorCode.STORAGE_INSUFFICIENT) "insufficient storage" else "could not save folder") }
            failFolder(session, error) // .partial 정리 + 파일별 알림(응답 뒤 — 보낸 쪽을 기다리게 하지 않는다)
            return
        }
        NbLog.i(tag, "folder committed: ${committed.size} file(s)")
        // 보낸 쪽은 이 응답을 기다리고 있다 — 먼저 답하고, 파일별 알림(기록 갱신)은 그 뒤에.
        runCatching { respond(ctx, 200) }
        folderFiles.forEach { notifyStatus(session, it) }
    }

    /** 폴더를 실패로 두고 쥐고 있던 .partial을 모두 지운다. */
    private fun failFolder(session: ReceiveSession, error: ErrorCode) {
        sessions.failFolder(session, error)
        for (f in session.files.values) {
            if (f.folderPath == null) continue
            if (f.staged) {
                f.partial?.let { if (it.exists()) it.delete() }
                f.partial = null
                f.staged = false
            }
            notifyStatus(session, f)
        }
    }

    private fun notifyStatus(session: ReceiveSession, file: IncomingFile) {
        runCatching { delegate.onFileStatus(session.id, file.id, file.status, file.location) }
    }

    // ---------- /cancel ----------

    private fun handleCancel(ctx: Ctx) {
        val sessionId = ctx.request.query["sessionId"]?.takeIf { it.isNotEmpty() }
        runCatching { readJson(ctx) }
        when (val r = sessions.cancel(sessionId, ctx.sender)) {
            is CancelResult.Forbidden -> respondMessage(ctx, 403, "not the session owner")
            is CancelResult.Pending -> {
                r.pending.future.complete(ApprovalDecision.Cancelled)
                respond(ctx, 200)
            }
            is CancelResult.Session -> {
                finishCancelled(r.session, SessionEndReason.CANCELLED_BY_SENDER)
                respond(ctx, 200)
            }
            CancelResult.Nothing -> respond(ctx, 200)
        }
    }

    private fun finishCancelled(session: ReceiveSession, reason: SessionEndReason) {
        for (f in session.files.values) {
            runCatching { f.socket?.close() }
            f.partial?.let { if (it.exists()) it.delete() }
            notifyStatus(session, f)
        }
        endSession(session, reason)
    }

    private fun endSession(session: ReceiveSession, reason: SessionEndReason) {
        NbLog.i(tag, "session ${session.id.take(8)} ended: $reason")
        runCatching { delegate.onSessionEnded(session.snapshot(), reason) }
    }

    private fun expireIdle() {
        val expired = sessions.expireIdle(clock(), config.sessionIdleTimeoutMs) ?: return
        NbLog.w(tag, "session ${expired.id.take(8)} idle; closing")
        finishCancelled(expired, SessionEndReason.IDLE_TIMEOUT)
    }

    /** 앱 시작 시 남은 .partial을 지운다(§6: 끝나지 않은 항목 복원). */
    fun purgePartials() {
        partialDir.listFiles()?.forEach { if (it.name.endsWith(".partial")) it.delete() }
    }

    companion object {
        private const val DRAIN_LIMIT = 1L * 1024 * 1024
        private const val PROGRESS_BYTES = 512L * 1024
        private const val PROGRESS_MS = 250L
    }
}
