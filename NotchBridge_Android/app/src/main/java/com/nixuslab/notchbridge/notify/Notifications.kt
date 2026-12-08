package com.nixuslab.notchbridge.notify

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import com.nixuslab.notchbridge.MainActivity
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.R
import com.nixuslab.notchbridge.core.server.IncomingRequest
import com.nixuslab.notchbridge.core.server.ReceiveSnapshot
import com.nixuslab.notchbridge.core.server.SessionEndReason
import com.nixuslab.notchbridge.core.transfer.TransferState
import com.nixuslab.notchbridge.receive.ReceiveController
import com.nixuslab.notchbridge.receive.ReceiveService
import com.nixuslab.notchbridge.ui.Format

object Notifications {
    const val CH_RECEIVING = "receiving"
    const val CH_REQUESTS = "requests"
    const val CH_RESULTS = "results"
    const val CH_SENDING = "sending"

    const val ID_RECEIVING = 1001
    const val ID_APPROVAL = 1002
    const val ID_RESULT = 1003
    const val ID_SENDING = 1004
    const val ID_SEND_RESULT = 1005
    const val ID_TIME_LIMIT = 1006
    const val ID_MESSAGE = 1007
    const val ID_USB_LINK = 1008
    const val ID_OUTBOX = 1009
    /** 알림을 눌러 앱을 열 때 보일 탭(MainActivity가 읽는다). */
    const val EXTRA_OPEN = "nb_open"
    const val OPEN_MESSAGES = "messages"
    private const val MAX_RESULT_URIS = 50

