package com.nixuslab.notchbridge

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.style.TextOverflow
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.send.FileView
import com.nixuslab.notchbridge.send.FolderJobResult
import com.nixuslab.notchbridge.send.FolderPreview
import com.nixuslab.notchbridge.send.FolderSendFlow
import com.nixuslab.notchbridge.send.PeerRef
import com.nixuslab.notchbridge.send.SendStart
import com.nixuslab.notchbridge.send.SharedInput
import com.nixuslab.notchbridge.send.SharedInputs
import com.nixuslab.notchbridge.send.UriSendSource
import com.nixuslab.notchbridge.ui.ErrorHint
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.ManualAddFlow
import com.nixuslab.notchbridge.ui.TrustConfirmDialog
import com.nixuslab.notchbridge.ui.device.DeviceCard
import com.nixuslab.notchbridge.ui.device.DeviceDetailsDialog
import com.nixuslab.notchbridge.ui.device.DeviceMenuItem
import com.nixuslab.notchbridge.ui.device.DevicePresentation
import com.nixuslab.notchbridge.ui.device.DevicePresenter
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassBackground
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.glass.SectionHeader
import com.nixuslab.notchbridge.ui.glass.StatusPill
import com.nixuslab.notchbridge.ui.theme.Nb
import com.nixuslab.notchbridge.ui.theme.NbTheme
import com.nixuslab.notchbridge.ui.transfers.DisplayStates
import com.nixuslab.notchbridge.ui.transfers.stateColor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 공유 시트 대상(ACTION_SEND / ACTION_SEND_MULTIPLE, 모든 MIME).
 * 이 화면이 살아 있는 동안 받은 URI 권한을 쥐고 있고, 보내기를 시작하면 SendService로 권한을 넘긴다.
 * v0.1.3 B8: 받은 URI를 먼저 분류한다([SharedInputs.classify]) — 파일·압축 파일·폴더 트리·읽을 수 없는 폴더·섞임·미지원.
 */
class ShareActivity : ComponentActivity() {
    private val graph get() = NotchBridgeApp.graph

    private var shared by mutableStateOf<List<Uri>>(emptyList())
    private var generation by mutableIntStateOf(0)
    private var sharedText: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        shared = extractUris(intent)
        sharedText = extractText(intent, shared.size)
        NbLog.i(NbLog.TAG_SEND, "share target opened with ${shared.size} uri(s), text=${sharedText != null}")
        setContent {
            NbTheme {
                key(generation) {
                    val text = sharedText
                    // 글을 공유받았다(v0.1.3 B11) — 파일 화면이 아니라 텍스트 보내기 창을 띄운다. 본문은 그대로 넣는다.
                    if (text != null) ShareTextScreen(text, onClose = { finish() })
                    else ShareScreen(shared, intent?.action, intent?.type, onClose = { finish() })
                }
            }
        }
    }

    /** singleTask: 이미 열린 화면에 새 공유가 오면 새 파일 목록으로 바꾼다(진행 중 전송은 서비스에서 계속된다). */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        shared = extractUris(intent)
        sharedText = extractText(intent, shared.size)
        generation++
        NbLog.i(NbLog.TAG_SEND, "share target reused with ${shared.size} uri(s)")
    }

    override fun onStart() {
        super.onStart()
        graph.discovery.acquire()
    }

    override fun onStop() {
        graph.discovery.release()
        super.onStop()
    }

    companion object {
        /**
         * 공유받은 글(ACTION_SEND + EXTRA_TEXT, 파일 없음). 파일이 함께 오면 파일 공유로 본다(글은 캡션일 뿐이다).
         * 글은 손대지 않는다(다듬지 않음). 비어 있으면 null.
         */
        fun extractText(intent: Intent?, uriCount: Int): String? {
            if (intent == null || intent.action != Intent.ACTION_SEND || uriCount > 0) return null
            return pickSharedText(intent.type, intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString())
        }

        /** 순수 규칙(시험용): 형식이 글(text/…)이거나 형식이 없고, 글이 비어 있지 않을 때만. */
        fun pickSharedText(type: String?, text: String?): String? =
            text?.takeIf { it.isNotEmpty() && (type == null || type.startsWith("text/")) }

        fun extractUris(intent: Intent?): List<Uri> {
            if (intent == null) return emptyList()
            val out = LinkedHashSet<Uri>()
            when (intent.action) {
                Intent.ACTION_SEND -> parcelable<Uri>(intent, Intent.EXTRA_STREAM)?.let(out::add)
                Intent.ACTION_SEND_MULTIPLE -> parcelableList<Uri>(intent, Intent.EXTRA_STREAM)?.let(out::addAll)
            }
            intent.clipData?.let { clip -> for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(out::add) }
            return out.toList()
        }

        private inline fun <reified T : Parcelable> parcelable(intent: Intent, key: String): T? =
            if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(key, T::class.java)
            else @Suppress("DEPRECATION") (intent.getParcelableExtra(key) as? T)

        private inline fun <reified T : Parcelable> parcelableList(intent: Intent, key: String): List<T>? =
            if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(key, T::class.java)
            else @Suppress("DEPRECATION") intent.getParcelableArrayListExtra<Parcelable>(key)?.filterIsInstance<T>()
    }
}

