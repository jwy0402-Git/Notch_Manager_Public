package com.nixuslab.notchbridge.ui.glass

import android.os.Build
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.FlowRowScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.nixuslab.notchbridge.ui.theme.Nb

/** 유리 단계(지시서 §5.2): Level 1 Subtle · Level 2 Functional · Level 3 Active · Level 4 Overlay. */
enum class GlassLevel { Subtle, Functional, Active, Overlay }

/**
 * Level 0 배경: 차분한 세로 그러데이션. Android 12+(API 31)에서만 장식용 빛 번짐 두 개를 흐리게 얹는다 —
 * 흐림은 이 장식 층에만 쓰고 내용(카드·글자)에는 쓰지 않는다. 그 아래 버전은 그러데이션만.
 */
@Composable
fun GlassBackground(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    val c = Nb.colors
    Box(modifier.fillMaxSize().background(Brush.verticalGradient(listOf(c.surfaceBackground, c.surfaceBackgroundEnd)))) {
        if (Build.VERSION.SDK_INT >= 31) {
            Canvas(Modifier.matchParentSize().blur(72.dp)) {
                drawCircle(c.decorA, radius = size.width * 0.45f, center = Offset(size.width * 0.9f, size.height * 0.08f))
                drawCircle(c.decorB, radius = size.width * 0.40f, center = Offset(size.width * 0.05f, size.height * 0.62f))
            }
        }
        content()
    }
}

/**
 * 유리 카드: 반투명 면 + 1dp 테두리(윗변이 밝은 edge highlight). 실제 backdrop blur는 쓰지 않는다(지시서 §6.7의 대체 경로).
 * Active는 선택된 기기·진행 중인 작업에만 쓴다.
 */
@Composable
fun GlassCard(
    modifier: Modifier = Modifier,
    level: GlassLevel = GlassLevel.Functional,
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val c = Nb.colors
    val target = when (level) {
        GlassLevel.Subtle -> c.glassSubtle
        GlassLevel.Functional -> c.glassFunctional
        GlassLevel.Active -> c.glassActive
        GlassLevel.Overlay -> c.glassOverlay
    }
    val fill by animateColorAsState(target, tween(Nb.duration), label = "glass")
    val shape = RoundedCornerShape(if (level == GlassLevel.Subtle) Nb.radius.medium else Nb.radius.large)
    val border = if (level == GlassLevel.Active) Brush.verticalGradient(listOf(c.borderActive, c.borderActive))
    else Brush.verticalGradient(listOf(c.edgeHighlight, c.borderSubtle))
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(fill)
            .border(if (level == GlassLevel.Active) 1.5.dp else 1.dp, border, shape)
            .let { if (onClick != null) it.clickable(onClick = onClick) else it }
            .padding(Nb.spacing.lg),
        verticalArrangement = Arrangement.spacedBy(Nb.spacing.sm),
        content = content,
    )
}

/** 상태 표시(점 + 한 줄 글자). 글자는 줄바꿈하지 않고, 자리가 모자라면 말줄임. */
@Composable
fun StatusPill(text: String, color: Color, modifier: Modifier = Modifier) {
    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(color.copy(alpha = if (Nb.colors.isDark) 0.18f else 0.12f))
            .padding(horizontal = 10.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Box(Modifier.size(8.dp).clip(CircleShape).background(color))
        Text(
            text, color = color, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold,
            maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis,
        )
    }
}

enum class NbButtonKind { Primary, Secondary, Quiet, Destructive }

/**
 * 버튼: 글자는 항상 한 줄(maxLines = 1, softWrap = false) — 좁은 자리에서 글자 단위로 꺾이지 않고 말줄임된다.
 * Primary는 화면에서 가장 중요한 동작 하나에만, Destructive는 눈에 덜 띄는 글자 버튼으로만 쓴다(삭제를 보내기와 같은 무게로 두지 않는다).
 */
@Composable
fun NbButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    kind: NbButtonKind = NbButtonKind.Quiet,
    enabled: Boolean = true,
) {
    val label: @Composable () -> Unit = { Text(text, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis) }
    when (kind) {
        NbButtonKind.Primary -> Button(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        NbButtonKind.Secondary -> OutlinedButton(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        NbButtonKind.Quiet -> TextButton(onClick = onClick, modifier = modifier, enabled = enabled) { label() }
        NbButtonKind.Destructive -> TextButton(
            onClick = onClick, modifier = modifier, enabled = enabled,
            colors = ButtonDefaults.textButtonColors(contentColor = Nb.colors.actionDestructive),
        ) { label() }
    }
}

/** 동작 버튼 묶음: 한 줄에 다 들어가지 않으면 다음 줄로 넘긴다(버튼을 좁혀 글자를 꺾지 않는다). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ActionRow(modifier: Modifier = Modifier, alignEnd: Boolean = false, content: @Composable FlowRowScope.() -> Unit) {
    FlowRow(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(Nb.spacing.xs, if (alignEnd) Alignment.End else Alignment.Start),
        verticalArrangement = Arrangement.spacedBy(Nb.spacing.xs),
        content = content,
    )
}

/** 구역 제목 + 동작. 제목은 한 줄, 동작은 자리가 모자라면 제목 아래 줄로 넘어간다. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SectionHeader(title: String, modifier: Modifier = Modifier, actions: @Composable FlowRowScope.() -> Unit = {}) {
    FlowRow(
        modifier = modifier.fillMaxWidth().padding(top = Nb.spacing.lg, bottom = Nb.spacing.xs),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalArrangement = Arrangement.Center,
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title, style = MaterialTheme.typography.titleMedium, color = Nb.colors.textPrimary,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(vertical = Nb.spacing.sm),
        )
        FlowRow(horizontalArrangement = Arrangement.spacedBy(Nb.spacing.xs), content = actions)
    }
}

/** 안내·빈 상태 문장(본문보다 한 단계 약하게). */
@Composable
fun Hint(text: String, modifier: Modifier = Modifier, color: Color = Nb.colors.textSecondary) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = color, modifier = modifier)
}
