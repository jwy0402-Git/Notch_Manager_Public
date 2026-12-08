package com.nixuslab.notchbridge.ui.device

import com.nixuslab.notchbridge.core.discovery.DiscoveredPeer
import com.nixuslab.notchbridge.core.store.TrustedDevice

/** 신뢰 상태 — 연결 상태와 별개다(신뢰한 기기가 지금 연결 가능하다는 뜻이 아니다). */
enum class TrustState { TRUSTED, REVOKED, UNTRUSTED }

/** 연결 상태 — 지금 주변 탐색에 보이는지. */
enum class ConnectionState { ONLINE, OFFLINE, INCOMPATIBLE }

/** 기기 카드에 보일 값. 주소·포트·지문은 상세 창에서만 쓴다(우선순위 4 정보). */
data class DevicePresentation(
    val fingerprint: String,
    val alias: String,
    val platform: String,
    val model: String?,
    val trust: TrustState,
    val connection: ConnectionState,
    val host: String?,
    val port: Int?,
    /** 주소가 지금 탐색된 것이면 true, 마지막으로 본 주소면 false. */
    val addressIsLive: Boolean,
    val lastSeen: Long,
    val protocolNote: String? = null,
) {
    val canSend: Boolean get() = trust == TrustState.TRUSTED
    val canTrust: Boolean get() = trust == TrustState.UNTRUSTED && connection != ConnectionState.INCOMPATIBLE
}

/** 기기 카드 표시 규칙 — 화면과 분리해 시험한다. */
object DevicePresenter {
    fun platform(deviceType: String?, deviceModel: String?): String {
        val m = deviceModel?.lowercase().orEmpty()
        return when {
            "windows" in m -> "Windows PC"
            "mac" in m -> "Mac"
            "iphone" in m || "ipad" in m || "ios" in m -> "iPhone·iPad"
            "android" in m || "galaxy" in m || m.startsWith("sm-") -> "Android"
            "linux" in m -> "Linux PC"
            deviceType == "mobile" -> "모바일 기기"
            deviceType == "desktop" -> "컴퓨터"
            deviceType == "web" -> "웹 브라우저"
            deviceType == "headless" || deviceType == "server" -> "서버"
            else -> "기기"
        }
    }

    /** 신뢰 목록의 기기. [live]는 지금 주변 탐색에 보이는 같은 지문의 기기(없으면 null). */
    fun trusted(d: TrustedDevice, live: DiscoveredPeer?): DevicePresentation = DevicePresentation(
        fingerprint = d.fingerprint,
        alias = d.alias,
        platform = platform(live?.deviceType ?: d.deviceType, live?.deviceModel ?: d.deviceModel),
        model = live?.deviceModel ?: d.deviceModel,
        trust = if (d.revoked) TrustState.REVOKED else TrustState.TRUSTED,
        connection = when {
            live == null -> ConnectionState.OFFLINE
            !live.isCompatible -> ConnectionState.INCOMPATIBLE
            else -> ConnectionState.ONLINE
        },
        host = live?.host ?: d.lastHost,
        port = live?.port ?: d.lastPort,
        addressIsLive = live != null,
        lastSeen = maxOf(d.lastSeen, live?.lastSeen ?: 0),
        protocolNote = live?.takeIf { !it.isCompatible }?.let { "${it.protocol}, v${it.version ?: "?"}" },
    )

    /** 주변에서 찾았지만 신뢰 목록에 없는 기기. */
    fun nearby(p: DiscoveredPeer): DevicePresentation = DevicePresentation(
        fingerprint = p.fingerprint,
        alias = p.alias,
        platform = platform(p.deviceType, p.deviceModel),
        model = p.deviceModel,
        trust = TrustState.UNTRUSTED,
        connection = if (p.isCompatible) ConnectionState.ONLINE else ConnectionState.INCOMPATIBLE,
        host = p.host,
        port = p.port,
        addressIsLive = true,
        lastSeen = p.lastSeen,
        protocolNote = if (!p.isCompatible) "${p.protocol}, v${p.version ?: "?"}" else null,
    )

    fun trustLabel(t: TrustState): String = when (t) {
        TrustState.TRUSTED -> "신뢰함"
        TrustState.REVOKED -> "신뢰 해제됨"
        TrustState.UNTRUSTED -> "처음 보는 기기"
    }

    fun connectionLabel(c: ConnectionState): String = when (c) {
        ConnectionState.ONLINE -> "연결 가능"
        ConnectionState.OFFLINE -> "발견 안 됨"
        ConnectionState.INCOMPATIBLE -> "호환 안 됨"
    }

    /**
     * 보낼 기기의 기본 선택: 사용자가 고른 기기가 아직 보낼 수 있으면 그대로, 아니면 보낼 수 있는 기기가 하나뿐일 때만 그 기기.
     * 여러 대면 임의로 고르지 않는다.
     */
    fun effectiveSelection(selected: String?, devices: List<DevicePresentation>): String? {
        val sendable = devices.filter { it.canSend }
        sendable.firstOrNull { it.fingerprint.equals(selected, ignoreCase = true) }?.let { return it.fingerprint }
        return sendable.singleOrNull()?.fingerprint
    }
}

/** 화면 폭·글자 크기에 따른 배치 결정 — 글자를 줄이지 않고 배치를 바꾼다. */
object NbLayout {
    /**
     * 나란한 버튼 두 개를 세로로 쌓을지: 글자 배율을 반영한 유효 폭이 좁으면 쌓는다.
     * (예: 360dp 화면에서 글자 1.3배까지는 나란히, 그보다 크면 쌓는다.)
     */
    fun stackActions(maxWidthDp: Float, fontScale: Float, count: Int = 2, minPerActionDp: Float = 132f): Boolean =
        maxWidthDp / fontScale.coerceAtLeast(0.5f) < minPerActionDp * count
}