/** 공유받은 글 보내기: 받는 기기를 고르고 보낸다. 보낸 뒤에는 닫는다(기록은 앱의 활동 › 텍스트). */
@Composable
private fun ShareTextScreen(text: String, onClose: () -> Unit) {
    val graph = NotchBridgeApp.graph
    val ctx = LocalContext.current
    val peers by graph.discovery.peers.collectAsState()
    val trusted by graph.trusted.collectAsState()
    val targets = trusted.map { DevicePresenter.trusted(it, peers[it.fingerprint.uppercase()]) }.filter { it.canSend }.map { it.fingerprint to it.alias }
    GlassBackground {
        com.nixuslab.notchbridge.ui.messages.TextComposeDialog(
            initial = text,
            targets = targets,
            preselected = null,
            onSend = { body, fp, alias ->
                graph.message.send(body, fp, alias).also {
                    if (it == null) android.widget.Toast.makeText(ctx, "$alias(으)로 텍스트를 보냅니다", android.widget.Toast.LENGTH_SHORT).show()
                }
            },
            onDismiss = onClose,
        )
    }
}

private data class SharedItem(val name: String, val size: Long, val error: ErrorCode?)

/** 분류 결과와 미리보기(파일 목록 또는 폴더를 실제로 훑은 결과). */
private data class Analysis(val input: SharedInput, val items: List<SharedItem>, val folder: FolderPreview?)

/** 지금 보낼 것. 폴더는 트리 URI 하나, [delegate]는 공유로 받은 임시 권한을 서비스에 넘길지(직접 고른 폴더는 넘기지 않는다). */
private sealed class Payload {
    data class Files(val uris: List<Uri>) : Payload()
    data class Folder(val tree: Uri, val delegate: Boolean) : Payload()
    data object None : Payload()
}

