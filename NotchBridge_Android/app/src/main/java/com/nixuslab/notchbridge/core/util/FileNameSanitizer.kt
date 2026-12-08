package com.nixuslab.notchbridge.core.util

/**
 * §4.3: 받은 `fileName`은 그대로 쓰지 않는다. 경로 구분자(`/`, `\`)와 `..`, 제어 문자를 지우고
 * UTF-8 255바이트로 자르며, 비면 `file`.
 */
object FileNameSanitizer {
    const val MAX_BYTES = 255
    const val FALLBACK = "file"

    fun sanitize(raw: String?): String {
        if (raw == null) return FALLBACK
        val sb = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val cp = raw.codePointAt(i)
            if (!isControl(cp) && cp != '/'.code && cp != '\\'.code) sb.appendCodePoint(cp)
            i += Character.charCount(cp)
        }
        var name = sb.toString()
        while (name.contains("..")) name = name.replace("..", "")
        name = name.trim()
        if (name.isEmpty() || name.all { it == '.' }) return FALLBACK
        name = truncateKeepingExtension(name, MAX_BYTES)
        return if (name.isEmpty() || name.all { it == '.' }) FALLBACK else name
    }

    private fun isControl(cp: Int): Boolean = cp < 0x20 || cp == 0x7F || cp in 0x80..0x9F

    private fun utf8Len(s: String): Int = s.toByteArray(Charsets.UTF_8).size

    /** 코드 포인트를 쪼개지 않고 maxBytes 이하로 자른다. 짧은 확장자(≤16바이트)는 가능하면 보존한다. */
    fun truncateKeepingExtension(name: String, maxBytes: Int): String {
        if (utf8Len(name) <= maxBytes) return name
        val dot = name.lastIndexOf('.')
        if (dot > 0) {
            val ext = name.substring(dot)
            val extLen = utf8Len(ext)
            if (extLen <= 16 && extLen < maxBytes) {
                val base = truncateUtf8(name.substring(0, dot), maxBytes - extLen)
                if (base.isNotEmpty()) return base + ext
            }
        }
        return truncateUtf8(name, maxBytes)
    }

    fun truncateUtf8(s: String, maxBytes: Int): String {
        val sb = StringBuilder()
        var bytes = 0
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            val len = when {
                cp < 0x80 -> 1
                cp < 0x800 -> 2
                cp < 0x10000 -> 3
                else -> 4
            }
            if (bytes + len > maxBytes) break
            sb.appendCodePoint(cp)
            bytes += len
            i += Character.charCount(cp)
        }
        return sb.toString()
    }
}
