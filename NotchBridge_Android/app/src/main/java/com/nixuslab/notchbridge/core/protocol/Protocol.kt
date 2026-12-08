package com.nixuslab.notchbridge.core.protocol

/** NOTCHBRIDGE_PROTOCOL.md(LocalSend Protocol v2.2 부분집합)의 고정 값. */
object Protocol {
    const val VERSION = "2.2"
    const val DEFAULT_PORT = 53317
    val FALLBACK_PORTS: IntRange = 53318..53327
    const val MULTICAST_GROUP = "224.0.0.167"
    const val MULTICAST_PORT = 53317

    const val API_BASE = "/api/localsend/v2"
    const val PATH_REGISTER = "$API_BASE/register"
    const val PATH_INFO = "$API_BASE/info"
    const val PATH_PREPARE_UPLOAD = "$API_BASE/prepare-upload"
    const val PATH_UPLOAD = "$API_BASE/upload"
    const val PATH_CANCEL = "$API_BASE/cancel"

    const val PROTOCOL_HTTPS = "https"
    const val DEVICE_TYPE_MOBILE = "mobile"
    const val DEVICE_TYPE_DESKTOP = "desktop"

    /** 수신기는 prepare-upload 응답을 사용자 승인까지 최대 60초 보류한다. */
    const val APPROVAL_TIMEOUT_MS = 60_000L

    /** 송신기는 prepare-upload 응답을 최대 70초 기다린다(수신기 60초 + 여유). */
    const val PREPARE_TIMEOUT_MS = 70_000L

    /** 저장 공간이 Σ size + 64MB보다 적으면 500. */
    const val STORAGE_MARGIN_BYTES = 64L * 1024 * 1024

    /** 같은 IP에서 10초에 5회를 넘는 prepare-upload는 429. */
    const val RATE_LIMIT_MAX = 5
    const val RATE_LIMIT_WINDOW_MS = 10_000L

    const val JSON_CONTENT_TYPE = "application/json; charset=utf-8"
    const val BINARY_CONTENT_TYPE = "application/octet-stream"

    /** 버전 major가 2인지(예: "2.2", "2.1", "2"). 다르면 PROTOCOL_INCOMPATIBLE. */
    fun isCompatibleVersion(version: String?): Boolean {
        if (version.isNullOrBlank()) return false
        val major = version.trim().substringBefore('.').toIntOrNull() ?: return false
        return major == 2
    }

    /** 모르는 deviceType은 desktop으로 본다(§3). */
    fun normalizeDeviceType(raw: String?): String = when (raw) {
        "mobile", "desktop", "web", "headless", "server" -> raw
        else -> DEVICE_TYPE_DESKTOP
    }
}
