package com.nixuslab.notchbridge.send

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns

/**
 * 공유로 받은 URI 하나를 살펴본 결과(v0.1.3 B8). 분류([SharedInputs.classify])는 이 값만 본다 — 화면·Android와 분리해 시험한다.
 * [mime]은 URI가 가리키는 문서의 종류(트리 URI면 트리 루트 또는 그 안의 문서). [openable]: 파일이면 메타데이터를 읽을 수 있었는지,
 * 폴더면 자식 목록을 실제로 읽을 수 있었는지(트리 권한이 실제로 있는지).
 */
data class UriProbe(
    val uri: String,
    val scheme: String?,
    val authority: String?,
    val mime: String?,
    val isTree: Boolean,
    val isDocument: Boolean,
    val name: String?,
    val openable: Boolean,
) {
    val isDirectory: Boolean get() = mime != null && mime.lowercase() in SharedInputs.DIRECTORY_MIMES
}

/** 공유 입력의 종류(지시서 §3 A2). URI는 문자열로 들고 다닌다(순수 값). */
sealed class SharedInput(val kind: String) {
    data class SingleFile(val uri: String) : SharedInput("SINGLE_FILE")
    data class MultipleFiles(val uris: List<String>) : SharedInput("MULTIPLE_FILES")

    /** 트리 권한이 실제로 있는 폴더 — 하위 구조를 그대로 보낼 수 있다. */
    data class DirectoryTree(val uri: String, val name: String?) : SharedInput("DIRECTORY_TREE")

    /** 압축 파일 하나 — 풀지 않고 파일 그대로 보낸다(화면에 압축 파일임을 밝힌다). */
    data class Archive(val uri: String, val name: String?) : SharedInput("ARCHIVE_FILE")

    /** 폴더를 가리키지만 하위 항목을 읽을 권한이 없다 — 구조를 추측하지 않고 폴더 직접 선택으로 안내한다. */
    data class UnresolvedFolder(val uri: String, val name: String?) : SharedInput("UNRESOLVED_FOLDER")

    /** 폴더와 파일, 폴더 여러 개, 읽을 수 없는 항목이 섞임. [files]는 그중 낱개 파일로 보낼 수 있는 것. */
    data class Mixed(val files: List<String>, val folders: Int, val unsupported: Int, val reason: String) : SharedInput("MIXED")
    data class Unsupported(val reason: String) : SharedInput("UNSUPPORTED")
    data object Empty : SharedInput("EMPTY")

    /** 낱개 파일로 보낼 URI(폴더·미지원 제외). */
    val fileUris: List<String>
        get() = when (this) {
            is SingleFile -> listOf(uri)
            is MultipleFiles -> uris
            is Archive -> listOf(uri)
            is Mixed -> files
            else -> emptyList()
        }
}

object SharedInputs {
    val DIRECTORY_MIMES = setOf("vnd.android.document/directory", "resource/folder", "inode/directory", "x-directory/normal")

    private val ARCHIVE_MIMES = setOf(
        "application/zip", "application/x-zip-compressed", "application/x-7z-compressed", "application/x-rar-compressed",
        "application/vnd.rar", "application/gzip", "application/x-gzip", "application/x-tar", "application/x-bzip2", "application/x-xz",
    )
    private val ARCHIVE_EXTENSIONS = setOf("zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz")

    fun isArchive(p: UriProbe): Boolean =
        p.mime?.lowercase() in ARCHIVE_MIMES || p.name?.substringAfterLast('.', "")?.lowercase() in ARCHIVE_EXTENSIONS

