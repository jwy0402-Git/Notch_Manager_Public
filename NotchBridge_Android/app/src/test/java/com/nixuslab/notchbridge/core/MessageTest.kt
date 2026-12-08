package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.message.MessageAckDto
import com.nixuslab.notchbridge.core.message.MessageCenter
import com.nixuslab.notchbridge.core.message.MessageDirection
import com.nixuslab.notchbridge.core.message.MessageDto
import com.nixuslab.notchbridge.core.message.MessageOutboxDto
import com.nixuslab.notchbridge.core.message.MessageProtocol
import com.nixuslab.notchbridge.core.message.MessageRecord
import com.nixuslab.notchbridge.core.message.MessageRejection
import com.nixuslab.notchbridge.core.message.MessageRules
import com.nixuslab.notchbridge.core.message.MessageState
import com.nixuslab.notchbridge.core.message.MessageStore
import com.nixuslab.notchbridge.core.protocol.CapabilitiesDto
import com.nixuslab.notchbridge.core.protocol.NbExtensions
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ServerConfig
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.tls.SoftwareIdentity
import java.io.File
import java.net.InetAddress
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test

/**
 * 텍스트 메시지(v0.1.3 B11) — 공통 벡터(Mac·Windows와 같은 파일), 검사 규칙, 기록, 그리고 실제 mTLS 루프백 위의
 * 받기·중복 방지·신뢰 확인·받기 꺼짐·가져가기(대기 목록 → 확인).
 */
class MessageTest {
    companion object {
        lateinit var serverId: SoftwareIdentity
        lateinit var clientId: SoftwareIdentity

        @BeforeClass
        @JvmStatic
        fun identities() {
            serverId = IdentityGenerator.generate("NotchBridge Message Receiver")
            clientId = IdentityGenerator.generate("NotchBridge Message Sender")
        }

        fun vectorsFile(): File {
            var dir: File? = File(System.getProperty("user.dir")).absoluteFile
            repeat(6) {
                val f = File(dir, "NotchBridge_Shared/contracts/message_vectors.json")
                if (f.isFile) return f
                dir = dir?.parentFile
            }
            throw AssertionError("message_vectors.json not found above ${System.getProperty("user.dir")}")
        }

        data class Vector(val name: String, val body: String, val bytes: Long, val sha256: String)

        val vectors: List<Vector> by lazy {
            NbJson.parseToJsonElement(vectorsFile().readText(Charsets.UTF_8)).jsonObject["vectors"]!!.jsonArray.map {
                val o = it.jsonObject
                Vector(o["name"]!!.jsonPrimitive.content, o["body"]!!.jsonPrimitive.content, o["bytes"]!!.jsonPrimitive.long, o["sha256"]!!.jsonPrimitive.content)
            }
        }
    }

