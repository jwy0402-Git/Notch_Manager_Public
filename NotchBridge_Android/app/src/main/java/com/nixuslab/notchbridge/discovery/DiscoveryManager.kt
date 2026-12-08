package com.nixuslab.notchbridge.discovery

import android.content.Context
import android.net.wifi.WifiManager
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.discovery.DiscoveryService
import com.nixuslab.notchbridge.platform.NetworkInfo
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update

/**
 * 멀티캐스트 탐색을 참조 카운트로 켜고 끈다(수신 서비스, 메인 화면, 공유 화면이 각각 잡는다).
 * 켜져 있는 동안 WifiManager.MulticastLock을 잡는다. UDP 바인드가 실패해도 TCP 수신에는 영향이 없다.
 */
class DiscoveryManager(private val graph: AppGraph) {
    private val tag = NbLog.TAG_DISCOVERY
    private val worker = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "nb-discovery-ctl").apply { isDaemon = true } }
    private var refs = 0
    private var service: DiscoveryService? = null
    private var lock: WifiManager.MulticastLock? = null

    val peers = MutableStateFlow<Map<String, DiscoveredPeer>>(emptyMap())
    val multicastActive = MutableStateFlow(false)

    fun acquire() = worker.execute {
        refs++
        if (service == null) startInternal() else service?.announce()
    }

    fun release() = worker.execute {
        refs = maxOf(0, refs - 1)
        if (refs == 0) stopInternal()
    }

    /** 새로고침: 다시 알린다. 소켓이 없으면(망 변경 등) 다시 연다. */
    fun refresh() = worker.execute {
        if (refs == 0) return@execute
        if (service == null) startInternal() else service?.announce()
    }

    fun addPeer(peer: DiscoveredPeer) {
        peers.update { it + (peer.fingerprint.uppercase() to peer) }
        graph.trustStore.touch(peer.fingerprint, peer.alias, peer.host, peer.port, peer.lastSeen)
    }

    private fun startInternal() {
        val identity = try {
            graph.identityBlocking()
        } catch (e: Exception) {
            NbLog.e(tag, "identity unavailable", e)
            return
        }
        val wifi = graph.app.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val l = wifi.createMulticastLock("NotchBridge").apply {
            setReferenceCounted(false)
            acquire()
        }
        val svc = DiscoveryService(
            client = graph.client(identity),
            self = { graph.selfDevice(identity) },
            advertisedPort = { graph.receive.advertisedPort() },
            onPeer = ::addPeer,
            interfaceProvider = NetworkInfo::preferredMulticastInterface,
        )
        if (svc.start()) {
            lock = l
            service = svc
            multicastActive.value = true
            svc.announce()
            // UDP는 유실될 수 있어 한 번 더 알린다.
            worker.schedule({ service?.announce() }, 1500, TimeUnit.MILLISECONDS)
        } else {
            runCatching { l.release() }
            multicastActive.value = false
        }
    }

    private fun stopInternal() {
        service?.stop()
        service = null
        runCatching { lock?.release() }
        lock = null
        multicastActive.value = false
    }
}
