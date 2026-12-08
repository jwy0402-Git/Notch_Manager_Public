package com.nixuslab.notchbridge.workspace

import android.view.Surface
import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.display.DisplayInput
import com.nixuslab.notchbridge.core.display.DisplayMessages
import com.nixuslab.notchbridge.core.display.DisplayOffer
import com.nixuslab.notchbridge.core.display.DisplayParser
import com.nixuslab.notchbridge.core.display.DisplayRequest
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.usb.UsbServiceOpen
import com.nixuslab.notchbridge.core.display.DisplayLink
import com.nixuslab.notchbridge.core.display.UsbDisplayLink
import com.nixuslab.notchbridge.core.display.SocketDisplayLink
import com.nixuslab.notchbridge.core.workspace.WorkspacePaths
import com.nixuslab.notchbridge.core.workspace.WorkspaceClient
import com.nixuslab.notchbridge.core.workspace.WorkspaceFailure
import com.nixuslab.notchbridge.core.workspace.WorkspaceResult
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Connected Workspace(v0.1.4 B1) — 케이블로 이어진 Mac·PC에 확장 화면을 요청하고 받는다.
 *
 * 순서: 케이블(USB 통로) 확인 → 호스트의 작업 공간 상태(mTLS) → 허용이 없으면 요청하고 호스트의 답을 기다린다
 * → 화면 요청(호스트가 가상 디스플레이를 만든다) → 응답의 토큰으로 USB 서비스 흐름 "display"를 연다 → 영상을 받아 그린다.
 * 화면은 케이블로만 간다 — 케이블이 없으면 다른 길로 돌리지 않고 멈춘다.
 */
class WorkspaceController(private val graph: AppGraph) {
    sealed interface DisplayState {
        data object Idle : DisplayState
        data class Connecting(val message: String) : DisplayState
        /** 호스트에서 허용을 눌러야 한다. */
        data class WaitingForAccess(val hostAlias: String) : DisplayState
        data class Streaming(val offer: DisplayOffer, val hostAlias: String) : DisplayState
        data class Failed(val message: String) : DisplayState
    }

    val display = MutableStateFlow<DisplayState>(DisplayState.Idle)

    private val lock = Any()
    private var job: Job? = null
    private var stream: DisplayLink? = null
    private var offer: DisplayOffer? = null
    private var surface: Surface? = null
    private var decoder: DisplayDecoder? = null
    private var host: Pair<Endpoint?, String>? = null
    /** 지금(또는 마지막으로) 화면을 요청한 PC — null이면 케이블로 이어진 호스트. */
    @Volatile var pcFingerprint: String? = null
        private set

    /**
     * 화면 요청을 시작한다(이미 진행 중이면 그대로 둔다).
     * [pc]: 신뢰한 Windows PC의 지문 — 그 PC가 이 기기에 접속해 화면을 보낸다(네트워크). null이면 케이블로 이어진 호스트(Mac).
     */
    fun startDisplay(request: DisplayRequest, pc: String? = null, host: String? = null) {
        synchronized(lock) {
            if (job?.isActive == true || stream != null) return
            pcFingerprint = pc
            display.value = DisplayState.Connecting("연결 확인 중…")
            job = graph.scope.launch {
                when {
                    pc != null -> runPc(request, pc.uppercase())
                    // 그 호스트에 케이블로도 이어져 있으면 케이블이 먼저다.
                    host != null && graph.usb.link.value?.takeIf { it.services }?.fingerprint?.uppercase() != host.uppercase() -> runHost(request, host.uppercase())
                    else -> run(request)
                }
            }
        }
    }

