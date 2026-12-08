package com.nixuslab.notchbridge.message

import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.message.MessageAckDto
import com.nixuslab.notchbridge.core.message.MessageCenter
import com.nixuslab.notchbridge.core.message.MessageDirection
import com.nixuslab.notchbridge.core.message.MessageDto
import com.nixuslab.notchbridge.core.message.MessageProtocol
import com.nixuslab.notchbridge.core.message.MessageRecord
import com.nixuslab.notchbridge.core.message.MessageRejection
import com.nixuslab.notchbridge.core.message.MessageRules
import com.nixuslab.notchbridge.core.message.MessageState
import com.nixuslab.notchbridge.core.message.MessageStore
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.notify.Notifications
import java.io.File
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/**
 * 텍스트 메시지(v0.1.3 B11) — 앱 쪽 흐름: 보내기(밀어 넣기 → 닿지 않는 Windows는 대기 목록), 받은 알림, 다시 보내기·취소·기록 지우기.
 * 엔진 규칙(검사·저장·중복 방지)은 [MessageCenter]에 있다. 본문은 로그·알림에 쓰지 않는다.
 * 화면이 꺼져 있어도 받는다 — 받기 서버(ReceiveService)가 켜져 있는 동안은 이 객체가 저장하고 알린다.
 */
class MessageController(private val graph: AppGraph) {
    val messages = MutableStateFlow<List<MessageRecord>>(emptyList())
    /** 아직 보지 않은 받은 텍스트 수 — 텍스트 목록을 열면 0. */
    val unread = MutableStateFlow(0)

    val store = MessageStore(File(graph.app.filesDir, "messages.json")) { messages.value = it }
    val center = MessageCenter(
        store = store,
        localAlias = { graph.deviceInfo.alias },
        aliasOf = { fp -> graph.trustStore.get(fp)?.alias },
        outboxLifetimeMs = OUTBOX_HOLD_MS,
        onReceived = { record ->
            unread.value = unread.value + 1
            Notifications.showMessage(graph.app, record.peerAlias, record.bytes)
        },
    )

    /** 보낼 텍스트가 모두 끝났을 때 [OutboxService]가 스스로 내리도록 서비스가 걸어 둔다(서비스가 foreground로 올라간 뒤에만). */
    @Volatile var onOutboxIdle: (() -> Unit)? = null

    /** 대기 목록 때문에 서버를 켜 둔 수(0 또는 1). */
    private var holdingOutbox = false
    private var watching = false
    private val lock = Any()

    init {
        messages.value = store.all()
        // 앱이 다시 켜졌다(v0.1.3 B13 수리): 대기 중이던 것은 실패로 바꾸지 않는다 — 24시간이 지난 것만 실패로 둔다.
        // 남은 것은 화면을 열 때(`resumeQueued`) 다시 대기 목록에 올린다. (보내던 중이던 것은 저장소가 읽을 때 '도착 확인 안 됨'으로 바꾼다.)
        expire(System.currentTimeMillis())
    }

    /** 보내는 중이거나 PC가 가져가기를 기다리는 텍스트가 있는가 — 그동안 [OutboxService]가 앱을 살려 둔다. */
    fun keepsOutboxService(): Boolean = keepsOutboxService(store.all())

    /**
     * 화면을 열었다 — 앱이 다시 켜진 뒤에도 대기 중인 텍스트가 있으면 대기 목록을 다시 열고 PC를 기다린다(v0.1.3 B13 수리).
     * 화면이 보이는 동안 부르므로 foreground service를 켤 수 있다.
     */
    fun resumeQueued() {
        if (!center.hasQueued()) return
        graph.scope.launch {
            if (holdOutbox()) {
                OutboxService.start(graph.app)
                watchOutbox()
            }
        }
    }

    fun markSeen() { unread.value = 0 }

    /** 보낼 수 없는 이유(없으면 null) — 화면이 보내기 전에 보인다. 자르지 않는다. */
    fun problem(body: String): String? = when (MessageRules.sendProblem(body)) {
        MessageRejection.EMPTY -> "보낼 내용이 없습니다."
        MessageRejection.TOO_LARGE -> "텍스트가 1 MB를 넘습니다 — 자르지 않고 보내려면 파일로 저장해 보내세요."
        else -> null
    }

