package network.erth.wallet.ui.govern

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.valentinilk.shimmer.shimmer
import network.erth.earth.proto.allocation.StreamId
import network.erth.wallet.ui.designsystem.component.ShimmerRectangle
import network.erth.wallet.ui.designsystem.component.rememberEarthShimmer
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme

/** One option in an allocation stream, and the share this wallet gives it. */
data class AllocationSlice(
    val name: String,
    val percent: Int,
    /** The option it is: descriptions may repeat, ids do not. */
    val optionId: Long = -1,
    /** "Built in", or who a listed option pays (OptionInfo.source). */
    val source: String = "",
)

/**
 * Govern B — Dual-Chamber Hero (mirrors iOS GovernScreen).
 *
 * Chamber 1: Caretaker Fund (Obsidian hero card with live mini donut & 1 PERSON · 1 VOTE pill)
 * Chamber 2: Groundworks Fund (Soft mist card with live mini donut)
 * Chain Governance: Proposals row card
 */
@Composable
fun AllocationScreen(
    state: AllocationUiState?,
    /** Null until the wallet is read: "Register to vote" before then would be a guess. */
    registered: Boolean?,
    stakedUerth: Long?,
    onOpenStream: (StreamId) -> Unit,
    onOpenProposals: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val dimens = EarthTheme.dimens
    val shimmer = rememberEarthShimmer()

    val proposalStatus = state?.proposals?.let { proposals ->
        val live = proposals.count { it.status == "PROPOSAL_STATUS_VOTING_PERIOD" }
        when {
            live > 0 -> "$live open for voting"
            proposals.isEmpty() -> "None yet"
            else -> "${proposals.size} closed"
        }
    }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = dimens.gutter),
    ) {
        Spacer(Modifier.height(12.dp))

        // Chamber 1: Caretaker Fund (Obsidian Hero Card)
        CaretakerHeroCard(
            slices = state?.human?.actualSlices.orEmpty(),
            status = state?.human.statusFor(
                eligible = registered == true,
                blocked = "Register to vote",
            ),
            loading = state == null || registered == null,
            shimmer = shimmer,
            onClick = { onOpenStream(StreamId.STREAM_ID_CARETAKER) },
        )

        Spacer(Modifier.height(12.dp))

        // Chamber 2: Groundworks Fund (Crisp Light Card with Live Mini Donut)
        GroundworksCard(
            slices = state?.capital?.actualSlices.orEmpty(),
            status = state?.capital.statusFor(
                eligible = (stakedUerth ?: 0L) > 0,
                blocked = "Stake ERTH to vote",
            ),
            loading = state == null || stakedUerth == null,
            shimmer = shimmer,
            onClick = { onOpenStream(StreamId.STREAM_ID_GROUNDWORKS) },
        )

        Spacer(Modifier.height(24.dp))
        Text(
            text = "CHAIN GOVERNANCE",
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 1.1.sp,
            color = EarthColors.Text.textTertiary,
        )
        Spacer(Modifier.height(8.dp))

        ProposalsRowCard(
            status = proposalStatus,
            loading = state == null,
            shimmer = shimmer,
            onClick = onOpenProposals,
        )

        Spacer(Modifier.height(32.dp))
    }
}

private fun StreamUiState?.statusFor(eligible: Boolean, blocked: String): String? = when {
    this == null -> null
    !eligible -> blocked
    slices.isEmpty() -> "Not allocated"
    else -> slices.joinToString(" · ") { "${it.name} ${it.percent}%" }
}

private val SERIES_COLORS = listOf(
    Color(0xFF00D632),
    Color(0xFF2B7FFF),
    Color(0xFFF59E0B),
    Color(0xFFA855F7),
    Color(0xFFEC4899),
    Color(0xFF14B8A6),
    Color(0xFFEF4444),
    Color(0xFF6366F1),
)

@Composable
private fun MiniDonutChart(
    slices: List<AllocationSlice>,
    diameter: Dp,
    stroke: Dp,
    trackColor: Color,
    centerText: String? = null,
    centerColor: Color = Color.White,
) {
    Box(
        modifier = Modifier.size(diameter),
        contentAlignment = Alignment.Center,
    ) {
        Canvas(modifier = Modifier.size(diameter)) {
            val strokePx = stroke.toPx()
            val inset = strokePx / 2f
            val arcSize = Size(size.width - strokePx, size.height - strokePx)
            val topLeft = Offset(inset, inset)

            if (slices.isEmpty()) {
                drawArc(
                    color = trackColor,
                    startAngle = 0f,
                    sweepAngle = 360f,
                    useCenter = false,
                    topLeft = topLeft,
                    size = arcSize,
                    style = Stroke(width = strokePx),
                )
                return@Canvas
            }

            val total = slices.sumOf { it.percent }.coerceAtLeast(1)
            val gapDeg = if (slices.size > 1) 4f else 0f
            var start = -90f
            slices.forEachIndexed { idx, slice ->
                val sweep = 360f * slice.percent / total.toFloat()
                val drawn = if (sweep > gapDeg) sweep - gapDeg else sweep
                drawArc(
                    color = SERIES_COLORS[idx % SERIES_COLORS.size],
                    startAngle = start,
                    sweepAngle = drawn,
                    useCenter = false,
                    topLeft = topLeft,
                    size = arcSize,
                    style = Stroke(width = strokePx, cap = StrokeCap.Butt),
                )
                start += sweep
            }
        }

        if (centerText != null) {
            Text(
                text = centerText,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                color = centerColor,
            )
        }
    }
}

