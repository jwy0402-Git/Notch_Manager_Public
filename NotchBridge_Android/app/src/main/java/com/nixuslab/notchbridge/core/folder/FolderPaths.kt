package com.nixuslab.notchbridge.core.folder

import java.text.Normalizer
import java.util.Locale

/**
 * 폴더 상대 경로 규칙(FOLDER_TRANSFER_CONTRACT.md §3). 실행 가능한 정답은 `NotchBridge_Shared/contracts/folder_paths.json`.
 * NFC로 정규화한 뒤 판정하고, 구분자는 `/`만. 거부 이유 문자열은 벡터의 reason과 같다.
 */
object FolderPaths {
    const val MAX_COMPONENT_UTF8 = 255
    const val MAX_DEPTH = 64
    const val MAX_PATH_UTF8 = 1024
    const val MAX_FILES = 10_000

    private const val FORBIDDEN = "<>\"|?*"
    private val RESERVED: Set<String> = buildSet {
        addAll(listOf("CON", "PRN", "AUX", "NUL"))
        for (i in 1..9) {
            add("COM$i")
            add("LPT$i")
        }
    }

    sealed class Check {
        /** [path]는 NFC, [components]는 `/`로 나눈 구성 요소. */
        data class Ok(val path: String, val components: List<String>) : Check()
        data class Invalid(val reason: String) : Check()
    }

    fun nfc(s: String): String = Normalizer.normalize(s, Normalizer.Form.NFC)

    /** 대소문자 무시 비교 키(NFC 뒤). */
    fun fold(nfcPath: String): String = nfcPath.lowercase(Locale.ROOT)

    fun utf8Len(s: String): Int = s.toByteArray(Charsets.UTF_8).size

    fun check(raw: String): Check {
        val p = nfc(raw)
        if (p.isEmpty()) return Check.Invalid("empty")
        if (p.startsWith("/")) return Check.Invalid("absolute")
        if (p.endsWith("/")) return Check.Invalid("trailing-slash")
        charReason(p)?.let { return Check.Invalid(it) }
        val parts = p.split('/')
        for (c in parts) componentReason(c)?.let { return Check.Invalid(it) }
        if (parts.size > MAX_DEPTH) return Check.Invalid("too-deep")
        if (utf8Len(p) > MAX_PATH_UTF8) return Check.Invalid("path-too-long")
        return Check.Ok(p, parts)
    }

    private fun charReason(p: String): String? {
        var i = 0
        while (i < p.length) {
            val cp = p.codePointAt(i)
            when {
                cp == '\\'.code -> return "backslash"
                cp == ':'.code -> return "colon"
                cp < 0x80 && FORBIDDEN.indexOf(cp.toChar()) >= 0 -> return "forbidden-char"
                cp < 0x20 || cp == 0x7F -> return "control-char"
            }
            i += Character.charCount(cp)
        }
        return null
    }

    private fun componentReason(c: String): String? = when {
        c.isEmpty() -> "empty-component"
        c == ".." -> "dot-dot"
        c == "." -> "dot"
        c.endsWith(".") || c.endsWith(" ") -> "trailing-dot-or-space"
        c.substringBefore('.').uppercase(Locale.ROOT) in RESERVED -> "reserved-name"
        utf8Len(c) > MAX_COMPONENT_UTF8 -> "component-too-long"
        else -> null
    }

    /**
     * 한 manifest의 경로들(파일 + 폴더 항목) 사이 충돌(§3-3). 문제없으면 null.
     * 순서: 같은 경로(NFC·대소문자 무시) → 파일이 다른 항목의 상위 폴더 → 대소문자만 다른 루트.
     */
    fun collisionReason(files: List<String>, dirs: List<String> = emptyList()): String? {
        val all = files + dirs
        val byKey = HashMap<String, String>(all.size * 2)
        val rawByNfc = HashMap<String, String>(all.size * 2)
        for (raw in all) {
            val n = nfc(raw)
            val prev = byKey.putIfAbsent(fold(n), n)
            if (prev != null) {
                return when {
                    prev != n -> "case-insensitive-duplicate"
                    rawByNfc[n] != raw -> "nfc-duplicate"
                    else -> "duplicate"
                }
            }
            rawByNfc[n] = raw
        }
        val fileKeys = files.mapTo(HashSet(files.size * 2)) { fold(nfc(it)) }
        for (raw in all) {
            val key = fold(nfc(raw))
            var i = key.indexOf('/')
            while (i >= 0) {
                if (key.substring(0, i) in fileKeys) return "file-is-parent"
                i = key.indexOf('/', i + 1)
            }
        }
        val roots = HashMap<String, String>()
        for (raw in all) {
            val first = nfc(raw).substringBefore('/')
            val prev = roots.putIfAbsent(fold(first), first)
            if (prev != null && prev != first) return "root-case-duplicate"
        }
        return null
    }

    /**
     * 보낼 때 고른 폴더의 표시 이름을 루트 이름으로 쓸 수 있게 고친다(루트는 이름표일 뿐이므로 거부하지 않고 다듬는다).
     * 금지 문자는 `_`, 끝의 점·공백은 지우고, 예약 이름은 앞에 `_`, 255바이트로 자른다. 비면 "folder".
     */
    fun safeRootName(display: String?): String {
        val sb = StringBuilder()
        val src = nfc(display ?: "")
        var i = 0
        while (i < src.length) {
            val cp = src.codePointAt(i)
            val bad = cp == '/'.code || cp == '\\'.code || cp == ':'.code || cp < 0x20 || cp == 0x7F ||
                (cp < 0x80 && FORBIDDEN.indexOf(cp.toChar()) >= 0)
            if (bad) sb.append('_') else sb.appendCodePoint(cp)
            i += Character.charCount(cp)
        }
        var name = sb.toString().trimEnd('.', ' ').trimStart()
        if (name.substringBefore('.').uppercase(Locale.ROOT) in RESERVED) name = "_$name"
        name = com.nixuslab.notchbridge.core.util.FileNameSanitizer.truncateUtf8(name, MAX_COMPONENT_UTF8).trimEnd('.', ' ')
        if (name.isEmpty() || name == "." || name == "..") name = "folder"
        return if (check(name) is Check.Ok) name else "folder"
    }
}
