package com.nixuslab.notchbridge.ui.messages

import android.content.Context
import android.widget.Toast
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipboardManager
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.core.message.MessageDirection
import com.nixuslab.notchbridge.core.message.MessageProtocol
import com.nixuslab.notchbridge.core.message.MessageRecord
import com.nixuslab.notchbridge.core.message.MessageState
import com.nixuslab.notchbridge.core.util.Routes
import com.nixuslab.notchbridge.message.MessageController
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.glass.NbIcons
import com.nixuslab.notchbridge.ui.glass.StatusPill
import com.nixuslab.notchbridge.ui.theme.Nb

/** 텍스트 목록의 동작(실제 호출은 NbApp → MessageController). */
class MessageActions(
    val onRetry: (MessageRecord) -> Unit,
    val onCancel: (MessageRecord) -> Unit,
    val onRemove: (MessageRecord) -> Unit,
    val onCompose: () -> Unit,
)

/** 검색: 본문·상대 기기 이름(대소문자 무시). 빈 검색어는 모두. */
fun filterMessages(all: List<MessageRecord>, query: String): List<MessageRecord> {
    val q = query.trim()
    if (q.isEmpty()) return all
    return all.filter { it.body.contains(q, ignoreCase = true) || it.peerAlias.contains(q, ignoreCase = true) }
}

/**
 * 주고받은 텍스트(v0.1.3 B11). 본문은 원문 그대로 보관한다 — "전체 복사"는 누를 때만 클립보드에 쓴다.
 * 방향은 화살표 모양과 문장("…에서 받음")으로, 상태는 문구로 말한다(색만 쓰지 않는다).
 */
@Composable
fun MessagesScreen(messages: List<MessageRecord>, actions: MessageActions, contentPadding: PaddingValues) {
    var query by rememberSaveable { mutableStateOf("") }
    var expanded by rememberSaveable { mutableStateOf(setOf<String>()) }
    var deleting by remember { mutableStateOf<MessageRecord?>(null) }
    val shown = remember(messages, query) { filterMessages(messages, query) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = contentPadding, verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
        item(key = "compose") { NbButton("텍스트 보내기", actions.onCompose, Modifier.fillMaxWidth(), NbButtonKind.Primary) }
        if (messages.isNotEmpty()) {
            item(key = "search") {
                OutlinedTextField(
                    value = query, onValueChange = { query = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    label = { Text("내용·기기 검색") },
                )
            }
        }
        if (shown.isEmpty()) {
            item(key = "empty") { Hint(if (messages.isEmpty()) "아직 주고받은 텍스트가 없습니다. Mac·PC에서 이 폰으로 보내거나, 다른 앱에서 글을 골라 공유 › NotchBridge로 보낼 수 있습니다." else "검색에 맞는 텍스트가 없습니다.") }
        }
        items(shown, key = { it.id }) { record ->
            MessageCard(
                record, expanded = record.id in expanded,
                onToggle = { expanded = if (record.id in expanded) expanded - record.id else expanded + record.id },
                actions = actions, onDelete = { deleting = record },
            )
        }
    }
    deleting?.let { record ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text("이 텍스트 기록을 지울까요?") },
            text = { Text("이 폰의 기록에서 내용까지 지워집니다. 상대 기기의 기록은 그대로입니다.") },
            confirmButton = { NbButton("기록에서 지우기", { actions.onRemove(record); deleting = null }, kind = NbButtonKind.Destructive) },
            dismissButton = { NbButton("취소", { deleting = null }) },
        )
    }
}

@Composable
private fun MessageCard(record: MessageRecord, expanded: Boolean, onToggle: () -> Unit, actions: MessageActions, onDelete: () -> Unit) {
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    val outgoing = record.direction == MessageDirection.OUTGOING
    val problem = MessageController.isProblem(record)
    val waiting = record.state == MessageState.QUEUED
    GlassCard(level = if (record.state.isInFlight) GlassLevel.Active else GlassLevel.Functional) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.md)) {
            Icon(
                if (outgoing) NbIcons.ArrowUp else NbIcons.ArrowDown,
                contentDescription = if (outgoing) "보냄" else "받음",
                tint = if (outgoing) Nb.colors.actionSecondary else Nb.colors.statusConnected, modifier = Modifier.size(24.dp),
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    record.preview.ifEmpty { "(공백뿐인 글)" }, style = MaterialTheme.typography.titleSmall, color = Nb.colors.textPrimary,
                    maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                Text(
                    listOf(MessageController.sentence(record), Format.bytes(record.bytes), Format.time(record.listedAt), Routes.label(record.route)).filter { it.isNotEmpty() }.joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
                )
            }
        }
        ActionRow {
            StatusPill(
                MessageController.stateLabel(record).substringBefore(" — "),
                when {
                    problem -> Nb.colors.statusFailed
                    waiting -> Nb.colors.statusPending
                    record.state.isInFlight -> Nb.colors.statusTransferring
                    else -> Nb.colors.statusReady
                },
            )
        }
        if (problem || waiting) Hint(MessageController.stateLabel(record), color = if (problem) Nb.colors.statusFailed else Nb.colors.textSecondary)
        if (expanded) {
            // 원문 그대로(고정폭, 줄바꿈·들여쓰기 유지). 긴 줄은 옆으로 넘겨 본다 — 줄을 꺾어 모양을 바꾸지 않는다.
            SelectionContainer {
                Column(Modifier.fillMaxWidth().heightIn(max = 280.dp).verticalScroll(rememberScrollState()).horizontalScroll(rememberScrollState())) {
                    Text(record.body, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace, color = Nb.colors.textPrimary, softWrap = false)
                }
            }
        }
        ActionRow(alignEnd = true) {
            NbButton(if (expanded) "접기" else "내용 보기", onToggle)
            // 누를 때만 클립보드에 쓴다(받았다고 자동으로 쓰지 않는다).
            NbButton("전체 복사", { copyAll(context, clipboard, record.body) }, Modifier.semantics { contentDescription = "글 전체를 클립보드에 복사" }, NbButtonKind.Secondary)
            if (outgoing && problem) NbButton("다시 보내기", { actions.onRetry(record) }, kind = NbButtonKind.Primary)
            if (waiting) NbButton("보내기 취소", { actions.onCancel(record) })
            if (!record.state.isInFlight) NbButton("기록에서 지우기", onDelete, kind = NbButtonKind.Destructive)
        }
    }
}

