package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.server.FileSnapshot
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.store.TrustedDevice
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.core.transfer.TransferStatus
import com.nixuslab.notchbridge.send.FileView
import com.nixuslab.notchbridge.send.FolderJobResult
import com.nixuslab.notchbridge.send.FolderPreview
import com.nixuslab.notchbridge.send.FolderSendFlow
import com.nixuslab.notchbridge.send.JobView
import com.nixuslab.notchbridge.send.PeerRef
import com.nixuslab.notchbridge.send.SharedInput
import com.nixuslab.notchbridge.send.SharedInputs
import com.nixuslab.notchbridge.send.UriProbe
import com.nixuslab.notchbridge.ui.device.ConnectionState
import com.nixuslab.notchbridge.ui.device.DevicePresenter
import com.nixuslab.notchbridge.ui.device.NbLayout
import com.nixuslab.notchbridge.ui.device.TrustState
import com.nixuslab.notchbridge.ui.transfers.DisplayState
import com.nixuslab.notchbridge.ui.transfers.DisplayStates
import com.nixuslab.notchbridge.ui.transfers.TransferAction
import com.nixuslab.notchbridge.ui.transfers.TransferCenter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** v0.1.3 B8: 공유 입력 분류, 화면 전송 상태 계약, 전송 센터 구역, 기기 카드 표시 규칙, 배치 결정. */
class B8ShareAndDisplayTest {
    private val dir = "vnd.android.document/directory"

    private fun file(n: Int, mime: String? = "image/jpeg", name: String? = "f$n.jpg", scheme: String = "content") =
        UriProbe("$scheme://media/external/file/$n", scheme, "media", mime, isTree = false, isDocument = false, name = name, openable = true)

    private fun folder(tree: Boolean, readable: Boolean, name: String? = "Project_A") = UriProbe(
        if (tree) "content://com.android.externalstorage.documents/tree/primary%3AProject_A" else "content://myfiles/document/42",
        "content", "com.android.externalstorage.documents", dir, isTree = tree, isDocument = !tree, name = name, openable = readable,
    )

    // ---- 공유 입력 분류(표) ----

    @Test
    fun classifyTable() {
        data class Case(val label: String, val probes: List<UriProbe>, val kind: String)
        val cases = listOf(
            Case("nothing", emptyList(), "EMPTY"),
            Case("one file", listOf(file(1)), "SINGLE_FILE"),
            Case("one file without mime", listOf(file(1, mime = null, name = "note")), "SINGLE_FILE"),
            Case("many files", listOf(file(1), file(2), file(3)), "MULTIPLE_FILES"),
            Case("zip by mime", listOf(file(1, "application/zip", "a.bin")), "ARCHIVE_FILE"),
            Case("zip by extension", listOf(file(1, "application/octet-stream", "Project_A.ZIP")), "ARCHIVE_FILE"),
            Case("7z by extension, unknown mime", listOf(file(1, null, "a.7z")), "ARCHIVE_FILE"),
            Case("several archives stay plain files", listOf(file(1, "application/zip", "a.zip"), file(2, "application/zip", "b.zip")), "MULTIPLE_FILES"),
            Case("tree with readable children", listOf(folder(tree = true, readable = true)), "DIRECTORY_TREE"),
            Case("tree uri without a real grant", listOf(folder(tree = true, readable = false)), "UNRESOLVED_FOLDER"),
            Case("bare directory document", listOf(folder(tree = false, readable = false)), "UNRESOLVED_FOLDER"),
            Case("bare directory document even if metadata readable", listOf(folder(tree = false, readable = true)), "UNRESOLVED_FOLDER"),
            Case("samsung-style folder mime", listOf(folder(tree = false, readable = false).copy(mime = "resource/folder")), "UNRESOLVED_FOLDER"),
            Case("two folders", listOf(folder(true, true), folder(true, true).copy(uri = "content://x/tree/b")), "MIXED"),
            Case("folder and files", listOf(folder(true, true), file(1)), "MIXED"),
            Case("file scheme only", listOf(file(1, scheme = "file")), "UNSUPPORTED"),
            Case("http link", listOf(file(1, scheme = "https")), "UNSUPPORTED"),
            Case("content file plus file-scheme item", listOf(file(1), file(2, scheme = "file")), "MIXED"),
        )
        for (c in cases) assertEquals(c.label, c.kind, SharedInputs.classify(c.probes).kind)
    }

