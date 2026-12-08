package com.nixuslab.notchbridge.ui

import android.Manifest
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.notify.Notifications
import com.nixuslab.notchbridge.platform.NetworkInfo
import com.nixuslab.notchbridge.receive.ReceiveController
import com.nixuslab.notchbridge.receive.ReceiveService
import com.nixuslab.notchbridge.send.FolderSendFlow
import com.nixuslab.notchbridge.send.PeerRef
import com.nixuslab.notchbridge.send.SendService
import com.nixuslab.notchbridge.send.SendStart
import com.nixuslab.notchbridge.ui.device.DetailLine
import com.nixuslab.notchbridge.ui.device.DeviceDetailsDialog
import com.nixuslab.notchbridge.ui.device.DevicePresentation
import com.nixuslab.notchbridge.ui.device.DevicePresenter
import com.nixuslab.notchbridge.ui.glass.GlassBackground
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbIcons
import com.nixuslab.notchbridge.ui.history.HistoryScreen
import com.nixuslab.notchbridge.ui.home.DeviceActions
import com.nixuslab.notchbridge.ui.home.HomeScreen
import com.nixuslab.notchbridge.ui.theme.Nb
import com.nixuslab.notchbridge.ui.transfers.TransferActions
import com.nixuslab.notchbridge.ui.transfers.TransferCenter
import com.nixuslab.notchbridge.ui.transfers.TransfersScreen
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 하단 탐색(v0.1.3 B11): 홈 · 활동 · 기기. 설정·내 기기 정보·릴리스 노트는 상단 메뉴. */
enum class NbTab(val label: String) { HOME("홈"), ACTIVITY("활동"), DEVICES("기기") }

private fun NbTab.icon(): ImageVector = when (this) {
    NbTab.HOME -> NbIcons.Home
    NbTab.ACTIVITY -> NbIcons.Activity
    NbTab.DEVICES -> NbIcons.Devices
}

/** 활동 탭의 구역: 진행 중·끝난 전송 / 파일별 기록 / 텍스트. */
enum class ActivitySection(val label: String) { TRANSFERS("전송"), HISTORY("기록"), TEXT("텍스트") }

/** 알림을 눌러 앱을 열 때 보일 곳(MainActivity가 넣고 NbApp이 읽는다). */
object NavRequests {
    val open = kotlinx.coroutines.flow.MutableStateFlow<String?>(null)
}

/**
 * 앱 화면의 뼈대(v0.1.3 B8): 배경 → 상단 바(이름·버전·메뉴) → 탭 화면 → 하단 탐색, 그리고 앱 전체 창(받기 승인·신뢰 확인·IP 추가·기기 정보·릴리스 노트).
 * 여기서는 상태를 읽고 기존 동작(수신 켜기, 신뢰, 보내기 시작)을 그대로 부른다 — 전송 엔진과 서비스는 이 화면이 그려지는지와 무관하게 돈다.
 */
