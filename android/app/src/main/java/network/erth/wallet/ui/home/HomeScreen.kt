package network.erth.wallet.ui.home

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.valentinilk.shimmer.shimmer
import kotlinx.coroutines.delay
import network.erth.wallet.R
import network.erth.wallet.ui.designsystem.component.BigIconButtonState
import network.erth.wallet.ui.designsystem.component.EarthBigIconButton
import network.erth.wallet.ui.designsystem.component.ShimmerCircle
import network.erth.wallet.ui.designsystem.component.ShimmerRectangle
import network.erth.wallet.ui.designsystem.component.rememberEarthShimmer
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.designsystem.util.stringRes
import network.erth.wallet.ui.components.formatUerth
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.wallet.ActivityEntry
import network.erth.wallet.ui.wallet.ActivityView
import network.erth.wallet.ui.wallet.activityItems
import network.erth.wallet.ui.wallet.CoinRow
import network.erth.wallet.ui.wallet.CoinSheet
import network.erth.wallet.privacy.tx.ShieldMove
import network.erth.wallet.ui.wallet.Holding
import network.erth.wallet.ui.wallet.MoveDirection

/**
 * Home.
 *
 * A close adaptation of their HomeView, because the composition is the thing
 * worth having: the balance centred with nothing beside it, four equal actions
 * on a row of squarish cards, and the activity list rising to tuck 24dp under
 * those cards so the screen reads as one surface rather than three stacked
 * panels.
 *
 * What changed is the state behind it. Zcash's balance is a Zatoshi with a dust
 * threshold and a shielded/transparent split; Earth's is one integer in uerth,
 * so the widget takes a formatted string and the split is only for type sizing.
 * Their third and fourth actions are Scan and Buy — a payment URI and an
 * on-ramp partner, neither of which Earth has. Earn and Claim take those slots,
 * which are the two things an Earth wallet does that a Zcash one cannot:
 * stake, and collect what personhood accrues.
 */
@Composable
fun HomeScreen(
    /** Null while the balance is still being read; their shimmer stands in. */
    erthBalance: String?,
    anmlBalance: String?,
    /** Every coin, public and private (ShieldMove.coins); null while loading. */
    coins: List<ShieldMove.Coin>?,
    /** What one ERTH unshield can spend: whether a coin's sheet offers Unshield. */
    unshieldableUerth: Long,
    shieldFee: Long,
    unshieldFee: Long,
    /** Raises a Shield / Unshield confirmation, from a coin's sheet. */
    onMove: (MoveDirection, amountUerth: Long) -> Unit,
    balancesVisible: Boolean,
    activity: List<ActivityEntry>?,
    activityView: ActivityView,
    onActivity: (ActivityEntry) -> Unit,
    onReceive: () -> Unit,
    onSend: () -> Unit,
    onClaimAnml: () -> Unit,
    /** Starts the passport scan, for a wallet with no registration yet. */
    onRegister: () -> Unit,
    /** 0 means claimable now, null means not registered, else when it opens. */
    anmlClaimableAt: Long?,
    /** The days a claim now takes (unclaimed days up to a week). */
    anmlClaimableDays: Int?,
    /** Null while the wallet is still loading. */
    registered: Boolean?,
    /** Held but not spendable, so the balance above cannot show it. */
    stakedUerth: Long,
    rewardsUerth: Long,
    unbondingUerth: Long,
    /** Held but not a coin (private stake, unstaking, positions): Portfolio's positions. */
    holdings: List<Holding>,
    onSeeAllActivity: () -> Unit,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(0.dp),
    /**
     * Why the private side (notes, stake, registration) is not verified
     * against the chain, or null when it is: shown, never hidden.
     */
    privateNotice: String? = null,
    /** What is due (a claim, a renewal), each with where to do it: reminders, never automatic. */
    reminders: List<Pair<String, () -> Unit>> = emptyList(),
) {
    // Which list is under the cards. The third action swaps it.
    var panel by remember { mutableStateOf(HomePanel.Activity) }
    // The coin whose sheet is open, by denom: read from [coins] each time, so a refresh shows in it.
    var coinOpen by remember { mutableStateOf<String?>(null) }

    Column(
        modifier = modifier.fillMaxSize(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.height(10.dp))
        BalanceWidget(
            erth = erthBalance,
            anml = anmlBalance,
            visible = balancesVisible,
            registered = registered,
        )
        privateNotice?.let {
            Text(
                text = "Private balances, stake and registration: $it",
                style = androidx.compose.material3.MaterialTheme.typography.bodySmall,
                color = androidx.compose.material3.MaterialTheme.colorScheme.error,
                modifier = Modifier.padding(horizontal = 24.dp, vertical = 6.dp),
            )
        }
        reminders.forEach { (text, open) ->
            network.erth.wallet.ui.privacy.ReminderBanner(text, open, Modifier.padding(horizontal = 20.dp, vertical = 3.dp))
        }
        Spacer(Modifier.height(14.dp))
        HomeActions(
            modifier = Modifier.padding(horizontal = 20.dp),
            onReceive = onReceive,
            onSend = onSend,
            panel = panel,
            onTogglePanel = {
                panel = if (panel == HomePanel.Activity) HomePanel.Portfolio else HomePanel.Activity
            },
            onClaimAnml = onClaimAnml,
            onRegister = onRegister,
            anmlClaimableAt = anmlClaimableAt,
            anmlClaimableDays = anmlClaimableDays,
            registered = registered,
        )
        Spacer(Modifier.height(16.dp))
        HomeListPanel(
            panel = panel,
            activity = activity,
            activityView = activityView,
            onActivity = onActivity,
            stakedUerth = stakedUerth,
            rewardsUerth = rewardsUerth,
            unbondingUerth = unbondingUerth,
            holdings = holdings,
            coins = coins,
            balancesVisible = balancesVisible,
            onCoin = { coinOpen = it },
            onSeeAll = onSeeAllActivity,
            contentPadding = contentPadding,
        )
    }

    coins?.firstOrNull { it.denom == coinOpen }?.let { coin ->
        CoinSheet(
            coin = coin,
            visible = balancesVisible,
            unshieldableUerth = unshieldableUerth,
            shieldFee = shieldFee,
            unshieldFee = unshieldFee,
            onMove = { d, amount -> coinOpen = null; onMove(d, amount) },
            onDismiss = { coinOpen = null },
        )
    }
}

