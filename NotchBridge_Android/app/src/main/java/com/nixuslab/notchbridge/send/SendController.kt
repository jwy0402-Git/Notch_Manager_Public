package com.nixuslab.notchbridge.send

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.client.CallHandle
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.OutboxSender
import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.SendListener
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.client.SendTarget
import com.nixuslab.notchbridge.core.client.Sender
import com.nixuslab.notchbridge.core.folder.FolderPaths
import com.nixuslab.notchbridge.core.folder.FolderPlan
import com.nixuslab.notchbridge.core.folder.FolderWalker
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.notify.Notifications
import com.nixuslab.notchbridge.ui.Format
import java.io.FileNotFoundException
import java.io.InputStream
import java.time.Instant
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update

/** content URI 원본. 열 때마다 ContentResolver로 새 스트림을 연다(원본은 바꾸지 않는다: 복사만). */
class UriSendSource(
    private val resolver: ContentResolver,
    val uri: Uri,
    override val displayName: String,
    override val sizeHint: Long,
    override val mimeType: String,
    override val modified: String?,
) : SendSource {
    override fun open(): InputStream = resolver.openInputStream(uri) ?: throw FileNotFoundException("no stream for $uri")

    companion object {
        /** 메타데이터를 읽는다. 권한이 없으면 SecurityException(→ FILE_ACCESS_REVOKED). */
        fun from(context: Context, uri: Uri): UriSendSource {
            val resolver = context.contentResolver
            var name: String? = null
            var size = -1L
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val si = c.getColumnIndex(OpenableColumns.SIZE)
                    if (ni >= 0 && !c.isNull(ni)) name = c.getString(ni)
                    if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                }
            }
            val finalName = name?.takeIf { it.isNotBlank() } ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file"
            val ext = finalName.substringAfterLast('.', "").lowercase()
            val mime = resolver.getType(uri)
                ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
            return UriSendSource(resolver, uri, finalName, size, mime, modifiedOf(resolver, uri))
        }

        private fun modifiedOf(resolver: ContentResolver, uri: Uri): String? {
            val millis = runCatching {
                resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED), null, null, null)?.use { c ->
                    if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
                }
            }.getOrNull() ?: runCatching {
                resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATE_MODIFIED), null, null, null)?.use { c ->
                    if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) * 1000 else null
                }
            }.getOrNull()
            return millis?.takeIf { it > 0 }?.let { Instant.ofEpochMilli(it).toString() }
        }
    }
}

/**
 * 보낸 원본을 나중에 휴지통으로 옮길 수 있는지(v0.1.3 B3) — 공유 권한이 살아 있는 지금 정한다.
 * MediaStore 항목이면 그 URI, 문서 URI면 `MediaStore.getMediaUri`로 MediaStore 항목을 찾는다. 그 밖(FileProvider·앱 고유 provider)은 OTHER(휴지통 미지원).
 */
data class SourceRef(val kind: String, val trashUri: String?, val modifiedMillis: Long?)

fun sourceRefOf(context: Context, uri: Uri): SourceRef {
    val resolver = context.contentResolver
    val modified = runCatching {
        resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATE_MODIFIED), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) * 1000 else null
        }
    }.getOrNull() ?: runCatching {
        resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED), null, null, null)?.use { c ->
            if (c.moveToFirst() && !c.isNull(0)) c.getLong(0) else null
        }
    }.getOrNull()
    // 시스템 휴지통은 사진·동영상·음악만 받는다(문서는 MediaStore에 있어도 거부) — 미디어 종류부터 본다.
    val mime = resolver.getType(uri)
    if (!com.nixuslab.notchbridge.core.cleanup.CleanupRules.isMediaMime(mime)) return SourceRef("OTHER", null, modified)
    if (uri.authority == MediaStore.AUTHORITY) return SourceRef("MEDIA", uri.toString(), modified)
    if (runCatching { DocumentsContract.isDocumentUri(context, uri) }.getOrDefault(false)) {
        val media = runCatching { MediaStore.getMediaUri(context, uri) }.getOrNull()
        if (media != null) return SourceRef("DOCUMENT_MEDIA", media.toString(), modified)
    }
    return SourceRef("OTHER", null, modified)
}

