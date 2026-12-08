package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.server.ApprovalDecision
import com.nixuslab.notchbridge.core.server.CancelResult
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.PendingApproval
import com.nixuslab.notchbridge.core.server.ReceiveSessionManager
import com.nixuslab.notchbridge.core.server.SenderKey
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.server.UploadAuth
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.HistoryStore
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.store.TrustStore
import com.nixuslab.notchbridge.core.store.TrustedDevice
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferState.CANCELLED
import com.nixuslab.notchbridge.core.transfer.TransferState.COMPLETED
import com.nixuslab.notchbridge.core.transfer.TransferState.FAILED
import com.nixuslab.notchbridge.core.transfer.TransferState.QUEUED
import com.nixuslab.notchbridge.core.transfer.TransferState.READY
import com.nixuslab.notchbridge.core.transfer.TransferState.TRANSFERRING
import com.nixuslab.notchbridge.core.transfer.TransferState.VERIFYING
import com.nixuslab.notchbridge.core.transfer.TransferState.WAITING_FOR_APPROVAL
import com.nixuslab.notchbridge.core.transfer.TransferState.WAITING_FOR_DEVICE
import com.nixuslab.notchbridge.core.transfer.TransferStateMachine
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.core.transfer.Transition
import java.net.InetAddress
import java.nio.file.Files
import java.util.concurrent.CompletableFuture
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TransferStateMachineTest {
    private fun go(s: TransferStatus, t: TransferState, e: ErrorCode? = null) = TransferStateMachine.transition(s, t, e)

    @Test
    fun happyPathReachesCompleted() {
        var s = TransferStatus()
        for (t in listOf(QUEUED, WAITING_FOR_DEVICE, WAITING_FOR_APPROVAL, TRANSFERRING, VERIFYING, COMPLETED)) {
            val r = go(s, t)
            assertTrue("$t should apply", r is Transition.Applied)
            s = r.result
        }
        assertEquals(COMPLETED, s.state)
    }

    @Test
    fun noCompletedBeforeVerify() {
        for (from in listOf(READY, QUEUED, WAITING_FOR_DEVICE, WAITING_FOR_APPROVAL, TRANSFERRING)) {
            val r = go(TransferStatus(from), COMPLETED)
            assertTrue("COMPLETED from $from must be ignored", r is Transition.Ignored)
            assertEquals(from, r.result.state)
        }
        assertTrue(go(TransferStatus(FAILED, ErrorCode.CHECKSUM_MISMATCH), COMPLETED) is Transition.Ignored)
    }

    @Test
    fun duplicateCompletionIgnored() {
        val done = go(TransferStatus(VERIFYING), COMPLETED).result
        val again = go(done, COMPLETED)
        assertTrue(again is Transition.Ignored)
        assertEquals(done, again.result)
        // 완료 뒤 늦게 온 실패도 무시
        assertTrue(go(done, FAILED, ErrorCode.TRANSFER_INTERRUPTED) is Transition.Ignored)
    }

    @Test
    fun cancelledIsNotResumable() {
        val c = go(TransferStatus(TRANSFERRING), CANCELLED).result
        assertEquals(CANCELLED, c.state)
        for (t in TransferState.entries) assertTrue("$t from CANCELLED", go(c, t) is Transition.Ignored)
    }

    @Test
    fun failedRetriesToQueuedWithSameItemAndIncrementedCount() {
        val failed = go(TransferStatus(TRANSFERRING), FAILED, ErrorCode.TRANSFER_INTERRUPTED).result
        assertEquals(ErrorCode.TRANSFER_INTERRUPTED, failed.errorCode)
        val retried = go(failed, QUEUED)
        assertTrue(retried is Transition.Applied)
        assertEquals(QUEUED, retried.result.state)
        assertEquals(1, retried.result.retryCount)
        assertNull(retried.result.errorCode)
        // FAILED에서는 QUEUED(또는 CANCELLED) 외로 가지 않는다
        assertTrue(go(failed, TRANSFERRING) is Transition.Ignored)
        assertTrue(go(failed, CANCELLED) is Transition.Applied)
        // 두 번째 재시도
        val f2 = go(go(retried.result, WAITING_FOR_DEVICE).result, FAILED, ErrorCode.DEVICE_OFFLINE).result
        assertEquals(2, go(f2, QUEUED).result.retryCount)
    }

    @Test
    fun backwardMovesIgnoredAndAnyStageCanFail() {
        assertTrue(go(TransferStatus(TRANSFERRING), WAITING_FOR_DEVICE) is Transition.Ignored)
        for (from in listOf(READY, QUEUED, WAITING_FOR_DEVICE, WAITING_FOR_APPROVAL, TRANSFERRING, VERIFYING)) {
            assertEquals(FAILED, go(TransferStatus(from), FAILED, ErrorCode.DEVICE_OFFLINE).result.state)
            assertEquals(CANCELLED, go(TransferStatus(from), CANCELLED).result.state)
        }
    }
}

