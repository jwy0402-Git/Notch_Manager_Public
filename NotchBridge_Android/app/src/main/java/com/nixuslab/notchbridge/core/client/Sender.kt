package com.nixuslab.notchbridge.core.client

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.FileMetadataDto
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferStateMachine
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.core.transfer.Transition
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream

/** 보낼 원본(Android: content URI, 테스트: 파일). */
interface SendSource {
    val displayName: String
    /** 제공자가 알려 준 크기(모르면 -1). 실제 크기는 해시 단계에서 센 값을 쓴다. */
    val sizeHint: Long
    val mimeType: String
    /** ISO-8601 UTC 수정 시각(모르면 null). */
    val modified: String?
    fun open(): InputStream
}

/** 보낼 파일 하나. 같은 항목의 재시도는 같은 [id]를 유지한다(§6). */
class OutgoingFile(val id: String, val source: SendSource) {
    @Volatile
    var status: TransferStatus = TransferStatus(TransferState.READY)
        internal set

    @Volatile
    var size: Long = source.sizeHint
        internal set

    @Volatile
    var sha256: String? = null
        internal set

    @Volatile
    var bytesSent: Long = 0
        internal set

    /** 해시 단계에서 읽은 바이트(진행 표시용). */
    @Volatile
    var hashedBytes: Long = 0
        internal set

    /** 상태 머신 규칙으로 상태를 바꾼다. 적용되면 true. */
    @Synchronized
    fun moveTo(target: TransferState, error: ErrorCode? = null): Boolean {
        val t = TransferStateMachine.transition(status, target, error)
        if (t is Transition.Applied) {
            status = t.status
            if (target == TransferState.QUEUED) bytesSent = 0
            return true
        }
        return false
    }
}

data class SendTarget(val endpoint: Endpoint, val fingerprint: String, val alias: String)

interface SendListener {
    fun onStatus(file: OutgoingFile) {}
    fun onProgress(file: OutgoingFile) {}
}

/**
 * 송신 순서(§5): 해시 → prepare-upload(70초) → 받은 토큰으로 파일마다 순차 upload → 취소 시 cancel.
 * 실패한 파일만 재시도할 때는 새 prepare-upload로 새 세션을 연다.
 */
