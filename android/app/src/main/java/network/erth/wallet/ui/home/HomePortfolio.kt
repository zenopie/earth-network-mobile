package network.erth.wallet.ui.home

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.wallet.Holding

/**
 * What is held but not spendable, under the coins: stake, positions, rewards,
 * unbonding. Named apart because a wallet that shows only the spendable
 * figure looks to its owner like it lost the rest.
 */
internal fun LazyListScope.portfolio(
    stakedUerth: Long,
    rewardsUerth: Long,
    unbondingUerth: Long,
    holdings: List<Holding>,
    balancesVisible: Boolean = true,
) {
    if (stakedUerth <= 0 && rewardsUerth <= 0 && unbondingUerth <= 0 && holdings.isEmpty()) return
    fun mask(value: String): String = if (balancesVisible) value else "••••"
    item {
        Text(
            text = "Positions",
            style = EarthTypography.textSm.copy(fontWeight = FontWeight.SemiBold),
            color = EarthColors.Text.textSecondary,
            modifier = Modifier.padding(start = 24.dp, end = 24.dp, top = 16.dp, bottom = 4.dp),
        )
    }
    if (stakedUerth > 0) {
        item { PositionRow("Staked", "Delegated · earning", mask("${formatUerth(stakedUerth)} ERTH")) }
    }
    items(holdings) { holding ->
        PositionRow(holding.symbol, holding.detail ?: holding.denom, mask(holding.display))
    }
    if (rewardsUerth > 0) {
        item { PositionRow("Rewards", "Pending", mask("${formatUerth(rewardsUerth)} ERTH")) }
    }
    if (unbondingUerth > 0) {
        // Named apart rather than folded into staked: it is neither spendable
        // nor earning and it returns on its own, so inside the staked figure it
        // would look like it was still working.
        item {
            PositionRow(
                "Unbonding",
                "Returns when the period ends",
                mask("${formatUerth(unbondingUerth)} ERTH"),
            )
        }
    }
}

@Composable
private fun PositionRow(title: String, subtitle: String, value: String) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .size(32.dp)
                .clip(RoundedCornerShape(12.dp))
                .background(EarthAccent.tint),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = title.take(1),
                style = EarthTypography.textSm.copy(color = EarthAccent.ink),
            )
        }
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text(
                text = title,
                style = EarthTypography.textMd.copy(color = EarthColors.Text.textPrimary),
            )
            Text(
                text = subtitle,
                style = EarthTypography.textSm.copy(color = EarthColors.Text.textTertiary),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            text = value,
            style = EarthTypography.textMd.copy(color = EarthColors.Text.textPrimary),
        )
    }
}
