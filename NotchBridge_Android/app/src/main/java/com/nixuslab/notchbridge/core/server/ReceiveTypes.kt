package com.nixuslab.notchbridge.core.server

import com.nixuslab.notchbridge.core.folder.FolderSummary
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.util.concurrent.CompletableFuture

enum class TrustLevel { TRUSTED, UNKNOWN, REVOKED }

/** [relativePath]: 폴더 안 파일이면 manifest의 상대 경로(NFC, 루트 포함), 낱개 파일이면 null. */
data class IncomingFileSummary(
    val fileId: String,
    val fileName: String,
    val size: Long,
    val mimeType: String,
    val relativePath: String? = null,
    val folderRoot: String? = null,
)

/** 승인 프롬프트에 보여 줄 수신 요청. `fingerprint`는 TLS에서 관측한 값(JSON의 주장값이 아님). */
data class IncomingRequest(
    val requestId: String,
    val senderAlias: String,
    val senderModel: String?,
    val senderDeviceType: String,
    val fingerprint: String,
    val claimedFingerprint: String,
    val address: String,
    val senderPort: Int?,
    val trust: TrustLevel,
    val files: List<IncomingFileSummary>,
    /** 폴더 묶음 요약(v0.1.3 B4) — 승인 창에 "폴더 X · 파일 N개 · 크기"로 보인다. */
    val folders: List<FolderSummary> = emptyList(),
    /** 보낸 쪽의 폴더 batchId(기록·로그 전용 — 경로에 쓰지 않는다). */
    val folderBatchId: String? = null,
) {
    val shortCode: String get() = Hashing.shortCode(fingerprint)
    val fileCount: Int get() = files.size
    val totalBytes: Long get() = files.sumOf { it.size }
    /** 폴더 밖의 낱개 파일. */
    val looseFiles: List<IncomingFileSummary> get() = files.filter { it.relativePath == null }

    /** JSON에 적힌 지문이 실제 클라이언트 인증서와 다르면 true(경고 표시용). */
    val fingerprintMismatch: Boolean get() = !Hashing.fingerprintEquals(fingerprint, claimedFingerprint)
}

sealed class ApprovalDecision {
    data class Accept(val trustSender: Boolean) : ApprovalDecision()
    data object Reject : ApprovalDecision()
    data object Timeout : ApprovalDecision()
    data object Cancelled : ApprovalDecision()
}

/**
 * 묻지 않고 받는가(v0.1.4 B2 수리 — 사용자 결정): 신뢰한 기기의 파일·폴더는 바로 받는다.
 * 처음 보는 기기·차단한 기기·알린 지문과 인증서 지문이 다른 요청은 이전처럼 묻거나 거절한다.
 */
fun acceptsWithoutAsking(trust: TrustLevel, fingerprintMismatch: Boolean): Boolean = trust == TrustLevel.TRUSTED && !fingerprintMismatch

/** UI(또는 테스트 훅)가 승인/거절을 알리는 손잡이. 처음 한 번만 효력이 있다. */
class ApprovalHandle internal constructor(private val future: CompletableFuture<ApprovalDecision>) {
    fun accept(trustSender: Boolean = false): Boolean = future.complete(ApprovalDecision.Accept(trustSender))
    fun reject(): Boolean = future.complete(ApprovalDecision.Reject)
    val isDone: Boolean get() = future.isDone
}

/** POST /register로 우리를 찾은 기기. */
data class PeerContact(val info: RegisterDto, val address: InetAddress, val tlsFingerprint: String) {
    val port: Int get() = info.port ?: Protocol.DEFAULT_PORT
}

data class CommitRequest(
    val sessionId: String,
    val fileId: String,
    val safeName: String,
    val mimeType: String,
    val size: Long,
    /** sha256이 주어져 검증까지 마쳤으면 true, 없으면 크기만 확인. */
    val sha256Verified: Boolean,
    val sha256: String,
    val partial: File,
    val modified: String?,
    /**
     * 폴더 파일이면 받는 곳 아래 하위 경로(`<최종 루트>/<하위>…`, NFC, `/` 구분, 앞뒤 `/` 없음) — 이미 경로 규칙 검사를 마쳤다.
     * null이면 낱개 파일(지금처럼 받는 폴더에 평탄하게).
     */
    val relativeDir: String? = null,
    /** manifest의 루트 이름(최종 이름 `Root (1)`이 아닌 보낸 이름). */
    val folderRoot: String? = null,
)

/** 저장 공간 부족(500 + STORAGE_INSUFFICIENT). */
class StorageFullException(message: String, cause: Throwable? = null) : IOException(message, cause)

enum class SessionEndReason { COMPLETED, CANCELLED_BY_SENDER, CANCELLED_BY_RECEIVER, IDLE_TIMEOUT, SERVER_STOPPED }

/** 수신 서버가 앱(또는 테스트)에 묻고 알리는 통로. 콜백은 서버 작업 스레드에서 불린다. */
interface ReceiveDelegate {
    fun trustLevel(fingerprint: String): TrustLevel
    fun onPeerRegistered(peer: PeerContact) {}

    /** 승인 프롬프트를 띄운다. 서버는 최대 approvalTimeout 동안 기다린다. 블로킹하지 말 것. */
    fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle)
    fun onApprovalFinished(request: IncomingRequest, decision: ApprovalDecision) {}

    /** 저장에 쓸 수 있는 바이트 수. */
    fun availableBytes(): Long

    /** 검증을 마친 .partial을 최종 위치로 옮기고 위치(URI 문자열 등)를 돌려준다. */
    @Throws(IOException::class)
    fun commit(request: CommitRequest): String

    /**
     * 폴더 루트의 최종 이름(§4): 받는 곳에 이미 있으면(대소문자 무시) `Root (1)`, `(2)`… — 덮어쓰기·병합 없음.
     * [taken]은 같은 묶음에서 이미 고른 이름(소문자). 모든 파일이 확인된 뒤, 반영 직전에 한 번 불린다.
     */
    fun uniqueFolderRoot(root: String, taken: Set<String>): String = root

    /** 폴더 반영 중 실패: 이번 묶음에서 [commit]으로 넣었던 항목을 지운다(최선 노력). */
    fun discard(location: String) {}

    fun onSessionStarted(snapshot: ReceiveSnapshot) {}
    fun onFileStatus(sessionId: String, fileId: String, status: TransferStatus, location: String?) {}
    fun onProgress(sessionId: String, fileId: String, bytes: Long, size: Long) {}
    fun onSessionEnded(snapshot: ReceiveSnapshot, reason: SessionEndReason) {}
}