@Composable
fun NbApp() {
    val graph = NotchBridgeApp.graph
    val ctx = LocalContext.current
    val uiScope = rememberCoroutineScope()
    val identity by graph.identityFlow.collectAsState()
    val usbLink by graph.usb.link.collectAsState()
    val receiveState by graph.receive.state.collectAsState()
    val pending by graph.receive.pending.collectAsState()
    val session by graph.receive.session.collectAsState()
    val peers by graph.discovery.peers.collectAsState()
    val multicast by graph.discovery.multicastActive.collectAsState()
    val trusted by graph.trusted.collectAsState()
    val history by graph.history.collectAsState()
    val jobs by graph.send.jobViews.collectAsState()

    val messages by graph.message.messages.collectAsState()
    val unreadText by graph.message.unread.collectAsState()
    val openRequest by NavRequests.open.collectAsState()

    var tab by rememberSaveable { mutableStateOf(NbTab.HOME) }
    var section by rememberSaveable { mutableStateOf(ActivitySection.TRANSFERS) }
    var showSettings by remember { mutableStateOf(false) }
    // 텍스트 작성 창: 열려 있으면 미리 고른 기기 지문(없으면 빈 문자열).
    var composeFor by rememberSaveable { mutableStateOf<String?>(null) }
    if (openRequest == Notifications.OPEN_MESSAGES) {
        tab = NbTab.ACTIVITY
        section = ActivitySection.TEXT
        NavRequests.open.value = null
    }
    if (tab == NbTab.ACTIVITY && section == ActivitySection.TEXT && unreadText > 0) graph.message.markSeen()
    val tabStates = rememberSaveableStateHolder()
    var showManual by remember { mutableStateOf(false) }
    var showMyDevice by remember { mutableStateOf(false) }
    var releaseNotes by remember { mutableStateOf<List<ReleaseNotes.Entry>?>(null) }
    var trustCandidate by remember { mutableStateOf<DevicePresentation?>(null) }
    var detailsFp by remember { mutableStateOf<String?>(null) }
    var notifGranted by remember { mutableStateOf(Notifications.canPost(ctx)) }

    // 보낼 기기 선택과, 시스템 선택 화면(파일·폴더)에 다녀오는 동안의 대상 기기 — 화면이 다시 만들어져도 잃지 않게 저장한다.
    var selectedFp by rememberSaveable { mutableStateOf<String?>(null) }
    var sendTargetFp by rememberSaveable { mutableStateOf<String?>(null) }
    var sendTargetAlias by rememberSaveable { mutableStateOf<String?>(null) }
    var sendBusy by remember { mutableStateOf(false) }
    var sendNote by remember { mutableStateOf<String?>(null) }

    fun takeTarget(): PeerRef? {
        val target = sendTargetFp?.let { PeerRef(it, sendTargetAlias ?: "") }
        sendTargetFp = null
        sendTargetAlias = null
        return target
    }

    // 폴더 보내기(v0.1.3 B4): 시스템 폴더 선택(ACTION_OPEN_DOCUMENT_TREE) → 기존 폴더 전송. 공유 화면과 같은 흐름([FolderSendFlow])을 쓴다.
    val folderLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val target = takeTarget()
        if (uri == null || target == null) return@rememberLauncherForActivityResult
        sendBusy = true
        sendNote = "폴더를 확인하는 중…"
        uiScope.launch {
            val r = FolderSendFlow.start(ctx, graph, uri, target, delegateGrant = false)
            sendBusy = false
            sendNote = FolderSendFlow.startedMessage(r, target.alias)
        }
    }
    // 파일 보내기(v0.1.3 B8): 시스템 문서 선택(여러 개) → 공유로 받은 파일과 같은 묶음. 읽기 권한은 보내기 서비스로 넘긴다.
    val filesLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        val target = takeTarget()
        if (uris.isEmpty() || target == null) return@rememberLauncherForActivityResult
        sendBusy = true
        sendNote = "파일 ${uris.size}개를 확인하는 중…"
        uiScope.launch {
            val id = withContext(Dispatchers.IO) { graph.send.createJob(uris, target) }
            SendStart.start(ctx, id, uris)
            sendBusy = false
            sendNote = "파일 ${uris.size}개 → ${target.alias}(으)로 보내기 시작"
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        notifGranted = granted
        ReceiveService.start(ctx)
    }

    // 수신은 앱을 켜면 켜진다(MainActivity.onStart, v0.1.4 B2 수리) — 여기서는 받기 요청을 알릴 알림 권한만 한 번 묻는다(이미 거절했으면 시스템이 다시 묻지 않는다).
    androidx.compose.runtime.LaunchedEffect(Unit) {
        if (Build.VERSION.SDK_INT >= 33 && !Notifications.canPost(ctx)) permissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    /** 켜지 못했을 때 다시 해 본다(포트·네트워크 문제). */
    fun retryReceiving() = ReceiveService.start(ctx)

    val trustedMap = trusted.associateBy { it.fingerprint.uppercase() }
    val trustedCards = trusted.map { DevicePresenter.trusted(it, peers[it.fingerprint.uppercase()]) }
    val nearbyPeers = peers.values.filter { trustedMap[it.fingerprint.uppercase()] == null }.sortedByDescending { it.lastSeen }
    val nearbyCards = nearbyPeers.map(DevicePresenter::nearby)
    val selection = DevicePresenter.effectiveSelection(selectedFp, trustedCards)
    val model = remember(session, pending, jobs, history) { TransferCenter.build(session, pending?.request, jobs, history) }

    fun launchPicker(d: DevicePresentation, folder: Boolean) {
        selectedFp = d.fingerprint
        sendTargetFp = d.fingerprint.uppercase()
        sendTargetAlias = d.alias
        runCatching { if (folder) folderLauncher.launch(null) else filesLauncher.launch(arrayOf("*/*")) }.onFailure {
            sendTargetFp = null
            sendTargetAlias = null
            sendNote = if (folder) "이 기기에서 폴더 선택 화면을 열 수 없습니다." else "이 기기에서 파일 선택 화면을 열 수 없습니다."
        }
    }

    val deviceActions = DeviceActions(
        onSelect = { selectedFp = it.fingerprint },
        onDetails = { detailsFp = it.fingerprint },
        onTrust = { trustCandidate = it },
        onRetrust = { d -> trustedMap[d.fingerprint.uppercase()]?.let { graph.trustPeer(it.fingerprint, it.alias, it.deviceModel, it.deviceType, it.lastHost, it.lastPort) } },
        onRevoke = { graph.trustStore.revoke(it.fingerprint) },
        onForget = { graph.trustStore.forget(it.fingerprint) },
        onSendFiles = { launchPicker(it, folder = false) },
        onSendFolder = { launchPicker(it, folder = true) },
        onSendText = { d -> if (d != null) selectedFp = d.fingerprint; composeFor = d?.fingerprint ?: "" },
        onRefresh = { graph.discovery.refresh() },
        onManualAdd = { showManual = true },
    )
    val transferActions = TransferActions(
        onCancel = { item -> if (item.direction == Direction.RECEIVE) graph.receive.cancelActiveSession() else item.jobId?.let(graph.send::cancel) },
        // 기록 화면의 재시도와 같은 경로(권한 위임 없음 — 원본 권한이 만료됐으면 FILE_ACCESS_REVOKED로 알린다).
        onRetry = { item -> item.jobId?.let { SendService.start(ctx, it, emptyList(), retry = true) } },
        onViewHistory = { tab = NbTab.ACTIVITY; section = ActivitySection.HISTORY },
    )
    val messageActions = com.nixuslab.notchbridge.ui.messages.MessageActions(
        onRetry = { graph.message.retry(it.id) },
        onCancel = { graph.message.cancel(it.id) },
        onRemove = { graph.message.remove(setOf(it.id)) },
        onCompose = { composeFor = selection ?: "" },
    )

    GlassBackground {
        Scaffold(
            containerColor = Color.Transparent,
            contentWindowInsets = WindowInsets.safeDrawing,
            topBar = {
                AppHeader(
                    onVersion = { releaseNotes = ReleaseNotes.load(ctx) },
                    onMyDevice = { showMyDevice = true },
                    onManualAdd = { showManual = true },
                    onSettings = { showSettings = true },
                )
            },
            bottomBar = {
                NavigationBar(containerColor = Nb.colors.surfaceBase) {
                    NbTab.entries.forEach { t ->
                        val badge = when (t) {
                            NbTab.ACTIVITY -> model.active.size + model.pending.size + unreadText
                            else -> 0
                        }
                        NavigationBarItem(
                            selected = tab == t,
                            onClick = { tab = t },
                            icon = { Icon(t.icon(), contentDescription = null) },
                            label = { Text(if (badge > 0) "${t.label} $badge" else t.label, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis) },
                        )
                    }
                }
            },
        ) { padding ->
            val dir = LocalLayoutDirection.current
            val content = PaddingValues(
                start = padding.calculateStartPadding(dir) + Nb.spacing.lg,
                end = padding.calculateEndPadding(dir) + Nb.spacing.lg,
                top = padding.calculateTopPadding() + Nb.spacing.sm,
                bottom = padding.calculateBottomPadding() + Nb.spacing.xl,
            )
            tabStates.SaveableStateProvider(tab.name) {
                when (tab) {
                    NbTab.HOME -> HomeScreen(
                        receiveState = receiveState,
                        multicast = multicast,
                        notifGranted = notifGranted,
                        onRetryReceiving = ::retryReceiving,
                        onMyDevice = { showMyDevice = true },
                        trusted = trustedCards,
                        selectedFingerprint = selection,
                        sendBusy = sendBusy,
                        sendNote = sendNote,
                        deviceActions = deviceActions,
                        transfers = model,
                        transferActions = transferActions,
                        onOpenActivity = { tab = NbTab.ACTIVITY; section = ActivitySection.TRANSFERS },
                        onOpenDevices = { tab = NbTab.DEVICES },
                        contentPadding = content,
                        workspace = com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry.of(
                            androidx.compose.ui.platform.LocalConfiguration.current.smallestScreenWidthDp, usbLink?.alias, usbLink?.services == true,
                            trusted.filter { !it.revoked && it.deviceType != "mobile" }.map { com.nixuslab.notchbridge.ui.workspace.WorkspaceHost(it.fingerprint, it.alias, it.deviceModel?.contains("Windows", ignoreCase = true) == true) },
                            usbWindows = usbLink?.platform == "windows", usbFingerprint = usbLink?.fingerprint),
                        onOpenDeck = { com.nixuslab.notchbridge.workspace.DeckActivity.start(ctx, it.fingerprint, it.alias) },
                        onStartDisplay = { mode -> com.nixuslab.notchbridge.workspace.DisplayActivity.start(ctx, mode = mode) },
                        onStartPcDisplay = { host, mode -> com.nixuslab.notchbridge.workspace.DisplayActivity.start(ctx, pc = host.fingerprint, mode = mode) },
                        onStartHostDisplay = { host, mode -> com.nixuslab.notchbridge.workspace.DisplayActivity.start(ctx, host = host.fingerprint, mode = mode) },
                    )
                    NbTab.ACTIVITY -> {
                        // 활동: 전송(진행 중·끝난 것) · 기록(파일별·정리) · 텍스트를 한 곳에서 본다. 구역 줄은 위에 고정한다.
                        val below = PaddingValues(start = content.calculateStartPadding(dir), end = content.calculateEndPadding(dir), top = Nb.spacing.sm, bottom = content.calculateBottomPadding())
                        Column(Modifier.fillMaxSize().padding(top = content.calculateTopPadding())) {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = Nb.spacing.lg),
                                horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm),
                            ) {
                                ActivitySection.entries.forEach { sec ->
                                    val count = when (sec) {
                                        ActivitySection.TRANSFERS -> model.active.size + model.pending.size
                                        ActivitySection.TEXT -> unreadText
                                        ActivitySection.HISTORY -> 0
                                    }
                                    NbButton(
                                        if (count > 0) "${sec.label} $count" else sec.label, { section = sec }, Modifier.weight(1f),
                                        kind = if (section == sec) com.nixuslab.notchbridge.ui.glass.NbButtonKind.Primary else com.nixuslab.notchbridge.ui.glass.NbButtonKind.Secondary,
                                    )
                                }
                            }
                            if (section == ActivitySection.HISTORY) {
                                // 받은 파일함(v0.1.4 B2 수리 — 사용자 요청): 기록 위에 고정한 버튼 하나. 받은 파일이 모이는 폴더를 내 파일에서 연다(가장 최근에 받은 파일의 폴더부터).
                                NbButton(
                                    "받은 파일함 열기",
                                    {
                                        com.nixuslab.notchbridge.ui.history.OpenInFiles.openInbox(
                                            ctx,
                                            history.filter { it.direction == com.nixuslab.notchbridge.core.store.Direction.RECEIVE && it.state == com.nixuslab.notchbridge.core.transfer.TransferState.COMPLETED && it.location != null }
                                                .maxByOrNull { it.updatedAt }?.location,
                                        )
                                    },
                                    Modifier.fillMaxWidth().padding(start = Nb.spacing.lg, end = Nb.spacing.lg, top = Nb.spacing.sm),
                                    kind = com.nixuslab.notchbridge.ui.glass.NbButtonKind.Secondary,
                                )
                            }
                            when (section) {
                                ActivitySection.TRANSFERS -> TransfersScreen(model, transferActions, below)
                                ActivitySection.HISTORY -> HistoryScreen(history, jobs, below)
                                ActivitySection.TEXT -> com.nixuslab.notchbridge.ui.messages.MessagesScreen(messages, messageActions, below)
                            }
                        }
                    }
                    NbTab.DEVICES -> com.nixuslab.notchbridge.ui.home.DevicesScreen(
                        multicast = multicast,
                        trusted = trustedCards,
                        nearby = nearbyCards,
                        selectedFingerprint = selection,
                        sendBusy = sendBusy,
                        deviceActions = deviceActions,
                        contentPadding = content,
                    )
                }
            }
        }
    }

    // ---- 앱 전체 창(어느 탭에서든 뜬다) ----
    composeFor?.let { preselected ->
        com.nixuslab.notchbridge.ui.messages.TextComposeDialog(
            initial = "",
            targets = trustedCards.filter { it.canSend }.map { it.fingerprint to it.alias },
            preselected = preselected.ifEmpty { selection },
            onSend = { body, fp, alias ->
                graph.message.send(body, fp, alias).also { if (it == null) { tab = NbTab.ACTIVITY; section = ActivitySection.TEXT } }
            },
            onDismiss = { composeFor = null },
        )
    }
    if (showSettings) {
        SettingsDialog(
            state = receiveState,
            notifGranted = notifGranted,
            onMyDevice = { showSettings = false; showMyDevice = true },
            onReleaseNotes = { showSettings = false; releaseNotes = ReleaseNotes.load(ctx) },
            onDismiss = { showSettings = false },
        )
    }
    releaseNotes?.let { entries -> ReleaseNotesDialog(entries, onDismiss = { releaseNotes = null }) }
    if (showMyDevice) {
        MyDeviceDialog(
            alias = graph.deviceInfo.alias,
            fingerprint = identity?.fingerprint,
            state = receiveState,
            multicast = multicast,
            onDismiss = { showMyDevice = false },
        )
    }
    detailsFp?.let { fp ->
        val d = (trustedCards + nearbyCards).firstOrNull { it.fingerprint.equals(fp, ignoreCase = true) }
        if (d == null) detailsFp = null else DeviceDetailsDialog(d, onDismiss = { detailsFp = null })
    }
    pending?.let { p -> ApprovalDialog(p) { accept, trust -> graph.receive.resolve(p.request.requestId, accept, trust) } }
    if (showManual) ManualAddFlow(onClose = { showManual = false })
    trustCandidate?.let { c ->
        val p: DiscoveredPeer? = peers[c.fingerprint.uppercase()]
        TrustConfirmDialog(
            alias = c.alias, model = c.model, fingerprint = c.fingerprint,
            onConfirm = {
                graph.trustPeer(c.fingerprint, c.alias, c.model, p?.deviceType, c.host, c.port)
                trustCandidate = null
            },
            onDismiss = { trustCandidate = null },
        )
    }
}