    /** 글을 보낸다 — 본문은 그대로(다듬지 않는다). 돌려주는 값: 시작하지 못한 이유 또는 null. */
    fun send(body: String, fingerprint: String, alias: String): String? {
        problem(body)?.let { return it }
        if (!graph.trustStore.isTrusted(fingerprint)) return "신뢰한 기기에만 보낼 수 있습니다."
        val record = MessageRecord(
            id = MessageProtocol.newId(), direction = MessageDirection.OUTGOING, peerFingerprint = fingerprint.uppercase(), peerAlias = alias,
            body = body, bytes = MessageProtocol.byteCount(body).toLong(), sha256 = MessageProtocol.sha256(body),
            createdAt = System.currentTimeMillis(), state = MessageState.CONNECTING,
        )
        store.upsert(record)
        // PC(가져가기)로 보내면 끝날 때까지 앱을 살려 둔다 — 공유 화면이 바로 닫혀도 PC가 가져갈 때까지 기다린다(v0.1.3 B13 수리).
        if (pullCapable(fingerprint)) OutboxService.start(graph.app)
        graph.scope.launch { deliver(record.id) }
        return null
    }

    fun retry(id: String) {
        val r = store.get(id) ?: return
        if (r.direction != MessageDirection.OUTGOING || r.state !in RETRYABLE) return
        store.update(id) { it.copy(state = MessageState.CONNECTING, retryCount = it.retryCount + 1, error = null) }
        graph.scope.launch { deliver(id) }
    }

    fun cancel(id: String) {
        store.update(id) { if (it.direction == MessageDirection.OUTGOING && it.state == MessageState.QUEUED) it.copy(state = MessageState.CANCELLED) else it }
        releaseOutboxIfIdle()
        stopServiceIfIdle()
    }

    fun remove(ids: Set<String>) { store.remove(ids) }

    private fun deliver(id: String) {
        val record = store.get(id) ?: return
        val outcome = push(record)
        store.update(id) {
            val now = System.currentTimeMillis()
            when (outcome) {
                is Outcome.Acked -> it.copy(state = MessageState.RECEIVED_AND_PERSISTED, sentAt = now, ackedAt = now, route = outcome.route, error = null)
                is Outcome.Unknown -> it.copy(state = MessageState.UNKNOWN_DELIVERY, sentAt = now, route = outcome.route, error = "NO_ACK")
                is Outcome.Failed -> it.copy(state = MessageState.FAILED, sentAt = now, error = outcome.code)
                Outcome.Offline ->
                    // 닿지 않는 상대가 가져가기를 쓰는 기기(Windows)면 대기 목록에 둔다 — 그 PC가 확인하러 올 때 가져간다.
                    if (pullCapable(record.peerFingerprint) && holdOutbox()) it.copy(state = MessageState.QUEUED, sentAt = now, error = null)
                    else it.copy(state = MessageState.FAILED, sentAt = now, error = "DEVICE_OFFLINE")
            }
        }
        if (outcome is Outcome.Acked) NbLog.i(NbLog.TAG_APP, "message delivered: ${record.bytes} bytes to ${record.peerFingerprint.take(8)}")
        if (store.get(id)?.state == MessageState.QUEUED) watchOutbox() else stopServiceIfIdle()
    }

    private fun stopServiceIfIdle() {
        if (!keepsOutboxService()) onOutboxIdle?.invoke()
    }

    /** 24시간이 지난 대기는 실패로 둔다(계약과 같은 시간). */
    private fun expire(now: Long) {
        expiredQueued(store.all(), now).forEach { id -> store.update(id) { it.copy(state = MessageState.FAILED, error = "DEVICE_OFFLINE") } }
    }

    private sealed class Outcome {
        data class Acked(val route: String) : Outcome()
        data class Unknown(val route: String) : Outcome()
        data class Failed(val code: String) : Outcome()
        object Offline : Outcome()
    }

    private fun push(record: MessageRecord): Outcome {
        val identity = runCatching { graph.identityBlocking() }.getOrNull() ?: return Outcome.Failed("PERMISSION_DENIED")
        val endpoint = graph.resolveEndpoint(record.peerFingerprint) ?: return Outcome.Offline
        store.update(record.id) { it.copy(state = MessageState.SENDING) }
        val json = NbJson.encodeToString(MessageDto.serializer(), record.dto(graph.deviceInfo.alias))
        val r = graph.client(identity).extension(endpoint, record.peerFingerprint, "POST", MessageProtocol.PATH, json)
        val route = graph.routeLabel(endpoint.host)
        return when {
            !r.sent -> Outcome.Offline
            r.status == 200 -> {
                val ack = runCatching { NbJson.decodeFromString(MessageAckDto.serializer(), r.body) }.getOrNull()
                if (ack != null && ack.persisted && ack.id == record.id && ack.sha256.equals(record.sha256, ignoreCase = true)) Outcome.Acked(route) else Outcome.Unknown(route)
            }
            r.status == 0 -> Outcome.Unknown(route)
            r.status == 403 -> Outcome.Failed("UNTRUSTED_DEVICE")
            r.status == 404 -> Outcome.Failed("MESSAGE_UNSUPPORTED")
            r.status == 409 -> Outcome.Failed("MESSAGE_ID_CONFLICT")
            r.status == 413 -> Outcome.Failed("MESSAGE_TOO_LARGE")
            r.status == 422 -> Outcome.Failed("CHECKSUM_MISMATCH")
            r.status == 507 -> Outcome.Failed("RECEIVER_STORAGE")
            else -> Outcome.Failed("REJECTED")
        }
    }

