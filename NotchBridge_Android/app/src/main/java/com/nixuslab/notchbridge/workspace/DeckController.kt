package com.nixuslab.notchbridge.workspace

import com.nixuslab.notchbridge.AppGraph
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.deck.DeckAction
import com.nixuslab.notchbridge.core.deck.DeckCatalog
import com.nixuslab.notchbridge.core.deck.DeckLayouts
import com.nixuslab.notchbridge.core.deck.DeckProfile
import com.nixuslab.notchbridge.core.deck.DeckStats
import com.nixuslab.notchbridge.core.deck.DeckWidget
import com.nixuslab.notchbridge.core.store.JsonFileStore
import com.nixuslab.notchbridge.core.workspace.WorkspaceClient
import com.nixuslab.notchbridge.core.workspace.WorkspaceFailure
import com.nixuslab.notchbridge.core.workspace.WorkspaceResult
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Control Deck(v0.1.4 B1) — 호스트 하나의 판을 열고, 동작을 보내고, 상태를 받아 온다.
 * 판의 배치는 이 기기에 저장한다(`deck.json`, 호스트 지문마다 하나). 실행은 호스트가 한다 — 여기서는 요청만 보낸다.
 * 케이블이 있으면 케이블로, 없으면 같은 네트워크로 간다(평소의 주소 찾기 그대로). 화면 흐름과 달리 Deck은 케이블이 아니어도 된다.
 */
class DeckController(private val graph: AppGraph) {
    enum class Phase { IDLE, LOADING, WAITING_FOR_ACCESS, READY, FAILED }

    data class State(
        val phase: Phase = Phase.IDLE,
        val fingerprint: String = "",
        val hostAlias: String = "",
        val platform: String = "",
        val profile: DeckProfile = DeckProfile(),
        val catalog: DeckCatalog? = null,
        val stats: DeckStats? = null,
        /** 실패한 이유(FAILED) 또는 마지막 동작의 결과 한 줄. */
        val message: String? = null,
        /** 지금 보내는 중인 칸. */
        val running: String? = null,
    ) {
        val mac: Boolean get() = platform != "windows"
    }

    val state = MutableStateFlow(State())
    private val store = JsonFileStore(File(graph.app.filesDir, "deck.json"), DeckLayouts.serializer()) { DeckLayouts() }
    private val icons = ConcurrentHashMap<String, ByteArray>()
    private var job: Job? = null

    private suspend fun client() = WorkspaceClient(graph.client(graph.identity()), graph.workspaceHost)

    /** [fingerprint]의 판을 연다. 허용이 없으면 요청하고 호스트의 답을 기다린다. */
    fun open(fingerprint: String, alias: String) {
        close()
        val pin = fingerprint.uppercase()
        state.value = State(Phase.LOADING, pin, alias)
        job = graph.scope.launch {
            val client = client()
            // Windows PC는 들어오는 연결이 막혀 있을 수 있다(회사 방화벽) — PC가 이 기기에 접속해 요청을 받아 가는 길을 쓴다.
            // PC는 파일 확인 주기에 맞춰 붙으므로 잠깐 기다린다. 그 길이 없으면 직접 접속을 시도한다(집 PC).
            val windows = graph.trustStore.get(pin)?.deviceModel?.contains("Windows", ignoreCase = true) == true
            if (windows) {
                var ticks = 0
                while (isActive && !client.pulled(pin) && ticks++ < 40) delay(500)
                if (!client.pulled(pin) && graph.resolveEndpoint(pin) == null) {
                    fail("$alias 이(가) 아직 이 기기에 접속하지 않았습니다. USB 케이블로 이었다면 PC의 NotchBridge › 기기에서 \"USB 직접 연결 설정\"을 해 주세요(USB 테더링을 켜도 됩니다). 케이블이 없으면 PC와 같은 Wi-Fi·핫스팟이어야 합니다. PC의 NotchBridge와 이 기기의 \"받기\"가 켜져 있어야 합니다.")
                    return@launch
                }
            }
            var asked = false
            var waited = 0
            while (isActive) {
                val endpoint = graph.resolveEndpoint(pin)
                if (endpoint == null && !client.pulled(pin)) { fail("$alias 의 주소를 모릅니다. 같은 네트워크에 있거나 케이블로 연결돼 있어야 합니다."); return@launch }
                when (val status = client.status(endpoint, pin)) {
                    is WorkspaceResult.Failed -> { fail(describe(status.reason, alias)); return@launch }
                    is WorkspaceResult.Ok -> {
                        if (status.value.granted) break
                        if (!asked) { asked = true; client.requestAccess(endpoint, pin) }
                        else if (!status.value.pending) { fail("$alias 에서 작업 공간 사용을 허용하지 않았습니다. $alias 의 기기 목록에서 \"작업 공간 허용\"을 켜면 쓸 수 있습니다."); return@launch }
                        state.update { it.copy(phase = Phase.WAITING_FOR_ACCESS) }
                        if (++waited > 120) { fail("$alias 의 답을 기다리다 그만두었습니다."); return@launch }
                        delay(1_500)
                    }
                }
            }
            val endpoint = graph.resolveEndpoint(pin)
            val catalog = when (val result = client.deckCatalog(endpoint, pin)) {
                is WorkspaceResult.Failed -> { fail(describe(result.reason, alias)); return@launch }
                is WorkspaceResult.Ok -> result.value
            }
            val layouts = store.load()
            val profile = layouts.profiles[pin] ?: DeckProfile.default(catalog.platform) { UUID.randomUUID().toString() }.also { store.save(layouts.copy(profiles = layouts.profiles + (pin to it))) }
            state.update { it.copy(phase = Phase.READY, platform = catalog.platform, hostAlias = catalog.hostAlias.ifEmpty { alias }, catalog = catalog, profile = profile, message = null) }
            // 상태 칸이 있을 때만 2초마다 묻는다(판이 열려 있는 동안).
            var misses = 0
            while (isActive) {
                if (state.value.profile.widgets.any { it.stat != null }) {
                    val stats = (client.deckStats(graph.resolveEndpoint(pin), pin) as? WorkspaceResult.Ok)?.value
                    if (stats != null) { misses = 0; state.update { it.copy(stats = stats) } }
                    else if (++misses >= 3) state.update { it.copy(stats = null, message = "${it.hostAlias} 의 상태를 받지 못하고 있습니다.") }
                }
                delay(2_000)
            }
        }
    }

