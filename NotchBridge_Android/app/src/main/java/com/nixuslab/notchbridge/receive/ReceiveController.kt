package com.nixuslab.notchbridge.receive

import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.server.ApprovalDecision
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.PeerContact
import com.nixuslab.notchbridge.core.server.PortConflictException
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.server.SessionEndReason
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.notify.Notifications
import com.nixuslab.notchbridge.platform.StorageInfo
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.flow.MutableStateFlow

/** 수신 서버의 수명과 앱 상태(승인 프롬프트, 진행률, 기록, 알림)를 잇는다. */
class ReceiveController(private val graph: AppGraph) : ReceiveDelegate {
    sealed class State {
        data object Off : State()
        data object Starting : State()
        data class On(val port: Int, val portConflict: Boolean) : State()
        data class Failed(val code: ErrorCode, val detail: String) : State()
    }

    data class PendingUi(val request: IncomingRequest, val handle: ApprovalHandle, val receivedAt: Long)

    private val tag = NbLog.TAG_RECEIVE
    private val context = graph.app
    private val saver = MediaStoreSaver(context)
    private val lock = Any()

    @Volatile
    private var server: LocalSendServer? = null
    private val sessionToRequest = ConcurrentHashMap<String, String>()
    private val sizeOnly = ConcurrentHashMap.newKeySet<String>()
    /** 폴더 파일이 실제로 들어간 하위 경로(`Root (1)/sub`) — 기록 note에 남긴다. */
    private val savedDirs = ConcurrentHashMap<String, String>()

    @Volatile
    private var lastNotify = 0L

    /** 진행 화면 스냅샷은 세션의 모든 파일을 훑으므로(폴더는 최대 10,000개) 짧게 모아서 만든다. */
    @Volatile
    private var lastSessionRefresh = 0L

    private fun refreshSession() {
        val now = System.currentTimeMillis()
        if (now - lastSessionRefresh < 300) return
        lastSessionRefresh = now
        server?.activeSnapshot()?.let { session.value = it }
    }

    val state = MutableStateFlow<State>(State.Off)
    val pending = MutableStateFlow<PendingUi?>(null)
    val session = MutableStateFlow<ReceiveSnapshot?>(null)

    fun advertisedPort(): Int = (if (server != null) lastStart?.port else null) ?: (state.value as? State.On)?.port ?: Protocol.DEFAULT_PORT

    /** 사용자가 받기를 켰는지(서버는 보낼 목록 때문에만 켜져 있을 수도 있다). */
    @Volatile
    private var userReceiving = false
    /** 보낼 목록(가져가기)을 쓰는 송신 수 — 0보다 크면 받기를 꺼도 서버를 목록용으로 남긴다(v0.1.3 B3). */
    private var outboxUsers = 0
    private var discoveryHeld = false
    private var lastStart: com.nixuslab.notchbridge.core.server.ServerStart? = null

    /** 잠금 안에서 서버를 준비한다. 실패하면 상태를 Failed로 두고 false. */
    private fun ensureServerLocked(): Boolean {
        if (server != null) return true
        val identity = try {
            graph.identityBlocking()
        } catch (e: Exception) {
            NbLog.e(tag, "identity unavailable", e)
            state.value = State.Failed(ErrorCode.PERMISSION_DENIED, "인증서를 준비하지 못했습니다")
            return false
        }
        val s = LocalSendServer(identity, { graph.selfDevice(identity) }, this, graph.partialDir,
            com.nixuslab.notchbridge.core.server.ServerConfig(requirePairing = true))
        s.outbox = graph.outbox
        s.messages = graph.message.center
        s.workspaceHost = graph.workspaceHost
        s.displayInbound = graph.displayInbound
        s.usbLinked = { graph.usb.doorFor(it) != null }
        s.acceptUploads = userReceiving
        try {
            val r = s.start()
            server = s
            lastStart = r
            if (r.portConflict) NbLog.w(tag, "PORT_CONFLICT: ${Protocol.DEFAULT_PORT} busy, using ${r.port}")
            return true
        } catch (e: PortConflictException) {
            state.value = State.Failed(ErrorCode.PORT_CONFLICT, e.message ?: "")
        } catch (e: IOException) {
            NbLog.e(tag, "server start failed", e)
            state.value = State.Failed(ErrorCode.NETWORK_UNREACHABLE, e.message ?: "")
        }
        return false
    }

