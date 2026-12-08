package com.nixuslab.notchbridge.core.protocol

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * wire shape마다 클래스를 하나씩 둔다. 필드 이름은 LocalSend v2.2와 같아야 한다(NOTCHBRIDGE_PROTOCOL.md §3·§4).
 * 디코딩은 모르는 키를 무시하고(상대가 필드를 더 보낼 수 있음), 인코딩은 계약 예시와 같은 키 집합을 낸다.
 */
val NbJson: Json = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = true
    coerceInputValues = true
}

/** §3 UDP 멀티캐스트 메시지. `announcement`는 구버전 수신 호환용으로만 읽고 보내지 않는다. */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class MulticastDto(
    val alias: String,
    val version: String? = null,
    val deviceModel: String? = null,
    val deviceType: String? = null,
    val fingerprint: String,
    val port: Int? = null,
    val protocol: String? = null,
    val download: Boolean? = null,
    val announce: Boolean? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val announcement: Boolean? = null,
) {
    val isAnnounce: Boolean get() = announce ?: announcement ?: false
}

/** §4.1 register 요청 본문이자 §4.3 prepare-upload의 `info`(멀티캐스트에서 announce를 뺀 8개 필드). */
@Serializable
data class RegisterDto(
    val alias: String,
    val version: String? = null,
    val deviceModel: String? = null,
    val deviceType: String? = null,
    val fingerprint: String,
    val port: Int? = null,
    val protocol: String? = null,
    val download: Boolean? = null,
)

/** §4.1 register 응답 · §4.2 info 응답(6개 필드, port/protocol 없음). */
@Serializable
data class InfoDto(
    val alias: String,
    val version: String? = null,
    val deviceModel: String? = null,
    val deviceType: String? = null,
    val fingerprint: String,
    val download: Boolean? = null,
)

@Serializable
data class FileMetadataDto(
    val modified: String? = null,
    val accessed: String? = null,
)

@Serializable
data class FileDto(
    val id: String,
    val fileName: String,
    val size: Long,
    val fileType: String = Protocol.BINARY_CONTENT_TYPE,
    val sha256: String? = null,
    val preview: String? = null,
    val metadata: FileMetadataDto? = null,
)

/** `nbFolder`는 NotchBridge 폴더 확장(§2) — 기능 협상 뒤에만 넣고, 없으면 키 자체를 보내지 않는다(LocalSend 본문 그대로). */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class PrepareUploadRequestDto(
    val info: RegisterDto,
    val files: Map<String, FileDto>,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val nbFolder: FolderManifestDto? = null,
)

@Serializable
data class PrepareUploadResponseDto(
    val sessionId: String,
    val files: Map<String, String>,
)

@Serializable
data class ErrorMessageDto(val message: String)

/** 이 기기의 정보로 각 wire shape를 만든다. */
data class SelfDevice(
    val alias: String,
    val deviceModel: String,
    val deviceType: String,
    val fingerprint: String,
) {
    fun multicast(port: Int, announce: Boolean) = MulticastDto(
        alias = alias,
        version = Protocol.VERSION,
        deviceModel = deviceModel,
        deviceType = deviceType,
        fingerprint = fingerprint,
        port = port,
        protocol = Protocol.PROTOCOL_HTTPS,
        download = false,
        announce = announce,
    )

    fun register(port: Int) = RegisterDto(
        alias = alias,
        version = Protocol.VERSION,
        deviceModel = deviceModel,
        deviceType = deviceType,
        fingerprint = fingerprint,
        port = port,
        protocol = Protocol.PROTOCOL_HTTPS,
        download = false,
    )

    fun info() = InfoDto(
        alias = alias,
        version = Protocol.VERSION,
        deviceModel = deviceModel,
        deviceType = deviceType,
        fingerprint = fingerprint,
        download = false,
    )
}