class ReceiveSessionManagerTest {
    private val ipA: InetAddress = InetAddress.getByAddress(byteArrayOf(192.toByte(), 168.toByte(), 0, 10))
    private val ipB: InetAddress = InetAddress.getByAddress(byteArrayOf(192.toByte(), 168.toByte(), 0, 11))
    private val fpA = "AA".repeat(32)
    private val fpB = "BB".repeat(32)

    private fun pending(sender: SenderKey, vararg files: Pair<String, Long>): PendingApproval {
        val dtos = files.map { (id, size) -> FileDto(id = id, fileName = "$id.bin", size = size) to "$id.bin" }
        val req = IncomingRequest("r", "Mac", null, "desktop", sender.fingerprint, sender.fingerprint, sender.address.hostAddress!!, 53317, TrustLevel.UNKNOWN, emptyList())
        return PendingApproval(req, sender, dtos, CompletableFuture<ApprovalDecision>())
    }

    private fun session(m: ReceiveSessionManager, sender: SenderKey) =
        pending(sender, "f1" to 10L, "f2" to 20L).also { assertTrue(m.reservePending(it)) }.let { m.activate(it, 0) }

    @Test
    fun tokenIpAndCertificateBinding() {
        val m = ReceiveSessionManager()
        val owner = SenderKey(ipA, fpA)
        val s = session(m, owner)
        val token = m.tokens(s)["f1"]!!

        // 다른 세션 ID → 409
        assertEquals(409, (m.authorizeUpload("nope", "f1", token, owner, 10, false, 1) as UploadAuth.Rejected).status)
        // 같은 인증서, 다른 IP → 403
        assertEquals(403, (m.authorizeUpload(s.id, "f1", token, SenderKey(ipB, fpA), 10, false, 1) as UploadAuth.Rejected).status)
        // 같은 IP, 다른 클라이언트 인증서 → 403
        assertEquals(403, (m.authorizeUpload(s.id, "f1", token, SenderKey(ipA, fpB), 10, false, 1) as UploadAuth.Rejected).status)
        // 틀린 토큰 → 403, 다른 파일의 토큰 → 403
        assertEquals(403, (m.authorizeUpload(s.id, "f1", "0".repeat(32), owner, 10, false, 1) as UploadAuth.Rejected).status)
        assertEquals(403, (m.authorizeUpload(s.id, "f1", m.tokens(s)["f2"]!!, owner, 10, false, 1) as UploadAuth.Rejected).status)
        // 모르는 파일 → 403
        assertEquals(403, (m.authorizeUpload(s.id, "zz", token, owner, 10, false, 1) as UploadAuth.Rejected).status)
        // Content-Length가 size와 다름 → 400
        assertEquals(400, (m.authorizeUpload(s.id, "f1", token, owner, 11, false, 1) as UploadAuth.Rejected).status)
        // 지문 대소문자는 무시
        val ok = m.authorizeUpload(s.id, "f1", token, SenderKey(ipA, fpA.lowercase()), 10, false, 1)
        assertTrue(ok is UploadAuth.Ok)
        assertEquals(TRANSFERRING, (ok as UploadAuth.Ok).file.status.state)
        // 같은 파일을 다시 올리면 409
        assertEquals(409, (m.authorizeUpload(s.id, "f1", token, owner, 10, false, 1) as UploadAuth.Rejected).status)
    }

    @Test
    fun onlyOneSessionAtATime() {
        val m = ReceiveSessionManager()
        val p1 = pending(SenderKey(ipA, fpA), "f1" to 1L)
        assertTrue(m.reservePending(p1))
        assertFalse(m.reservePending(pending(SenderKey(ipB, fpB), "x" to 1L))) // 승인 대기 중에도 409
        m.activate(p1, 0)
        assertFalse(m.reservePending(pending(SenderKey(ipB, fpB), "x" to 1L))) // 세션 중 409
    }

