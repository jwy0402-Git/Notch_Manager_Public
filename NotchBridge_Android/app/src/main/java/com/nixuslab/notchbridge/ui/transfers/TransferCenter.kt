package com.nixuslab.notchbridge.ui.transfers

import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.send.JobView

enum class TransferAction { CANCEL, RETRY, VIEW_HISTORY }

/** 전송 한 번(파일 묶음·폴더·수신 세션)을 화면에 보일 값(지시서 §8의 필수 데이터). */
data class TransferItem(
    val id: String,
    val direction: Direction,
    val peer: String,
    val title: String,
    val fileCount: Int,
    val totalBytes: Long,
    val transferredBytes: Long,
    val state: DisplayState,
    val errorCode: ErrorCode? = null,
    val startedAt: Long? = null,
    val completedAt: Long? = null,
    val actions: Set<TransferAction> = emptySet(),
    /** 보내기 묶음 id(취소·재시도 대상). */
    val jobId: String? = null,
    /** 덧붙일 안내(예: 일부 완료 수). */
    val note: String? = null,
) {
    val progress: Float get() = if (totalBytes > 0) (transferredBytes.toFloat() / totalBytes).coerceIn(0f, 1f) else 0f
}

data class TransferCenterModel(
    val active: List<TransferItem>,
    val pending: List<TransferItem>,
    val completed: List<TransferItem>,
    val failed: List<TransferItem>,
)

/**
 * 전송 센터의 구역(Active · Pending · Completed · Failed)을 실제 상태에서만 만든다 — 화면과 분리해 시험한다.
 * 진행 중: 수신 세션([ReceiveSnapshot])과 보내기 묶음([JobView]). 끝난 것: 영속 기록([TransferRecord])을 전송 단위로 묶은 것.
 * 화면 전용 기록은 만들지 않는다.
 */
object TransferCenter {
    private val PENDING_STATES = setOf(DisplayState.WAITING_FOR_APPROVAL, DisplayState.QUEUED)

    fun build(
        session: ReceiveSnapshot?,
        pending: IncomingRequest?,
        jobs: Map<String, JobView>,
        history: List<TransferRecord>,
        limit: Int = 20,
    ): TransferCenterModel {
        val active = ArrayList<TransferItem>()
        val waiting = ArrayList<TransferItem>()
        val liveKeys = HashSet<String>()
        val byJob = history.filter { it.direction == Direction.SEND && it.jobId != null }.groupBy { it.jobId!! }

        pending?.let { r ->
            liveKeys += receiveKey(r.requestId)
            waiting += TransferItem(
                id = "p:" + r.requestId, direction = Direction.RECEIVE, peer = r.senderAlias,
                title = r.folders.firstOrNull()?.let { "폴더 ${it.root}" } ?: titleOf(r.files.map { it.fileName }),
                fileCount = r.fileCount, totalBytes = r.totalBytes, transferredBytes = 0,
                state = DisplayState.WAITING_FOR_APPROVAL,
            )
        }
        session?.let { s ->
            liveKeys += receiveKey(s.requestId)
            val root = s.files.firstOrNull()?.relativePath?.substringBefore('/')
            active += TransferItem(
                id = "r:" + s.requestId, direction = Direction.RECEIVE, peer = s.senderAlias,
                title = root?.let { "폴더 $it" } ?: titleOf(s.files.map { it.fileName }),
                fileCount = s.files.size, totalBytes = s.totalBytes, transferredBytes = s.receivedBytes,
                state = DisplayStates.aggregate(s.files.map { it.status.state to it.status.errorCode }),
                actions = setOf(TransferAction.CANCEL),
                note = doneNote(s.files.count { it.status.state == TransferState.COMPLETED }, s.files.size),
            )
        }
        for (job in jobs.values) {
            val inProgress = job.running || job.files.any { it.status.state.isInProgress }
            if (!inProgress) continue
            liveKeys += sendKey(job.id)
            val records = byJob[job.id].orEmpty()
            val state = DisplayStates.aggregate(job.files.map { it.status.state to it.status.errorCode })
            val item = TransferItem(
                id = "s:" + job.id, direction = Direction.SEND, peer = job.target.alias,
                title = records.firstOrNull()?.folderRoot?.let { "폴더 $it" } ?: titleOf(job.files.map { it.name }),
                fileCount = job.files.size,
                totalBytes = job.files.sumOf { it.size.coerceAtLeast(0) },
                transferredBytes = job.files.sumOf { if (it.status.state == TransferState.COMPLETED) it.size.coerceAtLeast(0) else it.bytesSent },
                state = state,
                startedAt = records.minOfOrNull { it.createdAt },
                actions = setOf(TransferAction.CANCEL),
                jobId = job.id,
                note = doneNote(job.files.count { it.status.state == TransferState.COMPLETED }, job.files.size),
            )
            if (state in PENDING_STATES || !job.running) waiting += item else active += item
        }

        // 끝난 전송: 기록을 전송 단위로 묶는다(최신순 유지). 진행 중인 기록이 남은 묶음은 위의 진행 중 카드가 대표한다.
        val groups = LinkedHashMap<String, ArrayList<TransferRecord>>()
        for (r in history) groups.getOrPut(keyOf(r)) { ArrayList() } += r
        val completed = ArrayList<TransferItem>()
        val failed = ArrayList<TransferItem>()
        for ((key, records) in groups) {
            if (key in liveKeys || records.any { it.state.isInProgress }) continue
            val item = finished(key, records, jobs)
            if (item.state == DisplayState.COMPLETED) {
                if (completed.size < limit) completed += item
            } else if (failed.size < limit) failed += item
        }
        return TransferCenterModel(active, waiting, completed, failed)
    }

