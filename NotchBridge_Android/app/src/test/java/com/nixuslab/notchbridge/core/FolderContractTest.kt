package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.folder.FolderManifest
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.folder.FolderWalker
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.FolderEntryDto
import com.nixuslab.notchbridge.core.protocol.FolderManifestDto
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.HistoryStore
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.ui.HistoryGroup
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.text.Normalizer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** v0.1.3 B4 폴더 계약(FOLDER_TRANSFER_CONTRACT.md): 공통 경로 벡터, manifest 검사, 보내는 쪽 탐색·manifest, 기록 묶음. */
class FolderContractTest {
    companion object {
        /** 모듈 디렉터리(app)에서 위로 올라가며 `NotchBridge_Shared/contracts/folder_paths.json`을 찾는다(NB_FOLDER_VECTORS로 덮어쓸 수 있음). */
        fun vectorsFile(): File {
            System.getenv("NB_FOLDER_VECTORS")?.let { return File(it) }
            var dir: File? = File(System.getProperty("user.dir")).absoluteFile
            repeat(6) {
                val f = File(dir, "NotchBridge_Shared/contracts/folder_paths.json")
                if (f.isFile) return f
                dir = dir?.parentFile
            }
            throw AssertionError("folder_paths.json not found above ${System.getProperty("user.dir")}")
        }

        val vectors: JsonObject by lazy { NbJson.parseToJsonElement(vectorsFile().readText(Charsets.UTF_8)).jsonObject }
    }

    // ---------- 공통 벡터(세 구현이 같은 파일을 읽는다) ----------

    @Test
    fun limitsMatchVectors() {
        val l = vectors["limits"]!!.jsonObject
        assertEquals(FolderPaths.MAX_COMPONENT_UTF8, l["maxComponentUtf8Bytes"]!!.jsonPrimitive.int)
        assertEquals(FolderPaths.MAX_DEPTH, l["maxDepth"]!!.jsonPrimitive.int)
        assertEquals(FolderPaths.MAX_PATH_UTF8, l["maxPathUtf8Bytes"]!!.jsonPrimitive.int)
        assertEquals(FolderPaths.MAX_FILES, l["maxFiles"]!!.jsonPrimitive.int)
    }

    @Test
    fun everyValidVectorPassesAndNormalizesToNfc() {
        val valid = vectors["valid"]!!.jsonArray
        assertTrue(valid.isNotEmpty())
        for (v in valid) {
            val (input, expected) = v.jsonArray.map { it.jsonPrimitive.content }
            val r = FolderPaths.check(input)
            assertTrue("valid: $input → $r", r is FolderPaths.Check.Ok)
            assertEquals(expected, (r as FolderPaths.Check.Ok).path)
        }
    }

    @Test
    fun everyInvalidVectorIsRejectedWithItsReason() {
        val invalid = vectors["invalid"]!!.jsonArray
        assertTrue(invalid.size >= 30)
        for (v in invalid) {
            val (input, reason) = v.jsonArray.map { it.jsonPrimitive.content }
            val r = FolderPaths.check(input)
            assertEquals("invalid: ${input.take(40)}", FolderPaths.Check.Invalid(reason), r)
        }
    }

    @Test
    fun everyCollisionVectorMatches() {
        val collisions = vectors["collisions"]!!.jsonArray
        assertTrue(collisions.isNotEmpty())
        for (c in collisions) {
            val o = c.jsonObject
            val paths = (o["paths"] as JsonArray).map { it.jsonPrimitive.content }
            val ok = o["ok"]!!.jsonPrimitive.boolean
            val reason = FolderPaths.collisionReason(paths)
            if (ok) assertNull("$paths", reason) else assertEquals("$paths", o["reason"]!!.jsonPrimitive.content, reason)
        }
    }

    // ---------- manifest 검사(§2) ----------

    private val sha = "ab".repeat(32)

    private fun files(vararg entries: Pair<String, String>) =
        entries.associate { (id, name) -> id to FileDto(id = id, fileName = name, size = 10, sha256 = sha) }

    private fun entry(id: String, path: String, size: Long = 10, s: String? = sha) =
        FolderEntryDto(id = id, type = "file", relativePath = path, size = size, sha256 = s)

    private fun manifest(vararg entries: FolderEntryDto, roots: List<String> = listOf("Root"), total: Long? = null) =
        FolderManifestDto(1, "B1", roots, entries.toList(), total ?: entries.filter { it.type == "file" }.sumOf { it.size ?: 0 })

