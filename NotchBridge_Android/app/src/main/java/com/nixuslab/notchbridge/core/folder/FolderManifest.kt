package com.nixuslab.notchbridge.core.folder

import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.FolderManifestDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import com.nixuslab.notchbridge.core.util.Hashing

/** 검사를 마친 폴더 파일 하나의 위치: 루트 · 하위 폴더들 · 파일 이름(모두 NFC). */
data class FolderFilePath(val relativePath: String, val root: String, val dirs: List<String>, val name: String)

/** 승인 창·알림에 보일 폴더 요약("폴더 X · 파일 N개 · 크기"). */
data class FolderSummary(val root: String, val fileCount: Int, val totalBytes: Long)

/**
 * 받는 쪽에서 검사를 통과한 manifest. [files]의 키는 `files` 맵의 id, 순서는 manifest 순서.
 * [batchId]는 보낸 쪽 값 그대로 — 기록·로그에만 쓰고 경로·파일 이름에는 쓰지 않는다.
 */
data class ValidatedFolder(
    val batchId: String?,
    val roots: List<String>,
    val files: LinkedHashMap<String, FolderFilePath>,
    val dirs: List<String>,
    val totalBytes: Long,
    val sizes: Map<String, Long>,
) {
    fun summaries(): List<FolderSummary> = roots.map { root ->
        val mine = files.filterValues { it.root == root }.keys
        FolderSummary(root, mine.size, mine.sumOf { sizes[it] ?: 0L })
    }.filter { it.fileCount > 0 }
}

/** manifest 전체 검사(§2·§3). 받는 쪽은 승인 창을 띄우기 전에 부르고, 하나라도 어기면 전체를 거절한다. */
object FolderManifest {
    sealed class Result {
        data class Ok(val folder: ValidatedFolder) : Result()
        data class Invalid(val reason: String) : Result()
    }

    fun validate(m: FolderManifestDto, files: Map<String, FileDto>, maxFiles: Int = FolderPaths.MAX_FILES): Result {
        if (m.manifestVersion != 1) return Result.Invalid("unsupported manifestVersion ${m.manifestVersion}")
        if (m.roots.isEmpty()) return Result.Invalid("no roots")
        val roots = ArrayList<String>()
        val rootKeys = HashSet<String>()
        for (r in m.roots) {
            val c = FolderPaths.check(r)
            if (c !is FolderPaths.Check.Ok || c.components.size != 1) {
                return Result.Invalid("invalid root: ${(c as? FolderPaths.Check.Invalid)?.reason ?: "not a single component"}")
            }
            if (!rootKeys.add(FolderPaths.fold(c.path))) return Result.Invalid("root-case-duplicate")
            roots += c.path
        }
        val fileEntries = m.entries.count { it.type == NbExtensions.ENTRY_FILE }
        if (fileEntries > maxFiles) return Result.Invalid("too many files ($fileEntries > $maxFiles)")
        if (m.entries.size > maxFiles * 2) return Result.Invalid("too many entries")

        val out = LinkedHashMap<String, FolderFilePath>()
        val sizes = HashMap<String, Long>()
        val filePaths = ArrayList<String>()
        val dirPaths = ArrayList<String>()
        var total = 0L
        for ((index, e) in m.entries.withIndex()) {
            val where = e.id ?: "#$index"
            val c = FolderPaths.check(e.relativePath)
            if (c is FolderPaths.Check.Invalid) return Result.Invalid("${c.reason} ($where)")
            val ok = c as FolderPaths.Check.Ok
            if (ok.components[0] !in roots) return Result.Invalid("unknown root ($where)")
            when (e.type) {
                NbExtensions.ENTRY_FILE -> {
                    val id = e.id ?: return Result.Invalid("file entry without id (#$index)")
                    val f = files[id] ?: return Result.Invalid("file id not in files ($id)")
                    if (id in out) return Result.Invalid("duplicate file id ($id)")
                    if (ok.components.size < 2) return Result.Invalid("file-is-root ($id)")
                    val size = e.size ?: return Result.Invalid("size missing ($id)")
                    if (size != f.size || size < 0) return Result.Invalid("size mismatch ($id)")
                    val sha = e.sha256?.trim()?.takeIf { it.isNotEmpty() }
                    if (sha != null) {
                        val declared = f.sha256?.trim()
                        if (!Hashing.isSha256Hex(sha) || declared == null || !declared.equals(sha, ignoreCase = true)) {
                            return Result.Invalid("sha256 mismatch ($id)")
                        }
                    }
                    val name = ok.components.last()
                    if (FolderPaths.nfc(f.fileName) != name) return Result.Invalid("fileName mismatch ($id)")
                    total = try {
                        Math.addExact(total, size)
                    } catch (x: ArithmeticException) {
                        return Result.Invalid("totalBytes overflow")
                    }
                    out[id] = FolderFilePath(ok.path, ok.components[0], ok.components.subList(1, ok.components.size - 1).toList(), name)
                    sizes[id] = size
                    filePaths += ok.path
                }
                NbExtensions.ENTRY_DIR -> {
                    if (e.id != null && files.containsKey(e.id)) return Result.Invalid("dir entry listed in files ($where)")
                    dirPaths += ok.path
                }
                else -> return Result.Invalid("invalid entry type ($where)")
            }
        }
        FolderPaths.collisionReason(filePaths, dirPaths)?.let { return Result.Invalid(it) }
        if (m.totalBytes != total) return Result.Invalid("totalBytes mismatch")
        return Result.Ok(ValidatedFolder(m.batchId, roots, out, dirPaths, total, sizes))
    }
}
