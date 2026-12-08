package com.nixuslab.notchbridge.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.client.RegisterResult
import com.nixuslab.notchbridge.core.client.TransferException
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.util.Hashing
import com.nixuslab.notchbridge.receive.ReceiveController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun CodeText(fingerprint: String) {
    Text(
        Format.shortCode(fingerprint),
        fontFamily = FontFamily.Monospace,
        fontWeight = FontWeight.SemiBold,
        style = MaterialTheme.typography.bodyMedium,
    )
}

@Composable
fun ErrorHint(code: ErrorCode, note: String? = null) {
    Column {
        Text(Messages.title(code), color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
        Text(Messages.recovery(code), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (note != null) Text(note, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** 처음 연결하는 기기를 신뢰하기 전에 지문 앞 8자를 양쪽 화면에서 비교하게 한다(§8). */
@Composable
fun TrustConfirmDialog(alias: String, model: String?, fingerprint: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("이 기기를 신뢰할까요?") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("$alias${model?.let { " ($it)" } ?: ""}")
                Text("아래는 상대 기기의 코드입니다. 상대 기기의 \"내 기기\"에 보이는 \"이 기기 코드\"와 같은지 확인하세요(상대의 신뢰 창에는 이 기기의 코드가 보이므로 서로 다릅니다).")
                Text(
                    Format.shortCode(fingerprint),
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold,
                    style = MaterialTheme.typography.headlineSmall,
                )
                Text("신뢰는 이름이나 IP가 아니라 이 인증서 지문으로 기억합니다.", style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = { TextButton(onClick = onConfirm) { Text("신뢰") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("취소") } },
    )
}

@Composable
fun ApprovalDialog(pending: ReceiveController.PendingUi, onDecision: (accept: Boolean, trust: Boolean) -> Unit) {
    val r = pending.request
    AlertDialog(
        onDismissRequest = {},
        title = { Text("파일 받기 요청") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("${r.senderAlias}${r.senderModel?.let { " ($it)" } ?: ""}에서 파일 ${r.fileCount}개(${Format.bytes(r.totalBytes)})를 보내려 합니다.")
                // 폴더는 묶어서 "폴더 X · 파일 N개 · 크기"로(B4), 낱개 파일은 이름으로.
                Format.requestLines(r).forEach { Text(it, style = MaterialTheme.typography.bodySmall) }
                if (r.folders.isNotEmpty()) {
                    Text("폴더는 다운로드/NotchBridge 아래에 구조 그대로 저장됩니다. 모든 파일이 확인된 뒤에만 저장합니다.", style = MaterialTheme.typography.bodySmall)
                }
                Column {
                    Text("기기 코드", style = MaterialTheme.typography.labelMedium)
                    CodeText(r.fingerprint)
                }
                Text(
                    when (r.trust) {
                        TrustLevel.TRUSTED -> "신뢰한 기기입니다."
                        else -> "처음 보는 기기입니다. 상대 기기의 \"이 기기 코드\"와 같은지 확인하세요."
                    },
                    style = MaterialTheme.typography.bodySmall,
                )
                if (r.fingerprintMismatch) {
                    Text(
                        "⚠ 이 기기가 알린 지문과 실제 인증서가 다릅니다. 확실하지 않으면 거절하세요.",
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                if (r.trust != TrustLevel.TRUSTED) {
                    // v0.1.3 B3: 처음 보는 기기는 신뢰(페어링)해야 받는다 — "이번만 받기" 없음.
                    Text("받으려면 이 기기를 신뢰해야 합니다. 상대 화면의 코드와 같을 때만 신뢰하세요.", style = MaterialTheme.typography.bodySmall)
                }
                Text("60초 안에 응답하지 않으면 자동으로 거절됩니다.", style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = {
            val unknown = r.trust != TrustLevel.TRUSTED
            TextButton(onClick = { onDecision(true, unknown) }) { Text(if (unknown) "신뢰하고 받기" else "수락") }
        },
        dismissButton = { TextButton(onClick = { onDecision(false, false) }) { Text("거절") } },
    )
}

private sealed class ManualStep {
    data object Input : ManualStep()
    data object Working : ManualStep()
    data class Confirm(val host: String, val port: Int, val result: RegisterResult) : ManualStep()
    data class Error(val code: ErrorCode, val detail: String?) : ManualStep()
}

/**
 * IP·포트 직접 입력(멀티캐스트가 막힌 망, 에뮬레이터 → Mac 호스트 10.0.2.2 등).
 * register는 고정 없이 보내고, 응답 지문이 실제 TLS 인증서와 같아야 다음 단계(신뢰 확인)로 간다.
 */
@Composable
fun ManualAddFlow(onClose: () -> Unit, onTrusted: (fingerprint: String) -> Unit = {}) {
    val graph = NotchBridgeApp.graph
    val scope = rememberCoroutineScope()
    var step by remember { mutableStateOf<ManualStep>(ManualStep.Input) }
    var host by remember { mutableStateOf("") }
    var port by remember { mutableStateOf(Protocol.DEFAULT_PORT.toString()) }

    when (val s = step) {
        ManualStep.Input, ManualStep.Working -> AlertDialog(
            onDismissRequest = onClose,
            title = { Text("IP로 기기 추가") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = host, onValueChange = { host = it.trim() }, label = { Text("IP 주소") },
                        placeholder = { Text("예: 192.168.0.12 (Mac·PC의 주소)") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    )
                    OutlinedTextField(
                        value = port, onValueChange = { v -> port = v.filter { it.isDigit() }.take(5) }, label = { Text("포트") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    if (s == ManualStep.Working) CircularProgressIndicator()
                }
            },
            confirmButton = {
                TextButton(
                    enabled = s == ManualStep.Input && host.isNotEmpty() && (port.toIntOrNull() ?: 0) in 1..65535,
                    onClick = {
                        val h = host
                        val p = port.toInt()
                        step = ManualStep.Working
                        scope.launch {
                            step = withContext(Dispatchers.IO) {
                                try {
                                    ManualStep.Confirm(h, p, graph.registerManually(h, p))
                                } catch (e: TransferException) {
                                    ManualStep.Error(e.code, e.message)
                                } catch (e: Exception) {
                                    ManualStep.Error(ErrorCode.DEVICE_NOT_FOUND, e.message)
                                }
                            }
                        }
                    },
                ) { Text("연결") }
            },
            dismissButton = { TextButton(onClick = onClose) { Text("닫기") } },
        )
        is ManualStep.Confirm -> TrustConfirmDialog(
            alias = s.result.info.alias,
            model = s.result.info.deviceModel,
            fingerprint = s.result.observedFingerprint,
            onConfirm = {
                graph.trustPeer(
                    s.result.observedFingerprint, s.result.info.alias, s.result.info.deviceModel,
                    Protocol.normalizeDeviceType(s.result.info.deviceType), s.host, s.port,
                )
                onTrusted(Hashing.shortCode(s.result.observedFingerprint))
                onClose()
            },
            onDismiss = onClose,
        )
        is ManualStep.Error -> AlertDialog(
            onDismissRequest = onClose,
            title = { Text(Messages.title(s.code)) },
            text = { Text(Messages.recovery(s.code)) },
            confirmButton = { TextButton(onClick = { step = ManualStep.Input }) { Text("다시 입력") } },
            dismissButton = { TextButton(onClick = onClose) { Text("닫기") } },
        )
    }
}
