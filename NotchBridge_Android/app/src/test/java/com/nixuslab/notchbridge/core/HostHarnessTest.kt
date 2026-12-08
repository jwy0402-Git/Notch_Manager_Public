package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.server.ApprovalHandle
import com.nixuslab.notchbridge.core.server.CommitRequest
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.LocalSendServer
import com.nixuslab.notchbridge.core.server.PeerContact
import com.nixuslab.notchbridge.core.server.ReceiveDelegate
import com.nixuslab.notchbridge.core.server.ServerConfig
import com.nixuslab.notchbridge.core.server.TrustLevel
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.File
import java.net.InetAddress
import java.nio.file.Files
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * 수동 통합 도구(기본 실행에서는 건너뜀). 에뮬레이터의 앱이 Mac 호스트(10.0.2.2)로 보내는 경로를 확인할 때 쓴다.
 *
 *   NB_HOST_HARNESS_SECONDS=180 NB_HOST_HARNESS_OUT=/tmp/nb-out [NB_HOST_HARNESS_PORT=53399] \
 *     ./gradlew testDebugUnitTest --tests '*HostHarnessTest*' --rerun
 *
 * 127.0.0.1:53317(또는 NB_HOST_HARNESS_PORT)에 실제 core 서버를 띄우고(모든 요청 자동 승인), 받은 파일을 OUT에 저장하며
 * `fingerprint.txt`, `events.log`를 남긴다. 파일을 하나 이상 받으면(또는 시간이 다 되면) 끝난다.
 */
class HostHarnessTest {
    @Test
    fun serveForEmulator() {
        val seconds = System.getenv("NB_HOST_HARNESS_SECONDS")?.toIntOrNull()
        assumeTrue("set NB_HOST_HARNESS_SECONDS to run the host harness", seconds != null)
        val out = File(System.getenv("NB_HOST_HARNESS_OUT") ?: Files.createTempDirectory("nb-harness").toString()).apply { mkdirs() }
        val events = File(out, "events.log")
        fun log(line: String) = synchronized(events) { events.appendText(line + "\n") }

        val id = IdentityGenerator.generate("NotchBridge Host Harness")
        File(out, "fingerprint.txt").writeText(id.fingerprint)
        val received = java.util.concurrent.atomic.AtomicInteger()
        val delegate = object : ReceiveDelegate {
            override fun trustLevel(fingerprint: String) = TrustLevel.UNKNOWN
            override fun onPeerRegistered(peer: PeerContact) =
                log("register alias=${peer.info.alias} tlsFp=${peer.tlsFingerprint} claimedFp=${peer.info.fingerprint} port=${peer.info.port}")
            override fun onApprovalRequested(request: IncomingRequest, handle: ApprovalHandle) {
                log("prepare files=${request.fileCount} bytes=${request.totalBytes} tlsFp=${request.fingerprint} mismatch=${request.fingerprintMismatch}")
                handle.accept()
            }
            override fun availableBytes(): Long = out.usableSpace
            override fun commit(request: CommitRequest): String {
                val f = File(out, request.safeName)
                request.partial.copyTo(f, overwrite = true)
                log("saved name=${request.safeName} size=${request.size} sha256=${Hashing.sha256Hex(f).sha256} verified=${request.sha256Verified}")
                received.incrementAndGet()
                return f.absolutePath
            }
        }
        val server = LocalSendServer(
            id, { SelfDevice("Mac Host Harness", "JVM", "desktop", id.fingerprint) }, delegate, File(out, "partials"),
            ServerConfig(preferredPort = System.getenv("NB_HOST_HARNESS_PORT")?.toIntOrNull() ?: 53317, fallbackPorts = IntRange.EMPTY, bindAddress = InetAddress.getLoopbackAddress()),
        )
        val start = server.start()
        log("listening port=${start.port} fp=${id.fingerprint}")
        val deadline = System.currentTimeMillis() + seconds!! * 1000L
        try {
            while (System.currentTimeMillis() < deadline && received.get() == 0) Thread.sleep(200)
            Thread.sleep(1000)
        } finally {
            server.stop()
            log("stopped received=${received.get()}")
        }
    }
}
