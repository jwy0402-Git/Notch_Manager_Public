package com.nixuslab.notchbridge.core.deck

import kotlinx.serialization.Serializable

/**
 * Control Deck(v0.1.4 B1) — 태블릿에서 Mac·PC를 다루는 판. 배치는 이 기기가 갖고(호스트마다 하나), 실행은 호스트가 한다.
 * 이 기기는 "무엇을"만 보낸다(종류 + 대상) — 계약 `NotchBridge_Shared/contracts/deck.json`, Mac은 `BridgeDeck.swift`.
 */
object DeckPaths {
    const val CATALOG = "/api/notchbridge/v1/workspace/deck"
    const val STATS = "$CATALOG/stats"
    const val RUN = "$CATALOG/run"
    const val ICON = "$CATALOG/icon/"
}

@Serializable
data class DeckAction(val kind: String, val target: String) {
    companion object {
        const val APP = "app"
        const val URL = "url"
        const val KEYS = "keys"
        const val MEDIA = "media"
        const val SYSTEM = "system"
        val MEDIA_KEYS = listOf("playPause", "next", "previous", "volumeUp", "volumeDown", "mute")
        val SYSTEM_ACTIONS = listOf("lockScreen", "sleepDisplay")

        /** 호스트가 읽을 수 있는 동작인가(보내기 전에 같은 규칙으로 확인한다 — 편집 화면의 입력 검사). */
        fun isValid(action: DeckAction): Boolean = when (action.kind) {
            APP -> action.target.isNotEmpty() && action.target.length <= 255 && !action.target.contains('/') && !action.target.contains('\\') && !action.target.contains("..")
            URL -> action.target.length <= 2048 && Regex("^https?://[^/\\s?#]+.*$", RegexOption.IGNORE_CASE).matches(action.target) && action.target.none { it.isWhitespace() }
            KEYS -> DeckChord.parse(action.target) != null
            MEDIA -> action.target in MEDIA_KEYS
            SYSTEM -> action.target in SYSTEM_ACTIONS
            else -> false
        }
    }
}

/** 단축키 하나: 보조 키들 + 키 하나. 표기는 소문자, "+"로 잇고, 보조 키는 ctrl · alt · shift · meta 순서(meta = Mac의 ⌘, Windows의 ⊞). */
data class DeckChord(val control: Boolean = false, val alt: Boolean = false, val shift: Boolean = false, val meta: Boolean = false, val key: String) {
    val canonical: String
        get() = (listOfNotNull("ctrl".takeIf { control }, "alt".takeIf { alt }, "shift".takeIf { shift }, "meta".takeIf { meta }) + key).joinToString("+")

    /** 사람이 읽는 표기 — Mac이면 기호(⌃⌥⇧⌘), 아니면 이름. */
    fun display(mac: Boolean): String {
        val name = when (key) {
            "enter" -> "↩"; "tab" -> "⇥"; "space" -> "Space"; "escape" -> "Esc"; "backspace" -> "⌫"; "delete" -> "Del"
            "up" -> "↑"; "down" -> "↓"; "left" -> "←"; "right" -> "→"
            "minus" -> "-"; "equal" -> "="; "comma" -> ","; "period" -> "."; "slash" -> "/"; "semicolon" -> ";"; "quote" -> "'"
            "bracketleft" -> "["; "bracketright" -> "]"; "backslash" -> "\\"; "grave" -> "`"
            else -> key.replaceFirstChar { it.uppercase() }
        }
        return if (mac) (if (control) "⌃" else "") + (if (alt) "⌥" else "") + (if (shift) "⇧" else "") + (if (meta) "⌘" else "") + name
        else (listOfNotNull("Ctrl".takeIf { control }, "Alt".takeIf { alt }, "Shift".takeIf { shift }, "Win".takeIf { meta }) + name).joinToString("+")
    }

    companion object {
        private val NAMED = setOf("enter", "tab", "space", "escape", "backspace", "delete", "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
            "minus", "equal", "comma", "period", "slash", "semicolon", "quote", "bracketleft", "bracketright", "backslash", "grave")

        fun isKey(name: String): Boolean {
            if (name in NAMED) return true
            if (name.length == 1) return name[0] in 'a'..'z' || name[0] in '0'..'9'
            if (name.startsWith("f")) { val n = name.drop(1).toIntOrNull() ?: return false; return n.toString() == name.drop(1) && n in 1..24 }
            return false
        }

        /** "Cmd + Shift + 4" 같은 표기를 읽는다. 키가 없거나 둘이거나, 보조 키가 겹치거나, 모르는 이름이면 null. */
        fun parse(text: String): DeckChord? {
            var control = false; var alt = false; var shift = false; var meta = false; var key = ""
            for (raw in text.split("+")) {
                when (val token = raw.trim().lowercase()) {
                    "ctrl", "control" -> { if (control) return null; control = true }
                    "alt", "option", "opt" -> { if (alt) return null; alt = true }
                    "shift" -> { if (shift) return null; shift = true }
                    "meta", "cmd", "command", "win", "super" -> { if (meta) return null; meta = true }
                    else -> { if (key.isNotEmpty() || !isKey(token)) return null; key = token }
                }
            }
            return if (key.isEmpty()) null else DeckChord(control, alt, shift, meta, key)
        }
    }
}

