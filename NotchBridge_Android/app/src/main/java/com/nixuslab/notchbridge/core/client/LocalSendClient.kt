package com.nixuslab.notchbridge.core.client

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.http.HttpIo
import com.nixuslab.notchbridge.core.http.HttpRequestWriter
import com.nixuslab.notchbridge.core.http.HttpResponse
import com.nixuslab.notchbridge.core.http.HttpResponseParser
import com.nixuslab.notchbridge.core.protocol.CapabilitiesDto
import com.nixuslab.notchbridge.core.protocol.InfoDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.PrepareUploadResponseDto
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.tls.PinningTrustManager
import com.nixuslab.notchbridge.core.tls.TlsContexts
import com.nixuslab.notchbridge.core.tls.TlsIdentity
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import kotlinx.serialization.SerializationException

/** 전송 실패. [code]는 §7 오류 코드, [httpStatus]는 상대가 준 상태 코드(있으면). */
class TransferException(
    val code: ErrorCode,
    message: String,
    val httpStatus: Int? = null,
    cause: Throwable? = null,
) : IOException(message, cause)

data class Endpoint(val host: String, val port: Int) {
    override fun toString(): String = HttpIo.hostHeader(host, port)
}

/** 진행 중인 요청을 다른 스레드에서 끊기 위한 손잡이. */
class CallHandle {
    @Volatile
    var isCancelled: Boolean = false
        private set

    @Volatile
    private var socket: SSLSocket? = null

    internal fun attach(s: SSLSocket) {
        socket = s
        if (isCancelled) runCatching { s.close() }
    }

    internal fun detach() {
        socket = null
    }

    fun cancel() {
        isCancelled = true
        runCatching { socket?.close() }
    }
}

/** register 결과: 응답 본문 + TLS에서 실제로 관측한 서버 인증서 지문. */
data class RegisterResult(val info: InfoDto, val observedFingerprint: String)

sealed class PrepareResult {
    data class Accepted(val response: PrepareUploadResponseDto) : PrepareResult()
    /** 204: 받을 파일이 없다. */
    data object NothingToSend : PrepareResult()
}

/**
 * LocalSend v2.2 HTTPS 클라이언트(§2·§5). 항상 자기 인증서를 제시하고, 서버 인증서는 지문으로 고정한다.
 * `HttpsURLConnection` 대신 raw SSLSocket을 써서 JVM 테스트와 Android가 같은 코드 경로를 탄다.
 */