    @Test
    fun classifyCarriesOnlyWhatCanBeSent() {
        val tree = SharedInputs.classify(listOf(folder(tree = true, readable = true))) as SharedInput.DirectoryTree
        assertEquals("Project_A", tree.name)
        assertTrue(tree.fileUris.isEmpty())

        // 폴더와 파일이 섞이면 파일만 낱개로 보낼 수 있다 — 폴더는 묶음에 들어가지 않는다.
        val mixed = SharedInputs.classify(listOf(folder(true, true), file(1), file(2))) as SharedInput.Mixed
        assertEquals(listOf(file(1).uri, file(2).uri), mixed.fileUris)
        assertEquals(1, mixed.folders)

        // 파일 여러 개는 원래 한 폴더였는지 알 수 없다 — 폴더로 묶지 않고 순서 그대로 파일로 둔다.
        val many = SharedInputs.classify(listOf(file(3), file(1), file(2))) as SharedInput.MultipleFiles
        assertEquals(listOf(file(3).uri, file(1).uri, file(2).uri), many.uris)

        val partial = SharedInputs.classify(listOf(file(1), file(2, scheme = "file"))) as SharedInput.Mixed
        assertEquals(listOf(file(1).uri), partial.files)
        assertEquals(1, partial.unsupported)
        assertTrue(SharedInputs.classify(listOf(folder(false, false))).fileUris.isEmpty())
    }

    @Test
    fun intentTypeHintOnlyMarksUnknownItemsAsFolders() {
        // 권한이 없어 종류를 읽지 못한 문서 URI: Intent가 폴더라고 밝히면 읽을 수 없는 폴더, 아니면 (읽기 오류가 보일) 파일.
        val unknown = UriProbe("content://myfiles/document/42", "content", "myfiles", null, isTree = false, isDocument = true, name = null, openable = false)
        assertEquals("SINGLE_FILE", SharedInputs.classify(SharedInputs.withIntentHint(listOf(unknown), "*/*")).kind)
        assertEquals("SINGLE_FILE", SharedInputs.classify(SharedInputs.withIntentHint(listOf(unknown), null)).kind)
        assertEquals("UNRESOLVED_FOLDER", SharedInputs.classify(SharedInputs.withIntentHint(listOf(unknown), "resource/folder")).kind)
        assertEquals("UNRESOLVED_FOLDER", SharedInputs.classify(SharedInputs.withIntentHint(listOf(unknown), "vnd.android.document/directory")).kind)
        // 종류를 아는 항목은 바꾸지 않는다.
        assertEquals("SINGLE_FILE", SharedInputs.classify(SharedInputs.withIntentHint(listOf(file(1)), "resource/folder")).kind)
    }

    @Test
    fun diagnosticLineHasNoNamesOrPaths() {
        val probes = listOf(
            UriProbe("content://com.sec.android.app.myfiles.FileProvider/device_storage/0/DCIM/Secret Trip/IMG_0001.jpg", "content",
                "com.sec.android.app.myfiles.FileProvider", "image/jpeg", false, false, "IMG_0001.jpg", true),
            folder(tree = false, readable = false, name = "Secret Trip"),
        )
        val line = SharedInputs.diagnostic("android.intent.action.SEND_MULTIPLE", "*/*", probes, SharedInputs.classify(probes))
        assertTrue(line, line.startsWith("share action=SEND_MULTIPLE type=*/* uris=2 kind=MIXED "))
        assertTrue(line, "auth=com.sec.android.app.myfiles.FileProvider" in line)
        assertTrue(line, "mime=image/jpeg tree=false doc=false" in line)
        for (secret in listOf("IMG_0001", "Secret", "DCIM", "device_storage", "document/42")) assertFalse("$secret leaked: $line", secret in line)
        assertFalse(line.contains('\n'))
        val many = (1..20).map { file(it) }
        assertTrue(SharedInputs.diagnostic("android.intent.action.SEND_MULTIPLE", "image/*", many, SharedInputs.classify(many)).endsWith("…+12"))
    }

