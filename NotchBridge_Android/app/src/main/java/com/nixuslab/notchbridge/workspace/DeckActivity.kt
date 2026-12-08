package com.nixuslab.notchbridge.workspace

import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.deck.DeckAction
import com.nixuslab.notchbridge.core.deck.DeckChord
import com.nixuslab.notchbridge.core.deck.DeckFormat
import com.nixuslab.notchbridge.core.deck.DeckWidget
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassBackground
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.theme.Nb
import com.nixuslab.notchbridge.ui.theme.NbTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Control Deck(v0.1.4 B1) — 태블릿에서 Mac·PC를 다루는 판. 칸을 누르면 호스트가 실행한다. "편집"에서 칸을 더하고·빼고·옮기고·이름을 바꾼다.
 */
class DeckActivity : ComponentActivity() {
    private val deck get() = NotchBridgeApp.graph.deck

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fingerprint = intent.getStringExtra(EXTRA_FINGERPRINT).orEmpty()
        val alias = intent.getStringExtra(EXTRA_ALIAS).orEmpty()
        setContent { NbTheme { GlassBackground(Modifier.fillMaxSize()) { DeckScreen(deck, onRetry = { deck.open(fingerprint, alias) }, onClose = ::finish) } } }
    }

    override fun onStart() {
        super.onStart()
        deck.open(intent.getStringExtra(EXTRA_FINGERPRINT).orEmpty(), intent.getStringExtra(EXTRA_ALIAS).orEmpty())
    }

    override fun onStop() {
        super.onStop()
        deck.close()
    }

    companion object {
        private const val EXTRA_FINGERPRINT = "fingerprint"
        private const val EXTRA_ALIAS = "alias"

        fun start(context: Context, fingerprint: String, alias: String) {
            context.startActivity(Intent(context, DeckActivity::class.java).putExtra(EXTRA_FINGERPRINT, fingerprint).putExtra(EXTRA_ALIAS, alias).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}

@Composable
private fun DeckScreen(deck: DeckController, onRetry: () -> Unit, onClose: () -> Unit) {
    val state by deck.state.collectAsState()
    var editing by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<DeckWidget?>(null) }
    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(Nb.spacing.lg), verticalArrangement = Arrangement.spacedBy(Nb.spacing.md)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
            Column(Modifier.weight(1f)) {
                Text(if (state.hostAlias.isEmpty()) "Control Deck" else "${state.hostAlias} · Control Deck", style = MaterialTheme.typography.titleLarge, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                state.message?.takeIf { state.phase == DeckController.Phase.READY }?.let { Text(it, color = Nb.colors.statusFailed, style = MaterialTheme.typography.bodySmall) }
            }
            if (state.phase == DeckController.Phase.READY) {
                if (editing) {
                    NbButton("칸 추가", onClick = { adding = true }, kind = NbButtonKind.Primary)
                    NbButton("기본 판으로", onClick = { deck.reset() })
                }
                NbButton(if (editing) "완료" else "편집", onClick = { editing = !editing }, kind = NbButtonKind.Secondary)
            }
            NbButton("닫기", onClick = onClose)
        }
        when (state.phase) {
            DeckController.Phase.READY -> LazyVerticalGrid(
                columns = GridCells.Adaptive(168.dp), modifier = Modifier.fillMaxSize(),
                horizontalArrangement = Arrangement.spacedBy(Nb.spacing.md), verticalArrangement = Arrangement.spacedBy(Nb.spacing.md),
            ) {
                items(state.profile.widgets, key = { it.id }) { widget ->
                    DeckTile(widget, state, deck, editing, onRename = { renaming = widget })
                }
                if (state.profile.widgets.isEmpty()) item { Hint("칸이 없습니다. \"편집\" › \"칸 추가\"로 더해 주세요.") }
            }
            DeckController.Phase.WAITING_FOR_ACCESS -> CenterNote("${state.hostAlias}에서 \"허용\"을 눌러 주세요.\n${state.hostAlias}의 NotchBridge 기기 목록에 요청이 표시됩니다.")
            DeckController.Phase.FAILED -> CenterNote(state.message ?: "열지 못했습니다.") { NbButton("다시 시도", onClick = onRetry, kind = NbButtonKind.Primary) }
            else -> CenterNote("${state.hostAlias} 에 연결하는 중…")
        }
    }
    if (adding) AddWidgetDialog(state, onAdd = { label, action, stat -> deck.add(label, action, stat); adding = false }, onDismiss = { adding = false })
    renaming?.let { widget ->
        var text by remember(widget.id) { mutableStateOf(widget.label) }
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text("이름 바꾸기") },
            text = { OutlinedTextField(text, { text = it.take(40) }, singleLine = true) },
            confirmButton = { NbButton("저장", onClick = { if (text.isNotBlank()) deck.edit { it.renaming(widget.id, text.trim()) }; renaming = null }, kind = NbButtonKind.Primary) },
            dismissButton = { NbButton("취소", onClick = { renaming = null }) },
        )
    }
}

