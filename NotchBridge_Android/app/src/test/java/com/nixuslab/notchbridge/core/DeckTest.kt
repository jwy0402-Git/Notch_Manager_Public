package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.deck.DeckAction
import com.nixuslab.notchbridge.core.deck.DeckCatalog
import com.nixuslab.notchbridge.core.deck.DeckChord
import com.nixuslab.notchbridge.core.deck.DeckFormat
import com.nixuslab.notchbridge.core.deck.DeckLayouts
import com.nixuslab.notchbridge.core.deck.DeckPaths
import com.nixuslab.notchbridge.core.deck.DeckProfile
import com.nixuslab.notchbridge.core.deck.DeckStats
import com.nixuslab.notchbridge.core.deck.DeckWidget
import com.nixuslab.notchbridge.core.protocol.NbJson
import java.io.File
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Control Deck(v0.1.4 B1) — 호스트(Mac)와 같은 계약 파일로 맞춘다. */
class DeckTest {
    private val contract = generateSequence(File(System.getProperty("user.dir")!!).absoluteFile) { it.parentFile }
        .map { File(it, "NotchBridge_Shared/contracts/deck.json") }.first { it.exists() }
        .let { NbJson.parseToJsonElement(it.readText()).jsonObject }

    @Test
    fun chordsAndActionsAreReadLikeTheHostReadsThem() {
        val paths = contract["paths"]!!.jsonObject
        assertEquals(DeckPaths.CATALOG, paths["catalog"]!!.jsonPrimitive.content)
        assertEquals(DeckPaths.STATS, paths["stats"]!!.jsonPrimitive.content)
        assertEquals(DeckPaths.RUN, paths["run"]!!.jsonPrimitive.content)
        assertEquals(DeckPaths.ICON, paths["icon"]!!.jsonPrimitive.content)
        assertEquals(DeckAction.MEDIA_KEYS, contract["media"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(DeckAction.SYSTEM_ACTIONS, contract["system"]!!.jsonArray.map { it.jsonPrimitive.content })
        for (c in contract["chords"]!!.jsonArray.map { it.jsonObject }) {
            val canonical = c["canonical"]!!.jsonPrimitive.content
            assertEquals(c.toString(), canonical, DeckChord.parse(c["input"]!!.jsonPrimitive.content)?.canonical)
            assertEquals(canonical, DeckChord.parse(canonical)?.canonical)
        }
        for (bad in contract["invalidChords"]!!.jsonArray) assertNull(bad.toString(), DeckChord.parse(bad.jsonPrimitive.content))
        for (a in contract["actions"]!!.jsonArray.map { it.jsonObject }) {
            val action = NbJson.decodeFromString(DeckAction.serializer(), a["json"].toString())
            assertEquals(a.toString(), a["valid"]!!.jsonPrimitive.boolean, DeckAction.isValid(action))
            assertEquals(a["json"]!!.jsonObject.keys, NbJson.parseToJsonElement(NbJson.encodeToString(DeckAction.serializer(), action)).jsonObject.keys)
        }
        assertEquals("⇧⌘4", DeckChord.parse("cmd+shift+4")!!.display(mac = true))
        assertEquals("Ctrl+Alt+Del", DeckChord.parse("ctrl+alt+delete")!!.display(mac = false))
        assertEquals("Win+D", DeckChord.parse("meta+d")!!.display(mac = false))
    }

    @Test
    fun theLayoutIsEditedAndSavedPerHost() {
        var n = 0
        val mac = DeckProfile.default("macos") { "w${n++}" }
        val windows = DeckProfile.default("windows") { "w${n++}" }
        // 기본 판의 모든 동작은 호스트가 읽을 수 있고, 칸의 ID는 겹치지 않는다.
        for (p in listOf(mac, windows)) {
            assertTrue(p.widgets.all { (it.action != null) != (it.stat != null) })
            assertTrue(p.widgets.mapNotNull { it.action }.all(DeckAction::isValid))
            assertTrue(p.widgets.mapNotNull { it.stat }.all { it in DeckWidget.STATS })
            assertEquals(p.widgets.size, p.widgets.map { it.id }.toSet().size)
        }
        assertTrue(mac.widgets.any { it.action?.target == "meta+space" } && windows.widgets.any { it.action?.target == "meta+d" })

        var p = DeckProfile(listOf(DeckWidget("a", "A", stat = "cpu"), DeckWidget("b", "B", stat = "cpu"), DeckWidget("c", "C", stat = "cpu")))
        fun order() = p.widgets.joinToString("") { it.id }
        p = p.moving("a", 1); assertEquals("bac", order())
        p = p.moving("a", 5); assertEquals("bca", order())
        p = p.moving("a", 1); assertEquals("bca", order())
        p = p.moving("c", -1); assertEquals("cba", order())
        p = p.moving("zz", 1); assertEquals("cba", order())
        p = p.renaming("b", "새 이름").removing("c").adding(DeckWidget("d", "Safari", DeckAction(DeckAction.APP, "com.apple.Safari")))
        assertEquals("bad", order())
        assertEquals("새 이름", p.widgets.first().label)

        val saved = NbJson.encodeToString(DeckLayouts.serializer(), DeckLayouts(mapOf("AA" to p)))
        assertEquals(p, NbJson.decodeFromString(DeckLayouts.serializer(), saved).profiles["AA"])
        assertEquals(DeckLayouts(), NbJson.decodeFromString(DeckLayouts.serializer(), "{}"))
        // 다음 버전의 호스트가 값을 더 보내도 읽힌다.
        val catalog = NbJson.decodeFromString(DeckCatalog.serializer(), """{"version":1,"platform":"macos","hostAlias":"Mac","apps":[{"id":"com.apple.Safari","name":"Safari","running":true,"x":1}],"keys":true,"new":[]}""")
        assertEquals("Safari", catalog.apps.single().name)
    }

    @Test
    fun statsAreShownWithoutInventingValues() {
        assertEquals("—", DeckFormat.stat("cpu", null))
        val s = DeckStats(cpu = 0.256, memoryUsed = 12L shl 30, memoryTotal = 36L shl 30, diskFree = 5L * 1_073_741_824 / 2, battery = 0.8, charging = true, frontApp = "Safari")
        assertEquals("25%", DeckFormat.stat("cpu", s))
        assertEquals("12GB / 36GB", DeckFormat.stat("memory", s))
        assertEquals("2.5GB 남음", DeckFormat.stat("disk", s))
        assertEquals("80% ⚡", DeckFormat.stat("battery", s))
        assertEquals("Safari", DeckFormat.stat("frontApp", s))
        // 배터리가 없는 호스트(데스크톱)·아직 모르는 값.
        assertEquals("전원 연결", DeckFormat.stat("battery", DeckStats()))
        assertEquals("—", DeckFormat.stat("cpu", DeckStats()))
        assertEquals("—", DeckFormat.stat("memory", DeckStats(memoryUsed = 1)))
        assertEquals("512MB", DeckFormat.bytes(512L shl 20))
    }

    @Test
    fun theHomeCardShowsTheDisplayOnTabletsAndTheDeckWhereverAComputerIsTrusted() {
        val mac = com.nixuslab.notchbridge.ui.workspace.WorkspaceHost("AA", "Mac")
        fun of(sw: Int, usb: String?, services: Boolean, hosts: List<com.nixuslab.notchbridge.ui.workspace.WorkspaceHost>) =
            com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry.of(sw, usb, services, hosts)
        // 휴대폰: 확장 화면 줄이 없다. 신뢰한 컴퓨터도 없으면 카드가 없다.
        assertNull(of(411, "Mac", true, emptyList()))
        of(411, "Mac", true, listOf(mac))!!.let { assertNull(it.displayDetail); assertTrue(!it.canStartDisplay && it.deckHosts == listOf(mac)) }
        // Windows PC에 케이블로 이어졌다: Mac식 확장 화면 버튼이 아니라 "PC 화면" 버튼으로 간다.
        val cablePc = com.nixuslab.notchbridge.ui.workspace.WorkspaceHost("BB", "PC", windows = true)
        com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry.of(800, "PC", false, listOf(cablePc), usbWindows = true)!!.let {
            assertTrue(!it.canStartDisplay && it.pcDisplayHosts == listOf(cablePc))
            assertTrue(it.displayDetail!!.contains("케이블로 연결됨") && !it.displayDetail!!.contains("업데이트"))
        }
        // 태블릿: 케이블과 호스트의 지원이 있어야 시작할 수 있다 — 케이블만으로는 아니다.
        assertTrue(!of(800, null, false, emptyList())!!.canStartDisplay)
        assertTrue(!of(800, "Mac", false, listOf(mac))!!.canStartDisplay)
        assertTrue(of(800, "Mac", true, emptyList())!!.canStartDisplay)
        // Windows PC의 화면은 케이블 없이도(네트워크로) 받아 온다 — 태블릿에서만, Windows PC만.
        val pc = com.nixuslab.notchbridge.ui.workspace.WorkspaceHost("BB", "PC", windows = true)
        assertEquals(listOf(pc), of(800, null, false, listOf(mac, pc))!!.pcDisplayHosts)
        assertTrue(of(411, null, false, listOf(mac, pc))!!.pcDisplayHosts.isEmpty())
        // 같은 네트워크의 Mac(v0.1.4 B2): 태블릿에서만, Windows가 아닌 컴퓨터만 — 케이블로 이어진 그 Mac은 케이블 줄에서 열므로 뺀다.
        assertEquals(listOf(mac), of(800, null, false, listOf(mac, pc))!!.macDisplayHosts)
        assertTrue(of(411, null, false, listOf(mac, pc))!!.macDisplayHosts.isEmpty())
        val other = com.nixuslab.notchbridge.ui.workspace.WorkspaceHost("CC", "iMac")
        com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry.of(800, "Mac", true, listOf(mac, other, pc), usbFingerprint = "aa")!!.let {
            assertTrue(it.canStartDisplay)
            assertEquals(listOf(other), it.macDisplayHosts)
        }
        // 케이블로 이어졌지만 확장 화면을 모르는(이전 판) Mac은 네트워크 줄에 남는다 — 눌러 보면 이유를 듣는다.
        assertEquals(listOf(mac), com.nixuslab.notchbridge.ui.workspace.WorkspaceEntry.of(800, "Mac", false, listOf(mac), usbFingerprint = "AA")!!.macDisplayHosts)
    }

    @Test
    fun theFolderOfAReceivedFileIsOpenedInTheFileManager() {
        val files = com.nixuslab.notchbridge.ui.history.OpenInFiles
        assertEquals("Download/NotchBridge/2026-12-08", files.folder("Download/NotchBridge/2026-12-08/"))
        assertEquals("Pictures/NotchBridge", files.folder("Pictures/NotchBridge/"))
        // 모르는 위치·위로 올라가는 경로는 열지 않는다.
        assertNull(files.folder(null)); assertNull(files.folder("")); assertNull(files.folder("/")); assertNull(files.folder("Download/../Android/"))
        assertEquals("primary:Pictures/NotchBridge", files.documentId("Pictures/NotchBridge"))
        assertEquals("/storage/emulated/0/Download/NotchBridge", files.absolutePath("/storage/emulated/0/", "Download/NotchBridge"))
        // 신뢰한 기기의 파일은 묻지 않고 받는다 — 처음 보는 기기·차단한 기기·지문이 어긋난 요청은 아니다.
        val level = com.nixuslab.notchbridge.core.server.TrustLevel.entries
        for (l in level) for (mismatch in listOf(false, true)) {
            assertEquals(l == com.nixuslab.notchbridge.core.server.TrustLevel.TRUSTED && !mismatch, com.nixuslab.notchbridge.core.server.acceptsWithoutAsking(l, mismatch))
        }
    }
}
