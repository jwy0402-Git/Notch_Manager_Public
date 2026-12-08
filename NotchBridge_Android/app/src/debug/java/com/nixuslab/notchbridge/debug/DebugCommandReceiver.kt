package com.nixuslab.notchbridge.debug

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.client.TransferException
import com.nixuslab.notchbridge.core.protocol.Protocol
import kotlinx.coroutines.launch

/**
 * 디버그 빌드 전용 adb 훅(에뮬레이터·통합 테스트용). 예:
 *   adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.APPROVE [--ez trust true]
 *   adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.REJECT
 *   adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.ANNOUNCE
 *   adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.ADD_PEER --es host 10.0.2.2 --ei port 53317 [--ez trust true]
 *   adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.IDENTITY   (전체 지문을 남김)
 * 결과는 logcat 태그 NB.Debug로 남긴다.
 */
class DebugCommandReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val graph = NotchBridgeApp.graph
        when (intent.action) {
            ACTION_APPROVE, ACTION_REJECT -> {
                val p = graph.receive.pending.value
                if (p == null) {
                    NbLog.w(TAG, "no pending approval")
                    return
                }
                val accept = intent.action == ACTION_APPROVE
                NbLog.i(TAG, "debug ${if (accept) "approve" else "reject"} request ${p.request.requestId.take(8)}")
                graph.receive.resolve(p.request.requestId, accept, intent.getBooleanExtra("trust", false))
            }
            ACTION_IDENTITY -> {
                // 시험용: 이 기기의 전체 지문(공개 정보 — 인증서 SHA-256)을 남긴다.
                graph.identityFlow.value?.let { NbLog.i(TAG, "identity fp=${it.fingerprint}") } ?: NbLog.w(TAG, "identity not ready")
            }
            ACTION_ANNOUNCE -> {
                NbLog.i(TAG, "debug announce")
                graph.discovery.refresh()
            }
            ACTION_ADD_PEER -> {
                val host = intent.getStringExtra("host") ?: return NbLog.w(TAG, "ADD_PEER needs --es host")
                val port = intent.getIntExtra("port", Protocol.DEFAULT_PORT)
                val trust = intent.getBooleanExtra("trust", false)
                val pending = goAsync()
                graph.scope.launch {
                    try {
                        val r = graph.registerManually(host, port)
                        NbLog.i(TAG, "registered ${r.info.alias} at $host:$port fp=${r.observedFingerprint}")
                        if (trust) {
                            graph.trustPeer(r.observedFingerprint, r.info.alias, r.info.deviceModel, r.info.deviceType, host, port)
                            NbLog.i(TAG, "trusted ${r.observedFingerprint.take(8)}")
                        }
                    } catch (e: TransferException) {
                        NbLog.w(TAG, "ADD_PEER failed: ${e.code} ${e.message}")
                    } catch (e: Exception) {
                        NbLog.w(TAG, "ADD_PEER failed: ${e.message}")
                    } finally {
                        pending.finish()
                    }
                }
            }
        }
    }

    companion object {
        const val TAG = "NB.Debug"
        const val ACTION_APPROVE = "com.nixuslab.notchbridge.debug.APPROVE"
        const val ACTION_REJECT = "com.nixuslab.notchbridge.debug.REJECT"
        const val ACTION_ANNOUNCE = "com.nixuslab.notchbridge.debug.ANNOUNCE"
        const val ACTION_ADD_PEER = "com.nixuslab.notchbridge.debug.ADD_PEER"
        const val ACTION_IDENTITY = "com.nixuslab.notchbridge.debug.IDENTITY"
    }
}