    private fun reason(m: FolderManifestDto, f: Map<String, FileDto>): String? =
        (FolderManifest.validate(m, f) as? FolderManifest.Result.Invalid)?.reason

    @Test
    fun validManifestKeepsOrderNestingAndNfc() {
        val nfd = Normalizer.normalize("프로젝트", Normalizer.Form.NFD)
        val f = files("f0" to "a.txt", "f1" to Normalizer.normalize("한글.txt", Normalizer.Form.NFD), "loose" to "x.bin")
        val m = FolderManifestDto(
            1, "B1", listOf(nfd),
            listOf(entry("f0", "$nfd/a.txt"), entry("f1", "$nfd/자료/깊은/" + Normalizer.normalize("한글.txt", Normalizer.Form.NFD)), FolderEntryDto(id = "d0", type = "dir", relativePath = "$nfd/빈 폴더")),
            20,
        )
        val r = FolderManifest.validate(m, f) as FolderManifest.Result.Ok
        assertEquals(listOf("프로젝트"), r.folder.roots)
        assertEquals(listOf("f0", "f1"), r.folder.files.keys.toList())
        assertEquals(listOf("자료", "깊은"), r.folder.files["f1"]!!.dirs)
        assertEquals("한글.txt", r.folder.files["f1"]!!.name)
        assertEquals("loose file stays outside the folder", null, r.folder.files["loose"])
        assertEquals(listOf("프로젝트/빈 폴더"), r.folder.dirs)
        assertEquals(1, r.folder.summaries().size)
        assertEquals(2, r.folder.summaries()[0].fileCount)
        assertEquals(20L, r.folder.summaries()[0].totalBytes)
    }

    @Test
    fun manifestRejectionsCoverEveryRule() {
        val f = files("f0" to "a.txt", "f1" to "b.txt")
        assertTrue(reason(manifest(entry("f0", "Root/../a.txt")), f)!!.startsWith("dot-dot"))
        assertTrue(reason(manifest(entry("f0", "Other/a.txt")), f)!!.startsWith("unknown root"))
        assertTrue(reason(manifest(entry("zz", "Root/a.txt")), f)!!.startsWith("file id not in files"))
        assertTrue(reason(manifest(entry("f0", "Root/a.txt", size = 11)), f)!!.startsWith("size mismatch"))
        assertTrue(reason(manifest(entry("f0", "Root/a.txt", s = "cd".repeat(32))), f)!!.startsWith("sha256 mismatch"))
        assertTrue(reason(manifest(entry("f0", "Root/other-name.txt")), f)!!.startsWith("fileName mismatch"))
        assertTrue(reason(manifest(entry("f0", "Root")), f)!!.startsWith("file-is-root"))
        assertEquals("totalBytes mismatch", reason(manifest(entry("f0", "Root/a.txt"), total = 99), f))
        assertEquals("root-case-duplicate", reason(manifest(entry("f0", "Root/a.txt"), roots = listOf("Root", "root")), f))
        assertTrue(reason(manifest(entry("f0", "Root/a.txt"), roots = listOf("a/b")), f)!!.startsWith("invalid root"))
        assertEquals("case-insensitive-duplicate", reason(manifest(entry("f0", "Root/x/a.txt"), entry("f1", "Root/X/b.txt"), FolderEntryDto(id = "d", type = "dir", relativePath = "Root/x/A.TXT")), f))
        val sameName = mapOf("f0" to FileDto("f0", "a", 10, sha256 = sha), "f1" to FileDto("f1", "c", 10, sha256 = sha))
        assertEquals("file-is-parent", reason(manifest(entry("f0", "Root/a"), entry("f1", "Root/a/c")), sameName))
        assertEquals("unsupported manifestVersion 2", reason(manifest(entry("f0", "Root/a.txt")).copy(manifestVersion = 2), f))
        assertTrue(reason(manifest(FolderEntryDto(id = "f0", type = "link", relativePath = "Root/a.txt")), f)!!.startsWith("invalid entry type"))
        assertTrue(reason(manifest(FolderEntryDto(id = "f0", type = "dir", relativePath = "Root/d")), f)!!.startsWith("dir entry listed in files"))
        val many = (0..3).associate { "f$it" to FileDto("f$it", "n$it", 1, sha256 = null) }
        val big = FolderManifestDto(1, null, listOf("R"), many.keys.map { FolderEntryDto(it, "file", "R/n${it.drop(1)}", 1) }, 4)
        assertTrue(FolderManifest.validate(big, many) is FolderManifest.Result.Ok)
        assertTrue((FolderManifest.validate(big, many, maxFiles = 3) as FolderManifest.Result.Invalid).reason.startsWith("too many files"))
    }

