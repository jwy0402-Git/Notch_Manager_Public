package com.nixuslab.notchbridge.ui.theme

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Sculpted Glass 의미 토큰(v0.1.3 B8, 지시서 §5.3). 이름은 Windows와 같은 뜻을 쓰고 값만 플랫폼에 맞춘다.
 * 밝은 화면 = frosted glass(밝은 반투명 면), 어두운 화면 = smoked glass(어두운 반투명 면).
 * 표면 색은 고정 팔레트다 — 기기 배경화면 색(dynamic color)을 쓰지 않아 글자 대비가 기기마다 달라지지 않는다.
 */
@Immutable
data class NbColors(
    val isDark: Boolean,
    // surface.*
    val surfaceBackground: Color,
    val surfaceBackgroundEnd: Color,
    val surfaceBase: Color,
    val glassSubtle: Color,
    val glassFunctional: Color,
    val glassActive: Color,
    val glassOverlay: Color,
    // border.*
    val borderSubtle: Color,
    val borderActive: Color,
    val borderFocus: Color,
    /** 유리 윗변의 옅은 빛(edge highlight). */
    val edgeHighlight: Color,
    // text.*
    val textPrimary: Color,
    val textSecondary: Color,
    val textTertiary: Color,
    // action.*
    val actionPrimary: Color,
    val onActionPrimary: Color,
    val actionSecondary: Color,
    val actionDestructive: Color,
    // status.*
    val statusReady: Color,
    val statusConnected: Color,
    val statusTrusted: Color,
    val statusPending: Color,
    val statusTransferring: Color,
    val statusCompleted: Color,
    val statusFailed: Color,
    /** 배경 장식(흐린 빛 번짐)에만 쓰는 색. */
    val decorA: Color,
    val decorB: Color,
)

val NbLightColors = NbColors(
    isDark = false,
    surfaceBackground = Color(0xFFEEF2F8),
    surfaceBackgroundEnd = Color(0xFFE2E8F2),
    surfaceBase = Color(0xFFF6F8FC),
    glassSubtle = Color(0x8CFFFFFF),
    glassFunctional = Color(0xC7FFFFFF),
    glassActive = Color(0xF0E3EDFF),
    glassOverlay = Color(0xFFFBFCFE),
    borderSubtle = Color(0x1F1B2A44),
    borderActive = Color(0xFF3B6FE0),
    borderFocus = Color(0xFF1746B8),
    edgeHighlight = Color(0xE6FFFFFF),
    textPrimary = Color(0xFF101828),
    textSecondary = Color(0xFF3F4B5E),
    textTertiary = Color(0xFF566275),
    actionPrimary = Color(0xFF2152CC),
    onActionPrimary = Color(0xFFFFFFFF),
    actionSecondary = Color(0xFF1F49B5),
    actionDestructive = Color(0xFFB3261E),
    statusReady = Color(0xFF566275),
    statusConnected = Color(0xFF0B7A53),
    statusTrusted = Color(0xFF2152CC),
    statusPending = Color(0xFF8F5200),
    statusTransferring = Color(0xFF086C93),
    statusCompleted = Color(0xFF0B7A53),
    statusFailed = Color(0xFFB3261E),
    decorA = Color(0x553B6FE0),
    decorB = Color(0x4D36B5A0),
)

val NbDarkColors = NbColors(
    isDark = true,
    surfaceBackground = Color(0xFF0C1016),
    surfaceBackgroundEnd = Color(0xFF121924),
    surfaceBase = Color(0xFF141A24),
    glassSubtle = Color(0x0FFFFFFF),
    glassFunctional = Color(0x1CFFFFFF),
    glassActive = Color(0xB3284683),
    glassOverlay = Color(0xFF1B2230),
    borderSubtle = Color(0x24FFFFFF),
    borderActive = Color(0xFF86AAFF),
    borderFocus = Color(0xFFB4CAFF),
    edgeHighlight = Color(0x33FFFFFF),
    textPrimary = Color(0xFFF2F4F7),
    textSecondary = Color(0xFFC1C8D4),
    textTertiary = Color(0xFF9AA4B4),
    actionPrimary = Color(0xFF93B4FF),
    onActionPrimary = Color(0xFF0A1A3D),
    actionSecondary = Color(0xFFA9C3FF),
    actionDestructive = Color(0xFFFF8F85),
    statusReady = Color(0xFFC1C8D4),
    statusConnected = Color(0xFF56D4A6),
    statusTrusted = Color(0xFF93B4FF),
    statusPending = Color(0xFFF2BC66),
    statusTransferring = Color(0xFF63CBF2),
    statusCompleted = Color(0xFF56D4A6),
    statusFailed = Color(0xFFFF8F85),
    decorA = Color(0x403B6FE0),
    decorB = Color(0x2636B5A0),
)

/** spacing.xs … xl */
object NbSpacing {
    val xs: Dp = 4.dp
    val sm: Dp = 8.dp
    val md: Dp = 12.dp
    val lg: Dp = 16.dp
    val xl: Dp = 24.dp
}

/** radius.small / medium / large */
object NbRadius {
    val small: Dp = 10.dp
    val medium: Dp = 16.dp
    val large: Dp = 22.dp
}

/** motion.* (밀리초). 시스템에서 애니메이션을 끈 사용자는 [reduced]를 쓴다. */
object NbMotion {
    const val fast: Int = 120
    const val normal: Int = 220
    const val reduced: Int = 0
}

val LocalNbColors = staticCompositionLocalOf { NbLightColors }

/** 시스템의 "애니메이션 삭제"(animator duration scale 0)를 따른다. */
val LocalNbReducedMotion = staticCompositionLocalOf { false }

object Nb {
    val colors: NbColors
        @Composable @ReadOnlyComposable get() = LocalNbColors.current
    val spacing = NbSpacing
    val radius = NbRadius
    val motion = NbMotion

    /** 지금 써야 할 전환 시간(줄인 동작이면 0). */
    val duration: Int
        @Composable @ReadOnlyComposable get() = if (LocalNbReducedMotion.current) NbMotion.reduced else NbMotion.normal
}