    @Test
    fun sessionClosesWhenAllFilesSettled() {
        val m = ReceiveSessionManager()
        val owner = SenderKey(ipA, fpA)
        val s = session(m, owner)
        val tokens = m.tokens(s)
        val a = (m.authorizeUpload(s.id, "f1", tokens["f1"]!!, owner, 10, false, 1) as UploadAuth.Ok).file
        m.update(a, VERIFYING); m.update(a, COMPLETED)
        assertFalse(m.uploadFinished(s, 2))
        val b = (m.authorizeUpload(s.id, "f2", tokens["f2"]!!, owner, 20, false, 3) as UploadAuth.Ok).file
        m.update(b, FAILED, ErrorCode.CHECKSUM_MISMATCH)
        assertTrue(m.uploadFinished(s, 4))
        assertNull(m.activeSession())
        assertTrue(m.reservePending(pending(owner, "n" to 1L))) // 새 세션 가능(재시도는 새 세션)
    }

    @Test
    fun rateLimitFiveIn10Seconds() {
        val m = ReceiveSessionManager()
        repeat(5) { assertTrue(m.allowPrepare(ipA, 1_000L + it)) }
        assertFalse(m.allowPrepare(ipA, 1_010))
        assertTrue(m.allowPrepare(ipB, 1_010)) // IP별
        assertTrue(m.allowPrepare(ipA, 12_000)) // 창이 지나면 다시 허용
    }

    @Test
    fun cancelRequiresOwnerAndIdleExpiryFreesSlot() {
        val m = ReceiveSessionManager()
        val owner = SenderKey(ipA, fpA)
        val s = session(m, owner)
        assertEquals(CancelResult.Forbidden, m.cancel(s.id, SenderKey(ipB, fpB)))
        assertNotNull(m.activeSession())
        assertTrue(m.cancel(s.id, owner) is CancelResult.Session)
        assertTrue(s.files.values.all { it.status.state == CANCELLED })
        assertNull(m.activeSession())

        val s2 = session(m, owner)
        assertNull(m.expireIdle(30_000, 60_000))
        assertNotNull(m.expireIdle(60_000, 60_000))
        assertTrue(s2.files.values.all { it.status.state == FAILED && it.status.errorCode == ErrorCode.TRANSFER_INTERRUPTED })
        assertNull(m.activeSession())
    }
}

class StoresTest {
    @Test
    fun trustRevokeAndRetrust() {
        val dir = Files.createTempDirectory("nbtrust").toFile()
        val fp = "ab".repeat(32)
        val store = TrustStore(java.io.File(dir, "trust.json"))
        store.trust(TrustedDevice(fp, "Mac"))
        assertTrue(store.isTrusted(fp.uppercase()))
        store.revoke(fp)
        assertFalse(store.isTrusted(fp))
        assertTrue(store.isRevoked(fp))
        val reloaded = TrustStore(java.io.File(dir, "trust.json"))
        assertTrue(reloaded.isRevoked(fp))
        reloaded.trust(TrustedDevice(fp, "Mac"))
        assertTrue(reloaded.isTrusted(fp))
    }

    @Test
    fun historyRecoversInterruptedItemsOnRestart() {
        val dir = Files.createTempDirectory("nbhist").toFile()
        val f = java.io.File(dir, "history.json")
        val h = HistoryStore(f)
        fun rec(id: String, st: TransferState) = TransferRecord(id, Direction.RECEIVE, "Mac", "FP", "$id.jpg", 1, st, createdAt = 1, updatedAt = 1)
        h.upsertAll(listOf(rec("a", TRANSFERRING), rec("b", COMPLETED), rec("c", WAITING_FOR_APPROVAL), rec("d", FAILED)))
        val again = HistoryStore(f)
        assertEquals(2, again.recoverInterrupted(5))
        assertEquals(FAILED, again.get("a")!!.state)
        assertEquals(ErrorCode.TRANSFER_INTERRUPTED, again.get("a")!!.errorCode)
        assertEquals(COMPLETED, again.get("b")!!.state)
        assertEquals(FAILED, again.get("c")!!.state)
    }
}
