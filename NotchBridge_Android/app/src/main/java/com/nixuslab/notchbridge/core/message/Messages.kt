package com.nixuslab.notchbridge.core.message

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.store.JsonFileStore
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer

/**
 * 텍스트 메시지(v0.1.3 B11) — 신뢰한 기기 사이에서 글(보고서·로그·코드)을 원문 그대로 주고받는다.
 *
 * 계약: docs/release/v0.1.3_B11/MESSAGE_PROTOCOL_CONTRACT.md, 공통 벡터 NotchBridge_Shared/contracts/message_vectors.json
 * (Mac Swift `BridgeMessage.swift`, Windows Rust `nb-localsend/src/message.rs`와 같은 규칙·같은 JSON 이름).
 * - 파일 전송(prepare-upload)과 다른 경로다: POST /api/notchbridge/v1/messages(밀어 넣기),
 *   GET …/messages/outbox + POST …/messages/ack(들어오는 연결이 막힌 PC가 가져가기). 같은 포트·같은 mTLS·같은 신뢰 기록.
 * - 본문은 손대지 않는다(다듬기·줄바꿈 변환·유니코드 정규화 없음). 받는 쪽이 UTF-8 바이트 수와 SHA-256을 확인하고
 *   저장한 뒤에만 확인 응답을 준다. 같은 id는 한 번만 저장하고, 같은 id에 다른 본문은 거부한다.
 * - 본문은 로그에 쓰지 않는다. 클립보드를 건드리지 않는다. 기록은 파일 전송 기록과 따로 둔다(messages.json).
 */
object MessageProtocol {
    const val PATH = "/api/notchbridge/v1/messages"
    const val PATH_OUTBOX = "/api/notchbridge/v1/messages/outbox"
    const val PATH_ACK = "/api/notchbridge/v1/messages/ack"
    const val VERSION = 1
    /** 본문 상한(UTF-8 바이트). 넘으면 자르지 않고 거부한다 — 화면이 파일로 보내기를 권한다. */
    const val MAX_TEXT_BYTES = 1 shl 20
    const val TITLE_LIMIT = 200
    const val KEEP = 500

    fun sha256(body: String): String =
        MessageDigest.getInstance("SHA-256").digest(body.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }

    fun byteCount(body: String): Int = body.toByteArray(Charsets.UTF_8).size

    fun newId(): String = UUID.randomUUID().toString().lowercase()
}

@Serializable
data class MessageDto(
    val version: Int = MessageProtocol.VERSION,
    val id: String,
    val body: String,
    val bytes: Long,
    val sha256: String,
    val title: String? = null,
    val createdAt: Long = 0,
    val senderAlias: String = "",
)

@Serializable
data class MessageAckDto(
    val id: String,
    val sha256: String,
    val persisted: Boolean = false,
    val duplicate: Boolean = false,
)

@Serializable
data class MessageOutboxDto(val messages: List<MessageDto> = emptyList())

@Serializable
enum class MessageDirection { OUTGOING, INCOMING }

/** 보낸 메시지의 상태. 받은 메시지는 저장된 뒤에만 기록되므로 항상 RECEIVED다. */
@Serializable
enum class MessageState {
    /** 상대가 가져가기를 기다린다(들어오는 연결이 막힌 PC). */
    QUEUED,
    CONNECTING,
    SENDING,
    /** 상대가 저장하고 확인 응답을 보냈다. */
    RECEIVED_AND_PERSISTED,
    FAILED,
    CANCELLED,
    /** 보냈지만 확인 응답을 받지 못했다 — 도착했는지 모른다. 같은 id로 다시 보내면 중복 없이 확인된다. */
    UNKNOWN_DELIVERY,
    RECEIVED;

    val isInFlight: Boolean get() = this == CONNECTING || this == SENDING
    val isActive: Boolean get() = isInFlight || this == QUEUED
}