/** 폴더 안 파일의 휴지통 근거 — 탐색에서 이미 읽은 MIME·수정 시각을 쓰고, 미디어일 때만 MediaStore 항목을 묻는다(파일마다 조회를 줄인다). */
fun folderSourceRefOf(context: Context, uri: Uri, mime: String?, modifiedMillis: Long?): SourceRef {
    if (!com.nixuslab.notchbridge.core.cleanup.CleanupRules.isMediaMime(mime)) return SourceRef("OTHER", null, modifiedMillis)
    val media = runCatching { MediaStore.getMediaUri(context, uri) }.getOrNull()
    return if (media != null) SourceRef("DOCUMENT_MEDIA", media.toString(), modifiedMillis) else SourceRef("OTHER", null, modifiedMillis)
}

/** 폴더 보내기 준비 결과. */
sealed class FolderJobResult {
    data class Created(val jobId: String, val root: String, val fileCount: Int, val totalBytes: Long, val skipped: Int, val unreadable: Int) : FolderJobResult()
    data class Refused(val message: String) : FolderJobResult()
}

/** 받을 기기(지문이 신원). 주소는 보낼 때 탐색 결과/신뢰 목록에서 다시 찾는다. */
data class PeerRef(val fingerprint: String, val alias: String)

data class FileView(
    val id: String,
    val name: String,
    val size: Long,
    val status: TransferStatus,
    val bytesSent: Long,
    val hashedBytes: Long,
)

data class JobView(val id: String, val target: PeerRef, val files: List<FileView>, val running: Boolean) {
    val failedCount: Int get() = files.count { it.status.state == TransferState.FAILED }
    val isFinished: Boolean get() = !running && files.none { it.status.state.isInProgress }
}

/**
 * 공유 시트에서 받은 파일을 보낸다. 묶음(job)마다 한 세션, 묶음은 하나씩 순서대로 처리한다.
 * 재시도는 실패한 파일만 새 prepare-upload 세션으로 보낸다(같은 기록 항목의 retryCount + 1).
 */
class SendController(private val graph: AppGraph) {
    private val tag = NbLog.TAG_SEND
    private val context = graph.app
    private val executor = Executors.newSingleThreadExecutor { r -> Thread(r, "nb-send").apply { isDaemon = true } }

    private class Job(
        val id: String,
        val target: PeerRef,
        val files: List<OutgoingFile>,
        /** 폴더 보내기(B4): 파일 id → 상대 경로. */
        val folder: FolderPlan? = null,
        /** 폴더 선택으로 받은 트리(작업 동안만 영구 권한을 쥔다). */
        val treeUri: Uri? = null,
        val folderRoot: String? = null,
        val skipped: Int = 0,
        val unreadable: Int = 0,
    ) {
        @Volatile var call = CallHandle()
        /** 받는 쪽이 폴더 구조를 지원하지 않아 "구조 없이 파일만" 보냄(기록·화면에 그렇게 표시). */
        @Volatile var flattened = false
        @Volatile var lastPublish = 0L
        @Volatile var running = false
        @Volatile var queued = false
        /** "local" | "local-pull"(PC가 가져감) */
        @Volatile var route: String? = null
        @Volatile var waitingForPull = false
        val sources = HashMap<String, Uri>()
    }

    private val jobs = ConcurrentHashMap<String, Job>()
    val jobViews = MutableStateFlow<Map<String, JobView>>(emptyMap())

    @Volatile
    private var lastProgressPublish = 0L

    @Volatile
    var onIdle: (() -> Unit)? = null