    /** 가져가기를 쓰는 NotchBridge for Windows인지(모델 이름) 또는 이 폰의 목록을 확인해 간 적이 있는지 — 파일 보내기와 같은 기준. */
    private fun pullCapable(fingerprint: String): Boolean {
        val model = graph.trustStore.get(fingerprint)?.deviceModel ?: graph.discovery.peers.value[fingerprint.uppercase()]?.deviceModel
        return model?.contains("windows", ignoreCase = true) == true || graph.outbox.lastActivity(fingerprint) != null
    }

    private fun holdOutbox(): Boolean = synchronized(lock) {
        if (holdingOutbox) return true
        holdingOutbox = graph.receive.acquireOutbox()
        holdingOutbox
    }

    private fun releaseOutboxIfIdle() = synchronized(lock) {
        if (holdingOutbox && !center.hasQueued()) {
            holdingOutbox = false
            graph.receive.releaseOutbox()
        }
    }

    /** 대기 중인 메시지가 없어질 때까지(가져감·취소·시간 초과) 서버를 켜 둔다. 앱이 살아 있는 동안만이다(하나만 돈다). */
    private fun watchOutbox() {
        synchronized(lock) {
            if (watching) return
            watching = true
        }
        graph.scope.launch {
            try {
                while (center.hasQueued()) {
                    delay(2_000)
                    expire(System.currentTimeMillis())
                }
            } finally {
                synchronized(lock) { watching = false }
            }
            releaseOutboxIfIdle()
            stopServiceIfIdle()
        }
    }

    companion object {
        /** 대기 목록을 열어 두는 시간 — Mac·Windows와 같은 계약의 24시간(v0.1.3 B13 수리, 이전 10분). */
        const val OUTBOX_HOLD_MS = 24L * 60 * 60 * 1000

        /** 시간이 지나 실패로 둘 대기(보낸 텍스트 · QUEUED · [OUTBOX_HOLD_MS] 초과). */
        fun expiredQueued(records: List<MessageRecord>, now: Long): List<String> =
            records.filter { it.direction == MessageDirection.OUTGOING && it.state == MessageState.QUEUED && now - (it.sentAt ?: it.createdAt) > OUTBOX_HOLD_MS }
                .map { it.id }

        /** 앱을 살려 둘 텍스트가 있는가: 보내는 중이거나 PC가 가져가기를 기다리는 것. */
        fun keepsOutboxService(records: List<MessageRecord>): Boolean =
            records.any { it.direction == MessageDirection.OUTGOING && it.state.isActive }
        private val RETRYABLE = setOf(MessageState.FAILED, MessageState.UNKNOWN_DELIVERY, MessageState.CANCELLED, MessageState.QUEUED)

        /** 상태 문구(화면). */
        fun stateLabel(r: MessageRecord): String = when (r.state) {
            MessageState.RECEIVED -> "받음"
            MessageState.RECEIVED_AND_PERSISTED -> "상대가 받음"
            MessageState.CONNECTING, MessageState.SENDING -> "보내는 중"
            MessageState.QUEUED -> "PC가 가져가기를 기다림"
            MessageState.CANCELLED -> "취소됨"
            MessageState.UNKNOWN_DELIVERY -> "도착 확인 안 됨 — 다시 보내도 중복되지 않습니다"
            MessageState.FAILED -> failureLabel(r.error)
        }

        fun failureLabel(code: String?): String = when (code) {
            "UNTRUSTED_DEVICE" -> "실패 — 상대가 이 폰을 신뢰하지 않거나 받기가 꺼져 있습니다"
            "MESSAGE_UNSUPPORTED" -> "실패 — 상대 앱이 텍스트를 지원하지 않습니다(업데이트 필요)"
            "DEVICE_OFFLINE" -> "실패 — 상대 기기에 닿지 않습니다"
            "MESSAGE_TOO_LARGE" -> "실패 — 1 MB를 넘습니다"
            "CHECKSUM_MISMATCH" -> "실패 — 전송 중 내용이 달라졌습니다"
            "RECEIVER_STORAGE" -> "실패 — 받는 쪽이 저장하지 못했습니다"
            else -> "실패"
        }

        fun isProblem(r: MessageRecord) = r.state == MessageState.FAILED || r.state == MessageState.UNKNOWN_DELIVERY

        /** 방향 문장: "MacBook Pro(으)로 보냄" · "Windows PC에서 받음". */
        fun sentence(r: MessageRecord): String =
            if (r.direction == MessageDirection.OUTGOING) "${r.peerAlias}(으)로 보냄" else "${r.peerAlias}에서 받음"
    }
}
