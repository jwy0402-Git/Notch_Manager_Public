package com.nixuslab.notchbridge.core.util

import java.io.File
import java.io.InputStream
import java.security.MessageDigest
import java.security.cert.X509Certificate

object Hashing {
    private val HEX = "0123456789abcdef".toCharArray()
    private val SHA256_HEX = Regex("^[0-9a-fA-F]{64}$")

    fun newSha256(): MessageDigest = MessageDigest.getInstance("SHA-256")

    fun hex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = HEX[v ushr 4]
            out[i * 2 + 1] = HEX[v and 0x0F]
        }
        return String(out)
    }

    /** 소문자 hex SHA-256. */
    fun sha256Hex(bytes: ByteArray): String = hex(newSha256().digest(bytes))

    data class StreamHash(val sha256: String, val size: Long)

    /** 스트림 전체를 읽어 소문자 hex SHA-256과 실제 바이트 수를 낸다(메모리에 모으지 않는다). */
    fun sha256Hex(input: InputStream, bufferSize: Int = 64 * 1024, onProgress: (Long) -> Unit = {}): StreamHash {
        val md = newSha256()
        val buf = ByteArray(bufferSize)
        var total = 0L
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            md.update(buf, 0, n)
            total += n
            onProgress(total)
        }
        return StreamHash(hex(md.digest()), total)
    }

    fun sha256Hex(file: File): StreamHash = file.inputStream().use { sha256Hex(it) }

    /** 지문 = SHA-256(인증서 DER)의 대문자 hex 64자. */
    fun fingerprint(cert: X509Certificate): String = sha256Hex(cert.encoded).uppercase()

    fun fingerprintEquals(a: String?, b: String?): Boolean =
        a != null && b != null && a.equals(b, ignoreCase = true)

    /** 화면에 보여 줄 지문 앞 8자(대문자). */
    fun shortCode(fingerprint: String): String = fingerprint.take(8).uppercase()

    fun isSha256Hex(value: String): Boolean = SHA256_HEX.matches(value)
}