    init {
        // 폴더 보내기의 트리 권한은 작업 동안만 쥔다. 작업은 메모리에만 있으므로, 앱이 다시 켜지면 남은 영구 권한을 모두 놓는다.
        runCatching {
            val resolver = context.contentResolver
            resolver.persistedUriPermissions.forEach { resolver.releasePersistableUriPermission(it.uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }.onFailure { NbLog.w(tag, "could not release stale tree grants", it) }
    }

    /**
     * 폴더 보내기(B4): 시스템 폴더 선택으로 받은 트리를 훑어 묶음을 만든다(백그라운드에서 호출).
     * 링크·이름 규칙에 어긋나는 항목은 건너뛰고, 읽을 수 없는 항목과 함께 수를 알린다(조용히 빠뜨리지 않음). 파일 10,000개 초과는 거부.
     */
    fun createFolderJob(treeUri: Uri, target: PeerRef, isCancelled: () -> Boolean = { false }): FolderJobResult {
        val resolver = context.contentResolver
        val tree = try {
            DocumentTree(context, treeUri)
        } catch (e: Exception) {
            return FolderJobResult.Refused("폴더를 열 수 없습니다")
        }
        val root = FolderPaths.safeRootName(tree.rootName())
        val walk = FolderWalker(tree::children).walk(root, tree.rootDocumentId, isCancelled)
        val skipText = if (walk.skipped + walk.unreadable > 0) " (건너뜀 ${walk.skipped}개 · 읽을 수 없음 ${walk.unreadable}개)" else ""
        when {
            walk.cancelled -> return FolderJobResult.Refused("폴더 확인을 취소했습니다")
            walk.tooMany -> return FolderJobResult.Refused("파일이 ${FolderPaths.MAX_FILES}개를 넘는 폴더는 보낼 수 없습니다. 하위 폴더로 나눠 보내세요.")
            walk.files.isEmpty() -> return FolderJobResult.Refused("보낼 수 있는 파일이 없습니다$skipText")
        }
        // 이 작업 동안만 트리 읽기 권한을 영구로 쥔다(재시도 대비) — 작업이 끝나면 놓는다.
        runCatching { resolver.takePersistableUriPermission(treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
            .onFailure { NbLog.w(tag, "persistable tree grant unavailable (${it.javaClass.simpleName})") }
        val jobId = UUID.randomUUID().toString().take(12)
        val now = System.currentTimeMillis()
        val files = ArrayList<OutgoingFile>(walk.files.size)
        val sources = HashMap<String, Uri>()
        val paths = HashMap<String, String>()
        val records = ArrayList<TransferRecord>(walk.files.size)
        walk.files.forEachIndexed { i, w ->
            val fileId = "$jobId-$i"
            val uri = tree.documentUri(w.entry.handle)
            val ext = w.name.substringAfterLast('.', "").lowercase()
            val mime = w.entry.mimeType?.takeIf { it.contains('/') && it != "application/octet-stream" }
                ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?: "application/octet-stream"
            val modified = w.entry.modifiedMillis?.let { Instant.ofEpochMilli(it).toString() }
            val src = UriSendSource(resolver, uri, w.name, w.entry.size, mime, modified)
            val ref = folderSourceRefOf(context, uri, mime, w.entry.modifiedMillis)
            files += OutgoingFile(fileId, src)
            sources[fileId] = uri
            paths[fileId] = w.relativePath
            records += TransferRecord(
                id = recordId(fileId), direction = Direction.SEND, peerAlias = target.alias, peerFingerprint = target.fingerprint,
                fileName = w.name, size = w.entry.size.coerceAtLeast(0), state = TransferState.READY,
                createdAt = now + i, updatedAt = now, location = uri.toString(), mimeType = mime, jobId = jobId,
                sourceKind = ref.kind, trashUri = ref.trashUri, sourceModifiedMillis = ref.modifiedMillis,
                relativePath = w.relativePath, folderRoot = root, folderSkipped = walk.skipped + walk.unreadable,
            )
        }
        val plan = FolderPlan(batchId = UUID.randomUUID().toString().uppercase(), paths = paths, emptyDirs = walk.emptyDirs)
        val job = Job(jobId, target, files, plan, treeUri, root, walk.skipped, walk.unreadable).also { it.sources.putAll(sources) }
        jobs[jobId] = job
        graph.historyStore.upsertAll(records)
        publish(job)
        NbLog.i(tag, "folder job $jobId: ${files.size} file(s), ${walk.emptyDirs.size} empty dir(s), skipped=${walk.skipped} unreadable=${walk.unreadable}")
        return FolderJobResult.Created(jobId, root, files.size, walk.totalBytes, walk.skipped, walk.unreadable)
    }

    /** 공유된 URI로 묶음을 만든다(백그라운드에서 호출: 메타데이터 조회). */
    fun createJob(uris: List<Uri>, target: PeerRef): String {
        val jobId = UUID.randomUUID().toString().take(12)
        val files = ArrayList<OutgoingFile>()
        val sources = HashMap<String, Uri>()
        val now = System.currentTimeMillis()
        val records = ArrayList<TransferRecord>()
        uris.forEachIndexed { i, uri ->
            val fileId = "$jobId-$i"
            val (source, error) = try {
                UriSendSource.from(context, uri) to null
            } catch (e: SecurityException) {
                null to ErrorCode.FILE_ACCESS_REVOKED
            } catch (e: Exception) {
                null to ErrorCode.FILE_NOT_FOUND
            }
            val src = source ?: UriSendSource(context.contentResolver, uri, uri.lastPathSegment ?: "file", -1, "application/octet-stream", null)
            val ref = runCatching { sourceRefOf(context, uri) }.getOrDefault(SourceRef("OTHER", null, null))
            NbLog.i(tag, "source #$i kind=${ref.kind} authority=${uri.authority}")
            val f = OutgoingFile(fileId, src)
            if (error != null) f.moveTo(TransferState.FAILED, error)
            files += f
            sources[fileId] = uri
            records += TransferRecord(
                id = recordId(fileId), direction = Direction.SEND, peerAlias = target.alias, peerFingerprint = target.fingerprint,
                fileName = src.displayName, size = src.sizeHint.coerceAtLeast(0), state = f.status.state, errorCode = f.status.errorCode,
                createdAt = now + i, updatedAt = now, location = uri.toString(), mimeType = src.mimeType, jobId = jobId,
                sourceKind = ref.kind, trashUri = ref.trashUri, sourceModifiedMillis = ref.modifiedMillis,
            )
        }
        val job = Job(jobId, target, files).also { it.sources.putAll(sources) }
        jobs[jobId] = job
        graph.historyStore.upsertAll(records)
        publish(job)
        return jobId
    }

    fun hasJob(jobId: String): Boolean = jobs.containsKey(jobId)

    /** 보내는 중이거나 대기 중인 원본 URI — 같은 원본은 정리하지 않는다. */
    fun busyLocations(): Set<String> =
        jobs.values.filter { it.running || it.queued }.flatMap { j -> j.sources.values.map { it.toString() } }.toSet()

    fun isBusy(): Boolean = jobs.values.any { it.running || it.queued }

    /** 묶음을 실행한다(SendService가 URI 권한을 쥔 상태에서 호출). */
    fun start(jobId: String) {
        val job = jobs[jobId] ?: return
        if (job.running || job.queued) return
        job.call = CallHandle()
        job.queued = true
        publish(job)
        executor.execute { runJob(job) }
    }

    fun cancel(jobId: String) {
        val job = jobs[jobId] ?: return
        job.call.cancel()
        job.files.filter { it.status.state.isInProgress && !job.running }.forEach {
            if (it.moveTo(TransferState.CANCELLED)) record(job, it)
        }
        publish(job)
    }

    /** 실패한 파일만 다시 보낸다. 다시 보낼 것이 있으면 true. */
    fun retry(jobId: String): Boolean {
        val job = jobs[jobId] ?: return false
        if (job.running || job.queued) return false
        val sender = senderFor() ?: return false
        val requeued = sender.requeueFailed(job.files, listener(job))
        if (requeued.isEmpty()) return false
        job.call = CallHandle()
        job.queued = true
        publish(job)
        executor.execute { runJob(job) }
        return true
    }

    fun uris(jobId: String): List<Uri> = jobs[jobId]?.sources?.values?.toList() ?: emptyList()

    private fun senderFor(): Sender? {
        val identity = runCatching { graph.identityBlocking() }.getOrNull() ?: return null
        return Sender(graph.client(identity)) { graph.selfDevice(identity).register(graph.receive.advertisedPort()) }
    }

    private fun runJob(job: Job) {
        job.queued = false
        job.running = true
        publish(job)
        try {
            val sender = senderFor() ?: run {
                job.files.filter { it.status.state.isInProgress }.forEach { if (it.moveTo(TransferState.FAILED, ErrorCode.PERMISSION_DENIED)) record(job, it) }
                return
            }
            val l = listener(job)
            // READY: 해시·실제 크기 계산(원본 오류는 FAILED(FILE_*)) → QUEUED → 전송.
            sender.hashAll(job.files, l, job.call)
            job.files.filter { it.status.state == TransferState.READY }.forEach { if (it.moveTo(TransferState.QUEUED)) record(job, it) }
            if (job.call.isCancelled) {
                job.files.filter { it.status.state.isInProgress }.forEach { if (it.moveTo(TransferState.CANCELLED)) record(job, it) }
                return
            }
            val fp = job.target.fingerprint
            // 최근에 이 Galaxy의 보낼 목록을 확인해 간 PC면 처음부터 가져가기(PC의 나가는 연결만 쓴다).
            // 폴더 구조는 그 PC가 마지막 확인에서 caps=folder1을 알렸을 때만 싣는다.
            if (graph.outbox.isPullClient(fp) && graph.usb.doorFor(fp) == null) {   // 케이블로 이어져 있으면 바로 보낸다
                sendByPull(job, l)
                return
            }
            val endpoint = graph.resolveEndpoint(fp)
            if (endpoint == null) {
                if (pullCapable(fp)) {
                    sendByPull(job, l)
                    return
                }
                job.files.filter { it.status.state == TransferState.QUEUED }.forEach {
                    if (it.moveTo(TransferState.FAILED, ErrorCode.DEVICE_NOT_FOUND)) record(job, it)
                }
                return
            }
            // 실제로 나가는 길(USB 테더링이면 "usb") — 기록에 남긴다(v0.1.3 B11).
            job.route = graph.routeLabel(endpoint.host)
            updateOngoing(job)
            // 폴더(B4): 상대 기능을 먼저 묻는다 — 지원하면 nbFolder, 아니면 "구조 없이 파일만"으로 펼쳐 보낸다.
            val folder = negotiateFolder(job, endpoint)
            sender.send(SendTarget(endpoint, fp, job.target.alias), job.files, job.call, l, folder?.first, folder?.second ?: false)
            // 들어오는 연결이 막힌 PC(Windows): 승인 전 연결 실패만 가져가기로 다시 — 거절·중간 끊김은 그대로 둔다.
            val unreachable = job.files.filter { it.status.state == TransferState.FAILED && it.status.errorCode in UNREACHABLE }
            val nothingDelivered = job.files.none { it.status.state == TransferState.COMPLETED }
            if (unreachable.isNotEmpty() && nothingDelivered && !job.call.isCancelled && pullCapable(fp)) {
                NbLog.i(tag, "push unreachable (${unreachable.size}) — offering for pull")
                unreachable.forEach { if (it.moveTo(TransferState.QUEUED)) record(job, it) }
                sendByPull(job, l)
            }
        } catch (e: Exception) {
            NbLog.e(tag, "send job failed", e)
            job.files.filter { it.status.state.isInProgress }.forEach { if (it.moveTo(TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED)) record(job, it) }
        } finally {
            job.running = false
            publish(job)
            finishNotification(job)
            releaseTreeIfDone(job)
            if (!isBusy()) onIdle?.invoke()
        }
    }

    /** 상대가 폴더 구조를 지원하면 (계획, 빈 폴더 포함 여부), 아니면 null(펼쳐 보냄)이고 기록에 "구조 없이"를 남긴다. */
    private fun negotiateFolder(job: Job, endpoint: Endpoint): Pair<FolderPlan, Boolean>? {
        val plan = job.folder ?: return null
        val identity = runCatching { graph.identityBlocking() }.getOrNull()
        val caps = identity?.let { graph.client(it).capabilities(endpoint, job.target.fingerprint, call = job.call) }
        if (caps == null) {
            NbLog.i(tag, "peer has no folder capability — sending files without structure")
            setFlattened(job, true)
            return null
        }
        setFlattened(job, false)
        return plan to caps.emptyDirectories
    }

    private fun setFlattened(job: Job, value: Boolean) {
        if (job.folder == null || job.flattened == value) return
        job.flattened = value
        job.files.forEach { record(job, it) }
    }

    /** 재시도할 실패가 없으면 폴더 트리의 영구 권한을 놓는다(남겨 두지 않는다). */
    private fun releaseTreeIfDone(job: Job) {
        val tree = job.treeUri ?: return
        if (job.files.any { it.status.state == TransferState.FAILED || it.status.state.isInProgress }) return
        runCatching { context.contentResolver.releasePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
    }

    /** 가져가기를 쓰는 NotchBridge for Windows인지(모델 이름) 또는 이 Galaxy의 목록을 확인해 간 적이 있는지. */
    private fun pullCapable(fingerprint: String): Boolean {
        val model = graph.trustStore.get(fingerprint)?.deviceModel ?: graph.discovery.peers.value[fingerprint.uppercase()]?.deviceModel
        return model?.contains("windows", ignoreCase = true) == true || graph.outbox.lastActivity(fingerprint) != null
    }

    private fun sendByPull(job: Job, l: SendListener) {
        val identity = runCatching { graph.identityBlocking() }.getOrNull()
        if (identity == null || !graph.receive.acquireOutbox()) {
            job.files.filter { it.status.state == TransferState.QUEUED }.forEach { if (it.moveTo(TransferState.FAILED, ErrorCode.PORT_CONFLICT)) record(job, it) }
            return
        }
        job.route = "local-pull"
        try {
            job.waitingForPull = true
            // 구조를 실을지는 PC가 승인한 목록에서 정해진다(그 PC가 caps=folder1을 알렸는지).
            setFlattened(job, false)
            updateOngoing(job)
            OutboxSender(graph.outbox).send(
                targetFingerprint = job.target.fingerprint,
                self = OutboxSender.Self(graph.deviceInfo.alias, identity.fingerprint),
                files = job.files,
                call = job.call,
                listener = l,
                folder = job.folder,
                onStructure = { structured -> setFlattened(job, !structured) },
            )
        } finally {
            job.waitingForPull = false
            graph.receive.releaseOutbox()
        }
    }

    private fun listener(job: Job) = object : SendListener {
        override fun onStatus(file: OutgoingFile) {
            record(job, file)
            // 큰 폴더는 파일 상태마다 전체 보기를 다시 만들지 않는다(끝날 때 한 번 더 알린다).
            val now = System.currentTimeMillis()
            if (job.files.size > BIG_JOB && now - job.lastPublish < 300) return
            job.lastPublish = now
            publish(job)
            updateOngoing(job)
        }

        override fun onProgress(file: OutgoingFile) {
            val now = System.currentTimeMillis()
            if (now - lastProgressPublish < 300) return
            lastProgressPublish = now
            publish(job)
            updateOngoing(job)
        }
    }

    private fun record(job: Job, f: OutgoingFile) {
        graph.historyStore.update(recordId(f.id)) {
            val now = System.currentTimeMillis()
            val completed = f.status.state == TransferState.COMPLETED
            it.copy(
                state = f.status.state,
                errorCode = f.status.errorCode,
                retryCount = f.status.retryCount,
                size = if (f.size >= 0) f.size else it.size,
                updatedAt = now,
                sha256 = f.sha256 ?: it.sha256,
                // COMPLETED = 받는 쪽이 이 파일에 200으로 답했거나(밀어 넣기), 가져간 쪽이 확정을 알렸다(가져가기).
                acknowledged = completed,
                completedAt = if (completed) (it.completedAt ?: now) else it.completedAt,
                route = job.route ?: it.route,
                note = if (job.folder?.contains(f.id) == true) (if (job.flattened) FLAT_NOTE else null) else it.note,
            )
        }
    }

    private fun publish(job: Job) {
        val view = JobView(
            id = job.id,
            target = job.target,
            files = job.files.map { FileView(it.id, it.source.displayName, it.size, it.status, it.bytesSent, it.hashedBytes) },
            running = job.running || job.queued,
        )
        jobViews.update { it + (job.id to view) }
    }

    private fun updateOngoing(job: Job) {
        val total = job.files.sumOf { it.size.coerceAtLeast(0) }.coerceAtLeast(1)
        val sent = job.files.sumOf { if (it.status.state == TransferState.COMPLETED) it.size.coerceAtLeast(0) else it.bytesSent }
        val waiting = job.files.any { it.status.state == TransferState.WAITING_FOR_APPROVAL }
        val pct = if (waiting) -1 else ((sent * 100) / total).toInt().coerceIn(0, 100)
        val text = when {
            waiting && job.waitingForPull -> "${job.target.alias}가 가져가기를 기다리는 중(PC에서 승인)"
            waiting -> "${job.target.alias}에서 수락을 기다리는 중"
            else -> "${Format.bytes(sent)} / ${Format.bytes(total)}"
        }
        Notifications.updateSending(context, Notifications.sendingNotification(context, "${job.target.alias}(으)로 보내는 중", text, pct, job.id))
    }

    private fun finishNotification(job: Job) {
        val done = job.files.count { it.status.state == TransferState.COMPLETED }
        val failed = job.files.count { it.status.state == TransferState.FAILED }
        val cancelled = job.files.count { it.status.state == TransferState.CANCELLED }
        val title = when {
            failed == 0 && cancelled == 0 && job.folderRoot != null -> "${job.target.alias}(으)로 폴더 ${job.folderRoot} 보냄 · 파일 ${done}개"
            failed == 0 && cancelled == 0 -> "${job.target.alias}(으)로 ${done}개 보냄"
            failed > 0 -> "${failed}개 보내지 못함"
            else -> "보내기를 취소했습니다"
        }
        val skippedText = if (job.skipped + job.unreadable > 0) " · 건너뜀 ${job.skipped}개 · 읽을 수 없음 ${job.unreadable}개" else ""
        val flatText = if (job.flattened) " · 구조 없이 파일만" else ""
        val text = (if (failed > 0) "앱에서 오류 내용과 재시도를 확인하세요" else "완료 ${done}개" + if (cancelled > 0) " · 취소 ${cancelled}개" else "") + flatText + skippedText
        Notifications.showSendResult(context, title, text)
    }

    companion object {
        fun recordId(fileId: String) = "s:$fileId"
        const val FLAT_NOTE = com.nixuslab.notchbridge.core.store.RecordNotes.FLATTENED
        private const val BIG_JOB = 200
        private val UNREACHABLE = setOf(ErrorCode.DEVICE_OFFLINE, ErrorCode.NETWORK_UNREACHABLE, ErrorCode.DEVICE_NOT_FOUND)
    }
}