    private fun fail(message: String) {
        NbLog.i(TAG, "deck not opened: $message")
        state.update { it.copy(phase = Phase.FAILED, message = message) }
    }

    private fun describe(reason: WorkspaceFailure, host: String) = when (reason) {
        WorkspaceFailure.UNREACHABLE -> "$host 에 닿지 않습니다. $host 의 NotchBridge가 켜져 있는지, 같은 네트워크·케이블인지 확인해 주세요."
        WorkspaceFailure.UNSUPPORTED -> "$host 의 NotchBridge가 Control Deck을 지원하지 않습니다(v0.1.4 이상 필요)."
        WorkspaceFailure.NOT_ALLOWED -> "$host 에서 이 기기를 신뢰하지 않거나 작업 공간 사용이 허용되지 않았습니다."
        WorkspaceFailure.HOST_FAILED -> "$host 에서 Control Deck을 쓸 수 없습니다."
        else -> "$host 의 답을 이해하지 못했습니다."
    }

    fun close() {
        job?.cancel(); job = null
        state.value = State()
    }

    /** 칸의 동작을 호스트에 보낸다. */
    fun run(widget: DeckWidget) {
        val action = widget.action ?: return
        val now = state.value
        if (now.phase != Phase.READY || now.running != null) return
        state.update { it.copy(running = widget.id, message = null) }
        graph.scope.launch {
            val message = when (val result = client().runDeck(graph.resolveEndpoint(now.fingerprint), now.fingerprint, action)) {
                is WorkspaceResult.Ok -> if (result.value.ok) null else (result.value.message ?: "실행하지 못했습니다.")
                is WorkspaceResult.Failed -> when (result.reason) {
                    WorkspaceFailure.UNSUPPORTED -> if (action.kind == DeckAction.APP) "${now.hostAlias} 에 그 앱이 없습니다." else "${now.hostAlias} 가 이 동작을 지원하지 않습니다."
                    WorkspaceFailure.INVALID -> "${now.hostAlias} 가 이 동작을 읽지 못했습니다."
                    else -> describe(result.reason, now.hostAlias)
                }
            }
            state.update { if (it.fingerprint == now.fingerprint) it.copy(running = null, message = message) else it }
        }
    }

    /** 판을 고치고 저장한다. */
    fun edit(change: (DeckProfile) -> DeckProfile) {
        val now = state.value
        if (now.phase != Phase.READY) return
        val next = change(now.profile)
        state.update { it.copy(profile = next) }
        graph.scope.launch { synchronized(store) { val all = store.load(); store.save(all.copy(profiles = all.profiles + (now.fingerprint to next))) } }
    }

    fun add(label: String, action: DeckAction? = null, stat: String? = null) = edit { it.adding(DeckWidget(UUID.randomUUID().toString(), label, action, stat)) }

    /** 기본 판으로 되돌린다. */
    fun reset() = edit { DeckProfile.default(state.value.platform) { UUID.randomUUID().toString() } }

    /** 앱 아이콘(PNG) — 한 번 받은 것은 다시 받지 않는다. 부르는 쪽은 IO 스레드여야 한다. */
    suspend fun icon(appId: String): ByteArray? {
        val now = state.value
        val key = now.fingerprint + "|" + appId
        icons[key]?.let { return it }
        return client().deckIcon(graph.resolveEndpoint(now.fingerprint), now.fingerprint, appId)?.also { icons[key] = it }
    }

    companion object {
        const val TAG = "NB/Deck"
    }
}
