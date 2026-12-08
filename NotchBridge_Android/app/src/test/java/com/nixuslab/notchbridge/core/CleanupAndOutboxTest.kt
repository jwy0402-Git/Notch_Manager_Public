package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.cleanup.CleanupRules
import com.nixuslab.notchbridge.core.cleanup.SourceProbe
import com.nixuslab.notchbridge.core.cleanup.Verdict
import com.nixuslab.notchbridge.core.client.CallHandle
import com.nixuslab.notchbridge.core.client.OutboxSender
import com.nixuslab.notchbridge.core.client.OutgoingFile
import com.nixuslab.notchbridge.core.client.SendListener
import com.nixuslab.notchbridge.core.client.SendSource
import com.nixuslab.notchbridge.core.server.Outbox
import com.nixuslab.notchbridge.core.store.CleanupInfo
import com.nixuslab.notchbridge.core.store.CleanupState
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.HistoryStore
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** v0.1.3 B3: 보낸 원본 정리 판정·기록, 보낼 목록(가져가기) 상태 머신. */
class CleanupAndOutboxTest {
    private fun sent(
        id: String = "s:1",
        state: TransferState = TransferState.COMPLETED,
        ack: Boolean = true,
        sha: String? = "a".repeat(64),
        trashUri: String? = "content://media/external/images/media/7",
        cleanup: CleanupInfo? = null,
        modified: Long? = 1_700_000_000_000,
    ) = TransferRecord(
        id = id, direction = Direction.SEND, peerAlias = "Windows PC", peerFingerprint = "AB", fileName = "photo.jpg", size = 1000,
        state = state, createdAt = 1, updatedAt = 2, location = trashUri, mimeType = "image/jpeg", sha256 = sha, acknowledged = ack, trashUri = trashUri,
        sourceKind = if (trashUri != null) "MEDIA" else "OTHER", sourceModifiedMillis = modified, cleanup = cleanup,
    )

    @Test
    fun precheckRequiresCompletedAcknowledgedMediaStoreSourceOnAndroid11() {
        assertNull(CleanupRules.precheck(sent(), 34, emptySet()))
        assertEquals(Verdict.NOT_ELIGIBLE, CleanupRules.precheck(sent(state = TransferState.FAILED), 34, emptySet()))
        assertEquals(Verdict.NOT_ELIGIBLE, CleanupRules.precheck(sent().copy(direction = Direction.RECEIVE), 34, emptySet()))
        assertEquals("old records have no evidence", Verdict.NOT_ACKNOWLEDGED, CleanupRules.precheck(sent(ack = false), 34, emptySet()))
        assertEquals(Verdict.NOT_ACKNOWLEDGED, CleanupRules.precheck(sent(sha = null), 34, emptySet()))
        assertEquals("Android 10 has no MediaStore trash", Verdict.UNSUPPORTED, CleanupRules.precheck(sent(), 29, emptySet()))
        assertEquals("FileProvider / other provider", Verdict.UNSUPPORTED, CleanupRules.precheck(sent(trashUri = null), 34, emptySet()))
        assertEquals(Verdict.IN_USE, CleanupRules.precheck(sent(), 34, setOf("content://media/external/images/media/7")))
        // 문서(PDF)는 MediaStore에 있어도 시스템 휴지통이 거부한다(Galaxy 실기) → 미지원, 동영상·음악은 지원
        assertEquals(Verdict.UNSUPPORTED, CleanupRules.precheck(sent().copy(mimeType = "application/pdf"), 34, emptySet()))
        assertNull(CleanupRules.precheck(sent().copy(mimeType = "video/mp4"), 34, emptySet()))
        assertNull(CleanupRules.precheck(sent().copy(mimeType = "audio/mpeg"), 34, emptySet()))
        assertEquals(Verdict.UNSUPPORTED, CleanupRules.precheck(sent().copy(mimeType = null), 34, emptySet()))
        val trashed = CleanupInfo(CleanupState.TRASHED, "op", true, 1, 2)
        assertEquals(Verdict.ALREADY_TRASHED, CleanupRules.precheck(sent(cleanup = trashed), 34, emptySet()))
        assertEquals(Verdict.IN_USE, CleanupRules.precheck(sent(cleanup = trashed.copy(state = CleanupState.TRASHING)), 34, emptySet()))
    }

    @Test
    fun probeOutcomesMapToVerdicts() {
        val r = sent()
        assertEquals(Verdict.ELIGIBLE, CleanupRules.judge(r, SourceProbe.Readable(1000, 1_700_000_000_400)))
        assertEquals("same second is the same MediaStore DATE_MODIFIED", Verdict.ELIGIBLE, CleanupRules.judge(r, SourceProbe.Readable(1000, 1_700_000_000_999)))
        assertEquals(Verdict.SOURCE_CHANGED, CleanupRules.judge(r, SourceProbe.Readable(1001, 1_700_000_000_000)))
        assertEquals(Verdict.SOURCE_CHANGED, CleanupRules.judge(r, SourceProbe.Readable(1000, 1_700_000_005_000)))
        assertEquals("no access after restart → user checks the system preview", Verdict.CONFIRMATION_REQUIRED, CleanupRules.judge(r, SourceProbe.NoAccess))
        assertEquals("missing items are never requested (system dialog would still say OK)", Verdict.SOURCE_MISSING, CleanupRules.judge(r, SourceProbe.Missing))
        assertEquals(CleanupState.UNSUPPORTED, CleanupRules.stateFor(Verdict.UNSUPPORTED))
        assertNull(CleanupRules.stateFor(Verdict.NOT_ACKNOWLEDGED))
    }

