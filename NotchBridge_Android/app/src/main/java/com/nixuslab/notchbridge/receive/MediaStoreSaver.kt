package com.nixuslab.notchbridge.receive

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.StorageFullException
import java.io.IOException

/**
 * 검증을 마친 .partial을 MediaStore로 복사한다(넓은 저장소 권한 없이).
 * 이미지 → Pictures/NotchBridge, 동영상 → Movies/NotchBridge, 그 외 → Download/NotchBridge.
 * 쓰는 동안 IS_PENDING=1, 실패하면 항목을 지운다. 같은 이름이 있으면 "이름 (n).확장자"로 바꾼다.
 * 폴더 파일(B4)은 종류와 관계없이 Download/NotchBridge/<루트>/<하위>/에 넣는다(MediaStore는 빈 폴더를 만들 수 없다).
 */
class MediaStoreSaver(private val context: Context) {
    data class Target(val collection: Uri, val relativePath: String, val mimeType: String, val isDownloads: Boolean)

    data class Saved(val uri: Uri, val displayName: String, val mimeType: String)

    private val reserved = HashSet<String>()

    fun targetFor(name: String, declaredMime: String): Target {
        val mime = resolveMime(name, declaredMime)
        return when {
            mime.startsWith("image/") -> Target(
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), "Pictures/NotchBridge", mime, false,
            )
            mime.startsWith("video/") -> Target(
                MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), "Movies/NotchBridge", mime, false,
            )
            else -> downloads(mime)
        }
    }

    private fun downloads(mime: String) =
        Target(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), "Download/NotchBridge", mime, true)

    /** 확장자에서 MIME을 먼저 정한다(확장자와 MIME이 어긋나면 MediaStore가 이름을 바꾸므로). */
    fun resolveMime(name: String, declared: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        val fromExt = if (ext.isNotEmpty()) MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) else null
        if (fromExt != null) return fromExt
        val d = declared.trim().lowercase()
        return if (d.contains('/') && d.length < 128) d else "application/octet-stream"
    }

    fun save(request: CommitRequest): Saved {
        request.relativeDir?.let { return saveInFolder(request, it) }
        val target = targetFor(request.safeName, request.mimeType)
        return try {
            insertAndCopy(target, request)
        } catch (e: StorageFullException) {
            throw e
        } catch (e: Exception) {
            if (target.isDownloads) throw asIo(e)
            // 이미지·동영상 컬렉션이 이 MIME을 거부하면 Download로 저장한다.
            NbLog.w(NbLog.TAG_RECEIVE, "media collection rejected ${target.mimeType}; falling back to Downloads (${e.javaClass.simpleName})")
            try {
                insertAndCopy(downloads(target.mimeType), request)
            } catch (e2: StorageFullException) {
                throw e2
            } catch (e2: Exception) {
                throw asIo(e2)
            }
        }
    }

    /**
     * 폴더 파일: RELATIVE_PATH = Download/NotchBridge/<최종 루트>/<하위>/ (경로 규칙 검사를 마친 값).
     * 루트는 새로 고른 이름이라 같은 이름 검사를 하지 않는다(파일마다 조회를 줄여 반영 시간을 줄인다) — 겹치면 MediaStore가 이름을 바꾼다.
     */
    private fun saveInFolder(request: CommitRequest, relativeDir: String): Saved {
        val mime = resolveMime(request.safeName, request.mimeType)
        val target = Target(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), "$FOLDER_BASE/$relativeDir", mime, true)
        return try {
            insertAndCopy(target, request, unique = false)
        } catch (e: StorageFullException) {
            throw e
        } catch (e: Exception) {
            throw asIo(e)
        }
    }

    /**
     * 폴더 루트의 최종 이름: Download/NotchBridge 아래에 같은 이름(대소문자 무시)이 있으면 "Root (1)", "(2)"….
     * 한계: 넓은 저장소 권한이 없으므로 MediaStore에서 이 앱이 넣은 항목만 보인다 — 다른 앱이나 이전 설치가 만든 같은 이름 폴더는 알아보지 못해,
     * 그때는 그 폴더 안에 넣게 된다(같은 파일 이름은 MediaStore가 바꾼다).
     */
    fun uniqueFolderRoot(root: String, taken: Set<String>): String {
        val existing = ownFolderNames()
        var candidate = root
        var n = 1
        while (FolderPaths.fold(candidate) in existing || FolderPaths.fold(candidate) in taken) {
            val suffix = " ($n)"
            val base = com.nixuslab.notchbridge.core.util.FileNameSanitizer.truncateUtf8(root, FolderPaths.MAX_COMPONENT_UTF8 - suffix.length).trimEnd('.', ' ')
            candidate = base + suffix
            n++
            if (n > 9_999) break
        }
        return candidate
    }

    /** Download/NotchBridge 바로 아래 폴더 이름(소문자) — 이 앱이 넣은 항목 기준. */
    private fun ownFolderNames(): Set<String> {
        val out = HashSet<String>()
        try {
            context.contentResolver.query(
                MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),
                arrayOf(MediaStore.MediaColumns.RELATIVE_PATH, MediaStore.MediaColumns.DISPLAY_NAME),
                "${MediaStore.MediaColumns.RELATIVE_PATH} LIKE ?",
                arrayOf("$FOLDER_BASE/%"),
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val rp = c.getString(0) ?: continue
                    val rest = rp.removePrefix("$FOLDER_BASE/")
                    val first = rest.substringBefore('/')
                    if (first.isNotEmpty() && rest.contains('/')) {
                        out += FolderPaths.fold(FolderPaths.nfc(first))
                    } else if (rest.isEmpty()) {
                        // 받는 폴더에 바로 있는 낱개 파일과 같은 이름의 폴더는 만들 수 없다.
                        c.getString(1)?.let { out += FolderPaths.fold(FolderPaths.nfc(it)) }
                    }
                }
            }
        } catch (e: Exception) {
            NbLog.w(NbLog.TAG_RECEIVE, "could not list existing folders (${e.javaClass.simpleName})")
        }
        return out
    }

    /** 폴더 반영 실패 시 이번에 넣은 항목을 지운다. */
    fun delete(uri: Uri) {
        context.contentResolver.delete(uri, null, null)
    }

    private fun insertAndCopy(target: Target, request: CommitRequest, unique: Boolean = true): Saved {
        val resolver = context.contentResolver
        val key = target.relativePath
        val (uri, name) = synchronized(reserved) {
            val name = if (unique) uniqueName(target, request.safeName) else request.safeName
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, target.mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, target.relativePath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(target.collection, values) ?: throw IOException("MediaStore insert returned null")
            reserved += "$key/$name"
            uri to name
        }
        try {
            val out = resolver.openOutputStream(uri, "w") ?: throw IOException("cannot open output stream")
            out.use { o -> request.partial.inputStream().use { it.copyTo(o, 64 * 1024) } }
            val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            resolver.update(uri, done, null, null)
            val finalName = (if (unique) queryName(uri) else null) ?: name
            NbLog.i(NbLog.TAG_RECEIVE, "saved ${request.size} bytes to ${target.relativePath}/$finalName")
            return Saved(uri, finalName, target.mimeType)
        } catch (e: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw if (isNoSpace(e)) StorageFullException("no space left", e) else asIo(e)
        } finally {
            synchronized(reserved) { reserved -= "$key/$name" }
        }
    }

    /** API 29에서는 MediaStore 자동 이름 변경에 기대지 않고 직접 고른다(우리 앱이 만든 항목 + 쓰는 중인 이름 기준). */
    private fun uniqueName(target: Target, name: String): String {
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val ext = if (dot > 0) name.substring(dot) else ""
        var candidate = name
        var n = 1
        while (exists(target, candidate) || "${target.relativePath}/$candidate" in reserved) {
            candidate = "$base ($n)$ext"
            n++
            if (n > 999) break
        }
        return candidate
    }

    private fun exists(target: Target, name: String): Boolean = try {
        context.contentResolver.query(
            target.collection,
            arrayOf(MediaStore.MediaColumns._ID),
            "${MediaStore.MediaColumns.RELATIVE_PATH}=? AND ${MediaStore.MediaColumns.DISPLAY_NAME}=?",
            arrayOf(target.relativePath + "/", name),
            null,
        )?.use { it.count > 0 } ?: false
    } catch (e: Exception) {
        false
    }

    private fun queryName(uri: Uri): String? = try {
        context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } catch (e: Exception) {
        null
    }

    private fun isNoSpace(e: Throwable): Boolean {
        var t: Throwable? = e
        while (t != null) {
            val m = t.message ?: ""
            if (m.contains("ENOSPC") || m.contains("No space left", ignoreCase = true)) return true
            t = t.cause
        }
        return false
    }

    private fun asIo(e: Throwable): IOException = e as? IOException ?: IOException(e.message ?: e.javaClass.simpleName, e)

    companion object {
        const val FOLDER_BASE = "Download/NotchBridge"
    }
}
