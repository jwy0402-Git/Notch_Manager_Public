package com.nixuslab.notchbridge.cleanup

import android.app.PendingIntent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import androidx.annotation.RequiresApi
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.cleanup.Candidate
import com.nixuslab.notchbridge.core.cleanup.CleanupRules
import com.nixuslab.notchbridge.core.cleanup.SourceProbe
import com.nixuslab.notchbridge.core.cleanup.Verdict
import com.nixuslab.notchbridge.core.store.CleanupInfo
import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.FileNotFoundException
import java.util.UUID

/**
 * 보낸 원본을 Android 휴지통(MediaStore)으로 옮긴다(v0.1.3 B3, 지시서 §5). 이 기기의 원본만 — 받은 기기에는 아무것도 보내지 않는다.
 * 휴지통을 쓸 수 없는 원본(MediaStore가 아닌 저장 위치·Android 10)은 그대로 둔다. 삭제 API(delete·deleteDocument)는 쓰지 않는다.
 */
class TrashController(private val graph: AppGraph) {
    private val tag = "NB.Cleanup"
    private val resolver = graph.app.contentResolver

    /** 실행할 요청: 시스템 휴지통 창(PendingIntent)과 대상 기록. */
    class Prepared(val operationId: String, val recordIds: List<String>, val intent: PendingIntent)

    /** 원본을 지금 읽어 본다. 있음/없음/권한 없음을 구분한다(권한 없음: SecurityException, 없음: FileNotFoundException). */
    fun probe(uri: Uri): SourceProbe {
        try {
            resolver.openFileDescriptor(uri, "r")?.use { } ?: return SourceProbe.Missing
        } catch (e: SecurityException) {
            return SourceProbe.NoAccess
        } catch (e: FileNotFoundException) {
            return SourceProbe.Missing
        } catch (e: IllegalArgumentException) {
            return SourceProbe.Missing
        }
        return runCatching {
            resolver.query(uri, arrayOf(MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_MODIFIED), null, null, null)?.use { c ->
                if (c.moveToFirst()) SourceProbe.Readable(c.getLong(0).takeIf { !c.isNull(0) }, if (c.isNull(1)) null else c.getLong(1) * 1000) else null
            }
        }.getOrNull() ?: SourceProbe.Readable(null, null)
    }

    /** 확인 창에 보일 판정(백그라운드 스레드). 파일을 바꾸지 않는다. */
    fun preview(ids: Collection<String>): List<Candidate> {
        val busy = graph.send.busyLocations()
        return ids.mapNotNull { graph.historyStore.get(it) }.map { r -> CleanupRules.candidate(r, judge(r, busy)) }
    }

    private fun judge(r: TransferRecord, busy: Set<String>): Verdict =
        CleanupRules.precheck(r, Build.VERSION.SDK_INT, busy) ?: CleanupRules.judge(r, probe(Uri.parse(r.trashUri)))

    /**
     * 사용자가 앱 확인 창에서 승인한 항목: 항목마다 다시 판정하고, 읽을 수 있으면 SHA-256까지 다시 확인한 뒤 TRASHING으로 표시하고
     * 시스템 휴지통 요청을 만든다(백그라운드 스레드). 요청할 것이 없으면 null.
     */
    fun prepare(ids: Collection<String>): Prepared? {
        if (Build.VERSION.SDK_INT < CleanupRules.MIN_TRASH_SDK) return null
        val operationId = UUID.randomUUID().toString().replace("-", "").take(16)
        val now = System.currentTimeMillis()
        val busy = graph.send.busyLocations()
        val go = ArrayList<Pair<TransferRecord, String>>()
        for (r in ids.mapNotNull { graph.historyStore.get(it) }) {
            var verdict = judge(r, busy)
            if (verdict == Verdict.ELIGIBLE) {
                // 읽을 수 있으면 내용까지: 크기·시각이 같아도 내용이 바뀌었을 수 있다.
                val actual = runCatching { resolver.openInputStream(Uri.parse(r.trashUri))?.use { Hashing.sha256Hex(it).sha256 } }.getOrNull()
                if (actual != null && !actual.equals(r.sha256, ignoreCase = true)) verdict = Verdict.SOURCE_CHANGED
            }
            when (verdict) {
                Verdict.ELIGIBLE, Verdict.CONFIRMATION_REQUIRED -> go += r to (if (verdict == Verdict.ELIGIBLE) "VERIFIED" else "SYSTEM_PREVIEW")
                else -> CleanupRules.stateFor(verdict)?.let { state ->
                    graph.historyStore.update(r.id) { it.copy(cleanup = CleanupInfo(state, operationId, true, now, now, verdict.name)) }
                }
            }
        }
        if (go.isEmpty()) return null
        var intent = request(go.map { Uri.parse(it.first.trashUri) })
        if (intent == null && go.size > 1) {
            // 하나라도 시스템이 받지 않는 항목이 섞이면 묶음 전체가 거부된다 — 항목별로 가려 받지 않는 것만 미지원으로 둔다.
            val refused = go.filter { (r, _) -> request(listOf(Uri.parse(r.trashUri))) == null }
            refused.forEach { (r, _) -> graph.historyStore.update(r.id) { it.copy(cleanup = CleanupInfo(CleanupState.UNSUPPORTED, operationId, true, now, now, "NOT_MEDIA_ITEM")) } }
            go.removeAll(refused.toSet())
            if (go.isNotEmpty()) intent = request(go.map { Uri.parse(it.first.trashUri) })
        } else if (intent == null) {
            go.forEach { (r, _) -> graph.historyStore.update(r.id) { it.copy(cleanup = CleanupInfo(CleanupState.UNSUPPORTED, operationId, true, now, now, "NOT_MEDIA_ITEM")) } }
            return null
        }
        if (intent == null || go.isEmpty()) return null
        go.forEach { (r, identity) ->
            graph.historyStore.update(r.id) { it.copy(cleanup = CleanupInfo(CleanupState.TRASHING, operationId, true, now, null, null, identity)) }
        }
        NbLog.i(tag, "op $operationId: system trash request for ${go.size} item(s)")
        return Prepared(operationId, go.map { it.first.id }, intent)
    }

    @RequiresApi(30)
    private fun requestApi30(uris: List<Uri>): PendingIntent = MediaStore.createTrashRequest(resolver, uris, true)

    private fun request(uris: List<Uri>): PendingIntent? =
        if (Build.VERSION.SDK_INT >= 30) runCatching { requestApi30(uris) }.onFailure { NbLog.w(tag, "createTrashRequest failed: ${it.javaClass.simpleName}") }.getOrNull() else null

    /** 시스템 창 결과. 허용이면 TRASHED(요청 전에 있음을 확인한 항목만 요청했다), 거부·취소면 원본 그대로·기록에 사용자 취소. */
    fun complete(prepared: Prepared, approved: Boolean) {
        val now = System.currentTimeMillis()
        for (id in prepared.recordIds) {
            graph.historyStore.update(id) { r ->
                val c = r.cleanup?.takeIf { it.operationId == prepared.operationId } ?: return@update r
                r.copy(cleanup = if (approved) c.copy(state = CleanupState.TRASHED, completedAt = now) else c.copy(state = CleanupState.NOT_REQUESTED, completedAt = now, error = "USER_CANCELLED"))
            }
        }
        NbLog.i(tag, "op ${prepared.operationId}: ${if (approved) "trashed" else "cancelled by user"} (${prepared.recordIds.size})")
    }
}
