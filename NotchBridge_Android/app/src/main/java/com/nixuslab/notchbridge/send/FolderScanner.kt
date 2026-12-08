package com.nixuslab.notchbridge.send

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import com.nixuslab.notchbridge.core.folder.FolderWalker

/**
 * 시스템 폴더 선택(ACTION_OPEN_DOCUMENT_TREE)으로 받은 트리를 DocumentsContract로 읽는다(v0.1.3 B4).
 * 자식 목록은 항상 `buildChildDocumentsUriUsingTree`로 묻는다 — 제공자가 트리 밖 문서를 주지 않으므로 트리 밖으로 나가지 않는다.
 * 핸들은 문서 id. 열 수 없는 가상 문서(FLAG_VIRTUAL_DOCUMENT)는 읽을 수 없는 항목으로 센다.
 */
class DocumentTree(context: Context, val treeUri: Uri, startDocumentId: String? = null) {
    private val resolver = context.contentResolver

    /**
     * 탐색을 시작할 문서. 기본은 트리 루트. `…/tree/X/document/Y`처럼 트리 안의 문서를 가리키는 URI(공유로 받은 폴더, v0.1.3 B8)면 Y에서 시작한다.
     * 어느 쪽이든 자식은 같은 트리 권한으로만 묻는다 — 권한이 없으면 제공자가 거부한다.
     */
    val rootDocumentId: String = startDocumentId
        ?: if (runCatching { DocumentsContract.isDocumentUri(context, treeUri) }.getOrDefault(false)) DocumentsContract.getDocumentId(treeUri)
        else DocumentsContract.getTreeDocumentId(treeUri)

    fun documentUri(documentId: String): Uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)

    /** 고른 폴더의 표시 이름(루트 이름). */
    fun rootName(): String? = runCatching {
        resolver.query(documentUri(rootDocumentId), arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getString(0) else null
        }
    }.getOrNull()

    /** 자식 목록. 권한이 없거나 제공자가 실패하면 예외(→ 읽을 수 없는 항목). */
    fun children(documentId: String): List<FolderWalker.Entry<String>> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, documentId)
        val cols = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_FLAGS,
        )
        val out = ArrayList<FolderWalker.Entry<String>>()
        val cursor = resolver.query(uri, cols, null, null, null) ?: throw IllegalStateException("no cursor")
        cursor.use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0) ?: continue
                val name = c.getString(1) ?: continue
                val mime = if (c.isNull(2)) null else c.getString(2)
                val size = if (c.isNull(3)) -1L else c.getLong(3)
                val modified = if (c.isNull(4)) null else c.getLong(4).takeIf { it > 0 }
                val flags = if (c.isNull(5)) 0 else c.getInt(5)
                val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
                val virtual = flags and DocumentsContract.Document.FLAG_VIRTUAL_DOCUMENT != 0
                out += FolderWalker.Entry(name, isDir, id, size, mime, modified, readable = !virtual)
            }
        }
        return out
    }
}