    private class Delegate : ReceiveDelegate {
        @Volatile var trust = TrustLevel.TRUSTED
        override fun trustLevel(fingerprint: String) = trust
        override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) { handle.reject() }
        override fun availableBytes(): Long = Long.MAX_VALUE / 4
        override fun commit(request: CommitRequest): String = ""
    }

    private lateinit var tmp: File
    private lateinit var delegate: Delegate
    private lateinit var server: LocalSendServer
    private lateinit var center: MessageCenter
    private lateinit var client: LocalSendClient
    private lateinit var endpoint: Endpoint
    private val received = CopyOnWriteArrayList<MessageRecord>()
    private var now = 1_800_000_000_000L

    private fun startServer(capabilities: CapabilitiesDto? = NbExtensions.ANDROID_CAPABILITIES) {
        server = LocalSendServer(
            identity = serverId,
            selfDevice = { SelfDevice("Galaxy", "SM-S938N", "mobile", serverId.fingerprint) },
            delegate = delegate,
            partialDir = File(tmp, "partial"),
            config = ServerConfig(preferredPort = 0, bindAddress = InetAddress.getLoopbackAddress(), capabilities = capabilities),
        )
        server.messages = center
        endpoint = Endpoint("127.0.0.1", server.start().port)
    }

    @Before
    fun setUp() {
        tmp = Files.createTempDirectory("nb-message").toFile()
        delegate = Delegate()
        center = MessageCenter(MessageStore(File(tmp, "messages.json")), localAlias = { "Galaxy" }, aliasOf = { "보내는 PC" }, clock = { now }, onReceived = { received += it })
        client = LocalSendClient(clientId)
        startServer()
    }

    @After
    fun tearDown() {
        server.stop()
        tmp.deleteRecursively()
    }

    private fun dto(body: String, id: String = MessageProtocol.newId()) =
        MessageDto(id = id, body = body, bytes = MessageProtocol.byteCount(body).toLong(), sha256 = MessageProtocol.sha256(body), createdAt = 1, senderAlias = "PC")

    private fun post(d: MessageDto) = client.extension(endpoint, serverId.fingerprint, "POST", MessageProtocol.PATH, NbJson.encodeToString(MessageDto.serializer(), d))

    @Test
    fun sharedVectorsHaveTheSameBytesAndHashAndSurviveJson() {
        assertTrue(vectors.size >= 12)
        for (v in vectors) {
            assertEquals(v.name, v.bytes, MessageProtocol.byteCount(v.body).toLong())
            assertEquals(v.name, v.sha256, MessageProtocol.sha256(v.body))
            val back = NbJson.decodeFromString(MessageDto.serializer(), NbJson.encodeToString(MessageDto.serializer(), dto(v.body)))
            assertArrayEquals(v.name, v.body.toByteArray(Charsets.UTF_8), back.body.toByteArray(Charsets.UTF_8))
            assertNull(v.name, MessageRules.validate(back))
        }
    }

    @Test
    fun validationRejectsTamperingAndOversizeWithoutTruncating() {
        val ok = dto("hello\n")
        assertNull(MessageRules.validate(ok))
        assertEquals(MessageRejection.SIZE_MISMATCH, MessageRules.validate(ok.copy(body = ok.body + " ")))
        assertEquals(MessageRejection.CHECKSUM_MISMATCH, MessageRules.validate(ok.copy(body = ok.body + " ", bytes = ok.bytes + 1)))
        assertEquals(MessageRejection.TOO_LARGE, MessageRules.validate(dto("가".repeat(MessageProtocol.MAX_TEXT_BYTES / 3 + 1))))
        assertNull(MessageRules.validate(dto("a".repeat(MessageProtocol.MAX_TEXT_BYTES))))
        assertEquals(MessageRejection.EMPTY, MessageRules.validate(dto("")))
        assertEquals(MessageRejection.INVALID_ID, MessageRules.validate(dto("x", id = "../etc")))
        assertNull(MessageRules.sendProblem("  "))   // 공백뿐인 글도 그대로 보낸다
        assertEquals(MessageRejection.EMPTY, MessageRules.sendProblem(""))
        assertEquals(MessageRejection.TOO_LARGE, MessageRules.sendProblem("a".repeat(MessageProtocol.MAX_TEXT_BYTES + 1)))
    }

    @Test
    fun everyVectorIsStoredByteForByteOverMutualTlsAndAcknowledgedAfterStoring() {
        for (v in vectors) {
            val d = dto(v.body)
            val r = post(d)
            assertEquals(v.name, 200, r.status)
            val ack = NbJson.decodeFromString(MessageAckDto.serializer(), r.body)
            assertTrue(v.name, ack.persisted && !ack.duplicate && ack.id == d.id && ack.sha256 == v.sha256)
            val stored = center.store.get(d.id)!!
            assertArrayEquals(v.name, v.body.toByteArray(Charsets.UTF_8), stored.body.toByteArray(Charsets.UTF_8))
            assertEquals(MessageDirection.INCOMING, stored.direction)
            assertEquals(MessageState.RECEIVED, stored.state)
            assertEquals("보내는 PC", stored.peerAlias)
        }
        assertEquals(vectors.size, received.size)
        // 다시 열어도 원문 그대로다.
        val reopened = MessageStore(File(tmp, "messages.json"))
        assertEquals(vectors.size, reopened.all().size)
        assertTrue(reopened.all().all { r -> vectors.any { it.sha256 == r.sha256 && it.body == r.body } })
    }

    @Test
    fun retryDoesNotDuplicateAndADifferentBodyUnderTheSameIdIsRefused() {
        val d = dto("한 번만 저장")
        assertEquals(200, post(d).status)
        val again = post(d)
        assertTrue(again.status == 200 && NbJson.decodeFromString(MessageAckDto.serializer(), again.body).duplicate)
        assertEquals(1, center.store.all().size)
        assertEquals(1, received.size)
        assertEquals(409, post(dto("바뀐 본문", id = d.id)).status)
        assertEquals("한 번만 저장", center.store.get(d.id)!!.body)
        assertEquals(422, post(dto("x").copy(sha256 = "0".repeat(64))).status)
        assertEquals(400, post(dto("x").copy(bytes = 99)).status)
    }

    @Test
    fun untrustedRevokedAndReceivingOffAreRefusedWithoutStoring() {
        delegate.trust = TrustLevel.UNKNOWN
        assertEquals(403, post(dto("신뢰 전")).status)
        delegate.trust = TrustLevel.REVOKED
        assertEquals(403, post(dto("해제됨")).status)
        delegate.trust = TrustLevel.TRUSTED
        server.acceptUploads = false   // 받기를 껐다(서버는 보낼 목록용으로만 켜져 있음)
        assertEquals(403, post(dto("받기 꺼짐")).status)
        assertEquals(200, client.extension(endpoint, serverId.fingerprint, "GET", MessageProtocol.PATH_OUTBOX, null).status)
        server.acceptUploads = true
        assertEquals(200, post(dto("받기 켜짐")).status)
        assertEquals(1, center.store.all().size)
    }

    @Test
    fun queuedMessagesArePulledOnlyByTheirTargetAndAcknowledgedOnce() {
        val body = "PC가 가져가는 글\r\n\t탭 "
        val queued = MessageRecord(
            id = MessageProtocol.newId(), direction = MessageDirection.OUTGOING, peerFingerprint = clientId.fingerprint, peerAlias = "PC", body = body,
            bytes = MessageProtocol.byteCount(body).toLong(), sha256 = MessageProtocol.sha256(body), createdAt = now, state = MessageState.QUEUED,
        )
        center.store.upsert(queued)
        center.store.upsert(queued.copy(id = MessageProtocol.newId(), peerFingerprint = "AB".repeat(32)))   // 다른 기기 앞
        center.store.upsert(queued.copy(id = MessageProtocol.newId(), createdAt = now - 25L * 60 * 60 * 1000))   // 하루 넘게 기다림
        assertTrue(center.hasQueued(clientId.fingerprint))

        val list = client.extension(endpoint, serverId.fingerprint, "GET", MessageProtocol.PATH_OUTBOX, null)
        val offered = NbJson.decodeFromString(MessageOutboxDto.serializer(), list.body).messages
        assertEquals(listOf(queued.id), offered.map { it.id })
        assertArrayEquals(body.toByteArray(Charsets.UTF_8), offered[0].body.toByteArray(Charsets.UTF_8))
        assertEquals("Galaxy", offered[0].senderAlias)
        assertEquals(1, center.store.all().count { it.state == MessageState.FAILED && it.error == "DEVICE_OFFLINE" })

        val wrong = client.extension(endpoint, serverId.fingerprint, "POST", MessageProtocol.PATH_ACK, NbJson.encodeToString(MessageAckDto.serializer(), MessageAckDto(queued.id, "0".repeat(64), persisted = true)))
        assertEquals(404, wrong.status)
        val ack = client.extension(endpoint, serverId.fingerprint, "POST", MessageProtocol.PATH_ACK, NbJson.encodeToString(MessageAckDto.serializer(), MessageAckDto(queued.id, queued.sha256, persisted = true)))
        assertEquals(200, ack.status)
        val done = center.store.get(queued.id)!!
        assertEquals(MessageState.RECEIVED_AND_PERSISTED, done.state)
        assertEquals("local-pull", done.route)
        assertTrue(NbJson.decodeFromString(MessageOutboxDto.serializer(), client.extension(endpoint, serverId.fingerprint, "GET", MessageProtocol.PATH_OUTBOX, null).body).messages.isEmpty())
        assertEquals(listOf(done.id), center.store.remove(setOf(done.id, "없는 id")))
    }

    @Test
    fun olderPeersAnswer404AndUnreachablePeersAreReportedAsNotSent() {
        server.stop()
        startServer(capabilities = null)   // 이전 버전처럼 보이게
        assertEquals(404, post(dto("x")).status)
        val closed = client.extension(Endpoint("127.0.0.1", 1), serverId.fingerprint, "POST", MessageProtocol.PATH, "{}", timeoutMs = 2_000)
        assertFalse(closed.sent)
        assertEquals(0, closed.status)
        assertTrue(NbExtensions.ANDROID_CAPABILITIES.supportsMessages && NbExtensions.ANDROID_CAPABILITIES.maxTextBytes == 1L shl 20)
        assertFalse(NbJson.decodeFromString(CapabilitiesDto.serializer(), """{"protocol":"notchbridge","version":1,"folderManifest":1}""").supportsMessages)
    }

    @Test
    fun interruptedSendsBecomeUnknownDeliveryOnReopen() {
        val file = File(tmp, "reopen.json")
        val store = MessageStore(file)
        store.upsert(MessageRecord(id = "m1", direction = MessageDirection.OUTGOING, peerFingerprint = "AA", peerAlias = "Mac", body = "x", bytes = 1, sha256 = MessageProtocol.sha256("x"), createdAt = 1, state = MessageState.SENDING))
        assertEquals(MessageState.UNKNOWN_DELIVERY, MessageStore(file).get("m1")!!.state)
        assertEquals("첫 줄", MessageRecord(id = "p", direction = MessageDirection.INCOMING, peerFingerprint = "AA", peerAlias = "Mac", body = "\n  \n  첫 줄  \n둘째", bytes = 1, sha256 = "", createdAt = 1, state = MessageState.RECEIVED).preview)
    }
}

