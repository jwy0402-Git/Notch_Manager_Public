package com.nixuslab.notchbridge.ui.history

import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.cleanup.TrashController
import com.nixuslab.notchbridge.core.cleanup.Candidate
import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.send.JobView
import com.nixuslab.notchbridge.send.SendService
import com.nixuslab.notchbridge.ui.CleanupConfirmDialog
import com.nixuslab.notchbridge.ui.CleanupText
import com.nixuslab.notchbridge.ui.DeleteKind
import com.nixuslab.notchbridge.ui.ErrorHint
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.HistoryDeleteDialog
import com.nixuslab.notchbridge.ui.HistoryFilter
import com.nixuslab.notchbridge.ui.HistoryGroup
import com.nixuslab.notchbridge.ui.HistorySelection
import com.nixuslab.notchbridge.ui.Messages
import com.nixuslab.notchbridge.ui.RecordDetailsDialog
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.glass.NbIcons
import com.nixuslab.notchbridge.ui.glass.SectionHeader
import com.nixuslab.notchbridge.ui.theme.Nb
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 전송 기록(v0.1.3 B8에서 화면만 옮김): 보기(전체·보냄·받음), 일괄 선택, 원본 휴지통, 목록에서 제거, 수신 기록 삭제, 폴더 묶음, 재시도·열기·상세.
 * 선택 규칙([HistorySelection])과 휴지통 흐름([TrashController])은 B5~B7 그대로다.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun HistoryScreen(history: List<TransferRecord>, jobs: Map<String, JobView>, contentPadding: PaddingValues) {
    val graph = NotchBridgeApp.graph
    val ctx = LocalContext.current
    val uiScope = rememberCoroutineScope()
    var selected by remember { mutableStateOf(setOf<String>()) }
    // 기록 보기(v0.1.3 B5): 전체 · 보냄 · 받음 — 바꾸면 선택을 비운다(일괄 동작은 보이는 기록에만).
    var historyFilter by rememberSaveable { mutableStateOf(HistoryFilter.ALL) }
    var cleanupCandidates by remember { mutableStateOf<List<Candidate>?>(null) }
    var deleteIds by remember { mutableStateOf<List<String>?>(null) }
    var details by remember { mutableStateOf<TransferRecord?>(null) }
    var prepared by remember { mutableStateOf<TrashController.Prepared?>(null) }
    var cleanupNote by remember { mutableStateOf<String?>(null) }
    var expandedGroups by remember { mutableStateOf(setOf<String>()) }
    val trashLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        val p = prepared ?: return@rememberLauncherForActivityResult
        prepared = null
        val approved = result.resultCode == android.app.Activity.RESULT_OK
        uiScope.launch(Dispatchers.IO) { graph.trash.complete(p, approved) }
        cleanupNote = if (approved) "원본 ${p.recordIds.size}개를 휴지통으로 옮겼습니다." else "휴지통 이동을 취소했습니다. 원본은 그대로입니다."
        selected = emptySet()
    }

    val visibleHistory = HistorySelection.visible(history, historyFilter)
    val selectedRecords = HistorySelection.chosen(visibleHistory, selected)
    val groups = HistoryGroup.of(visibleHistory)
    val onSelect: (TransferRecord, Boolean) -> Unit = { r, on -> selected = if (on) selected + r.id else selected - r.id }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = contentPadding, verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
        item(key = "head") {
            SectionHeader("전송 기록") {
                if (history.any { !it.state.isInProgress }) {
                    NbButton("전체 기록 삭제", { deleteIds = history.filter { !it.state.isInProgress }.map { it.id } }, kind = NbButtonKind.Destructive)
                }
            }
        }
        if (history.isNotEmpty()) {
            item(key = "filter") {
                // 보기 칩과 "모두 선택"은 한 줄에 다 들어가지 않으면 다음 줄로 넘어간다.
                FlowRow(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    HistoryFilter.entries.forEach { f ->
                        FilterChip(
                            selected = historyFilter == f,
                            onClick = { if (historyFilter != f) { historyFilter = f; selected = emptySet() } },
                            label = { Text(f.label, maxLines = 1, softWrap = false) },
                        )
                    }
                    val all = HistorySelection.allSelected(visibleHistory, selected)
                    if (HistorySelection.selectAll(visibleHistory).isNotEmpty()) {
                        NbButton(if (all) "선택 해제" else "모두 선택", { selected = if (all) emptySet() else HistorySelection.selectAll(visibleHistory) })
                    }
                }
            }
        }
        if (selectedRecords.isNotEmpty()) {
            item(key = "selection") {
                GlassCard(level = GlassLevel.Active) {
                    Text(
                        "${selectedRecords.size}건 선택 · ${Format.bytes(selectedRecords.sumOf { it.size })}",
                        style = MaterialTheme.typography.titleSmall, color = Nb.colors.textPrimary,
                    )
                    val trashIds = HistorySelection.trashIds(selectedRecords)
                    val receivedOnly = HistorySelection.deleteKind(selectedRecords) == DeleteKind.RECEIVED_ONLY
                    ActionRow {
                        if (selectedRecords.any { it.direction == Direction.SEND }) {
                            NbButton("원본 휴지통으로…", {
                                uiScope.launch { cleanupCandidates = withContext(Dispatchers.IO) { graph.trash.preview(trashIds) } }
                            }, enabled = trashIds.isNotEmpty())
                        }
                        NbButton(if (receivedOnly) "수신 기록 삭제…" else "목록에서 제거…", { deleteIds = selectedRecords.map { it.id } })
                        NbButton("선택 해제", { selected = emptySet() })
                    }
                    Hint(
                        if (receivedOnly) "수신 기록 삭제는 기록만 지웁니다 — 받은 파일은 그대로 남습니다."
                        else "원본 휴지통: 이 폰의 보낸 원본만 휴지통으로(받은 기기의 파일은 그대로). 목록에서 제거: 기록만 지웁니다.",
                    )
                }
            }
        }
        cleanupNote?.let { note ->
            item(key = "note") { Hint(note, color = Nb.colors.actionSecondary) }
        }
        if (history.isEmpty()) {
            item(key = "empty") { Hint("기록이 없습니다. 홈의 파일 보내기·폴더 보내기나 갤러리·내 파일의 공유 메뉴에서 NotchBridge를 고르면 보낼 수 있습니다.") }
        }
        if (history.isNotEmpty() && visibleHistory.isEmpty()) {
            item(key = "empty-filter") { Hint(if (historyFilter == HistoryFilter.SENT) "보낸 기록이 없습니다." else "받은 기록이 없습니다.") }
        }
        // 폴더 묶음은 한 줄로(펼치면 파일 기록), 낱개 파일은 지금처럼.
        for (g in groups) {
            when (g) {
                is HistoryGroup.Single -> item(key = "h-" + g.record.id) { RecordRow(g.record, selected, jobs, onSelect, onDetails = { details = it }) }
                is HistoryGroup.Folder -> {
                    val expanded = g.key in expandedGroups
                    item(key = "g-" + g.key) {
                        val settledIds = g.records.filter { !it.state.isInProgress }.map { it.id }
                        val retryJob = g.first.jobId?.takeIf { id -> g.first.direction == Direction.SEND && g.failed > 0 && jobs[id]?.let { !it.running } == true }
                        FolderHistoryRow(
                            g,
                            expanded = expanded,
                            allSelected = settledIds.isNotEmpty() && settledIds.all { it in selected },
                            onSelect = if (settledIds.isNotEmpty()) ({ on -> selected = if (on) selected + settledIds else selected - settledIds.toSet() }) else null,
                            onToggle = { expandedGroups = if (expanded) expandedGroups - g.key else expandedGroups + g.key },
                            onRetry = retryJob?.let { id -> { SendService.start(ctx, id, emptyList(), retry = true) } },
                        )
                    }
                    if (expanded) {
                        items(g.records, key = { "h-" + it.id }) { r ->
                            RecordRow(r, selected, jobs, onSelect, onDetails = { details = it }, modifier = Modifier.padding(start = Nb.spacing.lg))
                        }
                    }
                }
            }
        }
    }

    cleanupCandidates?.let { list ->
        CleanupConfirmDialog(
            candidates = list,
            onConfirm = { ids ->
                cleanupCandidates = null
                uiScope.launch {
                    val p = withContext(Dispatchers.IO) { graph.trash.prepare(ids) }
                    if (p == null) {
                        cleanupNote = "휴지통으로 옮길 수 있는 원본이 없습니다. 원본은 그대로입니다."
                    } else {
                        prepared = p
                        trashLauncher.launch(IntentSenderRequest.Builder(p.intent.intentSender).build())
                    }
                }
            },
            onDismiss = { cleanupCandidates = null },
        )
    }
    deleteIds?.let { ids ->
        val kind = HistorySelection.deleteKind(history.filter { it.id in ids })
        HistoryDeleteDialog(ids.size, kind, onConfirm = {
            graph.historyStore.remove(ids)
            selected = selected - ids.toSet()
            deleteIds = null
        }, onDismiss = { deleteIds = null })
    }
    details?.let { r ->
        val openable = r.direction == Direction.SEND && r.cleanup?.state != CleanupState.TRASHED && r.trashUri != null
        RecordDetailsDialog(r, onOpen = if (openable) ({
            runCatching {
                val uri = Uri.parse(r.trashUri)
                ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_VIEW).setDataAndType(uri, r.mimeType ?: "*/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), "원본 열기"))
            }
        }) else null, onDismiss = { details = null })
    }
}

