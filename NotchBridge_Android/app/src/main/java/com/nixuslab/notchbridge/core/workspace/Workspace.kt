package com.nixuslab.notchbridge.core.workspace

import com.nixuslab.notchbridge.core.client.Endpoint
import com.nixuslab.notchbridge.core.client.LocalSendClient
import com.nixuslab.notchbridge.core.deck.DeckAction
import com.nixuslab.notchbridge.core.deck.DeckCatalog
import com.nixuslab.notchbridge.core.deck.DeckPaths
import com.nixuslab.notchbridge.core.deck.DeckRunResult
import com.nixuslab.notchbridge.core.deck.DeckStats
import com.nixuslab.notchbridge.core.display.DisplayOffer
import com.nixuslab.notchbridge.core.display.DisplayRequest
import com.nixuslab.notchbridge.core.protocol.NbJson
import kotlinx.serialization.Serializable

/**
 * Connected Workspace(v0.1.4 B1) — 이 기기가 Mac·PC의 확장 화면·제어·파일 선반을 쓰는 길.
 * 모든 요청은 평소의 mTLS(신뢰 지문 고정) 위에서 간다. 호스트는 신뢰와 별개로 기기마다 "작업 공간 허용"을 둔다:
 * 허용이 없으면 상태 조회와 허용 요청만 되고, 허용은 호스트에서 사용자가 켠다.
 */
object WorkspacePaths {
    const val BASE = "/api/notchbridge/v1/workspace"
    const val ACCESS = "$BASE/access"
    const val DISPLAY = "$BASE/display"
    /** 같은 네트워크의 화면 흐름(v0.1.4 B2): `POST …?token=…`, `Upgrade: nb-display` — 호스트(Mac)의 서버에 이 기기가 연다. */
    const val DISPLAY_STREAM = "$DISPLAY/stream"
    const val VERSION = 1
}

/** `GET …/workspace` — 이 기기가 지금 그 호스트에서 무엇을 할 수 있는가. 빠진 값은 "안 됨"으로 읽는다. */
@Serializable
data class WorkspaceStatus(
    val version: Int = 0,
    val platform: String = "",
    val hostAlias: String = "",
    val granted: Boolean = false,
    val pending: Boolean = false,
    /** 이 요청이 케이블(USB 통로)로 갔다 — 화면은 이때만 열 수 있다. */
    val usb: Boolean = false,
    /** 이 요청이 간 길로 화면을 열 수 있다 — 같은 네트워크(v0.1.4 B2). 없으면 케이블만. */
    val displayNetwork: Boolean = false,
    /** 호스트가 주 화면 비추기를 안다(v0.1.4 B2). */
    val displayMirror: Boolean = false,
    val display: Boolean = false,
    val displayActive: Boolean = false,
    val deck: Boolean = false,
)

/** 호스트의 답: 성공 값이거나, 사용자에게 보일 수 있게 분류한 실패. */
sealed class WorkspaceResult<out T> {
    data class Ok<T>(val value: T) : WorkspaceResult<T>()
    data class Failed(val reason: WorkspaceFailure) : WorkspaceResult<Nothing>()
}

enum class WorkspaceFailure {
    /** 닿지 않는다(케이블·호스트 앱). */
    UNREACHABLE,
    /** 호스트가 작업 공간을 모른다(v0.1.3 이하). */
    UNSUPPORTED,
    /** 신뢰가 없거나 해제됐다, 또는 작업 공간 허용이 없다. */
    NOT_ALLOWED,
    /** 케이블이 아닌 길로 요청했거나 다른 기기가 화면을 쓰는 중이다. */
    CONFLICT,
    /** 호스트가 화면을 만들지 못했다(권한·시스템). */
    HOST_FAILED,
    INVALID,
}

/**
 * 호스트에 요청을 보낸다. 그 PC가 이 기기에서 요청을 받아 가고 있으면([hostQueue]) 그 길로, 아니면 직접 접속한다(Mac·들어오는 연결이 열린 PC).
 * 직접 갈 주소가 없고 받아 가는 PC도 없으면 "닿지 않음"이다.
 */
class WorkspaceClient(private val client: LocalSendClient, private val hostQueue: WorkspaceHostQueue? = null) {
    /** 그 호스트가 지금 요청을 받아 가는 중인가(PC의 길). */
    fun pulled(pin: String): Boolean = hostQueue?.attached(pin) == true