/** 앱 쪽 순수 규칙(v0.1.3 B11): 공유받은 글 고르기, 경로 이름, 목록 검색·상태 문구. */
class MessageAppRulesTest {
    private fun record(direction: MessageDirection, state: MessageState, body: String = "첫 줄\n둘째", error: String? = null, peer: String = "Windows PC") =
        MessageRecord(id = MessageProtocol.newId(), direction = direction, peerFingerprint = "AA", peerAlias = peer, body = body, bytes = MessageProtocol.byteCount(body).toLong(),
            sha256 = MessageProtocol.sha256(body), createdAt = 1_700_000_000_000, ackedAt = 1_700_000_005_000, state = state, error = error)

    @Test
    fun sharedTextIsTakenAsIsOnlyForTextShares() {
        val pick = com.nixuslab.notchbridge.ShareActivity.Companion::pickSharedText
        assertEquals("  앞뒤 공백 그대로\n\n", pick("text/plain", "  앞뒤 공백 그대로\n\n"))
        assertEquals("링크 https://example.invalid", pick(null, "링크 https://example.invalid"))
        assertNull(pick("text/plain", ""))
        assertNull(pick("text/plain", null))
        assertNull("an image share with a caption is a file share", pick("image/jpeg", "사진 설명"))
    }

    @Test
    fun routesAreNamedByTheInterfaceTheyLeaveThrough() {
        val r = com.nixuslab.notchbridge.core.util.Routes
        assertEquals("usb", r.transport("rndis0"))
        assertEquals("usb", r.transport("usb0"))
        assertEquals("usb", r.transport("ncm0"))
        assertEquals("local", r.transport("wlan0"))
        assertEquals("local", r.transport("swlan0"))
        assertEquals("vpn", r.transport("tun0"))
        assertEquals("local", r.transport(null))
        val ip = { s: String -> java.net.InetAddress.getByName(s).address }
        assertTrue(r.sameSubnet(ip("192.168.42.129"), ip("192.168.42.5"), 24))
        assertFalse(r.sameSubnet(ip("192.168.42.129"), ip("192.168.43.5"), 24))
        assertTrue(r.sameSubnet(ip("10.1.2.3"), ip("10.200.0.1"), 8))
        assertFalse(r.sameSubnet(ip("10.1.2.3"), ip("10.1.2.130"), 25))
        assertTrue(r.sameSubnet(ip("1.2.3.4"), ip("9.9.9.9"), 0))
        assertFalse(r.sameSubnet(ByteArray(16), ip("1.2.3.4"), 24))
        assertEquals("USB", r.label("usb"))
        assertEquals("같은 네트워크", r.label("local-pull"))
        assertEquals("", r.label(null))
    }

