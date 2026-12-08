package com.nixuslab.notchbridge.ui

import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.TransferState

/** 전송 기록 화면의 보기(v0.1.3 B5). 바꾸면 선택을 비운다 — 일괄 동작은 지금 보이는 기록에만. */
enum class HistoryFilter(val label: String) { ALL("전체"), SENT("보냄"), RECEIVED("받음") }

/** 일괄 기록 삭제의 문구 종류. */
enum class DeleteKind { SENT_ONLY, RECEIVED_ONLY, MIXED }

/**
 * 전송 기록 일괄 선택 규칙(v0.1.3 B5) — 화면과 분리해 시험한다.
 * 보낸 기록: 원본 휴지통·목록에서 제거(기록만), 받은 기록: 수신 기록 삭제(기록만 — 받은 파일은 그대로). 진행 중인 기록은 고를 수 없다.
 */
object HistorySelection {
    fun visible(history: List<TransferRecord>, filter: HistoryFilter): List<TransferRecord> = when (filter) {
        HistoryFilter.ALL -> history
        HistoryFilter.SENT -> history.filter { it.direction == Direction.SEND }
        HistoryFilter.RECEIVED -> history.filter { it.direction == Direction.RECEIVE }
    }

    /** "모두 선택": 보이는 기록 중 끝난 것 전부. */
    fun selectAll(visible: List<TransferRecord>): Set<String> = visible.filter { !it.state.isInProgress }.map { it.id }.toSet()

    fun allSelected(visible: List<TransferRecord>, selected: Set<String>): Boolean {
        val ids = selectAll(visible)
        return ids.isNotEmpty() && selected.containsAll(ids)
    }

    /** 보이는 기록 중 고른 것(지워졌거나 진행 중이 된 기록은 빠진다). */
    fun chosen(visible: List<TransferRecord>, selected: Set<String>): List<TransferRecord> =
        visible.filter { it.id in selected && !it.state.isInProgress }

    /** 원본 휴지통 후보: 고른 것 중 완료된 보낸 기록이고 아직 휴지통이 아닌 것(자격 판정은 미리보기가 이유와 함께 한다). */
    fun trashIds(chosen: List<TransferRecord>): List<String> = chosen
        .filter { it.direction == Direction.SEND && it.state == TransferState.COMPLETED && it.cleanup?.state != CleanupState.TRASHED }
        .map { it.id }

    fun deleteKind(chosen: List<TransferRecord>): DeleteKind = when {
        chosen.all { it.direction == Direction.SEND } -> DeleteKind.SENT_ONLY
        chosen.all { it.direction == Direction.RECEIVE } -> DeleteKind.RECEIVED_ONLY
        else -> DeleteKind.MIXED
    }
}
