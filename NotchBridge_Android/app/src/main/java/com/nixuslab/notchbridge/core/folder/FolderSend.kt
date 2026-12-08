package com.nixuslab.notchbridge.core.folder

import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.protocol.FolderEntryDto
import com.nixuslab.notchbridge.core.protocol.FolderManifestDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions

/**
 * 보낼 폴더 구조(보내는 쪽). [paths]는 파일 id → 상대 경로(NFC, 첫 구성 요소가 루트).
 * manifest는 보낼 때마다 실제로 보낼 파일(해시·실제 크기가 끝난 것)로 만든다 — 해시 단계에서 빠진 파일은 manifest에도 없다.
 */
class FolderPlan(
    val batchId: String,
    val paths: Map<String, String>,
    val emptyDirs: List<String> = emptyList(),
) {
    fun contains(fileId: String): Boolean = fileId in paths

    /** [files] 중 이 폴더에 속하고 해시가 끝난 파일만으로 manifest를 만든다. 파일이 하나도 없으면 null. */
    fun manifestFor(files: List<OutgoingFile>, includeDirs: Boolean): FolderManifestDto? {
        val entries = ArrayList<FolderEntryDto>()
        val roots = LinkedHashSet<String>()
        var total = 0L
        for (f in files) {
            val path = paths[f.id] ?: continue
            val sha = f.sha256 ?: continue
            if (f.size < 0) continue
            entries += FolderEntryDto(id = f.id, type = NbExtensions.ENTRY_FILE, relativePath = path, size = f.size, modified = f.source.modified, sha256 = sha)
            roots += path.substringBefore('/')
            total += f.size
        }
        if (entries.isEmpty()) return null
        if (includeDirs) {
            emptyDirs.forEachIndexed { i, d ->
                entries += FolderEntryDto(id = "d$i", type = NbExtensions.ENTRY_DIR, relativePath = d)
                roots += d.substringBefore('/')
            }
        }
        return FolderManifestDto(manifestVersion = 1, batchId = batchId, roots = roots.toList(), entries = entries, totalBytes = total)
    }
}

/**
 * 폴더 트리 탐색(플랫폼 무관 — Android는 DocumentsContract, 시험은 메모리 트리). §3-4:
 * - 탐색은 [list]가 주는 자식만 따라간다(트리 밖으로 나가지 않음). 링크를 알아볼 수 없는 제공자도 깊이·경로 길이 상한에서 멈춘다.
 * - 경로 규칙에 어긋나는 이름, 대소문자만 다른 중복은 건너뛰고 [Result.skipped]로, 읽을 수 없는 항목은 [Result.unreadable]로 센다.
 * - 파일이 [maxFiles]를 넘으면 [Result.tooMany](보내지 않음).
 */
class FolderWalker<H>(
    private val list: (H) -> List<Entry<H>>,
    private val maxFiles: Int = FolderPaths.MAX_FILES,
    private val maxNodes: Int = FolderPaths.MAX_FILES * 10,
) {
    data class Entry<H>(
        val name: String,
        val isDirectory: Boolean,
        val handle: H,
        val size: Long = -1,
        val mimeType: String? = null,
        val modifiedMillis: Long? = null,
        val readable: Boolean = true,
    )

    data class Walked<H>(val relativePath: String, val name: String, val entry: Entry<H>)

    data class Result<H>(
        val root: String,
        val files: List<Walked<H>>,
        val emptyDirs: List<String>,
        val skipped: Int,
        val unreadable: Int,
        val tooMany: Boolean,
        val cancelled: Boolean = false,
    ) {
        val totalBytes: Long get() = files.sumOf { it.entry.size.coerceAtLeast(0) }
    }

    fun walk(rootName: String, root: H, isCancelled: () -> Boolean = { false }): Result<H> {
        val files = ArrayList<Walked<H>>()
        val emptyDirs = ArrayList<String>()
        val seen = HashSet<String>()
        var skipped = 0
        var unreadable = 0
        var nodes = 0
        val stack = ArrayDeque<Pair<H, String>>()
        stack.addLast(root to rootName)
        seen += FolderPaths.fold(rootName)
        while (stack.isNotEmpty()) {
            if (isCancelled()) return Result(rootName, files, emptyDirs, skipped, unreadable, tooMany = false, cancelled = true)
            val (dir, prefix) = stack.removeLast()
            val children = try {
                list(dir)
            } catch (e: Exception) {
                unreadable++
                continue
            }
            if (children.isEmpty() && prefix != rootName) emptyDirs += prefix
            for (c in children.sortedBy { it.name }) {
                if (++nodes > maxNodes) return Result(rootName, files, emptyDirs, skipped, unreadable, tooMany = true)
                val name = FolderPaths.nfc(c.name)
                // Finder 메타데이터 — 사용자 데이터가 아니라 보내지 않는다(건너뜀 수에도 넣지 않음, 계약 §3.4).
                if (!c.isDirectory && name == ".DS_Store") continue
                val check = FolderPaths.check("$prefix/$name")
                if (check !is FolderPaths.Check.Ok || !seen.add(FolderPaths.fold(check.path))) {
                    skipped++
                    continue
                }
                if (c.isDirectory) {
                    stack.addLast(c.handle to check.path)
                } else if (!c.readable) {
                    unreadable++
                } else {
                    files += Walked(check.path, name, c)
                    if (files.size > maxFiles) return Result(rootName, files, emptyDirs, skipped, unreadable, tooMany = true)
                }
            }
        }
        return Result(rootName, files, emptyDirs, skipped, unreadable, tooMany = false)
    }
}
