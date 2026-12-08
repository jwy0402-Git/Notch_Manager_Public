package com.nixuslab.notchbridge.core.cleanup

import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.TransferState

/**
 * 보낸 원본 정리 판정(v0.1.3 B3, 지시서 §3·§5) — Android API 없이 시험할 수 있는 부분.
 *
 * - 이 기기의 원본만, OS 휴지통(MediaStore)으로만 — 사진·동영상·음악만(문서는 시스템이 거부). 휴지통을 쓸 수 없으면 원본을 그대로 둔다(영구 삭제 없음).
 * - 자격: 보낸 기록이 COMPLETED + 받는 쪽 확인 + 전송 당시 SHA-256 + 휴지통 URI(MediaStore 항목) + Android 11(API 30) 이상 + 같은 원본을 보내는 중이 아님.
 * - 동일성: 원본을 읽을 수 있으면 크기·수정 시각을 비교한다(다르면 SOURCE_CHANGED). 앱을 다시 켜 공유 권한이 사라졌으면 자동 확인이 불가능하므로
 *   CONFIRMATION_REQUIRED — 시스템 휴지통 창의 미리보기로 사용자가 확인한다. 항목이 없으면 SOURCE_MISSING(요청하지 않음 — 없는 항목도 시스템 창은 뜨고
 *   허용하면 RESULT_OK가 오므로, 결과 코드만으로 "옮김"이라고 기록하지 않기 위해서다. 에뮬레이터 확인 2026-11-16).
 * - 증거가 없는 이전 기록은 NOT_ACKNOWLEDGED로 두고 보완하지 않는다.
 */
enum class Verdict {
    /** 휴지통 이동 가능(동일성 확인됨) */
    ELIGIBLE,
    /** 휴지통 이동 가능 — 동일성은 시스템 창 미리보기로 사용자가 확인 */
    CONFIRMATION_REQUIRED,
    ALREADY_TRASHED,
    SOURCE_MISSING,
    SOURCE_CHANGED,
    /** 전송 완료 확인 불가(받는 쪽 확인·SHA-256 기록 없음) */
    NOT_ACKNOWLEDGED,
    PERMISSION_DENIED,
    /** 휴지통 미지원(MediaStore가 아닌 저장 위치·Android 10) */
    UNSUPPORTED,
    /** 같은 원본을 보내는 중 */
    IN_USE,
    /** 보낸 완료 기록이 아님 */
    NOT_ELIGIBLE,
}

/** 원본을 지금 읽어 본 결과. */
sealed class SourceProbe {
    data class Readable(val size: Long?, val modifiedMillis: Long?) : SourceProbe()
    /** 항목은 있지만 이 앱에 읽기 권한이 없다(재시작 뒤 공유 권한 만료 등). */
    data object NoAccess : SourceProbe()
    data object Missing : SourceProbe()
}

data class Candidate(val recordId: String, val fileName: String, val size: Long, val peerAlias: String, val verdict: Verdict) {
    val actionable: Boolean get() = verdict == Verdict.ELIGIBLE || verdict == Verdict.CONFIRMATION_REQUIRED
}

object CleanupRules {
    /** MediaStore 휴지통 요청은 Android 11(API 30)부터. */
    const val MIN_TRASH_SDK = 30

    /**
     * MediaStore 휴지통은 사진·동영상·음악(미디어 항목)만 받는다 — PDF 같은 문서는 MediaStore에 있어도
     * "All requested items must be Media items"로 거부된다(Galaxy S25 Ultra · Android 17 실기 확인 2026-11-16).
     */
    fun isMediaMime(mime: String?): Boolean {
        val m = mime?.lowercase() ?: return false
        return m.startsWith("image/") || m.startsWith("video/") || m.startsWith("audio/")
    }

    /** 기록·환경만 보는 단계(원본을 읽기 전). null이면 원본을 확인해야 한다. */
    fun precheck(r: TransferRecord, sdkInt: Int, busyLocations: Set<String>): Verdict? {
        if (r.direction != Direction.SEND || r.state != TransferState.COMPLETED) return Verdict.NOT_ELIGIBLE
        when (r.cleanup?.state) {
            CleanupState.TRASHED -> return Verdict.ALREADY_TRASHED
            CleanupState.TRASHING -> return Verdict.IN_USE
            else -> Unit
        }
        if (!r.acknowledged || r.sha256 == null) return Verdict.NOT_ACKNOWLEDGED
        if (sdkInt < MIN_TRASH_SDK || r.trashUri == null || !isMediaMime(r.mimeType)) return Verdict.UNSUPPORTED
        if (r.location != null && r.location in busyLocations) return Verdict.IN_USE
        return null
    }

    /** 원본을 읽어 본 결과로 최종 판정. */
    fun judge(r: TransferRecord, probe: SourceProbe): Verdict = when (probe) {
        SourceProbe.Missing -> Verdict.SOURCE_MISSING
        SourceProbe.NoAccess -> Verdict.CONFIRMATION_REQUIRED
        is SourceProbe.Readable -> {
            val sizeChanged = probe.size != null && probe.size != r.size
            // MediaStore DATE_MODIFIED는 초 단위다 — 초 단위로 비교한다.
            val modifiedChanged = probe.modifiedMillis != null && r.sourceModifiedMillis != null &&
                probe.modifiedMillis / 1000 != r.sourceModifiedMillis / 1000
            if (sizeChanged || modifiedChanged) Verdict.SOURCE_CHANGED else Verdict.ELIGIBLE
        }
    }

    fun candidate(r: TransferRecord, verdict: Verdict) = Candidate(r.id, r.fileName, r.size, r.peerAlias, verdict)

    /** 실행하지 않은 판정을 기록에 남길 상태(나머지는 기록하지 않음). */
    fun stateFor(verdict: Verdict): CleanupState? = when (verdict) {
        Verdict.SOURCE_MISSING -> CleanupState.SOURCE_MISSING
        Verdict.SOURCE_CHANGED -> CleanupState.SOURCE_CHANGED
        Verdict.PERMISSION_DENIED -> CleanupState.PERMISSION_DENIED
        Verdict.UNSUPPORTED -> CleanupState.UNSUPPORTED
        else -> null
    }
}