    private fun send(endpoint: Endpoint?, pin: String, method: String, path: String, json: String?, timeoutMs: Int): LocalSendClient.ExtensionResult {
        if (hostQueue != null && hostQueue.attached(pin)) {
            val reply = hostQueue.call(pin, method, path, json, timeoutMs.toLong()) ?: return LocalSendClient.ExtensionResult(0, "", sent = true)
            return LocalSendClient.ExtensionResult(reply.status, reply.body.orEmpty(), sent = true)
        }
        if (endpoint == null) return LocalSendClient.ExtensionResult(0, "", sent = false)
        return client.extension(endpoint, pin, method, path, json, timeoutMs = timeoutMs)
    }

    private fun <T> read(result: LocalSendClient.ExtensionResult, parse: (String) -> T?): WorkspaceResult<T> = when (result.status) {
        200 -> parse(result.body)?.let { WorkspaceResult.Ok(it) } ?: WorkspaceResult.Failed(WorkspaceFailure.INVALID)
        0 -> WorkspaceResult.Failed(WorkspaceFailure.UNREACHABLE)
        404 -> WorkspaceResult.Failed(WorkspaceFailure.UNSUPPORTED)
        403 -> WorkspaceResult.Failed(WorkspaceFailure.NOT_ALLOWED)
        409 -> WorkspaceResult.Failed(WorkspaceFailure.CONFLICT)
        503 -> WorkspaceResult.Failed(WorkspaceFailure.HOST_FAILED)
        else -> WorkspaceResult.Failed(WorkspaceFailure.INVALID)
    }

    private fun status(body: String) = runCatching { NbJson.decodeFromString(WorkspaceStatus.serializer(), body) }.getOrNull()

    fun status(endpoint: Endpoint?, pin: String): WorkspaceResult<WorkspaceStatus> =
        read(send(endpoint, pin, "GET", WorkspacePaths.BASE, null, 5_000), ::status)

    /** 허용을 요청한다 — 호스트 화면에 묻는 창이 뜬다. 답은 [status]로 다시 확인한다. */
    fun requestAccess(endpoint: Endpoint?, pin: String): WorkspaceResult<WorkspaceStatus> =
        read(send(endpoint, pin, "POST", WorkspacePaths.ACCESS, "{}", 5_000), ::status)

    /** 확장 화면을 준비시킨다(호스트가 가상 디스플레이를 만든다). 응답의 토큰으로 USB 서비스 흐름을 연다. */
    fun startDisplay(endpoint: Endpoint?, pin: String, request: DisplayRequest): WorkspaceResult<DisplayOffer> =
        read(send(endpoint, pin, "POST", WorkspacePaths.DISPLAY, NbJson.encodeToString(DisplayRequest.serializer(), request), 10_000)) { body ->
            runCatching { NbJson.decodeFromString(DisplayOffer.serializer(), body) }.getOrNull()?.takeIf { it.token != null && it.width > 0 && it.height > 0 }
        }

    // ── Control Deck ──────────────────────────────────────────────────────────

    fun deckCatalog(endpoint: Endpoint?, pin: String): WorkspaceResult<DeckCatalog> =
        read(send(endpoint, pin, "GET", DeckPaths.CATALOG, null, 8_000)) { runCatching { NbJson.decodeFromString(DeckCatalog.serializer(), it) }.getOrNull() }

    fun deckStats(endpoint: Endpoint?, pin: String): WorkspaceResult<DeckStats> =
        read(send(endpoint, pin, "GET", DeckPaths.STATS, null, 4_000)) { runCatching { NbJson.decodeFromString(DeckStats.serializer(), it) }.getOrNull() }

    /** 동작 하나를 호스트에서 실행한다. 400(모르는 동작)·404(없는 앱)는 INVALID·UNSUPPORTED로 돌아온다. */
    fun runDeck(endpoint: Endpoint?, pin: String, action: DeckAction): WorkspaceResult<DeckRunResult> =
        read(send(endpoint, pin, "POST", DeckPaths.RUN, NbJson.encodeToString(DeckAction.serializer(), action), 8_000)) {
            runCatching { NbJson.decodeFromString(DeckRunResult.serializer(), it) }.getOrNull()
        }

    /** 앱 아이콘(PNG). 없으면 null. */
    fun deckIcon(endpoint: Endpoint?, pin: String, appId: String): ByteArray? =
        (DeckPaths.ICON + java.net.URLEncoder.encode(appId, "UTF-8")).let { path ->
            if (hostQueue != null && hostQueue.attached(pin)) hostQueue.call(pin, "GET", path, null, 6_000)?.takeIf { it.status == 200 }?.bytes()
            else endpoint?.let { client.extensionBytes(it, pin, path, timeoutMs = 6_000) }
        }

    fun stopDisplay(endpoint: Endpoint?, pin: String) {
        send(endpoint, pin, "DELETE", WorkspacePaths.DISPLAY, null, 3_000)
    }
}