    /** 사용자가 받기를 켠다. 백그라운드 스레드에서 호출한다. */
    fun start() {
        synchronized(lock) {
            if (userReceiving && server != null) return
            userReceiving = true
            state.value = State.Starting
            if (!ensureServerLocked()) {
                userReceiving = false
                return
            }
            server?.acceptUploads = true
            val r = lastStart!!
            state.value = State.On(r.port, r.portConflict)
            if (!discoveryHeld) {
                discoveryHeld = true
                graph.discovery.acquire()
            }
        }
        refreshOngoing(force = true)
    }

    /** 사용자가 받기를 끈다. 보낼 목록을 쓰는 송신이 있으면 서버는 목록용으로 남기고 받기 요청만 거절한다. */
    fun stop() {
        val (s, release) = synchronized(lock) {
            userReceiving = false
            val release = discoveryHeld.also { discoveryHeld = false }
            if (outboxUsers > 0) {
                server?.acceptUploads = false
                server?.cancelActive()
                null to release
            } else {
                server.also { server = null } to release
            }
        }
        s?.stop()
        if (release) graph.discovery.release()
        pending.value = null
        session.value = null
        Notifications.cancelApproval(context)
        if (state.value !is State.Failed || s != null) state.value = State.Off
    }

    /** 보낼 목록에 올리는 동안 서버를 켜 둔다(받기가 꺼져 있으면 받기 요청은 거절). 서버를 켜지 못하면 false. */
    fun acquireOutbox(): Boolean = synchronized(lock) {
        outboxUsers++
        if (!ensureServerLocked()) {
            outboxUsers--
            return false
        }
        true
    }

    fun releaseOutbox() {
        val s = synchronized(lock) {
            outboxUsers = (outboxUsers - 1).coerceAtLeast(0)
            if (outboxUsers == 0 && !userReceiving) server.also { server = null } else null
        }
        s?.stop()
    }

    val isRunning: Boolean get() = server != null

    fun cancelActiveSession() {
        server?.cancelActive()
    }

    /** UI·알림에서 승인/거절. 이미 끝난 요청이면 무시한다. */
    fun resolve(requestId: String, accept: Boolean, trustSender: Boolean) {
        val p = pending.value ?: return
        if (p.request.requestId != requestId) return
        if (accept) p.handle.accept(trustSender) else p.handle.reject()
    }

    // ---------- ReceiveDelegate ----------

    override fun trustLevel(fingerprint: String): TrustLevel = when {
        graph.trustStore.isRevoked(fingerprint) -> TrustLevel.REVOKED
        graph.trustStore.isTrusted(fingerprint) -> TrustLevel.TRUSTED
        else -> TrustLevel.UNKNOWN
    }

    override fun onPeerRegistered(peer: PeerContact) {
        graph.discovery.addPeer(
            DiscoveredPeer(
                fingerprint = peer.tlsFingerprint.uppercase(),
                alias = peer.info.alias,
                deviceModel = peer.info.deviceModel,
                deviceType = Protocol.normalizeDeviceType(peer.info.deviceType),
                host = peer.address.hostAddress ?: "",
                port = peer.port,
                protocol = peer.info.protocol ?: Protocol.PROTOCOL_HTTPS,
                version = peer.info.version,
                lastSeen = System.currentTimeMillis(),
            ),
        )
    }