    @Test
    fun prepareUploadOmitsNbFolderUnlessPresentAndDecodesItWhenSent() {
        val info = RegisterDto(alias = "a", fingerprint = "F")
        val plain = NbJson.encodeToString(PrepareUploadRequestDto.serializer(), PrepareUploadRequestDto(info, emptyMap()))
        assertFalse("LocalSend body unchanged", plain.contains("nbFolder"))
        val m = manifest(entry("f0", "Root/a.txt"), FolderEntryDto(id = "d0", type = "dir", relativePath = "Root/empty"))
        val json = NbJson.encodeToString(PrepareUploadRequestDto.serializer(), PrepareUploadRequestDto(info, files("f0" to "a.txt"), m))
        val nb = NbJson.parseToJsonElement(json).jsonObject["nbFolder"]!!.jsonObject
        assertEquals(setOf("manifestVersion", "batchId", "roots", "entries", "totalBytes"), nb.keys)
        val dir = nb["entries"]!!.jsonArray[1].jsonObject
        assertEquals("dir entries carry only id/type/relativePath", setOf("id", "type", "relativePath"), dir.keys)
        assertEquals(m, NbJson.decodeFromString(PrepareUploadRequestDto.serializer(), json).nbFolder)
    }

    // ---------- 보내는 쪽: 탐색·manifest ----------

    private class Node(val name: String, val children: List<Node>? = null, val readable: Boolean = true)

    private fun dir(name: String, vararg c: Node) = Node(name, c.toList())

    @Test
    fun walkerBuildsRelativePathsSkipsInvalidAndCountsUnreadable() {
        val tree = dir(
            "Root",
            Node("README.md"),
            dir("src", dir("utils", Node("parser.ts")), Node("con.txt"), Node("trailing.")),
            dir("빈 폴더"),
            Node("Same.txt"), Node("same.txt"),
            Node("virtual.doc", readable = false),
            Node(".DS_Store"),
        )
        val w = FolderWalker<Node>({ n -> n.children!!.map { FolderWalker.Entry(it.name, it.children != null, it, 5, null, null, it.readable) } })
            .walk("Root", tree)
        assertEquals(listOf("Root/README.md", "Root/Same.txt", "Root/src/utils/parser.ts"), w.files.map { it.relativePath }.sorted())
        assertEquals(listOf("Root/빈 폴더"), w.emptyDirs)
        assertEquals("con.txt, trailing., case duplicate", 3, w.skipped)
        assertEquals(1, w.unreadable)
        assertFalse(w.tooMany)
        val tooMany = FolderWalker<Node>({ n -> n.children!!.map { FolderWalker.Entry(it.name, it.children != null, it) } }, maxFiles = 2).walk("Root", tree)
        assertTrue(tooMany.tooMany)
        // 링크 고리처럼 끝없이 깊어지는 트리도 깊이 상한에서 멈춘다.
        val endless = FolderWalker<Int>({ depth -> listOf(FolderWalker.Entry("d", true, depth + 1), FolderWalker.Entry("f", false, -1)) }).walk("Root", 0)
        assertTrue(endless.files.size < FolderPaths.MAX_DEPTH)
        assertTrue(endless.skipped >= 1)
    }

    @Test
    fun safeRootNameRepairsDisplayNames() {
        assertEquals("Project_Package", FolderPaths.safeRootName("Project_Package"))
        assertEquals("a_b_c", FolderPaths.safeRootName("a:b/c"))
        assertEquals("folder", FolderPaths.safeRootName("..."))
        assertEquals("_con", FolderPaths.safeRootName("con"))
        assertEquals("trail", FolderPaths.safeRootName("trail. "))
        assertEquals("프로젝트", FolderPaths.safeRootName(Normalizer.normalize("프로젝트", Normalizer.Form.NFD)))
    }

