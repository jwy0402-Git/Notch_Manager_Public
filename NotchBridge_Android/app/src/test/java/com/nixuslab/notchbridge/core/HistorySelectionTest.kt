package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.store.CleanupInfo
import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.ui.DeleteKind
import com.nixuslab.notchbridge.ui.Format
import com.nixuslab.notchbridge.ui.HistoryFilter
import com.nixuslab.notchbridge.ui.HistorySelection
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** v0.1.3 B5 전송 기록 일괄 선택 규칙과 버전·빌드 표기. */
class HistorySelectionTest {
    private fun rec(id: String, dir: Direction, st: TransferState, trashed: Boolean = false) = TransferRecord(
        id, dir, "Peer", "FP", "$id.bin", 10, st, createdAt = 1, updatedAt = 1,
        cleanup = if (trashed) CleanupInfo(state = CleanupState.TRASHED, operationId = "op", requestedAt = 1, confirmed = true) else null,
    )

    private val history = listOf(
        rec("s1", Direction.SEND, TransferState.COMPLETED),
        rec("s2", Direction.SEND, TransferState.TRANSFERRING),
        rec("s3", Direction.SEND, TransferState.COMPLETED, trashed = true),
        rec("s4", Direction.SEND, TransferState.FAILED),
        rec("r1", Direction.RECEIVE, TransferState.COMPLETED),
        rec("r2", Direction.RECEIVE, TransferState.CANCELLED),
    )

    @Test
    fun selectAllIsPerFilterAndSkipsActiveRecords() {
        val sent = HistorySelection.visible(history, HistoryFilter.SENT)
        assertEquals(setOf("s1", "s3", "s4"), HistorySelection.selectAll(sent))
        assertEquals(setOf("r1", "r2"), HistorySelection.selectAll(HistorySelection.visible(history, HistoryFilter.RECEIVED)))
        assertEquals(5, HistorySelection.selectAll(HistorySelection.visible(history, HistoryFilter.ALL)).size)
        val sel = HistorySelection.selectAll(sent) + "s2" + "gone"
        assertTrue(HistorySelection.allSelected(sent, sel))
        assertEquals(listOf("s1", "s3", "s4"), HistorySelection.chosen(sent, sel).map { it.id })
        assertFalse(HistorySelection.allSelected(emptyList(), emptySet()))
    }

    @Test
    fun trashOnlyCompletedUntrashedSentAndDeleteWording() {
        val chosen = HistorySelection.chosen(history, history.map { it.id }.toSet())
        assertEquals(listOf("s1"), HistorySelection.trashIds(chosen))
        assertEquals(DeleteKind.MIXED, HistorySelection.deleteKind(chosen))
        assertEquals(DeleteKind.RECEIVED_ONLY, HistorySelection.deleteKind(chosen.filter { it.direction == Direction.RECEIVE }))
        assertEquals(DeleteKind.SENT_ONLY, HistorySelection.deleteKind(chosen.filter { it.direction == Direction.SEND }))
    }

    /** 화면 표기 빌드 = 앱 타깃 CURRENT_PROJECT_VERSION(versionCode와 다름). 게시 APK는 build-android.sh가 매니페스트 표기를 다시 확인한다. */
    @Test
    fun versionLabelUsesReleaseBuildNotVersionCode() {
        assertEquals("v0.1.3 (Build 5)", Format.versionLabel("0.1.3", 5))
        assertEquals("v0.1.3 (개발 빌드)", Format.versionLabel("0.1.3", 0))
        var dir: File? = File("").absoluteFile
        var pbx: File? = null
        while (dir != null && pbx == null) {
            pbx = File(dir, "Notch_Management/Notch_Management.xcodeproj/project.pbxproj").takeIf { it.exists() }
            dir = dir.parentFile
        }
        val build = pbx!!.readLines().firstNotNullOf { l -> l.trim().removePrefix("CURRENT_PROJECT_VERSION = ").takeIf { it != l.trim() }?.trimEnd(';')?.trim()?.toInt() }
        assertEquals(build, com.nixuslab.notchbridge.BuildConfig.NB_RELEASE_BUILD)
    }
}