    override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) {
        val now = System.currentTimeMillis()
        val hasFolder = request.folders.isNotEmpty()
        graph.historyStore.upsertAll(
            request.files.mapIndexed { i, it ->
                TransferRecord(
                    id = recordId(request.requestId, it.fileId),
                    direction = Direction.RECEIVE,
                    peerAlias = request.senderAlias,
                    peerFingerprint = request.fingerprint,
                    fileName = it.fileName,
                    size = it.size,
                    state = TransferState.WAITING_FOR_APPROVAL,
                    // 같은 요청의 파일은 순서대로(폴더 묶음 안 정렬용).
                    createdAt = if (hasFolder) now + i else now,
                    updatedAt = now,
                    mimeType = it.mimeType,
                    jobId = if (hasFolder) request.requestId else null,
                    relativePath = it.relativePath,
                    folderRoot = it.folderRoot,
                )
            },
        )
        if (com.nixuslab.notchbridge.core.server.acceptsWithoutAsking(request.trust, request.fingerprintMismatch)) {
            // 신뢰한 기기: 묻지 않고 받는다. 받는 중·완료는 알림과 기록에 그대로 보인다(진행 중 알림의 "취소"로 멈출 수 있다).
            NbLog.i(tag, "accepting ${request.files.size} file(s) from a trusted device without asking")
            handle.accept(false)
            return
        }
        pending.value = PendingUi(request, handle, now)
        Notifications.showApproval(context, request)
    }

    override fun onApprovalFinished(request: IncomingRequest, decision: ApprovalDecision) {
        if (pending.value?.request?.requestId == request.requestId) pending.value = null
        // 거절·시간 초과로 전송이 시작되지 않았다 — 앱을 닫은 상태였으면 끝낸다(수락이면 전송이 끝날 때 끝낸다).
        if (decision !is ApprovalDecision.Accept) ReceiveService.transferEnded(context)
        Notifications.cancelApproval(context)
        if (decision is ApprovalDecision.Accept) {
            if (decision.trustSender) {
                graph.trustPeer(request.fingerprint, request.senderAlias, request.senderModel, request.senderDeviceType, request.address, request.senderPort)
            }
            return
        }
        val (code, note) = when (decision) {
            ApprovalDecision.Reject -> ErrorCode.CONNECTION_REJECTED to "거절함"
            ApprovalDecision.Timeout -> ErrorCode.CONNECTION_REJECTED to "60초 안에 응답하지 않아 거절됨"
            else -> ErrorCode.TRANSFER_CANCELLED to "보낸 쪽이 취소함"
        }
        val now = System.currentTimeMillis()
        request.files.forEach { f ->
            graph.historyStore.update(recordId(request.requestId, f.fileId)) {
                it.copy(state = TransferState.CANCELLED, errorCode = code, note = note, updatedAt = now)
            }
        }
    }

    override fun availableBytes(): Long = StorageInfo.availableBytes(context)

    override fun commit(request: CommitRequest): String {
        val saved = saver.save(request)
        if (!request.sha256Verified) sizeOnly += "${request.sessionId}:${request.fileId}"
        request.relativeDir?.let { savedDirs["${request.sessionId}:${request.fileId}"] = it }
        return saved.uri.toString()
    }

    override fun uniqueFolderRoot(root: String, taken: Set<String>): String = saver.uniqueFolderRoot(root, taken)

    override fun discard(location: String) {
        saver.delete(android.net.Uri.parse(location))
    }

    override fun onSessionStarted(snapshot: ReceiveSnapshot) {
        sessionToRequest[snapshot.sessionId] = snapshot.requestId
        session.value = snapshot
        refreshOngoing(force = true)
    }

    override fun onFileStatus(sessionId: String, fileId: String, status: TransferStatus, location: String?) {
        val requestId = sessionToRequest[sessionId] ?: return
        val key = "$sessionId:$fileId"
        val sizeOnlyNote = if (status.state == TransferState.COMPLETED && sizeOnly.remove(key)) "크기만 확인됨(sha256 없음)" else null
        val dir = if (status.state == TransferState.COMPLETED) savedDirs.remove(key) else null
        if (status.state == TransferState.FAILED || status.state == TransferState.CANCELLED) savedDirs.remove(key)
        graph.historyStore.update(recordId(requestId, fileId)) {
            val note = when {
                dir != null -> "저장 위치: ${MediaStoreSaver.FOLDER_BASE}/$dir/" + (sizeOnlyNote?.let { n -> " · $n" } ?: "")
                it.relativePath != null && status.state == TransferState.FAILED ->
                    "폴더 전체가 확인·반영되지 않아 이 폴더는 저장하지 않았습니다(일부만 받은 폴더는 남기지 않음)"
                else -> sizeOnlyNote
            }
            it.copy(
                state = status.state,
                errorCode = status.errorCode,
                location = location ?: it.location,
                note = note ?: it.note,
                updatedAt = System.currentTimeMillis(),
            )
        }
        refreshSession()
    }

    override fun onProgress(sessionId: String, fileId: String, bytes: Long, size: Long) {
        refreshSession()
        refreshOngoing(force = false)
    }

    override fun onSessionEnded(snapshot: ReceiveSnapshot, reason: SessionEndReason) {
        sessionToRequest.remove(snapshot.sessionId)
        session.value = null
        refreshOngoing(force = true)
        Notifications.showReceiveResult(context, snapshot, reason)
        // 앱을 닫은 뒤 이 전송 때문에 남아 있었다면 이제 끝낸다(v0.1.4 B2 수리).
        ReceiveService.transferEnded(context)
    }

    private fun refreshOngoing(force: Boolean) {
        val now = System.currentTimeMillis()
        if (!force && now - lastNotify < 700) return
        lastNotify = now
        if (server != null) Notifications.updateReceiving(context, state.value, session.value)
    }

    companion object {
        fun recordId(requestId: String, fileId: String) = "r:$requestId:$fileId"
    }
}