    fun ensureChannels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannels(
            listOf(
                NotificationChannel(CH_RECEIVING, "수신 대기", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "수신이 켜져 있는 동안 표시되는 상태 알림"
                },
                NotificationChannel(CH_REQUESTS, "수신 요청", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "다른 기기가 파일을 보내려 할 때 수락/거절을 묻는 알림"
                },
                NotificationChannel(CH_RESULTS, "전송 결과", NotificationManager.IMPORTANCE_DEFAULT),
                NotificationChannel(CH_SENDING, "보내기 진행", NotificationManager.IMPORTANCE_LOW),
            ),
        )
    }

    fun canPost(context: Context): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    private fun nm(context: Context) = context.getSystemService(NotificationManager::class.java)

    private fun openAppIntent(context: Context, requestCode: Int = 0, open: String? = null): PendingIntent =
        PendingIntent.getActivity(
            context, requestCode,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP).apply {
                if (open != null) putExtra(EXTRA_OPEN, open)
            },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    /** 텍스트 도착 알림에 보일 글 — 보낸 기기와 크기만(본문은 싣지 않는다: 잠금 화면·화면 공유에 원문이 보이지 않게). */
    fun messageText(peer: String, bytes: Long): String = "${peer}에서 받음 · ${com.nixuslab.notchbridge.ui.Format.bytes(bytes)} — 눌러서 내용 보기"

    /** 텍스트를 받았다(v0.1.3 B11). 누르면 활동의 텍스트 목록이 열린다. */
    fun showMessage(context: Context, peer: String, bytes: Long) {
        if (!canPost(context)) return
        val n = Notification.Builder(context, CH_RESULTS)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle("텍스트를 받았습니다")
            .setContentText(messageText(peer, bytes))
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(context, 70, OPEN_MESSAGES))
            .build()
        nm(context).notify(ID_MESSAGE, n)
    }

    private fun actionIntent(context: Context, action: String, requestCode: Int, extras: Intent.() -> Unit = {}): PendingIntent =
        PendingIntent.getBroadcast(
            context, requestCode,
            Intent(context, NotificationActionReceiver::class.java).setAction(action).apply(extras),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    // ---------- 수신 대기(FGS) ----------

    fun receivingNotification(context: Context, state: ReceiveController.State, session: ReceiveSnapshot?): Notification {
        val b = Notification.Builder(context, CH_RECEIVING)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAppIntent(context))
            .setCategory(Notification.CATEGORY_SERVICE)
        if (session != null) {
            val total = session.totalBytes.coerceAtLeast(1)
            val pct = ((session.receivedBytes * 100) / total).toInt().coerceIn(0, 100)
            b.setContentTitle("${session.senderAlias}에서 받는 중")
                .setContentText("${session.files.size}개 · ${Format.bytes(session.receivedBytes)} / ${Format.bytes(session.totalBytes)}")
                .setProgress(100, pct, false)
                .addAction(Notification.Action.Builder(null, "취소", actionIntent(context, NotificationActionReceiver.ACTION_CANCEL_RECEIVE, 11)).build())
        } else {
            val text = when (state) {
                is ReceiveController.State.On -> "포트 ${state.port}에서 수신 대기 중" + if (state.portConflict) " (53317 사용 중)" else ""
                is ReceiveController.State.Failed -> "수신을 시작하지 못했습니다"
                else -> "수신 준비 중"
            }
            b.setContentTitle("NotchBridge 켜짐 — 신뢰한 기기에서 받습니다").setContentText(text)
        }
        // 끄는 버튼은 없다(v0.1.4 B2 수리 — 사용자 결정): 앱이 켜져 있는 동안 받는다. 최근 앱 목록에서 앱을 닫으면 끝난다.
        return b.build()
    }

    fun updateReceiving(context: Context, state: ReceiveController.State, session: ReceiveSnapshot?) {
        if (!canPost(context)) return
        nm(context).notify(ID_RECEIVING, receivingNotification(context, state, session))
    }

    // ---------- 승인 요청 ----------

    fun showApproval(context: Context, request: IncomingRequest) {
        if (!canPost(context)) return
        val trustText = when {
            request.fingerprintMismatch -> "⚠ 지문 불일치"
            request.trust == com.nixuslab.notchbridge.core.server.TrustLevel.TRUSTED -> "신뢰한 기기"
            else -> "처음 보는 기기"
        }
        val builder = Notification.Builder(context, CH_REQUESTS)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle("${request.senderAlias}이(가) " + if (request.folders.isNotEmpty()) "폴더를 보내려 합니다" else "파일을 보내려 합니다")
            .setContentText(
                (request.folders.singleOrNull()?.takeIf { request.looseFiles.isEmpty() }?.let { Format.folder(it.root, it.fileCount, it.totalBytes) }
                    ?: "${request.fileCount}개 · ${Format.bytes(request.totalBytes)}") +
                    " · 코드 ${Format.shortCode(request.fingerprint)} · $trustText",
            )
            .setStyle(
                Notification.BigTextStyle().bigText(
                    "${request.fileCount}개 · ${Format.bytes(request.totalBytes)}\n" +
                        Format.requestLines(request).joinToString("\n") +
                        "\n기기 코드 ${Format.shortCode(request.fingerprint)} · $trustText",
                ),
            )
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setTimeoutAfter(60_000)
            .setContentIntent(openAppIntent(context, 20))
        // 처음 보는 기기는 앱에서 코드를 확인하고 신뢰해야 받는다(v0.1.3 B3) — 알림에는 신뢰한 기기만 "수락"을 둔다.
        if (request.trust == com.nixuslab.notchbridge.core.server.TrustLevel.TRUSTED) {
            builder.addAction(
                Notification.Action.Builder(
                    null, "수락",
                    actionIntent(context, NotificationActionReceiver.ACTION_APPROVE, 21) {
                        putExtra(NotificationActionReceiver.EXTRA_REQUEST_ID, request.requestId)
                    },
                ).build(),
            )
        }
        val n = builder
            .addAction(
                Notification.Action.Builder(
                    null, "거절",
                    actionIntent(context, NotificationActionReceiver.ACTION_REJECT, 22) {
                        putExtra(NotificationActionReceiver.EXTRA_REQUEST_ID, request.requestId)
                    },
                ).build(),
            )
            .build()
        nm(context).notify(ID_APPROVAL, n)
    }

    fun cancelApproval(context: Context) = nm(context).cancel(ID_APPROVAL)

    // ---------- 결과 ----------

    fun showReceiveResult(context: Context, snapshot: ReceiveSnapshot, reason: SessionEndReason) {
        if (!canPost(context)) return
        val done = snapshot.files.filter { it.status.state == TransferState.COMPLETED && it.location != null }
        val failed = snapshot.files.size - done.size
        val folderRoots = done.mapNotNull { it.relativePath?.substringBefore('/') }.distinct()
        val title = when {
            done.isNotEmpty() && failed == 0 && folderRoots.size == 1 && done.all { it.relativePath != null } ->
                "${snapshot.senderAlias}에서 폴더 ${folderRoots[0]} 받음 · 파일 ${done.size}개"
            done.isNotEmpty() && failed == 0 -> "${snapshot.senderAlias}에서 ${done.size}개 받음"
            done.isNotEmpty() -> "${done.size}개 받음 · ${failed}개 실패"
            reason == SessionEndReason.CANCELLED_BY_SENDER -> "보낸 쪽이 전송을 취소했습니다"
            reason == SessionEndReason.CANCELLED_BY_RECEIVER || reason == SessionEndReason.SERVER_STOPPED -> "수신을 취소했습니다"
            reason == SessionEndReason.IDLE_TIMEOUT -> "전송이 중단되었습니다"
            else -> "받지 못했습니다"
        }
        val b = Notification.Builder(context, CH_RESULTS)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle(title)
            .setContentText(done.take(3).joinToString(", ") { it.fileName }.ifEmpty { "자세한 내용은 앱의 전송 기록을 확인하세요" })
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(context, 30))
        // 폴더·많은 파일은 열기·공유 버튼을 두지 않는다(수천 개 URI는 알림 Intent 크기 한도를 넘는다) — 앱의 전송 기록에서 본다.
        if (done.isNotEmpty() && done.size <= MAX_RESULT_URIS && folderRoots.isEmpty()) {
            val uris = done.map { Uri.parse(it.location) }
            if (uris.size == 1) {
                val mime = context.contentResolver.getType(uris[0]) ?: "*/*"
                val view = Intent(Intent.ACTION_VIEW).setDataAndType(uris[0], mime)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                b.addAction(
                    Notification.Action.Builder(
                        null, "열기",
                        PendingIntent.getActivity(context, 31, Intent.createChooser(view, "열기"), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT),
                    ).build(),
                )
            }
            b.addAction(
                Notification.Action.Builder(
                    null, "공유",
                    PendingIntent.getActivity(context, 32, Intent.createChooser(shareIntent(uris), "공유"), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT),
                ).build(),
            )
        }
        nm(context).notify(ID_RESULT, b.build())
    }

    fun shareIntent(uris: List<Uri>): Intent {
        val i = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uris[0])
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
        }
        val clip = ClipData.newRawUri("", uris[0])
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        return i.setType("*/*").also { it.clipData = clip }.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    fun showTimeLimit(context: Context) {
        if (!canPost(context)) return
        val n = Notification.Builder(context, CH_RESULTS)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle("수신이 꺼졌습니다")
            .setContentText("Android의 백그라운드 실행 시간 한도(하루 6시간)에 닿았습니다. 앱을 열면 다시 받습니다.")
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(context, 40))
            .build()
        nm(context).notify(ID_TIME_LIMIT, n)
    }

    // ---------- 보내기 ----------

    /** PC가 가져갈 텍스트를 기다리는 동안의 진행 알림(v0.1.3 B13) — 본문은 쓰지 않는다. */
    fun outboxNotification(context: Context): Notification =
        Notification.Builder(context, CH_SENDING)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle("텍스트 보내는 중")
            .setContentText("PC가 가져가면 닫힙니다 — 앱을 닫아도 기다립니다")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setContentIntent(openAppIntent(context, 52))
            .build()

    fun sendingNotification(context: Context, title: String, text: String, progress: Int?, jobId: String?): Notification {
        val b = Notification.Builder(context, CH_SENDING)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setContentIntent(openAppIntent(context, 50))
        if (progress != null) b.setProgress(100, progress, progress < 0)
        if (jobId != null) {
            b.addAction(
                Notification.Action.Builder(
                    null, "취소",
                    actionIntent(context, NotificationActionReceiver.ACTION_CANCEL_SEND, 51) {
                        putExtra(NotificationActionReceiver.EXTRA_JOB_ID, jobId)
                    },
                ).build(),
            )
        }
        return b.build()
    }

    fun updateSending(context: Context, n: Notification) {
        if (!canPost(context)) return
        nm(context).notify(ID_SENDING, n)
    }

    fun showSendResult(context: Context, title: String, text: String) {
        if (!canPost(context)) return
        val n = Notification.Builder(context, CH_RESULTS)
            .setSmallIcon(R.drawable.ic_stat_notchbridge)
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(context, 60))
            .build()
        nm(context).notify(ID_SEND_RESULT, n)
    }
}

