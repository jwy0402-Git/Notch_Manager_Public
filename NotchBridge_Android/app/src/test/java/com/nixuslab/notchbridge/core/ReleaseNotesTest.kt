package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.ui.ReleaseNotes
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** v0.1.3 B6 릴리스 노트: 머리말 규칙(Mac·Windows와 같음)과, 저장소 RELEASES.md에 이 빌드 항목이 있는지. */
class ReleaseNotesTest {
    @Test
    fun parsesEntriesAndDisplayLines() {
        val md = "# History\n\n## v9.9.9_B2 — 제목 둘\n\n- 상태: 게시\n  이어짐\n- 추가: `기능` **강조**\n  - 하위\n\n## v9.9.9_B1\n- 게시: 예전\n"
        val e = ReleaseNotes.parse(md)
        assertEquals(listOf("v9.9.9_B2", "v9.9.9_B1"), e.map { it.id })
        assertEquals("제목 둘", e[0].title)
        assertEquals(4, e[0].lines.size)
        assertEquals("• 상태: 게시", ReleaseNotes.displayLine(e[0].lines[0]))
        assertEquals("    이어짐", ReleaseNotes.displayLine(e[0].lines[1]))
        assertEquals("• 추가: 기능 강조", ReleaseNotes.displayLine(e[0].lines[2]))
        assertEquals("    ◦ 하위", ReleaseNotes.displayLine(e[0].lines[3]))
        assertEquals(null, ReleaseNotes.currentId("0.1.3", 0))
        assertEquals("v0.1.3_B6", ReleaseNotes.currentId("0.1.3", 6))
    }

    @Test
    fun repositoryReleaseNotesHaveThisBuild() {
        var dir: File? = File("").absoluteFile
        var md: File? = null
        while (dir != null && md == null) {
            md = File(dir, "Notch_Management/RELEASES.md").takeIf { it.exists() }
            dir = dir.parentFile
        }
        val entries = ReleaseNotes.parse(md!!.readText())
        val cur = entries.firstOrNull { it.id == ReleaseNotes.currentId() }
        assertNotNull("RELEASES.md has an entry for ${ReleaseNotes.currentId()}", cur)
        assertTrue(cur!!.title.isNotEmpty() && cur.lines.isNotEmpty())
    }
}