@Composable
private fun ShareScreen(uris: List<Uri>, action: String?, intentType: String?, onClose: () -> Unit) {
    val graph = NotchBridgeApp.graph
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val peers by graph.discovery.peers.collectAsState()
    val trusted by graph.trusted.collectAsState()
    val multicast by graph.discovery.multicastActive.collectAsState()
    val jobs by graph.send.jobViews.collectAsState()

    var analysis by remember { mutableStateOf<Analysis?>(null) }
    var jobId by rememberSaveable { mutableStateOf<String?>(null) }
    var showManual by remember { mutableStateOf(false) }
    var trustCandidate by remember { mutableStateOf<DevicePresentation?>(null) }
    var details by remember { mutableStateOf<DevicePresentation?>(null) }
    var starting by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    // 폴더 직접 선택(ACTION_OPEN_DOCUMENT_TREE)으로 고른 폴더 — 공유받은 항목 대신 이 폴더를 구조 그대로 보낸다.
    var pickedTree by rememberSaveable { mutableStateOf<String?>(null) }
    var pickedPreview by remember { mutableStateOf<FolderPreview?>(null) }
    var pickedChecked by remember { mutableStateOf(false) }

    val folderLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) {
            pickedTree = uri.toString()
            note = null
        }
    }
    fun pickFolder() {
        runCatching { folderLauncher.launch(null) }.onFailure { note = "이 기기에서 폴더 선택 화면을 열 수 없습니다." }
    }

    LaunchedEffect(uris) {
        analysis = withContext(Dispatchers.IO) {
            val probes = SharedInputs.withIntentHint(uris.map { SharedInputs.probe(ctx, it) }, intentType)
            val input = SharedInputs.classify(probes)
            // 공유 한 번에 한 줄: 제공자·종류·권한 형태만(경로·파일 이름 없음) — 삼성 '내 파일'이 실제로 무엇을 넘기는지 확인하는 근거.
            NbLog.i(NbLog.TAG_SEND, SharedInputs.diagnostic(action, intentType, probes, input))
            val items = input.fileUris.map { u ->
                val uri = Uri.parse(u)
                try {
                    val s = UriSendSource.from(ctx, uri)
                    SharedItem(s.displayName, s.sizeHint, null)
                } catch (e: SecurityException) {
                    SharedItem(uri.lastPathSegment ?: "file", -1, ErrorCode.FILE_ACCESS_REVOKED)
                } catch (e: Exception) {
                    SharedItem(uri.lastPathSegment ?: "file", -1, ErrorCode.FILE_NOT_FOUND)
                }
            }
            val folder = (input as? SharedInput.DirectoryTree)?.let { FolderSendFlow.preview(ctx, Uri.parse(it.uri)) }
            Analysis(input, items, folder)
        }
    }
    LaunchedEffect(pickedTree) {
        pickedChecked = false
        pickedPreview = pickedTree?.let { t -> withContext(Dispatchers.IO) { FolderSendFlow.preview(ctx, Uri.parse(t)) } }
        pickedChecked = true
    }

    val input = analysis?.input
    val payload: Payload = when {
        pickedTree != null -> if (pickedPreview?.let(FolderSendFlow::canSend) == true) Payload.Folder(Uri.parse(pickedTree), delegate = false) else Payload.None
        input is SharedInput.DirectoryTree ->
            if (analysis?.folder?.let(FolderSendFlow::canSend) == true) Payload.Folder(Uri.parse(input.uri), delegate = true) else Payload.None
        input != null && input.fileUris.isNotEmpty() -> Payload.Files(input.fileUris.map(Uri::parse))
        else -> Payload.None
    }
    /** 재시도 때 서비스로 다시 넘길 권한(이 화면이 아직 쥐고 있는 것). */
    val delegated: List<Uri> = when (payload) {
        is Payload.Files -> payload.uris
        is Payload.Folder -> if (payload.delegate) listOf(payload.tree) else emptyList()
        Payload.None -> emptyList()
    }

    fun sendTo(fingerprint: String, alias: String) {
        if (starting || payload is Payload.None) return
        starting = true
        val target = PeerRef(fingerprint.uppercase(), alias)
        scope.launch {
            when (payload) {
                is Payload.Files -> {
                    val id = withContext(Dispatchers.IO) { graph.send.createJob(payload.uris, target) }
                    jobId = id
                    SendStart.start(ctx, id, payload.uris)
                }
                is Payload.Folder -> {
                    val r = FolderSendFlow.start(ctx, graph, payload.tree, target, delegateGrant = payload.delegate)
                    if (r is FolderJobResult.Created) jobId = r.jobId
                    note = FolderSendFlow.startedMessage(r, alias)
                }
                Payload.None -> Unit
            }
            starting = false
        }
    }

    GlassBackground {
        Scaffold(
            containerColor = Color.Transparent,
            contentWindowInsets = WindowInsets.safeDrawing,
            topBar = {
                Text(
                    "NotchBridge로 보내기", style = MaterialTheme.typography.headlineSmall, color = Nb.colors.textPrimary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(Nb.colors.surfaceBase)
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
                        .padding(horizontal = Nb.spacing.lg, vertical = Nb.spacing.md),
                )
            },
        ) { padding ->
            val dir = LocalLayoutDirection.current
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = padding.calculateStartPadding(dir) + Nb.spacing.lg,
                    end = padding.calculateEndPadding(dir) + Nb.spacing.lg,
                    top = padding.calculateTopPadding() + Nb.spacing.md,
                    bottom = padding.calculateBottomPadding() + Nb.spacing.xl,
                ),
                verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm),
            ) {
                val current = jobId?.let { jobs[it] }
                if (current != null) {
                    item(key = "job") {
                        JobCard(
                            current.target.alias, current.files, current.running, current.failedCount, note,
                            onCancel = { graph.send.cancel(current.id) },
                            // 이 화면이 아직 URI 권한을 쥐고 있으므로 다시 위임한다.
                            onRetry = { SendStart.start(ctx, current.id, delegated, retry = true) },
                            onClose = onClose,
                        )
                    }
                    return@LazyColumn
                }
                item(key = "preview") {
                    PreviewCard(
                        analysis = analysis, uriCount = uris.size,
                        pickedTree = pickedTree != null, pickedPreview = pickedPreview, pickedChecked = pickedChecked,
                        note = note, onPickFolder = ::pickFolder, onDropPicked = { pickedTree = null; note = null }, onClose = onClose,
                    )
                }
                if (payload is Payload.None) return@LazyColumn

                item(key = "devices-head") {
                    SectionHeader("받을 기기") {
                        NbButton("새로고침", { graph.discovery.refresh() })
                        NbButton("IP로 추가", { showManual = true })
                    }
                }
                val trustedActive = trusted.filter { !it.revoked }
                val revoked = trusted.filter { it.revoked }.map { it.fingerprint.uppercase() }.toSet()
                val trustedFps = trustedActive.map { it.fingerprint.uppercase() }.toSet()
                items(trustedActive, key = { "t-" + it.fingerprint }) { d ->
                    val card = DevicePresenter.trusted(d, peers[d.fingerprint.uppercase()])
                    DeviceCard(
                        card,
                        onClick = { sendTo(d.fingerprint, d.alias) },
                        menu = listOf(DeviceMenuItem("기기 정보") { details = card }),
                        actions = { NbButton("보내기", { sendTo(d.fingerprint, d.alias) }, kind = NbButtonKind.Primary, enabled = !starting) },
                    )
                }
                val others = peers.values.filter { it.fingerprint.uppercase() !in trustedFps && it.fingerprint.uppercase() !in revoked && it.isCompatible }
                items(others, key = { "p-" + it.fingerprint }) { p ->
                    val card = DevicePresenter.nearby(p)
                    DeviceCard(
                        card,
                        onClick = { trustCandidate = card },
                        menu = listOf(DeviceMenuItem("기기 정보") { details = card }),
                        actions = { NbButton("신뢰 후 보내기", { trustCandidate = card }, kind = NbButtonKind.Secondary) },
                    )
                }
                if (trustedActive.isEmpty() && others.isEmpty()) {
                    item(key = "devices-empty") {
                        Hint(
                            if (multicast) "기기를 찾는 중입니다. Mac의 NotchManager·PC의 NotchBridge(또는 LocalSend)를 켜 두세요. 찾지 못하면 IP로 추가하세요."
                            else "이 망에서는 주변 탐색을 쓸 수 없습니다. IP로 추가하세요.",
                        )
                    }
                }
            }
        }
    }

    if (showManual) ManualAddFlow(onClose = { showManual = false })
    details?.let { d -> DeviceDetailsDialog(d, onDismiss = { details = null }) }
    trustCandidate?.let { c ->
        TrustConfirmDialog(
            alias = c.alias, model = c.model, fingerprint = c.fingerprint,
            onConfirm = {
                graph.trustPeer(c.fingerprint, c.alias, c.model, peers[c.fingerprint.uppercase()]?.deviceType, c.host, c.port)
                trustCandidate = null
                sendTo(c.fingerprint, c.alias)
            },
            onDismiss = { trustCandidate = null },
        )
    }
}

