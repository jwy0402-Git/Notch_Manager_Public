package com.nixuslab.notchbridge.ui.workspace

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import com.nixuslab.notchbridge.ui.glass.ActionRow
import com.nixuslab.notchbridge.ui.glass.GlassCard
import com.nixuslab.notchbridge.ui.glass.Hint
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.theme.Nb

/** Control Deck을 열 수 있는 호스트(신뢰한 컴퓨터). */
data class WorkspaceHost(val fingerprint: String, val alias: String, /** Windows PC인가 — 화면을 네트워크로 받아 올 수 있다. */ val windows: Boolean = false)

/** 홈의 작업 공간 카드가 보일 내용(v0.1.4 B1) — 화면 크기·케이블 상태·신뢰한 컴퓨터로 정한다. */
data class WorkspaceEntry(
    /** 확장 화면 줄(태블릿에서만). */
    val displayDetail: String?,
    val canStartDisplay: Boolean,
    /** Control Deck을 열 수 있는 컴퓨터들 — 휴대폰에서도 쓴다. */
    val deckHosts: List<WorkspaceHost>,
    /** 화면을 받아 올 수 있는 Windows PC들(태블릿에서만). */
    val pcDisplayHosts: List<WorkspaceHost> = emptyList(),
    /** 같은 네트워크로 화면을 받아 올 수 있는 Mac들(태블릿에서만, v0.1.4 B2) — 케이블로 이어진 Mac은 위의 케이블 줄에서 연다. */
    val macDisplayHosts: List<WorkspaceHost> = emptyList(),
) {
    companion object {
        /** 태블릿으로 보는 가장 짧은 변(dp) — Android의 관례(sw600dp). */
        const val TABLET_MIN_WIDTH_DP = 600

        /**
         * [smallestWidthDp]: 화면의 가장 짧은 변. [usbHost]: 케이블로 이어진 호스트의 이름(없으면 null). [usbServices]: 그 호스트가 확장 화면을 아는가.
         * [computers]: 신뢰한(해제하지 않은) 컴퓨터들. 보일 것이 없으면 null(휴대폰이고 신뢰한 컴퓨터가 없다).
         */
        fun of(smallestWidthDp: Int, usbHost: String?, usbServices: Boolean, computers: List<WorkspaceHost>, usbWindows: Boolean = false, usbFingerprint: String? = null): WorkspaceEntry? {
            val tablet = smallestWidthDp >= TABLET_MIN_WIDTH_DP
            if (!tablet && computers.isEmpty()) return null
            val detail = when {
                !tablet -> null
                // Windows PC는 케이블로 이어져도 화면을 "PC 화면" 버튼으로 연다(PC가 이 기기로 연결을 여는 구조).
                usbHost != null && usbWindows -> "$usbHost 에 케이블로 연결됨 — 아래 \"$usbHost 화면\"을 누르면 케이블로 화면을 받습니다."
                usbHost == null -> "USB 케이블로 Mac에 연결하면 케이블로, 아니면 아래에서 같은 Wi-Fi·핫스팟의 Mac·PC를 골라 이 태블릿을 모니터로 쓸 수 있습니다."
                !usbServices -> "$usbHost 의 NotchBridge를 v0.1.4 이상으로 업데이트하면 확장 모니터로 쓸 수 있습니다."
                else -> "$usbHost 에 케이블로 연결됨 — 이 태블릿을 확장 모니터로 쓰거나 $usbHost 화면을 그대로 비춥니다."
            }
            val cable = tablet && usbHost != null && usbServices && !usbWindows
            // 케이블로 이어진 Mac은 케이블 줄에서 연다 — 같은 Mac을 네트워크 줄에 또 보이지 않는다.
            val macs = if (tablet) computers.filter { !it.windows && !(cable && it.fingerprint.equals(usbFingerprint, ignoreCase = true)) } else emptyList()
            return WorkspaceEntry(detail, cable, computers, if (tablet) computers.filter { it.windows } else emptyList(), macs)
        }
    }
}

@Composable
fun WorkspacePanel(
    entry: WorkspaceEntry,
    /** 케이블로 이어진 호스트의 화면 — 모드("extend" · "mirror"). */
    onStartDisplay: (String) -> Unit,
    onOpenDeck: (WorkspaceHost) -> Unit,
    onStartPcDisplay: (WorkspaceHost, String) -> Unit = { _, _ -> },
    /** 같은 네트워크의 Mac 화면. */
    onStartHostDisplay: (WorkspaceHost, String) -> Unit = { _, _ -> },
) {
    val extend = com.nixuslab.notchbridge.core.display.DisplayRequest.MODE_EXTEND
    val mirror = com.nixuslab.notchbridge.core.display.DisplayRequest.MODE_MIRROR
    GlassCard {
        Column(verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
            Text("작업 공간", style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary)
            entry.displayDetail?.let { detail ->
                Hint(detail)
                ActionRow {
                    NbButton("확장 화면 시작", onClick = { onStartDisplay(extend) }, kind = NbButtonKind.Primary, enabled = entry.canStartDisplay)
                    NbButton("화면 복제 시작", onClick = { onStartDisplay(mirror) }, kind = NbButtonKind.Secondary, enabled = entry.canStartDisplay)
                }
            }
            if (entry.macDisplayHosts.isNotEmpty()) {
                Hint("Mac 화면(같은 Wi-Fi·핫스팟) — \"확장\"은 이 태블릿을 Mac의 모니터 하나로, \"복제\"는 Mac의 주 화면을 그대로 비춥니다. 케이블보다 조금 늦을 수 있습니다.")
                entry.macDisplayHosts.forEach { host ->
                    ActionRow {
                        NbButton("${host.alias} 확장", onClick = { onStartHostDisplay(host, extend) }, kind = NbButtonKind.Primary)
                        NbButton("${host.alias} 복제", onClick = { onStartHostDisplay(host, mirror) }, kind = NbButtonKind.Secondary)
                    }
                }
            }
            if (entry.pcDisplayHosts.isNotEmpty()) {
                Hint("Windows PC 화면(같은 Wi-Fi·핫스팟) — \"확장\"은 PC에 가상 모니터(PC 설정 › 태블릿을 확장 모니터로)가 켜져 있어야 하고, \"복제\"는 PC의 주 화면을 그대로 비춥니다. PC에 \"USB 직접 연결 설정\"을 해 두었다면 케이블만으로도 갑니다.")
                entry.pcDisplayHosts.forEach { host ->
                    ActionRow {
                        NbButton("${host.alias} 확장", onClick = { onStartPcDisplay(host, extend) }, kind = NbButtonKind.Primary)
                        NbButton("${host.alias} 복제", onClick = { onStartPcDisplay(host, mirror) }, kind = NbButtonKind.Secondary)
                    }
                }
            }
            if (entry.deckHosts.isEmpty()) {
                Hint("Mac·PC를 신뢰하면 Control Deck(앱 열기 · 단축키 · 상태 보기)을 쓸 수 있습니다.")
            } else {
                Hint("Control Deck — 앱 열기 · 단축키 · 미디어 · 상태 보기")
                ActionRow { entry.deckHosts.forEach { host -> NbButton(host.alias, onClick = { onOpenDeck(host) }, kind = NbButtonKind.Secondary) } }
            }
        }
    }
}