/**
 * 텍스트 작성 창. 본문은 다듬지 않는다(앞뒤 공백·빈 줄·탭·줄바꿈 그대로). 상한(1 MB)을 넘으면 보내지 않고 이유를 말한다 — 자르지 않는다.
 * [targets]: 보낼 수 있는 신뢰 기기(지문, 이름). 하나면 고르지 않는다.
 */
@Composable
fun TextComposeDialog(
    initial: String,
    targets: List<Pair<String, String>>,
    preselected: String?,
    onSend: (body: String, fingerprint: String, alias: String) -> String?,
    onDismiss: () -> Unit,
) {
    val clipboard = LocalClipboardManager.current
    var text by rememberSaveable { mutableStateOf(initial) }
    var target by rememberSaveable { mutableStateOf(preselected?.takeIf { fp -> targets.any { it.first.equals(fp, ignoreCase = true) } } ?: targets.singleOrNull()?.first) }
    var note by remember { mutableStateOf<String?>(null) }
    val bytes = remember(text) { MessageProtocol.byteCount(text) }
    val tooLarge = bytes > MessageProtocol.MAX_TEXT_BYTES
    val chosen = targets.firstOrNull { it.first.equals(target, ignoreCase = true) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("텍스트 보내기") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                if (targets.isEmpty()) {
                    Hint("보낼 수 있는 신뢰 기기가 없습니다. '기기'에서 먼저 신뢰하세요.", color = Nb.colors.statusFailed)
                } else if (targets.size == 1) {
                    Text("받는 기기: ${targets[0].second}", style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textSecondary)
                } else {
                    Text("받는 기기", style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
                    ActionRow {
                        targets.forEach { (fp, alias) ->
                            NbButton(alias, { target = fp }, kind = if (fp.equals(target, ignoreCase = true)) NbButtonKind.Primary else NbButtonKind.Secondary)
                        }
                    }
                }
                OutlinedTextField(
                    value = text, onValueChange = { text = it; note = null },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 140.dp, max = 280.dp),
                    textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                    label = { Text("보낼 텍스트") },
                    placeholder = { Text("보고서·로그·코드를 붙여넣거나 씁니다. 줄바꿈·들여쓰기를 그대로 보냅니다.") },
                )
                ActionRow {
                    // 누를 때만 클립보드를 읽는다.
                    NbButton("붙여넣기", { clipboard.getText()?.text?.let { text += it } }, kind = NbButtonKind.Secondary)
                    if (text.isNotEmpty()) NbButton("지우기", { text = "" })
                }
                Hint(
                    if (tooLarge) "${Format.bytes(bytes.toLong())} — 1 MB를 넘어 보낼 수 없습니다(자르지 않습니다). 파일로 저장해 보내세요."
                    else "${Format.bytes(bytes.toLong())} / 1 MB",
                    color = if (tooLarge) Nb.colors.statusFailed else Nb.colors.textSecondary,
                )
                note?.let { Hint(it, color = Nb.colors.statusFailed) }
            }
        },
        confirmButton = {
            NbButton(
                "보내기",
                {
                    val c = chosen
                    if (c != null) {
                        note = onSend(text, c.first, c.second)
                        if (note == null) onDismiss()
                    }
                },
                kind = NbButtonKind.Primary, enabled = text.isNotEmpty() && !tooLarge && chosen != null,
            )
        },
        dismissButton = { NbButton("취소", onDismiss) },
    )
}

/**
 * 누를 때만 클립보드에 쓴다. 1 MB에 가까운 글은 시스템 클립보드가 받지 못해 예외가 날 수 있다 — 앱이 죽지 않고 이유를 말한다(v0.1.3 B13 수리).
 * Android 13+는 시스템이 복사를 알린다.
 */
private fun copyAll(context: Context, clipboard: ClipboardManager, body: String) {
    try {
        clipboard.setText(AnnotatedString(body))
    } catch (e: RuntimeException) {
        Toast.makeText(context, "클립보드에 복사하지 못했습니다 — 글이 너무 깁니다. 내용 보기에서 일부를 골라 복사하세요.", Toast.LENGTH_LONG).show()
    }
}
