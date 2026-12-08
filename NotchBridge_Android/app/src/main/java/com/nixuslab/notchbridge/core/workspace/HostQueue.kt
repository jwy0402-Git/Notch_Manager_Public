package com.nixuslab.notchbridge.core.workspace

import kotlinx.serialization.Serializable

/**
 * 들어오는 연결이 막힌 PC(회사 방화벽)를 다루는 길(v0.1.4 B1). 파일 가져가기와 같은 방향이다:
 * PC가 이 기기의 서버에 먼저 접속해 쌓인 요청을 받아 가고(`host/next`, 길게 기다림) 답을 돌려준다(`host/reply`).
 * 요청의 모양은 Mac이 직접 받는 것과 같다(method · path · body) — 계약 `NotchBridge_Shared/contracts/deck.json`의 `host`.
 */
object HostPaths {
    const val PREFIX = "/api/notchbridge/v1/workspace/host/"
    const val NEXT = "/api/notchbridge/v1/workspace/host/next"
    const val REPLY = "/api/notchbridge/v1/workspace/host/reply"
    /** PC가 화면 흐름을 여는 경로(Upgrade: nb-display, `?token=`). */
    const val DISPLAY = "/api/notchbridge/v1/workspace/host/display"
    const val MAX_WAIT_SECONDS = 25
}

@Serializable
data class HostRequest(val id: String, val method: String, val path: String, val body: String? = null)

@Serializable
data class HostRequests(val requests: List<HostRequest> = emptyList())

@Serializable
data class HostReply(val id: String, val status: Int = 0, val contentType: String? = null, val body: String? = null, val bodyHex: String? = null) {
    /** 글자가 아닌 본문(아이콘). 잘못된 16진수면 null. */
    fun bytes(): ByteArray? {
        val hex = bodyHex ?: return null
        if (hex.length % 2 != 0) return null
        return runCatching { ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() } }.getOrNull()
    }
}

/**
 * PC마다의 요청 대기열. 화면 쪽은 [call]로 요청을 넣고 답을 기다린다. 서버 쪽은 [next]·[reply]로 PC와 주고받는다.
 * PC가 받아 가지 않은 요청은 기다리던 쪽이 포기하면 지운다 — 뒤늦게 온 PC가 오래된 명령(앱 열기·단축키)을 실행하지 않게.
 */
class WorkspaceHostQueue(private val clock: () -> Long = System::currentTimeMillis, private val newId: () -> String = { java.util.UUID.randomUUID().toString() }) {
    private class Host {
        val waiting = ArrayDeque<HostRequest>()
        val replies = HashMap<String, HostReply>()
        /** 답을 기다리는 요청(받아 간 것 포함). */
        val open = HashSet<String>()
        var lastPoll = 0L
        var polling = 0
    }

    private val lock = Object()
    private val hosts = HashMap<String, Host>()

    private fun host(fingerprint: String) = hosts.getOrPut(fingerprint.uppercase()) { Host() }

    /** 그 PC가 지금 요청을 받아 가고 있는가(기다리는 중이거나 조금 전에 물었다). */
    fun attached(fingerprint: String): Boolean = synchronized(lock) {
        val h = hosts[fingerprint.uppercase()] ?: return false
        h.polling > 0 || clock() - h.lastPoll < ATTACHED_MS
    }

    /** 요청을 넣고 답을 기다린다. [timeoutMs] 안에 답이 없으면 null(요청은 지운다). */
    fun call(fingerprint: String, method: String, path: String, body: String?, timeoutMs: Long): HostReply? {
        val request = HostRequest(newId(), method, path, body)
        val deadline = clock() + timeoutMs
        synchronized(lock) {
            val h = host(fingerprint)
            h.waiting.addLast(request)
            h.open.add(request.id)
            lock.notifyAll()
            while (true) {
                h.replies.remove(request.id)?.let { h.open.remove(request.id); return it }
                val left = deadline - clock()
                if (left <= 0) break
                lock.wait(minOf(left, 500))
            }
            h.waiting.removeAll { it.id == request.id }
            h.open.remove(request.id)
            return null
        }
    }

    /** PC가 묻는다: 쌓인 요청을 모두 준다. 없으면 [waitMs]까지 기다린다. */
    fun next(fingerprint: String, waitMs: Long): List<HostRequest> {
        val deadline = clock() + waitMs.coerceIn(0, HostPaths.MAX_WAIT_SECONDS * 1000L)
        synchronized(lock) {
            val h = host(fingerprint)
            h.lastPoll = clock()
            h.polling++
            lock.notifyAll()
            try {
                while (h.waiting.isEmpty()) {
                    val left = deadline - clock()
                    if (left <= 0) break
                    lock.wait(minOf(left, 500))
                }
                val out = h.waiting.toList()
                h.waiting.clear()
                return out
            } finally {
                h.polling--
                h.lastPoll = clock()
            }
        }
    }

    /** PC의 답. 기다리는 쪽이 없는(포기한·모르는) 답은 버린다. */
    fun reply(fingerprint: String, reply: HostReply): Boolean = synchronized(lock) {
        val h = hosts[fingerprint.uppercase()] ?: return false
        if (reply.id !in h.open) return false
        h.replies[reply.id] = reply
        lock.notifyAll()
        true
    }

    companion object {
        /** PC는 답을 받자마자 다시 묻는다 — 이만큼 조용하면 떠난 것으로 본다. */
        const val ATTACHED_MS = 12_000L
    }
}