@Serializable
data class MessageRecord(
    val id: String,
    val direction: MessageDirection,
    val peerFingerprint: String,
    val peerAlias: String,
    val title: String? = null,
    val body: String,
    val bytes: Long,
    val sha256: String,
    /** 보낸 쪽이 쓴 시각(ms). */
    val createdAt: Long,
    val sentAt: Long? = null,
    /** 보낸 메시지: 상대의 확인 응답 시각. 받은 메시지: 저장한 시각. */
    val ackedAt: Long? = null,
    /** 실제로 쓴 경로("local" · "usb" · "local-pull" …). */
    val route: String? = null,
    val state: MessageState,
    val retryCount: Int = 0,
    val error: String? = null,
) {
    fun dto(senderAlias: String) = MessageDto(MessageProtocol.VERSION, id, body, bytes, sha256, title, createdAt, senderAlias)

    /** 목록에 보일 시각: 받은 것은 저장한 시각, 보낸 것은 쓴 시각. */
    val listedAt: Long get() = if (direction == MessageDirection.INCOMING) ackedAt ?: createdAt else createdAt

    /** 목록의 한 줄 미리보기 — 첫 번째 비어 있지 않은 줄(본문은 그대로 둔다). */
    val preview: String
        get() = (body.lineSequence().firstOrNull { it.isNotBlank() } ?: body).trim().take(120)
}

enum class MessageRejection(val status: Int, val message: String) {
    INVALID_ID(400, "Invalid message id"),
    EMPTY(400, "Empty message"),
    TOO_LARGE(413, "Message too large"),
    SIZE_MISMATCH(400, "Size mismatch"),
    CHECKSUM_MISMATCH(422, "Checksum mismatch"),
    CONFLICT(409, "Message id conflict"),
    STORAGE(507, "Could not store message"),
}

object MessageRules {
    /** 받은 요청의 본문 검사 — 바이트 수·해시·상한. 본문 내용은 바꾸지 않는다. */
    fun validate(dto: MessageDto): MessageRejection? {
        val idOk = dto.id.isNotEmpty() && dto.id.length <= 64 && dto.id.all { (it in 'a'..'z') || (it in 'A'..'Z') || (it in '0'..'9') || it == '-' }
        if (!idOk) return MessageRejection.INVALID_ID
        val count = MessageProtocol.byteCount(dto.body)
        return when {
            count > MessageProtocol.MAX_TEXT_BYTES -> MessageRejection.TOO_LARGE
            count == 0 -> MessageRejection.EMPTY
            count.toLong() != dto.bytes -> MessageRejection.SIZE_MISMATCH
            !MessageProtocol.sha256(dto.body).equals(dto.sha256, ignoreCase = true) -> MessageRejection.CHECKSUM_MISMATCH
            else -> null
        }
    }

    /** 보내기 전 검사(화면용): 비었거나 상한을 넘으면 보내지 않는다 — 자르지 않는다. */
    fun sendProblem(body: String): MessageRejection? {
        val count = MessageProtocol.byteCount(body)
        return when {
            count == 0 -> MessageRejection.EMPTY
            count > MessageProtocol.MAX_TEXT_BYTES -> MessageRejection.TOO_LARGE
            else -> null
        }
    }
}

enum class MessageStored { NEW, DUPLICATE, CONFLICT }

/** 최근 500건을 JSON 파일에 둔다(파일 전송 기록과 따로). 원자적으로 쓴다. */
class MessageStore(file: File, private val onChange: (List<MessageRecord>) -> Unit = {}) {
    private val store = JsonFileStore(file, ListSerializer(MessageRecord.serializer())) { emptyList() }
    private val records = ArrayList<MessageRecord>()

    init {
        var changed = false
        store.load().forEach { r ->
            // 보내던 중에 앱이 끝났다 — 도착했는지 모른다.
            if (r.state.isInFlight) {
                records += r.copy(state = MessageState.UNKNOWN_DELIVERY, error = "INTERRUPTED"); changed = true
            } else {
                records += r
            }
        }
        if (changed) runCatching { store.save(records.toList()) }
    }

    @Synchronized
    fun all(): List<MessageRecord> = records.toList()

    @Synchronized
    fun get(id: String): MessageRecord? = records.firstOrNull { it.id == id }