/** 파일 기록 한 줄(재시도·열기·상세). 낱개 파일과 펼친 폴더 안 파일이 같이 쓴다. */
@Composable
private fun RecordRow(
    r: TransferRecord,
    selected: Set<String>,
    jobs: Map<String, JobView>,
    onSelect: (TransferRecord, Boolean) -> Unit,
    onDetails: (TransferRecord) -> Unit,
    modifier: Modifier = Modifier,
) {
    val ctx = LocalContext.current
    val canRetry = r.direction == Direction.SEND && r.state == TransferState.FAILED &&
        r.jobId != null && jobs[r.jobId]?.let { !it.running } == true
    HistoryRow(
        r,
        selected = r.id in selected,
        onSelect = if (!r.state.isInProgress) ({ on -> onSelect(r, on) }) else null,
        onDetails = { onDetails(r) },
        onRetry = if (canRetry) ({ SendService.start(ctx, r.jobId!!, emptyList(), retry = true) }) else null,
        onOpen = if (r.direction == Direction.RECEIVE && r.state == TransferState.COMPLETED && r.location != null) ({
            runCatching {
                val uri = Uri.parse(r.location)
                val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, r.mimeType ?: ctx.contentResolver.getType(uri) ?: "*/*")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                ctx.startActivity(Intent.createChooser(view, "열기"))
            }
        }) else null,
        onShowInFiles = if (r.direction == Direction.RECEIVE && r.state == TransferState.COMPLETED && r.location != null) ({ OpenInFiles.openFile(ctx, r.location, r.mimeType) }) else null,
        modifier = modifier,
    )
}

