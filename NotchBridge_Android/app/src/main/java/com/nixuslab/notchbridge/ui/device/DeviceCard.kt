package com.nixuslab.notchbridge.ui.device

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.ui.CodeText
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbIcons
import com.nixuslab.notchbridge.ui.glass.StatusPill
import com.nixuslab.notchbridge.ui.theme.Nb

/** 카드의 ⋮ 메뉴 항목. */
data class DeviceMenuItem(val label: String, val destructive: Boolean = false, val enabled: Boolean = true, val onClick: () -> Unit)

@Composable
fun trustColor(t: TrustState): Color = when (t) {
    TrustState.TRUSTED -> Nb.colors.statusTrusted
    TrustState.REVOKED -> Nb.colors.statusFailed
    TrustState.UNTRUSTED -> Nb.colors.statusPending
}

@Composable
fun connectionColor(c: ConnectionState): Color = when (c) {
    ConnectionState.ONLINE -> Nb.colors.statusConnected
    ConnectionState.OFFLINE -> Nb.colors.statusReady
    ConnectionState.INCOMPATIBLE -> Nb.colors.statusFailed
}

/**
 * 기기 카드: 이름 · 플랫폼 · 신뢰 상태 · 연결 상태(서로 다른 표시) · 선택 상태 · 동작.
 * 이름과 플랫폼은 한 줄(말줄임), 상태 표시와 동작 버튼은 글 아래 줄에서 필요하면 다음 줄로 넘어간다 —
 * 옆의 버튼이 글의 폭을 빼앗아 글자 단위로 줄이 바뀌던 배치(B7까지)를 없앴다.
 * 주소·포트·기기 코드는 카드에 두지 않는다(상세 창).
 */
@Composable
fun DeviceCard(
    device: DevicePresentation,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    onClick: (() -> Unit)? = null,
    menu: List<DeviceMenuItem> = emptyList(),
    actions: (@Composable () -> Unit)? = null,
) {
    GlassCard(modifier = modifier, level = if (selected) GlassLevel.Active else GlassLevel.Functional, onClick = onClick) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    device.alias, style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                Text(
                    listOfNotNull(device.platform, device.model?.takeIf { !it.equals(device.platform, ignoreCase = true) }).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
            if (menu.isNotEmpty()) DeviceMenu(menu)
        }
        ActionRow {
            StatusPill(DevicePresenter.trustLabel(device.trust), trustColor(device.trust))
            StatusPill(DevicePresenter.connectionLabel(device.connection), connectionColor(device.connection))
            if (selected) StatusPill("선택됨", Nb.colors.actionPrimary)
        }
        if (device.trust == TrustState.REVOKED) Hint("이 기기가 보내는 파일은 자동으로 거절합니다.")
        if (actions != null) ActionRow(alignEnd = true) { actions() }
    }
}

@Composable
private fun DeviceMenu(items: List<DeviceMenuItem>) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }) { Icon(NbIcons.More, contentDescription = "기기 메뉴", tint = Nb.colors.textSecondary) }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            items.forEach { item ->
                DropdownMenuItem(
                    text = { Text(item.label, color = if (item.destructive) Nb.colors.actionDestructive else Nb.colors.textPrimary, maxLines = 1) },
                    enabled = item.enabled,
                    onClick = {
                        open = false
                        item.onClick()
                    },
                )
            }
        }
    }
}

/** 기기 상세(Level 4 overlay): 주소·포트·기기 코드·지문 같은 기술 정보는 여기에만 둔다. */
@Composable
fun DeviceDetailsDialog(device: DevicePresentation, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(device.alias, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        text = {
            Column(Modifier.heightIn(max = 440.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                DetailLine("종류", listOfNotNull(device.platform, device.model).distinct().joinToString(" · "))
                DetailLine("신뢰", DevicePresenter.trustLabel(device.trust))
                DetailLine("연결", DevicePresenter.connectionLabel(device.connection) + (device.protocolNote?.let { " ($it)" } ?: ""))
                Column {
                    Text("기기 코드", style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
                    CodeText(device.fingerprint)
                }
                DetailLine(
                    if (device.addressIsLive) "주소" else "마지막 주소",
                    device.host?.let { "$it:${device.port ?: 53317}" } ?: "모름",
                )
                DetailLine("마지막으로 본 시각", Format.time(device.lastSeen))
                Column {
                    Text("인증서 지문(SHA-256)", style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
                    SelectionContainer {
                        Text(device.fingerprint.uppercase().chunked(4).joinToString(" "), style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
                    }
                }
                Hint("신뢰는 이름이나 IP가 아니라 이 인증서 지문으로 기억합니다.")
            }
        },
        confirmButton = { NbButton("닫기", onDismiss) },
    )
}

@Composable
fun DetailLine(label: String, value: String) {
    Column(Modifier.fillMaxWidth()) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
        Text(value, style = MaterialTheme.typography.bodyMedium, color = Nb.colors.textPrimary)
    }
}