    /**
     * 같은 네트워크의 Mac(v0.1.4 B2): 요청은 평소처럼 Mac의 서버로 가고, 화면 흐름은 이 기기가 Mac의 서버에 여는 연결(Upgrade)로 온다.
     * 메시지는 케이블과 같다. 원격(외부망)으로는 열지 않는다 — Mac이 사설 주소에서 온 요청만 받는다.
     */
    private suspend fun runHost(request: DisplayRequest, pin: String) {
        val alias = graph.trustStore.get(pin)?.alias ?: "Mac"
        if (graph.trustStore.get(pin) == null) { fail("$alias 을(를) 아직 신뢰하지 않았습니다."); return }
        val endpoint = graph.resolveEndpoint(pin)
        if (endpoint == null) { fail("$alias 의 주소를 모릅니다. 같은 Wi-Fi·핫스팟에 있고 $alias 의 NotchBridge가 켜져 있어야 합니다."); return }
        val client = WorkspaceClient(graph.client(graph.identity()))
        var asked = false
        var waited = 0
        while (true) {
            if (!kotlinx.coroutines.currentCoroutineContext().isActive) return
            when (val status = client.status(endpoint, pin)) {
                is WorkspaceResult.Failed -> { fail(message(status.reason, alias)); return }
                is WorkspaceResult.Ok -> {
                    val s = status.value
                    if (!s.display) { fail("$alias 에서 확장 화면을 만들 수 없습니다."); return }
                    if (!s.displayNetwork) { fail("$alias 의 NotchBridge는 케이블로만 화면을 보냅니다. $alias 의 앱을 v0.1.4 Build 2 이상으로 업데이트하거나 USB 케이블로 연결해 주세요."); return }
                    if (request.mode == DisplayRequest.MODE_MIRROR && !s.displayMirror) { fail("$alias 의 NotchBridge가 화면 복제를 지원하지 않습니다(v0.1.4 Build 2 이상 필요)."); return }
                    if (s.granted) break
                    if (!asked) {
                        asked = true
                        client.requestAccess(endpoint, pin)
                    } else if (!s.pending) {
                        fail("$alias 에서 작업 공간 사용을 허용하지 않았습니다. $alias 의 기기 목록에서 \"작업 공간 허용\"을 켜면 쓸 수 있습니다."); return
                    }
                    display.value = DisplayState.WaitingForAccess(s.hostAlias.ifEmpty { alias })
                    if (++waited > 120) { fail("$alias 의 답을 기다리다 그만두었습니다."); return }
                    delay(1_500)
                }
            }
        }
        display.value = DisplayState.Connecting("화면을 준비하는 중…")
        val granted = when (val result = client.startDisplay(endpoint, pin, request)) {
            is WorkspaceResult.Failed -> { fail(message(result.reason, alias)); return }
            is WorkspaceResult.Ok -> result.value
        }
        val opened = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            graph.client(graph.identity()).upgrade(endpoint, pin, WorkspacePaths.DISPLAY_STREAM + "?token=" + granted.token.orEmpty(), SocketDisplayLink.UPGRADE)
        }
        if (opened == null) { fail("$alias 에 화면 연결을 열지 못했습니다. 네트워크를 확인하고 다시 시도해 주세요."); return }
        opened.configure(SocketDisplayLink.IDLE_TIMEOUT_MS)
        val link = SocketDisplayLink(opened.input, opened.output) { opened.close() }
        attach(link, granted, endpoint to pin, alias)
        link.arm()
        Thread({ link.run() }, "nb-display-rx").apply { isDaemon = true }.start()
    }

    /** Windows PC: 요청은 PC가 받아 가는 대기열로 가고, 화면 흐름은 PC가 이 기기의 서버에 여는 연결로 온다. */
    private suspend fun runPc(request: DisplayRequest, pin: String) {
        val alias = graph.trustStore.get(pin)?.alias ?: "PC"
        if (graph.trustStore.get(pin) == null) { fail("$alias 을(를) 아직 신뢰하지 않았습니다."); return }
        val client = WorkspaceClient(graph.client(graph.identity()), graph.workspaceHost)
        var ticks = 0
        while (kotlinx.coroutines.currentCoroutineContext().isActive && !client.pulled(pin) && ticks++ < 40) delay(500)
        if (!client.pulled(pin)) {
            fail("$alias 이(가) 아직 이 기기에 접속하지 않았습니다. USB 케이블로 이었다면 PC의 NotchBridge › 기기에서 \"USB 직접 연결 설정\"을 해 주세요(USB 테더링을 켜도 됩니다). 케이블이 없으면 PC와 같은 Wi-Fi·핫스팟이어야 합니다. PC의 NotchBridge와 이 기기의 \"받기\"가 켜져 있어야 합니다.")
            return
        }
        var asked = false
        var waited = 0
        while (true) {
            if (!kotlinx.coroutines.currentCoroutineContext().isActive) return
            when (val status = client.status(null, pin)) {
                is WorkspaceResult.Failed -> { fail(message(status.reason, alias)); return }
                is WorkspaceResult.Ok -> {
                    val s = status.value
                    if (!s.display) { fail("$alias 의 NotchBridge가 화면 공유를 지원하지 않습니다(v0.1.4 이상 필요)."); return }
                    if (s.granted) break
                    if (!asked) {
                        asked = true
                        client.requestAccess(null, pin)
                    } else if (!s.pending) {
                        fail("$alias 에서 작업 공간 사용을 허용하지 않았습니다. $alias 의 기기 화면에서 \"작업 공간 허용\"을 켜면 쓸 수 있습니다."); return
                    }
                    display.value = DisplayState.WaitingForAccess(s.hostAlias.ifEmpty { alias })
                    if (++waited > 120) { fail("$alias 의 답을 기다리다 그만두었습니다."); return }
                    delay(1_500)
                }
            }
        }
        display.value = DisplayState.Connecting("PC 화면을 준비하는 중…")
        val granted = when (val result = client.startDisplay(null, pin, request)) {
            is WorkspaceResult.Failed -> { fail(message(result.reason, alias)); return }
            is WorkspaceResult.Ok -> result.value
        }
        val opened = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { graph.displayInbound.expect(pin, granted.token.orEmpty(), 15_000) }
        if (opened == null) { fail("$alias 이(가) 화면 연결을 열지 못했습니다. 네트워크를 확인하고 다시 시도해 주세요."); return }
        attach(opened, granted, null to pin, alias)
        opened.arm()
    }

    private suspend fun run(request: DisplayRequest) {
        val link = graph.usb.link.value
        if (link == null) { fail("케이블로 이어진 Mac·PC가 없습니다. USB 케이블을 연결하고 Mac·PC의 NotchBridge를 켜 주세요."); return }
        if (!link.services) { fail("${link.alias}의 NotchBridge가 확장 화면을 지원하지 않습니다. Mac·PC 앱을 v0.1.4 이상으로 업데이트해 주세요."); return }
        if (graph.trustStore.get(link.fingerprint) == null) { fail("${link.alias}을(를) 아직 신뢰하지 않았습니다. 기기 탭에서 코드를 확인하고 신뢰해 주세요."); return }
        val endpoint = Endpoint("127.0.0.1", link.doorPort)
        val client = WorkspaceClient(graph.client(graph.identity()))
        var asked = false
        var waited = 0
        while (true) {
            if (!kotlinx.coroutines.currentCoroutineContext().isActive) return
            when (val status = client.status(endpoint, link.fingerprint)) {
                is WorkspaceResult.Failed -> { fail(message(status.reason, link.alias)); return }
                is WorkspaceResult.Ok -> {
                    val s = status.value
                    if (!s.display) { fail("${link.alias}에서 확장 화면을 만들 수 없습니다."); return }
                    if (request.mode == DisplayRequest.MODE_MIRROR && !s.displayMirror) { fail("${link.alias}의 NotchBridge가 화면 복제를 지원하지 않습니다(v0.1.4 Build 2 이상 필요)."); return }
                    if (s.granted) break
                    if (!asked) {
                        asked = true
                        client.requestAccess(endpoint, link.fingerprint)
                    } else if (!s.pending) {
                        fail("${link.alias}에서 작업 공간 사용을 허용하지 않았습니다. ${link.alias}의 기기 목록에서 \"작업 공간 허용\"을 켜면 쓸 수 있습니다."); return
                    }
                    display.value = DisplayState.WaitingForAccess(s.hostAlias.ifEmpty { link.alias })
                    if (++waited > 120) { fail("${link.alias}의 답을 기다리다 그만두었습니다."); return }
                    delay(1_500)
                }
            }
        }
        display.value = DisplayState.Connecting("확장 화면을 준비하는 중…")
        val granted = when (val result = client.startDisplay(endpoint, link.fingerprint, request)) {
            is WorkspaceResult.Failed -> { fail(message(result.reason, link.alias)); return }
            is WorkspaceResult.Ok -> result.value
        }
        val opened = graph.usb.openService(UsbServiceOpen(DisplayMessages.SERVICE, granted.token))
        if (opened == null) { fail("케이블 연결이 끊겼습니다."); return }
        attach(UsbDisplayLink(opened), granted, endpoint to link.fingerprint, link.alias)
    }

    /** 열린 길에 받는 쪽을 걸고 그리기 시작한다. */
    private fun attach(opened: DisplayLink, granted: DisplayOffer, target: Pair<Endpoint?, String>, alias: String) {
        val parser = DisplayParser()
        opened.onData = { data ->
            try {
                parser.append(data) { message ->
                    when (message.type) {
                        DisplayMessages.VIDEO -> synchronized(lock) { decoder }?.submit(message.payload)
                        DisplayMessages.BYE -> {
                            val reason = runCatching { NbJson.parseToJsonElement(String(message.payload, Charsets.UTF_8)).jsonObject["reason"]?.jsonPrimitive?.content }.getOrNull()
                            ended(opened, reason?.takeIf { it.isNotBlank() && it != "stopped" } ?: "$alias 에서 화면을 끝냈습니다.")
                        }
                        else -> Unit
                    }
                }
            } catch (e: java.io.IOException) {
                NbLog.w(TAG, "display stream broken: ${e.message}")
                opened.close()
            }
        }
        opened.onClosed = { ended(opened, "화면 연결이 끊겼습니다.") }
        synchronized(lock) {
            stream = opened
            offer = granted.copy(token = null)
            host = target
            surface?.let { attachDecoder(it) }
        }
        display.value = DisplayState.Streaming(granted.copy(token = null), alias)
        NbLog.i(TAG, "display stream open ${granted.width}x${granted.height}@${granted.fps} ${granted.codec}")
    }

    private fun message(reason: WorkspaceFailure, host: String) = when (reason) {
        WorkspaceFailure.UNREACHABLE -> "$host 에 닿지 않습니다. 케이블과 $host 의 NotchBridge를 확인해 주세요."
        WorkspaceFailure.UNSUPPORTED -> "$host 의 NotchBridge가 작업 공간을 지원하지 않습니다(v0.1.4 이상 필요)."
        WorkspaceFailure.NOT_ALLOWED -> "$host 에서 이 기기의 작업 공간 사용이 허용되지 않았습니다."
        WorkspaceFailure.CONFLICT -> "$host 의 화면을 지금 쓸 수 없습니다(케이블·같은 네트워크 연결이 아니거나 다른 기기가 쓰는 중)."
        WorkspaceFailure.HOST_FAILED -> if (pcFingerprint != null) "$host 에서 화면을 보낼 수 없습니다. \"확장\"은 $host 의 NotchBridge 설정 › \"태블릿을 확장 모니터로\"에서 드라이버를 설치하고 Windows 디스플레이 설정에서 그 모니터를 \"확장\"으로 켜 두어야 합니다. 아니면 \"복제\"를 써 주세요."
            else "$host 에서 확장 화면을 만들지 못했습니다. $host 의 화면 기록 권한을 확인해 주세요."
        WorkspaceFailure.INVALID -> "$host 의 답을 이해하지 못했습니다."
    }

    private fun fail(message: String) {
        NbLog.i(TAG, "display not started: $message")
        display.value = DisplayState.Failed(message)
    }

    /** 흐름이 끝났다(호스트가 끝냈거나 케이블이 빠졌다). */
    private fun ended(which: DisplayLink, message: String) {
        synchronized(lock) {
            if (stream !== which) return
            stream = null
            decoder?.release(); decoder = null
            offer = null
        }
        display.value = DisplayState.Failed(message)
    }

    /** 그릴 화면이 준비됐다(없어졌다). */
    fun setSurface(next: Surface?) {
        synchronized(lock) {
            decoder?.release(); decoder = null
            surface = next
            if (next != null && stream != null) attachDecoder(next)
        }
    }

    /** 잠금 안에서 부른다. */
    private fun attachDecoder(target: Surface) {
        val current = offer ?: return
        val out = stream ?: return
        decoder = try {
            DisplayDecoder(current, target, requestKeyframe = { out.send(DisplayMessages.encode(DisplayMessages.KEYFRAME)) }, onFailed = { reason ->
                NbLog.w(TAG, "decoder failed: $reason")
                // 디코더를 새로 만들어 이어 간다.
                synchronized(lock) { if (surface === target && stream === out) { decoder?.release(); decoder = null; attachDecoder(target) } }
            })
        } catch (e: Exception) {
            NbLog.w(TAG, "decoder not created", e)
            null
        }
    }

    /** 입력 하나를 보낸다(화면 흐름이 없으면 버린다). */
    fun sendInput(input: DisplayInput) {
        synchronized(lock) { stream }?.send(input.message())
    }

    /** 그린·버린 프레임 수(누적). */
    fun counters(): Pair<Int, Int> = synchronized(lock) { decoder }?.let { it.rendered.get() to it.dropped.get() } ?: (0 to 0)

    /**
     * 화면 받기를 멈춘다. [keepHostDisplay]=true면 흐름만 닫는다 — 호스트는 가상 디스플레이를 잠시 남겨 두므로
     * 곧 다시 열면 창 배치가 그대로다(앱 전환·모드 전환). false면 호스트의 디스플레이까지 없앤다(사용자가 끝냈다).
     */
    fun stopDisplay(keepHostDisplay: Boolean) {
        val (ending, target) = synchronized(lock) {
            job?.cancel(); job = null
            val s = stream; stream = null
            decoder?.release(); decoder = null
            offer = null
            val h = host; if (!keepHostDisplay) host = null
            s to h
        }
        ending?.close()
        display.value = DisplayState.Idle
        if (!keepHostDisplay && target != null) {
            graph.scope.launch { runCatching { WorkspaceClient(graph.client(graph.identity()), graph.workspaceHost).stopDisplay(target.first, target.second) } }
        }
    }

    companion object {
        const val TAG = "NB/Workspace"
    }
}