/**
 * 기록 줄의 공통 틀: [선택][방향][글(남는 폭 전부)] 아래 줄에 동작 버튼.
 * 버튼을 글 옆에 두지 않는다 — 버튼 여러 개가 글의 폭을 빼앗아 글자 단위로 줄이 바뀌던 원인(B7까지)이다.
 */
@Composable
private fun RowFrame(
    send: Boolean,
    checked: Boolean,
    onSelect: ((Boolean) -> Unit)?,
    modifier: Modifier = Modifier,
    actions: (@Composable () -> Unit)?,
    text: @Composable () -> Unit,
) {
    GlassCard(modifier = modifier, level = GlassLevel.Subtle) {
        Row(verticalAlignment = Alignment.Top) {
            if (onSelect != null) Checkbox(checked = checked, onCheckedChange = onSelect) else Spacer(Modifier.width(48.dp))
            Icon(
                if (send) NbIcons.ArrowUp else NbIcons.ArrowDown,
                contentDescription = if (send) "보냄" else "받음",
                tint = Nb.colors.textSecondary,
                modifier = Modifier.padding(top = 12.dp, end = Nb.spacing.sm).size(22.dp),
            )
            Column(Modifier.weight(1f).padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) { text() }
        }
        if (actions != null) ActionRow(alignEnd = true) { actions() }
    }
}

