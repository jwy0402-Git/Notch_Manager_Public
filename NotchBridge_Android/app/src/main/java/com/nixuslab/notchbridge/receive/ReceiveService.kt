package com.nixuslab.notchbridge.receive

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.notify.Notifications
import kotlinx.coroutines.launch

/**
 * 앱이 살아 있는 동안 서버와 탐색을 돌리는 foreground service(v0.1.4 B2 수리 — 사용자 결정: 앱을 켠다 = 신뢰한 기기에서 받는다, 따로 켜는 스위치는 없다).
 * 앱 화면을 열 때 시작하고(MainActivity.onStart), 화면이 보이지 않아도 이어진다. 최근 앱 목록에서 앱을 밀어 닫으면 끝난다(받는 중이면 그 전송이 끝난 뒤).
 * 유형은 connectedDevice(시간 한도 없음) — 기기가 받지 않으면 dataSync(Android 15+ 하루 6시간)로 켠다.
 * 시스템이 프로세스를 끝내면 스스로 되살아나지 않는다(START_NOT_STICKY — 백그라운드에서는 포그라운드 서비스를 시작할 수 없다): 앱을 다시 열면 켜진다.
 */
class ReceiveService : Service() {
    private val graph get() = NotchBridgeApp.graph

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val notification = Notifications.receivingNotification(this, graph.receive.state.value, null)
        try {
            startForeground(Notifications.ID_RECEIVING, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: RuntimeException) {
            // 그 유형의 조건을 기기가 받아들이지 않았다(SecurityException 등) — 이전 유형으로 켠다(시간 한도가 있다).
            NbLog.w(NbLog.TAG_RECEIVE, "connectedDevice foreground type refused (${e.javaClass.simpleName}); using dataSync")
            try {
                startForeground(Notifications.ID_RECEIVING, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } catch (e2: RuntimeException) {
                NbLog.w(NbLog.TAG_RECEIVE, "foreground service could not start (${e2.javaClass.simpleName})")
                stopSelf()
                return START_NOT_STICKY
            }
        }
        graph.scope.launch {
            graph.receive.start()
            if (!graph.receive.isRunning) {
                NbLog.w(NbLog.TAG_RECEIVE, "server did not start; stopping service")
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    /** 앱을 최근 목록에서 밀어 닫았다 = 앱을 껐다. 받는 중인 전송이 있으면 끝날 때까지 둔다(다음에 닫을 때 끝난다). */
    override fun onTaskRemoved(rootIntent: Intent?) {
        if (graph.receive.session.value != null || graph.receive.pending.value != null) {
            NbLog.i(NbLog.TAG_RECEIVE, "app closed while receiving; keeping the service until the transfer ends")
            closeWhenIdle = true
            return
        }
        NbLog.i(NbLog.TAG_RECEIVE, "app closed; receiving stops")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** Android 15+: dataSync로 켜졌을 때만 — 하루 6시간 한도에 닿으면 즉시 멈춘다(connectedDevice에는 한도가 없다). */
    override fun onTimeout(startId: Int, fgsType: Int) {
        NbLog.w(NbLog.TAG_RECEIVE, "foreground service time limit reached; stopping receiving")
        graph.receive.stop()
        Notifications.showTimeLimit(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        graph.scope.launch { graph.receive.stop() }
        super.onDestroy()
    }

    companion object {
        /** 앱을 닫았지만 받는 중이라 남겨 둔 상태 — 전송이 끝나면(ReceiveController) 서비스를 끝낸다. 앱을 다시 열면 풀린다. */
        @Volatile var closeWhenIdle = false

        const val ACTION_STOP = "com.nixuslab.notchbridge.action.STOP_RECEIVING"

        /** 앱 화면이 보일 때 부른다(백그라운드에서는 시스템이 시작을 막는다 — 그때는 조용히 넘어가고 다음에 화면을 열 때 켜진다). */
        fun start(context: Context) {
            closeWhenIdle = false
            try {
                context.startForegroundService(Intent(context, ReceiveService::class.java))
            } catch (e: RuntimeException) {
                NbLog.w(NbLog.TAG_RECEIVE, "receive service not started (${e.javaClass.simpleName})")
            }
        }

        /** 받던 전송이 끝났다 — 앱을 이미 닫은 상태였으면 이제 끝낸다. */
        fun transferEnded(context: Context) {
            if (closeWhenIdle) { closeWhenIdle = false; stop(context) }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, ReceiveService::class.java))
        }
    }
}