/**
 * The balance: ERTH large, ANML beneath it.
 *
 * The fractional part is set smaller than the whole — their StyledBalance
 * trick. It keeps a six-decimal micro-denomination from dominating a glance
 * without truncating it away, which matters when the fee is measured in the
 * digits being shrunk.
 *
 * ANML sits under ERTH rather than beside it because they are not peers: ERTH
 * is what the wallet spends and what the fee comes out of, ANML is what
 * personhood accrues. Two equal-sized numbers side by side would invite adding
 * them together.
 *
 * While either is null the shimmer stands in, as theirs does. A zero that is
 * really "not loaded yet" is the one wrong answer a wallet must never give.
 */
@Composable
private fun BalanceWidget(
    erth: String?,
    anml: String?,
    visible: Boolean,
    registered: Boolean?,
) {
    val shimmer = rememberEarthShimmer()
    val cardShape = RoundedCornerShape(24.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .clip(cardShape)
            .background(
                Brush.verticalGradient(
                    colors = listOf(Color(0xFFFFFFFF), Color(0xFFF6FBF7)),
                ),
            )
            .border(1.dp, EarthColors.Surfaces.strokePrimary, cardShape)
            .padding(horizontal = 20.dp, vertical = 20.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "TOTAL BALANCE",
                style = EarthTypography.textXs.copy(
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = androidx.compose.ui.unit.TextUnit(0.9f, androidx.compose.ui.unit.TextUnitType.Sp),
                ),
                color = EarthColors.Text.textTertiary,
            )
            if (registered == true) {
                Row(
                    modifier = Modifier
                        .background(EarthAccent.tint, RoundedCornerShape(999.dp))
                        .border(1.dp, EarthAccent.tintBorder, RoundedCornerShape(999.dp))
                        .padding(horizontal = 9.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(Modifier.size(6.dp).background(EarthAccent.ink, CircleShape))
                    Spacer(Modifier.width(5.dp))
                    Text(
                        text = "Verified Human",
                        style = EarthTypography.textXs.copy(fontWeight = FontWeight.SemiBold),
                        color = EarthAccent.ink,
                    )
                }
            }
        }

        Spacer(Modifier.height(12.dp))

        Row(verticalAlignment = Alignment.CenterVertically) {
            Image(
                modifier = Modifier.size(30.dp),
                painter = painterResource(R.drawable.ic_erth_logo),
                contentDescription = null,
            )
            Spacer(Modifier.width(8.dp))
            when {
                !visible -> Text(
                    text = "-----",
                    style = EarthTypography.header2.copy(fontWeight = FontWeight.SemiBold),
                    color = EarthColors.Text.textPrimary,
                )
                erth == null -> Box(Modifier.shimmer(shimmer)) {
                    ShimmerRectangle(width = 132.dp, height = 36.dp)
                }
                else -> SplitAmount(erth)
            }
        }

        Spacer(Modifier.height(12.dp))

        Row(
            modifier = Modifier
                .background(EarthColors.Surfaces.bgPrimary, RoundedCornerShape(999.dp))
                .border(1.dp, EarthColors.Surfaces.strokePrimary, RoundedCornerShape(999.dp))
                .padding(horizontal = 12.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Image(
                modifier = Modifier.size(16.dp),
                painter = painterResource(R.drawable.anml),
                contentDescription = null,
            )
            Spacer(Modifier.width(6.dp))
            when {
                !visible -> Text(
                    text = "---",
                    style = EarthTypography.textSm.copy(fontWeight = FontWeight.Medium),
                    color = EarthColors.Text.textSecondary,
                )
                anml == null -> Box(Modifier.shimmer(shimmer)) {
                    ShimmerRectangle(width = 56.dp, height = 14.dp)
                }
                else -> Text(
                    text = "$anml ANML shielded",
                    style = EarthTypography.textSm.copy(fontWeight = FontWeight.Medium),
                    color = EarthColors.Text.textSecondary,
                )
            }
        }
    }
}

/** The whole in display size, the fraction one step down. */
@Composable
private fun SplitAmount(amount: String) {
    val whole = amount.substringBefore('.')
    val frac = amount.substringAfter('.', "")
    Text(
        text = whole,
        style = EarthTypography.header2.copy(fontWeight = FontWeight.SemiBold),
        color = EarthColors.Text.textPrimary,
    )
    if (frac.isNotEmpty()) {
        Text(
            text = ".$frac",
            style = EarthTypography.textSm.copy(fontWeight = FontWeight.SemiBold),
            color = EarthColors.Text.textTertiary,
            modifier = Modifier.padding(top = 8.dp),
        )
    }
}

/** Which list sits under the action cards. */
enum class HomePanel { Activity, Portfolio }

@Composable
private fun HomeActions(
    onReceive: () -> Unit,
    onSend: () -> Unit,
    panel: HomePanel,
    onTogglePanel: () -> Unit,
    onClaimAnml: () -> Unit,
    onRegister: () -> Unit,
    anmlClaimableAt: Long?,
    anmlClaimableDays: Int?,
    registered: Boolean?,
    modifier: Modifier = Modifier,
) {
    // Recomputed once a second only while a claim is actually pending, so the
    // label counts down without the whole row recomposing the rest of the time.
    var now by remember { mutableLongStateOf(System.currentTimeMillis() / 1000) }
    val pending = anmlClaimableAt != null && anmlClaimableAt > 0 && anmlClaimableAt > now
    LaunchedEffect(anmlClaimableAt, pending) {
        while (pending) {
            delay(1_000)
            now = System.currentTimeMillis() / 1000
        }
    }

    // Three states, and the button is a different action in the first.
    //
    // An unregistered wallet has nothing to claim, so the slot offers the thing
    // that would give it something instead of a disabled button explaining why
    // it cannot be pressed. The countdown state is the only one that is
    // genuinely "come back later", and it is the only one greyed out.
    val notRegistered = registered == false
    val claimable = anmlClaimableAt == 0L

    val claimLabel = when {
        registered == null -> network.erth.wallet.ui.components.LOADING
        notRegistered -> "Verify"
        // Days saved up: the button says how many ANML it collects.
        claimable && (anmlClaimableDays ?: 0) > 1 -> "Claim $anmlClaimableDays"
        claimable -> "Claim"
        anmlClaimableAt == null -> "Claim"
        else -> (anmlClaimableAt - now).coerceAtLeast(0).asCountdown()
    }

    Row(modifier = modifier, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
        EarthBigIconButton(
            modifier = Modifier.weight(1f).aspectRatio(HOME_ACTION_RATIO),
            state = BigIconButtonState(stringRes("Receive"), R.drawable.ic_home_receive, onReceive),
        )
        EarthBigIconButton(
            modifier = Modifier.weight(1f).aspectRatio(HOME_ACTION_RATIO),
            state = BigIconButtonState(stringRes("Send"), R.drawable.ic_home_send, onSend),
        )
        // Not a second way to the Earn tab — that is one tap away in the bar
        // already, and this row is the most valuable strip on the screen to
        // spend on a duplicate. It swaps the list below instead, and names
        // what it will switch to rather than what is showing, so the card
        // stays an action rather than becoming a label.
        EarthBigIconButton(
            modifier = Modifier.weight(1f).aspectRatio(HOME_ACTION_RATIO),
            state = BigIconButtonState(
                text = stringRes(if (panel == HomePanel.Activity) "Portfolio" else "Activity"),
                icon = if (panel == HomePanel.Activity) {
                    R.drawable.ic_home_explore
                } else {
                    R.drawable.ic_earnings
                },
                onClick = onTogglePanel,
            ),
        )
        EarthBigIconButton(
            modifier = Modifier.weight(1f).aspectRatio(HOME_ACTION_RATIO),
            // The ANML coin in its own colour: this is the one action here that
            // is about a specific token rather than about the balance, and the
            // mark says which token faster than the word does.
            state = BigIconButtonState(
                text = stringRes(claimLabel),
                icon = R.drawable.anml,
                onClick = if (notRegistered) onRegister else onClaimAnml,
                isEnabled = notRegistered || claimable,
                tint = false,
                accent = notRegistered || claimable,
            ),
        )
    }
}

@Composable
private fun HomeListPanel(
    panel: HomePanel,
    activity: List<ActivityEntry>?,
    activityView: ActivityView,
    onActivity: (ActivityEntry) -> Unit,
    stakedUerth: Long,
    rewardsUerth: Long,
    unbondingUerth: Long,
    holdings: List<Holding>,
    coins: List<ShieldMove.Coin>?,
    balancesVisible: Boolean,
    onCoin: (String) -> Unit,
    onSeeAll: () -> Unit,
    contentPadding: PaddingValues,
) {
    val shimmer = rememberEarthShimmer()
    OverlappingBoxes {
        // Their HomeMessage slot. Earth has no sync state to report yet, so it
        // is an empty box rather than a removed one — the overlap measurement
        // below places the second child against the first, and dropping the
        // first would move the list rather than leaving it flush.
        Box(Modifier.zIndex(0f))
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
                .background(EarthAccent.surface)
                .border(
                    1.dp,
                    EarthColors.Surfaces.strokePrimary,
                    RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
                ),
            contentPadding = PaddingValues(
                top = 14.dp,
                bottom = contentPadding.calculateBottomPadding() + 16.dp,
            ),
        ) {
            item {
                Row(
                    Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = if (panel == HomePanel.Activity) "Activity" else "Portfolio",
                        style = EarthTypography.textMd.copy(fontWeight = FontWeight.SemiBold),
                        color = EarthColors.Text.textPrimary,
                        modifier = Modifier.weight(1f),
                    )
                    if (panel == HomePanel.Activity && !activity.isNullOrEmpty()) {
                        Text(
                            text = "See all",
                            style = EarthTypography.textSm,
                            color = EarthColors.Text.textTertiary,
                            modifier = Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .clickable(onClick = onSeeAll)
                                .padding(4.dp),
                        )
                    }
                }
            }
            if (panel == HomePanel.Portfolio) {
                if (coins == null) {
                    items(2) {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 24.dp, vertical = 12.dp)
                                .shimmer(shimmer),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            ShimmerCircle(size = 44.dp)
                            Spacer(Modifier.width(14.dp))
                            Column {
                                ShimmerRectangle(width = 64.dp, height = 16.dp)
                                Spacer(Modifier.height(6.dp))
                                ShimmerRectangle(width = 120.dp, height = 12.dp)
                            }
                        }
                    }
                } else {
                    items(coins, key = { it.denom }) { coin ->
                        CoinRow(coin, balancesVisible) { onCoin(coin.denom) }
                    }
                }
                portfolio(stakedUerth, rewardsUerth, unbondingUerth, holdings)
                return@LazyColumn
            }

            when {
                // Still loading. Three placeholder rows rather than a spinner:
                // the list keeps its shape, so nothing jumps when the real rows
                // land, and the shape itself says what is coming.
                activity == null -> items(3) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 24.dp, vertical = 12.dp)
                            .shimmer(shimmer),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        ShimmerCircle(size = 44.dp)
                        Spacer(Modifier.width(12.dp))
                        Column {
                            ShimmerRectangle(width = 96.dp, height = 14.dp)
                            Spacer(Modifier.height(6.dp))
                            ShimmerRectangle(width = 140.dp, height = 12.dp)
                        }
                    }
                }

                else -> activityItems(activity, activityView, onActivity)
            }
        }
    }
}

