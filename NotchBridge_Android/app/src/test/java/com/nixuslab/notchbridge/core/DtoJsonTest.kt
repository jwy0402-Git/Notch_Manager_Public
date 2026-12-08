package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.protocol.ErrorMessageDto
import com.nixuslab.notchbridge.core.protocol.FileDto
import com.nixuslab.notchbridge.core.protocol.FileMetadataDto
import com.nixuslab.notchbridge.core.protocol.InfoDto
import com.nixuslab.notchbridge.core.protocol.MulticastDto
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.protocol.PrepareUploadRequestDto
import com.nixuslab.notchbridge.core.protocol.PrepareUploadResponseDto
import com.nixuslab.notchbridge.core.protocol.Protocol
import com.nixuslab.notchbridge.core.protocol.RegisterDto
import com.nixuslab.notchbridge.core.protocol.SelfDevice
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** NOTCHBRIDGE_PROTOCOL.md §3·§4 예시와 필드 이름·키 집합이 정확히 같은지 확인한다. */
class DtoJsonTest {
    private val fp = "3F9A" + "0".repeat(60)
    private val self = SelfDevice("Galaxy S25 Ultra", "SM-S938N", "mobile", fp)

    private fun keys(json: String): Set<String> = NbJson.parseToJsonElement(json).jsonObject.keys

    @Test
    fun multicastEncodesExactlyContractKeys() {
        val json = NbJson.encodeToString(MulticastDto.serializer(), self.multicast(53317, announce = true))
        assertEquals(
            setOf("alias", "version", "deviceModel", "deviceType", "fingerprint", "port", "protocol", "download", "announce"),
            keys(json),
        )
        val obj = NbJson.parseToJsonElement(json).jsonObject
        assertEquals("2.2", obj["version"]!!.jsonPrimitive.content)
        assertEquals("https", obj["protocol"]!!.jsonPrimitive.content)
        assertEquals("53317", obj["port"]!!.jsonPrimitive.content)
        assertEquals("true", obj["announce"]!!.jsonPrimitive.content)
        assertEquals("false", obj["download"]!!.jsonPrimitive.content)
    }

    @Test
    fun multicastDecodesContractExampleAndLegacyAnnouncement() {
        val example = """
            {
              "alias": "테스트 MacBook Pro",
              "version": "2.2",
              "deviceModel": "MacBook Pro",
              "deviceType": "desktop",
              "fingerprint": "$fp",
              "port": 53317,
              "protocol": "https",
              "download": false,
              "announce": true
            }
        """.trimIndent()
        val dto = NbJson.decodeFromString(MulticastDto.serializer(), example)
        assertEquals("테스트 MacBook Pro", dto.alias)
        assertEquals(53317, dto.port)
        assertTrue(dto.isAnnounce)

        val legacy = """{"alias":"Old","fingerprint":"$fp","announcement":true,"extra":"ignored"}"""
        val old = NbJson.decodeFromString(MulticastDto.serializer(), legacy)
        assertTrue(old.isAnnounce)
        assertNull(old.port)
    }

    @Test
    fun registerRequestHasEightKeysAndResponseHasSix() {
        val req = NbJson.encodeToString(RegisterDto.serializer(), self.register(53318))
        assertEquals(
            setOf("alias", "version", "deviceModel", "deviceType", "fingerprint", "port", "protocol", "download"),
            keys(req),
        )
        val resp = NbJson.encodeToString(InfoDto.serializer(), self.info())
        assertEquals(setOf("alias", "version", "deviceModel", "deviceType", "fingerprint", "download"), keys(resp))

        val example = """{ "alias": "Galaxy S25 Ultra", "version": "2.2", "deviceModel": "SM-S938N", "deviceType": "mobile",
            "fingerprint": "$fp", "download": false }"""
        val info = NbJson.decodeFromString(InfoDto.serializer(), example)
        assertEquals("SM-S938N", info.deviceModel)
        assertFalse(info.download!!)
    }

