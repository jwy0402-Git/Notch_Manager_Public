package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.workspace.HostPaths
import com.nixuslab.notchbridge.core.workspace.HostReply
import com.nixuslab.notchbridge.core.workspace.HostRequests
import com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 들어오는 연결이 막힌 PC가 요청을 받아 가는 대기열(v0.1.4 B1) — PC(Rust)와 같은 계약 파일. */
class WorkspaceHostQueueTest {
    private val pc = "AB".repeat(32)

    @Test
    fun requestsAndRepliesUseTheNamesThePcReads() {
        val host = generateSequence(File(System.getProperty("user.dir")!!).absoluteFile) { it.parentFile }
            .map { File(it, "NotchBridge_Shared/contracts/deck.json") }.first { it.exists() }
            .let { NbJson.parseToJsonElement(it.readText()).jsonObject["host"]!!.jsonObject }
        assertEquals(HostPaths.NEXT, host["next"]!!.jsonPrimitive.content)
        assertEquals(HostPaths.REPLY, host["reply"]!!.jsonPrimitive.content)
        val requests = NbJson.decodeFromString(HostRequests.serializer(), host["requests"].toString())
        assertEquals(listOf("r1" to "POST", "r2" to "GET"), requests.requests.map { it.id to it.method })
        assertNull(requests.requests[1].body)
        val replies = host["replies"]!!.jsonArray.map { NbJson.decodeFromString(HostReply.serializer(), it.toString()) }
        assertEquals("""{"ok":true}""", replies[0].body)
        assertArrayEquals(byteArrayOf(0x89.toByte(), 0x50), replies[1].bytes())
        assertEquals(403, replies[2].status)
        assertNull(HostReply("x", bodyHex = "8").bytes())
        assertNull(HostReply("x", bodyHex = "zz").bytes())
    }

    @Test
    fun aCallIsAnsweredByThePcThatPullsIt() {
        var n = 0
        val queue = WorkspaceHostQueue(newId = { "id${n++}" })
        assertFalse(queue.attached(pc))
        val answer = AtomicReference<HostReply?>()
        val done = CountDownLatch(1)
        // PC가 먼저 묻고 기다린다(붙어 있다) — 그 사이 화면이 요청을 넣는다.
        val polled = AtomicReference<List<String>>()
        val poller = thread { polled.set(queue.next(pc, 5_000).map { "${it.method} ${it.path} ${it.body}" }) }
        val deadline = System.currentTimeMillis() + 3_000
        while (!queue.attached(pc) && System.currentTimeMillis() < deadline) Thread.sleep(5)
        assertTrue(queue.attached(pc))
        thread { answer.set(queue.call(pc.lowercase(), "POST", "/run", "{}", 5_000)); done.countDown() }
        poller.join(5_000)
        assertEquals(listOf("POST /run {}"), polled.get())
        // 모르는 답·다른 PC의 답은 버린다.
        assertFalse(queue.reply(pc, HostReply("nope", 200)))
        assertFalse(queue.reply("CD".repeat(32), HostReply("id0", 200)))
        assertTrue(queue.reply(pc, HostReply("id0", 200, body = "ok")))
        assertTrue(done.await(5, TimeUnit.SECONDS))
        assertEquals("ok", answer.get()?.body)
        // 이미 답한 요청에 다시 답해도 받지 않는다.
        assertFalse(queue.reply(pc, HostReply("id0", 200)))
    }

    @Test
    fun anUnansweredCallIsDroppedSoALatePcDoesNotRunAnOldCommand() {
        val queue = WorkspaceHostQueue()
        assertNull(queue.call(pc, "POST", "/run", """{"kind":"system","target":"lockScreen"}""", 150))
        // 뒤늦게 온 PC는 아무것도 받지 않는다.
        assertEquals(emptyList<Any>(), queue.next(pc, 0))
        // 기다림은 정한 시간 안에 끝난다(최대 25초로 묶는다).
        val started = System.currentTimeMillis()
        assertEquals(emptyList<Any>(), queue.next(pc, 200))
        assertTrue(System.currentTimeMillis() - started in 150..2_000)
    }

    @Test
    fun thePcCountsAsAttachedOnlyWhileItKeepsAsking() {
        var now = 1_000_000L
        val queue = WorkspaceHostQueue(clock = { now })
        queue.next(pc, 0)
        assertTrue(queue.attached(pc))
        now += WorkspaceHostQueue.ATTACHED_MS - 1
        assertTrue(queue.attached(pc))
        now += 2
        assertFalse(queue.attached(pc))
    }
}