    @Test
    fun folderFlowMessages() {
        assertEquals(
            "폴더 Project_A · 파일 3개 · 2.0 KB → Mac(으)로 보내기 시작 · 건너뜀 1개(링크·이름 규칙) · 읽을 수 없음 2개",
            FolderSendFlow.startedMessage(FolderJobResult.Created("j", "Project_A", 3, 2048, 1, 2), "Mac"),
        )
        assertEquals("폴더 A · 파일 1개 · 10 B → PC(으)로 보내기 시작", FolderSendFlow.startedMessage(FolderJobResult.Created("j", "A", 1, 10, 0, 0), "PC"))
        assertEquals("폴더를 열 수 없습니다", FolderSendFlow.startedMessage(FolderJobResult.Refused("폴더를 열 수 없습니다"), "PC"))
        val ok = FolderPreview("A", 2, 100, 1, 0, 0, tooMany = false)
        assertTrue(FolderSendFlow.canSend(ok))
        assertEquals("폴더 A · 파일 2개 · 100 B", FolderSendFlow.previewLine(ok))
        assertFalse(FolderSendFlow.canSend(ok.copy(fileCount = 0)))
        assertFalse(FolderSendFlow.canSend(ok.copy(tooMany = true)))
        assertTrue("10000" in FolderSendFlow.previewLine(ok.copy(tooMany = true)))
    }

    // ---- 화면 전송 상태 계약(§8) ----

    @Test
    fun displayStateMapsEveryEngineState() {
        val expected = mapOf(
            TransferState.READY to DisplayState.CREATED,
            TransferState.QUEUED to DisplayState.QUEUED,
            TransferState.WAITING_FOR_DEVICE to DisplayState.CONNECTING,
            TransferState.WAITING_FOR_APPROVAL to DisplayState.WAITING_FOR_APPROVAL,
            TransferState.TRANSFERRING to DisplayState.TRANSFERRING,
            TransferState.VERIFYING to DisplayState.VERIFYING,
            TransferState.COMPLETED to DisplayState.COMPLETED,
            TransferState.FAILED to DisplayState.FAILED,
            TransferState.CANCELLED to DisplayState.CANCELLED,
        )
        assertEquals(TransferState.entries.toSet(), expected.keys)
        for ((engine, shown) in expected) {
            assertEquals(shown, DisplayStates.of(engine))
            // 진행 중 여부는 엔진과 같아야 한다(검증 중을 완료로 보이지 않는다).
            assertEquals(engine.name, engine.isInProgress, DisplayStates.of(engine).isInProgress)
        }
        assertEquals(DisplayState.INTERRUPTED, DisplayStates.of(TransferState.FAILED, ErrorCode.TRANSFER_INTERRUPTED))
        assertEquals(DisplayState.FAILED, DisplayStates.of(TransferState.FAILED, ErrorCode.CHECKSUM_MISMATCH))
        // 이 엔진에는 저장만 하는 단계가 따로 없다 — 어떤 상태·오류 조합도 COMMITTING을 만들지 않는다.
        val reachable = TransferState.entries.flatMap { s -> (ErrorCode.entries + null).map { DisplayStates.of(s, it) } }.toSet()
        assertEquals(DisplayState.entries.toSet() - DisplayState.COMMITTING, reachable)
    }

