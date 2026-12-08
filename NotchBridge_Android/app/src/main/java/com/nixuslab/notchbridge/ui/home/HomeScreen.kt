package com.nixuslab.notchbridge.ui.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.style.TextOverflow
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.receive.ReceiveController
import com.nixuslab.notchbridge.ui.ErrorHint
import com.nixuslab.notchbridge.ui.device.DeviceCard
import com.nixuslab.notchbridge.ui.device.DeviceMenuItem
import com.nixuslab.notchbridge.ui.device.DevicePresentation
import com.nixuslab.notchbridge.ui.device.NbLayout
import com.nixuslab.notchbridge.ui.device.TrustState
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.GlassLevel
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.glass.SectionHeader
import com.nixuslab.notchbridge.ui.glass.StatusPill
import com.nixuslab.notchbridge.ui.theme.Nb
import com.nixuslab.notchbridge.ui.transfers.TransferActions
import com.nixuslab.notchbridge.ui.transfers.TransferCard
import com.nixuslab.notchbridge.ui.transfers.TransferCenterModel

/** 홈의 기기 동작(실제 호출은 NbApp). */
class DeviceActions(
    val onSelect: (DevicePresentation) -> Unit,
    val onDetails: (DevicePresentation) -> Unit,
    val onTrust: (DevicePresentation) -> Unit,
    val onRetrust: (DevicePresentation) -> Unit,
    val onRevoke: (DevicePresentation) -> Unit,
    val onForget: (DevicePresentation) -> Unit,
    val onSendFiles: (DevicePresentation) -> Unit,
    val onSendFolder: (DevicePresentation) -> Unit,
    val onSendText: (DevicePresentation?) -> Unit,
    val onRefresh: () -> Unit,
    val onManualAdd: () -> Unit,
)

/**
 * 홈(v0.1.3 B11) — 순서: 수신 상태 → 보내기(받는 기기 고르기 + 파일·폴더·텍스트) → 진행 중인 전송 → 대기 중인 요청.
 * 기기 관리(신뢰·해제·IP로 추가)는 "기기" 탭, 끝난 기록과 텍스트는 "활동" 탭에 있다. 주소·기기 코드는 여기에 두지 않는다.
 */
@Composable
fun HomeScreen(
    receiveState: ReceiveController.State,
    multicast: Boolean,
    notifGranted: Boolean,
    onRetryReceiving: () -> Unit,
    onMyDevice: () -> Unit,
    trusted: List<DevicePresentation>,
    selectedFingerprint: String?,
    sendBusy: Boolean,
    sendNote: String?,
    deviceActions: DeviceActions,
    transfers: TransferCenterModel,
    transferActions: TransferActions,
    onOpenActivity: () -> Unit,
    onOpenDevices: () -> Unit,
    contentPadding: PaddingValues,
    /** 작업 공간 카드(v0.1.4 B1) — 태블릿에서만 있다. */
    workspace: com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry? = null,
    onStartDisplay: (String) -> Unit = {},
    onOpenDeck: (com.nixuslab.notchbridge.ui.workspace.WorkspaceHost) -> Unit = {},
    onStartPcDisplay: (com.nixuslab.notchbridge.ui.workspace.WorkspaceHost, String) -> Unit = { _, _ -> },
    onStartHostDisplay: (com.nixuslab.notchbridge.ui.workspace.WorkspaceHost, String) -> Unit = { _, _ -> },
) {
    val sendable = trusted.filter { it.canSend }
    val target = sendable.firstOrNull { it.fingerprint.equals(selectedFingerprint, ignoreCase = true) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = contentPadding, verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
        item(key = "receiver") { ReceiverPanel(receiveState, multicast, notifGranted, onRetryReceiving, onMyDevice) }
        if (workspace != null) item(key = "workspace") { com.nixuslab.notchbridge.ui.workspace.WorkspacePanel(workspace, onStartDisplay, onOpenDeck, onStartPcDisplay, onStartHostDisplay) }
        item(key = "send") { SendPanel(sendable, target, sendBusy, sendNote, deviceActions, onOpenDevices) }

        item(key = "active-head") {
            SectionHeader("진행 중인 전송") { NbButton("활동 보기", onOpenActivity) }
        }
        if (transfers.active.isEmpty()) {
            item(key = "active-empty") { Hint("지금 진행 중인 전송이 없습니다.") }
        }
        items(transfers.active, key = { "a-" + it.id }) { TransferCard(it, transferActions) }

        if (transfers.pending.isNotEmpty()) {
            item(key = "pending-head") { SectionHeader("대기 중인 요청") }
            items(transfers.pending, key = { "w-" + it.id }) { TransferCard(it, transferActions) }
        }
    }
}

