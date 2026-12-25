package network.erth.wallet.ui.components

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.govern.AllocationSlice
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

/**
 * Colorblind-safe categorical 8-color chart palette matching iOS `Palette.Series`.
 */
val CHART_SERIES_COLORS = listOf(
    Color(0xFF2A78D6),
    Color(0xFFEB6834),
    Color(0xFF1BAF7A),
    Color(0xFFEDA100),
    Color(0xFFE87BA4),
    Color(0xFF008300),
    Color(0xFF4A3AA7),
    Color(0xFFE34948),
)

fun chartSeriesColor(index: Int): Color = CHART_SERIES_COLORS[index % CHART_SERIES_COLORS.size]

/**
 * A share of a whole, as a ring.
 *
 * Uses the unified colorblind-safe [CHART_SERIES_COLORS] with hairline arc gaps
 * matching iOS `PieChart.swift`.
 */
@Composable
fun PieChart(
    slices: List<AllocationSlice>,
    modifier: Modifier = Modifier,
    /** Written in the hole only when empty/loading; null when populated. */
    centreLabel: String? = null,
) {
    val total = slices.sumOf { it.percent }.coerceAtLeast(1)

    val progress by animateFloatAsState(
        targetValue = 1f,
        animationSpec = tween(500),
        label = "pie",
    )

    Box(modifier.size(PIE_SIZE), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(PIE_SIZE)) {
            val stroke = PIE_STROKE.toPx()
            val inset = stroke / 2f
            val arcSize = Size(size.width - stroke, size.height - stroke)
            val radius = arcSize.width / 2f
            val gapDeg = if (slices.size > 1 && radius > 0f) {
                (2.dp.toPx() / (2.0 * Math.PI * radius) * 360.0).toFloat()
            } else {
                0f
            }
            var start = -90f // twelve o'clock, where a reader starts
            slices.forEachIndexed { i, slice ->
                val sweep = 360f * slice.percent / total.toFloat() * progress
                val inner = if (sweep > gapDeg) sweep - gapDeg else sweep
                drawArc(
                    color = chartSeriesColor(i),
                    startAngle = start,
                    sweepAngle = inner,
                    useCenter = false,
                    topLeft = Offset(inset, inset),
                    size = arcSize,
                    style = Stroke(width = stroke, cap = StrokeCap.Butt),
                )
                start += sweep
            }
        }
        if (centreLabel != null) {
            Text(
                text = centreLabel,
                style = EarthTypography.textSm,
                color = EarthColors.Text.textTertiary,
            )
        }
    }
}

/**
 * The chart's key.
 *
 * Separate from the chart so a caller can put it beside or beneath depending on
 * width. Dots reuse [chartSeriesColor], tying each row to its arc.
 */
@Composable
fun PieLegend(
    slices: List<AllocationSlice>,
    modifier: Modifier = Modifier,
    /** Options with no votes: folded behind a toggle (anyone can list one, so there may be many). */
    unfunded: List<AllocationSlice> = emptyList(),
    /** Opens a row's option; null leaves the rows inert. */
    onOpen: ((AllocationSlice) -> Unit)? = null,
) {
    val dimens = EarthTheme.dimens
    var showUnfunded by remember { mutableStateOf(false) }
    Column(modifier) {
        slices.forEachIndexed { i, slice -> LegendRow(slice, chartSeriesColor(i), onOpen) }
        if (unfunded.isNotEmpty()) {
            if (showUnfunded) unfunded.forEach { LegendRow(it, EarthColors.Surfaces.bgTertiary, onOpen) }
            Text(
                if (showUnfunded) "Hide options with no votes" else "Show ${unfunded.size} with no votes",
                style = EarthTypography.textSm,
                fontWeight = FontWeight.SemiBold,
                color = EarthAccent.ink,
                modifier = Modifier.clickable { showUnfunded = !showUnfunded }.padding(vertical = dimens.space8),
            )
        }
        if (slices.isEmpty() && unfunded.isEmpty()) {
            Spacer(Modifier.height(dimens.space8))
            Text(
                text = "Nothing allocated.",
                style = EarthTypography.textSm,
                color = EarthColors.Text.textTertiary,
            )
        }
    }
}

/** A legend row: dot, the option's name with what it is under it, its share. */
@Composable
private fun LegendRow(slice: AllocationSlice, dot: Color, onOpen: ((AllocationSlice) -> Unit)?) {
    val dimens = EarthTheme.dimens
    Row(
        Modifier
            .fillMaxWidth()
            .then(if (onOpen != null) Modifier.clickable { onOpen(slice) } else Modifier)
            .padding(vertical = dimens.space8),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(10.dp).background(dot, CircleShape))
        Spacer(Modifier.padding(horizontal = dimens.space4))
        Column(Modifier.weight(1f)) {
            Text(
                text = slice.name,
                style = EarthTypography.textSm,
                color = EarthColors.Text.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (slice.source.isNotEmpty()) {
                Text(slice.source, style = EarthTypography.textXs, color = EarthColors.Text.textTertiary, maxLines = 1)
            }
        }
        Text(
            text = "${slice.percent}%",
            style = EarthTypography.textSm,
            fontWeight = FontWeight.SemiBold,
            color = EarthColors.Text.textSecondary,
        )
        if (onOpen != null) {
            Spacer(Modifier.padding(horizontal = dimens.space2))
            Text("›", style = EarthTypography.textLg, color = EarthColors.Text.textTertiary)
        }
    }
}

private val PIE_SIZE = 180.dp
private val PIE_STROKE = 34.dp

/** Steps down the accent so adjacent slices separate without a second hue. */
internal fun Color.stepped(index: Int): Color =
    copy(alpha = (1f - index * 0.16f).coerceAtLeast(0.28f))
