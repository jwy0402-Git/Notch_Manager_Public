package com.nixuslab.notchbridge.send

import android.content.Context
import android.net.Uri
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.FolderWalker
import com.nixuslab.notchbridge.ui.Format
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** 보내기 전 폴더 미리보기(실제로 훑은 결과 — 추정값이 아니다). */
data class FolderPreview(
    val root: String,
    val fileCount: Int,
    val totalBytes: Long,
    val emptyDirs: Int,
    val skipped: Int,
    val unreadable: Int,
    val tooMany: Boolean,
)

/**
 * 폴더 보내기의 공통 흐름(v0.1.3 B8) — 앱 안의 폴더 선택(MainActivity)과 공유로 받은 트리(ShareActivity)가 같이 쓴다.
 * 탐색·묶음 생성은 기존 [SendController.createFolderJob] 그대로(전송 계약 동일).
 */
object FolderSendFlow {
    /** 폴더를 훑어 미리보기를 만든다(백그라운드). 열 수 없으면 null. */
    fun preview(context: Context, treeUri: Uri): FolderPreview? {
        val tree = runCatching { DocumentTree(context, treeUri) }.getOrNull() ?: return null
        val root = FolderPaths.safeRootName(tree.rootName())
        val walk = FolderWalker(tree::children).walk(root, tree.rootDocumentId)
        return FolderPreview(root, walk.files.size, walk.totalBytes, walk.emptyDirs.size, walk.skipped, walk.unreadable, walk.tooMany)
    }

    /**
     * 묶음을 만들고 보내기 서비스를 시작한다. [delegateGrant]: 공유로 받은 트리는 이 화면이 쥔 임시 권한을 서비스로 넘긴다(트리 URI 하나만).
     * 폴더 선택으로 받은 트리는 [SendController]가 작업 동안만 영구 권한을 쥐므로 넘기지 않는다.
     */
    suspend fun start(context: Context, graph: AppGraph, treeUri: Uri, target: PeerRef, delegateGrant: Boolean): FolderJobResult {
        val r = withContext(Dispatchers.IO) { graph.send.createFolderJob(treeUri, target) }
        if (r is FolderJobResult.Created) SendStart.start(context, r.jobId, if (delegateGrant) listOf(treeUri) else emptyList())
        return r
    }

    fun skippedText(skipped: Int, unreadable: Int): String =
        if (skipped + unreadable > 0) " · 건너뜀 ${skipped}개(링크·이름 규칙) · 읽을 수 없음 ${unreadable}개" else ""

    /** 시작 결과를 한 줄로(화면 안내). */
    fun startedMessage(r: FolderJobResult, targetAlias: String): String = when (r) {
        is FolderJobResult.Created ->
            "${Format.folder(r.root, r.fileCount, r.totalBytes)} → ${targetAlias}(으)로 보내기 시작" + skippedText(r.skipped, r.unreadable)
        is FolderJobResult.Refused -> r.message
    }

    fun previewLine(p: FolderPreview): String = when {
        p.tooMany -> "폴더 ${p.root} · 파일이 ${FolderPaths.MAX_FILES}개를 넘어 보낼 수 없습니다. 하위 폴더로 나눠 보내세요."
        p.fileCount == 0 -> "폴더 ${p.root} · 보낼 수 있는 파일이 없습니다" + skippedText(p.skipped, p.unreadable)
        else -> Format.folder(p.root, p.fileCount, p.totalBytes) + skippedText(p.skipped, p.unreadable)
    }

    fun canSend(p: FolderPreview): Boolean = !p.tooMany && p.fileCount > 0
}

/**
 * 보내기 서비스 시작 + 읽기 권한 위임. 이 앱이 실제로 권한을 받지 못한 URI(공유한 앱이 권한을 주지 않음)를 위임하려 하면
 * 시스템이 SecurityException을 던진다 — 그때는 위임 없이 시작해 파일별 오류(FILE_ACCESS_REVOKED 등)로 알린다(화면이 죽지 않게).
 */
object SendStart {
    fun start(context: Context, jobId: String, uris: List<Uri>, retry: Boolean = false) {
        try {
            SendService.start(context, jobId, uris, retry)
        } catch (e: SecurityException) {
            com.nixuslab.notchbridge.core.NbLog.w(com.nixuslab.notchbridge.core.NbLog.TAG_SEND, "uri grant delegation refused — starting without it")
            SendService.start(context, jobId, emptyList(), retry)
        }
    }
}
