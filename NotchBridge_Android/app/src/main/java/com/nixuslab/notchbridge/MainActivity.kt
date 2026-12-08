package com.nixuslab.notchbridge

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.receive.ReceiveService
import com.nixuslab.notchbridge.ui.NbApp
import com.nixuslab.notchbridge.ui.theme.NbTheme

/**
 * 앱의 시작 화면(알림의 PendingIntent 대상 — 이름·launchMode를 바꾸지 않는다). 화면 내용은 [NbApp].
 * 주변 탐색은 이 화면이 보이는 동안만(onStart~onStop) 쥔다.
 */
class MainActivity : ComponentActivity() {
    private val graph get() = NotchBridgeApp.graph

    override fun onResume() {
        super.onResume()
        NotchBridgeApp.graph.usb.resumeIfAttached(applicationContext)
        // 앱이 다시 켜진 뒤에도 PC가 가져갈 텍스트가 남아 있으면 이어서 기다린다(v0.1.3 B13).
        NotchBridgeApp.graph.message.resumeQueued()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        handleDebugExtras(intent)
        handleOpenExtra(intent)
        setContent { NbTheme { NbApp() } }
        NbLog.i(NbLog.TAG_APP, "main screen created")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDebugExtras(intent)
        handleOpenExtra(intent)
    }

    /** 알림을 눌러 열었다 — 보일 곳을 화면에 알린다(v0.1.3 B11: 텍스트 도착 알림 → 활동의 텍스트). */
    private fun handleOpenExtra(intent: Intent?) {
        intent?.getStringExtra(com.nixuslab.notchbridge.notify.Notifications.EXTRA_OPEN)?.let { com.nixuslab.notchbridge.ui.NavRequests.open.value = it }
    }

    /** 디버그 빌드 전용: `adb shell am start -n com.nixuslab.notchbridge/.MainActivity --ez nb_debug_start_receiving true` */
    private fun handleDebugExtras(intent: Intent?) {
        if (BuildConfig.DEBUG && intent?.getBooleanExtra(EXTRA_DEBUG_START_RECEIVING, false) == true) {
            NbLog.i(NbLog.TAG_APP, "debug: starting receiving from intent extra")
            ReceiveService.start(this)
        }
    }

    override fun onStart() {
        super.onStart()
        graph.discovery.acquire()
        // 앱을 켠다 = 신뢰한 기기에서 받는다(v0.1.4 B2 수리 — 사용자 결정). 이미 켜져 있으면 아무 일도 없다.
        ReceiveService.start(this)
    }

    override fun onStop() {
        graph.discovery.release()
        super.onStop()
    }

    companion object {
        const val EXTRA_DEBUG_START_RECEIVING = "nb_debug_start_receiving"
    }
}
