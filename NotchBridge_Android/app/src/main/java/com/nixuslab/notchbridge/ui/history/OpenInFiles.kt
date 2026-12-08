package com.nixuslab.notchbridge.ui.history

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.widget.Toast
import com.nixuslab.notchbridge.core.NbLog

/**
 * 받은 파일이 들어 있는 폴더를 파일 관리 앱에서 연다(v0.1.4 B2 수리 — 사용자 요청: "열기"에 내 파일이 나오지 않는다).
 * "열기"는 그 종류의 파일을 보여 주는 앱(갤러리·문서 보기)만 고르게 한다 — 파일 관리 앱은 파일을 "여는" 앱이 아니라 거기에 나오지 않는다.
 * 그래서 폴더를 여는 길을 따로 둔다: Samsung 내 파일(그 폴더에서 시작) → 없으면 시스템 파일 앱(같은 폴더) → 둘 다 안 되면 경로를 알려 준다.
 */
object OpenInFiles {
    const val MY_FILES = "com.sec.android.app.myfiles"
    const val ACTION_MY_FILES = "samsung.myfiles.intent.action.LAUNCH_MY_FILES"
    const val EXTRA_START_PATH = "samsung.myfiles.intent.extra.START_PATH"
    const val STORAGE_AUTHORITY = "com.android.externalstorage.documents"

    /** MediaStore의 RELATIVE_PATH("Download/NotchBridge/2026-12-08/") → 끝의 빗금을 뗀 값. 비었거나 위로 올라가는 경로면 null. */
    fun folder(relativePath: String?): String? {
        val parts = relativePath?.split('/')?.filter { it.isNotEmpty() } ?: return null
        if (parts.isEmpty() || parts.any { it == ".." || it == "." }) return null
        return parts.joinToString("/")
    }

    /** 시스템 파일 앱이 아는 그 폴더의 문서 ID(내장 저장소). */
    fun documentId(folder: String): String = "primary:$folder"

    fun absolutePath(storageRoot: String, folder: String): String = storageRoot.trimEnd('/') + "/" + folder

    private fun relativePath(context: Context, uri: Uri): String? = runCatching {
        context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.RELATIVE_PATH), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull()

    /** 받은 파일이 기본으로 들어가는 곳(사진은 Pictures/NotchBridge, 영상은 Movies/NotchBridge). */
    const val DEFAULT_FOLDER = "Download/NotchBridge"

    /**
     * 그 파일을 내 파일로 연다(기록의 파일마다 — 사용자 요청: "열기"의 앱 목록에 내 파일이 없다).
     * 내 파일이 그 종류를 직접 열면 그대로, 아니면 그 파일이 든 폴더를 내 파일에서 연다(거기서 눌러 실행한다).
     */
    fun openFile(context: Context, location: String, mimeType: String?): String? {
        val uri = Uri.parse(location)
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mimeType ?: context.contentResolver.getType(uri) ?: "*/*")
            .setPackage(MY_FILES).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(view)
            NbLog.i(NbLog.TAG_APP, "opened the file with myfiles")
            return "myfiles-file"
        } catch (e: RuntimeException) {
            NbLog.i(NbLog.TAG_APP, "myfiles does not open this file directly (${e.javaClass.simpleName}); opening its folder")
        }
        return open(context, location)
    }

    /** 받은 파일함(화면 위 버튼 하나): 가장 최근에 받은 파일이 든 폴더, 없으면 기본 폴더. */
    fun openInbox(context: Context, latestLocation: String?): String? =
        openFolder(context, latestLocation?.let { folder(relativePath(context, Uri.parse(it))) } ?: DEFAULT_FOLDER)

    /** [location]: 받은 파일의 MediaStore 주소. 연 길을 돌려준다("myfiles" · "files" · null). */
    fun open(context: Context, location: String): String? {
        val folder = folder(relativePath(context, Uri.parse(location)))
        if (folder == null) {
            Toast.makeText(context, "파일 위치를 찾지 못했습니다(옮겼거나 지운 파일).", Toast.LENGTH_LONG).show()
            return null
        }
        return openFolder(context, folder)
    }

    fun openFolder(context: Context, folder: String): String? {
        @Suppress("DEPRECATION")
        val path = absolutePath(Environment.getExternalStorageDirectory().path, folder)
        val samsung = Intent(ACTION_MY_FILES).setPackage(MY_FILES).putExtra(EXTRA_START_PATH, path).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val system = Intent(Intent.ACTION_VIEW)
            .setDataAndType(DocumentsContract.buildDocumentUri(STORAGE_AUTHORITY, documentId(folder)), DocumentsContract.Document.MIME_TYPE_DIR)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        for ((name, intent) in listOf("myfiles" to samsung, "files" to system)) {
            try {
                context.startActivity(intent)
                NbLog.i(NbLog.TAG_APP, "opened the folder in $name")
                return name
            } catch (e: RuntimeException) {
                NbLog.i(NbLog.TAG_APP, "$name could not open the folder (${e.javaClass.simpleName})")
            }
        }
        Toast.makeText(context, "파일 관리 앱을 열지 못했습니다. 위치: $folder", Toast.LENGTH_LONG).show()
        return null
    }
}
