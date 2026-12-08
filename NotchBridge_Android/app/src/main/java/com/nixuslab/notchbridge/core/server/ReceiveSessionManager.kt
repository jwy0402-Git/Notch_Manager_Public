package com.nixuslab.notchbridge.core.server

import com.nixuslab.notchbridge.core.folder.FolderFilePath
import com.nixuslab.notchbridge.core.folder.ValidatedFolder
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferStateMachine
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.core.transfer.Transition
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.File
import java.net.InetAddress
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.CompletableFuture

/** 보낸 쪽의 신원: prepare-upload를 보낸 IP + TLS에서 관측한 클라이언트 인증서 지문. */
data class SenderKey(val address: InetAddress, val fingerprint: String) {
    fun matches(other: SenderKey): Boolean =
        address == other.address && Hashing.fingerprintEquals(fingerprint, other.fingerprint)
}

class IncomingFile(
    val index: Int,
    val dto: FileDto,
    val safeName: String,
    internal val token: String,
    /** 폴더 안 파일이면 위치(B4), 낱개 파일이면 null. */
    val folderPath: FolderFilePath? = null,
) {
    @Volatile
    var status: TransferStatus = TransferStatus(TransferState.WAITING_FOR_APPROVAL)
        internal set

    @Volatile
    var bytesReceived: Long = 0
        internal set

    @Volatile
    var location: String? = null
        internal set

    @Volatile
    internal var socket: Socket? = null

    @Volatile
    internal var partial: File? = null

    /** 폴더 파일: 확인을 마치고 다른 파일을 기다리며 .partial을 쥐고 있다(VERIFYING 유지). */
    @Volatile
    internal var staged: Boolean = false

    /** 받은 내용으로 계산한 SHA-256(폴더 반영 때 다시 쓴다). */
    @Volatile
    internal var actualSha256: String? = null

    val id: String get() = dto.id

    /** 이 세션 안에서 더 진행되지 않는 상태(세션 종료 판단용). */
    val isSettled: Boolean
        get() = status.state == TransferState.COMPLETED ||
            status.state == TransferState.FAILED ||
            status.state == TransferState.CANCELLED
}

/** 폴더 묶음의 진행(B4): 확인을 마친 파일 id, 실패 여부. 세션 관리자의 잠금 안에서만 바꾼다. */
class FolderStage(val folder: ValidatedFolder) {
    internal val verified = HashSet<String>()
    @Volatile
    internal var failed = false
    val total: Int get() = folder.files.size
}

enum class FolderStep { WAITING, LAST, FAILED }

class ReceiveSession(
    val id: String,
    val sender: SenderKey,
    val request: IncomingRequest,
    val files: LinkedHashMap<String, IncomingFile>,
    createdAt: Long,
    val folder: FolderStage? = null,
) {
    @Volatile
    var lastActivity: Long = createdAt
        internal set
    internal var inFlight: Int = 0

    fun snapshot(): ReceiveSnapshot = ReceiveSnapshot(
        sessionId = id,
        requestId = request.requestId,
        senderAlias = request.senderAlias,
        senderFingerprint = sender.fingerprint,
        files = files.values.map { FileSnapshot(it.id, it.safeName, it.dto.size, it.status, it.bytesReceived, it.location, it.folderPath?.relativePath) },
    )
}

data class FileSnapshot(
    val fileId: String,
    val fileName: String,
    val size: Long,
    val status: TransferStatus,
    val bytesReceived: Long,
    val location: String?,
    val relativePath: String? = null,
)

data class ReceiveSnapshot(
    val sessionId: String,
    /** 승인 요청 ID(기록 항목 ID를 이어 붙이는 데 쓴다). */
    val requestId: String,
    val senderAlias: String,
    val senderFingerprint: String,
    val files: List<FileSnapshot>,
) {
    val totalBytes: Long get() = files.sumOf { it.size }
    val receivedBytes: Long get() = files.sumOf { it.bytesReceived }
}

class PendingApproval(
    val request: IncomingRequest,
    val sender: SenderKey,
    val files: List<Pair<FileDto, String>>,
    val future: CompletableFuture<ApprovalDecision>,
    val folder: ValidatedFolder? = null,
)

sealed class UploadAuth {
    data class Ok(val session: ReceiveSession, val file: IncomingFile) : UploadAuth()
    data class Rejected(val status: Int, val message: String) : UploadAuth()
}