@Composable
private fun CenterNote(text: String, action: @Composable (() -> Unit)? = null) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 520.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Nb.spacing.lg)) {
            Text(text, color = Nb.colors.textPrimary, textAlign = TextAlign.Center)
            action?.invoke()
        }
    }
}

/** 동작의 부제(무엇을 하는 칸인가). */
private fun subtitle(action: DeckAction, mac: Boolean): String = when (action.kind) {
    DeckAction.APP -> "앱 열기"
    DeckAction.URL -> action.target.substringAfter("://").substringBefore("/")
    DeckAction.KEYS -> DeckChord.parse(action.target)?.display(mac) ?: action.target
    DeckAction.MEDIA -> "미디어"
    DeckAction.SYSTEM -> "시스템"
    else -> ""
}

@Composable
private fun DeckTile(widget: DeckWidget, state: DeckController.State, deck: DeckController, editing: Boolean, onRename: () -> Unit) {
    val action = widget.action
    val busy = state.running == widget.id
    GlassCard(
        modifier = Modifier.heightIn(min = 116.dp),
        level = if (busy) GlassLevel.Active else GlassLevel.Functional,
        onClick = if (!editing && action != null) ({ deck.run(widget) }) else null,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                if (action?.kind == DeckAction.APP) AppIcon(deck, state.fingerprint, action.target)
                Text(widget.label, style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (widget.stat != null) {
                Text(DeckFormat.stat(widget.stat, state.stats), style = MaterialTheme.typography.headlineSmall, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            } else if (action != null) {
                Text(if (busy) "보내는 중…" else subtitle(action, state.mac), style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (editing) {
                ActionRow {
                    NbButton("←", onClick = { deck.edit { it.moving(widget.id, -1) } })
                    NbButton("→", onClick = { deck.edit { it.moving(widget.id, 1) } })
                    NbButton("이름", onClick = onRename)
                    NbButton("삭제", onClick = { deck.edit { it.removing(widget.id) } }, kind = NbButtonKind.Destructive)
                }
            }
        }
    }
}

@Composable
private fun AppIcon(deck: DeckController, host: String, appId: String) {
    val bitmap by produceState<androidx.compose.ui.graphics.ImageBitmap?>(null, host, appId) {
        value = withContext(Dispatchers.IO) { deck.icon(appId)?.let { runCatching { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() }.getOrNull() } }
    }
    bitmap?.let { Image(it, contentDescription = null, modifier = Modifier.size(36.dp)) }
}

private enum class AddKind(val title: String) { APP("앱"), KEYS("단축키"), MEDIA("미디어"), SYSTEM("시스템"), STAT("상태"), URL("주소") }

private val MEDIA_LABELS = mapOf("playPause" to "재생 · 일시정지", "next" to "다음 곡", "previous" to "이전 곡", "volumeUp" to "음량 +", "volumeDown" to "음량 −", "mute" to "음소거")
private val SYSTEM_LABELS = mapOf("lockScreen" to "화면 잠금", "sleepDisplay" to "화면 끄기")
private val STAT_LABELS = mapOf("cpu" to "CPU", "memory" to "메모리", "disk" to "저장 공간", "battery" to "배터리", "frontApp" to "지금 앱")

@Composable
private fun AddWidgetDialog(state: DeckController.State, onAdd: (String, DeckAction?, String?) -> Unit, onDismiss: () -> Unit) {
    var kind by remember { mutableStateOf(AddKind.APP) }
    var query by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var label by remember { mutableStateOf("") }
    val catalog = state.catalog
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("칸 추가") },
        confirmButton = {},
        dismissButton = { NbButton("닫기", onClick = onDismiss) },
        text = {
            Column(Modifier.heightIn(max = 460.dp), verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                ActionRow { AddKind.entries.forEach { k -> NbButton(k.title, onClick = { kind = k; text = ""; label = "" }, kind = if (k == kind) NbButtonKind.Primary else NbButtonKind.Quiet) } }
                when (kind) {
                    AddKind.APP -> {
                        OutlinedTextField(query, { query = it }, singleLine = true, label = { Text("앱 이름으로 찾기") }, modifier = Modifier.fillMaxWidth())
                        val apps = catalog?.apps.orEmpty().filter { query.isBlank() || it.name.contains(query.trim(), ignoreCase = true) }
                        LazyColumn(Modifier.height(280.dp), contentPadding = PaddingValues(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            items(apps, key = { it.id }) { app -> NbButton(app.name + if (app.running == true) " · 실행 중" else "", onClick = { onAdd(app.name, DeckAction(DeckAction.APP, app.id), null) }, modifier = Modifier.fillMaxWidth()) }
                        }
                        if (apps.isEmpty()) Hint("찾는 앱이 없습니다.")
                    }
                    AddKind.KEYS -> {
                        val chord = DeckChord.parse(text)
                        OutlinedTextField(text, { text = it }, singleLine = true, label = { Text(if (state.mac) "예: cmd+shift+4" else "예: ctrl+shift+esc") }, modifier = Modifier.fillMaxWidth())
                        OutlinedTextField(label, { label = it.take(40) }, singleLine = true, label = { Text("이름") }, modifier = Modifier.fillMaxWidth())
                        Hint(when {
                            catalog?.keys == false -> "${state.hostAlias} 에서 단축키 보내기가 꺼져 있습니다(Mac: 손쉬운 사용 권한). 칸은 만들 수 있지만 권한을 켜야 동작합니다."
                            chord != null -> "보낼 단축키: ${chord.display(state.mac)}"
                            else -> "보조 키(ctrl · alt · shift · ${if (state.mac) "cmd" else "win"})와 키 하나를 +로 잇습니다. 키: a–z, 0–9, f1–f12, enter, tab, space, escape, 방향키(up·down·left·right) 등."
                        })
                        NbButton("추가", onClick = { chord?.let { onAdd(label.ifBlank { it.display(state.mac) }, DeckAction(DeckAction.KEYS, it.canonical), null) } }, kind = NbButtonKind.Primary, enabled = chord != null)
                    }
                    AddKind.MEDIA -> ActionRow { catalog?.media.orEmpty().forEach { key -> MEDIA_LABELS[key]?.let { name -> NbButton(name, onClick = { onAdd(name, DeckAction(DeckAction.MEDIA, key), null) }) } } }
                    AddKind.SYSTEM -> ActionRow { catalog?.system.orEmpty().forEach { key -> SYSTEM_LABELS[key]?.let { name -> NbButton(name, onClick = { onAdd(name, DeckAction(DeckAction.SYSTEM, key), null) }) } } }
                    AddKind.STAT -> ActionRow { DeckWidget.STATS.forEach { key -> NbButton(STAT_LABELS.getValue(key), onClick = { onAdd(STAT_LABELS.getValue(key), null, key) }) } }
                    AddKind.URL -> {
                        val action = DeckAction(DeckAction.URL, text.trim())
                        val valid = DeckAction.isValid(action)
                        OutlinedTextField(text, { text = it }, singleLine = true, label = { Text("https://…") }, modifier = Modifier.fillMaxWidth())
                        OutlinedTextField(label, { label = it.take(40) }, singleLine = true, label = { Text("이름") }, modifier = Modifier.fillMaxWidth())
                        Hint("${state.hostAlias} 의 기본 브라우저에서 엽니다. http·https 주소만 됩니다.")
                        NbButton("추가", onClick = { onAdd(label.ifBlank { text.trim().substringAfter("://").substringBefore("/") }, action, null) }, kind = NbButtonKind.Primary, enabled = valid)
                    }
                }
            }
        },
    )
}
