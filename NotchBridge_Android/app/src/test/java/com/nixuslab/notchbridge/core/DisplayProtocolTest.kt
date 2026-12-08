package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.display.DisplayInput
import com.nixuslab.notchbridge.core.display.DisplayMessage
import com.nixuslab.notchbridge.core.display.DisplayMessages
import com.nixuslab.notchbridge.core.display.DisplayOffer
import com.nixuslab.notchbridge.core.display.DisplayParser
import com.nixuslab.notchbridge.core.display.DisplayRequest
import com.nixuslab.notchbridge.core.display.DisplayVideoHeader
import com.nixuslab.notchbridge.core.display.TwoFingerScroll
import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.workspace.WorkspaceStatus
import java.io.File
import java.io.IOException
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** 화면 흐름의 규약(v0.1.4 B1) — Mac(Swift)과 같은 계약 파일로 맞춘다. */
class DisplayProtocolTest {
    private fun vectors() = generateSequence(File(System.getProperty("user.dir")!!).absoluteFile) { it.parentFile }
        .map { File(it, "NotchBridge_Shared/contracts/display_stream.json") }.first { it.exists() }
        .let { NbJson.parseToJsonElement(it.readText()).jsonObject }

    private fun hex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    @Test
    fun messagesVideoHeadersAndInputsMatchTheSharedContract() {
        val v = vectors()
        assertEquals(DisplayMessages.MAX_PAYLOAD, v["maxPayload"]!!.jsonPrimitive.int)
        assertEquals(DisplayMessages.SERVICE, v["service"]!!.jsonPrimitive.content)
        var stream = ByteArray(0)
        val types = mutableListOf<Int>()
        for (m in v["messages"]!!.jsonArray.map { it.jsonObject }) {
            val type = m["type"]!!.jsonPrimitive.int
            val payload = hex(m["payloadHex"]!!.jsonPrimitive.content)
            assertArrayEquals(m["name"].toString(), hex(m["hex"]!!.jsonPrimitive.content), DisplayMessages.encode(type, payload))
            stream += DisplayMessages.encode(type, payload)
            types += type
            m["presentationMicros"]?.let { micros ->
                val header = DisplayVideoHeader.decode(payload)!!
                assertEquals(DisplayVideoHeader(m["keyframe"]!!.jsonPrimitive.boolean, m["hasParameterSets"]!!.jsonPrimitive.boolean, micros.jsonPrimitive.long), header)
                assertArrayEquals(hex(m["dataHex"]!!.jsonPrimitive.content), payload.copyOfRange(DisplayMessages.VIDEO_HEADER, payload.size))
            }
        }
        stream += DisplayMessages.encode(200, byteArrayOf(1, 2, 3))   // 다음 버전의 종류
        // 한 바이트씩 와도, 한꺼번에 와도 같은 메시지로 읽힌다.
        for (step in listOf(1, 7, stream.size)) {
            val parser = DisplayParser()
            val seen = mutableListOf<DisplayMessage>()
            var at = 0
            while (at < stream.size) { val n = minOf(step, stream.size - at); parser.append(stream.copyOfRange(at, at + n)) { seen += it }; at += n }
            assertEquals(types + 200, seen.map { it.type })
            assertArrayEquals(byteArrayOf(1, 2, 3), seen.last().payload)
        }
        try { DisplayParser().append(byteArrayOf(2, 0x7F, 0, 0, 0)) { }; fail("oversized") } catch (e: IOException) { }

        for (i in v["inputs"]!!.jsonArray.map { it.jsonObject }) {
            fun n(key: String) = i[key]!!.jsonPrimitive.int
            val input = DisplayInput(n("action"), n("tool"), n("pointer"), n("buttons"), n("x"), n("y"), n("pressure"), n("deltaX"), n("deltaY"))
            assertArrayEquals(i["name"].toString(), hex(i["hex"]!!.jsonPrimitive.content), input.encode())
            assertEquals(input, DisplayInput.decode(hex(i["hex"]!!.jsonPrimitive.content)))
        }
        assertNull(DisplayInput.decode(ByteArray(13)))
        assertNull(DisplayInput.decode(ByteArray(14).also { it[0] = 9 }))
    }

