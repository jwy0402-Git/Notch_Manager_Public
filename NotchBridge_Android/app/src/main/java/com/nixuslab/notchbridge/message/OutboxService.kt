package com.nixuslab.notchbridge.message

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.notify.Notifications

/**
 * PC(가져가기를 쓰는 Windows)로 보낸 텍스트가 끝날 때까지 앱을 살려 두는 foreground service(type dataSync, v0.1.3 B13 수리).
 *
 * 공유 시트로 보내면 공유 화면이 바로 닫힌다. 그 뒤 앱이 백그라운드에서 멈추면 PC가 가져가기 전에 대기 목록이 사라졌다.
 * 보내는 중이거나 PC가 가져가기를 기다리는 텍스트가 없으면 스스로 끝난다.
 * Android 15+ dataSync 하루 한도에 닿으면 멈춘다 — 대기 중인 텍스트는 남고, 앱을 다시 열면 이어서 기다린다.
 * 알림에는 본문을 쓰지 않는다.
 */
class OutboxService : Service() {
    private val graph get() = NotchBridgeApp.graph
    /** 마지막으로 받은 시작 요청 — 그보다 새 요청이 오면 멈추지 않는다(`stopSelf(startId)`). */
    @Volatile private var lastStartId = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // startForegroundService 뒤에는 반드시 먼저 foreground로 올린다(5초 규칙). 그 전에 밖에서 멈추면 시스템이 앱을 끝낸다 —
        // 그래서 멈추는 것은 이 서비스가 foreground로 올라간 뒤 스스로만 한다(SendService와 같은 방식).
        startForeground(Notifications.ID_OUTBOX, Notifications.outboxNotification(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        lastStartId = startId
        graph.message.onOutboxIdle = { finish() }
        // 서비스가 뜨기 전에 이미 끝났으면(빨리 받은 확인) 곧바로 내린다.
        if (!graph.message.keepsOutboxService()) finish()
        return START_NOT_STICKY
    }

    private fun finish() {
        graph.message.onOutboxIdle = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        // 그 사이 새 텍스트로 다시 켜졌으면(새 시작 요청) 멈추지 않는다 — 그 요청이 다시 foreground로 올린다.
        stopSelf(lastStartId)
    }

    /** Android 15+: dataSync 하루 한도 — 멈추되 대기 중인 텍스트는 그대로 둔다. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        NbLog.w(NbLog.TAG_SEND, "outbox service time limit reached; queued texts stay until the app is opened again")
        finish()
    }

    override fun onDestroy() {
        graph.message.onOutboxIdle = null
        super.onDestroy()
    }

    companion object {
        /**
         * 켠다. 백그라운드라 켤 수 없으면 false — 대기는 앱이 살아 있는 동안 그대로 이어진다.
         * 밖에서는 켜기만 한다 — 멈추는 것은 서비스가 스스로(`MessageController.onOutboxIdle`).
         */
        fun start(context: Context): Boolean = try {
            context.startForegroundService(Intent(context, OutboxService::class.java))
            true
        } catch (e: RuntimeException) {
            NbLog.w(NbLog.TAG_SEND, "outbox service not started: ${e.javaClass.simpleName}")
            false
        }
    }
}