    @Test
    fun historyRemoveKeepsInProgressAndRestartRecoversInterruptedCleanup() {
        val dir = Files.createTempDirectory("nb-hist").toFile()
        val store = HistoryStore(java.io.File(dir, "history.json"))
        store.upsertAll(listOf(sent("s:a"), sent("s:b", state = TransferState.TRANSFERRING), sent("s:c", cleanup = CleanupInfo(CleanupState.TRASHING, "op", true, 1))))
        assertEquals(listOf("s:a"), store.remove(listOf("s:a", "s:b")))
        assertTrue("in-progress record stays", store.get("s:b") != null)
        val reopened = HistoryStore(java.io.File(dir, "history.json"))
        reopened.recoverInterrupted(99)
        assertEquals(CleanupState.FAILED, reopened.get("s:c")!!.cleanup!!.state)
        assertEquals("INTERRUPTED", reopened.get("s:c")!!.cleanup!!.error)
        assertEquals(TransferState.COMPLETED, reopened.get("s:c")!!.state)
        reopened.clear()
        assertTrue("clear keeps in-progress (now failed) handling consistent", reopened.all().none { it.state == TransferState.COMPLETED })
    }

    private class MemSource(val data: ByteArray, override val displayName: String) : SendSource {
        override val sizeHint = data.size.toLong()
        override val mimeType = "image/jpeg"
        override val modified: String? = null
        override fun open(): InputStream = ByteArrayInputStream(data)
    }

    private fun queued(id: String, bytes: Int): OutgoingFile {
        val f = OutgoingFile(id, MemSource(ByteArray(bytes) { it.toByte() }, "$id.jpg"))
        assertTrue(f.moveTo(TransferState.QUEUED))
        f.sha256 = "b".repeat(64)
        f.size = bytes.toLong()
        return f
    }

    @Test
    fun outboxSenderCompletesWhenThePcConfirmsEachFile() {
        val outbox = Outbox()
        val files = listOf(queued("f1", 100), queued("f2", 200))
        val pc = "CD".repeat(32)
        val worker = Thread {
            // PC: 목록 확인 → 승인 → 파일마다 내려받고 확정 알림
            while (outbox.list(pc).isEmpty()) { outbox.touch(pc); Thread.sleep(20) }
            val offer = outbox.list(pc).single()
            assertFalse("other devices never see it", outbox.list("EF".repeat(32)).isNotEmpty())
            assertTrue(outbox.decide(pc, offer.id, true))
            assertFalse("decision only once", outbox.decide(pc, offer.id, false))
            for (f in offer.files) {
                val file = outbox.fileFor(pc, offer.id, f.id)!!
                assertEquals(f.size, file.open().readBytes().size.toLong())
                outbox.served(pc, offer.id, f.id, f.size)
                assertTrue(outbox.done(pc, offer.id, f.id, true, null))
                assertNull("done files are not served again", outbox.fileFor(pc, offer.id, f.id))
            }
        }
        worker.start()
        OutboxSender(outbox, sleep = { Thread.sleep(10) }).send(pc, OutboxSender.Self("Galaxy", "12".repeat(32)), files, CallHandle(), object : SendListener {})
        worker.join(5_000)
        assertTrue(files.all { it.status.state == TransferState.COMPLETED })
        assertTrue("offer removed after finishing", outbox.isEmpty)
        assertTrue(outbox.isPullClient(pc))
    }

    @Test
    fun outboxSenderRejectionFailureAndNoPoll() {
        val pc = "CD".repeat(32)
        // 거절
        run {
            val outbox = Outbox()
            val files = listOf(queued("r1", 10))
            Thread {
                while (outbox.list(pc).isEmpty()) { outbox.touch(pc); Thread.sleep(10) }
                outbox.decide(pc, outbox.list(pc).single().id, false)
            }.start()
            OutboxSender(outbox, sleep = { Thread.sleep(10) }).send(pc, OutboxSender.Self("G", "1"), files, CallHandle(), object : SendListener {})
            assertEquals(TransferState.FAILED, files[0].status.state)
            assertEquals(ErrorCode.CONNECTION_REJECTED, files[0].status.errorCode)
        }
        // 받는 쪽이 SHA-256 불일치를 알림
        run {
            val outbox = Outbox()
            val files = listOf(queued("x1", 10))
            Thread {
                while (outbox.list(pc).isEmpty()) { outbox.touch(pc); Thread.sleep(10) }
                val id = outbox.list(pc).single().id
                outbox.decide(pc, id, true)
                outbox.done(pc, id, "x1", false, "CHECKSUM_MISMATCH")
            }.start()
            OutboxSender(outbox, sleep = { Thread.sleep(10) }).send(pc, OutboxSender.Self("G", "1"), files, CallHandle(), object : SendListener {})
            assertEquals(ErrorCode.CHECKSUM_MISMATCH, files[0].status.errorCode)
        }
        // 한 번도 확인해 가지 않음 → DEVICE_OFFLINE(가짜 시계)
        run {
            val outbox = Outbox()
            var now = 0L
            val files = listOf(queued("n1", 10))
            OutboxSender(outbox, clock = { now }, sleep = { now += 1_000 }).send(pc, OutboxSender.Self("G", "1"), files, CallHandle(), object : SendListener {}, firstPollTimeoutMs = 5_000)
            assertEquals(ErrorCode.DEVICE_OFFLINE, files[0].status.errorCode)
            assertTrue(outbox.isEmpty)
        }
    }
}