/**
 * 수신 세션 상태(§4.3·§4.4). 모든 메서드는 스레드 안전하다(병렬 upload 대비).
 * - 수신 세션은 동시에 하나(승인 대기 포함). 다른 prepare-upload는 409.
 * - upload는 세션 ID(다르면 409), 보낸 IP·클라이언트 인증서(다르면 403), 파일 ID·토큰(틀리면 403)을 확인한다.
 */
class ReceiveSessionManager(
    private val random: SecureRandom = SecureRandom(),
) {
    private var pending: PendingApproval? = null
    private var active: ReceiveSession? = null
    private val prepareHits = HashMap<InetAddress, ArrayDeque<Long>>() // kotlin.collections.ArrayDeque

    @Synchronized
    fun activeSession(): ReceiveSession? = active

    @Synchronized
    fun pendingApproval(): PendingApproval? = pending

    /** 같은 IP에서 10초에 5회 넘는 prepare-upload면 false(429). */
    @Synchronized
    fun allowPrepare(address: InetAddress, now: Long): Boolean {
        val q = prepareHits.getOrPut(address) { ArrayDeque() }
        while (q.isNotEmpty() && now - q.first() >= Protocol.RATE_LIMIT_WINDOW_MS) q.removeFirst()
        q.addLast(now)
        if (prepareHits.size > 256) prepareHits.entries.removeIf { it.value.isEmpty() || now - it.value.last() >= Protocol.RATE_LIMIT_WINDOW_MS }
        return q.size <= Protocol.RATE_LIMIT_MAX
    }

    /** 승인 대기 자리를 잡는다. 이미 다른 세션·승인 대기가 있으면 false(409). */
    @Synchronized
    fun reservePending(p: PendingApproval): Boolean {
        if (pending != null || active != null) return false
        pending = p
        return true
    }

    @Synchronized
    fun clearPending(p: PendingApproval) {
        if (pending === p) pending = null
    }

    /** 승인된 요청으로 세션을 만든다(파일마다 무작위 토큰). */
    @Synchronized
    fun activate(p: PendingApproval, now: Long): ReceiveSession {
        check(pending === p) { "approval is no longer pending" }
        pending = null
        val files = LinkedHashMap<String, IncomingFile>()
        p.files.forEachIndexed { i, (dto, safeName) -> files[dto.id] = IncomingFile(i, dto, safeName, newToken(), p.folder?.files?.get(dto.id)) }
        val session = ReceiveSession(UUID.randomUUID().toString(), p.sender, p.request, files, now, p.folder?.let { FolderStage(it) })
        active = session
        return session
    }

    fun tokens(session: ReceiveSession): Map<String, String> = session.files.mapValues { it.value.token }

    @Synchronized
    fun authorizeUpload(
        sessionId: String,
        fileId: String,
        token: String,
        sender: SenderKey,
        declaredLength: Long?,
        chunked: Boolean,
        now: Long,
    ): UploadAuth {
        val session = active
        if (session == null || session.id != sessionId) return UploadAuth.Rejected(409, "no such session")
        if (!session.sender.matches(sender)) return UploadAuth.Rejected(403, "sender mismatch")
        val file = session.files[fileId] ?: return UploadAuth.Rejected(403, "unknown file")
        if (!constantTimeEquals(file.token, token)) return UploadAuth.Rejected(403, "invalid token")
        if (!chunked && declaredLength != file.dto.size) return UploadAuth.Rejected(400, "content-length must equal file size")
        if (file.status.state != TransferState.WAITING_FOR_APPROVAL) return UploadAuth.Rejected(409, "file already handled")
        val t = TransferStateMachine.transition(file.status, TransferState.TRANSFERRING)
        if (t !is Transition.Applied) return UploadAuth.Rejected(409, "file already handled")
        file.status = t.status
        session.inFlight++
        session.lastActivity = now
        return UploadAuth.Ok(session, file)
    }

    /** 파일 상태를 상태 머신 규칙으로 바꾼다. 적용되면 true. */
    @Synchronized
    fun update(file: IncomingFile, target: TransferState, error: ErrorCode? = null): Boolean {
        val t = TransferStateMachine.transition(file.status, target, error)
        if (t is Transition.Applied) {
            file.status = t.status
            return true
        }
        return false
    }

    /**
     * 폴더 파일 하나가 크기·SHA-256 확인을 마쳤다. 이 묶음의 마지막이면 [FolderStep.LAST](반영할 차례),
     * 아직 남았으면 [FolderStep.WAITING], 폴더가 이미 실패·취소됐으면 [FolderStep.FAILED].
     */
    @Synchronized
    fun stageFolderFile(session: ReceiveSession, file: IncomingFile): FolderStep {
        val st = session.folder ?: return FolderStep.FAILED
        if (st.failed || file.status.state != TransferState.VERIFYING) return FolderStep.FAILED
        file.staged = true
        st.verified += file.id
        return if (st.verified.size >= st.total) FolderStep.LAST else FolderStep.WAITING
    }

    /** 반영을 마친 폴더 파일을 한꺼번에 COMPLETED로. 하나라도 VERIFYING이 아니면(그 사이 취소) 아무것도 바꾸지 않고 false. */
    @Synchronized
    fun completeFolder(session: ReceiveSession, locations: Map<String, String>): Boolean {
        val st = session.folder ?: return false
        val folderFiles = session.files.values.filter { it.folderPath != null }
        if (st.failed || folderFiles.any { it.status.state != TransferState.VERIFYING || it.id !in locations }) return false
        for (f in folderFiles) {
            f.location = locations[f.id]
            val t = TransferStateMachine.transition(f.status, TransferState.COMPLETED)
            if (t is Transition.Applied) f.status = t.status
        }
        return true
    }

    /** 폴더를 실패로: 끝나지 않은 폴더 파일을 모두 FAILED([error])로. 이미 실패였으면 false. */
    @Synchronized
    fun failFolder(session: ReceiveSession, error: ErrorCode): Boolean {
        val st = session.folder ?: return false
        if (st.failed) return false
        st.failed = true
        for (f in session.files.values) {
            if (f.folderPath != null && !f.isSettled) {
                val t = TransferStateMachine.transition(f.status, TransferState.FAILED, error)
                if (t is Transition.Applied) f.status = t.status
            }
        }
        return true
    }

    @Synchronized
    fun touch(session: ReceiveSession, now: Long) {
        session.lastActivity = now
    }

    /** upload 하나가 끝났다. 세션의 모든 파일이 정리되면 세션을 닫고 true. */
    @Synchronized
    fun uploadFinished(session: ReceiveSession, now: Long): Boolean {
        session.inFlight = maxOf(0, session.inFlight - 1)
        session.lastActivity = now
        return closeIfSettled(session)
    }

    @Synchronized
    fun closeIfSettled(session: ReceiveSession): Boolean {
        if (active === session && session.inFlight == 0 && session.files.values.all { it.isSettled }) {
            active = null
            return true
        }
        return false
    }

    /**
     * 세션(또는 승인 대기)을 취소한다. sessionId가 null이면 보낸 쪽이 일치하는 것을 취소한다.
     * sender가 null이면 수신 측 사용자의 취소(무조건).
     * 반환: 취소된 세션/승인 대기, 또는 보낸 쪽 불일치면 [CancelResult.Forbidden].
     */
    @Synchronized
    fun cancel(sessionId: String?, sender: SenderKey?, error: ErrorCode = ErrorCode.TRANSFER_CANCELLED): CancelResult {
        // pending과 active는 동시에 존재하지 않는다(reservePending/activate 규칙).
        val p = pending
        if (p != null) {
            if (sender != null && !p.sender.matches(sender)) return CancelResult.Forbidden
            pending = null
            return CancelResult.Pending(p)
        }
        val s = active ?: return CancelResult.Nothing
        if (sessionId != null && sessionId != s.id) return CancelResult.Nothing
        if (sender != null && !s.sender.matches(sender)) return CancelResult.Forbidden
        markUnsettled(s, TransferState.CANCELLED, error)
        active = null
        return CancelResult.Session(s)
    }

    /** 오래 쉬는 세션(진행 중 upload 없음)을 TRANSFER_INTERRUPTED로 닫는다. */
    @Synchronized
    fun expireIdle(now: Long, idleMs: Long): ReceiveSession? {
        val s = active ?: return null
        if (s.inFlight > 0 || now - s.lastActivity < idleMs) return null
        markUnsettled(s, TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)
        active = null
        return s
    }

    private fun markUnsettled(s: ReceiveSession, target: TransferState, error: ErrorCode) {
        for (f in s.files.values) {
            if (!f.isSettled) {
                val t = TransferStateMachine.transition(f.status, target, error)
                if (t is Transition.Applied) f.status = t.status
            }
        }
    }

    private fun newToken(): String {
        val b = ByteArray(16)
        random.nextBytes(b)
        return Hashing.hex(b)
    }

    private fun constantTimeEquals(a: String, b: String): Boolean =
        MessageDigest.isEqual(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8))
}

sealed class CancelResult {
    data object Nothing : CancelResult()
    data object Forbidden : CancelResult()
    data class Pending(val pending: PendingApproval) : CancelResult()
    data class Session(val session: ReceiveSession) : CancelResult()
}