/**
 * 보낼 것 미리보기. 종류마다 무엇을 어떻게 보내는지 밝힌다 — 특히 파일 여러 개는 "폴더 구조 없이" 보낸다는 것과,
 * 폴더째 보내려면 "폴더로 보내기"(시스템 폴더 선택)를 쓰라는 것을 항상 보인다(내 파일이 폴더를 파일 여러 개로 풀어 넘겨도 알아챌 방법이 없다).
 */
@Composable
private fun PreviewCard(
    analysis: Analysis?,
    uriCount: Int,
    pickedTree: Boolean,
    pickedPreview: FolderPreview?,
    pickedChecked: Boolean,
    note: String?,
    onPickFolder: () -> Unit,
    onDropPicked: () -> Unit,
    onClose: () -> Unit,
) {
    GlassCard {
        if (pickedTree) {
            ActionRow { StatusPill("폴더 · 구조 그대로", Nb.colors.statusTransferring) }
            when {
                !pickedChecked -> Text("폴더를 확인하는 중…", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                pickedPreview == null -> Text("폴더를 열 수 없습니다. 다른 폴더를 골라 주세요.", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.statusFailed)
                else -> {
                    Text(FolderSendFlow.previewLine(pickedPreview), style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                    if (FolderSendFlow.canSend(pickedPreview)) Hint("하위 폴더 구조를 그대로 보냅니다. 아래에서 받을 기기를 고르세요.")
                }
            }
            if (note != null) Hint(note, color = Nb.colors.statusFailed)
            ActionRow(alignEnd = true) {
                NbButton(if (analysis?.input?.fileUris.isNullOrEmpty()) "닫기" else "공유받은 파일로 돌아가기", if (analysis?.input?.fileUris.isNullOrEmpty()) onClose else onDropPicked)
                NbButton("다른 폴더 선택", onPickFolder, kind = NbButtonKind.Secondary)
            }
            return@GlassCard
        }
        if (analysis == null) {
            Text(if (uriCount == 0) "확인 중…" else "항목 ${uriCount}개 확인 중…", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
            return@GlassCard
        }
        val items = analysis.items
        val filesLine = "파일 ${items.size}개 · ${Format.bytes(items.filter { it.size >= 0 }.sumOf { it.size })}"
        var primaryPick = false
        when (val input = analysis.input) {
            is SharedInput.SingleFile, is SharedInput.MultipleFiles -> {
                ActionRow { StatusPill(if (items.size > 1) "파일 여러 개" else "파일", Nb.colors.statusReady) }
                Text(filesLine, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                FileList(items)
                if (items.isNotEmpty() && items.all { it.error != null }) {
                    Hint("공유한 앱이 이 항목을 읽을 권한을 넘기지 않았습니다. 폴더를 공유한 것이라면 아래 \"폴더로 보내기\"로 폴더를 직접 골라 주세요.", color = Nb.colors.statusFailed)
                }
                if (items.size > 1) Hint("파일만 보냅니다 — 폴더 구조는 포함되지 않습니다. 폴더를 공유했는데 파일만 보인다면 아래 \"폴더로 보내기\"로 폴더를 직접 골라 주세요.")
            }
            is SharedInput.Archive -> {
                ActionRow { StatusPill("압축 파일", Nb.colors.statusPending) }
                Text(filesLine, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                FileList(items)
                Hint("압축 파일 하나로 보냅니다. 받는 기기에서 자동으로 풀리지 않으며, 폴더 구조로 저장되지 않습니다. 폴더 구조 그대로 보내려면 \"폴더로 보내기\"를 쓰세요.")
            }
            is SharedInput.DirectoryTree -> {
                ActionRow { StatusPill("폴더 · 구조 그대로", Nb.colors.statusTransferring) }
                val p = analysis.folder
                if (p == null) {
                    Text("공유받은 폴더를 열 수 없습니다. \"폴더 직접 선택\"으로 같은 폴더를 골라 주세요.", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.statusFailed)
                    primaryPick = true
                } else {
                    Text(FolderSendFlow.previewLine(p), style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                    if (FolderSendFlow.canSend(p)) Hint("하위 폴더 구조를 그대로 보냅니다. 아래에서 받을 기기를 고르세요.")
                }
            }
            is SharedInput.UnresolvedFolder -> {
                ActionRow { StatusPill("폴더 · 내용을 읽을 수 없음", Nb.colors.statusPending) }
                Text(
                    "폴더${input.name?.let { " \"$it\"" } ?: ""}가 공유되었지만, 공유한 앱이 폴더 안의 파일을 읽을 권한은 넘기지 않았습니다.",
                    style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary,
                )
                Hint("Android는 앱이 사용자의 선택 없이 폴더 안을 읽는 것을 허용하지 않습니다. \"폴더 직접 선택\"을 눌러 같은 폴더를 고르면 구조 그대로 보낼 수 있습니다.")
                primaryPick = true
            }
            is SharedInput.Mixed -> {
                ActionRow { StatusPill("여러 종류가 섞임", Nb.colors.statusPending) }
                Text(input.reason, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
                if (items.isNotEmpty()) {
                    Hint("아래에서 기기를 고르면 그중 파일 ${items.size}개만 보냅니다(폴더 구조 없음). 폴더는 \"폴더 직접 선택\"으로 하나씩 보내세요.")
                    FileList(items)
                } else {
                    Hint("\"폴더 직접 선택\"으로 보낼 폴더를 하나 골라 주세요.")
                }
                primaryPick = items.isEmpty()
            }
            is SharedInput.Unsupported -> {
                ActionRow { StatusPill("보낼 수 없는 형식", Nb.colors.statusFailed) }
                Text(input.reason, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
            }
            SharedInput.Empty -> {
                Text("보낼 내용이 없습니다 — 파일·폴더나 텍스트·링크를 공유하세요.", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
            }
        }
        if (note != null) Hint(note, color = Nb.colors.statusFailed)
        ActionRow(alignEnd = true) {
            if (analysis.input is SharedInput.Empty || analysis.input is SharedInput.Unsupported || primaryPick) NbButton("닫기", onClose)
            NbButton(
                if (primaryPick) "폴더 직접 선택" else "폴더로 보내기", onPickFolder,
                kind = if (primaryPick) NbButtonKind.Primary else NbButtonKind.Secondary,
            )
        }
    }
}

@Composable
private fun FileList(items: List<SharedItem>, max: Int = 8) {
    Column(verticalArrangement = Arrangement.spacedBy(Nb.spacing.xs)) {
        items.take(max).forEach { s ->
            Text("• ${s.name} · ${Format.bytes(s.size)}", style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (s.error != null) ErrorHint(s.error)
        }
        if (items.size > max) Text("… 외 ${items.size - max}개", style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary)
    }
}


@Composable
private fun JobCard(
    alias: String,
    files: List<FileView>,
    running: Boolean,
    failed: Int,
    note: String?,
    onCancel: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
) {
    val state = DisplayStates.aggregate(files.map { it.status.state to it.status.errorCode })
    GlassCard(level = if (running) GlassLevel.Active else GlassLevel.Functional) {
        Text("$alias(으)로 보내기", style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        ActionRow { StatusPill(DisplayStates.label(state, Direction.SEND), stateColor(state)) }
        if (note != null) Hint(note)
        val total = files.sumOf { it.size.coerceAtLeast(0) }.coerceAtLeast(1)
        val sent = files.sumOf { if (it.status.state == TransferState.COMPLETED) it.size.coerceAtLeast(0) else it.bytesSent }
        LinearProgressIndicator(progress = { (sent.toFloat() / total).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
        Hint("파일 ${files.size}개 · 완료 ${files.count { it.status.state == TransferState.COMPLETED }}개 · ${Format.bytes(sent)} / ${Format.bytes(total)}")
        // 큰 폴더는 수천 줄이 될 수 있다 — 끝나지 않았거나 실패한 파일을 먼저, 몇 줄만 보인다(전체는 기록 탭).
        val shown = (files.filter { it.status.state != TransferState.COMPLETED } + files.filter { it.status.state == TransferState.COMPLETED }).take(MAX_JOB_ROWS)
        shown.forEach { f ->
            Column {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                    Text(f.name, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Text(
                        when {
                            f.status.state == TransferState.READY && f.hashedBytes > 0 && f.size > 0 -> "확인 중 ${(f.hashedBytes * 100 / f.size).coerceIn(0, 100)}%"
                            f.status.state == TransferState.TRANSFERRING && f.size > 0 -> "${(f.bytesSent * 100 / f.size).coerceIn(0, 100)}%"
                            else -> Format.state(f.status.state, Direction.SEND)
                        },
                        style = MaterialTheme.typography.labelMedium, maxLines = 1, softWrap = false,
                        color = when (f.status.state) {
                            TransferState.COMPLETED -> Nb.colors.statusCompleted
                            TransferState.FAILED -> Nb.colors.statusFailed
                            else -> Nb.colors.textSecondary
                        },
                    )
                }
                if (f.status.state == TransferState.FAILED && f.status.errorCode != null) ErrorHint(f.status.errorCode!!)
                if (f.status.state == TransferState.CANCELLED && f.status.errorCode == ErrorCode.CONNECTION_REJECTED) {
                    Hint("상대가 이 파일을 받지 않았습니다.")
                }
            }
            HorizontalDivider(color = Nb.colors.borderSubtle)
        }
        if (files.size > shown.size) Hint("… 외 ${files.size - shown.size}개 — 파일별 상태는 앱의 기록 탭에서 볼 수 있습니다.")
        if (files.any { it.status.state == TransferState.WAITING_FOR_APPROVAL }) {
            Hint("받는 기기 화면에서 수락을 기다리는 중입니다(최대 60초).")
        }
        ActionRow(alignEnd = true) {
            NbButton(if (running) "닫기(계속 보냄)" else "닫기", onClose)
            if (running) NbButton("취소", onCancel, kind = NbButtonKind.Secondary)
            if (!running && failed > 0) NbButton("실패한 ${failed}개 재시도", onRetry, kind = NbButtonKind.Primary)
        }
    }
}

private const val MAX_JOB_ROWS = 20
