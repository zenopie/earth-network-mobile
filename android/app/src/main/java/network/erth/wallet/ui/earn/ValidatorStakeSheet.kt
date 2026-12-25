package network.erth.wallet.ui.earn

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import network.erth.wallet.ui.components.EarthSheet
import network.erth.wallet.ui.components.PillButton
import network.erth.wallet.ui.components.SplitAmount
import network.erth.wallet.ui.swap.asPercent
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent

/**
 * One validator: the big amount and Add / Move / Unstake. A window still
 * closed, or notes to merge get one short line each, and only when they apply.
 */
@Composable
internal fun ValidatorStakeSheet(
    p: PrivateStakeRow,
    view: StakeView,
    canAdd: Boolean,
    onAdd: () -> Unit,
    onMove: () -> Unit,
    onUnstake: () -> Unit,
    onMerge: () -> Unit,
    onDismiss: () -> Unit,
    retired: List<PrivateStakeRow> = emptyList(),
    onWithdraw: (String) -> Unit = {},
) {
    EarthSheet(onDismiss = onDismiss) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Spacer(Modifier.height(8.dp))
            ValidatorMark(p.moniker, muted = p.status == StakeStatus.IDLE, size = 56.dp)
            Spacer(Modifier.height(12.dp))
            Text(
                p.moniker,
                style = EarthTypography.textMd.copy(fontSize = 17.sp),
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textPrimary,
                maxLines = 1,
            )
            Spacer(Modifier.height(4.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                StatusDot(p.status)
                Spacer(Modifier.width(6.dp))
                Text(
                    text = when (p.status) {
                        StakeStatus.EARNING -> view.apr(p)?.let { "Earning · ${it.asPercent()} APR" } ?: "Earning"
                        StakeStatus.IDLE -> p.standing?.label ?: "Not earning"
                    },
                    style = EarthTypography.textSm,
                    color = EarthColors.Text.textTertiary,
                )
            }
            Spacer(Modifier.height(24.dp))
            if (view.visible) {
                SplitAmount(
                    formatUerth(p.valueUerth),
                    wholeWeight = FontWeight.SemiBold,
                    fracStyle = EarthTypography.textXs.copy(fontWeight = FontWeight.SemiBold),
                    fracColor = EarthColors.Text.textPrimary,
                )
            } else {
                Text("-----", style = EarthTypography.header2.copy(fontWeight = FontWeight.SemiBold), color = EarthColors.Text.textPrimary)
            }
            Text("ERTH", style = EarthTypography.textMd, color = EarthColors.Text.textTertiary)
            Spacer(Modifier.height(12.dp))
            if (p.locked > 0 && p.free == 0L) {
                ShortLine(p.lockedUntil?.let { "Can move ${day(it)}" } ?: "Recently moved here")
            }
            if (p.notes > 1 && p.mergeable) {
                Text(
                    text = "Merge ${p.notes} notes",
                    style = EarthTypography.textSm,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthAccent.ink,
                    modifier = Modifier.clickable(onClick = onMerge).padding(4.dp),
                )
            }
            if (p.checkInDue(view.now)) {
                Text(
                    text = "Expiring · check in by ${longDay(p.retiresAt)}",
                    style = EarthTypography.textSm,
                    color = EarthAccent.warnInk,
                    modifier = Modifier.padding(vertical = 2.dp),
                )
            }
            retired.forEach { r ->
                val withdrawable = !r.retiring
                val label = if (r.retiring) {
                    if (r.withdrawFrom > 0) "Retiring · withdraw from ${longDay(r.withdrawFrom)}" else "Retiring · withdraw soon"
                } else {
                    "Not earning since ${longDay(r.retiresAt)} · Withdraw"
                }
                Text(
                    text = label,
                    style = EarthTypography.textSm,
                    fontWeight = FontWeight.SemiBold,
                    color = if (withdrawable) EarthAccent.ink else EarthColors.Text.textTertiary,
                    modifier = Modifier
                        .clickable(enabled = withdrawable) { onWithdraw(r.denom) }
                        .padding(vertical = 4.dp),
                )
            }
            Spacer(Modifier.height(32.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PillButton("Add", enabled = canAdd, modifier = Modifier.weight(1f), onClick = onAdd)
                PillButton("Move", enabled = p.free > 0, primary = false, modifier = Modifier.weight(1f), onClick = onMove)
                PillButton("Unstake", enabled = p.free > 0, primary = false, modifier = Modifier.weight(1f), onClick = onUnstake)
            }
        }
    }
}

@Composable
private fun ShortLine(text: String) {
    Text(text, style = EarthTypography.textSm, color = EarthColors.Text.textTertiary, modifier = Modifier.padding(vertical = 2.dp))
}
