package com.nixuslab.notchbridge.send

import android.app.Service
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.IBinder
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.notify.Notifications

/**
 * 보내는 동안 살아 있는 foreground service(type dataSync).
 * 공유 화면이 받은 임시 URI 읽기 권한을 Intent(ClipData + FLAG_GRANT_READ_URI_PERMISSION)로 이 서비스에 넘겨,
 * 화면을 닫아도 전송이 끝날 때까지 원본을 읽을 수 있게 한다. 서비스가 멈추면 권한도 사라진다(→ FILE_ACCESS_REVOKED).
 */
class SendService : Service() {
    private val graph get() = NotchBridgeApp.graph

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForeground(
            Notifications.ID_SENDING,
            Notifications.sendingNotification(this, "보낼 준비 중", "파일을 확인하는 중", -1, intent?.getStringExtra(EXTRA_JOB_ID)),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
        )
        graph.send.onIdle = {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        val jobId = intent?.getStringExtra(EXTRA_JOB_ID)
        val retry = intent?.getBooleanExtra(EXTRA_RETRY, false) ?: false
        if (jobId == null || !graph.send.hasJob(jobId)) {
            if (!graph.send.isBusy()) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            return START_NOT_STICKY
        }
        if (retry) {
            if (!graph.send.retry(jobId) && !graph.send.isBusy()) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        } else {
            graph.send.start(jobId)
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        graph.send.jobViews.value.keys.forEach { graph.send.cancel(it) }
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    companion object {
        private const val EXTRA_JOB_ID = "jobId"
        private const val EXTRA_RETRY = "retry"

        /** 공유 화면(권한 보유자)에서 호출한다. URI 권한을 서비스로 위임한다. */
        fun start(context: Context, jobId: String, uris: List<Uri>, retry: Boolean = false) {
            val intent = Intent(context, SendService::class.java)
                .putExtra(EXTRA_JOB_ID, jobId)
                .putExtra(EXTRA_RETRY, retry)
            if (uris.isNotEmpty()) {
                val clip = ClipData.newRawUri("", uris[0])
                uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
                intent.clipData = clip
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startForegroundService(intent)
        }
    }
}