/** 폴더 묶음 한 줄: "폴더 X · 파일 N개 · 크기 · 상태"(펼치면 파일 기록). 선택하면 끝난 파일 기록을 모두 고른다. */
@Composable
private fun FolderHistoryRow(
    g: HistoryGroup.Folder,
    expanded: Boolean,
    allSelected: Boolean,
    onSelect: ((Boolean) -> Unit)?,
    onToggle: () -> Unit,
    onRetry: (() -> Unit)?,
) {
    val send = g.first.direction == Direction.SEND
    RowFrame(
        send = send, checked = allSelected, onSelect = onSelect,
        actions = {
            if (onRetry != null) NbButton("재시도", onRetry, kind = NbButtonKind.Secondary)
            NbButton(if (expanded) "접기" else "펼치기", onToggle)
        },
    ) {
        Text(Format.folder(g.root, g.fileCount, g.totalBytes), style = MaterialTheme.typography.titleSmall, color = Nb.colors.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(
            "${if (send) "→" else "←"} ${g.first.peerAlias} · ${Format.time(g.updatedAt)}",
            style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
        )
        val color = when {
            g.inProgress > 0 -> Nb.colors.textSecondary
            g.failed > 0 -> Nb.colors.statusFailed
            g.cancelled == 0 -> Nb.colors.statusCompleted
            else -> Nb.colors.textSecondary
        }
        Text(
            g.statusText() + (if (g.records.any { it.route == "local-pull" }) " · PC가 가져감" else ""),
            style = MaterialTheme.typography.labelMedium, color = color,
        )
        if (g.flattened) Hint("구조 없이 파일만 보냄 — 받는 기기가 폴더 구조를 지원하지 않습니다.")
        if (send && g.skipped > 0) Hint("보낼 때 건너뛴 항목 ${g.skipped}개(링크·이름 규칙·읽을 수 없음)")
    }
}

@Composable
private fun HistoryRow(
    r: TransferRecord,
    selected: Boolean,
    onSelect: ((Boolean) -> Unit)?,
    onDetails: () -> Unit,
    onRetry: (() -> Unit)?,
    onOpen: (() -> Unit)?,
    /** 그 파일을 내 파일로 연다(직접 열지 못하는 종류면 그 파일이 든 폴더). */
    onShowInFiles: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val send = r.direction == Direction.SEND
    RowFrame(
        send = send, checked = selected, onSelect = onSelect, modifier = modifier,
        actions = {
            if (onRetry != null) NbButton("재시도", onRetry, kind = NbButtonKind.Secondary)
            if (onOpen != null) NbButton("열기", onOpen)
            if (onShowInFiles != null) NbButton("내 파일로 열기", onShowInFiles, kind = NbButtonKind.Secondary)
            NbButton("상세", onDetails)
        },
    ) {
        Text(r.fileName, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(
            "${if (send) "→" else "←"} ${r.peerAlias} · ${Format.bytes(r.size)} · ${Format.time(r.updatedAt)}" +
                if (r.retryCount > 0) " · 재시도 ${r.retryCount}회" else "",
            style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
        )
        val color = when (r.state) {
            TransferState.COMPLETED -> Nb.colors.statusCompleted
            TransferState.FAILED -> Nb.colors.statusFailed
            else -> Nb.colors.textSecondary
        }
        val trashed = r.cleanup?.state == CleanupState.TRASHED
        Text(
            (if (trashed && r.state == TransferState.COMPLETED) "전송 완료 · 원본 휴지통 이동됨" else Format.state(r.state, r.direction)) +
                (r.errorCode?.let { " · $it" } ?: "") + (if (r.route == "local-pull") " · PC가 가져감" else ""),
            style = MaterialTheme.typography.labelMedium, color = color,
        )
        if (!trashed) CleanupText.state(r.cleanup?.state, r.cleanup?.error)?.let { Hint(it) }
        if (r.state == TransferState.FAILED && r.errorCode != null) {
            ErrorHint(r.errorCode!!, r.note)
        } else if (r.note != null) {
            Hint(r.note!!)
        }
        if (r.state == TransferState.CANCELLED && r.errorCode == ErrorCode.CONNECTION_REJECTED && r.direction == Direction.SEND) {
            Hint(Messages.recovery(ErrorCode.CONNECTION_REJECTED))
        }
    }
}