    @Test
    fun aggregateNeverCompletesEarly() {
        fun agg(vararg s: TransferState) = DisplayStates.aggregate(s.map { it to null })
        assertEquals(DisplayState.VERIFYING, agg(TransferState.COMPLETED, TransferState.COMPLETED, TransferState.VERIFYING))
        assertEquals(DisplayState.TRANSFERRING, agg(TransferState.COMPLETED, TransferState.TRANSFERRING, TransferState.QUEUED, TransferState.FAILED))
        assertEquals(DisplayState.WAITING_FOR_APPROVAL, agg(TransferState.WAITING_FOR_APPROVAL, TransferState.WAITING_FOR_APPROVAL))
        assertEquals(DisplayState.QUEUED, agg(TransferState.QUEUED, TransferState.READY))
        assertEquals(DisplayState.COMPLETED, agg(TransferState.COMPLETED, TransferState.COMPLETED))
        assertEquals(DisplayState.FAILED, agg(TransferState.COMPLETED, TransferState.FAILED, TransferState.CANCELLED))
        assertEquals(DisplayState.CANCELLED, agg(TransferState.COMPLETED, TransferState.CANCELLED))
        assertEquals(DisplayState.CREATED, DisplayStates.aggregate(emptyList()))
        assertEquals(
            DisplayState.INTERRUPTED,
            DisplayStates.aggregate(listOf(TransferState.FAILED to ErrorCode.TRANSFER_INTERRUPTED, TransferState.COMPLETED to null)),
        )
        assertEquals(
            DisplayState.FAILED,
            DisplayStates.aggregate(listOf(TransferState.FAILED to ErrorCode.TRANSFER_INTERRUPTED, TransferState.FAILED to ErrorCode.DEVICE_OFFLINE)),
        )
        assertEquals("검증·저장 중", DisplayStates.label(DisplayState.VERIFYING, Direction.RECEIVE))
        assertEquals("상대 수락 대기", DisplayStates.label(DisplayState.WAITING_FOR_APPROVAL, Direction.SEND))
    }

    // ---- 전송 센터 구역 ----

    private fun rec(id: String, dir: Direction, st: TransferState, job: String? = null, size: Long = 10, err: ErrorCode? = null, root: String? = null, at: Long = 1) =
        TransferRecord(id, dir, "Peer", "FP", "$id.bin", size, st, errorCode = err, createdAt = at, updatedAt = at + 5, jobId = job, folderRoot = root)

    private fun fv(id: String, st: TransferState, size: Long = 100, sent: Long = 0, err: ErrorCode? = null) =
        FileView(id, "$id.bin", size, TransferStatus(st, err), sent, 0)