/** 상단 바: 앱 이름 · 버전 칩(누르면 릴리스 노트) · 메뉴. 이름과 칩은 자리가 모자라면 두 줄로 나뉜다. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AppHeader(onVersion: () -> Unit, onMyDevice: () -> Unit, onManualAdd: () -> Unit, onSettings: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(
        Modifier
            .fillMaxWidth()
            // Level 1 base 면(불투명): 아래로 지나가는 목록이 상단 바 글자와 겹쳐 보이지 않게 한다.
            .background(Nb.colors.surfaceBase)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
            .padding(start = Nb.spacing.lg, end = Nb.spacing.xs, top = Nb.spacing.xs, bottom = Nb.spacing.xs),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        FlowRow(
            Modifier.weight(1f),
            horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text("NotchBridge", style = MaterialTheme.typography.headlineSmall, color = Nb.colors.textPrimary, maxLines = 1, softWrap = false)
            // 버전·빌드는 보조 글자로 낮춘다(v0.1.3 B11 — 주 작업보다 눈에 띄지 않게). 누르면 이 빌드의 릴리스 노트.
            androidx.compose.material3.TextButton(onClick = onVersion, contentPadding = PaddingValues(horizontal = Nb.spacing.xs)) {
                Text(Format.versionLabel(), style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary, maxLines = 1, softWrap = false)
            }
        }
        Box {
            IconButton(onClick = { menu = true }) { Icon(NbIcons.More, contentDescription = "메뉴", tint = Nb.colors.textPrimary) }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text("설정") }, onClick = { menu = false; onSettings() })
                DropdownMenuItem(text = { Text("내 기기 정보") }, onClick = { menu = false; onMyDevice() })
                DropdownMenuItem(text = { Text("IP로 기기 추가") }, onClick = { menu = false; onManualAdd() })
                DropdownMenuItem(text = { Text("릴리스 노트") }, onClick = { menu = false; onVersion() })
            }
        }
    }
}

/**
 * 설정(v0.1.3 B11, 상단 메뉴): 받기 동작 · 알림 · 받는 곳 · 연결 경로 · 고급(내 기기 정보·릴리스 노트).
 * 받기는 앱이 켜져 있는 동안 늘 켜져 있다(v0.1.4 B2 수리 — 사용자 결정, 스위치 없음).
 */
