package com.nixuslab.notchbridge.core.server

import com.nixuslab.notchbridge.core.protocol.FolderManifestDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable

/**
 * 보낼 목록(가져가기, v0.1.3 B3) — 들어오는 연결이 막힌 PC(회사 보안 프로그램의 방화벽 등)로 보내기.
 * Galaxy가 PC로 밀어 넣지 않고 목록에 올리면, PC(Windows Agent)가 지정 Galaxy 지문을 고정한 mTLS로 먼저 접속해 확인 → 승인 → 내려받기 → 결과를 알린다.
 * Mac(`BridgePull.swift`)·Rust(`nb-localsend` pull.rs)와 같은 계약(`/api/notchbridge/v1/inbox`). 신뢰한 기기만, 자기 앞 건만 보고 받는다.
 * 원본 경로는 알리지 않고 파일 id로만 고른다. 파일은 열 때마다 새 스트림이다(원본은 읽기만).
 */
object PullProtocol {
    const val PREFIX = "/api/notchbridge/v1/inbox"
    /** 이 시간 안에 목록을 확인해 간 기기는 가져가기로 보낸다. */
    const val CLIENT_FRESHNESS_MS = 20_000L
    /** 승인 뒤 이 시간 동안 요청이 없으면 끊긴 것으로 본다. */
    const val ACTIVITY_TIMEOUT_MS = 90_000L
}

@Serializable
data class PullFileDto(val id: String, val fileName: String, val size: Long, val fileType: String, val sha256: String)

/** `folder`(v0.1.3 B4): 목록을 확인한 기기가 마지막 확인에서 `caps=folder1`을 보냈을 때만 넣는다 — 아니면 키 없이(펼친 파일만). */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class PullOfferDto(
    val id: String,
    val senderAlias: String,
    val senderFingerprint: String,
    val files: List<PullFileDto>,
    val state: String,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val folder: FolderManifestDto? = null,
)

@Serializable
data class PullInboxDto(val offers: List<PullOfferDto>)

@Serializable
data class PullDecisionDto(val id: String, val accept: Boolean)

@Serializable
data class PullDoneDto(val id: String, val file: String, val ok: Boolean, val error: String? = null)

class OutboxFile(val id: String, val name: String, val size: Long, val mimeType: String, val sha256: String, val open: () -> InputStream)

class OutboxOffer(
    val id: String,
    /** 가져갈 기기(대문자 지문). */
    val fingerprint: String,
    val senderAlias: String,
    val senderFingerprint: String,
    val files: List<OutboxFile>,
    /** 폴더 구조(B4). 가져가는 기기가 folder1을 알렸을 때만 제안에 넣는다. */
    val folder: FolderManifestDto? = null,
) {
    @Volatile var decision: Boolean? = null
    /** 승인 시점에 구조(folder)를 실어 제안했는지 — false면 폴더도 "구조 없이" 펼쳐서 보낸 것. */
    @Volatile var structured: Boolean = false
    @Volatile var failure: String? = null
    val done: MutableSet<String> = ConcurrentHashMap.newKeySet()
    val served = ConcurrentHashMap<String, Long>()
    val isOpen: Boolean get() = failure == null && decision != false && done.size < files.size
    fun servedBytes(): Long = files.sumOf { minOf(served[it.id] ?: 0L, it.size) }

    fun dto(includeFolder: Boolean = false) = PullOfferDto(
        id, senderAlias, senderFingerprint,
        files.map { PullFileDto(it.id, it.name, it.size, it.mimeType, it.sha256) },
        if (decision == true) "accepted" else "offered",
        folder = if (includeFolder) folder else null,
    )
}

class Outbox(private val clock: () -> Long = System::currentTimeMillis) {
    private val offers = ConcurrentHashMap<String, OutboxOffer>()
    private val activity = ConcurrentHashMap<String, Long>()
    /** 기기별 마지막 목록 확인(`GET /inbox?caps=…`)에서 알린 기능. */
    private val caps = ConcurrentHashMap<String, Set<String>>()

    fun put(offer: OutboxOffer) { offers[offer.id] = offer }
    fun remove(id: String) { offers.remove(id) }
    fun get(id: String): OutboxOffer? = offers[id]
    val isEmpty: Boolean get() = offers.isEmpty()

    fun touch(fingerprint: String) { activity[fingerprint.uppercase()] = clock() }
    fun lastActivity(fingerprint: String): Long? = activity[fingerprint.uppercase()]

    /** 목록 확인 때마다 그 요청의 caps로 바꾼다(§1: "마지막 확인에서 folder1을 보냈을 때만"). */
    fun noteCaps(fingerprint: String, set: Set<String>) { caps[fingerprint.uppercase()] = set }

    fun supportsFolder(fingerprint: String): Boolean = caps[fingerprint.uppercase()]?.contains(NbExtensions.CAP_FOLDER1) == true

    /** 최근에 목록을 확인해 간(가져가기를 쓰는) 기기인지. */
    fun isPullClient(fingerprint: String, now: Long = clock()): Boolean =
        lastActivity(fingerprint)?.let { now - it < PullProtocol.CLIENT_FRESHNESS_MS } ?: false

    fun list(fingerprint: String): List<PullOfferDto> {
        val folder = supportsFolder(fingerprint)
        return offers.values.filter { it.fingerprint.equals(fingerprint, true) && it.isOpen }.sortedBy { it.id }.map { it.dto(folder) }
    }

    /** 결정은 한 번만, 자기 앞 건만. */
    @Synchronized
    fun decide(fingerprint: String, id: String, accept: Boolean): Boolean {
        val o = offers[id] ?: return false
        if (!o.fingerprint.equals(fingerprint, true) || o.decision != null) return false
        // 승인한 목록은 바로 앞 확인의 caps로 만든 것 — 그때 구조를 실었는지 남긴다.
        o.structured = o.folder != null && supportsFolder(fingerprint)
        o.decision = accept
        return true
    }

    /** 승인했고 아직 끝나지 않은 파일만. */
    fun fileFor(fingerprint: String, id: String, fileId: String): OutboxFile? {
        val o = offers[id] ?: return null
        if (!o.fingerprint.equals(fingerprint, true) || o.decision != true || !o.isOpen || fileId in o.done) return null
        return o.files.firstOrNull { it.id == fileId }
    }

    fun served(fingerprint: String, id: String, fileId: String, bytes: Long) {
        activity[fingerprint.uppercase()] = clock()
        offers[id]?.served?.put(fileId, bytes)
    }

    @Synchronized
    fun done(fingerprint: String, id: String, fileId: String, ok: Boolean, error: String?): Boolean {
        val o = offers[id] ?: return false
        if (!o.fingerprint.equals(fingerprint, true) || o.decision != true || o.files.none { it.id == fileId }) return false
        if (ok) o.done += fileId else o.failure = error ?: "TRANSFER_INTERRUPTED"
        return true
    }
}