    @Test
    fun transferCenterSections() {
        val jobs = mapOf(
            "run" to JobView("run", PeerRef("FP", "Mac"), listOf(fv("a", TransferState.COMPLETED), fv("b", TransferState.TRANSFERRING, sent = 40)), running = true),
            "wait" to JobView("wait", PeerRef("FP", "PC"), listOf(fv("c", TransferState.WAITING_FOR_APPROVAL)), running = true),
            "dead" to JobView("dead", PeerRef("FP", "PC"), listOf(fv("d", TransferState.FAILED, err = ErrorCode.DEVICE_OFFLINE), fv("e", TransferState.COMPLETED)), running = false),
        )
        val history = listOf(
            rec("s:run-0", Direction.SEND, TransferState.COMPLETED, "run", root = "Album"),
            rec("s:run-1", Direction.SEND, TransferState.TRANSFERRING, "run", root = "Album"),
            rec("s:wait-0", Direction.SEND, TransferState.WAITING_FOR_APPROVAL, "wait"),
            rec("s:dead-0", Direction.SEND, TransferState.FAILED, "dead", err = ErrorCode.DEVICE_OFFLINE),
            rec("s:dead-1", Direction.SEND, TransferState.COMPLETED, "dead"),
            rec("r:req1:f1", Direction.RECEIVE, TransferState.COMPLETED, size = 7),
            rec("r:req1:f2", Direction.RECEIVE, TransferState.COMPLETED, size = 8),
            rec("r:live:f1", Direction.RECEIVE, TransferState.VERIFYING),
            rec("s:old-0", Direction.SEND, TransferState.FAILED, "old", err = ErrorCode.TRANSFER_INTERRUPTED),
            rec("r:req2:f1", Direction.RECEIVE, TransferState.CANCELLED),
        )
        // 받은 바이트는 100%지만 아직 검증·저장 중인 수신 세션.
        val session = ReceiveSnapshot("sid", "live", "Galaxy", "FP", listOf(FileSnapshot("f1", "big.mov", 500, TransferStatus(TransferState.VERIFYING), 500, null)))
        val m = TransferCenter.build(session, null, jobs, history)

        assertEquals(listOf("r:live", "s:run"), m.active.map { it.id })
        val receiving = m.active[0]
        assertEquals(1f, receiving.progress, 0f)
        assertEquals(DisplayState.VERIFYING, receiving.state)
        assertEquals(setOf(TransferAction.CANCEL), receiving.actions)
        val sending = m.active[1]
        assertEquals("폴더 Album", sending.title)
        assertEquals(DisplayState.TRANSFERRING, sending.state)
        assertEquals(2, sending.fileCount)
        assertEquals(200L, sending.totalBytes)
        assertEquals(140L, sending.transferredBytes)
        assertEquals("완료 1/2", sending.note)

        assertEquals(listOf("s:wait"), m.pending.map { it.id })
        assertEquals(DisplayState.WAITING_FOR_APPROVAL, m.pending[0].state)

        // 진행 중인 전송은 완료·실패 구역에 다시 나오지 않는다.
        assertEquals(listOf("r|req1"), m.completed.map { it.id })
        assertEquals(2, m.completed[0].fileCount)
        assertEquals(15L, m.completed[0].totalBytes)
        assertEquals("r:req1:f1.bin 외 1개", m.completed[0].title)

        assertEquals(listOf("s|dead", "s|old", "r|req2"), m.failed.map { it.id })
        val dead = m.failed[0]
        assertEquals(DisplayState.FAILED, dead.state)
        assertEquals(ErrorCode.DEVICE_OFFLINE, dead.errorCode)
        assertEquals(setOf(TransferAction.RETRY, TransferAction.VIEW_HISTORY), dead.actions)
        assertEquals("dead", dead.jobId)
        // 앱을 다시 켠 뒤의 기록: 묶음이 메모리에 없으면 재시도를 내놓지 않는다.
        assertEquals(DisplayState.INTERRUPTED, m.failed[1].state)
        assertEquals(setOf(TransferAction.VIEW_HISTORY), m.failed[1].actions)
        assertEquals(DisplayState.CANCELLED, m.failed[2].state)
    }

    @Test
    fun transferCenterEmptyAndLimit() {
        val empty = TransferCenter.build(null, null, emptyMap(), emptyList())
        assertTrue(empty.active.isEmpty() && empty.pending.isEmpty() && empty.completed.isEmpty() && empty.failed.isEmpty())
        val many = (1..30).map { rec("s:j$it-0", Direction.SEND, TransferState.COMPLETED, "j$it") }
        assertEquals(20, TransferCenter.build(null, null, emptyMap(), many).completed.size)
        assertEquals("s|j1", TransferCenter.build(null, null, emptyMap(), many).completed.first().id)
        // 만들어졌지만 아직 서비스가 시작하지 않은 묶음은 대기.
        val created = mapOf("n" to JobView("n", PeerRef("FP", "Mac"), listOf(fv("a", TransferState.READY)), running = false))
        val m = TransferCenter.build(null, null, created, emptyList())
        assertEquals(listOf("s:n"), m.pending.map { it.id })
        assertTrue(m.active.isEmpty())
    }

    // ---- 기기 카드: 신뢰와 연결은 별개 ----

    private fun peer(fp: String, compatible: Boolean = true, model: String? = "NotchBridge for Windows") =
        DiscoveredPeer(fp, "PC", model, "desktop", "192.168.0.9", 53317, if (compatible) "https" else "http", "2.1", 99)