@Serializable
data class DeckApp(val id: String, val name: String, val running: Boolean? = null)

/** `GET …/workspace/deck` — 그 호스트에서 고를 수 있는 것. */
@Serializable
data class DeckCatalog(
    val version: Int = 0,
    val platform: String = "",
    val hostAlias: String = "",
    val apps: List<DeckApp> = emptyList(),
    val media: List<String> = emptyList(),
    val system: List<String> = emptyList(),
    val keys: Boolean = false,
)

/** `GET …/workspace/deck/stats` — 빠진 값은 "알 수 없음". */
@Serializable
data class DeckStats(
    val cpu: Double? = null,
    val memoryUsed: Long? = null,
    val memoryTotal: Long? = null,
    val diskFree: Long? = null,
    val diskTotal: Long? = null,
    val battery: Double? = null,
    val charging: Boolean? = null,
    val uptimeSeconds: Long? = null,
    val frontApp: String? = null,
)

@Serializable
data class DeckRunResult(val ok: Boolean = false, val message: String? = null)

/** 판의 칸 하나: 동작 버튼이거나 상태 표시. */
@Serializable
data class DeckWidget(
    val id: String,
    val label: String,
    /** 동작 버튼이면 있다. */
    val action: DeckAction? = null,
    /** 상태 표시면 있다: cpu · memory · disk · battery · frontApp. */
    val stat: String? = null,
) {
    companion object {
        val STATS = listOf("cpu", "memory", "disk", "battery", "frontApp")
    }
}

/** 호스트 하나의 판. */
@Serializable
data class DeckProfile(val widgets: List<DeckWidget> = emptyList()) {
    fun adding(widget: DeckWidget) = copy(widgets = widgets + widget)
    fun removing(id: String) = copy(widgets = widgets.filterNot { it.id == id })
    fun renaming(id: String, label: String) = copy(widgets = widgets.map { if (it.id == id) it.copy(label = label) else it })

    /** [id]의 칸을 [offset]칸 옮긴다(끝에서는 멈춘다). */
    fun moving(id: String, offset: Int): DeckProfile {
        val from = widgets.indexOfFirst { it.id == id }
        if (from < 0) return this
        val to = (from + offset).coerceIn(0, widgets.lastIndex)
        if (to == from) return this
        val next = widgets.toMutableList()
        next.add(to, next.removeAt(from))
        return copy(widgets = next)
    }

    companion object {
        /** 처음 여는 호스트의 기본 판 — 사용자가 바로 고칠 수 있다. */
        fun default(platform: String, newId: () -> String): DeckProfile {
            val mac = platform != "windows"
            fun keys(label: String, target: String) = DeckWidget(newId(), label, DeckAction(DeckAction.KEYS, target))
            fun media(label: String, target: String) = DeckWidget(newId(), label, DeckAction(DeckAction.MEDIA, target))
            return DeckProfile(listOf(
                DeckWidget(newId(), "CPU", stat = "cpu"),
                DeckWidget(newId(), "메모리", stat = "memory"),
                DeckWidget(newId(), "배터리", stat = "battery"),
                DeckWidget(newId(), "지금 앱", stat = "frontApp"),
                media("재생 · 일시정지", "playPause"), media("이전 곡", "previous"), media("다음 곡", "next"),
                media("음량 −", "volumeDown"), media("음량 +", "volumeUp"), media("음소거", "mute"),
                if (mac) keys("Mission Control", "ctrl+up") else keys("작업 보기", "meta+tab"),
                if (mac) keys("Spotlight", "meta+space") else keys("바탕 화면", "meta+d"),
                keys("복사", if (mac) "meta+c" else "ctrl+c"), keys("붙여넣기", if (mac) "meta+v" else "ctrl+v"),
                keys("실행 취소", if (mac) "meta+z" else "ctrl+z"),
                DeckWidget(newId(), "화면 잠금", DeckAction(DeckAction.SYSTEM, "lockScreen")),
            ))
        }
    }
}

/** 저장되는 전체: 호스트 지문 → 판. */
@Serializable
data class DeckLayouts(val profiles: Map<String, DeckProfile> = emptyMap())

object DeckFormat {
    fun percent(value: Double?): String = value?.let { "${(it.coerceIn(0.0, 1.0) * 100).toInt()}%" } ?: "—"

    fun bytes(value: Long?): String {
        if (value == null || value < 0) return "—"
        val gb = value / 1_073_741_824.0
        return if (gb >= 10) "${gb.toInt()}GB" else if (gb >= 1) String.format(java.util.Locale.US, "%.1fGB", gb) else "${value / 1_048_576}MB"
    }

    /** 상태 칸에 보일 값. */
    fun stat(kind: String, s: DeckStats?): String = when {
        s == null -> "—"
        kind == "cpu" -> percent(s.cpu)
        kind == "memory" -> if (s.memoryUsed != null && s.memoryTotal != null && s.memoryTotal > 0) "${bytes(s.memoryUsed)} / ${bytes(s.memoryTotal)}" else "—"
        kind == "disk" -> if (s.diskFree != null) "${bytes(s.diskFree)} 남음" else "—"
        kind == "battery" -> if (s.battery == null) "전원 연결" else percent(s.battery) + if (s.charging == true) " ⚡" else ""
        kind == "frontApp" -> s.frontApp ?: "—"
        else -> "—"
    }
}