    /**
     * 분류 규칙:
     * - content:// 가 아닌 URI(file://, http:// …)는 읽을 수 없다 → 전부 그러면 UNSUPPORTED.
     * - 폴더 하나만: 트리 URI이고 자식을 실제로 읽을 수 있으면 DIRECTORY_TREE, 아니면 UNRESOLVED_FOLDER(구조를 추측하지 않는다).
     * - 파일만: 1개(압축이면 ARCHIVE_FILE) / 여러 개. 원래 한 폴더였는지는 알 수 없으므로 폴더로 묶지 않는다.
     * - 그 밖(폴더 여러 개, 폴더+파일, 일부 미지원)은 MIXED — 이유를 보여 준다.
     */
    fun classify(probes: List<UriProbe>): SharedInput {
        if (probes.isEmpty()) return SharedInput.Empty
        val unsupported = probes.filter { it.scheme?.lowercase() != "content" }
        val usable = probes.filter { it.scheme?.lowercase() == "content" }
        if (usable.isEmpty()) return SharedInput.Unsupported("이 앱이 읽을 수 없는 형식으로 공유되었습니다(파일이 아닌 링크·경로). 파일 자체를 공유해 주세요.")
        val dirs = usable.filter { it.isDirectory }
        val files = usable.filter { !it.isDirectory }
        if (dirs.isEmpty() && unsupported.isEmpty()) {
            if (files.size == 1) {
                val f = files[0]
                return if (isArchive(f)) SharedInput.Archive(f.uri, f.name) else SharedInput.SingleFile(f.uri)
            }
            return SharedInput.MultipleFiles(files.map { it.uri })
        }
        if (dirs.size == 1 && files.isEmpty() && unsupported.isEmpty()) {
            val d = dirs[0]
            return if (d.isTree && d.openable) SharedInput.DirectoryTree(d.uri, d.name) else SharedInput.UnresolvedFolder(d.uri, d.name)
        }
        val reason = when {
            dirs.size > 1 && files.isEmpty() -> "폴더 ${dirs.size}개가 함께 공유되었습니다. 폴더는 한 번에 하나씩 보낼 수 있습니다."
            dirs.isNotEmpty() -> "폴더 ${dirs.size}개와 파일 ${files.size}개가 섞여 있습니다. 폴더는 따로 보내 주세요."
            else -> "공유된 항목 ${unsupported.size}개는 읽을 수 없는 형식입니다."
        }
        return SharedInput.Mixed(files.map { it.uri }, dirs.size, unsupported.size, reason)
    }

    /**
     * 공유한 앱이 Intent 종류로 "폴더"라고 밝혔는데(예: resource/folder) URI의 종류는 읽을 수 없을 때(권한 없음 → mime 없음),
     * 그 항목을 폴더로 본다 — 읽을 수 없는 폴더(UNRESOLVED_FOLDER)로 안내하기 위한 것이고, 내용을 추측하지는 않는다.
     */
    fun withIntentHint(probes: List<UriProbe>, intentType: String?): List<UriProbe> {
        val hint = intentType?.lowercase()?.takeIf { it in DIRECTORY_MIMES } ?: return probes
        return probes.map { if (it.mime == null) it.copy(mime = hint) else it }
    }

    /** 공유 한 번에 한 줄 남기는 진단 기록 — 경로·파일 이름은 넣지 않는다(제공자·종류·권한 형태만). */
    fun diagnostic(action: String?, intentType: String?, probes: List<UriProbe>, result: SharedInput, max: Int = 8): String {
        val items = probes.take(max).mapIndexed { i, p ->
            "#$i[scheme=${p.scheme} auth=${p.authority} mime=${p.mime} tree=${p.isTree} doc=${p.isDocument} readable=${p.openable}]"
        }.joinToString(" ")
        val more = if (probes.size > max) " …+${probes.size - max}" else ""
        return "share action=${action?.substringAfterLast('.')} type=$intentType uris=${probes.size} kind=${result.kind} $items$more"
    }

    /** Android: URI 하나를 살펴본다(백그라운드에서 호출). 실패는 예외 대신 값으로 — 권한이 없으면 [UriProbe.openable]이 false. */
    fun probe(context: Context, uri: Uri): UriProbe {
        val resolver = context.contentResolver
        val isTree = runCatching { DocumentsContract.isTreeUri(uri) }.getOrDefault(false)
        val isDocument = runCatching { DocumentsContract.isDocumentUri(context, uri) }.getOrDefault(false)
        // `…/tree/X`만 있으면 트리 루트 문서를, `…/tree/X/document/Y`면 Y를 본다.
        val target = if (isTree && !isDocument) {
            runCatching { DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri)) }.getOrDefault(uri)
        } else uri
        val mime = runCatching { resolver.getType(target) }.getOrNull()
        var name: String? = null
        var readable = false
        runCatching {
            resolver.query(target, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                readable = true
                if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
            }
        }
        val directory = mime != null && mime.lowercase() in DIRECTORY_MIMES
        if (directory) {
            // 폴더는 트리 권한이 실제로 있을 때만 읽을 수 있다 — 자식 목록을 한 번 물어 확인한다(추측하지 않음).
            readable = isTree && runCatching { DocumentTree(context, uri).let { it.children(it.rootDocumentId) } }.isSuccess
        }
        return UriProbe(uri.toString(), uri.scheme, uri.authority, mime, isTree, isDocument, name, readable)
    }
}