    @Test
    fun theStartRequestAndOfferUseTheNamesTheHostReads() {
        val plan = vectors()["plans"]!!.jsonArray.first().jsonObject
        val request = NbJson.decodeFromString(DisplayRequest.serializer(), plan["request"].toString())
        assertEquals(DisplayRequest(2800, 1752, 120.0, 266, listOf("hevc", "h264")), request)
        // 보내는 이름이 호스트가 읽는 이름과 같다(숫자 표기 120 · 120.0은 같은 값이다).
        assertEquals(plan["request"]!!.jsonObject.keys, NbJson.parseToJsonElement(NbJson.encodeToString(DisplayRequest.serializer(), request)).jsonObject.keys)
        val offer = NbJson.decodeFromString(DisplayOffer.serializer(), plan["offer"].toString())
        assertEquals(DisplayOffer(null, 2800, 1752, 60, "hevc", 2), offer)
        assertEquals("video/hevc", offer.mime)
        assertEquals("video/avc", offer.copy(codec = "h264").mime)
        // 방식(v0.1.4 B2): 고르면 "mode"로 실리고, 고르지 않으면 그 이름이 아예 없다(이전 호스트가 모르는 값을 보지 않는다).
        val mirrored = NbJson.parseToJsonElement(NbJson.encodeToString(DisplayRequest.serializer(), request.copy(mode = DisplayRequest.MODE_MIRROR))).jsonObject
        assertEquals("mirror", mirrored["mode"]!!.jsonPrimitive.content)
        assertEquals("mirror", NbJson.decodeFromString(DisplayOffer.serializer(), """{"width":2710,"height":1752,"fps":60,"codec":"hevc","scale":1,"mode":"mirror"}""").mode)
        val net = NbJson.decodeFromString(WorkspaceStatus.serializer(), """{"version":1,"granted":true,"usb":false,"displayNetwork":true,"displayMirror":true,"display":true}""")
        assertTrue(net.displayNetwork && net.displayMirror && !net.usb)
        // 상태: 빠진 값은 "안 됨", 모르는 값은 무시.
        val status = NbJson.decodeFromString(WorkspaceStatus.serializer(), """{"version":1,"platform":"macos","hostAlias":"Mac","granted":true,"usb":true,"display":true,"future":1}""")
        assertTrue(status.granted && status.usb && status.display && !status.pending && !status.displayActive && !status.displayNetwork && !status.displayMirror)
        assertEquals(WorkspaceStatus(), NbJson.decodeFromString(WorkspaceStatus.serializer(), "{}"))
    }

    @Test
    fun touchPositionsAreNormalisedAndTwoFingerDragsBecomeWheelSteps() {
        assertEquals(0, DisplayInput.normalize(0f, 2800))
        assertEquals(65535, DisplayInput.normalize(2799f, 2800))
        assertEquals(32768, DisplayInput.normalize(1399.5f, 2800))
        assertEquals(0, DisplayInput.normalize(-50f, 2800))
        assertEquals(65535, DisplayInput.normalize(9999f, 2800))
        assertEquals(0, DisplayInput.normalize(5f, 1))
        // 배율 2: 태블릿 2픽셀 = 호스트 1점. 천천히 끌어도 나머지가 쌓여 나간다.
        val scroll = TwoFingerScroll(scale = 2)
        assertNull(scroll.move(10f, 10f))
        scroll.begin(100f, 100f)
        assertNull(scroll.move(101f, 100f))
        assertEquals(1 to 0, scroll.move(102f, 100f))
        assertEquals(0 to -5, scroll.move(102f, 90f))
        var total = 0
        repeat(10) { step -> scroll.move(102f, 90f + (step + 1) * 0.5f)?.let { total += it.second } }
        assertEquals(2, total)
        scroll.end()
        assertNull(scroll.move(500f, 500f))
    }
}
