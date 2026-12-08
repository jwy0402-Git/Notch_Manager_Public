package com.nixuslab.notchbridge.core.store

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer

/** JSON 파일 하나를 원자적으로(임시 파일 → rename) 읽고 쓴다. */
class JsonFileStore<T>(
    private val file: File,
    private val serializer: KSerializer<T>,
    private val default: () -> T,
) {
    @Synchronized
    fun load(): T {
        if (!file.exists()) return default()
        return try {
            NbJson.decodeFromString(serializer, file.readText(Charsets.UTF_8))
        } catch (e: SerializationException) {
            NbLog.w(NbLog.TAG_APP, "store ${file.name} unreadable; starting empty", e)
            default()
        } catch (e: IllegalArgumentException) {
            NbLog.w(NbLog.TAG_APP, "store ${file.name} unreadable; starting empty", e)
            default()
        } catch (e: IOException) {
            NbLog.w(NbLog.TAG_APP, "store ${file.name} read failed", e)
            default()
        }
    }

    @Synchronized
    fun save(value: T) {
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.writeText(NbJson.encodeToString(serializer, value), Charsets.UTF_8)
        try {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (e: IOException) {
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
    }
}

@Serializable
data class TrustedDevice(
    val fingerprint: String,
    val alias: String,
    val deviceModel: String? = null,
    val deviceType: String? = null,
    val lastHost: String? = null,
    val lastPort: Int? = null,
    val lastSeen: Long = 0,
    val trustedAt: Long = 0,
    /** 사용자가 신뢰를 해제함: 이 기기의 prepare-upload는 403(§4.3). 다시 신뢰하면 false. */
    val revoked: Boolean = false,
) {
    val shortCode: String get() = Hashing.shortCode(fingerprint)
}

/** 지문으로 키를 잡은 신뢰 기기 목록(이름·IP로 신뢰하지 않는다, §8). */
class TrustStore(file: File, private val onChange: (List<TrustedDevice>) -> Unit = {}) {
    private val store = JsonFileStore(file, ListSerializer(TrustedDevice.serializer())) { emptyList() }
    private var devices: MutableMap<String, TrustedDevice> =
        store.load().associateBy { it.fingerprint.uppercase() }.toMutableMap()

    @Synchronized
    fun all(): List<TrustedDevice> = devices.values.sortedByDescending { it.lastSeen }

    @Synchronized
    fun get(fingerprint: String): TrustedDevice? = devices[fingerprint.uppercase()]

    @Synchronized
    fun isTrusted(fingerprint: String): Boolean = devices[fingerprint.uppercase()]?.let { !it.revoked } ?: false

    @Synchronized
    fun isRevoked(fingerprint: String): Boolean = devices[fingerprint.uppercase()]?.revoked ?: false

    fun trust(device: TrustedDevice, now: Long = System.currentTimeMillis()) = mutate {
        val key = device.fingerprint.uppercase()
        it[key] = device.copy(fingerprint = key, revoked = false, trustedAt = now, lastSeen = maxOf(device.lastSeen, now))
    }

    fun revoke(fingerprint: String) = mutate {
        val key = fingerprint.uppercase()
        it[key]?.let { d -> it[key] = d.copy(revoked = true) }
    }

    fun forget(fingerprint: String) = mutate { it.remove(fingerprint.uppercase()) }

    /** 이미 아는 기기(신뢰·해제 모두)의 마지막 주소·시각을 갱신한다. 모르는 기기는 추가하지 않는다. */
    fun touch(fingerprint: String, alias: String?, host: String?, port: Int?, now: Long) = mutate {
        val key = fingerprint.uppercase()
        val d = it[key] ?: return@mutate
        it[key] = d.copy(
            alias = alias ?: d.alias,
            lastHost = host ?: d.lastHost,
            lastPort = port ?: d.lastPort,
            lastSeen = now,
        )
    }

    private fun mutate(block: (MutableMap<String, TrustedDevice>) -> Unit) {
        val snapshot: List<TrustedDevice>
        synchronized(this) {
            val before = devices.toMap()
            block(devices)
            if (before == devices) return
            store.save(devices.values.toList())
            snapshot = all()
        }
        onChange(snapshot)
    }
}

@Serializable
enum class Direction { SEND, RECEIVE }

@Serializable
data class TransferRecord(
    val id: String,
    val direction: Direction,
    val peerAlias: String,
    val peerFingerprint: String,
    val fileName: String,
    val size: Long,
    val state: TransferState,
    val errorCode: ErrorCode? = null,
    val retryCount: Int = 0,
    val createdAt: Long,
    val updatedAt: Long,
    /** 받은 파일의 MediaStore URI(수신) 또는 원본 URI(송신). */
    val location: String? = null,
    val mimeType: String? = null,
    /** 송신 묶음 ID(같은 공유에서 나온 파일들). */
    val jobId: String? = null,
    /** 추가 설명(예: 60초 무응답, 크기만 확인됨). */
    val note: String? = null,
    // ---- v0.1.3 B3: 보낸 원본 정리(휴지통) 근거 — 이전 기록에는 없다(정리 대상 아님) ----
    /** 보낼 때 계산한 SHA-256(소문자 hex). */
    val sha256: String? = null,
    /** 보낼 때 잰 원본 수정 시각(밀리초, 모르면 null). */
    val sourceModifiedMillis: Long? = null,
    /** 원본 종류: MEDIA(MediaStore) · DOCUMENT_MEDIA(문서 URI → MediaStore 항목) · OTHER(휴지통 미지원). */
    val sourceKind: String? = null,
    /** 휴지통 요청에 쓸 MediaStore URI(MEDIA·DOCUMENT_MEDIA일 때만). */
    val trashUri: String? = null,
    /** 받는 쪽이 이 파일에 200으로 답했다(NotchBridge 수신기는 크기·SHA-256 확인 뒤 200) 또는 가져간 쪽이 확정을 알렸다. */
    val acknowledged: Boolean = false,
    /** 완료 시각. */
    val completedAt: Long? = null,
    /** 경로: local · local-pull(PC가 가져감). */
    val route: String? = null,
    /** 보낸 원본 정리 상태·감사 기록(전송 상태와 따로). */
    val cleanup: CleanupInfo? = null,
    // ---- v0.1.3 B4: 폴더 전송 — 파일 단위 기록 + 폴더 안 위치(화면에서 폴더 하나로 묶는다) ----
    /** 폴더 안 상대 경로(NFC, 루트 포함). 낱개 파일이면 null. */
    val relativePath: String? = null,
    /** 폴더 루트 이름(보낸 이름 — 받는 쪽 최종 이름 `Root (1)`은 note에). */
    val folderRoot: String? = null,
    /** 보낼 때 건너뛴(링크·이름 규칙·읽기 실패) 항목 수 — 폴더 묶음 표시용. */
    val folderSkipped: Int? = null,
) {
    /** 화면·보관 개수에서 한 줄로 묶는 단위: 같은 묶음(jobId)의 같은 폴더면 하나. */
    val groupKey: String get() = if (folderRoot != null) "${direction.name}|${jobId ?: ""}|$folderRoot" else id
}

/** 기록 note 고정 문구(화면이 알아본다). */
object RecordNotes {
    /** 받는 기기가 폴더 구조를 지원하지 않아 펼쳐 보냄(FOLDER_TRANSFER_CONTRACT §1 — 구조를 지원하는 것처럼 표시하지 않음). */
    const val FLATTENED = "구조 없이 파일만 보냄(받는 기기가 폴더 구조를 지원하지 않음)"
}

/** 보낸 원본 정리 상태(지시서 §3.5). TRASHED가 되어도 전송 상태는 COMPLETED 그대로다. */
@Serializable
enum class CleanupState { NOT_REQUESTED, ELIGIBLE, CONFIRMATION_REQUIRED, TRASHING, TRASHED, UNSUPPORTED, SOURCE_CHANGED, SOURCE_MISSING, PERMISSION_DENIED, FAILED }

/** 정리 감사 기록(경로·비밀은 넣지 않는다 — 대상은 기록 id로 가리킨다). */
@Serializable
data class CleanupInfo(
    val state: CleanupState,
    val operationId: String,
    /** 사용자가 앱 확인 창에서 승인했는지(시스템 창 승인은 결과로 남는다). */
    val confirmed: Boolean,
    val requestedAt: Long,
    val completedAt: Long? = null,
    val error: String? = null,
    /** 동일성 확인 방법: VERIFIED(크기·수정 시각·SHA-256) · SYSTEM_PREVIEW(권한이 없어 시스템 창 미리보기로 사용자가 확인). */
    val identity: String? = null,
)

/**
 * 전송 기록. 앱이 다시 켜지면 끝나지 않은 항목은 FAILED(TRANSFER_INTERRUPTED)로 복원한다(§6).
 * - [maxEntries]는 화면 한 줄 단위(폴더 묶음은 하나)로 센다 — 큰 폴더의 파일 기록이 잘려 나가지 않게(B4). 전체 기록은 [maxRecords]까지.
 * - 기록이 [coalesceAbove]개를 넘으면 저장·알림을 짧게 모아서 한다(1만 개 폴더에서 파일 상태마다 전체 JSON을 다시 쓰지 않게).
 *   그보다 적으면 지금처럼 바꿀 때마다 바로 저장한다. 모아 두는 동안 앱이 끝나면 마지막 변화는 다음 시작의 복원 규칙을 따른다.
 */
class HistoryStore(
    file: File,
    private val maxEntries: Int = 300,
    private val onChange: (List<TransferRecord>) -> Unit = {},
    private val coalesceAbove: Int = Int.MAX_VALUE,
    private val maxRecords: Int = 30_000,
    private val saveDelayMs: Long = 1_000,
    private val notifyDelayMs: Long = 250,
) {
    private val store = JsonFileStore(file, ListSerializer(TransferRecord.serializer())) { emptyList() }
    private val records = LinkedHashMap<String, TransferRecord>()
    private val scheduler: ScheduledExecutorService? by lazy {
        Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "nb-history").apply { isDaemon = true } }
    }
    private var savePending = false
    private var notifyPending = false

    init {
        store.load().forEach { records[it.id] = it }
    }

    @Synchronized
    fun all(): List<TransferRecord> = records.values.sortedByDescending { it.createdAt }

    @Synchronized
    fun get(id: String): TransferRecord? = records[id]

    fun upsert(record: TransferRecord) = mutate(grew = true) { it[record.id] = record }

    fun upsertAll(list: List<TransferRecord>) = mutate(grew = true) { m -> list.forEach { m[it.id] = it } }

    fun update(id: String, block: (TransferRecord) -> TransferRecord) = mutate { m ->
        m[id]?.let { m[id] = block(it) }
    }

    fun clear() = mutate { m -> m.entries.removeIf { !it.value.state.isInProgress } }

    /** 기록만 지운다(파일은 건드리지 않는다). 진행 중인 항목은 지우지 않는다. 지운 id를 돌려준다. */
    fun remove(ids: Collection<String>): List<String> {
        val removed = ArrayList<String>()
        mutate { m ->
            for (id in ids) {
                val r = m[id] ?: continue
                if (!r.state.isInProgress) {
                    m.remove(id)
                    removed += id
                }
            }
        }
        return removed
    }

    /** 진행 중이던 항목을 FAILED(TRANSFER_INTERRUPTED)로 바꾼다. 바뀐 개수를 돌려준다. */
    fun recoverInterrupted(now: Long): Int {
        var count = 0
        mutate { m ->
            for ((id, r) in m.entries.toList()) {
                if (r.state.isInProgress) {
                    m[id] = r.copy(state = TransferState.FAILED, errorCode = ErrorCode.TRANSFER_INTERRUPTED, updatedAt = now)
                    count++
                }
                // 정리 도중 앱이 끝났으면 결과를 모른다 — 실패로 두고 다음 판정이 실제 상태를 다시 본다.
                val c = m[id]?.cleanup
                if (c != null && c.state == CleanupState.TRASHING) {
                    m[id] = m[id]!!.copy(cleanup = c.copy(state = CleanupState.FAILED, error = "INTERRUPTED", completedAt = now))
                }
            }
        }
        return count
    }

    /** 모아 두던 저장을 지금 한다(시험·종료 전). */
    fun flush() {
        synchronized(this) {
            savePending = false
            store.save(records.values.toList())
        }
    }

    private fun mutate(grew: Boolean = false, block: (MutableMap<String, TransferRecord>) -> Unit) {
        val snapshot: List<TransferRecord>
        synchronized(this) {
            block(records)
            if (grew) prune()
            if (records.size > coalesceAbove) {
                schedule()
                return
            }
            savePending = false
            store.save(records.values.toList())
            snapshot = all()
        }
        onChange(snapshot)
    }

    /** 오래된 줄(폴더 묶음은 한 줄)부터 지운다. 기록이 늘어날 때만 부른다. */
    private fun prune() {
        if (records.size > maxEntries) {
            val units = records.values.groupBy { it.groupKey }
            if (units.size > maxEntries) {
                units.values.sortedBy { u -> u.maxOf { it.createdAt } }.take(units.size - maxEntries)
                    .forEach { u -> u.forEach { records.remove(it.id) } }
            }
        }
        if (records.size > maxRecords) {
            records.values.sortedBy { it.createdAt }.take(records.size - maxRecords).map { it.id }.forEach { records.remove(it) }
        }
    }

    private fun schedule() {
        val s = scheduler ?: return
        if (!notifyPending) {
            notifyPending = true
            s.schedule({
                val snap = synchronized(this) { notifyPending = false; all() }
                onChange(snap)
            }, notifyDelayMs, TimeUnit.MILLISECONDS)
        }
        if (!savePending) {
            savePending = true
            s.schedule({
                synchronized(this) {
                    if (savePending) {
                        savePending = false
                        runCatching { store.save(records.values.toList()) }.onFailure { NbLog.w(NbLog.TAG_APP, "history save failed", it) }
                    }
                }
            }, saveDelayMs, TimeUnit.MILLISECONDS)
        }
    }
}
