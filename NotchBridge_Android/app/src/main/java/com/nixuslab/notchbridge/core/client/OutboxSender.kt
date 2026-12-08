package com.nixuslab.notchbridge.core.client

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.server.Outbox
import com.nixuslab.notchbridge.core.server.OutboxFile
import com.nixuslab.notchbridge.core.server.OutboxOffer
import com.nixuslab.notchbridge.core.server.PullProtocol
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import java.util.UUID

/**
 * 가져가기로 보내기(v0.1.3 B3) — 해시까지 끝난(QUEUED) 파일을 보낼 목록에 올리고, PC가 확인 → 승인 → 내려받기 → 확정 알림을 할 때까지 기다린다.
 * 들어오는 연결이 막힌 PC(회사 보안 프로그램의 방화벽)도 PC의 나가는 연결만으로 받는다. 방화벽 설정은 건드리지 않는다.
 * 파일 하나가 COMPLETED가 되는 때 = PC가 크기·SHA-256을 확인하고 확정했다고 알린 때(받는 쪽 확인).
 */
class OutboxSender(
    private val outbox: Outbox,
    private val clock: () -> Long = System::currentTimeMillis,
    private val sleep: (Long) -> Unit = { Thread.sleep(it) },
) {
    private val tag = NbLog.TAG_SEND

    data class Self(val alias: String, val fingerprint: String)

    fun send(
        targetFingerprint: String,
        self: Self,
        files: List<OutgoingFile>,
        call: CallHandle,
        listener: SendListener,
        approvalTimeoutMs: Long = 120_000,
        firstPollTimeoutMs: Long = 60_000,
        onOffered: () -> Unit = {},
        /** 폴더 구조(B4). 가져가는 기기가 마지막 확인에서 `caps=folder1`을 알렸을 때만 제안에 실린다. */
        folder: FolderPlan? = null,
        /** 승인을 확인한 때 한 번: true = 구조를 실어 보냄, false = 구조 없이 펼쳐서 보냄(폴더가 있을 때만 불림). */
        onStructure: (Boolean) -> Unit = {},
    ) {
        val batch = files.filter { it.status.state == TransferState.QUEUED && it.sha256 != null && it.size >= 0 }
        if (batch.isEmpty()) return
        val fp = targetFingerprint.uppercase()
        val offer = OutboxOffer(
            id = UUID.randomUUID().toString().uppercase(),
            fingerprint = fp,
            senderAlias = self.alias,
            senderFingerprint = self.fingerprint,
            files = batch.map { OutboxFile(it.id, it.source.displayName, it.size, it.source.mimeType, it.sha256!!, it.source::open) },
            folder = folder?.manifestFor(batch, includeDirs = true),
        )
        val folderIds: Set<String> = offer.folder?.entries?.mapNotNull { e -> e.id.takeIf { e.type == "file" } }?.toHashSet() ?: emptySet()
        var structureReported = false
        outbox.put(offer)
        NbLog.i(tag, "offered ${batch.size} file(s) for pull by ${fp.take(8)}")
        try {
            batch.forEach { move(it, TransferState.WAITING_FOR_DEVICE, listener); move(it, TransferState.WAITING_FOR_APPROVAL, listener) }
            onOffered()
            val started = clock()
            while (true) {
                if (call.isCancelled) {
                    batch.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.CANCELLED, listener) }
                    return
                }
                val now = clock()
                val last = outbox.lastActivity(fp)
                offer.failure?.let { code ->
                    val error = runCatching { ErrorCode.valueOf(code) }.getOrDefault(ErrorCode.TRANSFER_INTERRUPTED)
                    batch.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.FAILED, listener, error) }
                    return
                }
                when (offer.decision) {
                    false -> {
                        batch.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.FAILED, listener, ErrorCode.CONNECTION_REJECTED) }
                        return
                    }
                    null -> {
                        val polled = last != null && last >= started
                        if ((!polled && now - started > firstPollTimeoutMs) || now - started > approvalTimeoutMs) {
                            batch.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.FAILED, listener, ErrorCode.DEVICE_OFFLINE) }
                            return
                        }
                    }
                    true -> {
                        if (!structureReported) {
                            structureReported = true
                            if (offer.folder != null) onStructure(offer.structured)
                        }
                        // 구조를 실어 보낸 폴더 파일은 폴더의 모든 파일이 확정될 때까지 VERIFYING(받는 쪽이 폴더 전체를 반영해야 완료).
                        val holdFolder = offer.structured && folderIds.isNotEmpty() && !folderIds.all { it in offer.done }
                        for (f in batch) {
                            if (!f.status.state.isInProgress) continue
                            val served = offer.served[f.id] ?: 0L
                            if (f.status.state == TransferState.WAITING_FOR_APPROVAL) move(f, TransferState.TRANSFERRING, listener)
                            if (served != f.bytesSent) {
                                f.bytesSent = served
                                listener.onProgress(f)
                            }
                            if (f.id in offer.done) {
                                move(f, TransferState.VERIFYING, listener)
                                if (!(holdFolder && f.id in folderIds)) move(f, TransferState.COMPLETED, listener)
                            }
                        }
                        if (batch.none { it.status.state.isInProgress }) return
                        if (last != null && now - last > PullProtocol.ACTIVITY_TIMEOUT_MS) {
                            batch.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.FAILED, listener, ErrorCode.TRANSFER_INTERRUPTED) }
                            return
                        }
                    }
                }
                sleep(250)
            }
        } finally {
            outbox.remove(offer.id)
        }
    }

    private fun move(f: OutgoingFile, target: TransferState, listener: SendListener, error: ErrorCode? = null) {
        if (f.moveTo(target, error)) listener.onStatus(f)
    }
}