    /**
     * 받은 메시지를 저장한다. 같은 id·같은 해시·같은 기기는 중복(다시 저장하지 않음), 그 밖의 같은 id는 충돌.
     * 디스크에 쓰지 못하면 던진다 — 확인 응답을 보내면 안 된다.
     */
    @Throws(IOException::class)
    fun storeIncoming(record: MessageRecord): MessageStored {
        val snapshot = synchronized(this) {
            records.firstOrNull { it.id == record.id }?.let { existing ->
                val same = existing.direction == MessageDirection.INCOMING && existing.sha256.equals(record.sha256, ignoreCase = true) &&
                    existing.peerFingerprint.equals(record.peerFingerprint, ignoreCase = true)
                return if (same) MessageStored.DUPLICATE else MessageStored.CONFLICT
            }
            records.add(0, record)
            trim()
            try {
                store.save(records.toList())
            } catch (e: IOException) {
                records.removeAll { it.id == record.id }
                throw e
            } catch (e: SerializationException) {
                records.removeAll { it.id == record.id }
                throw IOException(e)
            }
            records.toList()
        }
        onChange(snapshot)
        return MessageStored.NEW
    }

    fun upsert(record: MessageRecord) = mutate {
        val i = it.indexOfFirst { r -> r.id == record.id }
        if (i >= 0) it[i] = record else { it.add(0, record); trim() }
    }

    fun update(id: String, change: (MessageRecord) -> MessageRecord): MessageRecord? {
        var updated: MessageRecord? = null
        mutate {
            val i = it.indexOfFirst { r -> r.id == id }
            if (i >= 0) { it[i] = change(it[i]); updated = it[i] }
        }
        return updated
    }

    /** 기록을 지운다(보내는 중인 것은 지우지 않는다). 지운 id를 돌려준다. */
    fun remove(ids: Set<String>): List<String> {
        var gone: List<String> = emptyList()
        mutate {
            gone = it.filter { r -> r.id in ids && !r.state.isInFlight }.map { r -> r.id }
            it.removeAll { r -> r.id in gone }
        }
        return gone
    }

    /** 오래된 것부터 버린다 — 단, 아직 끝나지 않은 보내기는 남긴다. */
    private fun trim() {
        while (records.size > MessageProtocol.KEEP) {
            val i = records.indexOfLast { !it.state.isActive }
            if (i < 0) break
            records.removeAt(i)
        }
    }

    private fun mutate(block: (ArrayList<MessageRecord>) -> Unit) {
        val snapshot = synchronized(this) {
            block(records)
            val list = records.toList()
            try {
                store.save(list)
            } catch (e: IOException) {
                NbLog.w(NbLog.TAG_APP, "message store not saved", e)
            }
            list
        }
        onChange(snapshot)
    }
}

