package network.erth.wallet.ui.earn

import androidx.compose.foundation.Image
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.valentinilk.shimmer.shimmer
import kotlinx.coroutines.delay
import network.erth.wallet.R
import network.erth.wallet.chain.Dex
import network.erth.wallet.chain.math.AprMath
import network.erth.wallet.chain.math.StakingApr
import network.erth.wallet.privacy.Amounts
import network.erth.wallet.privacy.StakeRound
import network.erth.wallet.privacy.Vintages
import network.erth.wallet.ui.designsystem.component.EarthHorizontalDivider
import network.erth.wallet.ui.designsystem.component.ShimmerCircle
import network.erth.wallet.ui.designsystem.component.ShimmerRectangle
import network.erth.wallet.ui.designsystem.component.rememberEarthShimmer
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.swap.PoolList
import network.erth.wallet.ui.swap.asPercent
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme
import java.math.BigDecimal

/**
 * Earn — Private Yield Ledger (Option D, mirrors iOS EarnScreen).
 *
 * Unified daily-yield header, side-by-side Staking (Obsidian) and Liquidity
 * (Soft Mist) summary tiles with one-tap entry, conditional check-in strip
 * (shown only within 3 months of retirement), and Wallet-style inline
 * Validators / Pools ledger rows underneath.
 */
