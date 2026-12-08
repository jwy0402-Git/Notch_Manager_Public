package com.nixuslab.notchbridge.ui

import com.nixuslab.notchbridge.core.store.RecordNotes
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.TransferState

/**
 * 전송 기록 화면의 줄(v0.1.3 B4): 같은 묶음(jobId)의 같은 폴더 파일들은 한 줄("폴더 X · 파일 N개 · 크기 · 상태")로 묶고,
 * 펼치면 파일 기록이 보인다. 기록 자체는 파일 단위 그대로(원본 정리·삭제 선택도 파일 기록 단위).
 */
sealed class HistoryGroup {
    data class Single(val record: TransferRecord) : HistoryGroup()

    data class Folder(val key: String, val records: List<TransferRecord>) : HistoryGroup() {
        val first: TransferRecord get() = records.first()
        val root: String get() = first.folderRoot ?: ""
        val fileCount: Int get() = records.size
        val totalBytes: Long get() = records.sumOf { it.size }
        val completed: Int get() = records.count { it.state == TransferState.COMPLETED }
        val failed: Int get() = records.count { it.state == TransferState.FAILED }
        val cancelled: Int get() = records.count { it.state == TransferState.CANCELLED }
        val inProgress: Int get() = records.count { it.state.isInProgress }
        val flattened: Boolean get() = records.any { it.note == RecordNotes.FLATTENED }
        val skipped: Int get() = records.maxOf { it.folderSkipped ?: 0 }
        val updatedAt: Long get() = records.maxOf { it.updatedAt }

        /** 폴더는 모든 파일이 끝나야 완료 — 일부만 끝난 폴더를 완료로 보이지 않는다. */
        fun statusText(): String = when {
            inProgress > 0 -> "진행 중 · 완료 $completed/$fileCount"
            failed == 0 && cancelled == 0 -> "완료"
            failed > 0 -> "실패 ${failed}개" + if (completed > 0) " · 완료 ${completed}개" else ""
            else -> "취소됨"
        }
    }

    companion object {
        /** [history]는 최신순. 폴더 묶음은 그 묶음의 가장 최신 기록 자리에 한 줄로, 묶음 안은 파일 순서(오래된 것부터). */
        fun of(history: List<TransferRecord>): List<HistoryGroup> {
            val order = ArrayList<Any>()
            val folders = LinkedHashMap<String, ArrayList<TransferRecord>>()
            for (r in history) {
                if (r.folderRoot == null) {
                    order += r
                } else {
                    val list = folders[r.groupKey]
                    if (list == null) {
                        folders[r.groupKey] = arrayListOf(r)
                        order += r.groupKey
                    } else {
                        list += r
                    }
                }
            }
            return order.map { o ->
                when (o) {
                    is TransferRecord -> Single(o)
                    else -> {
                        val key = o as String
                        Folder(key, folders.getValue(key).sortedBy { it.createdAt })
                    }
                }
            }
        }
    }
}