    @Test
    fun trustAndConnectionAreSeparate() {
        val d = TrustedDevice("AA", "회사 PC", "NotchBridge for Windows", "desktop", "10.0.0.2", 53317, lastSeen = 5)
        val offline = DevicePresenter.trusted(d, null)
        assertEquals(TrustState.TRUSTED, offline.trust)
        assertEquals(ConnectionState.OFFLINE, offline.connection)
        assertTrue(offline.canSend)
        assertFalse(offline.addressIsLive)
        assertEquals("10.0.0.2", offline.host)
        assertEquals("Windows PC", offline.platform)

        val online = DevicePresenter.trusted(d, peer("AA"))
        assertEquals(ConnectionState.ONLINE, online.connection)
        assertEquals("192.168.0.9", online.host)
        assertTrue(online.addressIsLive)
        assertEquals(99L, online.lastSeen)

        // 신뢰를 해제한 기기는 주변에 보여도(연결 가능) 보낼 수 없다.
        val revoked = DevicePresenter.trusted(d.copy(revoked = true), peer("AA"))
        assertEquals(TrustState.REVOKED, revoked.trust)
        assertEquals(ConnectionState.ONLINE, revoked.connection)
        assertFalse(revoked.canSend)

        // 주변에 보이는(연결 가능) 기기라도 신뢰 전에는 보낼 수 없다.
        val near = DevicePresenter.nearby(peer("BB"))
        assertEquals(TrustState.UNTRUSTED, near.trust)
        assertEquals(ConnectionState.ONLINE, near.connection)
        assertFalse(near.canSend)
        assertTrue(near.canTrust)
        val old = DevicePresenter.nearby(peer("CC", compatible = false))
        assertEquals(ConnectionState.INCOMPATIBLE, old.connection)
        assertFalse(old.canTrust)
        assertEquals("http, v2.1", old.protocolNote)

        assertEquals("Mac", DevicePresenter.platform("desktop", "MacBook Pro"))
        assertEquals("Android", DevicePresenter.platform("mobile", "SM-S938N"))
        assertEquals("모바일 기기", DevicePresenter.platform("mobile", null))
        assertEquals("기기", DevicePresenter.platform(null, null))
    }

    @Test
    fun selectionNeverGuessesAmongSeveral() {
        val a = DevicePresenter.trusted(TrustedDevice("AA", "Mac"), null)
        val b = DevicePresenter.trusted(TrustedDevice("BB", "PC"), null)
        val revoked = DevicePresenter.trusted(TrustedDevice("CC", "Old", revoked = true), null)
        assertEquals("AA", DevicePresenter.effectiveSelection(null, listOf(a, revoked)))
        assertNull(DevicePresenter.effectiveSelection(null, listOf(a, b)))
        assertEquals("BB", DevicePresenter.effectiveSelection("bb", listOf(a, b)))
        // 고른 기기의 신뢰가 해제되면 선택도 풀린다.
        assertNull(DevicePresenter.effectiveSelection("CC", listOf(a, b, revoked)))
        assertNull(DevicePresenter.effectiveSelection(null, listOf(revoked)))
        assertNull(DevicePresenter.effectiveSelection("AA", emptyList()))
    }

    @Test
    fun actionsStackWhenTextIsLargeOrScreenNarrow() {
        assertFalse(NbLayout.stackActions(maxWidthDp = 328f, fontScale = 1.0f))
        assertFalse(NbLayout.stackActions(maxWidthDp = 328f, fontScale = 1.2f))
        assertTrue(NbLayout.stackActions(maxWidthDp = 328f, fontScale = 1.3f))
        assertTrue(NbLayout.stackActions(maxWidthDp = 328f, fontScale = 2.0f))
        assertFalse(NbLayout.stackActions(maxWidthDp = 760f, fontScale = 2.0f))
        assertTrue(NbLayout.stackActions(maxWidthDp = 240f, fontScale = 1.0f))
    }
}
