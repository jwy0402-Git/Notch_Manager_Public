package com.nixuslab.notchbridge.ui.theme

import android.provider.Settings
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.Hyphens
import androidx.compose.ui.text.style.LineBreak

/**
 * NotchBridge 테마(v0.1.3 B8): Material 3의 ColorScheme·Typography·Shapes를 그대로 쓰되 값은 [NbColors] 고정 팔레트에서 만든다.
 * 창(AlertDialog)·메뉴는 불투명한 overlay 면을 쓴다(Level 4) — 겹친 내용 위에서도 글자가 읽힌다.
 */
@Composable
fun NbTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val colors = if (dark) NbDarkColors else NbLightColors
    val ctx = LocalContext.current
    val reduced = remember {
        runCatching { Settings.Global.getFloat(ctx.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }.getOrDefault(false)
    }
    CompositionLocalProvider(LocalNbColors provides colors, LocalNbReducedMotion provides reduced) {
        MaterialTheme(colorScheme = schemeOf(colors), typography = NbTypography, shapes = NbShapes, content = content)
    }
}

private fun schemeOf(c: NbColors): ColorScheme {
    // 반투명 유리 색을 배경 위에 얹은 불투명 값 — Material 구성 요소(칩·내비게이션 표시)의 채움에 쓴다.
    val active = c.glassActive.compositeOver(c.surfaceBase)
    val functional = c.glassFunctional.compositeOver(c.surfaceBackground)
    val outline = c.textTertiary
    val outlineVariant = c.borderSubtle.compositeOver(c.surfaceBase)
    return if (c.isDark) {
        darkColorScheme(
            primary = c.actionPrimary, onPrimary = c.onActionPrimary,
            primaryContainer = active, onPrimaryContainer = c.textPrimary,
            secondary = c.actionSecondary, onSecondary = c.onActionPrimary,
            secondaryContainer = active, onSecondaryContainer = c.textPrimary,
            tertiary = c.statusConnected, onTertiary = c.onActionPrimary,
            background = c.surfaceBackground, onBackground = c.textPrimary,
            surface = c.surfaceBase, onSurface = c.textPrimary,
            surfaceVariant = functional, onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = c.surfaceBackground, surfaceContainerLow = c.surfaceBase,
            surfaceContainer = c.glassOverlay, surfaceContainerHigh = c.glassOverlay, surfaceContainerHighest = functional,
            error = c.actionDestructive, onError = c.onActionPrimary,
            errorContainer = Color(0xFF5C1D18), onErrorContainer = Color(0xFFFFDAD6),
            outline = outline, outlineVariant = outlineVariant,
        )
    } else {
        lightColorScheme(
            primary = c.actionPrimary, onPrimary = c.onActionPrimary,
            primaryContainer = active, onPrimaryContainer = c.textPrimary,
            secondary = c.actionSecondary, onSecondary = c.onActionPrimary,
            secondaryContainer = active, onSecondaryContainer = c.textPrimary,
            tertiary = c.statusConnected, onTertiary = c.onActionPrimary,
            background = c.surfaceBackground, onBackground = c.textPrimary,
            surface = c.surfaceBase, onSurface = c.textPrimary,
            surfaceVariant = functional, onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = Color.White, surfaceContainerLow = c.surfaceBase,
            surfaceContainer = c.glassOverlay, surfaceContainerHigh = c.glassOverlay, surfaceContainerHighest = Color(0xFFE4E9F1),
            error = c.actionDestructive, onError = c.onActionPrimary,
            errorContainer = Color(0xFFFFDAD6), onErrorContainer = Color(0xFF410E0B),
            outline = outline, outlineVariant = outlineVariant,
        )
    }
}

/**
 * 글자 체계: Material 3 기본 크기를 유지하고(글자를 줄여 줄바꿈을 숨기지 않는다) 제목 굵기와 줄바꿈 방식만 정한다.
 * 한국어는 낱말(띄어쓰기) 단위로 끊기도록 단순 줄바꿈 + 하이픈 없음.
 */
private val NbTypography: Typography = Typography().let { t ->
    fun androidx.compose.ui.text.TextStyle.kr(weight: FontWeight? = null) =
        // 글꼴은 시스템 UI 글꼴(sans-serif)을 명시한다(v0.1.3 B11) — 앱이 세리프 글꼴을 고르지 않는다는 뜻을 코드에 남긴다.
        // 휴대폰의 "글꼴 스타일" 설정이 시스템 글꼴 자체를 바꾸면 그 글꼴로 보인다(사용자의 선택을 따른다).
        copy(fontFamily = androidx.compose.ui.text.font.FontFamily.SansSerif, fontWeight = weight ?: fontWeight, lineBreak = LineBreak.Simple, hyphens = Hyphens.None)
    Typography(
        displayLarge = t.displayLarge.kr(), displayMedium = t.displayMedium.kr(), displaySmall = t.displaySmall.kr(),
        headlineLarge = t.headlineLarge.kr(FontWeight.Bold), headlineMedium = t.headlineMedium.kr(FontWeight.Bold),
        headlineSmall = t.headlineSmall.kr(FontWeight.Bold),
        titleLarge = t.titleLarge.kr(FontWeight.SemiBold), titleMedium = t.titleMedium.kr(FontWeight.SemiBold),
        titleSmall = t.titleSmall.kr(FontWeight.SemiBold),
        bodyLarge = t.bodyLarge.kr(), bodyMedium = t.bodyMedium.kr(), bodySmall = t.bodySmall.kr(),
        labelLarge = t.labelLarge.kr(FontWeight.SemiBold), labelMedium = t.labelMedium.kr(), labelSmall = t.labelSmall.kr(),
    )
}

private val NbShapes = Shapes(
    extraSmall = RoundedCornerShape(NbRadius.small),
    small = RoundedCornerShape(NbRadius.small),
    medium = RoundedCornerShape(NbRadius.medium),
    large = RoundedCornerShape(NbRadius.large),
    extraLarge = RoundedCornerShape(NbRadius.large),
)
