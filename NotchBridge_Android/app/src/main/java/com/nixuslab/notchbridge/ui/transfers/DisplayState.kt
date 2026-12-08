package com.nixuslab.notchbridge.ui.transfers

import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState

/**
 * 화면에 보이는 전송 상태 — Android·Windows 공통 계약(v0.1.3 B8, 지시서 §8).
 * 값은 엔진의 실제 상태([TransferState])에서만 만든다([DisplayStates.of]). 화면이 따로 지어내는 상태는 없다.
 *
 * COMMITTING: 이 엔진에는 따로 없다 — 받은 파일의 검증과 최종 저장(폴더는 모든 파일이 확인된 뒤 반영)이 모두 VERIFYING 안에서
 * 일어나고, 저장까지 끝나야 COMPLETED가 된다. 그래서 [DisplayStates.of]는 COMMITTING을 만들지 않고 VERIFYING을 "검증·저장 중"으로 보인다.
 */
enum class DisplayState {
    CREATED, QUEUED, CONNECTING, WAITING_FOR_APPROVAL, TRANSFERRING, VERIFYING, COMMITTING, COMPLETED, FAILED, CANCELLED, INTERRUPTED;

    val isInProgress: Boolean get() = this != COMPLETED && this != FAILED && this != CANCELLED && this != INTERRUPTED
}

object DisplayStates {
    /** 엔진 상태 → 화면 상태. FAILED는 원인이 중단(TRANSFER_INTERRUPTED: 연결 끊김·앱 종료)이면 INTERRUPTED로 구분한다. */
    fun of(state: TransferState, error: ErrorCode? = null): DisplayState = when (state) {
        TransferState.READY -> DisplayState.CREATED
        TransferState.QUEUED -> DisplayState.QUEUED
        TransferState.WAITING_FOR_DEVICE -> DisplayState.CONNECTING
        TransferState.WAITING_FOR_APPROVAL -> DisplayState.WAITING_FOR_APPROVAL
        TransferState.TRANSFERRING -> DisplayState.TRANSFERRING
        TransferState.VERIFYING -> DisplayState.VERIFYING
        TransferState.COMPLETED -> DisplayState.COMPLETED
        TransferState.FAILED -> if (error == ErrorCode.TRANSFER_INTERRUPTED) DisplayState.INTERRUPTED else DisplayState.FAILED
        TransferState.CANCELLED -> DisplayState.CANCELLED
    }

    /** 진행 중인 파일이 여럿일 때 묶음을 대표하는 상태(가장 앞선 일). */
    private val ACTIVE_ORDER = listOf(
        DisplayState.TRANSFERRING, DisplayState.VERIFYING, DisplayState.WAITING_FOR_APPROVAL,
        DisplayState.CONNECTING, DisplayState.QUEUED, DisplayState.CREATED,
    )

    /**
     * 여러 파일(한 번의 전송)의 상태. 하나라도 진행 중이면 진행 중 — 모든 파일이 끝나기(검증·저장 포함) 전에는 COMPLETED가 아니다.
     * 끝난 뒤: 실패가 있으면 FAILED(전부 중단이면 INTERRUPTED), 실패 없이 취소가 있으면 CANCELLED, 모두 완료면 COMPLETED.
     */
    fun aggregate(files: List<Pair<TransferState, ErrorCode?>>): DisplayState {
        if (files.isEmpty()) return DisplayState.CREATED
        val states = files.map { of(it.first, it.second) }
        ACTIVE_ORDER.firstOrNull { it in states }?.let { return it }
        val failed = states.filter { it == DisplayState.FAILED || it == DisplayState.INTERRUPTED }
        return when {
            failed.isNotEmpty() -> if (failed.all { it == DisplayState.INTERRUPTED }) DisplayState.INTERRUPTED else DisplayState.FAILED
            states.any { it == DisplayState.CANCELLED } -> DisplayState.CANCELLED
            else -> DisplayState.COMPLETED
        }
    }

    fun label(state: DisplayState, direction: Direction): String = when (state) {
        DisplayState.CREATED -> "준비 중"
        DisplayState.QUEUED -> "대기 중"
        DisplayState.CONNECTING -> "기기 연결 중"
        DisplayState.WAITING_FOR_APPROVAL -> if (direction == Direction.SEND) "상대 수락 대기" else "수락 대기"
        DisplayState.TRANSFERRING -> if (direction == Direction.SEND) "보내는 중" else "받는 중"
        DisplayState.VERIFYING -> if (direction == Direction.SEND) "검증 중" else "검증·저장 중"
        DisplayState.COMMITTING -> "저장 중"
        DisplayState.COMPLETED -> "완료"
        DisplayState.FAILED -> "실패"
        DisplayState.CANCELLED -> "취소됨"
        DisplayState.INTERRUPTED -> "중단됨"
    }
}
