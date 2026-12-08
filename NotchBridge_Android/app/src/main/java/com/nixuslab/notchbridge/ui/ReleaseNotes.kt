package com.nixuslab.notchbridge.ui

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/**
 * 릴리스 노트(v0.1.3 B6) — 저장소의 `Notch_Management/RELEASES.md`를 빌드 때 APK 자산으로 넣고(내용을 만들지 않음),
 * 머리말 `## v<버전>_B<빌드> — 제목` 단위로 나눈다. Mac `ReleaseNotesParser`·Windows `release_notes`와 같은 머리말 규칙.
 */
object ReleaseNotes {
    data class Entry(val id: String, val title: String, val lines: List<String>)

    const val ASSET = "RELEASES.md"

    fun parse(markdown: String): List<Entry> {
        val out = ArrayList<Entry>()
        var lines = ArrayList<String>()
        var head: Pair<String, String>? = null
        fun flush() { head?.let { out += Entry(it.first, it.second, lines) } }
        for (line in markdown.lines()) {
            if (line.startsWith("## ")) {
                val h = line.removePrefix("## ")
                val id = h.substringBefore(" — ").trim()
                if (id.startsWith("v") && id.contains("_B")) {
                    flush()
                    head = id to (if (h.contains(" — ")) h.substringAfter(" — ").trim() else "")
                    lines = ArrayList()
                    continue
                }
            }
            if (head != null && line.isNotBlank()) lines += line
        }
        flush()
        return out
    }

    /** 이 앱의 릴리스 식별자("v0.1.3_B6"). 개발 빌드는 null. */
    fun currentId(versionName: String = com.nixuslab.notchbridge.BuildConfig.VERSION_NAME, build: Int = com.nixuslab.notchbridge.BuildConfig.NB_RELEASE_BUILD): String? =
        if (build > 0) "v${versionName}_B$build" else null

    /** 화면용 한 줄: 머리 기호·들여쓰기를 글머리로, 강조 기호는 뺀다. */
    fun displayLine(line: String): String {
        val clean = line.replace("**", "").replace("`", "")
        val indent = clean.length - clean.trimStart().length
        val body = clean.trimStart()
        return when {
            body.startsWith("- ") && indent == 0 -> "• " + body.removePrefix("- ")
            body.startsWith("- ") -> "    ".repeat(indent / 2) + "◦ " + body.removePrefix("- ")
            else -> "    ".repeat(maxOf(1, indent / 2)) + body
        }
    }

    fun load(context: Context): List<Entry> =
        runCatching { context.assets.open(ASSET).bufferedReader().use { parse(it.readText()) } }.getOrDefault(emptyList())
}

/** 버전 표기를 누르면 여는 창: 이 빌드 항목 + 이전 빌드 몇 개(가까운 항목으로 대신하지 않는다). */
@Composable
fun ReleaseNotesDialog(entries: List<ReleaseNotes.Entry>, onDismiss: () -> Unit) {
    val id = ReleaseNotes.currentId()
    val index = entries.indexOfFirst { it.id == id }
    var showEarlier by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("릴리스 노트 — NotchBridge ${Format.versionLabel()}") },
        text = {
            Column(Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (index < 0) {
                    Text("이 빌드의 릴리스 노트 항목이 없습니다(개발 빌드이거나 기록 전).", color = MaterialTheme.colorScheme.error)
                } else {
                    val e = entries[index]
                    Text("${e.id} — ${e.title}", fontWeight = FontWeight.SemiBold)
                    e.lines.forEach { Text(ReleaseNotes.displayLine(it), style = MaterialTheme.typography.bodySmall) }
                }
                val earlier = entries.drop(if (index < 0) 0 else index + 1).take(5)
                if (earlier.isNotEmpty()) {
                    TextButton(onClick = { showEarlier = !showEarlier }) { Text(if (showEarlier) "이전 빌드 접기" else "이전 빌드 ${earlier.size}개 보기") }
                    if (showEarlier) earlier.forEach { e ->
                        Text("${e.id} — ${e.title}", fontWeight = FontWeight.SemiBold)
                        e.lines.forEach { Text(ReleaseNotes.displayLine(it), style = MaterialTheme.typography.bodySmall) }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("닫기") } },
    )
}
