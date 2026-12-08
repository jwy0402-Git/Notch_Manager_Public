package com.nixuslab.notchbridge.core.transfer

import kotlinx.serialization.Serializable

/** §7 오류 코드. */
@Serializable
enum class ErrorCode {
    DEVICE_NOT_FOUND,
    DEVICE_OFFLINE,
    NETWORK_UNREACHABLE,
    PERMISSION_DENIED,
    CONNECTION_REJECTED,
    TLS_VERIFICATION_FAILED,
    PROTOCOL_INCOMPATIBLE,
    TRANSFER_INTERRUPTED,
    TRANSFER_CANCELLED,
    FILE_NOT_FOUND,
    FILE_ACCESS_REVOKED,
    STORAGE_INSUFFICIENT,
    CHECKSUM_MISMATCH,
    PORT_CONFLICT,
}

/** §6 전송 상태. */
@Serializable
enum class TransferState {
    READY,
    QUEUED,
    WAITING_FOR_DEVICE,
    WAITING_FOR_APPROVAL,
    TRANSFERRING,
    VERIFYING,
    COMPLETED,
    FAILED,
    CANCELLED;

    /** COMPLETED·CANCELLED는 끝 상태(다시 시작은 새 전송). FAILED는 재시도(→QUEUED)할 수 있다. */
    val isTerminal: Boolean get() = this == COMPLETED || this == CANCELLED

    /** 진행 중(끝 상태도 FAILED도 아님). */
    val isInProgress: Boolean get() = !isTerminal && this != FAILED

    internal val chainIndex: Int
        get() = when (this) {
            READY -> 0
            QUEUED -> 1
            WAITING_FOR_DEVICE -> 2
            WAITING_FOR_APPROVAL -> 3
            TRANSFERRING -> 4
            VERIFYING -> 5
            COMPLETED -> 6
            FAILED, CANCELLED -> -1
        }
}

@Serializable
data class TransferStatus(
    val state: TransferState = TransferState.READY,
    val errorCode: ErrorCode? = null,
    val retryCount: Int = 0,
)

sealed class Transition {
    data class Applied(val status: TransferStatus) : Transition()
    data class Ignored(val status: TransferStatus, val reason: String) : Transition()

    val result: TransferStatus
        get() = when (this) {
            is Applied -> status
            is Ignored -> status
        }
}

/**
 * §6 상태 머신.
 * - READY → QUEUED → WAITING_FOR_DEVICE → WAITING_FOR_APPROVAL → TRANSFERRING → VERIFYING → COMPLETED (앞으로만, 건너뛰기 허용)
 * - COMPLETED는 VERIFYING에서만(검증 전 완료 금지).
 * - 어느 진행 단계든 → FAILED(오류 코드) | CANCELLED.
 * - FAILED → QUEUED(재시도, 같은 항목의 retryCount + 1) 또는 → CANCELLED.
 * - COMPLETED·CANCELLED는 끝 상태: 이후 이벤트(중복 완료 포함)는 무시.
 */
object TransferStateMachine {
    fun transition(current: TransferStatus, target: TransferState, error: ErrorCode? = null): Transition {
        val from = current.state
        if (from.isTerminal) return Transition.Ignored(current, "$from is terminal")
        if (from == target) return Transition.Ignored(current, "duplicate $target")

        return when (target) {
            TransferState.FAILED -> Transition.Applied(
                current.copy(state = TransferState.FAILED, errorCode = error ?: ErrorCode.TRANSFER_INTERRUPTED),
            )
            TransferState.CANCELLED -> Transition.Applied(
                current.copy(state = TransferState.CANCELLED, errorCode = error ?: ErrorCode.TRANSFER_CANCELLED),
            )
            else -> when {
                from == TransferState.FAILED && target == TransferState.QUEUED -> Transition.Applied(
                    TransferStatus(TransferState.QUEUED, null, current.retryCount + 1),
                )
                from == TransferState.FAILED -> Transition.Ignored(current, "FAILED only retries to QUEUED")
                target == TransferState.COMPLETED && from != TransferState.VERIFYING ->
                    Transition.Ignored(current, "COMPLETED requires VERIFYING (was $from)")
                target.chainIndex > from.chainIndex -> Transition.Applied(current.copy(state = target, errorCode = null))
                else -> Transition.Ignored(current, "backward $from -> $target")
            }
        }
    }
}
