package com.nixuslab.notchbridge.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.core.cleanup.Candidate
import com.nixuslab.notchbridge.core.cleanup.Verdict
import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord

/** 보낸 원본 정리·기록 삭제 화면 문구(v0.1.3 B3). 원본 정리와 기록 삭제는 다른 버튼·다른 확인 창이다. */
object CleanupText {
    const val UNSUPPORTED = "이 파일은 현재 저장 위치에서 안전한 휴지통 이동을 지원하지 않습니다. 원본은 유지되었습니다."

    fun verdict(v: Verdict): String = when (v) {
        Verdict.ELIGIBLE -> "휴지통 이동 가능"
        Verdict.CONFIRMATION_REQUIRED -> "휴지통 이동 가능 · 원본 확인은 다음 시스템 창의 미리보기로"
        Verdict.ALREADY_TRASHED -> "이미 휴지통으로 옮김"
        Verdict.SOURCE_MISSING -> "원본 없음(옮겨졌거나 지워짐)"
        Verdict.SOURCE_CHANGED -> "보낸 뒤 원본이 바뀜"
        Verdict.NOT_ACKNOWLEDGED -> "전송 완료 확인 불가(이전 기록이거나 받는 쪽 확인 없음)"
        Verdict.PERMISSION_DENIED -> "권한 부족"
        Verdict.UNSUPPORTED -> UNSUPPORTED
        Verdict.IN_USE -> "같은 파일을 보내는 중"
        Verdict.NOT_ELIGIBLE -> "보낸 완료 기록이 아님"
    }

    fun state(c: CleanupState?, error: String?): String? = when (c) {
        CleanupState.TRASHED -> "원본 휴지통 이동됨"
        CleanupState.TRASHING -> "휴지통으로 옮기는 중"
        CleanupState.SOURCE_CHANGED -> "원본이 바뀌어 그대로 둠"
        CleanupState.SOURCE_MISSING -> "원본 위치 확인 안 됨"
        CleanupState.PERMISSION_DENIED -> "권한 부족으로 그대로 둠"
        CleanupState.UNSUPPORTED -> UNSUPPORTED
        CleanupState.FAILED -> "휴지통 이동 실패 · 원본 유지" + (if (error == "INTERRUPTED") "(정리 도중 앱 종료)" else "")
        CleanupState.NOT_REQUESTED -> if (error == "USER_CANCELLED") "휴지통 이동 취소함 · 원본 유지" else null
        else -> null
    }

    fun kind(kind: String?): String = when (kind) {
        "MEDIA" -> "사진·동영상·음악(MediaStore) — 휴지통 사용 가능"
        "DOCUMENT_MEDIA" -> "파일 앱 항목(MediaStore와 연결) — 휴지통 사용 가능"
        "OTHER" -> "다른 앱의 공유 위치 — 휴지통 미지원"
        else -> "기록 없음(이전 버전)"
    }
}