/**
 * 기기(v0.1.3 B11) — 신뢰한 기기와 주변 기기. 신뢰(인증서를 확인해 믿는 것)와 연결(지금 닿는 것)은 카드에 따로 보인다.
 * 주소·포트·기기 코드·지문은 "기기 정보" 창에만 있다. 신뢰 해제는 카드의 메뉴 안에 있다(보내기와 나란히 두지 않는다).
 */
@Composable
fun DevicesScreen(
    multicast: Boolean,
    trusted: List<DevicePresentation>,
    nearby: List<DevicePresentation>,
    selectedFingerprint: String?,
    sendBusy: Boolean,
    deviceActions: DeviceActions,
    contentPadding: PaddingValues,
) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = contentPadding, verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
        item(key = "trusted-head") {
            SectionHeader("신뢰한 기기") {
                NbButton("새로고침", deviceActions.onRefresh)
                NbButton("IP로 추가", deviceActions.onManualAdd)
            }
        }
        if (trusted.isEmpty()) {
            item(key = "trusted-empty") { Hint("신뢰한 기기가 아직 없습니다. 아래 주변 기기에서 \"신뢰\"를 누르거나 IP로 추가하세요.") }
        }
        items(trusted, key = { "t-" + it.fingerprint }) { d ->
            val selected = d.canSend && d.fingerprint.equals(selectedFingerprint, ignoreCase = true)
            if (d.trust == TrustState.REVOKED) {
                DeviceCard(
                    d,
                    menu = listOf(DeviceMenuItem("기기 정보") { deviceActions.onDetails(d) }),
                    actions = {
                        NbButton("삭제", { deviceActions.onForget(d) }, kind = NbButtonKind.Destructive)
                        NbButton("다시 신뢰", { deviceActions.onRetrust(d) }, kind = NbButtonKind.Secondary)
                    },
                )
            } else {
                DeviceCard(
                    d,
                    selected = selected,
                    onClick = { deviceActions.onSelect(d) },
                    menu = listOf(
                        DeviceMenuItem("파일 보내기", enabled = !sendBusy) { deviceActions.onSendFiles(d) },
                        DeviceMenuItem("폴더 보내기", enabled = !sendBusy) { deviceActions.onSendFolder(d) },
                        DeviceMenuItem("텍스트 보내기") { deviceActions.onSendText(d) },
                        DeviceMenuItem("기기 정보") { deviceActions.onDetails(d) },
                        DeviceMenuItem("신뢰 해제", destructive = true) { deviceActions.onRevoke(d) },
                    ),
                )
            }
        }
        item(key = "nearby-head") { SectionHeader("주변 기기") }
        if (nearby.isEmpty()) {
            item(key = "nearby-empty") {
                Hint(
                    if (multicast) "주변에 새 기기가 없습니다. Mac의 NotchManager·PC의 NotchBridge를 켜고 새로고침하거나 IP로 추가하세요."
                    else "주변 기기 탐색(멀티캐스트)을 쓸 수 없는 망입니다. IP로 추가하세요.",
                )
            }
        }
        items(nearby, key = { "p-" + it.fingerprint }) { p ->
            DeviceCard(
                p,
                menu = listOf(DeviceMenuItem("기기 정보") { deviceActions.onDetails(p) }),
                actions = { NbButton("신뢰", { deviceActions.onTrust(p) }, kind = NbButtonKind.Secondary, enabled = p.canTrust) },
            )
        }
    }
}