@Composable
fun EarnScreen(
    state: EarnUiState?,
    onStake: (validator: String?) -> Unit,
    onUnstake: (stake: String?) -> Unit,
    modifier: Modifier = Modifier,
    privateStake: List<PrivateStakeRow>? = emptyList(),
    unstaking: List<UnstakingRow>? = emptyList(),
    canStake: Boolean = true,
    balancesVisible: Boolean = true,
    onMove: (stake: String) -> Unit = {},
    onMerge: (stake: String) -> Unit = {},
    onCheckIn: () -> Unit = {},
    onWithdraw: (stake: String) -> Unit = {},
    pools: List<Dex.Pool>? = null,
    swapFeePercent: String? = null,
    lpOptionShare: Double = 0.0,
    lpUnbondings: List<Dex.Unbonding> = emptyList(),
    lpShares: Map<Long, Long>? = emptyMap(),
    onAddLiquidity: (Dex.Pool) -> Unit = {},
    onRemoveLiquidity: (Dex.Pool) -> Unit = {},
) {
    val dimens = EarthTheme.dimens
    var showPools by rememberSaveable { mutableStateOf(false) }
    var opened by rememberSaveable { mutableStateOf<String?>(null) }

    val now by produceState(System.currentTimeMillis() / 1000) {
        while (true) {
            delay(60_000)
            value = System.currentTimeMillis() / 1000
        }
    }

    val view = StakeView(state, now, balancesVisible, loaded = state != null && privateStake != null && unstaking != null)
    val rows = privateStake.orEmpty()
    val pendingUnbonds = unstaking.orEmpty()
    val totalStaked = Amounts.satSum(rows) { it.valueUerth }
    val dailyUerth = rows.sumOf { it.earningUerth * (view.apr(it) ?: 0.0) / 365.0 }
    val stakeApr: Double? = if (totalStaked > 0 && dailyUerth > 0) {
        dailyUerth * 365.0 / totalStaked.toDouble()
    } else {
        state?.let { StakingApr.base(it.totalBondedUerth) }
    }

    val fee = swapFeePercent?.let { runCatching { BigDecimal(it) }.getOrNull() }
    val bestPoolApr: Double? = if (pools != null && fee != null) {
        pools.mapNotNull { AprMath.aprFor(it, pools, lpOptionShare, fee)?.total }.maxOrNull()
    } else {
        null
    }
    val totalLpShares = lpShares?.values?.sum() ?: 0L
    val lpLoaded = pools != null && lpShares != null

    val dueCheckInAt = rows.filter { it.checkInDue(now) }.minOfOrNull { it.retiresAt } ?: 0L
    val leaving = rows.filter { it.free > 0 && !it.retired }

    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = dimens.gutter),
    ) {
        Spacer(Modifier.height(6.dp))

        // Editorial Yield Header
        YieldHeader(
            totalStaked = totalStaked,
            dailyUerth = dailyUerth,
            stakeApr = stakeApr,
            poolApr = bestPoolApr,
            balancesVisible = balancesVisible,
        )

        Spacer(Modifier.height(18.dp))

        // Side-by-side Staking (Obsidian) & Liquidity (Soft Mist) Yield Tiles
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(11.dp),
        ) {
            // Obsidian Staking Tile
            val stakedDisplay = when {
                !balancesVisible -> "••••"
                !view.loaded -> "…"
                else -> compactWhole(totalStaked)
            }
            Column(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(22.dp))
                    .background(Color(0xFF111315))
                    .clickable { showPools = false }
                    .padding(16.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "STAKING",
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.9.sp,
                        color = Color.White.copy(alpha = 0.54f),
                        modifier = Modifier.weight(1f),
                    )
                    if (stakeApr != null) {
                        Text(
                            text = stakeApr.asPercent(),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = EarthAccent.green,
                            maxLines = 1,
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = stakedDisplay,
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "ERTH staked",
                    fontSize = 12.sp,
                    color = Color.White.copy(alpha = 0.56f),
                    modifier = Modifier.padding(top = 2.dp),
                )
                Spacer(Modifier.height(14.dp))
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(36.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(if (canStake && view.loaded) EarthAccent.green else Color.White.copy(alpha = 0.12f))
                        .clickable(enabled = canStake && view.loaded) { onStake(null) },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "+ Stake",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (canStake && view.loaded) Color.Black else Color.White.copy(alpha = 0.4f),
                    )
                }
            }

            // Soft Mist Liquidity Tile
            val lpDisplay = when {
                !balancesVisible -> "••••"
                !lpLoaded -> "…"
                else -> compactWhole(totalLpShares)
            }
            Column(
                modifier = Modifier
                    .weight(1f)
                    .clip(RoundedCornerShape(22.dp))
                    .background(EarthColors.Surfaces.bgSecondary)
                    .clickable { showPools = true }
                    .padding(16.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "LIQUIDITY",
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 0.9.sp,
                        color = EarthColors.Text.textTertiary,
                        modifier = Modifier.weight(1f),
                    )
                    if (bestPoolApr != null) {
                        Text(
                            text = bestPoolApr.asPercent(),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = EarthAccent.ink,
                            maxLines = 1,
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = lpDisplay,
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "LP shares",
                    fontSize = 12.sp,
                    color = EarthColors.Text.textTertiary,
                    modifier = Modifier.padding(top = 2.dp),
                )
                Spacer(Modifier.height(14.dp))
                val hasPool = !pools.isNullOrEmpty()
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(36.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(EarthColors.Surfaces.bgPrimary)
                        .clickable(enabled = hasPool) {
                            pools?.firstOrNull()?.let(onAddLiquidity) ?: run { showPools = true }
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "+ Add LP",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (hasPool) EarthColors.Text.textPrimary else EarthColors.Text.textDisabled,
                    )
                }
            }
        }

        // Inline Check-In Strip (shown ONLY when within 3 months of retirement)
        if (view.loaded && canStake && dueCheckInAt > 0L) {
            Spacer(Modifier.height(12.dp))
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(EarthAccent.warnTint)
                    .clickable(onClick = onCheckIn)
                    .padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.size(7.dp).background(EarthAccent.warnInk, CircleShape))
                Text(
                    text = "Check-in due ${longDay(dueCheckInAt)}",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthAccent.warnInk,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = "Check in →",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthAccent.warnInk,
                )
            }
        }

        Spacer(Modifier.height(22.dp))

        // Inline Ledger Tabs: Validators | Pools + contextual right pill
        Row(
            modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier.weight(1f),
                horizontalArrangement = Arrangement.spacedBy(22.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EarnModeTab("Validators", active = !showPools) { showPools = false }
                EarnModeTab("Pools", active = showPools) { showPools = true }
            }
            if (!showPools && leaving.isNotEmpty()) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(EarthColors.Surfaces.bgSecondary)
                        .clickable { onUnstake(leaving.singleOrNull()?.denom) }
                        .padding(horizontal = 12.dp, vertical = 5.dp),
                ) {
                    Text(
                        text = "Unstake",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textTertiary,
                    )
                }
            } else if (showPools && swapFeePercent != null) {
                Text(
                    text = "${swapFeePercent.trimEnd('0').trimEnd('.')}% swap fee",
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    color = EarthColors.Text.textTertiary,
                )
            }
        }

        Spacer(Modifier.height(6.dp))

        if (showPools) {
            PoolList(
                pools = pools,
                swapFeePercent = swapFeePercent,
                lpOptionShare = lpOptionShare,
                unbondings = lpUnbondings,
                shares = lpShares,
                showHeader = false,
                onAdd = onAddLiquidity,
                onRemove = onRemoveLiquidity,
            )
        } else {
            val empty = view.loaded && rows.isEmpty() && pendingUnbonds.isEmpty()
            when {
                !view.loaded -> {
                    val shimmer = rememberEarthShimmer()
                    repeat(2) {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 12.dp).shimmer(shimmer),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            ShimmerCircle(size = 42.dp)
                            Spacer(Modifier.width(12.dp))
                            Column {
                                ShimmerRectangle(width = 110.dp, height = 14.dp)
                                Spacer(Modifier.height(6.dp))
                                ShimmerRectangle(width = 150.dp, height = 12.dp)
                            }
                        }
                    }
                }
                empty -> {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(top = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        InfoHighlight(
                            glyph = "✓",
                            title = "Private staking",
                            detail = "Your stake and rewards stay shielded on-chain.",
                        )
                        InfoHighlight(
                            glyph = "↻",
                            title = "Auto-compounding",
                            detail = "Rewards compound into your validator rate each epoch.",
                        )
                    }
                }
                else -> {
                    rows.forEachIndexed { idx, p ->
                        if (idx > 0) EarthHorizontalDivider()
                        StakeListRow(p, view) {
                            if (p.retiring) Unit else if (p.retired) onWithdraw(p.denom) else opened = p.denom
                        }
                    }
                    pendingUnbonds.forEachIndexed { idx, u ->
                        if (rows.isNotEmpty() || idx > 0) EarthHorizontalDivider()
                        UnstakingListRow(u, view)
                    }
                }
            }
        }

        Spacer(Modifier.height(32.dp))
    }

    rows.firstOrNull { it.denom == opened && !it.retired }?.let { p ->
        ValidatorStakeSheet(
            p = p,
            view = view,
            canAdd = canStake && state?.validators?.any { it.validatorOperator == p.validator } == true,
            onAdd = { opened = null; onStake(p.validator) },
            onMove = { opened = null; onMove(p.denom) },
            onUnstake = { opened = null; onUnstake(p.denom) },
            onMerge = { opened = null; onMerge(p.denom) },
            onDismiss = { opened = null },
            retired = rows.filter { it.validator == p.validator && (it.retired || it.retiring) },
            onWithdraw = { denom -> opened = null; onWithdraw(denom) },
        )
    }
}