/** 원본 정리 확인 — 실제로 옮길 수와 용량, 그대로 둘 항목과 이유. */
@Composable
fun CleanupConfirmDialog(candidates: List<Candidate>, onConfirm: (List<String>) -> Unit, onDismiss: () -> Unit) {
    val go = candidates.filter { it.actionable }
    val bytes = go.sumOf { it.size }
    val viaPreview = go.count { it.verdict == Verdict.CONFIRMATION_REQUIRED }
    val skipped = candidates.filter { !it.actionable }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (go.isEmpty()) "휴지통으로 옮길 수 있는 원본이 없습니다" else "보낸 원본 ${go.size}개를 휴지통으로") },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (go.isNotEmpty()) {
                    Text("${go.size}개 · ${Format.bytes(bytes)}를 이 폰의 휴지통으로 옮깁니다. 받은 기기의 파일과 전송 기록은 그대로 남습니다.")
                    Text("다음에 뜨는 시스템 창에서 한 번 더 허용해야 옮겨집니다. 휴지통에서 일정 기간 되돌릴 수 있습니다.", style = MaterialTheme.typography.bodySmall)
                }
                if (viaPreview > 0) {
                    Text(
                        "그중 ${viaPreview}개는 앱을 다시 켜서 원본을 자동으로 확인할 수 없습니다. 시스템 창의 미리보기가 보낸 파일과 같은지 확인하세요.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
                if (skipped.isNotEmpty()) {
                    // 모두 선택이면 수백 개일 수 있다 — 이유별로 개수와 몇 개의 이름만(v0.1.3 B5).
                    Text("그대로 둘 항목 ${skipped.size}개", fontWeight = FontWeight.SemiBold)
                    skipped.groupBy { it.verdict }.forEach { (verdict, list) ->
                        val names = list.take(3).joinToString(", ") { it.fileName } + if (list.size > 3) " 외 ${list.size - 3}개" else ""
                        Text("• ${CleanupText.verdict(verdict)} — ${list.size}개 ($names)", style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        },
        confirmButton = {
            if (go.isNotEmpty()) TextButton(onClick = { onConfirm(go.map { it.recordId }) }) { Text("휴지통으로 이동") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(if (go.isEmpty()) "닫기" else "취소") } },
    )
}

/** 기록만 지우기 확인 — 파일은 지우지 않는다. 보낸 기록을 지우면 그 원본은 이후 원본 정리 대상이 아니다(근거가 기록에 있다). */
@Composable
fun HistoryDeleteDialog(count: Int, kind: DeleteKind = DeleteKind.MIXED, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val (title, body, action) = when (kind) {
        DeleteKind.RECEIVED_ONLY -> Triple("받은 기록 ${count}건 삭제", "기록만 지웁니다. 받은 파일은 지우지 않고 그대로 남습니다.", "수신 기록 삭제")
        DeleteKind.SENT_ONLY -> Triple(
            "보낸 기록 ${count}건을 목록에서 제거",
            "기록만 지웁니다. 보낸 원본과 받은 기기의 파일은 그대로입니다. 제거한 기록의 원본은 이후 '원본 휴지통으로'를 쓸 수 없습니다.",
            "목록에서 제거",
        )
        DeleteKind.MIXED -> Triple(
            "전송 기록 ${count}건 삭제",
            "기록만 지웁니다. 보낸 원본과 받은 파일은 지우지 않습니다. 제거한 보낸 기록의 원본은 이후 '원본 휴지통으로'를 쓸 수 없습니다. 진행 중인 전송은 지워지지 않습니다.",
            "기록 삭제",
        )
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(body) },
        confirmButton = { TextButton(onClick = onConfirm) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("취소") } },
    )
}

/** 전송 상세 — 원본 위치·확인 근거·정리 상태. */
@Composable
fun RecordDetailsDialog(r: TransferRecord, onOpen: (() -> Unit)?, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(r.fileName) },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                val send = r.direction == Direction.SEND
                Text("${if (send) "받는 기기" else "보낸 기기"}: ${r.peerAlias} · 코드 ${Format.shortCode(r.peerFingerprint)}")
                Text("크기: ${Format.bytes(r.size)} · ${Format.time(r.updatedAt)}")
                Text("상태: ${Format.state(r.state, r.direction)}" + (r.errorCode?.let { " · $it" } ?: ""))
                r.relativePath?.let { Text("폴더 안 위치: $it", style = MaterialTheme.typography.bodySmall) }
                r.note?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                if (r.route == "local-pull") Text("경로: 같은 네트워크 · PC가 가져감")
                r.sha256?.let { Text("SHA-256: ${it.take(16)}…", style = MaterialTheme.typography.bodySmall) }
                if (send) {
                    Text(if (r.acknowledged) "받는 쪽 확인: 있음(크기·SHA-256 확인 뒤 확정)" else "받는 쪽 확인: 없음", style = MaterialTheme.typography.bodySmall)
                    Text("원본 종류: ${CleanupText.kind(r.sourceKind)}", style = MaterialTheme.typography.bodySmall)
                    Text("원본 위치: ${r.location ?: "기록 없음"}", style = MaterialTheme.typography.bodySmall)
                    CleanupText.state(r.cleanup?.state, r.cleanup?.error)?.let { Text("원본 정리: $it", style = MaterialTheme.typography.bodySmall) }
                } else {
                    Text("저장 위치: ${r.location ?: "-"}", style = MaterialTheme.typography.bodySmall)
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("닫기") } },
        dismissButton = { if (onOpen != null) TextButton(onClick = onOpen) { Text("원본 위치 열기") } },
    )
}