/**
 * What is held but not spendable, under the coins: stake, positions, rewards,
 * unbonding. Named apart because a wallet that shows only the spendable
 * figure looks to its owner like it lost the rest.
 */
private fun LazyListScope.portfolio(
    stakedUerth: Long,
    rewardsUerth: Long,
    unbondingUerth: Long,
    holdings: List<Holding>,
) {
    if (stakedUerth <= 0 && rewardsUerth <= 0 && unbondingUerth <= 0 && holdings.isEmpty()) return
    item {
        Text(
            text = "Positions",
            style = EarthTypography.textSm.copy(fontWeight = FontWeight.SemiBold),
            color = EarthColors.Text.textSecondary,
            modifier = Modifier.padding(start = 24.dp, end = 24.dp, top = 16.dp, bottom = 4.dp),
        )
    }
    if (stakedUerth > 0) {
        item { PositionRow("Staked", "Delegated · earning", "${formatUerth(stakedUerth)} ERTH") }
    }
    if (rewardsUerth > 0) {
        item { PositionRow("Rewards", "Pending", "${formatUerth(rewardsUerth)} ERTH") }
    }
    if (unbondingUerth > 0) {
        // Named apart rather than folded into staked: it is neither spendable
        // nor earning and it returns on its own, so inside the staked figure it
        // would look like it was still working.
        item {
            PositionRow(
                "Unbonding",
                "Returns when the period ends",
                "${formatUerth(unbondingUerth)} ERTH",
            )
        }
    }
    items(holdings) { holding ->
        PositionRow(holding.symbol, holding.detail ?: holding.denom, holding.display)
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

/**
 * Their Layout: place the second child so it overlaps the first by 24dp.
 *
 * Not a Box with a negative offset, because the amount to lift depends on the
 * first child's measured height, and a Box cannot read that.
 */
@Composable
private fun OverlappingBoxes(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val density = LocalDensity.current
    val overlapPx by remember { mutableIntStateOf(with(density) { 24.dp.toPx().toInt() }) }

    Layout(modifier = modifier, content = content) { measurables, constraints ->
        val looseConstraints = constraints.copy(minWidth = 0, minHeight = 0)
        val first = measurables.getOrNull(0)?.measure(looseConstraints)
        val second = measurables.getOrNull(1)?.measure(looseConstraints)
        layout(constraints.maxWidth, constraints.maxHeight) {
            first?.placeRelative(0, 0)
            second?.placeRelative(0, ((first?.height ?: 0) - overlapPx).coerceAtLeast(0))
        }
    }
}

/**
 * The action cards' proportion: slightly wider than tall, as in their design.
 *
 * They get there with a double measure that turns the weighted width into a
 * *minimum* height. That leaves the final height dependent on each card's
 * content, and with four labels of different lengths the four cards came out
 * visibly unequal. aspectRatio fixes the height outright, which is what the
 * row needs — a row of actions where one card is four pixels taller reads as a
 * mistake, and no card here has content that wants to grow.
 */
private const val HOME_ACTION_RATIO = 106f / 100f

/**
 * "5h 12m" until the claim opens, or "48s" in the last minute.
 *
 * Minutes are dropped past an hour and seconds past a minute: at that distance
 * the extra unit is noise, and a label that reads "5h 12m 44s" changes every
 * second while telling you nothing new.
 */
private fun Long.asCountdown(): String {
    val hours = this / 3600
    val minutes = (this % 3600) / 60
    return when {
        hours > 0 -> "${hours}h ${minutes}m"
        minutes > 0 -> "${minutes}m"
        else -> "${this}s"
    }
}