    /** v0.1.3 B13 수리: PC가 가져갈 텍스트는 계약과 같은 24시간 기다리고(이전 10분), 그동안·보내는 동안만 앱을 살려 둔다. */
    @Test
    fun queuedTextsWaitTwentyFourHoursAndKeepTheAppAliveOnlyWhileActive() {
        val c = com.nixuslab.notchbridge.message.MessageController
        assertEquals(24L * 60 * 60 * 1000, c.OUTBOX_HOLD_MS)
        val sentAt = 1_000_000L
        val queued = record(MessageDirection.OUTGOING, MessageState.QUEUED).copy(sentAt = sentAt)
        val incomingQueued = record(MessageDirection.INCOMING, MessageState.QUEUED).copy(sentAt = sentAt)
        assertTrue(c.expiredQueued(listOf(queued), sentAt + 10L * 60 * 1000 + 1).isEmpty())
        assertTrue(c.expiredQueued(listOf(queued), sentAt + c.OUTBOX_HOLD_MS).isEmpty())
        assertEquals(listOf(queued.id), c.expiredQueued(listOf(queued, incomingQueued), sentAt + c.OUTBOX_HOLD_MS + 1))

        assertTrue(c.keepsOutboxService(listOf(queued)))
        assertTrue(c.keepsOutboxService(listOf(record(MessageDirection.OUTGOING, MessageState.SENDING))))
        assertTrue(c.keepsOutboxService(listOf(record(MessageDirection.OUTGOING, MessageState.CONNECTING))))
        for (done in listOf(MessageState.RECEIVED_AND_PERSISTED, MessageState.FAILED, MessageState.CANCELLED, MessageState.UNKNOWN_DELIVERY)) {
            assertFalse(done.name, c.keepsOutboxService(listOf(record(MessageDirection.OUTGOING, done))))
        }
        assertFalse(c.keepsOutboxService(listOf(record(MessageDirection.INCOMING, MessageState.RECEIVED))))
    }