@Composable
private fun YieldHeader(
    totalStaked: Long,
    dailyUerth: Double,
    stakeApr: Double?,
    poolApr: Double?,
    balancesVisible: Boolean,
) {
    val maxApr = listOfNotNull(stakeApr, poolApr).maxOrNull()
    val aprParts = buildList {
        if (stakeApr != null) add("${stakeApr.asPercent()} stake")
        if (poolApr != null) add("${poolApr.asPercent()} LP")
    }

    Column(modifier = Modifier.fillMaxWidth()) {
        Text(
            text = if (totalStaked > 0L && dailyUerth > 0.0) "ESTIMATED DAILY YIELD" else "EARN ON EARTH",
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 1.0.sp,
            color = EarthColors.Text.textTertiary,
        )
        Spacer(Modifier.height(6.dp))
        when {
            totalStaked > 0L && dailyUerth > 0.0 -> {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = if (balancesVisible) "+${dailyText(dailyUerth)}" else "••••",
                        fontSize = 40.sp,
                        fontWeight = FontWeight.Bold,
                        color = EarthColors.Text.textPrimary,
                        maxLines = 1,
                    )
                    Text(
                        text = "ERTH / day",
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textTertiary,
                        modifier = Modifier.padding(bottom = 6.dp),
                    )
                }
            }
            maxApr != null -> {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "Up to ${maxApr.asPercent()}",
                        fontSize = 36.sp,
                        fontWeight = FontWeight.Bold,
                        color = EarthColors.Text.textPrimary,
                        maxLines = 1,
                    )
                    Text(
                        text = "APR",
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthColors.Text.textTertiary,
                        modifier = Modifier.padding(bottom = 5.dp),
                    )
                }
            }
            else -> {
                Text(
                    text = "Put capital to work",
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Bold,
                    color = EarthColors.Text.textPrimary,
                )
            }
        }
        Spacer(Modifier.height(10.dp))
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (aprParts.isNotEmpty()) {
                Box(
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(EarthAccent.tint)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                ) {
                    Text(
                        text = aprParts.joinToString(" · "),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = EarthAccent.ink,
                    )
                }
            }
            Text(
                text = "Private",
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = EarthColors.Text.textDisabled,
            )
        }
    }
}

@Composable
private fun InfoHighlight(glyph: String, title: String, detail: String) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            modifier = Modifier.size(40.dp).background(EarthAccent.tint, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Text(text = glyph, fontSize = 16.sp, fontWeight = FontWeight.Bold, color = EarthAccent.ink)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = EarthColors.Text.textPrimary)
            Text(text = detail, fontSize = 13.sp, color = EarthColors.Text.textTertiary)
        }
    }
}

