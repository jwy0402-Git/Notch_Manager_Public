package com.nixuslab.notchbridge.core.discovery

import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.client.TransferException
import com.nixuslab.notchbridge.core.protocol.MulticastDto
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.IOException
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlinx.serialization.SerializationException

/** 탐색으로 알게 된 기기. 지문은 아직 상대가 주장한 값이며, 연결 시 TLS pinning으로 확인된다. */
data class DiscoveredPeer(
    val fingerprint: String,
    val alias: String,
    val deviceModel: String?,
    val deviceType: String,
    val host: String,
    val port: Int,
    val protocol: String,
    val version: String?,
    val lastSeen: Long,
) {
    val shortCode: String get() = Hashing.shortCode(fingerprint)
    val isHttps: Boolean get() = protocol.equals(Protocol.PROTOCOL_HTTPS, ignoreCase = true)
    val isCompatible: Boolean get() = isHttps && Protocol.isCompatibleVersion(version)
}

object DiscoveryRules {
    fun parse(data: ByteArray, length: Int): MulticastDto? = try {
        NbJson.decodeFromString(MulticastDto.serializer(), String(data, 0, length, Charsets.UTF_8))
    } catch (e: SerializationException) {
        null
    } catch (e: IllegalArgumentException) {
        null
    }

    /** 자기 자신이 보낸 메시지면 무시한다(지문 비교, 대소문자 무시). */
    fun shouldIgnore(dto: MulticastDto, selfFingerprint: String): Boolean =
        dto.fingerprint.isBlank() || Hashing.fingerprintEquals(dto.fingerprint, selfFingerprint)

    fun toPeer(dto: MulticastDto, from: InetAddress, now: Long) = DiscoveredPeer(
        fingerprint = dto.fingerprint.uppercase(),
        alias = dto.alias,
        deviceModel = dto.deviceModel,
        deviceType = Protocol.normalizeDeviceType(dto.deviceType),
        host = from.hostAddress ?: "",
        port = dto.port ?: Protocol.DEFAULT_PORT,
        protocol = dto.protocol ?: Protocol.PROTOCOL_HTTPS,
        version = dto.version,
        lastSeen = now,
    )
}

/**
 * §3 UDP 멀티캐스트 탐색. `announce: true`를 받으면 보낸 기기에 POST /register(지문 고정)로 응답하고,
 * 실패하면 `announce: false` 멀티캐스트로 응답한다. Android의 MulticastLock은 바깥(앱)에서 잡는다.
 */
class DiscoveryService(
    private val client: LocalSendClient,
    private val self: () -> SelfDevice,
    /** 광고할 TCP 포트(수신 서버가 켜져 있으면 실제 포트). */
    private val advertisedPort: () -> Int,
    private val onPeer: (DiscoveredPeer) -> Unit,
    private val interfaceProvider: () -> NetworkInterface? = { null },
    private val multicastPort: Int = Protocol.MULTICAST_PORT,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val tag = NbLog.TAG_DISCOVERY
    private val group: InetAddress = InetAddress.getByName(Protocol.MULTICAST_GROUP)

    @Volatile
    private var socket: MulticastSocket? = null
    private var receiver: Thread? = null
    private var responders: ExecutorService? = null

    @Volatile
    private var running = false

    val isRunning: Boolean get() = running

    /** UDP 소켓을 연다. 실패해도 예외를 던지지 않고 false(TCP 수신은 계속 동작해야 한다). */
    @Synchronized
    fun start(): Boolean {
        if (running) return true
        val s = try {
            MulticastSocket(null).apply {
                reuseAddress = true
                bind(InetSocketAddress(multicastPort))
            }
        } catch (e: IOException) {
            NbLog.w(tag, "UDP $multicastPort bind failed; discovery disabled", e)
            return false
        }
        val nif = runCatching { interfaceProvider() }.getOrNull()
        try {
            if (nif != null) {
                s.networkInterface = nif
                s.joinGroup(InetSocketAddress(group, multicastPort), nif)
            } else {
                @Suppress("DEPRECATION")
                s.joinGroup(group)
            }
        } catch (e: IOException) {
            NbLog.w(tag, "joinGroup failed on ${nif?.name}; discovery disabled", e)
            runCatching { s.close() }
            return false
        }
        socket = s
        running = true
        responders = Executors.newFixedThreadPool(2) { r -> Thread(r, "nb-discovery-reply").apply { isDaemon = true } }
        receiver = Thread({ receiveLoop(s) }, "nb-discovery-rx").apply { isDaemon = true; start() }
        NbLog.i(tag, "multicast listening on ${nif?.name ?: "default"}:$multicastPort")
        return true
    }

    @Synchronized
    fun stop() {
        if (!running) return
        running = false
        runCatching { socket?.close() }
        socket = null
        responders?.shutdownNow()
        responders = null
        receiver = null
        NbLog.i(tag, "multicast stopped")
    }

    /** 자기 정보를 `announce: true`로 알린다(켤 때, 새로고침할 때). */
    fun announce() = send(self().multicast(advertisedPort(), announce = true))

    private fun send(dto: MulticastDto) {
        val s = socket ?: return
        val bytes = NbJson.encodeToString(MulticastDto.serializer(), dto).toByteArray(Charsets.UTF_8)
        try {
            s.send(DatagramPacket(bytes, bytes.size, group, multicastPort))
        } catch (e: IOException) {
            NbLog.w(tag, "multicast send failed: ${e.message}")
        }
    }

    private fun receiveLoop(s: MulticastSocket) {
        val buf = ByteArray(64 * 1024)
        while (running) {
            val packet = DatagramPacket(buf, buf.size)
            try {
                s.receive(packet)
            } catch (e: SocketException) {
                break
            } catch (e: IOException) {
                if (running) NbLog.w(tag, "receive failed: ${e.message}")
                continue
            }
            val dto = DiscoveryRules.parse(packet.data, packet.length) ?: continue
            if (DiscoveryRules.shouldIgnore(dto, self().fingerprint)) continue
            val from = packet.address ?: continue
            val peer = DiscoveryRules.toPeer(dto, from, clock())
            runCatching { onPeer(peer) }
            if (dto.isAnnounce) {
                runCatching { responders?.execute { respondTo(dto, peer) } }
            }
        }
    }

    private fun respondTo(dto: MulticastDto, peer: DiscoveredPeer) {
        val me = self()
        if (peer.isHttps) {
            try {
                client.register(Endpoint(peer.host, peer.port), me.register(advertisedPort()), pin = dto.fingerprint)
                NbLog.d(tag, "registered with ${peer.alias} [${peer.shortCode}] at ${peer.host}:${peer.port}")
                return
            } catch (e: TransferException) {
                NbLog.d(tag, "register to ${peer.host}:${peer.port} failed (${e.code}); answering via UDP")
            }
        }
        send(me.multicast(advertisedPort(), announce = false))
    }
}