@Composable
private fun CaretakerHeroCard(
    slices: List<AllocationSlice>,
    status: String?,
    loading: Boolean,
    shimmer: com.valentinilk.shimmer.Shimmer,
    onClick: () -> Unit,
) {
    val topPercent = slices.firstOrNull()?.let { "${it.percent}%" }
    val shape = RoundedCornerShape(24.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(Color(0xFF111315), shape)
            .clickable(onClick = onClick)
            .padding(20.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(Color(0xFF1A3B24))
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                ) {
                    Text(
                        text = "1 PERSON · 1 VOTE",
                        fontSize = 9.5.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 1.1.sp,
                        color = EarthAccent.green,
                    )
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = "Caretaker Fund",
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White,
                )
                Spacer(Modifier.height(5.dp))
                Text(
                    text = "Equal human voice steering daily protocol emissions",
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = Color.White.copy(alpha = 0.66f),
                )
            }

            MiniDonutChart(
                slices = slices,
                diameter = 76.dp,
                stroke = 14.dp,
                trackColor = Color.White.copy(alpha = 0.12f),
                centerText = topPercent,
                centerColor = Color.White,
            )
        }

        Spacer(Modifier.height(16.dp))
        Box(Modifier.fillMaxWidth().height(0.8.dp).background(Color.White.copy(alpha = 0.12f)))
        Spacer(Modifier.height(12.dp))

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (loading) {
                Box(Modifier.shimmer(shimmer)) {
                    ShimmerRectangle(width = 150.dp, height = 13.dp)
                }
            } else if (status != null) {
                Text(
                    text = status,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthAccent.green,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            Spacer(Modifier.width(8.dp))
            Text(
                text = "›",
                fontSize = 18.sp,
                fontWeight = FontWeight.SemiBold,
                color = Color.White.copy(alpha = 0.45f),
            )
        }
    }
}

@Composable
private fun GroundworksCard(
    slices: List<AllocationSlice>,
    status: String?,
    loading: Boolean,
    shimmer: com.valentinilk.shimmer.Shimmer,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(24.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(EarthColors.Surfaces.bgSecondary, shape)
            .clickable(onClick = onClick)
            .padding(20.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "DIRECTED BY STAKE",
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 1.1.sp,
                    color = EarthColors.Text.textTertiary,
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "Groundworks Fund",
                    fontSize = 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "Weighted by your private ERTH stake",
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = EarthColors.Text.textSecondary,
                )
            }

            MiniDonutChart(
                slices = slices,
                diameter = 66.dp,
                stroke = 12.dp,
                trackColor = EarthColors.Surfaces.bgTertiary,
            )
        }

        Spacer(Modifier.height(15.dp))
        Box(Modifier.fillMaxWidth().height(0.8.dp).background(EarthColors.Surfaces.strokeSecondary))
        Spacer(Modifier.height(12.dp))

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (loading) {
                Box(Modifier.shimmer(shimmer)) {
                    ShimmerRectangle(width = 145.dp, height = 13.dp)
                }
            } else if (status != null) {
                Text(
                    text = status,
                    fontSize = 13.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            Spacer(Modifier.width(8.dp))
            Text(
                text = "›",
                fontSize = 18.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textDisabled,
            )
        }
    }
}

@Composable
private fun ProposalsRowCard(
    status: String?,
    loading: Boolean,
    shimmer: com.valentinilk.shimmer.Shimmer,
    onClick: () -> Unit,
) {
    val shape = RoundedCornerShape(20.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(EarthColors.Surfaces.bgSecondary, shape)
            .clickable(onClick = onClick)
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            modifier = Modifier
                .size(42.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(EarthColors.Surfaces.bgPrimary),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = "§",
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                color = EarthColors.Text.textPrimary,
            )
        }

        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(
                text = "Proposals",
                fontSize = 16.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
            )
            if (loading) {
                Box(Modifier.shimmer(shimmer)) {
                    ShimmerRectangle(width = 120.dp, height = 12.dp)
                }
            } else {
                Text(
                    text = "Upgrades & parameters" + (status?.let { " · $it" } ?: ""),
                    fontSize = 13.sp,
                    color = EarthColors.Text.textTertiary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }

        Text(
            text = "›",
            fontSize = 18.sp,
            fontWeight = FontWeight.SemiBold,
            color = EarthColors.Text.textDisabled,
        )
    }
}