@Composable
private fun SettingsDialog(
    state: ReceiveController.State,
    notifGranted: Boolean,
    onMyDevice: () -> Unit,
    onReleaseNotes: () -> Unit,
    onDismiss: () -> Unit,
) {
    val usb = remember { NetworkInfo.usbAddresses() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("설정") },
        text = {
            Column(Modifier.heightIn(max = 460.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("받기", style = MaterialTheme.typography.titleSmall, color = Nb.colors.textPrimary)
                        Hint(
                            when (state) {
                                ReceiveController.State.Off -> "준비 중 — 앱이 켜져 있으면 신뢰한 기기에서 받습니다."
                                ReceiveController.State.Starting -> "켜는 중…"
                                is ReceiveController.State.On -> "받을 준비됨 — 앱이 켜져 있는 동안 신뢰한 기기에서 받습니다. 다른 앱을 쓰거나 화면을 꺼도 이어지고, 최근 앱 목록에서 NotchBridge를 닫으면 끝납니다."
                                is ReceiveController.State.Failed -> "켜지 못했습니다 — 홈에서 원인을 확인하세요."
                            },
                        )
                    }
                }
                DetailLine("알림", if (notifGranted) "허용됨 — 받기 요청·완료·텍스트 도착을 알립니다(텍스트 내용은 알림에 보이지 않습니다)" else "권한 없음 — 받기 요청이 알림으로 뜨지 않습니다(Android 설정 › 앱 › NotchBridge › 알림에서 허용)")
                DetailLine("받는 곳", "Download/NotchBridge(파일·폴더) · 텍스트는 앱 안의 기록")
                DetailLine("연결 경로", if (usb.isEmpty()) "같은 네트워크(Wi-Fi·핫스팟). USB 테더링을 켜면 USB로도 주고받습니다." else "USB 테더링 켜짐(${usb.joinToString { it.address }}) — 그 PC와는 USB로 주고받습니다")
                DetailLine("버전", Format.versionLabel())
                ActionRowInDialog(onMyDevice, onReleaseNotes)
            }
        },
        confirmButton = { NbButton("닫기", onDismiss) },
    )
}