    private class Mem(override val displayName: String, val bytes: Int) : SendSource {
        override val sizeHint = bytes.toLong()
        override val mimeType = "text/plain"
        override val modified: String? = "2026-11-16T10:00:00Z"
        override fun open(): InputStream = ByteArrayInputStream(ByteArray(bytes))
    }

    @Test
    fun planManifestUsesOnlyHashedFilesAndExactTotal() {
        val a = OutgoingFile("a", Mem("a.txt", 3)).apply { sha256 = sha; size = 3 }
        val b = OutgoingFile("b", Mem("b.txt", 4)).apply { sha256 = sha; size = 4 }
        val unhashed = OutgoingFile("c", Mem("c.txt", 5))
        val loose = OutgoingFile("x", Mem("x.txt", 6)).apply { sha256 = sha; size = 6 }
        val plan = FolderPlan("BATCH", mapOf("a" to "R/a.txt", "b" to "R/sub/b.txt", "c" to "R/c.txt"), listOf("R/empty"))
        val m = plan.manifestFor(listOf(a, b, unhashed, loose), includeDirs = false)!!
        assertEquals(listOf("a", "b"), m.entries.map { it.id })
        assertEquals(7L, m.totalBytes)
        assertEquals(listOf("R"), m.roots)
        assertEquals(3, plan.manifestFor(listOf(a, b), includeDirs = true)!!.entries.size)
        assertNull(plan.manifestFor(listOf(loose), includeDirs = true))
        // 자기 manifest는 받는 쪽 검사를 통과한다.
        val dtos = listOf(a, b).associate { it.id to FileDto(it.id, it.source.displayName, it.size, sha256 = it.sha256) }
        assertTrue(FolderManifest.validate(m, dtos) is FolderManifest.Result.Ok)
    }

    // ---------- 기록: 파일 단위 + 폴더 묶음 ----------

    private fun rec(id: String, created: Long, root: String? = null, job: String? = null, state: TransferState = TransferState.COMPLETED) = TransferRecord(
        id = id, direction = Direction.SEND, peerAlias = "PC", peerFingerprint = "AB", fileName = id, size = 10, state = state,
        createdAt = created, updatedAt = created, jobId = job, folderRoot = root, relativePath = root?.let { "$it/$id" },
    )

    @Test
    fun historyGroupsFolderRecordsIntoOneRowAndKeepsThemWhenPruning() {
        val dir = Files.createTempDirectory("nb-hist-folder").toFile()
        val store = HistoryStore(File(dir, "history.json"), maxEntries = 3)
        store.upsertAll(listOf(rec("old1", 1), rec("old2", 2)))
        store.upsertAll((0 until 50).map { rec("f$it", 100L + it, root = "Root", job = "J", state = if (it == 7) TransferState.FAILED else TransferState.COMPLETED) })
        store.upsert(rec("new", 1000))
        // 줄 단위로 3개: new · 폴더(50개) · old2 — 폴더 파일 기록은 잘리지 않는다.
        assertEquals(52, store.all().size)
        assertNull(store.get("old1"))
        val groups = HistoryGroup.of(store.all())
        assertEquals(3, groups.size)
        val folder = groups[1] as HistoryGroup.Folder
        assertEquals(50, folder.fileCount)
        assertEquals("f0", folder.records.first().id)
        assertEquals("실패 1개 · 완료 49개", folder.statusText())
        assertEquals("new", (groups[0] as HistoryGroup.Single).record.id)
        store.update("f7") { it.copy(state = TransferState.QUEUED) }
        assertEquals("진행 중 · 완료 49/50", (HistoryGroup.of(store.all())[1] as HistoryGroup.Folder).statusText())
    }

    @Test
    fun largeHistoryCoalescesWritesButFlushPersists() {
        val dir = Files.createTempDirectory("nb-hist-big").toFile()
        val file = File(dir, "history.json")
        val store = HistoryStore(file, coalesceAbove = 10, saveDelayMs = 60_000, notifyDelayMs = 60_000)
        store.upsertAll((0 until 20).map { rec("f$it", it.toLong(), root = "R", job = "J") })
        store.update("f3") { it.copy(state = TransferState.FAILED) }
        assertEquals(TransferState.FAILED, store.get("f3")!!.state)
        assertFalse("not yet written (coalesced)", file.exists())
        store.flush()
        assertEquals(TransferState.FAILED, HistoryStore(file).get("f3")!!.state)
    }
}
