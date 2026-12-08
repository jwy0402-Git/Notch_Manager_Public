package com.nixuslab.notchbridge.usb

import android.app.Activity
import android.app.Notification
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.R
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.usb.UsbHello
import com.nixuslab.notchbridge.core.usb.UsbLinkRunner
import com.nixuslab.notchbridge.notify.Notifications
import java.io.FileInputStream
import java.io.FileOutputStream
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * USB 직접 연결(v0.1.3 B12) — 테더링 없이 케이블만으로 Mac·PC와 잇는다(Android Open Accessory).
 * 호스트(Mac·PC의 NotchBridge)가 이 폰을 액세서리 모드로 바꾸면 시스템이 [UsbAccessoryActivity]를 연다(처음에는 "이 액세서리에 NotchBridge 열기" 확인).
 * 통로가 서면 그 위에 기존 전송을 그대로 싣는다(`core/usb/UsbMux`) — 인증·검증은 평소와 같다.
 *
 * 상태는 앱 전역(AppGraph.usb)에 둔다. 통로가 선 동안 [UsbLinkService](포그라운드 서비스)가 프로세스를 살려 둔다.
 */
class UsbLinkController(private val graph: AppGraph) {
    /** [services]: 건너편이 서비스 흐름(화면·입력)을 안다(v0.1.4 B1) — 아니면 v0.1.3의 호스트다. */
    data class Link(val fingerprint: String, val alias: String, val platform: String, val doorPort: Int, val services: Boolean = false)

    /** 지금 이어진 호스트의 서비스로 흐름을 연다(v0.1.4 B1). 이어져 있지 않거나 호스트가 모르면 null. */
    fun openService(request: com.nixuslab.notchbridge.core.usb.UsbServiceOpen): com.nixuslab.notchbridge.core.usb.UsbServiceStream? = runner?.openService(request)

    /** 지금 케이블로 이어진 상대(없으면 null). */
    val link = MutableStateFlow<Link?>(null)

    private var runner: UsbLinkRunner? = null
    private var descriptor: ParcelFileDescriptor? = null
    private var holdingServer = false

    /** 그 기기로 가는 USB 문(루프백 포트) — 이어져 있을 때만. */
    fun doorFor(fingerprint: String): Int? = link.value?.takeIf { it.fingerprint.equals(fingerprint, ignoreCase = true) }?.doorPort

    /** 이 루프백 포트가 USB 문인가(경로 이름을 정할 때). */
    fun isDoor(port: Int): Boolean = link.value?.doorPort == port

    /** 액세서리를 열어 통로를 세운다. IO 스레드에서 호출한다. 이미 서 있으면 그대로 둔다. */
    @Synchronized
    fun attach(context: Context, accessory: UsbAccessory): Boolean {
        if (runner?.isClosed == false) return true
        val manager = context.getSystemService(UsbManager::class.java) ?: return false
        if (!manager.hasPermission(accessory)) {
            NbLog.w(TAG, "no permission for the accessory")
            return false
        }
        val pfd = try {
            manager.openAccessory(accessory)
        } catch (e: Exception) {
            NbLog.w(TAG, "openAccessory failed", e); null
        } ?: return false
        val identity = runCatching { graph.identityBlocking() }.getOrNull()
        if (identity == null) {
            runCatching { pfd.close() }
            return false
        }
        // 건너편에서 온 흐름을 받을 서버를 켜 둔다(받기가 꺼져 있으면 받기 요청은 평소처럼 거절된다 — 스위치는 사용자가 정한다).
        holdingServer = graph.receive.acquireOutbox()
        descriptor = pfd
        val port = { if (graph.receive.isRunning) graph.receive.advertisedPort() else 0 }
        // 통로를 맞추고(이전 연결이 남긴 바이트를 버린다) 다중화기를 올린다. 연결만 끊기면 같은 통로에서 다시 맞춘다.
        val r = UsbLinkRunner(
            input = FileInputStream(pfd.fileDescriptor),
            output = FileOutputStream(pfd.fileDescriptor),
            host = false,
            hello = { UsbHello(fingerprint = identity.fingerprint, alias = graph.deviceInfo.alias, platform = "android", serverPort = port(), services = listOf(UsbHello.SERVICE_STREAMS)) },
            localServerPort = port,
        )
        r.onPeer = { peer, door ->
            NbLog.i(TAG, "usb link up with ${peer.platform} ${peer.fingerprint.take(8)}")
            link.value = Link(peer.fingerprint.uppercase(), peer.alias, peer.platform, door, peer.supportsServiceStreams)
            // 기기 목록에 보이게 한다(실제 인증서 지문은 이 문으로 mTLS를 맺어 확인한다 — HELLO의 값은 믿지 않는다).
            // 아직 신뢰하지 않은 기기면 "주변 기기"에 나타나고, 신뢰는 사용자가 코드를 확인하고 누른다.
            Thread({
                runCatching { graph.registerManually("127.0.0.1", door) }
                    .onFailure { NbLog.i(TAG, "usb peer not registered yet: ${it.message}") }
            }, "nb-usb-register").start()
        }
        r.onDown = {
            link.value = null
            NbLog.i(TAG, "usb link down")
        }
        r.onEnded = { detached(context) }
        runner = r
        r.start()
        return true
    }