/** 서버가 메시지 경로를 넘기는 곳(엔진 쪽 규칙 — 화면·알림은 [onReceived]로 알린다). */
class MessageCenter(
    val store: MessageStore,
    private val localAlias: () -> String,
    private val aliasOf: (String) -> String?,
    private val clock: () -> Long = System::currentTimeMillis,
    private val outboxLifetimeMs: Long = 24L * 60 * 60 * 1000,
    private val onReceived: (MessageRecord) -> Unit = {},
) {
    data class Reply(val status: Int, val json: String? = null)

    private fun error(r: MessageRejection) = Reply(r.status, """{"message":"${r.message}"}""")

    /** 신뢰 확인은 호출한 쪽(서버)이 끝냈다. [route]는 "local" 등 실제 경로. */
    fun handle(method: String, path: String, body: String, fingerprint: String, route: String): Reply = when (method to path) {
        "POST" to MessageProtocol.PATH -> {
            val dto = runCatching { NbJson.decodeFromString(MessageDto.serializer(), body) }.getOrNull()
            if (dto == null) Reply(400, """{"message":"Invalid body"}""") else accept(dto, fingerprint, route).fold({ Reply(200, NbJson.encodeToString(MessageAckDto.serializer(), it)) }, { error(it) })
        }
        "GET" to MessageProtocol.PATH_OUTBOX -> Reply(200, NbJson.encodeToString(MessageOutboxDto.serializer(), MessageOutboxDto(outbox(fingerprint))))
        "POST" to MessageProtocol.PATH_ACK -> {
            val ack = runCatching { NbJson.decodeFromString(MessageAckDto.serializer(), body) }.getOrNull()
            when {
                ack == null -> Reply(400, """{"message":"Invalid body"}""")
                acknowledge(ack, fingerprint) -> Reply(200)
                else -> Reply(404, """{"message":"Unknown message"}""")
            }
        }
        else -> Reply(404)
    }

    class Outcome private constructor(val ack: MessageAckDto?, val rejection: MessageRejection?) {
        fun <T> fold(ok: (MessageAckDto) -> T, bad: (MessageRejection) -> T): T = if (ack != null) ok(ack) else bad(rejection!!)
        companion object {
            fun ok(a: MessageAckDto) = Outcome(a, null)
            fun bad(r: MessageRejection) = Outcome(null, r)
        }
    }

    /** 받은 메시지 하나를 검사·저장한다. 저장에 성공했을 때만 확인 응답. */
    fun accept(dto: MessageDto, fingerprint: String, route: String?): Outcome {
        MessageRules.validate(dto)?.let { return Outcome.bad(it) }
        val alias = aliasOf(fingerprint)?.takeIf { it.isNotEmpty() } ?: dto.senderAlias
        val record = MessageRecord(
            id = dto.id, direction = MessageDirection.INCOMING, peerFingerprint = fingerprint.uppercase(), peerAlias = alias,
            title = dto.title?.take(MessageProtocol.TITLE_LIMIT), body = dto.body, bytes = dto.bytes, sha256 = dto.sha256.lowercase(),
            createdAt = dto.createdAt, ackedAt = clock(), route = route, state = MessageState.RECEIVED,
        )
        return try {
            when (store.storeIncoming(record)) {
                MessageStored.NEW -> {
                    NbLog.i(NbLog.TAG_SERVER, "message received: ${record.bytes} bytes from ${fingerprint.take(8)}")
                    onReceived(record)
                    Outcome.ok(MessageAckDto(record.id, record.sha256, persisted = true))
                }
                MessageStored.DUPLICATE -> Outcome.ok(MessageAckDto(record.id, record.sha256, persisted = true, duplicate = true))
                MessageStored.CONFLICT -> Outcome.bad(MessageRejection.CONFLICT)
            }
        } catch (e: IOException) {
            NbLog.w(NbLog.TAG_SERVER, "message not stored", e)
            Outcome.bad(MessageRejection.STORAGE)
        }
    }

    /** 이 기기 앞으로 대기 중인 메시지(가져가기). 오래된 것은 실패로 바꾼다. */
    fun outbox(fingerprint: String): List<MessageDto> {
        val alias = localAlias()
        val now = clock()
        val live = ArrayList<MessageDto>()
        for (r in store.all()) {
            if (r.direction != MessageDirection.OUTGOING || r.state != MessageState.QUEUED || !r.peerFingerprint.equals(fingerprint, ignoreCase = true)) continue
            if (now - (r.sentAt ?: r.createdAt) < outboxLifetimeMs) live += r.dto(alias)
            else store.update(r.id) { it.copy(state = MessageState.FAILED, error = "DEVICE_OFFLINE") }
        }
        return live.sortedBy { it.createdAt }
    }

    fun acknowledge(ack: MessageAckDto, fingerprint: String): Boolean {
        val r = store.get(ack.id) ?: return false
        if (!ack.persisted || r.direction != MessageDirection.OUTGOING || !r.peerFingerprint.equals(fingerprint, ignoreCase = true) || !r.sha256.equals(ack.sha256, ignoreCase = true)) return false
        store.update(ack.id) { it.copy(state = MessageState.RECEIVED_AND_PERSISTED, ackedAt = clock(), route = "local-pull", error = null) }
        return true
    }

    /** 가져가기를 기다리는 메시지가 있는가(이 기기 앞으로 — null이면 아무 기기). */
    fun hasQueued(fingerprint: String? = null): Boolean =
        store.all().any { it.direction == MessageDirection.OUTGOING && it.state == MessageState.QUEUED && (fingerprint == null || it.peerFingerprint.equals(fingerprint, ignoreCase = true)) }
}
