package com.nixuslab.notchbridge.core.protocol

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable

/**
 * NotchBridge 확장(LocalSend 계약 밖 — NotchBridge끼리, 기능 협상 뒤에만). docs/notchbridge/FOLDER_TRANSFER_CONTRACT.md.
 * Mac(Swift)·Windows(Rust)와 JSON 이름이 정확히 같아야 한다.
 */
object NbExtensions {
    const val PATH_CAPABILITIES = "/api/notchbridge/v1/capabilities"
    const val PROTOCOL = "notchbridge"

    /** 가져가기 목록을 확인하는 쪽이 알리는 기능(`GET /inbox?caps=folder1`). */
    const val CAPS_QUERY = "caps"
    const val CAP_FOLDER1 = "folder1"

    /** 문서 유형 값. */
    const val ENTRY_FILE = "file"
    const val ENTRY_DIR = "dir"

    /**
     * Android 값(§1): MediaStore는 빈 폴더를 만들 수 없고(emptyDirectories=false),
     * 파일마다 MediaStore에 넣으므로 폴더 단위 원자성이 없다(atomicCommit=false — 대신 모두 확인된 뒤에만 넣고 실패하면 넣은 것을 지운다).
     */
    val ANDROID_CAPABILITIES = CapabilitiesDto(
        protocol = PROTOCOL,
        version = 1,
        folderManifest = 1,
        emptyDirectories = false,
        hashVerification = true,
        resume = false,
        atomicCommit = false,
        textMessage = 1,
        maxTextBytes = 1L shl 20,
        messageAck = true,
    )

    /** `caps=folder1,xyz` → {"folder1","xyz"}. */
    fun parseCaps(raw: String?): Set<String> =
        raw?.split(',')?.map { it.trim() }?.filter { it.isNotEmpty() }?.toSet() ?: emptySet()
}

/** `GET /api/notchbridge/v1/capabilities` 응답(§1). 디코딩 기본값은 "미지원". */
@Serializable
data class CapabilitiesDto(
    val protocol: String? = null,
    val version: Int = 0,
    val folderManifest: Int = 0,
    val emptyDirectories: Boolean = false,
    val hashVerification: Boolean = false,
    val resume: Boolean = false,
    val atomicCommit: Boolean = false,
    /** 텍스트 메시지 계약 버전(v0.1.3 B11). 0 = 미지원. */
    val textMessage: Int = 0,
    val maxTextBytes: Long = 0,
    val messageAck: Boolean = false,
) {
    val supportsMessages: Boolean get() = protocol == NbExtensions.PROTOCOL && textMessage >= 1
    val supportsFolders: Boolean get() = protocol == NbExtensions.PROTOCOL && folderManifest >= 1
}

/** manifest 항목(§2). 없는 값은 보내지 않는다(빈 폴더 항목은 id·type·relativePath만). */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class FolderEntryDto(
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val id: String? = null,
    val type: String = "",
    val relativePath: String = "",
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val size: Long? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val modified: String? = null,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val sha256: String? = null,
)

/** prepare-upload의 최상위 `nbFolder` · 가져가기 제안의 `folder`(내용 같음, §2). `batchId`는 기록·로그에만 쓴다(경로에 쓰지 않음). */
@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class FolderManifestDto(
    val manifestVersion: Int = 0,
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val batchId: String? = null,
    val roots: List<String> = emptyList(),
    val entries: List<FolderEntryDto> = emptyList(),
    @EncodeDefault(EncodeDefault.Mode.NEVER)
    val totalBytes: Long? = null,
)
