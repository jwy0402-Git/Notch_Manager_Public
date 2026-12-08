package com.nixuslab.notchbridge.core.http

import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.URLDecoder
import java.net.URLEncoder

/** 요청 형식 오류(400으로 응답할 것). */
class HttpParseException(message: String) : IOException(message)

class HttpHeaders(entries: List<Pair<String, String>>) {
    private val map: Map<String, List<String>> =
        entries.groupBy({ it.first.lowercase() }, { it.second })

    operator fun get(name: String): String? = map[name.lowercase()]?.firstOrNull()
    fun contains(name: String): Boolean = map.containsKey(name.lowercase())
}

class HttpRequest(
    val method: String,
    val path: String,
    val query: Map<String, String>,
    val headers: HttpHeaders,
    /** 본문 스트림(Content-Length 또는 chunked 경계까지만 읽는다). */
    val body: InputStream,
    val contentLength: Long?,
    val chunked: Boolean,
)

class HttpResponse(val status: Int, val headers: HttpHeaders, val body: ByteArray) {
    val bodyText: String get() = body.toString(Charsets.UTF_8)
}

object HttpIo {
    const val MAX_LINE = 8 * 1024
    const val MAX_HEADERS = 100
    const val MAX_HEADER_BYTES = 32 * 1024

    /** CRLF(또는 LF)까지 한 줄을 읽는다. 시작부터 EOF면 null. */
    fun readLine(input: InputStream, maxBytes: Int = MAX_LINE): String? {
        val buf = ByteArrayOutputStream(128)
        while (true) {
            val b = input.read()
            if (b < 0) {
                if (buf.size() == 0) return null
                throw EOFException("unexpected end of stream in line")
            }
            if (b == '\n'.code) break
            if (buf.size() >= maxBytes) throw HttpParseException("line too long")
            buf.write(b)
        }
        val bytes = buf.toByteArray()
        val len = if (bytes.isNotEmpty() && bytes.last() == '\r'.code.toByte()) bytes.size - 1 else bytes.size
        return String(bytes, 0, len, Charsets.ISO_8859_1)
    }

    fun readHeaders(input: InputStream): HttpHeaders {
        val entries = ArrayList<Pair<String, String>>()
        var total = 0
        while (true) {
            val line = readLine(input) ?: throw EOFException("unexpected end of headers")
            if (line.isEmpty()) break
            total += line.length
            if (entries.size >= MAX_HEADERS || total > MAX_HEADER_BYTES) throw HttpParseException("headers too large")
            val colon = line.indexOf(':')
            if (colon <= 0) throw HttpParseException("malformed header")
            entries += line.substring(0, colon).trim() to line.substring(colon + 1).trim()
        }
        return HttpHeaders(entries)
    }

    fun parseQuery(raw: String?): Map<String, String> {
        if (raw.isNullOrEmpty()) return emptyMap()
        val out = LinkedHashMap<String, String>()
        for (part in raw.split('&')) {
            if (part.isEmpty()) continue
            val eq = part.indexOf('=')
            val k = if (eq < 0) part else part.substring(0, eq)
            val v = if (eq < 0) "" else part.substring(eq + 1)
            try {
                out[URLDecoder.decode(k, "UTF-8")] = URLDecoder.decode(v, "UTF-8")
            } catch (e: IllegalArgumentException) {
                throw HttpParseException("bad query encoding")
            }
        }
        return out
    }

    fun encodeQuery(params: List<Pair<String, String>>): String =
        params.joinToString("&") { (k, v) -> URLEncoder.encode(k, "UTF-8") + "=" + URLEncoder.encode(v, "UTF-8") }

    fun hostHeader(host: String, port: Int): String = if (host.contains(':')) "[$host]:$port" else "$host:$port"

    /** Content-Length 또는 chunked 규칙에 맞는 본문 스트림을 만든다. */
    fun bodyStream(input: InputStream, headers: HttpHeaders): Triple<InputStream, Long?, Boolean> {
        val te = headers["transfer-encoding"]
        if (te != null && te.lowercase().contains("chunked")) return Triple(ChunkedInputStream(input), null, true)
        val clRaw = headers["content-length"] ?: return Triple(FixedLengthInputStream(input, 0), null, false)
        val cl = clRaw.trim().toLongOrNull()
        if (cl == null || cl < 0) throw HttpParseException("bad content-length")
        return Triple(FixedLengthInputStream(input, cl), cl, false)
    }

    fun readAll(input: InputStream, max: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (out.size() + n > max) throw HttpParseException("body too large")
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }
}

object HttpRequestParser {
    /** 요청 줄과 헤더를 읽는다. 연결이 요청 없이 닫히면 null. */
    fun parse(input: InputStream): HttpRequest? {
        val line = HttpIo.readLine(input) ?: return null
        val parts = line.split(' ')
        if (parts.size != 3 || !parts[2].startsWith("HTTP/1.")) throw HttpParseException("bad request line")
        val method = parts[0].uppercase()
        val target = parts[1]
        val q = target.indexOf('?')
        val path = if (q < 0) target else target.substring(0, q)
        val query = HttpIo.parseQuery(if (q < 0) null else target.substring(q + 1))
        val headers = HttpIo.readHeaders(input)
        val (body, length, chunked) = HttpIo.bodyStream(input, headers)
        return HttpRequest(method, path, query, headers, body, length, chunked)
    }
}

object HttpResponseWriter {
    private val REASONS = mapOf(
        100 to "Continue", 200 to "OK", 204 to "No Content", 400 to "Bad Request", 401 to "Unauthorized",
        403 to "Forbidden", 404 to "Not Found", 405 to "Method Not Allowed", 409 to "Conflict",
        413 to "Payload Too Large", 422 to "Unprocessable Entity", 429 to "Too Many Requests",
        500 to "Internal Server Error", 503 to "Service Unavailable",
    )