@Composable
private fun EarnModeTab(title: String, active: Boolean, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .clickable(onClick = onClick)
            .padding(vertical = 2.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = title,
            fontSize = 15.5.sp,
            fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
            color = if (active) EarthColors.Text.textPrimary else EarthColors.Text.textDisabled,
        )
        Spacer(Modifier.height(6.dp))
        Box(
            modifier = Modifier
                .width(24.dp)
                .height(2.5.dp)
                .background(if (active) EarthColors.Text.textPrimary else Color.Transparent, RoundedCornerShape(999.dp)),
        )
    }
}

/** One validator's private stake of one vintage, resolved for display. */
data class PrivateStakeRow(
    val validator: String,
    val moniker: String,
    val derth: Long,
    val valueUerth: Long,
    val earningUerth: Double = valueUerth.toDouble(),
    val free: Long,
    val locked: Long,
    val lockedUerth: Long = 0,
    val lockedUntil: Long?,
    val notes: Int,
    val mergeable: Boolean,
    val standing: StakeRound.Standing? = null,
    val commission: Double = 0.0,
    val denom: String = network.erth.wallet.privacy.PrivacyWallet.derthDenom(validator),
    val retiresAt: Long = 0,
    val retired: Boolean = false,
    val retiring: Boolean = false,
    val withdrawFrom: Long = 0,
) {
    /** Within 3 months of its retirement and still live: the row warns and the check-in strip shows. */
    fun checkInDue(now: Long): Boolean =
        !retired && !retiring && retiresAt > 0 && now < retiresAt && now >= retiresAt - Vintages.CHECK_IN_LEAD_SECONDS
}

/** An undelegation on its way back: the chain pays it, nothing to do. */
data class UnstakingRow(
    val key: String,
    val validator: String,
    val moniker: String,
    val valueUerth: Long,
    val dueBy: Long?,
)

/** What every part of the stake half reads. */
internal class StakeView(val state: EarnUiState?, val now: Long, val visible: Boolean, val loaded: Boolean) {
    fun amount(uerth: Long): String = if (visible) stakeAmount(uerth) else "••••"

    fun apr(p: PrivateStakeRow): Double? =
        if (p.retired || p.standing?.earns == false) null else state?.let { StakingApr.forValidator(it.totalBondedUerth, p.commission) }

    fun blendedApr(rows: List<PrivateStakeRow>): Double? {
        val total = rows.sumOf { it.valueUerth.toDouble() }
        if (total <= 0) return null
        val earned = rows.sumOf { it.earningUerth * (apr(it) ?: 0.0) }
        return if (earned > 0) earned / total else null
    }
}

internal fun validatorDetail(totalBondedUerth: Long, commission: Double): String {
    val cut = "${"%.0f".format(commission * 100)}% commission"
    return StakingApr.forValidator(totalBondedUerth, commission)?.let { "${it.asPercent()} APR · $cut" } ?: cut
}

internal enum class StakeStatus { EARNING, IDLE }

internal val PrivateStakeRow.status: StakeStatus
    get() = if (retired || standing?.earns == false) StakeStatus.IDLE else StakeStatus.EARNING

/** Row subtitle: shows check-in warning ONLY within 3 months of retirement; otherwise shows live APR or standing. */
private fun PrivateStakeRow.ledgerDetail(view: StakeView): Pair<String, Boolean> = when {
    retiring -> (if (withdrawFrom > 0) "Retiring · withdraw from ${longDay(withdrawFrom)}" else "Retiring · withdraw soon") to false
    retired -> "Not earning since ${longDay(retiresAt)} · Withdraw" to false
    checkInDue(view.now) -> "Expiring · check in by ${longDay(retiresAt)}" to true
    standing?.earns == false -> standing.label to false
    else -> {
        val rate = view.apr(this)
        (if (rate != null) "Earning · ${rate.asPercent()} APR" else "Earning") to false
    }
}

@Composable
internal fun StatusDot(status: StakeStatus, size: Dp = 8.dp) {
    Box(
        Modifier.size(size).background(
            when (status) {
                StakeStatus.EARNING -> Color(0xFF00C244)
                StakeStatus.IDLE -> Color(0xFFAAB4A5)
            },
            CircleShape,
        ),
    )
}