    @Test
    fun listSearchAndStateWordingSayDirectionAndCause() {
        val c = com.nixuslab.notchbridge.message.MessageController
        val received = record(MessageDirection.INCOMING, MessageState.RECEIVED, body = "\n  \n\t감사 보고서 첫 줄  \n본문")
        val failed = record(MessageDirection.OUTGOING, MessageState.FAILED, error = "MESSAGE_UNSUPPORTED", peer = "오래된 기기")
        val unknown = record(MessageDirection.OUTGOING, MessageState.UNKNOWN_DELIVERY, error = "NO_ACK")
        assertEquals("Windows PC에서 받음", c.sentence(received))
        assertEquals("오래된 기기(으)로 보냄", c.sentence(failed))
        assertEquals("감사 보고서 첫 줄", received.preview)
        assertEquals("받음", c.stateLabel(received))
        assertTrue(c.stateLabel(failed).contains("업데이트") && c.isProblem(failed))
        assertTrue(c.stateLabel(unknown).contains("중복되지 않습니다") && c.isProblem(unknown))
        assertFalse(c.isProblem(received))
        val all = listOf(received, failed, unknown)
        val filter = { list: List<MessageRecord>, q: String -> com.nixuslab.notchbridge.ui.messages.filterMessages(list, q) }
        assertEquals(3, filter(all, "  ").size)
        assertEquals(listOf(received), filter(all, "보고서"))
        assertEquals(listOf(failed), filter(all, "오래된"))
        assertTrue(filter(all, "없는 말").isEmpty())
        // 알림에는 본문이 없다.
        val note = com.nixuslab.notchbridge.notify.Notifications.messageText("Windows PC", 22_872)
        assertTrue(note.contains("Windows PC") && !note.contains("감사 보고서"))
    }
}