/** 알림 버튼 처리(내보내지 않음). */
class NotificationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val graph = NotchBridgeApp.graph
        when (intent.action) {
            ACTION_APPROVE -> intent.getStringExtra(EXTRA_REQUEST_ID)?.let { graph.receive.resolve(it, accept = true, trustSender = false) }
            ACTION_REJECT -> intent.getStringExtra(EXTRA_REQUEST_ID)?.let { graph.receive.resolve(it, accept = false, trustSender = false) }
            ACTION_CANCEL_RECEIVE -> graph.receive.cancelActiveSession()
            ACTION_STOP_RECEIVING -> ReceiveService.stop(context)
            ACTION_CANCEL_SEND -> intent.getStringExtra(EXTRA_JOB_ID)?.let { graph.send.cancel(it) }
        }
    }

    companion object {
        const val ACTION_APPROVE = "com.nixuslab.notchbridge.action.APPROVE"
        const val ACTION_REJECT = "com.nixuslab.notchbridge.action.REJECT"
        const val ACTION_CANCEL_RECEIVE = "com.nixuslab.notchbridge.action.CANCEL_RECEIVE"
        const val ACTION_STOP_RECEIVING = "com.nixuslab.notchbridge.action.STOP_RECEIVING_FROM_NOTIFICATION"
        const val ACTION_CANCEL_SEND = "com.nixuslab.notchbridge.action.CANCEL_SEND"
        const val EXTRA_REQUEST_ID = "requestId"
        const val EXTRA_JOB_ID = "jobId"
    }
}
