package com.nixuslab.notchbridge

import android.app.Application
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.client.RegisterResult
import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import com.nixuslab.notchbridge.core.store.HistoryStore
import com.nixuslab.notchbridge.core.store.TransferRecord
import com.nixuslab.notchbridge.core.store.TrustStore
import com.nixuslab.notchbridge.core.store.TrustedDevice
import com.nixuslab.notchbridge.core.tls.TlsIdentity
import com.nixuslab.notchbridge.discovery.DiscoveryManager
import com.nixuslab.notchbridge.notify.Notifications
import com.nixuslab.notchbridge.platform.AndroidIdentityStore
import com.nixuslab.notchbridge.platform.AndroidLogger
import com.nixuslab.notchbridge.platform.DeviceInfo
import com.nixuslab.notchbridge.receive.ReceiveController
import com.nixuslab.notchbridge.send.SendController
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking

class NotchBridgeApp : Application() {
    lateinit var graph: AppGraph
        private set

    override fun onCreate() {
        super.onCreate()
        NbLog.sink = AndroidLogger
        instance = this
        Notifications.ensureChannels(this)
        graph = AppGraph(this)
    }

    companion object {
        private lateinit var instance: NotchBridgeApp
        val graph: AppGraph get() = instance.graph
    }
}

/** 앱 전역 객체(서비스 로케이터). 무거운 일(신원 생성, 네트워크)은 IO 스레드에서 한다. */
class AppGraph(val app: Application) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val deviceInfo = DeviceInfo.read(app)
    /**
     * 받는 중인 .partial. 폴더(B4)는 모든 파일이 확인될 때까지 .partial을 쥐고 있으므로,
     * 저장 공간이 부족할 때 시스템이 지울 수 있는 cacheDir 대신 앱 전용 noBackupFilesDir에 둔다.
     */
    val partialDir = File(app.noBackupFilesDir, "partials")

    val trusted = MutableStateFlow<List<TrustedDevice>>(emptyList())
    val history = MutableStateFlow<List<TransferRecord>>(emptyList())
    val trustStore = TrustStore(File(app.filesDir, "trust.json")) { trusted.value = it }
    val historyStore = HistoryStore(File(app.filesDir, "history.json"), onChange = { history.value = it }, coalesceAbove = 400)

    private val identityStore = AndroidIdentityStore(app)
    val identityFlow = MutableStateFlow<TlsIdentity?>(null)
    private val identityDeferred: Deferred<TlsIdentity> = scope.async {
        identityStore.loadOrCreate(deviceInfo.alias).also {
            identityFlow.value = it
            NbLog.i(NbLog.TAG_APP, "identity ready fp=${it.fingerprint.take(8)}")
        }
    }

    @Volatile
    private var clientCache: LocalSendClient? = null

    /** 보낼 목록(가져가기) — 들어오는 연결이 막힌 PC가 가져가게 한다(v0.1.3 B3). */
    val outbox = com.nixuslab.notchbridge.core.server.Outbox()

    val discovery = DiscoveryManager(this)
    val receive = ReceiveController(this)
    val send = SendController(this)
    /** USB 직접 연결(v0.1.3 B12) — 케이블로 이어진 상대와 그 문(루프백 포트). */
    val usb = com.nixuslab.notchbridge.usb.UsbLinkController(this)
    /** Connected Workspace(v0.1.4 B1) — 케이블로 이어진 Mac·PC의 확장 화면. */
    /** 들어오는 연결이 막힌 PC가 Deck 요청을 받아 가는 대기열(v0.1.4 B1). */
    val workspaceHost = com.nixuslab.notchbridge.core.workspace.WorkspaceHostQueue()
    /** PC가 여는 화면 연결을 기다리는 자리(v0.1.4 B1). */
    val displayInbound = com.nixuslab.notchbridge.core.display.DisplayInbound()
    val workspace = com.nixuslab.notchbridge.workspace.WorkspaceController(this)
    /** Control Deck(v0.1.4 B1) — Mac·PC를 다루는 판. */
    val deck = com.nixuslab.notchbridge.workspace.DeckController(this)
    /** 텍스트 메시지(v0.1.3 B11) — 기록은 messages.json(파일 전송 기록과 따로). */
    val message = com.nixuslab.notchbridge.message.MessageController(this)
    /** 보낸 원본 정리(휴지통, v0.1.3 B3). */
    val trash = com.nixuslab.notchbridge.cleanup.TrashController(this)

    init {
        trusted.value = trustStore.all()
        // §6: 앱이 다시 켜지면 끝나지 않은 항목은 FAILED(TRANSFER_INTERRUPTED), 남은 .partial은 지운다.
        val recovered = historyStore.recoverInterrupted(System.currentTimeMillis())
        if (recovered > 0) NbLog.i(NbLog.TAG_APP, "marked $recovered unfinished transfer(s) as interrupted")
        history.value = historyStore.all()
        partialDir.listFiles()?.forEach { it.delete() }
        // 이전 버전(B3까지)의 cacheDir 위치도 비운다.
        File(app.cacheDir, "partials").deleteRecursively()
    }

    suspend fun identity(): TlsIdentity = identityDeferred.await()

    /** 백그라운드 스레드에서만 호출한다. */
    fun identityBlocking(): TlsIdentity = runBlocking { identityDeferred.await() }

    fun selfDevice(identity: TlsIdentity) =
        SelfDevice(deviceInfo.alias, deviceInfo.model, Protocol.DEVICE_TYPE_MOBILE, identity.fingerprint)

    fun client(identity: TlsIdentity): LocalSendClient =
        clientCache ?: synchronized(this) { clientCache ?: LocalSendClient(identity).also { clientCache = it } }

    /** 지문으로 현재 주소를 찾는다: 이번 탐색 결과 → 신뢰 목록의 마지막 주소. */
    fun resolveEndpoint(fingerprint: String): Endpoint? {
        // 케이블로 이어져 있으면 그 길이 먼저다(v0.1.3 B12) — 인증은 그대로 mTLS 지문 고정이다.
        usb.doorFor(fingerprint)?.let { return Endpoint("127.0.0.1", it) }
        discovery.peers.value[fingerprint.uppercase()]?.let { return Endpoint(it.host, it.port) }
        val t = trustStore.get(fingerprint) ?: return null
        val host = t.lastHost ?: return null
        return Endpoint(host, t.lastPort ?: Protocol.DEFAULT_PORT)
    }

    /**
     * 실제로 쓴 경로의 이름(v0.1.3 B11): 그 주소로 나가는 인터페이스가 USB 테더링(rndis·usb·ncm)이면 "usb", 아니면 "local".
     * 기록에 남긴다 — USB로 갔는지 Wi-Fi로 갔는지 뒤에 확인할 수 있게.
     */
    fun routeLabel(host: String): String =
        if (host == "127.0.0.1" && usb.link.value != null) com.nixuslab.notchbridge.core.util.Routes.USB
        else com.nixuslab.notchbridge.platform.NetworkInfo.routeFor(host)

    /** IP·포트 직접 입력(§3): 고정 없이 register하고, 응답 지문이 실제 TLS 인증서와 같은지 확인한다. 백그라운드에서 호출. */
    fun registerManually(host: String, port: Int): RegisterResult {
        val identity = identityBlocking()
        val result = client(identity).register(Endpoint(host, port), selfDevice(identity).register(receive.advertisedPort()), pin = null)
        discovery.addPeer(
            DiscoveredPeer(
                fingerprint = result.observedFingerprint.uppercase(),
                alias = result.info.alias,
                deviceModel = result.info.deviceModel,
                deviceType = Protocol.normalizeDeviceType(result.info.deviceType),
                host = host,
                port = port,
                protocol = Protocol.PROTOCOL_HTTPS,
                version = result.info.version,
                lastSeen = System.currentTimeMillis(),
            ),
        )
        return result
    }

    fun trustPeer(fingerprint: String, alias: String, model: String?, type: String?, host: String?, port: Int?) {
        trustStore.trust(
            TrustedDevice(
                fingerprint = fingerprint.uppercase(),
                alias = alias,
                deviceModel = model,
                deviceType = type,
                lastHost = host,
                lastPort = port,
                lastSeen = System.currentTimeMillis(),
            ),
        )
    }
}