    private fun finished(key: String, records: List<TransferRecord>, jobs: Map<String, JobView>): TransferItem {
        val first = records.first()
        val ordered = records.sortedBy { it.createdAt }
        val state = DisplayStates.aggregate(records.map { it.state to it.errorCode })
        val done = records.filter { it.state == TransferState.COMPLETED }
        val failedCount = records.count { it.state == TransferState.FAILED }
        val jobId = first.jobId?.takeIf { first.direction == Direction.SEND }
        // 재시도: 보낸 묶음이 아직 메모리에 있고 멈춰 있을 때만(기록 화면의 규칙과 같다).
        val canRetry = jobId != null && failedCount > 0 && jobs[jobId]?.let { !it.running } == true
        val folder = ordered.first().folderRoot?.takeIf { root -> records.all { it.folderRoot == root } }
        return TransferItem(
            id = key, direction = first.direction, peer = first.peerAlias,
            title = folder?.let { "폴더 $it" } ?: titleOf(ordered.map { it.fileName }),
            fileCount = records.size,
            totalBytes = records.sumOf { it.size },
            transferredBytes = done.sumOf { it.size },
            state = state,
            errorCode = records.firstOrNull { it.state == TransferState.FAILED }?.errorCode
                ?: records.firstOrNull { it.state == TransferState.CANCELLED && it.errorCode == ErrorCode.CONNECTION_REJECTED }?.errorCode,
            startedAt = ordered.first().createdAt,
            completedAt = if (state == DisplayState.COMPLETED) records.maxOf { it.completedAt ?: it.updatedAt } else records.maxOf { it.updatedAt },
            actions = buildSet {
                if (canRetry) add(TransferAction.RETRY)
                add(TransferAction.VIEW_HISTORY)
            },
            jobId = jobId,
            note = if (state != DisplayState.COMPLETED) doneNote(done.size, records.size) else null,
        )
    }

    /** 기록을 전송 단위로 묶는 키: 보낸 것은 묶음(jobId), 받은 것은 승인 요청(requestId — 기록 id `r:<requestId>:<fileId>`). */
    fun keyOf(r: TransferRecord): String = when (r.direction) {
        Direction.SEND -> r.jobId?.let(::sendKey) ?: r.id
        Direction.RECEIVE -> if (r.id.startsWith("r:") && r.id.count { it == ':' } >= 2) receiveKey(r.id.removePrefix("r:").substringBefore(':')) else r.id
    }

    private fun sendKey(jobId: String) = "s|$jobId"
    private fun receiveKey(requestId: String) = "r|$requestId"

    private fun titleOf(names: List<String>): String = when (names.size) {
        0 -> "파일"
        1 -> names[0]
        else -> "${names[0]} 외 ${names.size - 1}개"
    }

    private fun doneNote(done: Int, total: Int): String? = if (total > 1) "완료 $done/$total" else null
}
