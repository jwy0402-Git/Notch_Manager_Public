package com.nixuslab.notchbridge.ui.glass

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.unit.dp

/** 선으로 그린 작은 아이콘(24dp 격자). 아이콘 라이브러리 의존성을 늘리지 않으려고 직접 정의한다. */
object NbIcons {
    private fun line(name: String, block: PathBuilder.() -> Unit): ImageVector =
        ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f).apply {
            path(
                fill = null, stroke = SolidColor(Color.Black), strokeLineWidth = 2f,
                strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round, pathFillType = PathFillType.NonZero,
                pathBuilder = block,
            )
        }.build()

    val Home: ImageVector by lazy {
        line("home") {
            moveTo(4f, 11f); lineTo(12f, 4f); lineTo(20f, 11f)
            moveTo(6f, 10f); lineTo(6f, 20f); lineTo(18f, 20f); lineTo(18f, 10f)
        }
    }

    /** 위·아래 화살표(전송). */
    val Transfers: ImageVector by lazy {
        line("transfers") {
            moveTo(8f, 20f); lineTo(8f, 5f)
            moveTo(4f, 9f); lineTo(8f, 5f); lineTo(12f, 9f)
            moveTo(16f, 4f); lineTo(16f, 19f)
            moveTo(12f, 15f); lineTo(16f, 19f); lineTo(20f, 15f)
        }
    }

    /** 시계(기록). */
    val History: ImageVector by lazy {
        line("history") {
            moveTo(21f, 12f)
            arcTo(9f, 9f, 0f, true, true, 3f, 12f)
            arcTo(9f, 9f, 0f, true, true, 21f, 12f)
            moveTo(12f, 7f); lineTo(12f, 12f); lineTo(15.5f, 14f)
        }
    }

    val More: ImageVector by lazy {
        line("more") {
            for (y in listOf(5.5f, 12f, 18.5f)) {
                moveTo(12f, y); lineTo(12.01f, y)
            }
        }
    }

    val ArrowUp: ImageVector by lazy {
        line("up") {
            moveTo(12f, 20f); lineTo(12f, 5f)
            moveTo(6f, 11f); lineTo(12f, 5f); lineTo(18f, 11f)
        }
    }

    val ArrowDown: ImageVector by lazy {
        line("down") {
            moveTo(12f, 4f); lineTo(12f, 19f)
            moveTo(6f, 13f); lineTo(12f, 19f); lineTo(18f, 13f)
        }
    }

    /** 활동(위·아래 화살표 — 보냄·받음). */
    val Activity: ImageVector get() = Transfers

    /** 기기(노트북 + 휴대폰). */
    val Devices: ImageVector by lazy {
        line("devices") {
            moveTo(4f, 6f); lineTo(15f, 6f); lineTo(15f, 14f); lineTo(4f, 14f); close()
            moveTo(2.5f, 18f); lineTo(13f, 18f)
            moveTo(17f, 9f); lineTo(21.5f, 9f); lineTo(21.5f, 19f); lineTo(17f, 19f); close()
        }
    }

    /** 텍스트(말풍선 속 줄). */
    val Text: ImageVector by lazy {
        line("text") {
            moveTo(4f, 5f); lineTo(20f, 5f); lineTo(20f, 16f); lineTo(11f, 16f); lineTo(7f, 20f); lineTo(7f, 16f); lineTo(4f, 16f); close()
            moveTo(8f, 9f); lineTo(16f, 9f)
            moveTo(8f, 12.5f); lineTo(13f, 12.5f)
        }
    }
}