    fun reason(status: Int): String = REASONS[status] ?: "Status"

    fun write(out: OutputStream, status: Int, body: ByteArray? = null, contentType: String? = null) {
        val sb = StringBuilder()
        sb.append("HTTP/1.1 ").append(status).append(' ').append(reason(status)).append("\r\n")
        if (status != 204) {
            val len = body?.size ?: 0
            if (len > 0 && contentType != null) sb.append("Content-Type: ").append(contentType).append("\r\n")
            sb.append("Content-Length: ").append(len).append("\r\n")
        }
        sb.append("Connection: close\r\n\r\n")
        out.write(sb.toString().toByteArray(Charsets.ISO_8859_1))
        if (status != 204 && body != null && body.isNotEmpty()) out.write(body)
        out.flush()
    }

    /** 본문을 따로 스트리밍할 때의 머리(Content-Length 고정). */
    fun writeHead(out: OutputStream, status: Int, contentType: String, length: Long) {
        val head = "HTTP/1.1 $status ${reason(status)}\r\nContent-Type: $contentType\r\nContent-Length: $length\r\nConnection: close\r\n\r\n"
        out.write(head.toByteArray(Charsets.ISO_8859_1))
    }

    fun writeContinue(out: OutputStream) {
        out.write("HTTP/1.1 100 Continue\r\n\r\n".toByteArray(Charsets.ISO_8859_1))
        out.flush()
    }
}

object HttpRequestWriter {
    fun writeHead(out: OutputStream, method: String, target: String, host: String, port: Int, headers: List<Pair<String, String>>) {
        val sb = StringBuilder()
        sb.append(method).append(' ').append(target).append(" HTTP/1.1\r\n")
        sb.append("Host: ").append(HttpIo.hostHeader(host, port)).append("\r\n")
        for ((k, v) in headers) sb.append(k).append(": ").append(v).append("\r\n")
        sb.append("Connection: close\r\n\r\n")
        out.write(sb.toString().toByteArray(Charsets.UTF_8))
    }
}

object HttpResponseParser {
    const val MAX_BODY = 4 * 1024 * 1024

    fun read(input: InputStream, maxBody: Int = MAX_BODY): HttpResponse {
        while (true) {
            val line = HttpIo.readLine(input) ?: throw EOFException("connection closed before response")
            val parts = line.split(' ', limit = 3)
            if (parts.size < 2 || !parts[0].startsWith("HTTP/1.")) throw HttpParseException("bad status line")
            val status = parts[1].toIntOrNull() ?: throw HttpParseException("bad status code")
            val headers = HttpIo.readHeaders(input)
            if (status in 100..199) continue // 100 Continue 등 중간 응답은 건너뛴다.
            if (status == 204 || status == 304) return HttpResponse(status, headers, ByteArray(0))
            val te = headers["transfer-encoding"]
            val body = when {
                te != null && te.lowercase().contains("chunked") -> HttpIo.readAll(ChunkedInputStream(input), maxBody)
                headers["content-length"] != null -> {
                    val cl = headers["content-length"]!!.trim().toLongOrNull() ?: throw HttpParseException("bad content-length")
                    if (cl > maxBody) throw HttpParseException("response too large")
                    HttpIo.readAll(FixedLengthInputStream(input, cl), maxBody)
                }
                else -> HttpIo.readAll(input, maxBody) // Connection: close까지
            }
            return HttpResponse(status, headers, body)
        }
    }
}

/** 정확히 length 바이트까지만 읽는다. 그 전에 끊기면 EOFException. */
class FixedLengthInputStream(private val input: InputStream, length: Long) : InputStream() {
    private var remaining = length

    override fun read(): Int {
        if (remaining <= 0) return -1
        val b = input.read()
        if (b < 0) throw EOFException("unexpected end of body ($remaining bytes missing)")
        remaining--
        return b
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (remaining <= 0) return -1
        if (len == 0) return 0
        val n = input.read(b, off, minOf(len.toLong(), remaining).toInt())
        if (n < 0) throw EOFException("unexpected end of body ($remaining bytes missing)")
        remaining -= n
        return n
    }

    override fun available(): Int = minOf(input.available().toLong(), remaining).toInt()
}

/** HTTP/1.1 chunked 본문 디코더. */
class ChunkedInputStream(private val input: InputStream) : InputStream() {
    private var chunkRemaining = 0L
    private var finished = false
    private var started = false

    private fun nextChunk() {
        if (started) {
            val crlf = HttpIo.readLine(input) ?: throw EOFException("unexpected end of chunked body")
            if (crlf.isNotEmpty()) throw HttpParseException("missing CRLF after chunk")
        }
        started = true
        val sizeLine = HttpIo.readLine(input) ?: throw EOFException("unexpected end of chunked body")
        val sizeHex = sizeLine.substringBefore(';').trim()
        val size = sizeHex.toLongOrNull(16)
        if (size == null || size < 0) throw HttpParseException("bad chunk size")
        if (size == 0L) {
            // trailer 헤더를 빈 줄까지 버린다.
            while (true) {
                val t = HttpIo.readLine(input) ?: break
                if (t.isEmpty()) break
            }
            finished = true
        }
        chunkRemaining = size
    }

    override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n < 0) -1 else one[0].toInt() and 0xFF
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (finished) return -1
        if (len == 0) return 0
        if (chunkRemaining == 0L) {
            nextChunk()
            if (finished) return -1
        }
        val n = input.read(b, off, minOf(len.toLong(), chunkRemaining).toInt())
        if (n < 0) throw EOFException("unexpected end of chunk")
        chunkRemaining -= n
        return n
    }
}