    /** 앱을 열었을 때: 이미 액세서리 모드로 꽂혀 있는데 통로가 없으면(앱이 꺼졌다 켜진 경우) 다시 잇는다. */
    fun resumeIfAttached(context: Context) {
        if (runner?.isClosed == false) return
        val manager = context.getSystemService(UsbManager::class.java) ?: return
        val accessory = manager.accessoryList?.firstOrNull() ?: return
        if (!manager.hasPermission(accessory)) return
        runCatching { UsbLinkService.start(context, accessory) }
    }

    /** 케이블이 뽑혔거나 통로가 죽었다. */
    @Synchronized
    fun detached(context: Context) {
        val r = runner ?: return
        runner = null
        link.value = null
        r.onEnded = {}
        r.close()
        runCatching { descriptor?.close() }
        descriptor = null
        if (holdingServer) {
            holdingServer = false
            graph.receive.releaseOutbox()
        }
        UsbLinkService.stop(context)
        NbLog.i(TAG, "usb channel closed")
    }

    companion object {
        const val TAG = "NB/Usb"
    }
}

/** 시스템이 액세서리 연결을 알리는 곳(화면 없음) — 서비스에 넘기고 바로 끝난다. */
class UsbAccessoryActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val accessory: UsbAccessory? = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY, UsbAccessory::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableExtra(UsbManager.EXTRA_ACCESSORY)
        if (accessory != null) UsbLinkService.start(this, accessory)
        finish()
    }
}

/** 통로가 선 동안 떠 있는 포그라운드 서비스(연결된 기기) — 화면을 닫아도 케이블 전송이 이어진다. */
class UsbLinkService : Service() {
    private val detach = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == UsbManager.ACTION_USB_ACCESSORY_DETACHED) NotchBridgeApp.graph.usb.detached(applicationContext)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val filter = IntentFilter(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(detach, filter, Context.RECEIVER_NOT_EXPORTED) else @Suppress("UnspecifiedRegisterReceiverFlag") registerReceiver(detach, filter)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = Notification.Builder(this, Notifications.CH_RECEIVING)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle("USB로 연결됨")
            .setContentText("케이블로 이어진 기기와 파일·텍스트를 주고받습니다")
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(Notifications.ID_USB_LINK, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        else startForeground(Notifications.ID_USB_LINK, notification)
        val accessory: UsbAccessory? = intent?.let {
            if (Build.VERSION.SDK_INT >= 33) it.getParcelableExtra(UsbManager.EXTRA_ACCESSORY, UsbAccessory::class.java)
            else @Suppress("DEPRECATION") it.getParcelableExtra(UsbManager.EXTRA_ACCESSORY)
        }
        if (accessory == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        Thread({
            if (!NotchBridgeApp.graph.usb.attach(applicationContext, accessory)) stopSelf()
        }, "nb-usb-attach").start()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        runCatching { unregisterReceiver(detach) }
        super.onDestroy()
    }

    companion object {
        fun start(context: Context, accessory: UsbAccessory) {
            context.startForegroundService(Intent(context, UsbLinkService::class.java).putExtra(UsbManager.EXTRA_ACCESSORY, accessory))
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, UsbLinkService::class.java))
        }
    }
}