    @Test
    fun prepareUploadRequestMatchesContractShape() {
        val file = FileDto(
            id = "f1", fileName = "photo.jpg", size = 324531, fileType = "image/jpeg",
            sha256 = "9b74" + "a".repeat(60), preview = null,
            metadata = FileMetadataDto(modified = "2026-10-31T12:34:56Z", accessed = null),
        )
        val json = NbJson.encodeToString(PrepareUploadRequestDto.serializer(), PrepareUploadRequestDto(self.register(53317), mapOf("f1" to file)))
        val obj = NbJson.parseToJsonElement(json).jsonObject
        assertEquals(setOf("info", "files"), obj.keys)
        assertEquals(
            setOf("alias", "version", "deviceModel", "deviceType", "fingerprint", "port", "protocol", "download"),
            obj["info"]!!.jsonObject.keys,
        )
        val f1 = (obj["files"] as JsonObject)["f1"]!!.jsonObject
        assertEquals(setOf("id", "fileName", "size", "fileType", "sha256", "preview", "metadata"), f1.keys)
        assertEquals(JsonNull, f1["preview"])
        assertEquals(setOf("modified", "accessed"), f1["metadata"]!!.jsonObject.keys)
        assertEquals(JsonNull, f1["metadata"]!!.jsonObject["accessed"])
    }

    @Test
    fun prepareUploadDecodesContractExampleAndLocalSendVariants() {
        val example = """
            {
              "info": { "alias": "Mac", "version": "2.2", "deviceModel": "MacBook Pro", "deviceType": "desktop",
                        "fingerprint": "$fp", "port": 53317, "protocol": "https", "download": false },
              "files": {
                "f1": { "id": "f1", "fileName": "photo.jpg", "size": 324531, "fileType": "image/jpeg",
                        "sha256": "9B74${"A".repeat(60)}", "preview": null,
                        "metadata": { "modified": "2026-10-31T12:34:56Z", "accessed": null } }
              }
            }
        """.trimIndent()
        val dto = NbJson.decodeFromString(PrepareUploadRequestDto.serializer(), example)
        assertEquals(324531L, dto.files["f1"]!!.size)
        assertEquals("2026-10-31T12:34:56Z", dto.files["f1"]!!.metadata!!.modified)

        // LocalSend 앱은 sha256·preview·metadata를 생략하거나 info.port를 빼기도 한다.
        val minimal = """{"info":{"alias":"LS","fingerprint":"$fp"},"files":{"a":{"id":"a","fileName":"x.bin","size":1,"fileType":"application/octet-stream"}}}"""
        val m = NbJson.decodeFromString(PrepareUploadRequestDto.serializer(), minimal)
        assertNull(m.files["a"]!!.sha256)
        assertNull(m.info.port)
    }

    @Test(expected = Exception::class)
    fun prepareUploadMissingSizeFails() {
        NbJson.decodeFromString(
            PrepareUploadRequestDto.serializer(),
            """{"info":{"alias":"LS","fingerprint":"$fp"},"files":{"a":{"id":"a","fileName":"x.bin"}}}""",
        )
    }

    @Test
    fun prepareUploadResponseAndErrorShape() {
        val json = NbJson.encodeToString(PrepareUploadResponseDto.serializer(), PrepareUploadResponseDto("s1", mapOf("f1" to "tok")))
        assertEquals(setOf("sessionId", "files"), keys(json))
        val parsed = NbJson.decodeFromString(PrepareUploadResponseDto.serializer(), """{ "sessionId": "abc", "files": { "f1": "t1" } }""")
        assertEquals("t1", parsed.files["f1"])
        assertEquals(setOf("message"), keys(NbJson.encodeToString(ErrorMessageDto.serializer(), ErrorMessageDto("x"))))
    }

    @Test
    fun versionAndDeviceTypeRules() {
        assertTrue(Protocol.isCompatibleVersion("2.2"))
        assertTrue(Protocol.isCompatibleVersion("2.0"))
        assertFalse(Protocol.isCompatibleVersion("1.0"))
        assertFalse(Protocol.isCompatibleVersion("3.0"))
        assertFalse(Protocol.isCompatibleVersion(null))
        assertEquals("desktop", Protocol.normalizeDeviceType("toaster"))
        assertEquals("mobile", Protocol.normalizeDeviceType("mobile"))
    }
}