@Composable
internal fun ValidatorMark(moniker: String, muted: Boolean = false, size: Dp = 42.dp) {
    Box(
        Modifier
            .size(size)
            .background(if (muted) EarthColors.Surfaces.bgTertiary else EarthAccent.tint, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = moniker.take(1).uppercase(),
            style = EarthTypography.textMd.copy(fontSize = (size.value * 0.4f).sp),
            fontWeight = FontWeight.Bold,
            color = if (muted) EarthColors.Text.textTertiary else EarthAccent.ink,
        )
    }
}

@Composable
private fun StakeListRow(p: PrivateStakeRow, view: StakeView, onClick: () -> Unit) {
    val (detailText, warn) = p.ledgerDetail(view)
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ValidatorMark(p.moniker, muted = p.status == StakeStatus.IDLE)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    p.moniker,
                    fontSize = 15.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = EarthColors.Text.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                Spacer(Modifier.width(6.dp))
                StatusDot(p.status)
            }
            Text(
                detailText,
                fontSize = 13.sp,
                maxLines = 1,
                fontWeight = if (warn || p.retired) FontWeight.SemiBold else FontWeight.Normal,
                color = when {
                    warn -> EarthAccent.warnInk
                    p.retired -> EarthAccent.ink
                    else -> EarthColors.Text.textTertiary
                },
            )
        }
        Spacer(Modifier.width(8.dp))
        Column(horizontalAlignment = Alignment.End) {
            Text(
                view.amount(p.valueUerth),
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = if (p.retired) EarthColors.Text.textTertiary else EarthColors.Text.textPrimary,
                maxLines = 1,
            )
            Text(
                "ERTH",
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textDisabled,
            )
        }
    }
}

@Composable
private fun UnstakingListRow(u: UnstakingRow, view: StakeView) {
    val unbonding = view.state?.unbondingSeconds
    val whenText = when {
        u.dueBy != null -> if (u.dueBy > view.now) shortDay(u.dueBy) else "Soon"
        unbonding != null -> "~${maxOf(1, unbonding / 86_400)} days"
        else -> "Soon"
    }
    Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(42.dp).background(EarthColors.Surfaces.bgSecondary, CircleShape), contentAlignment = Alignment.Center) {
            Image(
                painter = painterResource(R.drawable.ic_clock),
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                colorFilter = ColorFilter.tint(EarthColors.Text.textTertiary),
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(
                "Unstaking · $whenText",
                fontSize = 15.5.sp,
                fontWeight = FontWeight.Medium,
                color = EarthColors.Text.textSecondary,
                maxLines = 1,
            )
            Text(
                "Arrives automatically",
                fontSize = 13.sp,
                color = EarthColors.Text.textTertiary,
                maxLines = 1,
            )
        }
        Spacer(Modifier.width(8.dp))
        Column(horizontalAlignment = Alignment.End) {
            Text(
                view.amount(u.valueUerth),
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textTertiary,
                maxLines = 1,
            )
            Text(
                "ERTH",
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                color = EarthColors.Text.textDisabled,
            )
        }
    }
}

private fun compactWhole(units: Long): String {
    val whole = units / 1_000_000.0
    return when {
        whole >= 1_000_000_000 -> "%.1fB".format(whole / 1_000_000_000)
        whole >= 10_000_000 -> "%.1fM".format(whole / 1_000_000)
        whole >= 1000 -> "%,.0f".format(whole)
        whole == 0.0 -> "0"
        else -> stakeAmount(units)
    }
}

internal fun stakeAmount(uerth: Long): String {
    val whole = uerth / 1_000_000
    val frac = ((uerth % 1_000_000) / 1_000).toString().padStart(3, '0').trimEnd('0')
    return if (frac.isEmpty()) "%,d".format(whole) else "%,d.%s".format(whole, frac)
}

private fun dailyText(uerth: Double): String {
    val erth = uerth / 1_000_000
    return when {
        erth >= 100 -> "%,.0f".format(erth)
        erth >= 1 -> "%.2f".format(erth)
        erth >= 0.001 -> "%.3f".format(erth)
        else -> "<0.001"
    }
}

internal fun day(unix: Long): String {
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), "MMMdjmm")
    return java.text.SimpleDateFormat(pattern, java.util.Locale.getDefault()).format(java.util.Date(unix * 1000))
}

internal fun longDay(unix: Long): String {
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), "MMMdyyyy")
    return java.text.SimpleDateFormat(pattern, java.util.Locale.getDefault()).format(java.util.Date(unix * 1000))
}

internal fun shortDay(unix: Long): String {
    val pattern = android.text.format.DateFormat.getBestDateTimePattern(java.util.Locale.getDefault(), "MMMd")
    return java.text.SimpleDateFormat(pattern, java.util.Locale.getDefault()).format(java.util.Date(unix * 1000))
}