@Composable
private fun ActionRowInDialog(onMyDevice: () -> Unit, onReleaseNotes: () -> Unit) {
    com.nixuslab.notchbridge.ui.glass.ActionRow {
        NbButton("내 기기 정보·진단", onMyDevice, kind = com.nixuslab.notchbridge.ui.glass.NbButtonKind.Secondary)
        NbButton("릴리스 노트", onReleaseNotes, kind = com.nixuslab.notchbridge.ui.glass.NbButtonKind.Secondary)
    }
}

/** 내 기기 정보·진단: 이름, 기기 코드, 주소·포트, 탐색 상태(우선순위 4 정보는 홈에 두지 않는다). */
@Composable
private fun MyDeviceDialog(alias: String, fingerprint: String?, state: ReceiveController.State, multicast: Boolean, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("내 기기 정보") },
        text = {
            Column(Modifier.heightIn(max = 440.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                DetailLine("이름", alias)
                Column {
                    Text("이 기기 코드", style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
                    if (fingerprint != null) CodeText(fingerprint) else Text("인증서 준비 중…", style = MaterialTheme.typography.bodyMedium)
                }
                Hint("다른 기기에서 이 폰을 신뢰할 때 화면의 코드가 이 값과 같은지 확인하세요.")
                when (state) {
                    is ReceiveController.State.On -> {
                        val addrs = NetworkInfo.localIpv4().filter { !it.interfaceName.startsWith("rmnet") && !it.interfaceName.startsWith("ccmni") }
                        DetailLine("주소", addrs.joinToString("\n") { "${it.address}:${state.port}" }.ifEmpty { "Wi-Fi 주소 없음 · 포트 ${state.port}" })
                        if (state.portConflict) ErrorHint(com.nixuslab.notchbridge.core.transfer.ErrorCode.PORT_CONFLICT, "지금 포트: ${state.port}")
                    }
                    else -> DetailLine("주소", "수신을 켜면 주소가 보입니다.")
                }
                DetailLine("주변 탐색", if (multicast) "사용 중(멀티캐스트)" else "쓸 수 없음 — IP로 직접 추가하세요")
                DetailLine("버전", Format.versionLabel())
            }
        },
        confirmButton = { NbButton("닫기", onDismiss) },
    )
}
