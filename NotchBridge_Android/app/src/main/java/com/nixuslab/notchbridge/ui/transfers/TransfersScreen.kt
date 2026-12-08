package com.nixuslab.notchbridge.ui.transfers

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.ui.ErrorHint
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.Messages
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.glass.NbIcons
import com.nixuslab.notchbridge.ui.glass.SectionHeader
import com.nixuslab.notchbridge.ui.glass.StatusPill
import com.nixuslab.notchbridge.ui.theme.Nb

/** 전송 카드의 동작(실제 엔진 호출은 NbApp이 한다). */
class TransferActions(
    val onCancel: (TransferItem) -> Unit,
    val onRetry: (TransferItem) -> Unit,
    val onViewHistory: () -> Unit,
)

@Composable
fun stateColor(state: DisplayState): Color = when (state) {
    DisplayState.CREATED, DisplayState.QUEUED -> Nb.colors.statusReady
    DisplayState.CONNECTING, DisplayState.WAITING_FOR_APPROVAL -> Nb.colors.statusPending
    DisplayState.TRANSFERRING, DisplayState.VERIFYING, DisplayState.COMMITTING -> Nb.colors.statusTransferring
    DisplayState.COMPLETED -> Nb.colors.statusCompleted
    DisplayState.FAILED, DisplayState.INTERRUPTED -> Nb.colors.statusFailed
    DisplayState.CANCELLED -> Nb.colors.statusReady
}

/**
 * 전송 센터: Active · Pending · Completed · Failed. 모든 값은 [TransferCenter.build]가 실제 상태(수신 세션·보내기 묶음·영속 기록)에서 만든 것이다.
 */
@Composable
fun TransfersScreen(model: TransferCenterModel, actions: TransferActions, contentPadding: PaddingValues) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = contentPadding, verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
        section("진행 중", model.active, "지금 진행 중인 전송이 없습니다.", "a", actions)
        section("대기 중", model.pending, "수락이나 순서를 기다리는 전송이 없습니다.", "p", actions)
        section("실패·취소", model.failed, "실패하거나 취소된 전송이 없습니다.", "f", actions)
        section("완료", model.completed, "완료된 전송이 없습니다.", "c", actions)
        if (model.completed.isNotEmpty() || model.failed.isNotEmpty()) {
            item(key = "more") {
                Hint("끝난 전송은 최근 것만 보입니다. 파일별 기록과 정리는 기록 탭에서 할 수 있습니다.", Modifier.padding(top = Nb.spacing.sm))
            }
        }
    }
}

private fun LazyListScope.section(title: String, list: List<TransferItem>, empty: String, prefix: String, actions: TransferActions) {
    item(key = "$prefix-head") { SectionHeader(if (list.isEmpty()) title else "$title ${list.size}건") }
    if (list.isEmpty()) {
        item(key = "$prefix-empty") { Hint(empty) }
    } else {
        items(list, key = { "$prefix-${it.id}" }) { TransferCard(it, actions) }
    }
}

/** 전송 한 건: 방향·이름·상대 기기·파일 수·용량·상태·진행률·오류 원인·가능한 동작. */
@Composable
fun TransferCard(item: TransferItem, actions: TransferActions, modifier: Modifier = Modifier) {
    val send = item.direction == Direction.SEND
    val active = item.state.isInProgress && item.state != DisplayState.QUEUED && item.state != DisplayState.CREATED
    GlassCard(modifier = modifier, level = if (active) GlassLevel.Active else GlassLevel.Functional) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.md)) {
            Icon(
                if (send) NbIcons.ArrowUp else NbIcons.ArrowDown,
                contentDescription = if (send) "보냄" else "받음",
                // 방향은 화살표 모양 + 색 + 문장으로(색만으로 구분하지 않는다 — v0.1.3 B11).
                tint = if (send) Nb.colors.actionSecondary else Nb.colors.statusConnected, modifier = Modifier.size(24.dp),
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(item.title, style = MaterialTheme.typography.titleSmall, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    if (send) "${item.peer}(으)로 보냄" else "${item.peer}에서 받음",
                    style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
            }
        }
        ActionRow {
            StatusPill(DisplayStates.label(item.state, item.direction), stateColor(item.state))
        }
        Text(
            listOfNotNull("파일 ${item.fileCount}개", Format.bytes(item.totalBytes), item.note).joinToString(" · "),
            style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
        )
        if (item.state.isInProgress && item.state != DisplayState.WAITING_FOR_APPROVAL) {
            LinearProgressIndicator(progress = { item.progress }, modifier = Modifier.fillMaxWidth())
            Text(
                "${Format.bytes(item.transferredBytes)} / ${Format.bytes(item.totalBytes)}",
                style = MaterialTheme.typography.bodySmall, color = Nb.colors.textSecondary,
            )
        }
        when {
            item.state == DisplayState.WAITING_FOR_APPROVAL && send -> Hint("받는 기기 화면에서 수락을 기다리는 중입니다(최대 60초).")
            item.state == DisplayState.WAITING_FOR_APPROVAL -> Hint("이 화면에 뜬 받기 요청 창에서 수락하거나 거절하세요. 60초 안에 응답하지 않으면 자동으로 거절됩니다.")
            item.state == DisplayState.VERIFYING && !send -> Hint("받은 데이터를 확인하고 저장하는 중입니다. 저장이 끝나야 완료로 표시됩니다.")
        }
        if (item.errorCode != null && !item.state.isInProgress && item.state != DisplayState.COMPLETED) {
            if (item.state == DisplayState.CANCELLED && item.errorCode == ErrorCode.CONNECTION_REJECTED) Hint(Messages.recovery(ErrorCode.CONNECTION_REJECTED))
            else if (item.state != DisplayState.CANCELLED) ErrorHint(item.errorCode)
        }
        val times = listOfNotNull(
            item.startedAt?.let { "시작 ${Format.time(it)}" },
            item.completedAt?.let { (if (item.state == DisplayState.COMPLETED) "완료 " else "종료 ") + Format.time(it) },
        )
        if (times.isNotEmpty()) Text(times.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = Nb.colors.textTertiary)
        if (item.actions.isNotEmpty()) {
            ActionRow(alignEnd = true) {
                if (TransferAction.VIEW_HISTORY in item.actions) NbButton("기록 보기", actions.onViewHistory)
                if (TransferAction.CANCEL in item.actions) NbButton(if (send) "보내기 취소" else "받기 취소", { actions.onCancel(item) }, kind = NbButtonKind.Secondary)
                if (TransferAction.RETRY in item.actions) NbButton("실패한 파일 재시도", { actions.onRetry(item) }, kind = NbButtonKind.Primary)
            }
        }
    }
}