/** 수신 상태 패널: 상태와 스위치만. 주소는 "내 기기 정보"에서. */
@Composable
private fun ReceiverPanel(
    state: ReceiveController.State,
    multicast: Boolean,
    notifGranted: Boolean,
    onRetry: () -> Unit,
    onMyDevice: () -> Unit,
) {
    GlassCard {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Nb.spacing.md)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Nb.spacing.xs)) {
                Text("수신", style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                when (state) {
                    ReceiveController.State.Off -> StatusPill("준비 중", Nb.colors.statusPending)
                    ReceiveController.State.Starting -> StatusPill("켜는 중", Nb.colors.statusPending)
                    is ReceiveController.State.On -> StatusPill("받을 준비됨", Nb.colors.statusConnected)
                    is ReceiveController.State.Failed -> StatusPill("켜지 못함", Nb.colors.statusFailed)
                }
            }
            // 스위치는 없다(v0.1.4 B2 수리 — 사용자 결정): 앱이 켜져 있는 동안 신뢰한 기기에서 받는다.
        }
        Hint(
            when (state) {
                ReceiveController.State.Off -> "수신을 준비하는 중입니다 — 앱이 켜져 있는 동안 신뢰한 기기에서 받습니다."
                ReceiveController.State.Starting -> "수신을 켜는 중입니다…"
                is ReceiveController.State.On -> "앱이 켜져 있는 동안(다른 앱을 쓰거나 화면을 꺼도) 신뢰한 기기의 파일·폴더·텍스트를 묻지 않고 바로 받습니다. 처음 보는 기기는 수락을 묻습니다."
                is ReceiveController.State.Failed -> "수신을 켜지 못했습니다."
            },
        )
        when (state) {
            is ReceiveController.State.On -> {
                if (state.portConflict) ErrorHint(ErrorCode.PORT_CONFLICT, "지금 포트: ${state.port}")
                if (!multicast) {
                    Hint("주변 탐색(멀티캐스트)을 쓸 수 없습니다. Mac·PC에서 이 폰의 주소를 직접 입력하세요(PC: 기기 › IP로 추가).", color = Nb.colors.statusFailed)
                    NbButton("내 주소 보기", onMyDevice, kind = NbButtonKind.Secondary)
                }
            }
            is ReceiveController.State.Failed -> {
                ErrorHint(state.code)
                NbButton("다시 시도", onRetry, kind = NbButtonKind.Secondary)
            }
            else -> Unit
        }
        if (!notifGranted) {
            Hint("알림 권한이 없어 수신 요청이 알림으로 뜨지 않습니다. 받을 때는 이 화면을 열어 두세요.", color = Nb.colors.statusFailed)
        }
    }
}

/**
 * 보내기 패널(v0.1.3 B11): 받는 기기를 고르고 파일·폴더·텍스트를 보낸다. 세 가지를 같은 자리에서 찾을 수 있되,
 * 가장 자주 쓰는 파일 보내기만 채운 버튼이다. 화면이 좁거나 글자가 크면 버튼을 세로로 쌓는다(글자를 줄이지 않는다).
 */
@Composable
private fun SendPanel(sendable: List<DevicePresentation>, target: DevicePresentation?, busy: Boolean, note: String?, actions: DeviceActions, onOpenDevices: () -> Unit) {
    GlassCard(level = if (target != null) GlassLevel.Active else GlassLevel.Functional) {
        Text("보내기", style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary)
        if (sendable.isEmpty()) {
            Hint("보낼 수 있는 신뢰 기기가 없습니다.")
            NbButton("기기에서 신뢰하기", onOpenDevices, kind = NbButtonKind.Secondary)
            return@GlassCard
        }
        Text("받는 기기", style = MaterialTheme.typography.labelMedium, color = Nb.colors.textSecondary)
        // 기기 이름이 길어도 버튼을 좁혀 글자를 꺾지 않는다 — 한 줄에 안 들어가면 다음 줄로 넘어간다.
        ActionRow {
            sendable.forEach { d ->
                val chosen = target != null && d.fingerprint.equals(target.fingerprint, ignoreCase = true)
                NbButton(d.alias, { actions.onSelect(d) }, kind = if (chosen) NbButtonKind.Primary else NbButtonKind.Secondary)
            }
        }
        val enabled = target != null && !busy
        val sendFiles = { target?.let(actions.onSendFiles); Unit }
        val sendFolder = { target?.let(actions.onSendFolder); Unit }
        val sendText = { actions.onSendText(target) }
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val stack = NbLayout.stackActions(maxWidth.value, LocalDensity.current.fontScale)
            if (stack) {
                Column(verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                    NbButton("파일 보내기", sendFiles, Modifier.fillMaxWidth(), NbButtonKind.Primary, enabled)
                    NbButton("폴더 보내기", sendFolder, Modifier.fillMaxWidth(), NbButtonKind.Secondary, enabled)
                    NbButton("텍스트 보내기", sendText, Modifier.fillMaxWidth(), NbButtonKind.Secondary, target != null)
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                    NbButton("파일", sendFiles, Modifier.weight(1f), NbButtonKind.Primary, enabled)
                    NbButton("폴더", sendFolder, Modifier.weight(1f), NbButtonKind.Secondary, enabled)
                    NbButton("텍스트", sendText, Modifier.weight(1f), NbButtonKind.Secondary, target != null)
                }
            }
        }
        if (target == null) Hint("받는 기기를 고르세요.")
        if (note != null) Hint(note, color = Nb.colors.actionSecondary)
        Hint("갤러리·내 파일·다른 앱의 공유 메뉴에서 NotchBridge를 골라 파일·폴더·글을 보낼 수도 있습니다.")
    }
}