class LocalSendClient(
    private val identity: TlsIdentity,
    private val connectTimeoutMs: Int = 5_000,
    private val ioTimeoutMs: Int = 30_000,
) {
    private val tag = NbLog.TAG_CLIENT

    /** 탐색/직접 입력용. pin이 null이면 고정하지 않되, 응답의 지문이 실제 인증서와 같아야 한다. */
    fun register(endpoint: Endpoint, self: RegisterDto, pin: String?, call: CallHandle = CallHandle()): RegisterResult {
        val body = NbJson.encodeToString(RegisterDto.serializer(), self).toByteArray(Charsets.UTF_8)
        val (resp, observed) = exchangeJson(endpoint, pin, "POST", Protocol.PATH_REGISTER, body, ioTimeoutMs, call)
        if (resp.status == 404) throw TransferException(ErrorCode.PROTOCOL_INCOMPATIBLE, "register not supported", 404)
        if (resp.status != 200) throw httpError(resp.status, "register")
        val info = decode(resp) { NbJson.decodeFromString(InfoDto.serializer(), it) }
        return verifyInfo(info, observed)
    }

    fun info(endpoint: Endpoint, pin: String?, call: CallHandle = CallHandle()): RegisterResult {
        val (resp, observed) = exchangeJson(endpoint, pin, "GET", Protocol.PATH_INFO, null, ioTimeoutMs, call)
        if (resp.status != 200) throw httpError(resp.status, "info")
        val info = decode(resp) { NbJson.decodeFromString(InfoDto.serializer(), it) }
        return verifyInfo(info, observed)
    }

    private fun verifyInfo(info: InfoDto, observed: String): RegisterResult {
        if (!Hashing.fingerprintEquals(info.fingerprint, observed)) {
            throw TransferException(ErrorCode.TLS_VERIFICATION_FAILED, "advertised fingerprint does not match certificate")
        }
        if (!Protocol.isCompatibleVersion(info.version)) {
            throw TransferException(ErrorCode.PROTOCOL_INCOMPATIBLE, "unsupported protocol version ${info.version}")
        }
        return RegisterResult(info, observed)
    }

    /**
     * 상대의 NotchBridge 기능(FOLDER_TRANSFER_CONTRACT §1). 지문을 고정하고 짧게 기다린다.
     * 404·연결 실패·JSON 오류·다른 프로토콜 = 폴더 구조 미지원(이전 NotchBridge·LocalSend) → null.
     */
    fun capabilities(endpoint: Endpoint, pin: String, timeoutMs: Int = 3_000, call: CallHandle = CallHandle()): CapabilitiesDto? = try {
        val (resp, _) = exchangeJson(endpoint, pin, "GET", NbExtensions.PATH_CAPABILITIES, null, timeoutMs, call, connectTimeout = timeoutMs)
        if (resp.status != 200) {
            null
        } else {
            NbJson.decodeFromString(CapabilitiesDto.serializer(), resp.bodyText).takeIf { it.supportsFolders }
        }
    } catch (e: IOException) {
        NbLog.d(tag, "capabilities unavailable: ${e.message}")
        null
    } catch (e: SerializationException) {
        null
    } catch (e: IllegalArgumentException) {
        null
    }

    /** NotchBridge 확장 경로의 결과(텍스트 메시지 — v0.1.3 B11). [sent]=false면 요청이 나가지 않았다(연결 실패). */
    data class ExtensionResult(val status: Int, val body: String, val sent: Boolean)

    /**
     * 확장 경로에 JSON을 보낸다(고정 지문). 상태 코드를 그대로 돌려주고 던지지 않는다 —
     * 연결하지 못했으면 `sent=false, status=0`, 보낸 뒤 응답을 못 받았으면 `sent=true, status=0`(도착 여부를 모른다).
     */
    fun extension(endpoint: Endpoint, pin: String, method: String, path: String, json: String?, timeoutMs: Int = 15_000, call: CallHandle = CallHandle()): ExtensionResult {
        var sent = false
        return try {
            val (resp, _) = exchangeJson(endpoint, pin, method, path, json?.toByteArray(Charsets.UTF_8), timeoutMs, call, onSent = { sent = true }, connectTimeout = minOf(timeoutMs, connectTimeoutMs))
            ExtensionResult(resp.status, resp.bodyText, sent = true)
        } catch (e: TransferException) {
            ExtensionResult(0, "", sent)
        } catch (e: IOException) {
            ExtensionResult(0, "", sent)
        }
    }

    /** 프로토콜을 바꾼 연결(101 뒤) — 닫을 때까지 양쪽이 그 프로토콜의 바이트를 주고받는다. */
    class Upgraded(val input: InputStream, val output: java.io.OutputStream, private val socket: SSLSocket) {
        fun configure(idleTimeoutMs: Int) {
            socket.soTimeout = idleTimeoutMs
            socket.tcpNoDelay = true
        }
        fun close() { runCatching { socket.close() } }
    }

    /**
     * 확장 경로에 `Upgrade` 요청을 보내 연결을 넘겨받는다(v0.1.4 B2 — 같은 네트워크의 화면 흐름). 고정 지문.
     * 호스트가 101로 답하지 않거나 닿지 않으면 null.
     */
    fun upgrade(endpoint: Endpoint, pin: String, target: String, protocol: String, timeoutMs: Int = 8_000): Upgraded? {
        val socket = try { connect(endpoint, pin, CallHandle(), minOf(timeoutMs, connectTimeoutMs)).first } catch (e: TransferException) { return null }
        try {
            socket.soTimeout = timeoutMs
            val out = socket.outputStream
            out.write(("POST $target HTTP/1.1\r\nHost: ${HttpIo.hostHeader(endpoint.host, endpoint.port)}\r\nUser-Agent: $USER_AGENT\r\n" +
                "Connection: Upgrade\r\nUpgrade: $protocol\r\nContent-Length: 0\r\n\r\n").toByteArray(Charsets.UTF_8))
            out.flush()
            // 머리만 읽는다 — 그 뒤의 바이트는 화면 흐름이다(버퍼로 먼저 읽어 가면 안 된다).
            val input = socket.inputStream
            val line = StringBuilder()
            var ending = 0
            while (ending < 4) {
                val b = input.read()
                if (b < 0 || line.length > 8_192) { runCatching { socket.close() }; return null }
                line.append(b.toChar())
                ending = when {
                    (b == '\r'.code && ending % 2 == 0) || (b == '\n'.code && ending % 2 == 1) -> ending + 1
                    b == '\r'.code -> 1
                    else -> 0
                }
            }
            if (line.split(' ').getOrNull(1) != "101") { runCatching { socket.close() }; return null }
            return Upgraded(input, out, socket)
        } catch (e: IOException) {
            runCatching { socket.close() }
            return null
        }
    }

    /** 확장 경로에서 바이트를 받는다(아이콘 같은 작은 것, 최대 1MB). 200이 아니거나 닿지 않으면 null. */
    fun extensionBytes(endpoint: Endpoint, pin: String, path: String, timeoutMs: Int = 8_000): ByteArray? = try {
        val (resp, _) = exchangeJson(endpoint, pin, "GET", path, null, timeoutMs, CallHandle(), onSent = {}, connectTimeout = minOf(timeoutMs, connectTimeoutMs))
        resp.body.takeIf { resp.status == 200 && it.size <= 1 shl 20 }
    } catch (e: TransferException) {
        null
    } catch (e: IOException) {
        null
    }

    /** prepare-upload(§5-2). 응답을 최대 70초 기다린다. [onSent]는 요청을 다 보낸 뒤(승인 대기 시작) 불린다. */
    fun prepareUpload(
        endpoint: Endpoint,
        pin: String,
        request: PrepareUploadRequestDto,
        call: CallHandle,
        onSent: () -> Unit = {},
        timeoutMs: Long = Protocol.PREPARE_TIMEOUT_MS,
    ): PrepareResult {
        val body = NbJson.encodeToString(PrepareUploadRequestDto.serializer(), request).toByteArray(Charsets.UTF_8)
        val (resp, _) = exchangeJson(endpoint, pin, "POST", Protocol.PATH_PREPARE_UPLOAD, body, timeoutMs.toInt(), call, onSent)
        return when (resp.status) {
            200 -> PrepareResult.Accepted(decode(resp) { NbJson.decodeFromString(PrepareUploadResponseDto.serializer(), it) })
            204 -> PrepareResult.NothingToSend
            else -> throw httpError(resp.status, "prepare-upload")
        }
    }

    /**
     * upload(§4.4). 본문을 스트리밍하며 보낸 바이트로 진행률을 알린다. [onBodySent]는 마지막 바이트를 보낸 직후(검증 대기) 불린다.
     * 원본을 읽다 실패하면 FILE_NOT_FOUND / FILE_ACCESS_REVOKED로 바꾼다.
     */
    fun upload(
        endpoint: Endpoint,
        pin: String,
        sessionId: String,
        fileId: String,
        token: String,
        size: Long,
        open: () -> InputStream,
        call: CallHandle,
        onProgress: (Long) -> Unit = {},
        onBodySent: () -> Unit = {},
        /** 본문을 보낸 뒤 응답을 기다릴 시간(null이면 크기로 정함). 폴더의 마지막 파일은 받는 쪽이 폴더 전체를 반영한 뒤 답한다. */
        verifyWaitMs: Int? = null,
    ) {
        val target = Protocol.PATH_UPLOAD + "?" + HttpIo.encodeQuery(listOf("sessionId" to sessionId, "fileId" to fileId, "token" to token))
        val source = openSource(open)
        try {
            val (socket, _) = connect(endpoint, pin, call)
            try {
                socket.soTimeout = ioTimeoutMs
                val out = BufferedOutputStream(socket.outputStream, 64 * 1024)
                val headers = listOf(
                    "User-Agent" to USER_AGENT,
                    "Content-Type" to Protocol.BINARY_CONTENT_TYPE,
                    "Content-Length" to size.toString(),
                )
                var writeError: IOException? = null
                try {
                    HttpRequestWriter.writeHead(out, "POST", target, endpoint.host, endpoint.port, headers)
                    streamBody(source, out, size, onProgress)
                    out.flush()
                    onBodySent()
                } catch (e: SourceReadException) {
                    throw e.toTransfer()
                } catch (e: IOException) {
                    if (call.isCancelled) throw cancelled(e)
                    writeError = e
                }
                val resp = try {
                    // 수신기는 크기·SHA-256 검증과 저장(예: MediaStore 복사)을 마친 뒤에 200을 준다.
                    // 그 시간은 파일 크기에 비례하므로 일반 읽기 timeout(ioTimeoutMs)보다 길게 기다린다.
                    socket.soTimeout = verifyWaitMs ?: verifyWaitTimeoutMs(size)
                    HttpResponseParser.read(BufferedInputStream(socket.inputStream))
                } catch (e: IOException) {
                    if (call.isCancelled) throw cancelled(e)
                    throw TransferException(ErrorCode.TRANSFER_INTERRUPTED, "connection lost during upload", cause = writeError ?: e)
                }
                if (resp.status != 200) throw httpError(resp.status, "upload")
            } finally {
                call.detach()
                runCatching { socket.close() }
            }
        } finally {
            runCatching { source.close() }
        }
    }

    /**
     * cancel(§4.5). 실패해도 무시한다(최선 노력).
     * 승인 대기 중 취소라 sessionId가 아직 없으면 쿼리 없이 보낸다(수신기가 같은 송신자의 대기를 닫도록).
     */
    fun cancel(endpoint: Endpoint, pin: String, sessionId: String?) {
        try {
            val target = if (sessionId == null) Protocol.PATH_CANCEL
            else Protocol.PATH_CANCEL + "?" + HttpIo.encodeQuery(listOf("sessionId" to sessionId))
            exchangeJson(endpoint, pin, "POST", target, ByteArray(0), 5_000, CallHandle())
        } catch (e: IOException) {
            NbLog.d(tag, "cancel request failed: ${e.message}")
        }
    }

    // ---------- 내부 ----------

    private class SourceReadException(cause: Throwable) : IOException(cause) {
        fun toTransfer(): TransferException = when (cause) {
            is SecurityException -> TransferException(ErrorCode.FILE_ACCESS_REVOKED, "source access revoked", cause = cause)
            is FileNotFoundException -> TransferException(ErrorCode.FILE_NOT_FOUND, "source not found", cause = cause)
            else -> TransferException(ErrorCode.FILE_NOT_FOUND, cause?.message ?: "source read failed", cause = cause)
        }
    }

    private fun openSource(open: () -> InputStream): InputStream = try {
        open()
    } catch (e: SecurityException) {
        throw TransferException(ErrorCode.FILE_ACCESS_REVOKED, "source access revoked", cause = e)
    } catch (e: FileNotFoundException) {
        throw TransferException(ErrorCode.FILE_NOT_FOUND, "source not found", cause = e)
    } catch (e: IOException) {
        throw TransferException(ErrorCode.FILE_NOT_FOUND, "source open failed", cause = e)
    }

    private fun streamBody(source: InputStream, out: java.io.OutputStream, size: Long, onProgress: (Long) -> Unit) {
        val buf = ByteArray(64 * 1024)
        var sent = 0L
        while (sent < size) {
            val want = minOf(buf.size.toLong(), size - sent).toInt()
            val n = try {
                source.read(buf, 0, want)
            } catch (e: SecurityException) {
                throw SourceReadException(e)
            } catch (e: IOException) {
                throw SourceReadException(e)
            }
            if (n < 0) throw SourceReadException(FileNotFoundException("source ended early ($sent of $size bytes)"))
            out.write(buf, 0, n)
            sent += n
            onProgress(sent)
        }
    }

    private fun exchangeJson(
        endpoint: Endpoint,
        pin: String?,
        method: String,
        target: String,
        body: ByteArray?,
        readTimeoutMs: Int,
        call: CallHandle,
        onSent: () -> Unit = {},
        connectTimeout: Int = connectTimeoutMs,
    ): Pair<HttpResponse, String> {
        val (socket, tm) = connect(endpoint, pin, call, connectTimeout)
        try {
            socket.soTimeout = ioTimeoutMs
            val out = BufferedOutputStream(socket.outputStream)
            val headers = ArrayList<Pair<String, String>>()
            headers += "User-Agent" to USER_AGENT
            headers += "Accept" to "application/json"
            if (body != null) {
                headers += "Content-Type" to Protocol.JSON_CONTENT_TYPE
                headers += "Content-Length" to body.size.toString()
            }
            try {
                HttpRequestWriter.writeHead(out, method, target, endpoint.host, endpoint.port, headers)
                if (body != null && body.isNotEmpty()) out.write(body)
                out.flush()
            } catch (e: IOException) {
                if (call.isCancelled) throw cancelled(e)
                throw TransferException(ErrorCode.DEVICE_OFFLINE, "request failed: ${e.message}", cause = e)
            }
            onSent()
            socket.soTimeout = readTimeoutMs
            val resp = try {
                HttpResponseParser.read(BufferedInputStream(socket.inputStream))
            } catch (e: SocketTimeoutException) {
                if (call.isCancelled) throw cancelled(e)
                throw TransferException(ErrorCode.CONNECTION_REJECTED, "no response within ${readTimeoutMs / 1000}s", cause = e)
            } catch (e: IOException) {
                if (call.isCancelled) throw cancelled(e)
                throw TransferException(ErrorCode.TRANSFER_INTERRUPTED, "connection lost: ${e.message}", cause = e)
            }
            return resp to (tm.observedFingerprint ?: "")
        } finally {
            call.detach()
            runCatching { socket.close() }
        }
    }

    private fun connect(endpoint: Endpoint, pin: String?, call: CallHandle, connectTimeout: Int = connectTimeoutMs): Pair<SSLSocket, PinningTrustManager> {
        if (call.isCancelled) throw TransferException(ErrorCode.TRANSFER_CANCELLED, "cancelled")
        val tm = PinningTrustManager(pin)
        val ctx = TlsContexts.clientContext(identity, tm)
        val socket = ctx.socketFactory.createSocket() as SSLSocket
        call.attach(socket)
        try {
            socket.enabledProtocols = TlsContexts.restrictProtocols(socket.supportedProtocols)
            socket.connect(InetSocketAddress(endpoint.host, endpoint.port), connectTimeout)
            socket.soTimeout = connectTimeout * 2
            socket.startHandshake()
            return socket to tm
        } catch (e: Exception) {
            call.detach()
            runCatching { socket.close() }
            throw mapConnectError(e, tm, call)
        }
    }

    private fun mapConnectError(e: Exception, tm: PinningTrustManager, call: CallHandle): TransferException {
        if (call.isCancelled) return cancelled(e)
        return when {
            tm.pinMismatch -> TransferException(ErrorCode.TLS_VERIFICATION_FAILED, "server certificate does not match the trusted fingerprint", cause = e)
            e is TransferException -> e
            e is UnknownHostException -> TransferException(ErrorCode.DEVICE_NOT_FOUND, "unknown host", cause = e)
            e is NoRouteToHostException -> TransferException(ErrorCode.NETWORK_UNREACHABLE, "no route to host", cause = e)
            e is ConnectException && (e.message ?: "").contains("unreachable", ignoreCase = true) ->
                TransferException(ErrorCode.NETWORK_UNREACHABLE, e.message ?: "network unreachable", cause = e)
            e is ConnectException -> TransferException(ErrorCode.DEVICE_OFFLINE, "connection refused", cause = e)
            e is SocketTimeoutException -> TransferException(ErrorCode.DEVICE_OFFLINE, "connection timed out", cause = e)
            e is SSLException -> TransferException(ErrorCode.TLS_VERIFICATION_FAILED, "TLS handshake failed: ${e.message}", cause = e)
            e is IOException -> TransferException(ErrorCode.DEVICE_OFFLINE, e.message ?: "connection failed", cause = e)
            else -> TransferException(ErrorCode.DEVICE_OFFLINE, e.message ?: "connection failed", cause = e)
        }
    }

    private fun cancelled(e: Throwable) = TransferException(ErrorCode.TRANSFER_CANCELLED, "cancelled", cause = e)

    private fun <T> decode(resp: HttpResponse, block: (String) -> T): T = try {
        block(resp.bodyText)
    } catch (e: SerializationException) {
        throw TransferException(ErrorCode.PROTOCOL_INCOMPATIBLE, "unexpected response body", resp.status, e)
    } catch (e: IllegalArgumentException) {
        throw TransferException(ErrorCode.PROTOCOL_INCOMPATIBLE, "unexpected response body", resp.status, e)
    }

    companion object {
        const val USER_AGENT = "NotchBridge-Android/0.1.4"
        private const val VERIFY_WAIT_FLOOR_MS = 120_000L
        private const val VERIFY_WAIT_BYTES_PER_SEC = 20L * 1024 * 1024

        /** upload 본문을 다 보낸 뒤 수신기의 검증·저장 완료(200)를 기다릴 시간: max(120초, size ÷ 20MB/s). */
        fun verifyWaitTimeoutMs(size: Long): Int {
            val scaled = (size.coerceAtLeast(0) / VERIFY_WAIT_BYTES_PER_SEC + 1) * 1000
            return maxOf(VERIFY_WAIT_FLOOR_MS, scaled).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        }

        private const val FOLDER_COMMIT_MS_PER_FILE = 50L

        /**
         * 폴더의 마지막 파일을 보낸 뒤 기다릴 시간: 받는 쪽(Android)은 그때 폴더 전체를 MediaStore로 옮기고 답한다.
         * max(120초, 전체 크기 ÷ 20MB/s + 파일당 50ms).
         */
        fun folderCommitWaitMs(totalBytes: Long, fileCount: Int): Int {
            val base = verifyWaitTimeoutMs(totalBytes).toLong()
            return (base + fileCount.coerceAtLeast(0) * FOLDER_COMMIT_MS_PER_FILE).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        }

        /** HTTP 상태 → §7 오류 코드. */
        fun codeForStatus(status: Int): ErrorCode = when (status) {
            401, 403, 409, 429 -> ErrorCode.CONNECTION_REJECTED
            422 -> ErrorCode.CHECKSUM_MISMATCH
            500, 507 -> ErrorCode.STORAGE_INSUFFICIENT
            400, 404, 405 -> ErrorCode.PROTOCOL_INCOMPATIBLE
            else -> ErrorCode.TRANSFER_INTERRUPTED
        }

        fun httpError(status: Int, what: String) =
            TransferException(codeForStatus(status), "$what failed with HTTP $status", status)
    }
}
