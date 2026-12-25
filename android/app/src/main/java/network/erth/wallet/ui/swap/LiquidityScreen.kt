package network.erth.wallet.ui.swap

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.valentinilk.shimmer.shimmer
import network.erth.wallet.R
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.math.AprMath
import network.erth.wallet.ui.components.brandButtonColors
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.component.ShimmerCircle
import network.erth.wallet.ui.designsystem.component.ShimmerRectangle
import network.erth.wallet.ui.designsystem.component.rememberEarthShimmer
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme
import java.text.DateFormat
import java.util.Date

/**
 * Cash App-style unified Liquidity screen: centered optimistic hero matching
 * Stake, full-width Add liquidity CTA, and clean borderless pool rows.
 */
@Composable
fun PoolList(
    pools: List<Dex.Pool>?,
    swapFeePercent: String?,
    lpOptionShare: Double,
    unbondings: List<Dex.Unbonding>,
    shares: Map<Long, Long>?,
    modifier: Modifier = Modifier,
    showHeader: Boolean = true,
    onAdd: (Dex.Pool) -> Unit = {},
    onRemove: (Dex.Pool) -> Unit = {},
) {
    val dimens = EarthTheme.dimens
    val shimmer = rememberEarthShimmer()
    val fee = swapFeePercent?.let { runCatching { java.math.BigDecimal(it) }.getOrNull() }
    val totalShares = shares?.values?.sum() ?: 0L
    val bestApr = if (pools != null && fee != null) {
        pools.mapNotNull { AprMath.aprFor(it, pools, lpOptionShare, fee)?.total }.maxOrNull()
    } else null

    Column(modifier.fillMaxWidth()) {
        if (showHeader) {
            Column(
                Modifier.fillMaxWidth().padding(top = 24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (shares == null || pools == null) {
                    Box(Modifier.shimmer(shimmer)) { ShimmerRectangle(width = 120.dp, height = 44.dp) }
                } else {
                    Text(
                        text = formatUerth(totalShares),
                        style = EarthTypography.header2.copy(fontWeight = FontWeight.Bold),
                        color = EarthColors.Text.textPrimary,
                    )
                }
                Text("LP shares", style = EarthTypography.textMd, color = EarthColors.Text.textTertiary)
                if (bestApr != null) {
                    Spacer(Modifier.height(10.dp))
                    Text(
                        text = if (totalShares > 0L) "Earning up to ${bestApr.asPercent()} APR" else "Earn up to ${bestApr.asPercent()} APR",
                        style = EarthTypography.textMd.copy(fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
                        color = EarthAccent.ink,
                    )
                }
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "Swap fees + daily ERTH emissions",
                    style = EarthTypography.textXs.copy(fontSize = 13.sp),
                    color = EarthColors.Text.textDisabled,
                )
            }

            Spacer(Modifier.height(28.dp))

            pools?.firstOrNull()?.let { primary ->
                EarthButton(
                    text = "Add liquidity",
                    onClick = { onAdd(primary) },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp),
                    shape = RoundedCornerShape(50),
                    style = EarthTypography.textMd.copy(fontSize = 17.sp, fontWeight = FontWeight.SemiBold),
                    colors = brandButtonColors(),
                )
                Spacer(Modifier.height(28.dp))
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Pools",
                    style = EarthTypography.textMd.copy(fontWeight = FontWeight.SemiBold),
                    color = EarthColors.Text.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                if (swapFeePercent != null) {
                    Text(
                        text = "${swapFeePercent.trimEnd('0').trimEnd('.')}% swap fee",
                        style = EarthTypography.textXs.copy(fontSize = 13.sp, fontWeight = FontWeight.Medium),
                        color = EarthColors.Text.textTertiary,
                    )
                }
            }
        }

        if (pools == null) {
            repeat(2) {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(vertical = 14.dp)
                        .shimmer(shimmer),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ShimmerCircle(size = 40.dp)
                    Spacer(Modifier.width(14.dp))
                    Column {
                        ShimmerRectangle(width = 110.dp, height = 16.dp)
                        Spacer(Modifier.height(6.dp))
                        ShimmerRectangle(width = 160.dp, height = 12.dp)
                    }
                }
            }
            return@Column
        }

        if (pools.isEmpty()) {
            Text(
                text = "No pools yet.",
                style = EarthTypography.textSm,
                color = EarthColors.Text.textTertiary,
                modifier = Modifier.padding(vertical = 24.dp),
            )
            return@Column
        }

        pools.forEachIndexed { idx, pool ->
            if (idx > 0) EarthHorizontalDivider()
            val token = pool.tokenDenom.removePrefix("u").uppercase()
            val apr = fee?.let { AprMath.aprFor(pool, pools, lpOptionShare, it) }
            val mine = shares?.get(pool.id) ?: 0L

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .clickable { onAdd(pool) }
                    .padding(vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.width(56.dp).height(38.dp), contentAlignment = Alignment.CenterStart) {
                    Image(
                        modifier = Modifier.size(34.dp),
                        painter = painterResource(R.drawable.ic_erth_logo),
                        contentDescription = null,
                    )
                    Box(
                        modifier = Modifier
                            .offset(x = 20.dp)
                            .size(38.dp)
                            .clip(CircleShape)
                            .background(EarthColors.Surfaces.bgPrimary)
                            .padding(2.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Image(
                            modifier = Modifier.size(34.dp),
                            painter = painterResource(
                                if (pool.tokenDenom == "uanml") R.drawable.anml else R.drawable.ic_token_default,
                            ),
                            contentDescription = null,
                        )
                    }
                }

                Spacer(Modifier.width(12.dp))

                Column(Modifier.weight(1f)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = "ERTH / $token",
                            style = EarthTypography.textMd.copy(fontSize = 17.sp, fontWeight = FontWeight.SemiBold),
                            color = EarthColors.Text.textPrimary,
                        )
                        if (mine > 0L) {
                            Box(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(EarthAccent.tint)
                                    .clickable { onRemove(pool) }
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                            ) {
                                Text(
                                    text = "${formatUerth(mine)} LP",
                                    style = EarthTypography.textXs.copy(fontWeight = FontWeight.SemiBold),
                                    color = EarthAccent.ink,
                                )
                            }
                        }
                    }
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = "${compactReserve(pool.erthReserve.toLongOrNull() ?: 0)} ERTH · ${compactReserve(pool.tokenReserve.toLongOrNull() ?: 0)} $token",
                        style = EarthTypography.textXs.copy(fontSize = 13.sp),
                        color = EarthColors.Text.textTertiary,
                        maxLines = 1,
                    )
                    if (apr != null) {
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = "${apr.fee.asPercent()} fees · ${apr.emission.asPercent()} emissions",
                            style = EarthTypography.textXs.copy(fontWeight = FontWeight.Medium),
                            color = EarthColors.Text.textDisabled,
                            maxLines = 1,
                        )
                    }
                }

                Spacer(Modifier.width(8.dp))

                Column(horizontalAlignment = Alignment.End) {
                    Text(
                        text = apr?.total?.asPercent() ?: "—",
                        style = EarthTypography.textMd.copy(fontSize = 17.sp, fontWeight = FontWeight.Bold),
                        color = EarthAccent.ink,
                    )
                    Text(
                        text = "APR",
                        style = EarthTypography.textXs.copy(fontWeight = FontWeight.Medium),
                        color = EarthColors.Text.textTertiary,
                    )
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

        if (unbondings.isNotEmpty()) {
            Spacer(Modifier.height(20.dp))
            Text(
                text = "WITHDRAWING",
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                letterSpacing = 1.0.sp,
                color = EarthColors.Text.textTertiary,
                modifier = Modifier.padding(bottom = 6.dp),
            )
            unbondings.forEachIndexed { idx, u ->
                if (idx > 0) EarthHorizontalDivider()
                val sym = pools.firstOrNull { it.id == u.poolId }?.tokenDenom?.removePrefix("u")?.uppercase()
                    ?: "#${u.poolId}"
                val returnDate = DateFormat.getDateInstance(DateFormat.MEDIUM)
                    .format(Date(u.completionTime.coerceIn(0L, 253_402_300_799L) * 1000L))
                Row(
                    Modifier.fillMaxWidth().padding(vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(42.dp)
                            .background(EarthColors.Surfaces.bgSecondary, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Image(
                            painter = painterResource(R.drawable.ic_clock),
                            contentDescription = null,
                            colorFilter = ColorFilter.tint(EarthColors.Text.textTertiary),
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = "ERTH / $sym",
                            fontSize = 15.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textPrimary,
                        )
                        Text(
                            text = "Returns $returnDate",
                            fontSize = 13.sp,
                            color = EarthColors.Text.textTertiary,
                        )
                    }
                    Text(
                        text = "${formatUerth(u.shares.toLongOrNull() ?: 0)} shares",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textSecondary,
                    )
                }
            }
        }
        Spacer(Modifier.height(dimens.space32))
    }
}

private fun compactReserve(units: Long): String {
    val whole = units / 1_000_000.0
    return when {
        whole >= 1_000_000_000 -> "%.1fB".format(whole / 1_000_000_000)
        whole >= 1_000_000 -> "%.1fM".format(whole / 1_000_000)
        whole >= 10_000 -> "%.1fK".format(whole / 1_000)
        else -> "%,.0f".format(whole)
    }
}

internal fun Double.asPercent(): String {
    val pct = this * 100
    return when {
        pct == 0.0 -> "0%"
        pct < 0.01 -> "<0.01%"
        pct < 1 -> "%.2f%%".format(pct)
        pct < 100 -> "%.1f%%".format(pct)
        else -> "%,.0f%%".format(pct)
    }
}

private fun Long.asRemaining(): String {
    val secs = this - System.currentTimeMillis() / 1000
    return when {
        secs <= 0 -> "any moment"
        secs < 3_600 -> "in ${secs / 60}m"
        secs < 86_400 -> "in ${secs / 3_600}h"
        else -> "in ${secs / 86_400}d"
    }
}