class Sender(
    private val client: LocalSendClient,
    private val self: () -> RegisterDto,
) {
    private val tag = NbLog.TAG_SEND

    /**
     * 아직 해시가 없는 READY/QUEUED 파일의 SHA-256과 실제 크기를 계산한다(제공자가 알려 준 크기는 믿지 않는다).
     * 원본 오류는 FAILED(FILE_ACCESS_REVOKED / FILE_NOT_FOUND)로 남긴다.
     */
    fun hashAll(files: List<OutgoingFile>, listener: SendListener, call: CallHandle) {
        for (f in files) {
            if (call.isCancelled) return
            val st = f.status.state
            if (f.sha256 != null || (st != TransferState.READY && st != TransferState.QUEUED)) continue
            try {
                val result = f.source.open().use { input ->
                    Hashing.sha256Hex(input) { read ->
                        if (call.isCancelled) throw IOException("cancelled")
                        val before = f.hashedBytes
                        f.hashedBytes = read
                        if (read / HASH_REPORT_STEP != before / HASH_REPORT_STEP) listener.onProgress(f)
                    }
                }
                f.sha256 = result.sha256
                f.size = result.size
                listener.onStatus(f)
            } catch (e: SecurityException) {
                fail(f, ErrorCode.FILE_ACCESS_REVOKED, listener)
            } catch (e: FileNotFoundException) {
                fail(f, ErrorCode.FILE_NOT_FOUND, listener)
            } catch (e: IOException) {
                if (call.isCancelled) return
                fail(f, ErrorCode.FILE_NOT_FOUND, listener)
            }
        }
    }

    /**
     * QUEUED 상태인 파일만 한 세션으로 보낸다.
     * [folder]가 있으면(상대가 폴더 구조를 지원할 때만) prepare-upload에 `nbFolder`를 싣는다(B4). 폴더 파일은
     * 받는 쪽이 폴더 전체를 확인·반영해야 완료이므로, 각 파일의 200 뒤에도 VERIFYING으로 두었다가 폴더의 모든 파일이 200을 받으면 한꺼번에 COMPLETED.
     * 폴더 파일 하나가 실패하면 받는 쪽이 폴더 전체를 버리므로 나머지 폴더 파일은 보내지 않고 모두 실패로 둔다(재시도는 폴더 전체를 다시 보낸다).
     */
    fun send(
        target: SendTarget,
        files: List<OutgoingFile>,
        call: CallHandle,
        listener: SendListener,
        folder: FolderPlan? = null,
        includeEmptyDirs: Boolean = false,
    ) {
        val batch = files.filter { it.status.state == TransferState.QUEUED }
        if (batch.isEmpty()) return
        val missingHash = batch.filter { it.sha256 == null || it.size < 0 }
        missingHash.forEach { fail(it, ErrorCode.FILE_NOT_FOUND, listener) }
        val ready = batch - missingHash.toSet()
        if (ready.isEmpty()) return

        ready.forEach { move(it, TransferState.WAITING_FOR_DEVICE, listener) }
        val dtoMap = LinkedHashMap<String, FileDto>()
        for (f in ready) {
            dtoMap[f.id] = FileDto(
                id = f.id,
                fileName = f.source.displayName,
                size = f.size,
                fileType = f.source.mimeType,
                sha256 = f.sha256,
                preview = null,
                metadata = FileMetadataDto(modified = f.source.modified, accessed = null),
            )
        }
        val manifest = folder?.manifestFor(ready, includeEmptyDirs)
        val folderIds: Set<String> = manifest?.entries?.mapNotNull { e -> e.id.takeIf { e.type == "file" } }?.toHashSet() ?: emptySet()
        val lastFolderId = ready.lastOrNull { it.id in folderIds }?.id
        val request = PrepareUploadRequestDto(self(), dtoMap, manifest)
        NbLog.i(tag, "prepare-upload to ${target.alias} ${target.endpoint}: ${ready.size} file(s)" + if (manifest != null) " (folder ${folderIds.size})" else "")
        val result = try {
            client.prepareUpload(target.endpoint, target.fingerprint, request, call, onSent = {
                ready.forEach { move(it, TransferState.WAITING_FOR_APPROVAL, listener) }
            })
        } catch (e: TransferException) {
            NbLog.w(tag, "prepare-upload failed: ${e.code} ${e.message}")
            if (e.code == ErrorCode.TRANSFER_CANCELLED || call.isCancelled) {
                ready.forEach { move(it, TransferState.CANCELLED, listener) }
                client.cancel(target.endpoint, target.fingerprint, null)
            } else {
                ready.forEach { fail(it, e.code, listener) }
            }
            return
        }
        val accepted = when (result) {
            is PrepareResult.NothingToSend -> {
                NbLog.i(tag, "receiver answered 204 (nothing to send)")
                ready.forEach { move(it, TransferState.CANCELLED, listener, ErrorCode.CONNECTION_REJECTED) }
                return
            }
            is PrepareResult.Accepted -> result.response
        }
        var folderFailed = false
        fun failFolder() {
            if (folderFailed) return
            folderFailed = true
            // 받는 쪽은 일부만 받은 폴더를 반영하지 않는다 — 이미 200을 받은 폴더 파일도 반영되지 않는다.
            ready.filter { it.id in folderIds && it.status.state.isInProgress }.forEach { fail(it, ErrorCode.TRANSFER_INTERRUPTED, listener) }
        }
        for (f in ready) {
            if (call.isCancelled) break
            val inFolder = f.id in folderIds
            if (inFolder && folderFailed) continue
            val token = accepted.files[f.id]
            if (token == null) {
                // 상대(LocalSend 앱)가 일부만 수락함.
                move(f, TransferState.CANCELLED, listener, ErrorCode.CONNECTION_REJECTED)
                if (inFolder) failFolder()
                continue
            }
            move(f, TransferState.TRANSFERRING, listener)
            try {
                client.upload(
                    endpoint = target.endpoint,
                    pin = target.fingerprint,
                    sessionId = accepted.sessionId,
                    fileId = f.id,
                    token = token,
                    size = f.size,
                    open = f.source::open,
                    call = call,
                    onProgress = { sent ->
                        f.bytesSent = sent
                        listener.onProgress(f)
                    },
                    onBodySent = { move(f, TransferState.VERIFYING, listener) },
                    verifyWaitMs = if (f.id == lastFolderId && manifest != null) {
                        LocalSendClient.folderCommitWaitMs(manifest.totalBytes ?: f.size, folderIds.size)
                    } else {
                        null
                    },
                )
                move(f, TransferState.VERIFYING, listener)
                if (!inFolder) move(f, TransferState.COMPLETED, listener)
            } catch (e: TransferException) {
                if (e.code == ErrorCode.TRANSFER_CANCELLED || call.isCancelled) {
                    move(f, TransferState.CANCELLED, listener)
                    break
                }
                NbLog.w(tag, "upload failed: ${e.code} ${e.message}")
                fail(f, e.code, listener)
                if (inFolder) failFolder()
            }
        }
        // 폴더의 모든 파일이 200을 받았다(받는 쪽이 폴더 전체를 확인·반영함) → 한꺼번에 완료.
        if (folderIds.isNotEmpty() && !folderFailed && !call.isCancelled) {
            val folderFiles = ready.filter { it.id in folderIds }
            if (folderFiles.all { it.status.state == TransferState.VERIFYING }) {
                folderFiles.forEach { move(it, TransferState.COMPLETED, listener) }
            } else {
                failFolder()
            }
        }
        if (call.isCancelled) {
            ready.filter { it.status.state.isInProgress }.forEach { move(it, TransferState.CANCELLED, listener) }
            client.cancel(target.endpoint, target.fingerprint, accepted.sessionId)
        }
    }

    /** FAILED 파일을 QUEUED로(같은 항목, retryCount + 1). 바뀐 파일 목록을 돌려준다. */
    fun requeueFailed(files: List<OutgoingFile>, listener: SendListener): List<OutgoingFile> =
        files.filter { it.status.state == TransferState.FAILED }.filter {
            val moved = it.moveTo(TransferState.QUEUED)
            if (moved) listener.onStatus(it)
            moved
        }

    private fun move(f: OutgoingFile, target: TransferState, listener: SendListener, error: ErrorCode? = null) {
        if (f.moveTo(target, error)) listener.onStatus(f)
    }

    private fun fail(f: OutgoingFile, code: ErrorCode, listener: SendListener) = move(f, TransferState.FAILED, listener, code)

    private companion object {
        const val HASH_REPORT_STEP = 4L * 1024 * 1024
    }
}
